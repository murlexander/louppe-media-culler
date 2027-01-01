import Foundation

struct CleanUpPhotoSnapshot: Sendable {
    let index: Int
    let item: PhotoItem
    /// Files that must be unchanged since the scan. Trashing one member of a pair
    /// checks both, so it never removes the last trustworthy copy.
    let validationFiles: [PhotoFile]

    init(
        index: Int,
        item: PhotoItem,
        validationFiles: [PhotoFile]? = nil
    ) {
        self.index = index
        self.item = item
        self.validationFiles = validationFiles ?? item.individualFiles
    }
}

struct TrashedFile: Sendable {
    let original: URL
    let trash: URL
    let identity: FileOperationJournal.FileIdentity?

    init(
        original: URL,
        trash: URL,
        identity: FileOperationJournal.FileIdentity? = nil
    ) {
        self.original = original
        self.trash = trash
        self.identity = identity
    }
}

struct TrashedPhotoSnapshot: Sendable {
    let index: Int
    let item: PhotoItem
    let files: [TrashedFile]
}

struct TrashBatchResult: Sendable {
    let succeeded: [TrashedPhotoSnapshot]
    /// Photos whose files no longer match the scan. Nothing was touched then.
    let stalePhotos: [StaleCleanUpPhoto]
    let failedPhotos: Int
    let inconsistentPhotos: Int
    let journalFailure: Bool
    let requiresRecovery: Bool
    /// Why photos stayed on a camera.
    var cameraProblem: String?
    /// One file of a photo left the camera and the other didn't.
    var leftPartOfAPhoto = false
    /// Stopped before the last photo.
    var wasStopped = false
}

struct StaleCleanUpPhoto: Equatable, Sendable {
    let itemID: String
    let displayName: String
}

struct RestoreBatchResult: Sendable {
    let restored: [CleanUpPhotoSnapshot]
    let lostPhotos: Int
    let inconsistentPhotos: Int
    let journalFailure: Bool
    let requiresRecovery: Bool
}

/// The file work of Clean Up and its undo, without UI state. A RAW+JPEG pair is
/// rolled back together; the result reports if the rollback failed too.
enum CleanUpWorker {
    typealias Progress = @Sendable (_ done: Int, _ total: Int) -> Void

