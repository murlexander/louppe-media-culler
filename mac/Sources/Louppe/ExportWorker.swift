import Darwin
import CryptoKit
import Foundation

/// Filesystem-only Export implementation, CleanUpWorker's shape: it owns no
/// UI state and creates a fresh FileManager inside each call. Copy duplicates
/// files and never touches originals. Copy and Move both reserve one shared
/// collision suffix per photo, so RAW+JPEG partners keep matching basenames.
/// A partial pair failure is rolled back; the result reports if rollback
/// itself also failed.
enum ExportWorker {
    typealias Progress = CleanUpWorker.Progress
    /// Transfer progress is intentionally independent from the worker's
    /// per-file progress callback. The latter remains available to the
    /// file-operation safety tests and to callers that need physical-file
    /// boundaries; the export UI should reflect the amount of data moved.
    typealias ByteProgress = @Sendable (_ completedBytes: Int64, _ totalBytes: Int64) -> Void
    typealias FileCopier = @Sendable (_ source: URL, _ destination: URL) throws -> Void

    struct CopyResult: Sendable {
        let copiedFiles: Int
        /// Photos for which at least one member could not be copied. Any
        /// members already copied for that photo were removed again.
        let failedPhotos: Int
        /// Photos whose partial destination copy could not be removed fully.
        let inconsistentPhotos: Int
        /// The photographer stopped Copy. Photos completed before cancellation
        /// remain at the destination; the in-progress photo is rolled back.
        let cancelled: Bool
        /// Why Copy stopped. A missing reason while `cancelled` is true is
        /// retained explicitly so the UI and diagnostic log never mislabel an
        /// unexplained interruption as an intentional photographer action.
        let cancellationReason: CopyCancellationReason?
        /// The operation was stopped because its durable recovery checkpoint
        /// could not be updated.
        let journalFailure: Bool
        /// An active journal remains and must reconcile the interrupted
        /// operation before another file operation starts. Verified staged or
        /// completed copies are preserved; Move still restores its source state.
        let requiresRecovery: Bool
        /// A concise, user-facing reason for the first failure in the batch.
        let failureMessage: String?
        let xmpSummary: XMPResultSummary?
    }

    enum CopyCancellationReason: Equatable, Sendable {
        /// The photographer confirmed the Stop Copying prompt.
        case userConfirmed
        /// A caller stopped the worker without recording a reason. This is an
        /// app defect worth surfacing, never an assumption about the card.
        case unrecorded

        var userMessage: String {
            switch self {
            case .userConfirmed:
                return L10n.text("You chose to stop copying.")
            case .unrecorded:
                return L10n.text("Copy stopped without a recorded reason. Send Alex the diagnostic log with this report.")
            }
        }
    }

    struct MoveResult: Sendable {
        /// Photos whose files *all* reached the destination — SessionStore
        /// drops exactly these ids from the session.
        let movedItemIDs: [String]
        let movedFiles: Int
        /// Photos rolled back and left untouched in the source folder.
        let failedPhotos: Int
        /// Rollback also failed — a pair may be split across both folders.
        let inconsistentPhotos: Int
        let journalFailure: Bool
        let requiresRecovery: Bool
        let failureMessage: String?
        let xmpSummary: XMPResultSummary?
        /// Exact destination identities verified by this worker. Undo must
        /// retain these receipts rather than adopt a later occupant by name.
        var completedFileIdentities: [Data: FileOperationJournal.FileIdentity] = [:]
    }

    struct XMPResultSummary: Equatable, Sendable {
        var mediaFiles = 0
        var created = 0
        var updated = 0
        var alreadyCurrent = 0
        var copiedUnchanged = 0
        var unsupported = 0
        var skipped = 0
        var conflicts = 0
        var failed = 0

        init(plan: XMPExportPreparedPlan) {
            for family in plan.issueFamilies {
                if family.category == .unsupportedMedia {
                    unsupported += 1
                } else if family.category.isConflict {
                    conflicts += 1
                } else if family.category.isFailure {
                    failed += 1
                } else {
                    skipped += 1
                }
            }
        }

        mutating func record(_ file: PlannedFile) {
            switch file.role {
            case .media:
                mediaFiles += 1
            case .applicationXMP:
                copiedUnchanged += 1
            case .preparedXMP:
                switch file.xmpCategory {
                case .create: created += 1
                case .update: updated += 1
                case .alreadyCurrent: alreadyCurrent += 1
                default: skipped += 1
                }
            case .retiredXMPSource:
                break
            }
        }

        /// Families the collision planner could not name. Their media still
        /// exports; only the shared packet is left behind.
        mutating func recordUnplannedFamilies(_ count: Int) {
            skipped += count
        }

        mutating func recordFailures(in items: some Sequence<PlannedItem>) {
            failed += items.reduce(0) { count, item in
                count + item.files.count(where: {
                    $0.role == .preparedXMP
                        || $0.role == .applicationXMP
                })
            }
        }
    }

    struct PlannedFile: Sendable, Equatable {
        let source: URL
        let target: URL
        let scannedIdentity: FileOperationJournal.FileIdentity?
        /// Scan-time size used when an older identity omitted its logical
        /// size. It is display-only; filesystem identity remains the safety
        /// authority for every operation.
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

        /// Bytes that reach the photographer's chosen destination. The
        /// retired source XMP packet is an internal Move safety step, not part
        /// of the requested export, so it must not distort visible progress.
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
        /// exports without it. The result reports these as skipped instead of
        /// quietly dropping packets the preflight already counted.
        let unplannedSidecarFamilyCount: Int

        init(items: [PlannedItem], unplannedSidecarFamilyCount: Int = 0,
             destinationBindings: [DurableFileIO.DirectoryBinding] = []) {
            self.destinationBindings = destinationBindings
            self.items = items
            self.unplannedSidecarFamilyCount = unplannedSidecarFamilyCount
        }

        var totalFiles: Int { items.reduce(0) { $0 + $1.files.count } }

        var totalTransferBytes: Int64 {
            items.reduce(into: Int64(0)) { total, item in
                for file in item.files {
                    let (sum, overflowed) = total.addingReportingOverflow(
                        file.transferByteCount
                    )
                    total = overflowed ? Int64.max : sum
                }
            }
        }

        func photoCount(from itemOffset: Int) -> Int {
            guard itemOffset < items.count else { return 0 }
            return items[itemOffset...].reduce(0) {
                $0 + $1.movedItemIDs.count
            }
        }
    }

