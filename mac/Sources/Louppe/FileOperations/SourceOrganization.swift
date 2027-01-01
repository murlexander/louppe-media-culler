import Darwin
import Foundation
import UniformTypeIdentifiers

enum SourceOrganizationPlanner {
    enum PlannerError: LocalizedError {
        case invalidContainerName
        case invalidFileName(String)
        case noFilenameParts
        case unsafeSourcePath(URL)
        case invalidExistingFolder

        var errorDescription: String? {
            switch self {
            case .invalidContainerName:
                return L10n.text("Choose one visible folder name. Dot-prefixed names and macOS packages such as .app cannot be scanned.")
            case .invalidFileName(let reason):
                return reason
            case .noFilenameParts:
                return L10n.text("Choose at least one filename part.")
            case .unsafeSourcePath(let url):
                return L10n.text("Louppe could not preserve the exact source path for \(url.lastPathComponent).")
            case .invalidExistingFolder:
                return L10n.text("An existing source-folder path could not be represented safely.")
            }
        }
    }

    static func makePlan(
        sourceFolder: URL,
        selectedItems: [PhotoItem],
        familyContextItems: [PhotoItem],
        configuration: SourceOrganizationConfiguration,
        knownOriginFolderPathBytesByFileID: [String: Data],
        pairedFiles: [SourceOrganizationPairedFiles] = [],
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> SourceOrganizationPlan {
        if isCancelled() { throw CancellationError() }
        let projectedPairs = familyContextItems.compactMap {
            item -> SourceOrganizationPairedFiles? in
            guard item.individualFiles.count == 2,
                  let raw = item.individualFiles.first(where: {
                    FolderScanner.rawExtensions.contains(
                        $0.url.pathExtension.lowercased()
                    )
                  }),
                  let jpeg = item.individualFiles.first(where: {
                    FolderScanner.isRAWCompanionExtension($0.url.pathExtension)
                  }) else { return nil }
            return SourceOrganizationPairedFiles(
                rawFileID: raw.id,
                jpegFileID: jpeg.id
            )
        }
        let effectivePairedFiles = Array(Set(pairedFiles + projectedPairs))
        var configuration = configuration
        configuration.containerName = configuration.containerName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch configuration.destinationMode {
        case .organizedFolders:
            guard isValidContainerName(configuration.containerName),
                  !configuration.enabledLevels.isEmpty else {
                throw PlannerError.invalidContainerName
            }
        case .keepExistingFolders:
            switch configuration.fileNaming {
            case .unchanged:
                throw PlannerError.noFilenameParts
            case .customBaseName(let value):
                if let reason = FileRenamingPlanner.validationMessage(
                    forCustomBaseName: value
                ) {
                    throw PlannerError.invalidFileName(reason)
                }
            case .metadata(let naming):
                guard !naming.enabledParts.isEmpty else {
                    throw PlannerError.noFilenameParts
                }
            }
        }
        let rootPath = try XMPExactFileSystemPath(url: sourceFolder)
        let sourceFolderIdentity = try SessionPersistence.SourceFolderIdentity
            .capture(at: sourceFolder)
        let storageSafety = SourceOrganizationStorageSafety.detect(
            at: sourceFolder
        )
        let volumeValues = try? sourceFolder.resourceValues(forKeys: [
            .volumeSupportsCaseSensitiveNamesKey,
        ])
        let volumeSupportsCaseSensitiveNames =
            volumeValues?.volumeSupportsCaseSensitiveNames
        let destinationRoot: XMPExactFileSystemPath?
        switch configuration.destinationMode {
        case .organizedFolders:
            let containerComponent = Data(configuration.containerName.utf8)
            destinationRoot = try rootPath.appending(
                componentBytes: containerComponent
            )
        case .keepExistingFolders:
            destinationRoot = nil
        }

        var origins = knownOriginFolderPathBytesByFileID
        if configuration.destinationMode == .organizedFolders {
            for file in familyContextItems.flatMap(\.individualFiles) {
                if isCancelled() { throw CancellationError() }
                if origins[file.id] == nil {
                    origins[file.id] = try relativeParentBytes(
                        of: file.url,
                        under: sourceFolder
                    )
                }
            }
        }

        var plan = PlanBuilder(
            sourceFolder: sourceFolder,
            rootPath: rootPath,
            destinationRoot: destinationRoot,
            selectedItems: selectedItems,
            familyContextItems: familyContextItems,
            configuration: configuration,
            origins: origins,
            pairedFiles: effectivePairedFiles,
            supportsCaseSensitiveNames: volumeSupportsCaseSensitiveNames,
            isCancelled: isCancelled
        )
        try plan.chooseBaseNames()
        try plan.placeMedia()
        try plan.checkPairs()
        try plan.placeSidecars()

        let preview = plan.previewCounts.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }.map { path in
            let count = plan.previewCounts[path]!
            return SourceOrganizationPreviewGroup(
                path: path,
                itemCount: count.items,
                mediaFileCount: count.mediaFiles
            )
        }
        let uniqueCollisions = Dictionary(
            grouping: plan.collisions,
            by: \.id
        ).values.compactMap(\.first).sorted {
            $0.destination.path.localizedStandardCompare(
                $1.destination.path
            ) == .orderedAscending
        }
        return SourceOrganizationPlan(
            sourceFolder: sourceFolder,
            sourceFolderIdentity: sourceFolderIdentity,
            storageSafety: storageSafety,
            configuration: configuration,
            sourceItems: selectedItems,
            workerPlan: ExportWorker.Plan(items: try plan.groupedItems()),
            destinationDirectories: plan.destinationDirectories.map(\.url),
            mappings: plan.mappings,
            destinationItemIDBySourceItemID: plan.destinationItemIDs,
            originFolderPathBytesByFileID: origins,
            previewGroups: preview,
            collisions: uniqueCollisions,
            itemCount: selectedItems.count,
            mediaFileCount: selectedItems.reduce(0) {
                $0 + $1.individualFiles.count
            },
            movingItemCount: plan.movingItems.count,
            movingFileCount: plan.movingMediaFiles + plan.sidecarFiles,
            alreadyOrganizedItemCount: selectedItems.count - plan.movingItems.count,
            sidecarFileCount: plan.sidecarFiles,
            excludedACRCompanionCount: plan.excludedACR.count,
            autoNumberedFileCount: plan.autoNumberedFileCount
        )
    }

