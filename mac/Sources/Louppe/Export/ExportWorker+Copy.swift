import Foundation

extension ExportWorker {
    static func copy(
        _ items: [PhotoItem],
        to destination: URL,
        xmpPlan: XMPExportPreparedPlan? = nil,
        preparedPlan: Plan? = nil,
        destinationBinding: DurableFileIO.DirectoryBinding? = nil,
        journalDirectory: URL? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        cancellationReason: @escaping @Sendable () -> CopyCancellationReason? = { nil },
        testHooks: TransferTestHooks = .init(),
        progress: @escaping Progress,
        byteProgress: @escaping ByteProgress = { _, _ in }
    ) -> CopyResult {
        var xmpSummary = xmpPlan.map(XMPResultSummary.init(plan:))
        func refused(
            _ message: String, journalFailure: Bool = true, requiresRecovery: Bool = false
        ) -> CopyResult {
            CopyResult(
                failedPhotos: items.count, journalFailure: journalFailure,
                requiresRecovery: requiresRecovery, failureMessage: message, xmpSummary: xmpSummary
            )
        }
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
                cancelled: true,
                cancellationReason: cancellationReason() ?? .unrecorded,
                xmpSummary: xmpSummary
            )
        } catch {
            return refused(copyFailureMessage(for: error, phase: .planning))
        }
        if preparedPlan != nil,
           !confirmedPlanTargetsRemainAvailable(plan) {
            return refused(
                L10n.text("A destination name was claimed after confirmation. Review and confirm a fresh export plan."),
                journalFailure: false
            )
        }
        xmpSummary?.recordUnplannedFamilies(plan.unplannedSidecarFamilyCount)
        guard plan.isVerifiable else {
            return refused(L10n.text("One or more source files could not be verified before copying"))
        }
        let boundDirectories: [Data: DurableFileIO.BoundDirectory]
        do {
            boundDirectories = try plan.collisionSafeFolders().mapValues(DurableFileIO.BoundDirectory.init)
        } catch {
            return refused(error.localizedDescription, journalFailure: false)
        }
        let inFileCopy = InFileCopyMonitor(isCancelled: isCancelled)
        let injectedCopier = testHooks.fileCopier
        let protectedCopier: @Sendable (URL, URL, FileOperationJournal.FileIdentity, Bool) throws -> Void = { source, temporary, identity, flushes in
            let key = try XMPExactFileSystemPath(url: temporary).parent.bytes
            guard let directory = boundDirectories[key] else {
                throw DurableFileIO.DestinationChanged()
            }
            try directory.binding.requireCurrentPath()
            if let injectedCopier {
                try injectedCopier(source, temporary)
                try directory.binding.requireCurrentPath()
                // An injected copier writes through pathnames, without flushes.
                try DurableFileIO.syncFile(at: temporary)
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
                seeds: plan.journalSeeds,
                directory: journalDirectory
            )
        } catch {
            return refused(
                copyFailureMessage(for: error, phase: .safetyRecord),
                requiresRecovery: FileOperationJournal.errorRequiresRecovery(error)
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
            undoFile: { rollbackCopy($0, temporary: writer.temporaryURL(at: $0.index)) }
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
                    guard CameraFolder.containing(file.source) == nil,
                          let volume = DurableFileIO.apfsVolume(of: file.source),
                          let status = try? DurableFileIO.status(of: file.source)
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
            job.reconcile(
                position, expected: job.files[position].identity,
                from: temporary, .temporary(temporary),
                to: job.files[position].file.target, .destination
            )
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
                        } else {
                            job.recordPartialCopy(position, at: temporary, in: directory)
                        }
                        byteReporter.clearInFlight()
                        copyFailed(error, position)
                    }
                }
                if isBatch {
                    let copies = job.live(step)
                    do { try TransferJob.flush(copies.compactMap { directories[$0] }) } catch {
                        for position in copies where job.isLive(position) { copyFailed(error, position) }
                    }
                }

                job.record(.staged, step, check: { position in
                    let subject = try job.subject(position, at: temporaries[position], includeStatusChange: false)
                    try job.requirePreparedContent(position, at: subject.url)
                    return subject
                }, failed: recordFailed)
                for position in job.live(step) { testHooks.afterStagedFile(job.files[position].index) }

                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position], let directory = directories[position] else { continue }
                    do {
                        try job.subject(position, at: temporary, includeStatusChange: false)
                        // `publish` renames inside the held destination
                        // folder, which the temporary always shares. A lone
                        // file's folder is flushed before it returns.
                        try directory.publish(from: temporary, to: job.files[position].file.target, flushes: !isBatch)
                        job.files[position].location = .destination
                        if !isBatch { try job.confirmPublished(position) }
                    } catch { publishFailed(error, position, temporary: temporary) }
                }
                if isBatch {
                    let published = job.live(step)
                    let flushed = Result { try TransferJob.flush(published.compactMap { directories[$0] }) }
                    for position in published where job.isLive(position) {
                        guard let temporary = temporaries[position] else { continue }
                        do {
                            try flushed.get()
                            try directories[position]?.requireCurrentPath()
                            try job.confirmPublished(position)
                        } catch { publishFailed(error, position, temporary: temporary) }
                    }
                }

                for position in step where job.isLive(position) {
                    // The source was checked before the staged checkpoint. Don't
                    // ask it again: ejecting its drive after a valid copy must
                    // not turn success into a rollback.
                    job.record(.completed, [position], check: {
                        try job.subject($0, at: job.files[$0].file.target, includeStatusChange: false)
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
}