    /// A cross-thread cancellation signal owned by ExportManager. It is used
    /// only for Copy: Move must finish or roll back before session state can
    /// safely change.
    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var storedReason: CopyCancellationReason?

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return storedReason != nil
        }

        var reason: CopyCancellationReason? {
            lock.lock()
            defer { lock.unlock() }
            return storedReason
        }

        /// The first request is the immutable cancellation authority. Keeping
        /// it immutable lets the result identify exactly what stopped Copy.
        @discardableResult
        func request(_ reason: CopyCancellationReason) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard storedReason == nil else { return false }
            storedReason = reason
            return true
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
        destinationEntryExists: (URL) -> Bool = pathEntryExists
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

    static func copy(
        _ items: [PhotoItem],
        to destination: URL,
        xmpPlan: XMPExportPreparedPlan? = nil,
        preparedPlan: Plan? = nil,
        destinationBinding: DurableFileIO.DirectoryBinding? = nil,
        journalDirectory: URL? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        cancellationReason: @escaping @Sendable () -> CopyCancellationReason? = { nil },
        fileCopier: FileCopier? = nil,
        afterStagedFile: (Int) -> Void = { _ in },
        progress: @escaping Progress,
        byteProgress: @escaping ByteProgress = { _, _ in }
    ) -> CopyResult {
        let fm = FileManager()
        var xmpSummary = xmpPlan.map(XMPResultSummary.init(plan:))
        let plan: Plan
        do {
            plan = try preparedPlan ?? makePlan(
                    for: items,
                    in: destination,
                    xmpPlan: xmpPlan,
                    mode: .copy,
                    destinationBinding: destinationBinding,
                    isCancelled: isCancelled
                )
        } catch is CancellationError {
            return CopyResult(
                copiedFiles: 0, failedPhotos: 0, inconsistentPhotos: 0,
                cancelled: true,
                cancellationReason: cancellationReason() ?? .unrecorded,
                journalFailure: false, requiresRecovery: false,
                failureMessage: nil, xmpSummary: xmpSummary
            )
        } catch {
            return CopyResult(
                copiedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                cancelled: false,
                cancellationReason: nil,
                journalFailure: true,
                requiresRecovery: false,
                failureMessage: copyFailureMessage(
                    for: error,
                    phase: .planning
                ),
                xmpSummary: xmpSummary
            )
        }
        if preparedPlan != nil,
           !confirmedPlanTargetsRemainAvailable(plan) {
            return CopyResult(
                copiedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                cancelled: false,
                cancellationReason: nil,
                journalFailure: false,
                requiresRecovery: false,
                failureMessage: L10n.text("A destination name was claimed after confirmation. Review and confirm a fresh export plan."),
                xmpSummary: xmpSummary
            )
        }
        xmpSummary?.recordUnplannedFamilies(plan.unplannedSidecarFamilyCount)
        guard plan.items.allSatisfy({ item in
            item.files.allSatisfy { $0.scannedIdentity != nil }
        }) else {
            return CopyResult(
                copiedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                cancelled: false,
                cancellationReason: nil,
                journalFailure: true,
                requiresRecovery: false,
                failureMessage: L10n.text("One or more source files could not be verified before copying"),
                xmpSummary: xmpSummary
            )
        }
        let boundDirectories: [Data: DurableFileIO.BoundDirectory]
        do {
            var directories: [Data: DurableFileIO.BoundDirectory] = [:]
            for file in plan.items.flatMap(\.files) {
                let parentPath = try XMPExactFileSystemPath(url: file.target).parent
                let parent = parentPath.url
                let key = parentPath.bytes
                if directories[key] != nil { continue }
                let binding = try plan.destinationBindings.first {
                    FileOperationJournal.exactPathsEqual($0.url, parent)
                } ?? DurableFileIO.DirectoryBinding(url: parent)
                try ExportDestinationValidator.requireCollisionSafePublication(at: binding)
                directories[key] = try DurableFileIO.BoundDirectory(binding)
            }
            boundDirectories = directories
        } catch {
            return CopyResult(copiedFiles: 0, failedPhotos: items.count,
                inconsistentPhotos: 0, cancelled: false, cancellationReason: nil,
                journalFailure: false, requiresRecovery: false,
                failureMessage: error.localizedDescription, xmpSummary: xmpSummary)
        }
        let inFileCopy = InFileCopyMonitor(isCancelled: isCancelled)
        let protectedCopier: @Sendable (URL, URL, FileOperationJournal.FileIdentity, Bool) throws -> Void = { source, temporary, identity, flushes in
            let key = try XMPExactFileSystemPath(url: temporary).parent.bytes
            guard let directory = boundDirectories[key] else {
                throw DurableFileIO.DestinationChanged()
            }
            try directory.binding.requireCurrentPath()
            if let fileCopier { // Fault injection for the existing worker tests.
                try fileCopier(source, temporary)
                try directory.binding.requireCurrentPath()
                // Injected copiers write through pathnames, so flush their
                // result and its name here. The production copier returns
                // with both durable.
                try DurableFileIO.syncFile(at: temporary, fullSync: true)
                try DurableFileIO.syncDirectory(temporary.deletingLastPathComponent(), fullSync: true)
            } else {
                // Report bytes within a large file and honor a confirmed
                // Stop between writes instead of after the whole file.
                try directory.copy(from: source, to: temporary,
                                   expectedSourceIdentity: identity,
                                   flushes: flushes,
                                   progress: inFileCopy.report)
            }
        }
        let writer: FileOperationJournal.Writer
        do {
            writer = try FileOperationJournal.start(
                kind: .exportCopy,
                seeds: plan.items.flatMap { item in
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
                },
                directory: journalDirectory
            )
        } catch {
            return CopyResult(
                copiedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                cancelled: false,
                cancellationReason: nil,
                journalFailure: true,
                requiresRecovery:
                    FileOperationJournal.errorRequiresRecovery(error),
                failureMessage: copyFailureMessage(
                    for: error,
                    phase: .safetyRecord
                ),
                xmpSummary: xmpSummary
            )
        }
        let byteReporter = ThrottledByteProgress(
            total: plan.totalTransferBytes,
            callback: byteProgress
        )
        let job = TransferJob(
            plan: plan, writer: writer, xmpSummary: xmpSummary,
            reporter: ThrottledProgress(total: plan.totalFiles, callback: progress),
            byteReporter: byteReporter,
            undoFile: { rollbackCopy($0, temporary: writer.temporaryURL(at: $0.index), fileManager: fm) }
        )
        var copied = 0
        var cancelled = false
        var observedCancellationReason: CopyCancellationReason?

        // Batches need every flush involved to be APFS's: only there does one
        // cover all that was written out before it. Anything else goes file by file.
        let volumes = Set(boundDirectories.values.map { DurableFileIO.apfsVolume(of: $0.binding.url) })
        let batchVolume = volumes.count == 1 && DurableFileIO.apfsVolume(of: writer.token.directory) != nil
            ? volumes.first ?? nil : nil
        func bytesInBatch(_ item: PlannedItem) -> Int64? {
            guard let batchVolume else { return nil }
            var bytes: Int64 = 0
            for file in item.files {
                if file.preparedContents == nil {
                    var status = Darwin.stat()
                    guard CameraFolder.containing(file.source) == nil,
                          let volume = DurableFileIO.apfsVolume(of: file.source),
                          file.source.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &status) } ?? -1 }) == 0
                    else { return nil }
                    if volume == batchVolume, DurableFileIO.isClonable(status) { continue }
                }
                bytes += file.transferByteCount
            }
            return bytes
        }

        func stop(at position: Int) {
            cancelled = true
            observedCancellationReason = cancellationReason() ?? .unrecorded
            job.giveUp(position, endsJob: true, stopped: true)
        }

        func recordFailed(_ error: Error, _ position: Int) {
            job.failureMessage = job.failureMessage ?? copyFailureMessage(for: error, phase: .safetyRecord)
        }

        func copyFailed(_ error: Error, _ position: Int) {
            if case SourceReconnectError.cancelled = error { return stop(at: position) }
            // A confirmed Stop interrupted this file's data copy. Its partial is
            // recorded and removed exactly like any other incomplete copy.
            if error is DurableFileIO.CopyStopped { return stop(at: position) }
            job.failureMessage = job.failureMessage ?? copyFailureMessage(for: error, phase: .readingSource)
            job.giveUp(position, endsJob: isUnavailableSourceError(error))
        }

        func publishFailed(_ error: Error, _ position: Int, temporary: URL) {
            job.failureMessage = job.failureMessage ?? copyFailureMessage(for: error, phase: .publishingDestination)
            let file = job.files[position].file
            if let identity = job.files[position].identity {
                let reconciled = reconcileExportRename(
                    expectedIdentity: identity,
                    source: temporary,
                    destination: file.target,
                    sourceLocation: .temporary(temporary),
                    destinationLocation: .destination
                )
                job.files[position].location = reconciled.location
                job.files[position].identity = reconciled.identity
            } else {
                job.files[position].location = .ambiguous
            }
            job.giveUp(position)
        }

        var next = 0
        while next < job.end {
            let (photos, steps) = job.begin(at: next, sharedBytes: bytesInBatch)
            next = photos.upperBound
            // Resolved up front; a file without them fails when its turn comes.
            let temporaries = job.files.map { writer.temporaryURL(at: $0.index) }
            let directories = job.files.map { file in
                (try? XMPExactFileSystemPath(url: file.file.target).parent.bytes).flatMap { boundDirectories[$0] }
            }
            /// One flush for the folders these files are in.
            func flush(_ positions: [Int]) throws {
                var folders: [DurableFileIO.BoundDirectory] = []
                for case let directory? in positions.map({ directories[$0] })
                where !folders.contains(where: { $0 === directory }) { folders.append(directory) }
                try DurableFileIO.BoundDirectory.flush(folders)
            }

            for step in steps {
                let isBatch = step.count > 1

                for position in step where job.isLive(position) {
                    if isCancelled() {
                        stop(at: position)
                    } else if temporaries[position] == nil {
                        job.journalFailure = true
                        job.failureMessage = job.failureMessage
                            ?? L10n.text("Louppe could not resolve its protected temporary copy path")
                        job.giveUp(position, endsJob: true)
                    } else if directories[position] == nil {
                        job.failureMessage = DurableFileIO.DestinationChanged().localizedDescription
                        job.giveUp(position)
                    }
                }
                job.record(.started, step, check: { position in
                    try directories[position]?.binding.requireCurrentPath()
                    return nil
                }, failed: recordFailed)

                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position], let directory = directories[position] else { continue }
                    // Stop takes effect before each new copy.
                    if isBatch, isCancelled() {
                        stop(at: position)
                        break
                    }
                    let file = job.files[position].file
                    let fileIndex = job.files[position].index
                    do {
                        if let preparedContents = file.preparedContents {
                            try writer.requireUnchangedSource(at: fileIndex)
                            try directory.write(preparedContents, to: temporary, syncsEntry: true, flushes: !isBatch)
                        } else {
                            let limit = file.transferByteCount
                            inFileCopy.onBytes = { copied in
                                byteReporter.setInFlight(copied, limit: limit)
                            }
                            defer { inFileCopy.onBytes = nil }
                            try copySourceWithReconnectRetry(
                                writer: writer,
                                fileIndex: fileIndex,
                                source: file.source,
                                temporary: temporary,
                                isCancelled: isCancelled,
                                fileCopier: { [identity = writer.plan.files[fileIndex].identity] source, temporary in
                                    try protectedCopier(source, temporary, identity, !isBatch)
                                }
                            )
                        }
                        // A lone file is durable by now, name included; a batch
                        // is flushed below. Either way it is before the staged
                        // checkpoint that names it.
                        job.files[position].location = .temporary(temporary)
                        let written = try FileOperationJournal
                            .captureIdentity(at: temporary)
                        job.files[position].identity = written
                        job.files[position].lock = try FileOperationJournal.setLock(0, onCopy: temporary, identity: written)
                        if job.files[position].lock != 0 {
                            job.files[position].identity = try verifiedIdentity(matching: written, at: temporary)
                        }
                        if file.preparedContents != nil {
                            try writer.requirePreparedContent(
                                at: fileIndex,
                                fileURL: temporary
                            )
                        } else {
                            // Detect an in-place source rewrite that raced with
                            // the copy. Rollback removes a duplicate only after
                            // proving both files remain byte-for-byte equal.
                            try requireSourceAfterReconnect(
                                writer: writer,
                                fileIndex: fileIndex,
                                source: file.source,
                                allowCancellation: false,
                                isCancelled: isCancelled
                            )
                        }
                        byteReporter.advance(by: file.transferByteCount)
                        job.files[position].countsBytes = true
                    } catch {
                        if (try? directory.binding.requireCurrentPath()) == nil {
                            // A pathname can no longer identify our created file.
                            // Preserve the record; never adopt a replacement.
                            job.files[position].location = .ambiguous
                        } else if case .none = job.files[position].location,
                           pathEntryExists(temporary) {
                            // `copyItem` may leave a partial regular file when
                            // it throws. Record that exact inode before doing
                            // anything else so rollback can remove only the
                            // operation-created artifact, never a late file
                            // that merely appears at the same pathname.
                            do {
                                let partialIdentity = try FileOperationJournal
                                    .captureIdentity(at: temporary)
                                try writer.mark(
                                    .started,
                                    fileAt: fileIndex,
                                    identityAt: temporary,
                                    expectedIdentity: partialIdentity,
                                    includeStatusChange: false
                                )
                                job.files[position].location = .temporary(temporary)
                                job.files[position].identity = partialIdentity
                                job.files[position].isIncompleteCopy = true
                            } catch {
                                job.journalFailure = true
                                job.files[position].location = .ambiguous
                            }
                        }
                        byteReporter.clearInFlight()
                        copyFailed(error, position)
                    }
                }
                if isBatch {
                    let copies = job.live(step)
                    do { try flush(copies) } catch {
                        for position in copies where job.isLive(position) { copyFailed(error, position) }
                    }
                }

                job.record(.staged, step, check: { position in
                    guard let identity = job.files[position].identity, let temporary = temporaries[position] else {
                        throw ExportWorkerError.missingTouchedIdentity
                    }
                    try requireIdentity(
                        identity,
                        at: temporary,
                        includeStatusChange: false
                    )
                    if job.files[position].file.preparedContents != nil {
                        try writer.requirePreparedContent(
                            at: job.files[position].index,
                            fileURL: temporary
                        )
                    }
                    return (temporary, identity, false)
                }, failed: recordFailed)
                for position in job.live(step) { afterStagedFile(job.files[position].index) }

                /// The file under its final name is still the one that was staged.
                func confirmPublished(_ position: Int) throws {
                    guard let identity = job.files[position].identity else {
                        throw ExportWorkerError.missingTouchedIdentity
                    }
                    let file = job.files[position].file
                    job.files[position].identity = try verifiedIdentity(
                        matching: identity,
                        at: file.target
                    )
                    if file.preparedContents != nil {
                        try writer.requirePreparedContent(
                            at: job.files[position].index,
                            fileURL: file.target
                        )
                    }
                }
                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position], let directory = directories[position] else { continue }
                    do {
                        guard let identity = job.files[position].identity else {
                            throw ExportWorkerError.missingTouchedIdentity
                        }
                        try requireIdentity(
                            identity,
                            at: temporary,
                            includeStatusChange: false
                        )
                        // `publish` renames inside the held destination
                        // folder, which the temporary always shares. A lone
                        // file's folder is flushed before it returns.
                        try directory.publish(from: temporary, to: job.files[position].file.target, flushes: !isBatch)
                        job.files[position].location = .destination
                        if !isBatch { try confirmPublished(position) }
                    } catch { publishFailed(error, position, temporary: temporary) }
                }
                if isBatch {
                    let published = job.live(step)
                    let flushed = Result { try flush(published) }
                    for position in published where job.isLive(position) {
                        guard let temporary = temporaries[position] else { continue }
                        do {
                            try flushed.get()
                            try directories[position]?.requireCurrentPath()
                            try confirmPublished(position)
                        } catch { publishFailed(error, position, temporary: temporary) }
                    }
                }

                for position in step where job.isLive(position) {
                    // The source was revalidated after copyItem and before
                    // the durable staged checkpoint. Do not consult it again:
                    // an HDD can be ejected after a valid copy has completed,
                    // and that must not turn success into destructive rollback.
                    job.record(.completed, [position], check: { position in
                        guard let identity = job.files[position].identity else {
                            throw ExportWorkerError.missingTouchedIdentity
                        }
                        let target = job.files[position].file.target
                        try requireIdentity(
                            identity,
                            at: target,
                            includeStatusChange: false
                        )
                        return (target, identity, false)
                    }, failed: recordFailed)
                    guard job.isLive(position) else { continue }
                    job.files[position].isReported = true
                    job.reporter.advance()
                }
            }

            for file in job.live(Array(job.files.indices)).map({ job.files[$0] }) {
                copied += 1
                // Last, so rollback never meets a lock. As in any system copy, a
                // volume that can't keep the lock doesn't fail the copy.
                if file.lock != 0, let identity = file.identity {
                    _ = try? FileOperationJournal.setLock(file.lock, onCopy: file.file.target, identity: identity)
                }
                job.xmpSummary?.record(file.file)
            }
        }
        if !cancelled { job.reporter.finish() }
        if !cancelled, job.failedPhotos == 0, job.inconsistentPhotos == 0,
           !job.journalFailure {
            byteReporter.finish()
        }
        let journalFinalized = FileOperationJournal.finalize(
            writer,
            operationIsConsistent: job.inconsistentPhotos == 0
        )
        if !journalFinalized {
            job.journalFailure = true
            job.failureMessage = job.failureMessage
                ?? L10n.text("Louppe could not seal the completed file-safety record")
        }
        return CopyResult(
            copiedFiles: copied,
            failedPhotos: job.failedPhotos,
            inconsistentPhotos: job.inconsistentPhotos,
            cancelled: cancelled,
            cancellationReason: observedCancellationReason,
            journalFailure: job.journalFailure,
            requiresRecovery: job.inconsistentPhotos > 0 || !journalFinalized,
            failureMessage: job.failureMessage,
            xmpSummary: job.xmpSummary
        )
    }

    static func move(
        _ items: [PhotoItem],
        to destination: URL,
        xmpPlan: XMPExportPreparedPlan? = nil,
        preparedPlan: Plan? = nil,
        destinationBinding: DurableFileIO.DirectoryBinding? = nil,
        journalDirectory: URL? = nil,
        journalKind: FileOperationJournal.Kind = .exportMove,
        directorySyncPolicy: DurableFileIO.DirectorySyncPolicy = .required,
        renameStrategy: DurableFileIO.NoOverwriteRenameStrategy =
            .exclusivePOSIX,
        prepareDestinationDirectories: @escaping () throws -> Void = {},
        sourceFolderIdentity: SessionPersistence.SourceFolderIdentity? = nil,
        afterMoveDirectoriesOpened: () -> Void = {},
        beforeXMPSourceRetirement: () throws -> Void = {},
        progress: @escaping Progress,
        byteProgress: @escaping ByteProgress = { _, _ in }
    ) -> MoveResult {
        var xmpSummary = xmpPlan.map(XMPResultSummary.init(plan:))
        // Defense in depth: the dialog preflight explains this limitation,
        // while the worker independently refuses any caller that would make
        // FileManager perform an implicit, uncheckpointed copy/delete move.
        guard journalKind != .exportMove
                || ExportDestinationValidator.moveCanUseAtomicRename(
                    items: items,
                    destination: destination
                ) else {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: false,
                requiresRecovery: false,
                failureMessage: L10n.text("Move requires the source and destination to be on the same storage volume"),
                xmpSummary: xmpSummary
            )
        }
        let fm = FileManager()
        let sourceFiles = items.flatMap(\.individualFiles)
        let sourcePathPairs = sourceFiles.compactMap { file in
            FileOperationJournal.exactPathBytes(for: file.url).map {
                ($0, file)
            }
        }
        let sourceFilesByPath = Dictionary(
            sourcePathPairs,
            uniquingKeysWith: { first, _ in first }
        )
        guard sourcePathPairs.count == sourceFiles.count,
              sourceFilesByPath.count == sourceFiles.count else {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery: false,
                failureMessage: L10n.text("Louppe could not preserve the exact source paths safely"),
                xmpSummary: xmpSummary
            )
        }
        let plan: Plan
        do {
            plan = try preparedPlan ?? makePlan(
                    for: items,
                    in: destination,
                    xmpPlan: xmpPlan,
                    mode: .move,
                    destinationBinding: destinationBinding
                )
        } catch {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery: false,
                failureMessage: copyFailureMessage(
                    for: error,
                    phase: .planning
                ),
                xmpSummary: xmpSummary
            )
        }
        if preparedPlan != nil,
           !confirmedPlanTargetsRemainAvailable(plan) {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: false,
                requiresRecovery: false,
                failureMessage: L10n.text("A destination name was claimed after confirmation. Review and confirm a fresh export plan."),
                xmpSummary: xmpSummary
            )
        }
        xmpSummary?.recordUnplannedFamilies(plan.unplannedSidecarFamilyCount)
        guard plan.items.allSatisfy({ item in
            item.files.allSatisfy { $0.scannedIdentity != nil }
        }) else {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery: false,
                failureMessage: L10n.text("One or more source files could not be verified before moving"),
                xmpSummary: xmpSummary
            )
        }
        // Source Organization/Rename owns its separately probed ExFAT
        // fallback. Ordinary Export Move needs the same exclusive publication
        // contract as Copy and must refuse unsupported folders before journaling.
        if journalKind == .exportMove {
            do {
                var checkedParents = Set<Data>()
                for file in plan.items.flatMap(\.files) {
                    let parent = try XMPExactFileSystemPath(url: file.target).parent
                    guard checkedParents.insert(parent.bytes).inserted else { continue }
                    let binding = try plan.destinationBindings.first {
                        FileOperationJournal.exactPathsEqual($0.url, parent.url)
                    } ?? DurableFileIO.DirectoryBinding(url: parent.url)
                    try ExportDestinationValidator.requireCollisionSafePublication(at: binding)
                }
            } catch {
                return MoveResult(
                    movedItemIDs: [], movedFiles: 0, failedPhotos: items.count,
                    inconsistentPhotos: 0, journalFailure: false,
                    requiresRecovery: false, failureMessage: error.localizedDescription,
                    xmpSummary: xmpSummary
                )
            }
        }
        let writer: FileOperationJournal.Writer
        do {
            for binding in plan.destinationBindings { try binding.requireCurrentPath() }
            writer = try FileOperationJournal.start(
                kind: journalKind,
                seeds: plan.items.flatMap { item in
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
                },
                directory: journalDirectory
            )
        } catch {
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery:
                    FileOperationJournal.errorRequiresRecovery(error),
                failureMessage: copyFailureMessage(
                    for: error,
                    phase: .safetyRecord
                ),
                xmpSummary: xmpSummary
            )
        }
        var sourceRootDirectory: DurableFileIO.BoundDirectory?
        var preparedDirectoryBindings: [Data: DurableFileIO.DirectoryBinding] = [:]
        do {
            try prepareDestinationDirectories()
            if sourceFolderIdentity != nil {
                let root = try DurableFileIO.BoundDirectory(.init(url: destination))
                sourceRootDirectory = root
                // Freeze every ancestor after creation, before moving any file.
                // Keep only identities here; descriptors stay bounded to the
                // source root and the current file even for large plans.
                for file in plan.items.flatMap(\.files) {
                    for url in [file.source, file.target] {
                        let parent = try XMPExactFileSystemPath(url: url).parent
                        if preparedDirectoryBindings[parent.bytes] != nil { continue }
                        let directory = try root.openDescendantDirectory(at: parent.url)
                        for binding in directory.pathBindings {
                            let key = try XMPExactFileSystemPath(url: binding.url).bytes
                            if let prior = preparedDirectoryBindings[key], prior != binding {
                                throw DurableFileIO.DestinationChanged()
                            }
                            preparedDirectoryBindings[key] = binding
                        }
                    }
                }
            }
            for binding in plan.destinationBindings {
                try binding.requireCurrentPath()
            }
            if let sourceFolderIdentity,
               !sourceFolderIdentity.matches(folder: destination) {
                throw DurableFileIO.DestinationChanged()
            }
        } catch {
            let journalFinalized = FileOperationJournal.finalize(
                writer,
                operationIsConsistent: true
            )
            return MoveResult(
                movedItemIDs: [],
                movedFiles: 0,
                failedPhotos: items.count,
                inconsistentPhotos: 0,
                journalFailure: !journalFinalized,
                requiresRecovery: !journalFinalized,
                failureMessage: L10n.text("No photos were moved. \(error.localizedDescription)"),
                xmpSummary: xmpSummary
            )
        }
        let byteReporter = ThrottledByteProgress(
            total: plan.totalTransferBytes,
            callback: byteProgress
        )
        let job = TransferJob(
            plan: plan, writer: writer, xmpSummary: xmpSummary,
            reporter: ThrottledProgress(total: plan.totalFiles, callback: progress),
            byteReporter: byteReporter,
            // Puts a partially moved photo back exactly where it came from. If a
            // folder was moved meanwhile, its paths lead nowhere, but the folders
            // held open since the rename still reach the original.
            undoFile: { touched in
                guard touched.file.role != .preparedXMP else {
                    return rollbackCopy(touched, temporary: writer.temporaryURL(at: touched.index), fileManager: fm)
                }
                func refreshSource() -> Bool {
                    guard touched.needsSourceIdentityRefresh else { return true }
                    guard let sourcePath = FileOperationJournal.exactPathBytes(for: touched.file.source),
                          let sourceFile = sourceFilesByPath[sourcePath] else { return false }
                    return (try? sourceFile.refreshScannedIdentityFromDisk()) != nil
                }
                if rollbackMove(
                    touched,
                    fileManager: fm,
                    directorySyncPolicy: directorySyncPolicy,
                    renameStrategy: renameStrategy
                ), refreshSource() { return true }
                guard renameStrategy == .exclusivePOSIX, let folders = touched.folders,
                      let temporary = writer.temporaryURL(at: touched.index),
                      let planned = try? writer.plannedIdentity(at: touched.index),
                      folders.source.takeBack(
                          touched.file.source, identity: planned,
                          from: [(folders.temporary, temporary), (folders.target, touched.file.target)],
                          policy: directorySyncPolicy
                      ) else { return false }
                // It is home even if no path leads there now.
                _ = refreshSource()
                return true
            }
        )
        var movedItemIDs: [String] = []
        var movedFiles = 0
        var completedFileIdentities: [Data: FileOperationJournal.FileIdentity] = [:]
        var didOpenMoveDirectories = false

        func openMoveDirectory(for url: URL) throws -> DurableFileIO.BoundDirectory {
            let parent = try XMPExactFileSystemPath(url: url).parent.url
            guard let root = sourceRootDirectory else {
                return try DurableFileIO.BoundDirectory(.init(url: parent))
            }
            let directory = try root.openDescendantDirectory(at: parent)
            for binding in directory.pathBindings {
                let key = try XMPExactFileSystemPath(url: binding.url).bytes
                guard preparedDirectoryBindings[key] == binding else {
                    throw DurableFileIO.DestinationChanged()
                }
            }
            return directory
        }

        // Batches need every flush involved to be APFS's: only there does one
        // cover all that was written out before it. ExFAT, whose renames aren't
        // journaled, and everything else go file by file. So does any drive that
        // can be pulled out: it must never hold more than one hidden original.
        let batchVolume = directorySyncPolicy == .required && renameStrategy == .exclusivePOSIX
            && DurableFileIO.apfsVolume(of: writer.token.directory) != nil
            && DurableFileIO.isInternalDrive(destination)
            ? DurableFileIO.apfsVolume(of: destination) : nil
        func bytesInBatch(_ item: PlannedItem) -> Int64? {
            guard let batchVolume, item.xmpMembership == nil, item.files.allSatisfy({ file in
                // Another drive can be mounted inside the folder.
                file.role == .media && DurableFileIO.apfsVolume(of: file.source) == batchVolume
                    && DurableFileIO.apfsVolume(of: file.target.deletingLastPathComponent()) == batchVolume
            }) else { return nil }
            return 0 // Only names change.
        }

        var saysOriginalsUnchanged = false
        func failed(_ phase: MoveFailurePhase) -> (Error, Int) -> Void {
            { error, position in
                if job.failureMessage == nil { saysOriginalsUnchanged = error is DurableFileIO.DestinationChanged }
                job.failureMessage = job.failureMessage ?? moveFailureMessage(
                    for: error,
                    phase: phase,
                    filename: job.files[position].file.source.lastPathComponent
                )
            }
        }

        var next = 0
        while next < job.end {
            let (photos, steps) = job.begin(at: next, sharedBytes: bytesInBatch)
            next = photos.upperBound
            let temporaries = job.files.map { writer.temporaryURL(at: $0.index) }
            var openDirectories: [Data: DurableFileIO.BoundDirectory] = [:]
            /// These photos open each folder once and hold it until all of them are
            /// done or undone. Every rename checks its folders again.
            func directory(for url: URL) throws -> DurableFileIO.BoundDirectory {
                let key = try XMPExactFileSystemPath(url: url).parent.bytes
                if let open = openDirectories[key] { return open }
                let opened = try openMoveDirectory(for: url)
                openDirectories[key] = opened
                return opened
            }

            for step in steps {
                let isBatch = step.count > 1
                /// One flush for these folders, in the order given.
                func flush(_ directories: [DurableFileIO.BoundDirectory]) throws {
                    var folders: [DurableFileIO.BoundDirectory] = []
                    for directory in directories
                    where !folders.contains(where: { $0 === directory }) { folders.append(directory) }
                    try DurableFileIO.BoundDirectory.flush(folders)
                }

                for position in step where job.isLive(position) {
                    let file = job.files[position].file
                    // "Moving" a file into the folder it already lives in would
                    // only rename the original with a collision suffix.
                    if journalKind == .exportMove,
                       ExportDestinationValidator.directoriesReferToSameEntry(
                           file.source.deletingLastPathComponent(),
                           destination
                       ) {
                        job.giveUp(position)
                    } else if temporaries[position] == nil {
                        job.journalFailure = true
                        job.failureMessage = job.failureMessage
                            ?? L10n.text("Louppe could not reserve a safe temporary path for \(file.source.lastPathComponent).")
                        job.giveUp(position, endsJob: true)
                    }
                }
                job.record(.started, step, check: { _ in nil }, failed: failed(.safetyRecord))

                /// The original under its temporary name, after the rename.
                func confirmStaged(_ position: Int, at temporary: URL) throws {
                    job.files[position].identity = try verifiedIdentity(
                        matching: writer.plannedIdentity(at: job.files[position].index),
                        at: temporary
                    )
                }
                func stagingFailed(_ error: Error, _ position: Int, temporary: URL) {
                    if case .temporary = job.files[position].location {
                        let reconciled = reconcileFirstMoveRename(
                            writer: writer,
                            fileIndex: job.files[position].index,
                            source: job.files[position].file.source,
                            temporary: temporary
                        )
                        job.files[position].location = reconciled.location
                        job.files[position].identity = reconciled.identity
                    }
                    failed(.staging)(error, position)
                    job.giveUp(position)
                }
                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position] else { continue }
                    let file = job.files[position].file
                    let fileIndex = job.files[position].index
                    let item = plan.items[job.files[position].item]
                    let folders: TouchedExportFile.MoveFolders
                    do {
                        // The journal currently puts the temporary beside its
                        // target. Bind all exact parents independently so no
                        // plan-format change can redirect either rename.
                        folders = try (
                            directory(for: file.source),
                            directory(for: temporary),
                            directory(for: file.target)
                        )
                        job.files[position].folders = folders
                        if !didOpenMoveDirectories {
                            didOpenMoveDirectories = true
                            afterMoveDirectoriesOpened()
                        }
                        if position == 0 || job.files[position - 1].item != job.files[position].item {
                            try item.xmpMembership?.validate()
                        }
                        for binding in plan.destinationBindings {
                            try binding.requireCurrentPath()
                        }
                        if let sourceFolderIdentity,
                           !sourceFolderIdentity.matches(folder: destination) {
                            throw DurableFileIO.DestinationChanged()
                        }
                    } catch {
                        failed(.staging)(error, position)
                        job.giveUp(position)
                        continue
                    }
                    if let preparedContents = file.preparedContents {
                        do {
                            if pathEntryExists(file.source) {
                                try writer.requireUnchangedSource(at: fileIndex)
                            } else if file.expectedSourceDigest != nil {
                                throw ExportWorkerError.copiedFileChanged
                            }
                            try folders.temporary.write(
                                preparedContents, to: temporary
                            )
                            job.files[position].location = .temporary(temporary)
                            job.files[position].identity = try FileOperationJournal
                                .captureIdentity(at: temporary)
                            try writer.requirePreparedContent(
                                at: fileIndex,
                                fileURL: temporary
                            )
                        } catch {
                            if case .none = job.files[position].location {
                                do {
                                    try folders.temporary.requireCurrentPath()
                                    if pathEntryExists(temporary) {
                                        let partialIdentity = try FileOperationJournal
                                            .captureIdentity(at: temporary)
                                        try writer.mark(
                                            .started,
                                            fileAt: fileIndex,
                                            identityAt: temporary,
                                            expectedIdentity: partialIdentity,
                                            includeStatusChange: false
                                        )
                                        job.files[position].location = .temporary(temporary)
                                        job.files[position].identity = partialIdentity
                                        job.files[position].isIncompleteCopy = true
                                    }
                                } catch {
                                    job.journalFailure = true
                                    job.files[position].location = .ambiguous
                                }
                            }
                            failed(.staging)(error, position)
                            job.giveUp(position)
                        }
                    } else {
                        do {
                            if file.role == .retiredXMPSource || file.role == .applicationXMP {
                                if file.role == .retiredXMPSource { try beforeXMPSourceRetirement() }
                                var moved = Set<XMPExactFileSystemPath>()
                                for prior in job.files[..<position]
                                where prior.item == job.files[position].item && prior.file.role == .media {
                                    guard case .destination = prior.location,
                                          let identity = prior.identity else {
                                        throw XMPFamilyMembership.Changed()
                                    }
                                    try requireIdentity(identity, at: prior.file.target, includeStatusChange: true)
                                    moved.insert(try XMPExactFileSystemPath(url: prior.file.source))
                                }
                                try item.xmpMembership?.validate(removing: moved)
                                // Also protect hand-built/legacy plans lacking
                                // a reviewed expectation. Any owner forbids retirement.
                                if file.role == .retiredXMPSource, item.xmpMembership == nil,
                                   try XMPFamilyMembership.hasPossibleOwners(
                                    packet: XMPExactFileSystemPath(url: file.source)) {
                                    throw XMPFamilyMembership.Changed()
                                }
                            }
                            try writer.requireUnchangedSource(at: fileIndex)
                            try folders.source.move(
                                file.source, to: temporary,
                                in: folders.temporary,
                                strategy: renameStrategy
                            )
                            job.files[position].location = .temporary(temporary)
                            if !isBatch {
                                try folders.source.syncRename(
                                    to: folders.temporary,
                                    policy: directorySyncPolicy
                                )
                                try folders.source.requireCurrentPath()
                                try folders.temporary.requireCurrentPath()
                            }
                            // Taken at once: the rename changed the file's
                            // status date, and undoing it needs the new one.
                            try confirmStaged(position, at: temporary)
                        } catch { stagingFailed(error, position, temporary: temporary) }
                    }
                }
                if isBatch {
                    // New names first, then the old ones gone, as in `syncRename`.
                    let staged = job.live(step)
                    let folders = staged.compactMap { job.files[$0].folders }
                    let flushed = Result { try flush(folders.map(\.temporary) + folders.map(\.source)) }
                    for position in staged where job.isLive(position) {
                        guard let temporary = temporaries[position] else { continue }
                        do {
                            try flushed.get()
                            try job.files[position].folders?.source.requireCurrentPath()
                            try job.files[position].folders?.temporary.requireCurrentPath()
                            try confirmStaged(position, at: temporary)
                        } catch { stagingFailed(error, position, temporary: temporary) }
                    }
                }

                job.record(.staged, step, check: { position in
                    guard let identity = job.files[position].identity, let temporary = temporaries[position] else {
                        throw ExportWorkerError.missingTouchedIdentity
                    }
                    let isPrepared = job.files[position].file.role == .preparedXMP
                    try requireIdentity(
                        identity,
                        at: temporary,
                        includeStatusChange: !isPrepared
                    )
                    if isPrepared {
                        try writer.requirePreparedContent(
                            at: job.files[position].index,
                            fileURL: temporary
                        )
                    }
                    return (temporary, identity, !isPrepared)
                }, failed: failed(.safetyRecord))

                /// The file under its final name is still the one that was staged.
                func confirmPublished(_ position: Int) throws {
                    guard let identity = job.files[position].identity else {
                        throw ExportWorkerError.missingTouchedIdentity
                    }
                    let file = job.files[position].file
                    job.files[position].identity = try verifiedIdentity(
                        matching: identity,
                        at: file.target
                    )
                    if file.role == .preparedXMP {
                        try writer.requirePreparedContent(
                            at: job.files[position].index,
                            fileURL: file.target
                        )
                    }
                }
                func publishFailed(_ error: Error, _ position: Int, temporary: URL) {
                    if case .destination = job.files[position].location,
                       let identity = job.files[position].identity {
                        let reconciled = reconcileExportRename(
                            expectedIdentity: identity,
                            source: temporary,
                            destination: job.files[position].file.target,
                            sourceLocation: .temporary(temporary),
                            destinationLocation: .destination
                        )
                        job.files[position].location = reconciled.location
                        job.files[position].identity = reconciled.identity
                    } else if job.files[position].identity == nil {
                        job.files[position].location = .ambiguous
                    }
                    failed(.publishing)(error, position)
                    job.giveUp(position)
                }
                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position] else { continue }
                    do {
                        guard let identity = job.files[position].identity else {
                            throw ExportWorkerError.missingTouchedIdentity
                        }
                        try requireIdentity(
                            identity,
                            at: temporary,
                            includeStatusChange: job.files[position].file.role != .preparedXMP
                        )
                        guard let folders = job.files[position].folders else {
                            throw DurableFileIO.DestinationChanged()
                        }
                        try folders.temporary.move(
                            temporary, to: job.files[position].file.target,
                            in: folders.target,
                            strategy: renameStrategy
                        )
                        job.files[position].location = .destination
                        if !isBatch {
                            try folders.temporary.syncRename(
                                to: folders.target,
                                policy: directorySyncPolicy
                            )
                            try folders.temporary.requireCurrentPath()
                            try folders.target.requireCurrentPath()
                        }
                        try confirmPublished(position)
                    } catch { publishFailed(error, position, temporary: temporary) }
                }
                if isBatch {
                    let published = job.live(step)
                    let folders = published.compactMap { job.files[$0].folders }
                    let flushed = Result { try flush(folders.map(\.target) + folders.map(\.temporary)) }
                    for position in published where job.isLive(position) {
                        guard let temporary = temporaries[position] else { continue }
                        do {
                            try flushed.get()
                            try job.files[position].folders?.temporary.requireCurrentPath()
                            try job.files[position].folders?.target.requireCurrentPath()
                            try confirmPublished(position)
                        } catch { publishFailed(error, position, temporary: temporary) }
                    }
                }

                for position in step where job.isLive(position) {
                    job.record(.completed, [position], check: { position in
                        guard let identity = job.files[position].identity else {
                            throw ExportWorkerError.missingTouchedIdentity
                        }
                        let file = job.files[position].file
                        try requireIdentity(
                            identity,
                            at: file.target,
                            includeStatusChange: file.role != .preparedXMP
                        )
                        return (file.target, identity, file.role != .preparedXMP)
                    }, failed: failed(.safetyRecord))
                    guard job.isLive(position) else { continue }
                    job.files[position].countsBytes = true
                    byteReporter.advance(by: job.files[position].file.transferByteCount)
                    job.files[position].isReported = true
                    job.reporter.advance()
                }
            }

            for item in photos {
                let moved = job.live(Array(job.files.indices)).map { job.files[$0] }.filter { $0.item == item }
                guard !moved.isEmpty else { continue }
                let retirementCleanupFailed = moved
                    .filter { $0.file.role == .retiredXMPSource }
                    .contains { touched in
                        !removeRetiredXMPSource(
                            touched,
                            temporary: writer.temporaryURL(at: touched.index)
                        )
                    }
                // Every media file in this item already reached the
                // destination with a durable completed checkpoint, and
                // recovery preserves a completed Move. Report the photos as
                // moved even when only the old source packet could not be
                // retired: withholding their ids would leave the session
                // holding items whose files are gone from the source folder.
                // The stale packet is exactly what launch recovery re-runs.
                movedItemIDs.append(contentsOf: plan.items[item].movedItemIDs)
                movedFiles += moved.count(where: {
                    $0.file.role != .retiredXMPSource
                })
                for touched in moved {
                    job.xmpSummary?.record(touched.file)
                    if journalKind == .renameSource || journalKind == .organizeSource,
                       touched.file.role != .retiredXMPSource,
                       let path = FileOperationJournal.exactPathBytes(for: touched.file.target),
                       let identity = touched.identity {
                        completedFileIdentities[path] = identity
                    }
                }
                if retirementCleanupFailed {
                    job.inconsistentPhotos += 1
                    job.journalFailure = true
                    job.endJob(after: item)
                }
            }
        }
        job.reporter.finish()
        if job.failedPhotos == 0, job.inconsistentPhotos == 0, !job.journalFailure {
            byteReporter.finish()
        }
        let journalFinalized = FileOperationJournal.finalize(
            writer,
            operationIsConsistent: job.inconsistentPhotos == 0
        )
        if !journalFinalized {
            job.journalFailure = true
        }
        return MoveResult(
            movedItemIDs: movedItemIDs,
            movedFiles: movedFiles,
            failedPhotos: job.failedPhotos,
            inconsistentPhotos: job.inconsistentPhotos,
            journalFailure: job.journalFailure,
            requiresRecovery: job.inconsistentPhotos > 0 || !journalFinalized,
            failureMessage: job.inconsistentPhotos > 0 && saysOriginalsUnchanged
                ? L10n.text("Some originals are still in the folder that was moved or disconnected. They come back when it does.")
                : job.failedPhotos > 0 || job.journalFailure
                ? job.failureMessage
                    ?? L10n.text("A source, destination, or file-safety checkpoint became unavailable during the move")
                : nil,
            xmpSummary: job.xmpSummary,
            completedFileIdentities: completedFileIdentities
        )
    }

    /// The files of one job on their way through its phases. A step is one file,
    /// flushed on its own, or a batch: whole photos on APFS whose files share the
    /// flush that ends each phase. Every file keeps the same order either way:
    /// `started` is durable before its first change, the temporary before
    /// `staged`, `staged` before the final rename, and that before `completed`.
    private final class TransferJob {
        /// Bounds what a power cut can leave behind and how long Stop waits.
        static let batchFiles = 32
        static let batchCopiedBytes: Int64 = 64 << 20
        /// A batch of moves holds its folders open; an app may open 256 files.
        static let batchFolders = 16

        let plan: Plan
        let writer: FileOperationJournal.Writer
        let undoFile: (TouchedExportFile) -> Bool
        let byteReporter: ThrottledByteProgress
        var reporter: ThrottledProgress
        var xmpSummary: XMPResultSummary?
        /// The files of the photos being worked on now.
        var files: [TouchedExportFile] = []
        var failedPhotos = 0
        var inconsistentPhotos = 0
        var journalFailure = false
        var failureMessage: String?
        /// Photos from here on are not worked on.
        private(set) var end: Int
        private var givenUp = Set<Int>()
        private var nextFile = 0

        init(plan: Plan, writer: FileOperationJournal.Writer, xmpSummary: XMPResultSummary?,
             reporter: ThrottledProgress, byteReporter: ThrottledByteProgress,
             undoFile: @escaping (TouchedExportFile) -> Bool) {
            self.plan = plan
            self.writer = writer
            self.xmpSummary = xmpSummary
            self.reporter = reporter
            self.byteReporter = byteReporter
            self.undoFile = undoFile
            end = plan.items.count
        }

        /// Takes up the next photos and returns the steps their files go in.
        /// `sharedBytes` is what an item would write in a batch, nil if it can't join one.
        func begin(at first: Int, sharedBytes: (PlannedItem) -> Int64?) -> (photos: Range<Int>, steps: [[Int]]) {
            var last = first, count = 0, bytes: Int64 = 0, folders = Set<Data?>()
            while last < end {
                let item = plan.items[last]
                count += item.files.count
                for file in item.files {
                    folders.insert(try? XMPExactFileSystemPath(url: file.source).parent.bytes)
                    folders.insert(try? XMPExactFileSystemPath(url: file.target).parent.bytes)
                }
                guard count <= Self.batchFiles, folders.count <= Self.batchFolders,
                      let written = sharedBytes(item) else { break }
                bytes += written
                guard bytes <= Self.batchCopiedBytes || last == first else { break }
                last += 1
            }
            let photos = first..<max(last, first + 1)
            files = []
            for item in photos {
                for file in plan.items[item].files {
                    files.append(TouchedExportFile(file: file, item: item, index: nextFile))
                    nextFile += 1
                }
            }
            return (photos, last > first ? [Array(files.indices)] : files.indices.map { [$0] })
        }

        func isLive(_ position: Int) -> Bool {
            files[position].item < end && !givenUp.contains(files[position].item)
        }

        func live(_ step: [Int]) -> [Int] { step.filter(isLive) }

        /// Writes `state` for the step's files. A lone file is recorded by `mark`,
        /// as always; a batch shares the flush. `check` runs right before each record.
        func record(
            _ state: FileOperationJournal.StepState, _ step: [Int],
            check: (Int) throws -> (url: URL, identity: FileOperationJournal.FileIdentity, includeStatusChange: Bool)?,
            failed: (Error, Int) -> Void
        ) {
            var prepared: [(position: Int, mark: FileOperationJournal.Writer.PreparedMark)] = []
            for position in step where isLive(position) {
                files[position].attempted = true
                do {
                    let subject = try check(position)
                    let index = files[position].index
                    if step.count > 1 {
                        prepared.append((position, try writer.prepareMark(
                            state, fileAt: index, identityAt: subject?.url, expectedIdentity: subject?.identity,
                            includeStatusChange: subject?.includeStatusChange ?? true)))
                    } else {
                        try writer.mark(
                            state, fileAt: index, identityAt: subject?.url, expectedIdentity: subject?.identity,
                            includeStatusChange: subject?.includeStatusChange ?? true)
                    }
                } catch { recordFailed(error, position, failed) }
            }
            prepared.removeAll { !isLive($0.position) }
            guard let first = prepared.first else { return }
            do {
                let (count, failure) = try writer.commit(prepared.map(\.mark))
                if let failure { recordFailed(failure, prepared[count].position, failed) }
            } catch { recordFailed(error, first.position, failed) }
        }

        /// Without its record a file can't go on, and neither can the job.
        func recordFailed(_ error: Error, _ position: Int, _ failed: (Error, Int) -> Void) {
            journalFailure = true
            failed(error, position)
            giveUp(position, endsJob: true)
        }

        /// This file failed, or Stop interrupted it: its whole photo goes back.
        /// If that ends the job, so do the photos behind it, which would not have
        /// begun had they gone one by one. They go first, newest first.
        func giveUp(_ position: Int, endsJob: Bool = false, stopped: Bool = false) {
            let item = files[position].item
            givenUp.insert(item)
            if !stopped { countFailure(item) }
            if endsJob { endJob(after: item, stopped: stopped) }
            let result = undo(item)
            if !stopped { reporter.advance(by: files.count { $0.item == item && !$0.isReported }) }
            if !result.restored { inconsistentPhotos += 1 }
            if !endsJob, !result.restored || !result.recorded { endJob(after: item, stopped: false) }
        }

        /// The job goes no further than `item`.
        func endJob(after item: Int, stopped: Bool = false) {
            for later in (item + 1..<max(end, item + 1)).reversed() where givenUp.insert(later).inserted {
                if !stopped { countFailure(later) }
                if !undo(later).restored { inconsistentPhotos += 1 }
            }
            end = min(end, item + 1)
        }

        private func countFailure(_ item: Int) {
            xmpSummary?.recordFailures(in: CollectionOfOne(plan.items[item]))
            failedPhotos += plan.items[item].movedItemIDs.count
        }

        private func undo(_ item: Int) -> (restored: Bool, recorded: Bool) {
            var restored = true, recorded = true
            for position in files.indices.reversed() where files[position].item == item && files[position].attempted {
                guard undoFile(files[position]) else {
                    restored = false
                    continue
                }
                if files[position].countsBytes {
                    byteReporter.retract(by: files[position].file.transferByteCount)
                }
                if (try? writer.mark(.rolledBack, fileAt: files[position].index)) == nil {
                    recorded = false
                    journalFailure = true
                }
            }
            return (restored, recorded)
        }
    }

    private enum ExportFileLocation {
        case none
        case temporary(URL)
        case destination
        case ambiguous
    }

    private struct TouchedExportFile {
        let file: PlannedFile
        /// Its photo's place in the plan, and its own in the journal.
        let item: Int
        let index: Int
        /// Whether the journal may hold a record for it.
        var attempted = false
        var isReported = false
        var countsBytes = false
        var location = ExportFileLocation.none
        var identity: FileOperationJournal.FileIdentity?
        var isIncompleteCopy = false
        /// Held open while a Move is under way, so an original can go home even
        /// when its folder's path changed.
        typealias MoveFolders = (
            source: DurableFileIO.BoundDirectory,
            temporary: DurableFileIO.BoundDirectory,
            target: DurableFileIO.BoundDirectory
        )
        var folders: MoveFolders?
        /// The lock its source has, put back once the whole photo is copied.
        var lock: UInt32 = 0

        var needsSourceIdentityRefresh: Bool {
            guard file.role == .media else { return false }
            switch location {
            case .none, .ambiguous:
                return false
            case .temporary, .destination:
                return true
            }
        }
    }

    /// Once every member in a Move family has a durable completed checkpoint,
    /// retire the old canonical source packet. Its merged replacement is
    /// already at the export destination. The journal's other reserved path
    /// closes the unlink race, and launch recovery repeats this exact cleanup
    /// if the process stops at any point.
    private static func removeRetiredXMPSource(
        _ touched: TouchedExportFile,
        temporary: URL?
    ) -> Bool {
        guard touched.file.role == .retiredXMPSource,
              case .destination = touched.location,
              let temporary,
              let identity = touched.identity else {
            return false
        }
        do {
            if try XMPFamilyMembership.retainPacketIfOwned(
                packet: XMPExactFileSystemPath(url: touched.file.source),
                artifact: touched.file.target, identity: identity,
                digest: touched.file.expectedSourceDigest) { return true }
        } catch { return false }
        return removeRecordedPartialCopy(
            artifact: touched.file.target,
            quarantine: temporary,
            artifactIdentity: identity
        )
    }

    private static func rollbackCopy(
        _ touched: TouchedExportFile,
        temporary: URL?,
        fileManager: FileManager
    ) -> Bool {
        let artifact: URL?
        let quarantine: URL?
        switch touched.location {
        case .none:
            artifact = nil
            quarantine = nil
        case .temporary(let url):
            artifact = url
            quarantine = touched.file.target
        case .destination:
            artifact = touched.file.target
            quarantine = temporary
        case .ambiguous:
            return false
        }
        guard let artifact else { return true }
        guard let quarantine,
              let artifactIdentity = touched.identity,
              let sourceIdentity = touched.file.scannedIdentity else {
            return false
        }
        // A copy that failed late may still carry its source's lock.
        _ = try? FileOperationJournal.setLock(0, onCopy: artifact, identity: artifactIdentity)
        if touched.isIncompleteCopy || touched.file.role == .preparedXMP {
            return removeRecordedPartialCopy(
                artifact: artifact,
                quarantine: quarantine,
                artifactIdentity: artifactIdentity
            )
        }
        return removeVerifiedCopy(
            source: touched.file.source,
            artifact: artifact,
            quarantine: quarantine,
            sourceIdentity: sourceIdentity,
            artifactIdentity: artifactIdentity,
            fileManager: fileManager
        )
    }

    /// A Copy rollback first transfers the candidate between the two paths
    /// already reserved by the immutable journal plan. Re-verifying after that
    /// exclusive rename means a late replacement is preserved, while a crash
    /// still leaves the copy at a pathname recovery already understands.
    private static func removeVerifiedCopy(
        source: URL,
        artifact: URL,
        quarantine: URL,
        sourceIdentity: FileOperationJournal.FileIdentity,
        artifactIdentity: FileOperationJournal.FileIdentity,
        fileManager: FileManager,
        afterComparison: () -> Void = {}
    ) -> Bool {
        guard !FileOperationJournal.exactPathsEqual(
                artifact,
                quarantine
              ),
              pathEntryExists(artifact),
              pathEntryExists(source),
              !pathEntryExists(quarantine) else {
            return false
        }
        do {
            try requireIdentity(
                sourceIdentity,
                at: source,
                includeStatusChange: true
            )
            try requireIdentity(
                artifactIdentity,
                at: artifact,
                includeStatusChange: false
            )
            guard FileOperationJournal.contentsEqual(
                source,
                artifact
            ) else { return false }
            afterComparison()
            // Both halves of the safety proof may have changed during the
            // potentially long byte comparison. The original must still be
            // exact before its duplicate can be removed.
            try requireIdentity(
                sourceIdentity,
                at: source,
                includeStatusChange: true
            )
            try requireIdentity(
                artifactIdentity,
                at: artifact,
                includeStatusChange: false
            )
            try DurableFileIO.atomicExclusiveRename(from: artifact, to: quarantine)
            try DurableFileIO.syncRenameDirectories(
                from: artifact,
                to: quarantine,
                fullSync: true
            )
            // Rename changes ctime. Capture that new value, prove the
            // remaining stable fields still identify the owned copy, then
            // repeat the potentially long byte comparison. The exact fresh
            // identities must still hold after that second comparison.
            let quarantinedIdentity = try FileOperationJournal
                .captureIdentity(at: quarantine)
            guard FileOperationJournal.identitiesMatch(
                expected: artifactIdentity,
                actual: quarantinedIdentity,
                includeStatusChange: false
            ) else { return false }
            guard FileOperationJournal.contentsEqual(
                source,
                quarantine
            ) else { return false }
            try requireIdentity(
                sourceIdentity,
                at: source,
                includeStatusChange: true
            )
            try requireIdentity(
                quarantinedIdentity,
                at: quarantine,
                includeStatusChange: false
            )
            try DurableFileIO.unlinkRegularFile(at: quarantine)
            try DurableFileIO.syncRemoval(of: quarantine, fullSync: true)
            return !pathEntryExists(artifact) && !pathEntryExists(quarantine)
        } catch {
            return false
        }
    }

    /// Removes a failed `copyItem` artifact only after the `.started`
    /// checkpoint has captured its physical identity. The exclusive rename
    /// closes the replacement race: if another entry appears at the reserved
    /// path, both files are preserved and recovery remains retryable.
    private static func removeRecordedPartialCopy(
        artifact: URL,
        quarantine: URL,
        artifactIdentity: FileOperationJournal.FileIdentity
    ) -> Bool {
        guard !FileOperationJournal.exactPathsEqual(artifact, quarantine),
              pathEntryExists(artifact),
              !pathEntryExists(quarantine) else {
            return false
        }
        do {
            try requireIdentity(
                artifactIdentity,
                at: artifact,
                includeStatusChange: false
            )
            try DurableFileIO.atomicExclusiveRename(from: artifact, to: quarantine)
            try DurableFileIO.syncRenameDirectories(
                from: artifact,
                to: quarantine,
                fullSync: true
            )
            let quarantinedIdentity = try FileOperationJournal
                .captureIdentity(at: quarantine)
            guard FileOperationJournal.identitiesMatch(
                expected: artifactIdentity,
                actual: quarantinedIdentity,
                includeStatusChange: false
            ) else { return false }
            try requireIdentity(
                quarantinedIdentity,
                at: quarantine,
                includeStatusChange: false
            )
            try DurableFileIO.unlinkRegularFile(at: quarantine)
            try DurableFileIO.syncRemoval(of: quarantine, fullSync: true)
            return !pathEntryExists(artifact) && !pathEntryExists(quarantine)
        } catch {
            return false
        }
    }