    /// The plan on its way through its phases. Everything that can't be done
    /// safely becomes a collision, which blocks the confirmation.
    private struct PlanBuilder {
        let sourceFolder: URL
        let rootPath: XMPExactFileSystemPath
        let destinationRoot: XMPExactFileSystemPath?
        let selectedItems: [PhotoItem]
        let familyContextItems: [PhotoItem]
        let configuration: SourceOrganizationConfiguration
        let origins: [String: Data]
        let pairedFiles: [SourceOrganizationPairedFiles]
        let supportsCaseSensitiveNames: Bool?
        let isCancelled: @Sendable () -> Bool

        private(set) var mappings: [SourceOrganizationFileMapping] = []
        private(set) var destinationItemIDs: [String: String] = [:]
        private(set) var previewCounts: [String: (items: Int, mediaFiles: Int)] = [:]
        private(set) var movingItems = Set<Int>()
        private(set) var movingMediaFiles = 0
        private(set) var sidecarFiles = 0
        private(set) var autoNumberedFileCount = 0
        private(set) var excludedACR = Set<XMPExactFileSystemPath>()
        private(set) var destinationDirectories = Set<XMPExactFileSystemPath>()
        private(set) var collisions: [SourceOrganizationCollision] = []
        private var plannedFilesByItem: [[ExportWorker.PlannedFile]]
        private var generatedBaseNameByItemIndex: [Int: String?] = [:]
        private var targetBySourcePath: [XMPExactFileSystemPath: XMPExactFileSystemPath] = [:]
        private var itemIndexBySourcePath: [XMPExactFileSystemPath: Int] = [:]
        private var reservedTargets: [String: (source: URL, target: URL)] = [:]
        private var mappedSidecars = Set<XMPExactFileSystemPath>()
        /// Items that share files and so move or stay together.
        private var disjointSet: DisjointSet

        init(
            sourceFolder: URL,
            rootPath: XMPExactFileSystemPath,
            destinationRoot: XMPExactFileSystemPath?,
            selectedItems: [PhotoItem],
            familyContextItems: [PhotoItem],
            configuration: SourceOrganizationConfiguration,
            origins: [String: Data],
            pairedFiles: [SourceOrganizationPairedFiles],
            supportsCaseSensitiveNames: Bool?,
            isCancelled: @escaping @Sendable () -> Bool
        ) {
            self.sourceFolder = sourceFolder
            self.rootPath = rootPath
            self.destinationRoot = destinationRoot
            self.selectedItems = selectedItems
            self.familyContextItems = familyContextItems
            self.configuration = configuration
            self.origins = origins
            self.pairedFiles = pairedFiles
            self.supportsCaseSensitiveNames = supportsCaseSensitiveNames
            self.isCancelled = isCancelled
            plannedFilesByItem = Array(repeating: [], count: selectedItems.count)
            disjointSet = DisjointSet(count: selectedItems.count)
        }

        private var usesCaseSensitiveNames: Bool { supportsCaseSensitiveNames ?? false }

        private mutating func collide(
            _ id: String, at destination: URL, sources: [URL], _ message: String
        ) {
            collisions.append(SourceOrganizationCollision(
                id: id, destination: destination, sources: sources, message: message
            ))
        }