    static func moveToTrash(
        _ photos: [CleanUpPhotoSnapshot],
        journalDirectory: URL? = nil,
        fileManager: FileManager = FileManager(),
        progress: @escaping Progress
    ) -> TrashBatchResult {
        let fm = fileManager
        let total = photos.reduce(0) {
            $0 + $1.item.individualFiles.count
        }
        guard photos.allSatisfy({ photo in
            photo.validationFiles.allSatisfy {
                $0.scannedIdentity != nil
            }
        }) else {
            return TrashBatchResult(
                succeeded: [],
                stalePhotos: [],
                failedPhotos: photos.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery: false
            )
        }
        // A journal validates all sources while building its plan. Validate
        // first so an ordinary stale scan can be reported accurately without
        // creating a journal or starting a partial Trash batch. The journal
        // keeps its own check and the per-file check immediately before
        // trashItem remains mandatory; both are exact, including ctime.
        let stalePhotos = staleScanPhotos(in: photos)
        guard stalePhotos.isEmpty else {
            return TrashBatchResult(
                succeeded: [],
                stalePhotos: stalePhotos,
                failedPhotos: 0,
                inconsistentPhotos: 0,
                journalFailure: false,
                requiresRecovery: false
            )
        }
        let writer: FileOperationJournal.Writer
        do {
            writer = try FileOperationJournal.start(
                kind: .moveToTrash,
                seeds: photos.flatMap { photo in
                    photo.item.individualFiles.map {
                        FileOperationJournal.Seed(
                            itemID: photo.item.id,
                            source: $0.url,
                            destination: nil,
                            expectedIdentity: currentIdentity(
                                of: $0, includeStatusChange: false
                            ) ?? $0.scannedIdentity
                        )
                    }
                },
                directory: journalDirectory
            )
        } catch {
            return TrashBatchResult(
                succeeded: [],
                stalePhotos: [],
                failedPhotos: photos.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery:
                    FileOperationJournal.errorRequiresRecovery(error)
            )
        }
        var reporter = ThrottledProgress(total: total, callback: progress)
        var succeeded: [TrashedPhotoSnapshot] = []
        var failedPhotos = 0
        var inconsistentPhotos = 0
        var journalFailure = false
        var globalFileIndex = 0

        photoLoop: for (photoOffset, photo) in photos.enumerated() {
            let files = photo.item.individualFiles
            let urls = files.map(\.url)
            let photoFileIndex = globalFileIndex
            globalFileIndex += urls.count
            var trashed: [JournaledTrashedFile] = []
            var failed = false
            var destinationUnknown = false
            var attempted = 0
            for (localFileIndex, url) in urls.enumerated() {
                let fileIndex = photoFileIndex + localFileIndex
                attempted += 1
                do {
                    try writer.mark(.started, fileAt: fileIndex)
                } catch {
                    journalFailure = true
                    failed = true
                }
                var trashURL: NSURL?
                if !failed {
                    var trashCallAttempted = false
                    do {
                        if localFileIndex == 0 {
                            guard validationFilesAreUnchanged(photo) else {
                                throw CocoaError(.fileReadUnknown)
                            }
                        }
                        try writer.requireUnchangedSource(at: fileIndex)
                        trashCallAttempted = true
                        try fm.trashItem(at: url, resultingItemURL: &trashURL)
                        try syncPhotoDirectory(containing: url)
                    } catch {
                        if let landed = trashURL as URL?,
                           fm.fileExists(atPath: landed.path),
                           (try? writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: landed
                           )) != nil,
                           let landedIdentity = try? FileOperationJournal
                            .captureIdentity(at: landed) {
                            trashed.append(JournaledTrashedFile(
                                file: TrashedFile(
                                    original: url,
                                    trash: landed,
                                    identity: landedIdentity
                                ),
                                index: fileIndex
                            ))
                        } else if trashCallAttempted {
                            // A file at the source path may be a same-named
                            // replacement, so prove that it is the planned one.
                            destinationUnknown =
                                (try? writer.requirePlannedIdentity(
                                    at: fileIndex,
                                    fileURL: url
                                )) == nil
                        }
                        failed = true
                    }
                }
                reporter.advance()
                guard !failed else { break }
                guard let landed = trashURL as URL? else {
                    // Without a Trash URL the file can't be rolled back or
                    // restored later.
                    destinationUnknown =
                        (try? writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: url
                        )) == nil
                    failed = true
                    break
                }
                do {
                    try writer.requirePlannedIdentity(
                        at: fileIndex,
                        fileURL: landed
                    )
                } catch {
                    destinationUnknown =
                        (try? writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: url
                        )) == nil
                    failed = true
                    break
                }
                let landedIdentity: FileOperationJournal.FileIdentity
                do {
                    landedIdentity = try FileOperationJournal.captureIdentity(
                        at: landed
                    )
                } catch {
                    destinationUnknown =
                        (try? writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: url
                        )) == nil
                    failed = true
                    break
                }
                let trashedFile = TrashedFile(
                    original: url,
                    trash: landed,
                    identity: landedIdentity
                )
                trashed.append(JournaledTrashedFile(
                    file: trashedFile,
                    index: fileIndex
                ))
                do {
                    try writer.mark(
                        .completed,
                        fileAt: fileIndex,
                        resolvedDestination: landed,
                        identityAt: landed,
                        expectedIdentity: landedIdentity
                    )
                } catch {
                    journalFailure = true
                    failed = true
                    break
                }
            }
            if attempted < urls.count { reporter.advance(by: urls.count - attempted) }

            if failed {
                var rollbackFailed = false
                for entry in trashed.reversed() {
                    if !rollbackTrashedFile(
                        entry.file,
                        fileManager: fm
                    ) {
                        rollbackFailed = true
                        continue
                    }
                    guard let sourceFile = files.first(where: {
                        FileOperationJournal.exactPathsEqual(
                            $0.url,
                            entry.file.original
                        )
                    }),
                    (try? sourceFile.refreshScannedIdentityFromDisk()) != nil else {
                        rollbackFailed = true
                        continue
                    }
                    do {
                        try writer.mark(.rolledBack, fileAt: entry.index)
                    } catch {
                        journalFailure = true
                    }
                }
                failedPhotos += 1
                if destinationUnknown || rollbackFailed { inconsistentPhotos += 1 }
                if destinationUnknown || rollbackFailed || journalFailure {
                    failedPhotos += photos.count - photoOffset - 1
                    break photoLoop
                }
            } else {
                succeeded.append(TrashedPhotoSnapshot(
                    index: photo.index,
                    item: photo.item,
                    files: trashed.map(\.file)
                ))
            }
        }
        reporter.finish()
        let journalFinalized = FileOperationJournal.finalize(
            writer,
            operationIsConsistent: inconsistentPhotos == 0
        )
        if !journalFinalized {
            journalFailure = true
        }
        return TrashBatchResult(
            succeeded: succeeded,
            stalePhotos: [],
            failedPhotos: failedPhotos,
            inconsistentPhotos: inconsistentPhotos,
            journalFailure: journalFailure,
            requiresRecovery: inconsistentPhotos > 0 || !journalFinalized
        )
    }

    private static func staleScanPhotos(
        in photos: [CleanUpPhotoSnapshot]
    ) -> [StaleCleanUpPhoto] {
        photos.compactMap { photo in
            validationFilesAreUnchanged(photo)
                ? nil
                : StaleCleanUpPhoto(
                    itemID: photo.item.id,
                    displayName: photo.item.displayName
                )
        }
    }

    /// iCloud sync, Finder tags and permissions change only ctime, so they do
    /// not make a file bound for the Trash stale. A pair member that stays
    /// must match exactly: its metadata is read against the scan afterwards.
    private static func validationFilesAreUnchanged(
        _ photo: CleanUpPhotoSnapshot
    ) -> Bool {
        let movedIDs = Set(photo.item.individualFiles.map(\.id))
        return photo.validationFiles.allSatisfy { file in
            currentIdentity(
                of: file, includeStatusChange: !movedIDs.contains(file.id)
            ) != nil
        }
    }

    /// The file's identity now, or nil when it no longer matches the scan.
    private static func currentIdentity(
        of file: PhotoFile,
        includeStatusChange: Bool
    ) -> FileOperationJournal.FileIdentity? {
        guard let expected = file.scannedIdentity,
              let actual = try? FileOperationJournal.captureIdentity(
                at: file.url
              ),
              FileOperationJournal.identitiesMatch(
                expected: expected,
                actual: actual,
                includeStatusChange: includeStatusChange
              ) else { return nil }
        return actual
    }

    static func restore(
        _ photos: [TrashedPhotoSnapshot],
        journalDirectory: URL? = nil,
        progress: @escaping Progress
    ) -> RestoreBatchResult {
        let fm = FileManager()
        let orderedPhotos = photos.sorted(by: { $0.index < $1.index })
        let total = orderedPhotos.reduce(0) { $0 + $1.files.count }
        guard orderedPhotos.allSatisfy({ photo in
            photo.files.allSatisfy { $0.identity != nil }
        }) else {
            return RestoreBatchResult(
                restored: [],
                lostPhotos: photos.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery: false
            )
        }
        let writer: FileOperationJournal.Writer
        do {
            writer = try FileOperationJournal.start(
                kind: .restoreFromTrash,
                seeds: orderedPhotos.flatMap { photo in
                    photo.files.map {
                        FileOperationJournal.Seed(
                            itemID: photo.item.id,
                            source: $0.original,
                            destination: $0.trash,
                            expectedIdentity: $0.identity,
                            identityURL: $0.trash
                        )
                    }
                },
                directory: journalDirectory
            )
        } catch {
            return RestoreBatchResult(
                restored: [],
                lostPhotos: photos.count,
                inconsistentPhotos: 0,
                journalFailure: true,
                requiresRecovery:
                    FileOperationJournal.errorRequiresRecovery(error)
            )
        }
        var reporter = ThrottledProgress(total: total, callback: progress)
        var restoredPhotos: [CleanUpPhotoSnapshot] = []
        var lostPhotos = 0
        var inconsistentPhotos = 0
        var journalFailure = false
        var globalFileIndex = 0

        photoLoop: for (photoOffset, photo) in orderedPhotos.enumerated() {
            let photoFileIndex = globalFileIndex
            globalFileIndex += photo.files.count
            var restoredFiles: [JournaledTrashedFile] = []
            var failed = false
            var mutationAmbiguous = false
            var attempted = 0
            for (localFileIndex, file) in photo.files.enumerated() {
                let fileIndex = photoFileIndex + localFileIndex
                attempted += 1
                do {
                    try writer.mark(.started, fileAt: fileIndex)
                } catch {
                    journalFailure = true
                    failed = true
                }
                if !failed {
                    do {
                        try writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: file.trash,
                            includeStatusChange: true
                        )
                        try DurableFileIO.atomicExclusiveRename(
                            from: file.trash,
                            to: file.original
                        )
                        try syncPhotoDirectory(containing: file.original)
                        try writer.requirePlannedIdentity(
                            at: fileIndex,
                            fileURL: file.original
                        )
                        guard let sourceFile = photo.item.individualFiles
                            .first(where: {
                                FileOperationJournal.exactPathsEqual(
                                    $0.url,
                                    file.original
                                )
                            }) else {
                            throw CleanUpWorkerError.missingSourceFile
                        }
                        try sourceFile.refreshScannedIdentityFromDisk()
                        restoredFiles.append(JournaledTrashedFile(
                            file: file,
                            index: fileIndex
                        ))
                    } catch {
                        switch reconcileRestoreMove(
                            file,
                            fileIndex: fileIndex,
                            writer: writer,
                            fileManager: fm
                        ) {
                        case .moved:
                            restoredFiles.append(JournaledTrashedFile(
                                file: file,
                                index: fileIndex
                            ))
                        case .unchanged:
                            break
                        case .ambiguous:
                            mutationAmbiguous = true
                        }
                        failed = true
                    }
                }
                if !failed {
                    do {
                        try writer.mark(
                            .completed,
                            fileAt: fileIndex,
                            identityAt: file.original,
                            expectedIdentity: file.identity,
                            // The rename changed ctime.
                            includeStatusChange: false
                        )
                    } catch {
                        journalFailure = true
                        failed = true
                    }
                }
                reporter.advance()
                if failed { break }
            }
            if attempted < photo.files.count { reporter.advance(by: photo.files.count - attempted) }

            if failed {
                // Never move a restored original back into the Trash: Louppe
                // can't flush that folder, so a power loss could leave the photo
                // without any durable name. Keep it and the journal, and let the
                // session report a partial undo.
                let partialRestore = !restoredFiles.isEmpty
                lostPhotos += 1
                if mutationAmbiguous || partialRestore {
                    inconsistentPhotos += 1
                }
                if mutationAmbiguous || partialRestore || journalFailure {
                    lostPhotos += orderedPhotos.count - photoOffset - 1
                    break photoLoop
                }
            } else {
                restoredPhotos.append(CleanUpPhotoSnapshot(index: photo.index, item: photo.item))
            }
        }
        reporter.finish()
        let journalFinalized = FileOperationJournal.finalize(
            writer,
            operationIsConsistent: inconsistentPhotos == 0
        )
        if !journalFinalized {
            journalFailure = true
        }
        return RestoreBatchResult(
            restored: restoredPhotos,
            lostPhotos: lostPhotos,
            inconsistentPhotos: inconsistentPhotos,
            journalFailure: journalFailure,
            requiresRecovery: inconsistentPhotos > 0 || !journalFinalized
        )
    }

    private struct JournaledTrashedFile {
        let file: TrashedFile
        let index: Int
    }

    private enum CleanUpWorkerError: Error {
        case missingSourceFile
    }

    private enum RestoreMoveReconciliation {
        /// Still in the Trash. A file at the original path is someone else's.
        case unchanged
        /// Back at the original path.
        case moved
        /// At neither path, so the journal stays for recovery.
        case ambiguous
    }

    /// A rename can report an error after it took effect, so find the file by its
    /// identity: a same-named replacement is not Louppe's file.
    private static func reconcileRestoreMove(
        _ file: TrashedFile,
        fileIndex: Int,
        writer: FileOperationJournal.Writer,
        fileManager: FileManager
    ) -> RestoreMoveReconciliation {
        let originalMatches = fileManager.fileExists(
            atPath: file.original.path
        ) && (try? writer.requirePlannedIdentity(
            at: fileIndex,
            fileURL: file.original
        )) != nil
        if originalMatches {
            return .moved
        }

        // An unmoved file still has its status date.
        let trashMatches = fileManager.fileExists(
            atPath: file.trash.path
        ) && (try? writer.requirePlannedIdentity(
            at: fileIndex,
            fileURL: file.trash,
            includeStatusChange: true
        )) != nil
        return trashMatches ? .unchanged : .ambiguous
    }

    private static func rollbackTrashedFile(
        _ file: TrashedFile,
        fileManager: FileManager
    ) -> Bool {
        guard let identity = file.identity,
              fileManager.fileExists(atPath: file.trash.path),
              !fileManager.fileExists(atPath: file.original.path),
              (try? FileOperationJournal.requireIdentity(
                identity,
                at: file.trash
              )) != nil else {
            return false
        }
        do {
            try DurableFileIO.atomicExclusiveRename(
                from: file.trash,
                to: file.original
            )
            try syncPhotoDirectory(containing: file.original)
            try FileOperationJournal.requireIdentity(
                identity,
                at: file.original
            )
            return !fileManager.fileExists(atPath: file.trash.path)
        } catch {
            return false
        }
    }

    /// macOS can refuse to open or flush a Trash folder even though the move
    /// worked, so only the photo's own folder is flushed, in both directions.
    private static func syncPhotoDirectory(containing photoURL: URL) throws {
        try DurableFileIO.syncDirectory(
            photoURL.deletingLastPathComponent(),
            fullSync: true
        )
    }

    /// The original order again, without the photos that could not be restored.
    static func mergeRestoredItems(
        survivors: [PhotoItem],
        allRemovedIndices: Set<Int>,
        restored: [CleanUpPhotoSnapshot]
    ) -> [PhotoItem] {
        let restoredByIndex = Dictionary(uniqueKeysWithValues: restored.map { ($0.index, $0.item) })
        let originalCount = survivors.count + allRemovedIndices.count
        var result: [PhotoItem] = []
        result.reserveCapacity(survivors.count + restored.count)
        var survivorIndex = 0
        for originalIndex in 0..<originalCount {
            if let item = restoredByIndex[originalIndex] {
                result.append(item)
            } else if !allRemovedIndices.contains(originalIndex), survivors.indices.contains(survivorIndex) {
                result.append(survivors[survivorIndex])
                survivorIndex += 1
            }
        }
        return result
    }
}

/// Coalesces per-file progress so fast operations don't flood the main actor.
struct ThrottledProgress {
    let total: Int
    let callback: CleanUpWorker.Progress
    private(set) var done = 0
    private var lastReportedDone = 0
    private var lastReport = Date.distantPast

    init(total: Int, callback: @escaping CleanUpWorker.Progress) {
        self.total = total
        self.callback = callback
    }

    mutating func advance(by amount: Int = 1) {
        done = min(done + amount, total)
        let now = Date()
        if done == total || done - lastReportedDone >= 50 || now.timeIntervalSince(lastReport) >= 0.1 {
            callback(done, total)
            lastReportedDone = done
            lastReport = now
        }
    }

    mutating func finish() {
        done = total
        if done != lastReportedDone { callback(done, total) }
    }
}