#if LOUPPE_TEST_SEAMS
    static func removeVerifiedCopyForTesting(
        source: URL,
        artifact: URL,
        quarantine: URL,
        sourceIdentity: FileOperationJournal.FileIdentity,
        artifactIdentity: FileOperationJournal.FileIdentity,
        afterComparison: () -> Void
    ) -> Bool {
        removeVerifiedCopy(
            source: source,
            artifact: artifact,
            quarantine: quarantine,
            sourceIdentity: sourceIdentity,
            artifactIdentity: artifactIdentity,
            fileManager: .default,
            afterComparison: afterComparison
        )
    }
#endif

    private static func rollbackMove(
        _ touched: TouchedExportFile,
        fileManager: FileManager,
        directorySyncPolicy: DurableFileIO.DirectorySyncPolicy = .required,
        renameStrategy: DurableFileIO.NoOverwriteRenameStrategy =
            .exclusivePOSIX
    ) -> Bool {
        let movedURL: URL?
        switch touched.location {
        case .none:
            movedURL = nil
        case .temporary(let url):
            movedURL = url
        case .destination:
            movedURL = touched.file.target
        case .ambiguous:
            return false
        }
        guard let movedURL else { return true }
        guard let identity = touched.identity else { return false }
        return restoreMovedFile(
            from: movedURL,
            to: touched.file.source,
            expectedIdentity: identity,
            fileManager: fileManager,
            directorySyncPolicy: directorySyncPolicy,
            renameStrategy: renameStrategy
        )
    }

    /// A touched Move file disappearing from its expected path is
    /// inconsistent, not a successful rollback. Retaining the journal is the
    /// only safe response when a destination directory was renamed/swapped.
    static func restoreMovedFile(
        from movedURL: URL,
        to source: URL,
        expectedIdentity: FileOperationJournal.FileIdentity? = nil,
        fileManager: FileManager = .default,
        directorySyncPolicy: DurableFileIO.DirectorySyncPolicy = .required,
        renameStrategy: DurableFileIO.NoOverwriteRenameStrategy =
            .exclusivePOSIX
    ) -> Bool {
        guard pathEntryExists(movedURL),
              !pathEntryExists(source) else {
            return false
        }
        do {
            if let expectedIdentity {
                try requireIdentity(
                    expectedIdentity,
                    at: movedURL,
                    includeStatusChange: true
                )
            }
            try DurableFileIO.renameWithoutOverwrite(
                from: movedURL,
                to: source,
                strategy: renameStrategy
            )
            try DurableFileIO.syncRenameDirectories(
                from: movedURL,
                to: source,
                fullSync: true,
                policy: directorySyncPolicy
            )
            if let expectedIdentity {
                try requireIdentity(
                    expectedIdentity,
                    at: source,
                    includeStatusChange: false
                )
            }
            return !pathEntryExists(movedURL)
        } catch {
            return false
        }
    }

    private struct ReconciledLocation {
        let location: ExportFileLocation
        let identity: FileOperationJournal.FileIdentity?
    }

    /// Determines where an inode-preserving rename landed after an error. An
    /// unrelated file racing into the other path is preserved; only the path
    /// that still carries the exact operation-owned identity is rolled back.
    private static func reconcileExportRename(
        expectedIdentity: FileOperationJournal.FileIdentity,
        source: URL,
        destination: URL,
        sourceLocation: ExportFileLocation,
        destinationLocation: ExportFileLocation
    ) -> ReconciledLocation {
        let sourceIdentity = matchingIdentity(
            expectedIdentity,
            at: source,
            includeStatusChange: true
        )
        let destinationIdentity = matchingIdentity(
            expectedIdentity,
            at: destination,
            includeStatusChange: false
        )
        switch (sourceIdentity, destinationIdentity) {
        case (.some(let identity), .none):
            return ReconciledLocation(
                location: sourceLocation,
                identity: identity
            )
        case (.none, .some(let identity)):
            return ReconciledLocation(
                location: destinationLocation,
                identity: identity
            )
        default:
            return ReconciledLocation(location: .ambiguous, identity: nil)
        }
    }

    private static func reconcileFirstMoveRename(
        writer: FileOperationJournal.Writer,
        fileIndex: Int,
        source: URL,
        temporary: URL
    ) -> ReconciledLocation {
        guard let planned = try? writer.plannedIdentity(at: fileIndex) else {
            return ReconciledLocation(location: .ambiguous, identity: nil)
        }
        let sourceIdentity = matchingIdentity(
            planned,
            at: source,
            includeStatusChange: true
        )
        let temporaryIdentity = matchingIdentity(
            planned,
            at: temporary,
            includeStatusChange: false
        )
        switch (sourceIdentity, temporaryIdentity) {
        case (.some, .none):
            return ReconciledLocation(location: .none, identity: nil)
        case (.none, .some(let identity)):
            return ReconciledLocation(
                location: .temporary(temporary),
                identity: identity
            )
        default:
            return ReconciledLocation(location: .ambiguous, identity: nil)
        }
    }

    private static func verifiedIdentity(
        matching expected: FileOperationJournal.FileIdentity,
        at url: URL
    ) throws -> FileOperationJournal.FileIdentity {
        let actual = try FileOperationJournal.captureIdentity(at: url)
        guard FileOperationJournal.identitiesMatch(
            expected: expected,
            actual: actual,
            includeStatusChange: false
        ) else {
            throw ExportWorkerError.copiedFileChanged
        }
        return actual
    }

    private static func matchingIdentity(
        _ expected: FileOperationJournal.FileIdentity,
        at url: URL,
        includeStatusChange: Bool
    ) -> FileOperationJournal.FileIdentity? {
        guard let actual = try? FileOperationJournal.captureIdentity(at: url),
              FileOperationJournal.identitiesMatch(
                expected: expected,
                actual: actual,
                includeStatusChange: includeStatusChange
              ) else {
            return nil
        }
        return actual
    }

    private static func requireIdentity(
        _ expected: FileOperationJournal.FileIdentity,
        at url: URL,
        includeStatusChange: Bool
    ) throws {
        try FileOperationJournal.requireIdentity(
            expected,
            at: url,
            includeStatusChange: includeStatusChange
        )
    }

    private static func pathEntryExists(_ url: URL) -> Bool {
        var info = Darwin.stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return Darwin.lstat(path, &info) == 0
        }
    }

    /// The photographer confirmed these exact names. Replanning here would
    /// execute a different operation than the one shown; beginning file work
    /// would also create an avoidable rollback boundary. A later race remains
    /// protected by every exclusive publish rename.
    private static func confirmedPlanTargetsRemainAvailable(
        _ plan: Plan
    ) -> Bool {
        plan.items.allSatisfy { item in
            item.files.allSatisfy { !pathEntryExists($0.target) }
        }
    }

    /// `FileManager.copyItem` can return as soon as a sleeping Mac wakes,
    /// several seconds before an external source volume has mounted again.
    /// Retry one untouched temporary copy after the exact scanned source
    /// identity reappears. A partial temporary artifact is never guessed away:
    /// it stays under the journal's conservative recovery rules.
    private static func copySourceWithReconnectRetry(
        writer: FileOperationJournal.Writer,
        fileIndex: Int,
        source: URL,
        temporary: URL,
        isCancelled: @escaping @Sendable () -> Bool,
        fileCopier: @escaping FileCopier
    ) throws {
        do {
            try writer.requireUnchangedSource(at: fileIndex)
            try fileCopier(source, temporary)
            return
        } catch {
            guard isTransientSourceError(error),
                  !pathEntryExists(temporary) else {
                throw error
            }
            // A missing individual file on a still-mounted volume is not a
            // remount delay (it may have been moved or replaced). Only wait
            // when the planned volume root itself disappeared. A source that
            // is still present may retry one transient read/I/O error now.
            if !pathEntryExists(source),
               !plannedSourceVolumeIsUnavailable(
                    writer: writer,
                    fileIndex: fileIndex
               ) {
                throw error
            }
        }

        try requireSourceAfterReconnect(
            writer: writer,
            fileIndex: fileIndex,
            source: source,
            allowCancellation: true,
            isCancelled: isCancelled
        )
        do {
            try fileCopier(source, temporary)
        } catch {
            if isTransientSourceError(error) {
                throw SourceReconnectError.unavailable(error)
            }
            throw error
        }
    }

    /// Waits for at most one minute of *awake* polling. `Thread.sleep` pauses
    /// with the process during system sleep, so closing the lid for a long time
    /// does not consume the remount grace period before the Mac wakes.
    private static func requireSourceAfterReconnect(
        writer: FileOperationJournal.Writer,
        fileIndex: Int,
        source: URL,
        allowCancellation: Bool,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        var lastError: Error?
        for attempt in 0..<240 {
            do {
                try writer.requireUnchangedSource(at: fileIndex)
                return
            } catch {
                lastError = error
                // A file exists but does not match the scan identity. This is
                // a replacement, not a slow removable-volume remount.
                if pathEntryExists(source) { throw error }
                // Likewise, a missing individual path on an otherwise mounted
                // volume is a real session change, not a reconnect window.
                if !plannedSourceVolumeIsUnavailable(
                    writer: writer,
                    fileIndex: fileIndex
                ) {
                    throw error
                }
            }
            if allowCancellation, isCancelled() {
                throw SourceReconnectError.cancelled
            }
            if attempt < 239 {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        throw SourceReconnectError.unavailable(
            lastError ?? ExportWorkerError.missingTouchedIdentity
        )
    }

    private static func plannedSourceVolumeIsUnavailable(
        writer: FileOperationJournal.Writer,
        fileIndex: Int
    ) -> Bool {
        guard let identity = try? writer.plannedIdentity(at: fileIndex) else {
            return false
        }
        return !pathEntryExists(
            URL(fileURLWithPath: identity.volumeRootPath, isDirectory: true)
        )
    }

    private static func isUnavailableSourceError(_ error: Error) -> Bool {
        if case SourceReconnectError.unavailable = error { return true }
        return [CameraError.disconnected, .noAnswer].contains(error as? CameraError)
    }

    private static func isTransientSourceError(_ error: Error) -> Bool {
        if let journalError = error as? FileOperationJournal.JournalError,
           case .missingFileIdentity = journalError {
            return true
        }
        for candidate in errorChain(error) {
            if candidate.domain == NSPOSIXErrorDomain,
               [ENOENT, EIO, ENXIO, ENODEV, ESTALE, ETIMEDOUT]
                .contains(Int32(candidate.code)) {
                return true
            }
            if candidate.domain == NSCocoaErrorDomain,
               [NSFileReadUnknownError, NSFileReadNoSuchFileError]
                .contains(candidate.code) {
                return true
            }
        }
        return false
    }

    private static func errorChain(_ error: Error) -> [NSError] {
        var result: [NSError] = []
        var current: NSError? = error as NSError
        var seen = Set<ObjectIdentifier>()
        while let candidate = current,
              seen.insert(ObjectIdentifier(candidate)).inserted {
            result.append(candidate)
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    private enum CopyFailurePhase {
        case planning
        case readingSource
        case publishingDestination
        case safetyRecord
    }

    private enum MoveFailurePhase {
        case staging
        case publishing
        case safetyRecord
    }

    private static func moveFailureMessage(
        for error: Error,
        phase: MoveFailurePhase,
        filename: String
    ) -> String {
        let chain = errorChain(error)
        let posixCodes = Set(chain.compactMap { candidate -> Int? in
            candidate.domain == NSPOSIXErrorDomain ? candidate.code : nil
        })
        if posixCodes.contains(Int(EEXIST)) {
            return L10n.text("The destination for \(filename) was claimed after confirmation. Louppe stopped without overwriting it.")
        }
        if !posixCodes.isDisjoint(with: [Int(ENOTSUP), Int(EOPNOTSUPP)]) {
            return L10n.text("This storage does not support the collision-safe rename needed to move \(filename).")
        }
        if posixCodes.contains(Int(ENOSPC)) {
            return L10n.text("The storage ran out of free space while moving \(filename).")
        }
        if !posixCodes.isDisjoint(with: [Int(EACCES), Int(EPERM), Int(EROFS)]) {
            return L10n.text("The storage stopped allowing changes while Louppe was moving \(filename).")
        }
        switch phase {
        case .staging:
            return L10n.text("Louppe could not safely begin moving \(filename): \(error.localizedDescription)")
        case .publishing:
            return L10n.text("Louppe could not place \(filename) at its confirmed destination: \(error.localizedDescription)")
        case .safetyRecord:
            return L10n.text("Louppe could not update the file-safety record for \(filename): \(error.localizedDescription)")
        }
    }

    private static func copyFailureMessage(
        for error: Error,
        phase: CopyFailurePhase
    ) -> String {
        if let error = error as? CameraError { return error.localizedDescription }
        if isUnavailableSourceError(error) {
            return L10n.text("The source drive disconnected and did not remount in time")
        }
        let chain = errorChain(error)
        if chain.contains(where: {
            $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC)
        }) || chain.contains(where: {
            $0.domain == NSCocoaErrorDomain
                && $0.code == NSFileWriteOutOfSpaceError
        }) {
            return L10n.text("The destination ran out of free space")
        }
        if chain.contains(where: {
            $0.domain == NSPOSIXErrorDomain
                && [Int(EACCES), Int(EPERM), Int(EROFS)].contains($0.code)
        }) {
            return phase == .readingSource
                ? L10n.text("The source file could no longer be read")
                : L10n.text("The destination could no longer be written")
        }
        switch phase {
        case .planning:
            return L10n.text("Louppe could not create a safe export plan: \(error.localizedDescription)")
        case .readingSource:
            return L10n.text("A source file could not be copied: \(error.localizedDescription)")
        case .publishingDestination:
            return L10n.text("A completed copy could not be published at the destination: \(error.localizedDescription)")
        case .safetyRecord:
            return L10n.text("Louppe could not advance its durable file-safety record: \(error.localizedDescription)")
        }
    }

    private enum SourceReconnectError: Error {
        case cancelled
        case unavailable(Error)
    }

    private enum ExportWorkerError: Error {
        case missingTouchedIdentity
        case copiedFileChanged
        case couldNotReserveRetirementPath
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

    private static func retirementURL(beside source: URL) throws -> URL {
        for _ in 0..<16 {
            let name = ".louppe-xmp-\(UUID().uuidString.lowercased()).retired"
            let candidate = try FileOperationJournal
                .appendingPathComponentExactly(
                    name,
                    to: source.deletingLastPathComponent()
                )
            if !pathEntryExists(candidate) { return candidate }
        }
        throw ExportWorkerError.couldNotReserveRetirementPath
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

/// Coalesces transfer-byte progress for Export without changing the existing
/// physical-file progress contract shared with Clean Up. A rollback reports
/// immediately so the visible amount never claims a safely removed copy.
/// In-flight bytes of the file being copied are shown separately and are
/// retracted at once if that file does not reach its destination.
private final class ThrottledByteProgress {
    let total: Int64
    let callback: ExportWorker.ByteProgress
    private(set) var completed: Int64 = 0
    private var inFlight: Int64 = 0
    private var lastReport = Date.distantPast
    private var lastReported: Int64 = -1

    init(total: Int64, callback: @escaping ExportWorker.ByteProgress) {
        self.total = max(0, total)
        self.callback = callback
    }

    private var visible: Int64 {
        let (sum, overflowed) = completed.addingReportingOverflow(inFlight)
        return min(overflowed ? Int64.max : sum, total)
    }

    func advance(by amount: Int64) {
        let amount = max(0, amount)
        inFlight = 0
        let (sum, overflowed) = completed.addingReportingOverflow(amount)
        completed = min(overflowed ? Int64.max : sum, total)
        reportIfNeeded(force: completed == total)
    }

    /// Bytes written so far for the current file, capped at its planned size.
    func setInFlight(_ amount: Int64, limit: Int64) {
        inFlight = min(max(0, amount), max(0, limit))
        reportIfNeeded(force: false)
    }

    func clearInFlight() {
        guard inFlight != 0 else { return }
        inFlight = 0
        reportIfNeeded(force: true)
    }

    func retract(by amount: Int64) {
        inFlight = 0
        completed = max(0, completed - max(0, amount))
        reportIfNeeded(force: true)
    }

    func finish() {
        inFlight = 0
        guard completed != total else { return }
        completed = total
        reportIfNeeded(force: true)
    }

    private func reportIfNeeded(force: Bool) {
        guard total > 0 else { return }
        let value = visible
        // In-flight and completion updates can name the same amount; repeat
        // nothing the photographer has already seen.
        guard value != lastReported else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) >= 0.1 else { return }
        callback(value, total)
        lastReport = now
        lastReported = value
    }
}

/// Carries one worker's within-file copy progress and Stop check into the
/// synchronous descriptor copy. Only the worker thread touches `onBytes`.
private final class InFileCopyMonitor: @unchecked Sendable {
    let isCancelled: @Sendable () -> Bool
    var onBytes: ((Int64) -> Void)?

    init(isCancelled: @escaping @Sendable () -> Bool) {
        self.isCancelled = isCancelled
    }

    func report(_ copied: Int64) -> Bool {
        onBytes?(copied)
        return !isCancelled()
    }
}