        mutating func chooseBaseNames() throws {
            let itemIndexByFileID = Dictionary(
                uniqueKeysWithValues: selectedItems.enumerated().flatMap {
                    index, item in item.individualFiles.map { ($0.id, index) }
                }
            )
            for pair in pairedFiles {
                guard let rawIndex = itemIndexByFileID[pair.rawFileID],
                      let jpegIndex = itemIndexByFileID[pair.jpegFileID] else {
                    continue
                }
                disjointSet.union(rawIndex, jpegIndex)
            }

            // One item, the RAW if there is one, gives its whole RAW+JPEG family the
            // metadata and the sequence number.
            var representativeIndexByRoot: [Int: Int] = [:]
            for index in selectedItems.indices {
                let root = disjointSet.find(index)
                if representativeIndexByRoot[root] == nil {
                    representativeIndexByRoot[root] = index
                }
            }
            for pair in pairedFiles {
                guard let rawIndex = itemIndexByFileID[pair.rawFileID] else {
                    continue
                }
                let root = disjointSet.find(rawIndex)
                representativeIndexByRoot[root] = rawIndex
            }
            let representativeItems = representativeIndexByRoot.values
                .sorted()
                .map { selectedItems[$0] }
            let sequenceByRepresentativeID = FileRenamingPlanner.sequenceByItemID(
                representativeItems
            )
            for index in selectedItems.indices {
                let root = disjointSet.find(index)
                let representativeIndex = representativeIndexByRoot[root] ?? index
                let representative = selectedItems[representativeIndex]
                generatedBaseNameByItemIndex[index] = try FileRenamingPlanner
                    .baseName(
                        for: representative,
                        naming: configuration.fileNaming,
                        sequence: sequenceByRepresentativeID[
                            representative.id
                        ] ?? 1,
                        sequenceWidth: FileRenamingPlanner.sequenceWidth(
                            for: representativeItems.count
                        )
                    )
            }
            if FileRenamingPlanner.numbersConflictingNames(
                configuration.fileNaming
            ) {
                autoNumberedFileCount = try numberConflictingBaseNames(
                    &generatedBaseNameByItemIndex,
                    selectedItems: selectedItems,
                    families: disjointSet,
                    representativeIndexByRoot: representativeIndexByRoot,
                    sequenceByRepresentativeID: sequenceByRepresentativeID,
                    caseSensitive: usesCaseSensitiveNames,
                    isCancelled: isCancelled
                )
            }
        }

        /// False if the file already has this path or can't have it.
        private mutating func reserve(
            source: URL,
            target: URL,
            isMedia: Bool,
            itemIndex: Int
        ) -> Bool {
            let sourceExact = try? XMPExactFileSystemPath(url: source)
            let targetExact = try? XMPExactFileSystemPath(url: target)
            guard let sourceExact, let targetExact else {
                collide(
                    "unsafe:\(target.path)", at: target, sources: [source],
                    L10n.text("The exact source or destination path could not be preserved.")
                )
                return false
            }
            if sourceExact == targetExact {
                return false
            }
            if targetExact.entryExists,
               pathsReferToSameFile(source, target) {
                if configuration.fileNaming == .unchanged {
                    return false
                }
                collide(
                    "equivalent-name:\(targetExact.bytes.base64EncodedString())", at: target, sources: [source],
                    L10n.text("This drive treats the new spelling as the same filename. Choose a more distinct name.")
                )
                return false
            }
            let key = collisionKey(
                targetExact.bytes,
                caseSensitive: usesCaseSensitiveNames
            )
            if let existing = reservedTargets[key] {
                collide(
                    "planned:\(key)", at: target, sources: [existing.source, source],
                    L10n.text("Two source files would have the same destination.")
                )
                return false
            }
            if targetExact.entryExists {
                collide(
                    "existing:\(key)", at: target, sources: [source, target],
                    L10n.text("A different file or folder already exists at the destination.")
                )
                return false
            }
            reservedTargets[key] = (source, target)
            if isMedia {
                movingItems.insert(itemIndex)
                movingMediaFiles += 1
            }
            return true
        }

