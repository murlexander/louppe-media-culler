import CryptoKit
import Foundation

extension ExportWorker {
    struct PlannedFile: Sendable, Equatable {
        let source: URL
        let target: URL
        let scannedIdentity: FileOperationJournal.FileIdentity?
        /// Scan-time size, for progress only, when the identity has none.
        let expectedByteCount: Int64
        let role: FileOperationJournal.PlannedFileRole
        let expectedSourceDigest: Data?
        let preparedContents: Data?
        let xmpCategory: XMPPublicationCategory?

        init(
            source: URL,
            target: URL,
            scannedIdentity: FileOperationJournal.FileIdentity?,
            expectedByteCount: Int64 = 0,
            role: FileOperationJournal.PlannedFileRole = .media,
            expectedSourceDigest: Data? = nil,
            preparedContents: Data? = nil,
            xmpCategory: XMPPublicationCategory? = nil
        ) {
            self.source = source
            self.target = target
            self.scannedIdentity = scannedIdentity
            self.expectedByteCount = max(0, expectedByteCount)
            self.role = role
            self.expectedSourceDigest = expectedSourceDigest
            self.preparedContents = preparedContents
            self.xmpCategory = xmpCategory
        }

        /// Bytes that reach the destination. Retiring a source packet is a
        /// safety step of Move, so it must not distort the visible progress.
        var transferByteCount: Int64 {
            guard role != .retiredXMPSource else { return 0 }
            if let preparedContents {
                return Int64(clamping: preparedContents.count)
            }
            if let logicalSize = scannedIdentity?.logicalSize {
                return max(0, logicalSize)
            }
            return expectedByteCount
        }
    }

    struct PlannedItem: Sendable, Equatable {
        let itemID: String
        let movedItemIDs: [String]
        let files: [PlannedFile]
        let xmpMembership: XMPFamilyMembership?

        init(itemID: String, movedItemIDs: [String], files: [PlannedFile],
             xmpMembership: XMPFamilyMembership? = nil) {
            self.itemID = itemID
            self.movedItemIDs = movedItemIDs
            self.files = files
            self.xmpMembership = xmpMembership
        }
    }

    struct Plan: Sendable, Equatable {
        let items: [PlannedItem]
        let destinationBindings: [DurableFileIO.DirectoryBinding]
        /// Sidecar families whose media is spread across more than one family
        /// — a RAW+JPEG pair matched across subfolders. One collision suffix
        /// cannot name a shared packet for two directories, so the media
        /// exports without it and the result reports the packet as skipped.
        let unplannedSidecarFamilyCount: Int

        init(items: [PlannedItem], unplannedSidecarFamilyCount: Int = 0,
             destinationBindings: [DurableFileIO.DirectoryBinding] = []) {
            self.destinationBindings = destinationBindings
            self.items = items
            self.unplannedSidecarFamilyCount = unplannedSidecarFamilyCount
        }

        var totalFiles: Int { items.reduce(0) { $0 + $1.files.count } }

        var isVerifiable: Bool {
            items.allSatisfy { $0.files.allSatisfy { $0.scannedIdentity != nil } }
        }

        var journalSeeds: [FileOperationJournal.Seed] {
            items.flatMap { item in
                item.files.map {
                    FileOperationJournal.Seed(
                        itemID: item.itemID,
                        source: $0.source,
                        destination: $0.target,
                        expectedIdentity: $0.scannedIdentity,
                        role: $0.role,
                        expectedSourceDigest: $0.expectedSourceDigest,
                        preparedContentDigest: $0.preparedContents.map {
                            Data(SHA256.hash(data: $0))
                        }
                    )
                }
            }
        }

        /// The folder of every target, by its exact path. Throws where a file
        /// could be overwritten.
        func collisionSafeFolders() throws -> [Data: DurableFileIO.DirectoryBinding] {
            var folders: [Data: DurableFileIO.DirectoryBinding] = [:]
            for file in items.flatMap(\.files) {
                let parent = try XMPExactFileSystemPath(url: file.target).parent
                guard folders[parent.bytes] == nil else { continue }
                let binding = try destinationBindings.first {
                    FileOperationJournal.exactPathsEqual($0.url, parent.url)
                } ?? DurableFileIO.DirectoryBinding(url: parent.url)
                try ExportDestinationValidator.requireCollisionSafePublication(at: binding)
                folders[parent.bytes] = binding
            }
            return folders
        }

        var totalTransferBytes: Int64 {
            items.reduce(into: Int64(0)) { total, item in
                for file in item.files {
                    total = total.addingUpToMaximum(file.transferByteCount)
                }
            }
        }
    }

    enum PlanningError: LocalizedError {
        case conflictingFamilyNames
        case collisionSearchExhausted

