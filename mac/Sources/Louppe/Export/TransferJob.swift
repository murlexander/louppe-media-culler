import Foundation

extension ExportWorker {
    /// The files of one job on their way through its phases. A step is one file,
    /// flushed on its own, or a batch: whole photos on APFS whose files share the
    /// flush that ends each phase. Every file keeps the same order either way:
    /// `started` is durable before its first change, the temporary before
    /// `staged`, `staged` before the final rename, and that before `completed`.
    final class TransferJob {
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

        typealias Subject = (url: URL, identity: FileOperationJournal.FileIdentity, includeStatusChange: Bool)

        /// The file Louppe staged, if it is still the one at `url`.
        @discardableResult
        func subject(_ position: Int, at url: URL?, includeStatusChange: Bool) throws -> Subject {
            guard let identity = files[position].identity, let url else {
                throw ExportWorkerError.missingTouchedIdentity
            }
            try FileOperationJournal.requireIdentity(
                identity, at: url, includeStatusChange: includeStatusChange
            )
            return (url, identity, includeStatusChange)
        }

        func requirePreparedContent(_ position: Int, at url: URL) throws {
            guard files[position].file.preparedContents != nil else { return }
            try writer.requirePreparedContent(at: files[position].index, fileURL: url)
        }

        /// The file under its final name is still the one that was staged.
        func confirmPublished(_ position: Int) throws {
            guard let identity = files[position].identity else {
                throw ExportWorkerError.missingTouchedIdentity
            }
            let target = files[position].file.target
            files[position].identity = try verifiedIdentity(matching: identity, at: target)
            try requirePreparedContent(position, at: target)
        }

        /// A failed write may leave a partial file. Records its exact inode first,
        /// so that rollback removes only that and never a late file of this name.
        func recordPartialCopy(_ position: Int, at temporary: URL, in folder: DurableFileIO.BoundDirectory) {
            guard case .none = files[position].location else { return }
            do {
                try folder.requireCurrentPath()
                guard isVisible(temporary) else { return }
                let partial = try FileOperationJournal.captureIdentity(at: temporary)
                try writer.mark(
                    .started,
                    fileAt: files[position].index,
                    identityAt: temporary,
                    expectedIdentity: partial,
                    includeStatusChange: false
                )
                files[position].location = .temporary(temporary)
                files[position].identity = partial
                files[position].isIncompleteCopy = true
            } catch {
                journalFailure = true
                files[position].location = .ambiguous
            }
        }

        /// Finds out where a rename left the file after an error. Only the path that
        /// still has the exact file is rolled back; a stranger at the other path stays.
        func reconcile(
            _ position: Int, expected: FileOperationJournal.FileIdentity?,
            from start: URL, _ startLocation: ExportFileLocation,
            to end: URL, _ endLocation: ExportFileLocation
        ) {
            func identity(at url: URL, includeStatusChange: Bool) -> FileOperationJournal.FileIdentity? {
                expected.flatMap {
                    try? FileOperationJournal.requireIdentity($0, at: url, includeStatusChange: includeStatusChange)
                }
            }
            switch (identity(at: start, includeStatusChange: true), identity(at: end, includeStatusChange: false)) {
            case (let identity?, nil):
                files[position].location = startLocation
                files[position].identity = identity
            case (nil, let identity?):
                files[position].location = endLocation
                files[position].identity = identity
            default:
                files[position].location = .ambiguous
                files[position].identity = nil
            }
        }

        /// One flush for these folders, in the order given.
        static func flush(_ directories: [DurableFileIO.BoundDirectory]) throws {
            var folders: [DurableFileIO.BoundDirectory] = []
            for directory in directories
            where !folders.contains(where: { $0 === directory }) { folders.append(directory) }
            try DurableFileIO.BoundDirectory.flush(folders)
        }

        /// Writes `state` for the step's files. A lone file is recorded by `mark`,
        /// as always; a batch shares the flush. `check` runs right before each record.
        func record(
            _ state: FileOperationJournal.StepState, _ step: [Int],
            check: (Int) throws -> Subject?,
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
}