        mutating func placeMedia() throws {
            for (itemIndex, item) in selectedItems.enumerated() {
                if isCancelled() { throw CancellationError() }
                let metadata = item.metadataState
                var organizedTargetDirectory = destinationRoot
                if var targetDirectory = organizedTargetDirectory {
                    for level in configuration.enabledLevels {
                        switch level.kind {
                        case .existingFolder:
                            let origin = origins[item.primaryFile.id] ?? Data()
                            let components = try existingFolderComponents(
                                origin,
                                depth: configuration.existingFolderDepth
                            )
                            for component in components {
                                targetDirectory = try targetDirectory.appending(
                                    componentBytes: component
                                )
                            }
                        default:
                            let label = folderLabel(
                                for: level.kind,
                                item: item,
                                metadata: metadata,
                                dateGranularity: configuration.dateGranularity
                            )
                            targetDirectory = try targetDirectory.appending(
                                componentBytes: Data(safeFolderComponent(label).utf8)
                            )
                        }
                    }
                    organizedTargetDirectory = targetDirectory
                }

                let generatedBaseName = generatedBaseNameByItemIndex[itemIndex]
                    ?? nil
                var previewDirectories = Set<XMPExactFileSystemPath>()

                for file in item.individualFiles {
                    let sourcePath = try XMPExactFileSystemPath(url: file.url)
                    let targetDirectory = organizedTargetDirectory
                        ?? sourcePath.parent
                    previewDirectories.insert(targetDirectory)
                    if configuration.destinationMode == .organizedFolders {
                        destinationDirectories.insert(targetDirectory)
                        if let unsafe = unsafeExistingDirectory(
                            onPathTo: targetDirectory,
                            under: rootPath
                        ) {
                            collide(
                                "unsafe-directory:\(unsafe.bytes.base64EncodedString())", at: unsafe.url, sources: item.allURLs,
                                L10n.text("A destination component is not a visible folder that Louppe can scan.")
                            )
                        }
                    }
                    let targetComponent = generatedBaseName.map {
                        FileRenamingPlanner.filenameComponent(
                            baseName: $0,
                            preservingExtensionOf: sourcePath.lastComponentBytes
                        )
                    } ?? sourcePath.lastComponentBytes
                    let targetPath = try targetDirectory.appending(
                        componentBytes: targetComponent
                    )
                    targetBySourcePath[sourcePath] = targetPath
                    itemIndexBySourcePath[sourcePath] = itemIndex
                    mappings.append(SourceOrganizationFileMapping(
                        itemID: item.id,
                        source: file.url,
                        destination: targetPath.url,
                        isMedia: true
                    ))
                    if reserve(
                        source: file.url,
                        target: targetPath.url,
                        isMedia: true,
                        itemIndex: itemIndex
                    ) {
                        plannedFilesByItem[itemIndex].append(
                            ExportWorker.PlannedFile(
                                source: file.url,
                                target: targetPath.url,
                                scannedIdentity: file.scannedIdentity
                            )
                        )
                    }
                }
                for targetDirectory in previewDirectories {
                    let previewPath = displayRelativePath(
                        targetDirectory.bytes,
                        under: rootPath.bytes
                    )
                    previewCounts[previewPath, default: (0, 0)].items += 1
                    previewCounts[previewPath, default: (0, 0)].mediaFiles +=
                        item.individualFiles.count
                }
                if let primaryMapping = mappings.last(where: {
                    $0.itemID == item.id && $0.source == item.primaryURL
                }) {
                    // Spell the prediction as the rescan will, or a `;` in the
                    // new name loses the selection and undo mapping.
                    destinationItemIDs[item.id] = FolderScanner.relativeFileIdentity(
                        of: FolderScanner.scannerSpelledURL(primaryMapping.destination),
                        under: FolderScanner.scannerSpelledURL(sourceFolder)
                    )
                }
            }
        }

        /// A rename must neither create a RAW+JPEG pair nor break one, so this
        /// pairs the planned names as the scanner would and compares.
        mutating func checkPairs() throws {
            guard configuration.fileNaming != .unchanged else { return }
            let contextFiles = familyContextItems.flatMap(\.individualFiles)
            var sourceFileIDByResultPath: [String: String] = [:]
            let resultURLs = try contextFiles.map { file -> URL in
                let source = try XMPExactFileSystemPath(url: file.url)
                let target = targetBySourcePath[source] ?? source
                sourceFileIDByResultPath[
                    FolderScanner.fileSystemIdentityPath(for: target.url)
                ] = file.id
                return target.url
            }
            let knownPairs = Set(pairedFiles.map {
                pairedFileKey($0.rawFileID, $0.jpegFileID)
            })
            let projectedPairs = FolderScanner.pairFiles(
                resultURLs,
                pairingMode: .together,
                caseSensitiveNames: supportsCaseSensitiveNames ?? true
            )
            var projectedPairKeys = Set<String>()
            for projected in projectedPairs {
                guard let jpeg = projected.paired,
                      let rawID = sourceFileIDByResultPath[
                        FolderScanner.fileSystemIdentityPath(
                            for: projected.primary
                        )
                      ],
                      let jpegID = sourceFileIDByResultPath[
                        FolderScanner.fileSystemIdentityPath(for: jpeg)
                      ] else {
                    continue
                }
                let projectedKey = pairedFileKey(rawID, jpegID)
                projectedPairKeys.insert(projectedKey)
                guard !knownPairs.contains(projectedKey) else { continue }
                let destination = projected.primary
                if let raw = contextFiles.first(where: { $0.id == rawID }),
                   let jpegFile = contextFiles.first(where: {
                       $0.id == jpegID
                   }) {
                    collide(
                        "new-media-family:\(rawID):\(jpegID)", at: destination, sources: [raw.url, jpegFile.url],
                        L10n.text("These files would share the same stem, creating a false RAW + JPEG pair. Add Sequence or choose another name.")
                    )
                }
            }
            let contextFileIDs = Set(contextFiles.map(\.id))
            for pair in pairedFiles
            where contextFileIDs.contains(pair.rawFileID)
                && contextFileIDs.contains(pair.jpegFileID)
                && !projectedPairKeys.contains(
                    pairedFileKey(pair.rawFileID, pair.jpegFileID)
                ) {
                let members = contextFiles.filter {
                    $0.id == pair.rawFileID || $0.id == pair.jpegFileID
                }
                collide(
                    "broken-media-family:\(pair.rawFileID):\(pair.jpegFileID)", at: members.first?.url ?? sourceFolder, sources: members.map(\.url),
                    L10n.text("These names would make an existing RAW + JPEG pair ambiguous. Add Sequence or choose another name.")
                )
            }
        }