        var errorDescription: String? {
            switch self {
            case .conflictingFamilyNames:
                return L10n.text("One media/XMP family has equivalent destination names. Export separately without XMP, or rename the files first.")
            case .collisionSearchExhausted:
                return L10n.text("Louppe could not reserve a distinct destination name. Choose another folder and retry.")
            }
        }
    }

    /// Reserves every destination name before file I/O. If any member of a
    /// photo collides, all members receive the same numeric suffix. The
    /// reservation set also prevents two same-named photos from different
    /// source subfolders colliding with each other in the same export batch.
    static func makePlan(
        for items: [PhotoItem],
        in destination: URL,
        xmpPlan: XMPExportPreparedPlan? = nil,
        mode: ExportMode = .copy,
        destinationBinding: DurableFileIO.DirectoryBinding? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        destinationEntryExists: (URL) -> Bool = isVisible
    ) throws -> Plan {
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
        let binding = try destinationBinding ?? DurableFileIO.DirectoryBinding(url: destination)
        try binding.requireCurrentPath()
        var reservedPaths: Set<String> = []
        // The complete unsuffixed family is the key: a JPEG-only group must
        // still try zero even if a previous RAW+JPEG group needed a suffix
        // solely because its RAW collided. Repeated identical families resume
        // after their last reservation instead of rescanning all prior names.
        var nextSuffixByFamily: [[String]: Int] = [:]
        var plannedItems: [PlannedItem] = []
        plannedItems.reserveCapacity(items.count)

        let familyByMediaPath = xmpPlan?.familyByMediaPath ?? [:]
        let familiesByID = Dictionary(
            uniqueKeysWithValues: (xmpPlan?.families ?? []).map { ($0.id, $0) }
        )
        var groupedItems: [(key: String, items: [PhotoItem])] = []
        var groupIndex: [String: Int] = [:]
        var unplannedFamilyIDs: Set<String> = []
        for item in items {
            try Task.checkCancellation()
            if isCancelled() { throw CancellationError() }
            let familyIDs = Set(item.individualFiles.compactMap { file in
                (try? XMPExactFileSystemPath(url: file.url))
                    .flatMap { familyByMediaPath[$0]?.id }
            })
            if familyIDs.count > 1 {
                // A pair matched across subfolders belongs to one sidecar
                // family per directory. Keep the media atomic in one planned
                // item and record the packets Louppe will not write.
                unplannedFamilyIDs.formUnion(familyIDs)
            }
            let key = familyIDs.count == 1
                ? "xmp:\(familyIDs.first!)"
                : "item:\(item.id)"
            if let index = groupIndex[key] {
                groupedItems[index].items.append(item)
            } else {
                groupIndex[key] = groupedItems.count
                groupedItems.append((key, [item]))
            }
        }

        for group in groupedItems {
            try Task.checkCancellation()
            if isCancelled() { throw CancellationError() }
            let sourceFiles = group.items.flatMap(\.individualFiles)
            let family = group.key.hasPrefix("xmp:")
                ? familiesByID[String(group.key.dropFirst(4))]
                : nil
            func candidateNames(suffix: Int) -> [String] {
                let mediaNames = sourceFiles.map {
                    suffixedFilename(
                        $0.url.lastPathComponent,
                        suffix: suffix
                    )
                }
                var targetNames = mediaNames
                if let family, let firstMediaName = mediaNames.first {
                    if family.finalPacket != nil {
                        targetNames.append(canonicalXMPFilename(
                            for: firstMediaName,
                            existing: family.canonicalSource
                        ))
                    }
                    for packet in family.applicationPackets {
                        guard let ownerIndex = sourceFiles.firstIndex(where: {
                            (try? XMPExactFileSystemPath(url: $0.url))
                                == packet.ownerMediaPath
                        }) else { continue }
                        targetNames.append(
                            mediaNames[ownerIndex]
                                + xmpExtension(of: packet.source)
                        )
                    }
                }
                return targetNames
            }
            let originalNames = candidateNames(suffix: 0)
            let familyKey = originalNames.map(normalizedReservationName).sorted()
            guard Set(familyKey).count == familyKey.count else {
                // A shared suffix cannot separate equivalent names *inside*
                // one family. Refuse before I/O instead of looping forever.
                throw PlanningError.conflictingFamilyNames
            }
            var suffix = nextSuffixByFamily[familyKey, default: 0]
            while true {
                try Task.checkCancellation()
                if isCancelled() { throw CancellationError() }
                let targetNames = suffix == 0
                    ? originalNames : candidateNames(suffix: suffix)
                let normalizedPaths = targetNames.map(normalizedReservationName)
                guard Set(normalizedPaths).count == normalizedPaths.count else {
                    throw PlanningError.conflictingFamilyNames
                }
                // Avoid path construction and filesystem probes for names we
                // already reserved in this same immutable batch.
                if normalizedPaths.contains(where: reservedPaths.contains) {
                    guard suffix < Int.max else {
                        throw PlanningError.collisionSearchExhausted
                    }
                    suffix += 1
                    continue
                }
                let targets = try targetNames.map {
                    try FileOperationJournal.appendingPathComponentExactly(
                        $0,
                        to: destination
                    )
                }
                let areAvailable = targets.allSatisfy { !destinationEntryExists($0) }
                if areAvailable {
                    reservedPaths.formUnion(normalizedPaths)
                    nextSuffixByFamily[familyKey] = suffix < Int.max ? suffix + 1 : suffix
                    let mediaTargets = Array(targets.prefix(sourceFiles.count))
                    var files = zip(sourceFiles, mediaTargets).map {
                        PlannedFile(
                            source: $0.0.url,
                            target: $0.1,
                            scannedIdentity: $0.0.scannedIdentity,
                            expectedByteCount: $0.0.fileSize
                        )
                    }
                    if let family {
                        var nextTargetIndex = sourceFiles.count
                        if let finalPacket = family.finalPacket,
                           targets.indices.contains(nextTargetIndex) {
                            let canonicalTarget = targets[nextTargetIndex]
                            nextTargetIndex += 1
                            let anchorFile = sourceFiles[0]
                            let preparedSource = family.canonicalSource?.url
                                ?? anchorFile.url
                            let preparedIdentity = family.canonicalSourceIdentity
                                ?? anchorFile.scannedIdentity
                            files.append(PlannedFile(
                                source: preparedSource,
                                target: canonicalTarget,
                                scannedIdentity: preparedIdentity,
                                role: .preparedXMP,
                                expectedSourceDigest:
                                    family.canonicalSourceDigest,
                                preparedContents: finalPacket,
                                xmpCategory: family.category
                            ))
                        }

                        for packet in family.applicationPackets {
                            guard targets.indices.contains(nextTargetIndex) else {
                                break
                            }
                            files.append(PlannedFile(
                                source: packet.source.url,
                                target: targets[nextTargetIndex],
                                scannedIdentity: packet.identity,
                                role: .applicationXMP,
                                expectedSourceDigest: packet.sourceDigest
                            ))
                            nextTargetIndex += 1
                        }

                        let retiresCanonical = mode == .move
                            && family.finalPacket != nil
                            && family.allFamilyMediaSelected
                            && family.canonicalSource != nil
                        if retiresCanonical,
                           let source = family.canonicalSource,
                           let identity = family.canonicalSourceIdentity {
                            files.append(PlannedFile(
                                source: source.url,
                                target: try retirementURL(beside: source.url),
                                scannedIdentity: identity,
                                role: .retiredXMPSource,
                                expectedSourceDigest: family.canonicalSourceDigest
                            ))
                        }
                    }
                    plannedItems.append(PlannedItem(
                        itemID: group.key,
                        movedItemIDs: group.items.map(\.id),
                        files: files,
                        xmpMembership: family?.membership
                    ))
                    break
                }
                guard suffix < Int.max else {
                    throw PlanningError.collisionSearchExhausted
                }
                suffix += 1
            }
        }
        // A family claimed by a single-family group is planned normally even
        // if another item also touched it, so only families no group planned
        // are reported.
        let plannedFamilyIDs = Set(
            plannedItems.map(\.itemID)
                .filter { $0.hasPrefix("xmp:") }
                .map { String($0.dropFirst(4)) }
        )
        return Plan(
            items: plannedItems,
            unplannedSidecarFamilyCount:
                unplannedFamilyIDs.subtracting(plannedFamilyIDs).count,
            destinationBindings: [binding]
        )
    }

    private static func canonicalXMPFilename(
        for mediaFilename: String,
        existing: XMPExactFileSystemPath?
    ) -> String {
        let stem = (mediaFilename as NSString).deletingPathExtension
        let extensionText = existing.map(xmpExtension(of:)) ?? ".xmp"
        return stem + extensionText
    }

    private static func xmpExtension(
        of path: XMPExactFileSystemPath
    ) -> String {
        path.url.lastPathComponent.hasSuffix(".XMP") ? ".XMP" : ".xmp"
    }

    private static func suffixedFilename(_ filename: String, suffix: Int) -> String {
        guard suffix > 0 else { return filename }
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        return ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
    }

    /// A conservative case-fold prevents in-batch collisions on normal
    /// case-insensitive macOS volumes. On a case-sensitive destination this
    /// may choose an unnecessary suffix, but never an unsafe duplicate.
    private static func normalizedReservationName(_ name: String) -> String {
        name.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }
}