        /// XMP packets move unchanged. A shared one needs its whole family in
        /// scope and going to one folder; otherwise the preview blocks.
        mutating func placeSidecars() throws {
            var parentGroups:
                [XMPExactFileSystemPath: [XMPStemFamilyMember]] = [:]
            for item in familyContextItems {
                if isCancelled() { throw CancellationError() }
                for member in try item.xmpFamilyMembers(profile: .universal) {
                    parentGroups[member.mediaPath.parent, default: []].append(member)
                }
            }

            for members in parentGroups.values {
                if isCancelled() { throw CancellationError() }
                let families = try XMPSidecarResolver.resolve(
                    members: members, purpose: .transferExisting,
                    transferTargets: targetBySourcePath
                )
                // A packet can be canonical for one family and qualified for
                // another. Keep all its owners in one journaled rollback group.
                var firstItemIndexByPacket: [XMPExactFileSystemPath: Int] = [:]
                for family in families {
                    if isCancelled() { throw CancellationError() }
                    let packets = family.extensionQualifiedSidecars + [family.canonicalSidecar].compactMap { $0 }
                    for packet in packets {
                        let owners = family.members.filter {
                            packet == family.canonicalSidecar || extensionPacket(packet, belongsTo: $0.mediaPath)
                        }
                        for owner in owners {
                            guard let index = itemIndexBySourcePath[owner.mediaPath] else { continue }
                            if let first = firstItemIndexByPacket[packet] {
                                disjointSet.union(first, index)
                            } else {
                                firstItemIndexByPacket[packet] = index
                            }
                        }
                    }
                }
                for family in families {
                    if isCancelled() { throw CancellationError() }
                    let selectedMembers = family.members.filter {
                        targetBySourcePath[$0.mediaPath] != nil
                    }
                    guard !selectedMembers.isEmpty else { continue }
                    if family.disposition == .unsupportedMedia,
                       configuration.fileNaming == .unchanged { continue }
                    if family.disposition == .filenameCollision {
                        collide(
                            "xmp-filename:\(selectedMembers[0].mediaPath.bytes.base64EncodedString())", at: selectedMembers[0].mediaPath.parent.url, sources: selectedMembers.map(\.mediaPath.url),
                            L10n.text("This media family has ambiguous XMP filenames.")
                        )
                        continue
                    }
                    let connectedItemIndices = selectedMembers.compactMap {
                        itemIndexBySourcePath[$0.mediaPath]
                    }
                    if let first = connectedItemIndices.first {
                        for index in connectedItemIndices.dropFirst() {
                            disjointSet.union(first, index)
                        }
                    }
                    for acr in family.excludedACRCompanions {
                        excludedACR.insert(acr)
                        if configuration.fileNaming != .unchanged {
                            collide(
                                "acr-rename:\(acr.bytes.base64EncodedString())", at: acr.url, sources: selectedMembers.map(\.mediaPath.url),
                                L10n.text("This family has a Lightroom .acr companion, which Louppe leaves untouched. Rename it outside Louppe.")
                            )
                        }
                    }

                    if let canonical = family.canonicalSidecar,
                       canonical.entryExists {
                        let everyMemberSelected = selectedMembers.count
                            == family.members.count
                        let targets = selectedMembers.compactMap { targetBySourcePath[$0.mediaPath] }
                        let targetDirectories = Set(targets.map(\.parent))
                        let targetStems = Set(targets.map { Filename.stem($0.lastComponentBytes) })
                        guard everyMemberSelected, targetDirectories.count == 1,
                              targetStems.count == 1,
                              let targetDirectory = targetDirectories.first,
                              let targetStem = targetStems.first else {
                            collide(
                                "shared-xmp:\(canonical.bytes.base64EncodedString())", at: canonical.url, sources: selectedMembers.map(\.mediaPath.url),
                                L10n.text("A shared XMP sidecar would leave part of its media family or receive mismatched names.")
                            )
                            continue
                        }
                        if let first = connectedItemIndices.first {
                            try moveSidecar(canonical, to: targetDirectory, stem: targetStem, itemIndex: first)
                        }
                    }

                    for packet in family.extensionQualifiedSidecars {
                        let owners = family.members.filter {
                            extensionPacket(packet, belongsTo: $0.mediaPath)
                        }
                        guard owners.count == 1 else {
                            collide(
                                "ambiguous-xmp:\(packet.bytes.base64EncodedString())", at: packet.url, sources: owners.map(\.mediaPath.url),
                                L10n.text("An application XMP sidecar could not be associated with exactly one media file.")
                            )
                            continue
                        }
                        let owner = owners[0]
                        guard let target = targetBySourcePath[owner.mediaPath],
                              let itemIndex = itemIndexBySourcePath[owner.mediaPath] else { continue }
                        try moveSidecar(
                            packet, to: target.parent, stem: target.lastComponentBytes, itemIndex: itemIndex
                        )
                    }
                }
            }
        }

        private mutating func moveSidecar(
            _ packet: XMPExactFileSystemPath,
            to directory: XMPExactFileSystemPath,
            stem: Data,
            itemIndex: Int
        ) throws {
            let target = try directory.appending(
                componentBytes: configuration.fileNaming == .unchanged
                    ? packet.lastComponentBytes
                    : stem + Filename.suffix(packet.lastComponentBytes)
            )
            guard mappedSidecars.insert(packet).inserted else { return }
            mappings.append(SourceOrganizationFileMapping(
                itemID: selectedItems[itemIndex].id,
                source: packet.url,
                destination: target.url,
                isMedia: false
            ))
            guard reserve(
                source: packet.url, target: target.url, isMedia: false, itemIndex: itemIndex
            ) else { return }
            plannedFilesByItem[itemIndex].append(ExportWorker.PlannedFile(
                source: packet.url,
                target: target.url,
                scannedIdentity: try FileOperationJournal.captureIdentity(at: packet.url),
                role: .applicationXMP
            ))
            sidecarFiles += 1
            if configuration.destinationMode == .organizedFolders {
                destinationDirectories.insert(directory)
            }
        }

        /// One item for each set of photos that move or stay together.
        mutating func groupedItems() throws -> [ExportWorker.PlannedItem] {
            var groupedFiles: [Int: [ExportWorker.PlannedFile]] = [:]
            var groupedItemIDs: [Int: [String]] = [:]
            for itemIndex in selectedItems.indices {
                if isCancelled() { throw CancellationError() }
                let root = disjointSet.find(itemIndex)
                groupedFiles[root, default: []].append(
                    contentsOf: plannedFilesByItem[itemIndex]
                )
                if !plannedFilesByItem[itemIndex].isEmpty {
                    groupedItemIDs[root, default: []].append(
                        selectedItems[itemIndex].id
                    )
                }
            }
            return groupedFiles.keys.sorted().compactMap { root ->
                ExportWorker.PlannedItem? in
                guard let files = groupedFiles[root], !files.isEmpty else {
                    return nil
                }
                let ids = groupedItemIDs[root] ?? []
                return ExportWorker.PlannedItem(
                    itemID: "organize:\(root):\(ids.first ?? "item")",
                    movedItemIDs: ids,
                    files: files
                )
            }
        }
    }

    /// Appends a per-conflict number to generated names that would clash.
    /// Returns the number of media files that received one.
    private static func numberConflictingBaseNames(
        _ baseNames: inout [Int: String?],
        selectedItems: [PhotoItem],
        families: DisjointSet,
        representativeIndexByRoot: [Int: Int],
        sequenceByRepresentativeID: [String: Int],
        caseSensitive: Bool,
        isCancelled: () -> Bool
    ) throws -> Int {
        func stemKey(_ bytes: Data) -> String {
            let name = String(decoding: bytes, as: UTF8.self)
            guard !caseSensitive else { return name }
            return name.precomposedStringWithCanonicalMapping
                .lowercased(with: Locale(identifier: "en_US_POSIX"))
        }
        // Files already sharing a stem in one folder form one XMP family
        // and keep a shared stem, just like a RAW+JPEG pair.
        var families = families
        var units = families
        var paths: [[XMPExactFileSystemPath]] = []
        var firstItemByCurrentStem: [String: Int] = [:]
        for (index, item) in selectedItems.enumerated() {
            if isCancelled() { throw CancellationError() }
            let itemPaths = try item.individualFiles.map {
                try XMPExactFileSystemPath(url: $0.url)
            }
            paths.append(itemPaths)
            for path in itemPaths {
                let key = path.parent.bytes.base64EncodedString() + "/"
                    + stemKey(Filename.stem(path.lastComponentBytes))
                if let first = firstItemByCurrentStem[key] {
                    units.union(first, index)
                } else {
                    firstItemByCurrentStem[key] = index
                }
            }
        }

        var files: [FileRenamingPlanner.ConflictNumberingFile] = []
        var rankByUnit: [Int: Int] = [:]
        for index in selectedItems.indices {
            guard let base = baseNames[index] ?? nil else { continue }
            let unit = units.find(index)
            let representative = selectedItems[
                representativeIndexByRoot[families.find(index)] ?? index
            ]
            let rank = sequenceByRepresentativeID[representative.id]
                ?? Int.max
            rankByUnit[unit] = min(rankByUnit[unit] ?? rank, rank)
            for path in paths[index] {
                files.append(FileRenamingPlanner.ConflictNumberingFile(
                    unit: unit,
                    directory: path.parent,
                    currentStemKey: stemKey(Filename.stem(path.lastComponentBytes)),
                    generatedStemKey: stemKey(Data(base.utf8)),
                    generatedBaseName: base
                ))
            }
        }
        let unitOrder = rankByUnit.keys.sorted {
            let left = rankByUnit[$0] ?? Int.max
            let right = rankByUnit[$1] ?? Int.max
            return left != right ? left < right : $0 < $1
        }
        let numbers = FileRenamingPlanner.conflictNumbers(
            files: files,
            unitOrder: unitOrder,
            stemKey: { stemKey(Data($0.utf8)) }
        ) { directory in
            directoryEntryNames(directory).flatMap { name -> [String] in
                let stem = Filename.stem(name)
                var keys = [stemKey(stem)]
                // Application packets reserve their media stem as well:
                // `name.JPG.xmp` must prevent assigning `name` to a new family.
                if String(decoding: Filename.suffix(name), as: UTF8.self)
                    .lowercased() == ".xmp" {
                    let mediaExtension = String(decoding:
                        Filename.suffix(stem).dropFirst(),
                        as: UTF8.self
                    ).lowercased()
                    if FolderScanner.recognizedExtensions.contains(mediaExtension) {
                        keys.append(stemKey(Filename.stem(stem)))
                    }
                }
                return keys
            }
        }
        var numberedFiles = 0
        for (index, item) in selectedItems.enumerated() {
            guard let number = numbers[units.find(index)],
                  let base = baseNames[index] ?? nil else { continue }
            baseNames[index] = FileRenamingPlanner.numberedBaseName(
                base,
                number: number.number,
                width: number.width
            )
            numberedFiles += item.individualFiles.count
        }
        return numberedFiles
    }

    /// Exact entry names of one folder. An unreadable folder yields none;
    /// every planned target is still checked before it is reserved.
    private static func directoryEntryNames(
        _ directory: XMPExactFileSystemPath
    ) -> [Data] {
        guard let stream = directory.withFileSystemRepresentation({
            opendir($0)
        }) else { return [] }
        defer { closedir(stream) }
        var names: [Data] = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: UInt8.self, capacity: length) {
                    Data(bytes: $0, count: length)
                }
            }
            if name == Data(".".utf8) || name == Data("..".utf8) { continue }
            names.append(name)
        }
        return names
    }

    static func relativeParentBytes(
        of file: URL,
        under root: URL
    ) throws -> Data {
        let rootBytes = try XMPExactFileSystemPath(url: root).bytes
        let parentBytes = try XMPExactFileSystemPath(url: file).parent.bytes
        if let relative = XMPExactFileSystemPath.relativeBytes(
            of: parentBytes,
            under: rootBytes
        ) {
            return relative
        }

        // Foundation may list `/var` as `/private/var`. Resolve only after the
        // exact attempt, and only if the root is still the same folder.
        let resolvedRoot = root.resolvingSymlinksInPath()
        guard ExportDestinationValidator.directoriesReferToSameEntry(
                root,
                resolvedRoot
              ) else {
            throw PlannerError.unsafeSourcePath(file)
        }
        let resolvedRootBytes = try XMPExactFileSystemPath(
            url: resolvedRoot
        ).bytes
        let resolvedParentBytes = try XMPExactFileSystemPath(
            url: file.deletingLastPathComponent().resolvingSymlinksInPath()
        ).bytes
        guard let relative = XMPExactFileSystemPath.relativeBytes(
            of: resolvedParentBytes,
            under: resolvedRootBytes
        ) else {
            throw PlannerError.unsafeSourcePath(file)
        }
        return relative
    }

    static func dateFolderLabel(
        _ date: Date,
        granularity: SourceOrganizationDateGranularity
    ) -> String {
        let label: String
        switch granularity {
        case .day: label = AppDateFormat.day(date)
        case .month: label = AppDateFormat.yearAndMonth(date)
        case .year: label = AppDateFormat.year(date)
        }
        return safeFolderComponent(label)
    }

    private static func isValidContainerName(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && value.utf8.count <= 180
            && !value.contains("/")
            && !value.contains(":")
            && !value.contains("\0")
            && isScannerVisibleFolderName(value)
    }

    /// Match the scanner's hidden/package traversal exclusions before moving
    /// originals. Directory-specific UTI lookup distinguishes an .app bundle
    /// from the different regular-file type sharing the same extension.
    static func isScannerVisibleFolderName(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty,
              let type = UTType(filenameExtension: ext, conformingTo: .directory)
        else { return true }
        return !type.conforms(to: .package) && !type.conforms(to: .bundle)
    }

    private static func existingFolderComponents(
        _ relativeParent: Data,
        depth: SourceOrganizationExistingFolderDepth
    ) throws -> [Data] {
        let components = [UInt8](relativeParent)
            .split(separator: UInt8(ascii: "/"))
            .map { Data($0) }
        guard components.allSatisfy({
            !$0.isEmpty && $0 != Data(".".utf8) && $0 != Data("..".utf8)
        }) else { throw PlannerError.invalidExistingFolder }
        guard !components.isEmpty else {
            return [Data("Source Root".utf8)]
        }
        switch depth {
        case .topLevel: return [components[0]]
        case .fullPath: return components
        }
    }

    private static func folderLabel(
        for kind: SourceOrganizationLevelKind,
        item: PhotoItem,
        metadata: PhotoItemMetadataState,
        dateGranularity: SourceOrganizationDateGranularity
    ) -> String {
        switch kind {
        case .existingFolder:
            return "Source Root"
        case .decision:
            switch metadata.decision {
            case .yes: return "Yes"
            case .no: return "No"
            // Portable path recipe: earlier Organize runs created "Undecided"
            // folders, so the UI's "Unmarked" label is not used here (pending Alex).
            case .undecided: return "Undecided"
            case .mixed: return "Mixed"
            }
        case .dateTaken:
            guard let date = item.captureDate else { return "Unknown Date" }
            return dateFolderLabel(date, granularity: dateGranularity)
        case .starRating:
            switch metadata.stars {
            case .unrated: return "Unrated"
            case .stars(let rating):
                return rating == .one ? "1 Star" : "\(rating.count) Stars"
            case .mixed: return "Mixed"
            }
        case .colorLabel:
            switch metadata.color {
            case .none: return "No Color"
            case .label(let label): return label.displayName
            case .mixed: return "Mixed"
            }
        case .camera:
            return item.cameraModel ?? "Unknown Camera"
        case .lens:
            return item.lensModel ?? "Unknown Lens"
        case .fileType:
            return item.fileTypeLabel
        case .mediaType:
            return item.mediaKind.label
        }
    }

    private static func safeFolderComponent(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "∕")
            .replacingOccurrences(of: ":", with: "꞉")
        if result.isEmpty { result = "Unknown" }
        if result == "." || result == ".." { result = "_\(result)" }
        if result.utf8.count > 180 {
            var truncated = ""
            var byteCount = 0
            for character in result {
                let characterBytes = String(character).utf8.count
                guard byteCount + characterBytes <= 180 else { break }
                truncated.append(character)
                byteCount += characterBytes
            }
            result = truncated.isEmpty ? "Unknown" : truncated
        }
        if result.hasPrefix(".") { result = "_" + result }
        if !isScannerVisibleFolderName(result) { result += "_" }
        return result
    }

    private static func collisionKey(
        _ bytes: Data,
        caseSensitive: Bool
    ) -> String {
        if caseSensitive { return bytes.base64EncodedString() }
        return String(decoding: bytes, as: UTF8.self)
            .precomposedStringWithCanonicalMapping
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
    }

    private static func pairedFileKey(_ rawFileID: String, _ jpegFileID: String)
        -> String {
        "\(rawFileID.utf8.count):\(rawFileID)\(jpegFileID)"
    }

    private static func pathsReferToSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = try? FileOperationJournal.captureIdentity(at: lhs),
              let right = try? FileOperationJournal.captureIdentity(at: rhs)
        else { return false }
        return FileOperationJournal.identitiesMatch(
            expected: left,
            actual: right,
            includeStatusChange: true
        )
    }

    private static func displayRelativePath(
        _ bytes: Data,
        under root: Data
    ) -> String {
        let relative = XMPExactFileSystemPath.relativeBytes(of: bytes, under: root) ?? Data()
        return String(decoding: relative.isEmpty ? bytes : relative, as: UTF8.self)
    }

    private static func extensionPacket(
        _ packet: XMPExactFileSystemPath,
        belongsTo media: XMPExactFileSystemPath
    ) -> Bool {
        let packetName = String(
            decoding: packet.lastComponentBytes,
            as: UTF8.self
        ).precomposedStringWithCanonicalMapping.lowercased()
        let mediaName = String(
            decoding: media.lastComponentBytes,
            as: UTF8.self
        ).precomposedStringWithCanonicalMapping.lowercased()
        return packetName == mediaName + ".xmp"
    }

    private static func unsafeExistingDirectory(
        onPathTo directory: XMPExactFileSystemPath,
        under root: XMPExactFileSystemPath
    ) -> XMPExactFileSystemPath? {
        guard let relative = XMPExactFileSystemPath.relativeBytes(of: directory.bytes, under: root.bytes) else {
            return directory
        }
        let components = [UInt8](relative)
            .split(separator: UInt8(ascii: "/"))
        var current = root
        for component in components {
            guard let next = try? current.appending(
                componentBytes: Data(component)
            ) else { return current }
            if !isScannerVisibleFolderName(String(decoding: component, as: UTF8.self)) {
                return next
            }
            if let status = try? DurableFileIO.status(of: next.url) {
                let values = try? next.url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey])
                if (status.st_mode & mode_t(S_IFMT)) != mode_t(S_IFDIR)
                    || values?.isHidden == true || values?.isPackage == true {
                    return next
                }
            }
            current = next
        }
        return nil
    }

    private struct DisjointSet {
        var parents: [Int]

        init(count: Int) {
            parents = Array(0..<count)
        }

        mutating func find(_ value: Int) -> Int {
            if parents[value] != value {
                parents[value] = find(parents[value])
            }
            return parents[value]
        }

        mutating func union(_ lhs: Int, _ rhs: Int) {
            let left = find(lhs)
            let right = find(rhs)
            if left != right { parents[right] = left }
        }
    }
}
