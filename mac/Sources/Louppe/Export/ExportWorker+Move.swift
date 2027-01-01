import Foundation

extension ExportWorker {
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
        testHooks: TransferTestHooks = .init(),
        progress: @escaping Progress,
        byteProgress: @escaping ByteProgress = { _, _ in }
    ) -> MoveResult {
        var xmpSummary = xmpPlan.map(XMPResultSummary.init(plan:))
        func refused(
            _ message: String, journalFailure: Bool = true, requiresRecovery: Bool = false
        ) -> MoveResult {
            MoveResult(
                failedPhotos: items.count, journalFailure: journalFailure,
                requiresRecovery: requiresRecovery, failureMessage: message, xmpSummary: xmpSummary
            )
        }
        // Across volumes a move would be an unchecked copy and delete.
        guard journalKind != .exportMove
                || ExportDestinationValidator.moveCanUseAtomicRename(
                    items: items,
                    destination: destination
                ) else {
            return refused(
                L10n.text("Move requires the source and destination to be on the same storage volume"),
                journalFailure: false
            )
        }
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
            return refused(L10n.text("Louppe could not preserve the exact source paths safely"))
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
            return refused(L10n.text("One or more source files could not be verified before moving"))
        }
        // Organize and Rename have their own, separately probed ExFAT fallback.
        if journalKind == .exportMove {
            do {
                _ = try plan.collisionSafeFolders()
            } catch {
                return refused(error.localizedDescription, journalFailure: false)
            }
        }
        let writer: FileOperationJournal.Writer
        do {
            for binding in plan.destinationBindings { try binding.requireCurrentPath() }
            writer = try FileOperationJournal.start(
                kind: journalKind,
                seeds: plan.journalSeeds,
                directory: journalDirectory
            )
        } catch {
            return refused(
                copyFailureMessage(for: error, phase: .safetyRecord),
                requiresRecovery: FileOperationJournal.errorRequiresRecovery(error)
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
            return refused(
                L10n.text("No photos were moved. \(error.localizedDescription)"),
                journalFailure: !journalFinalized,
                requiresRecovery: !journalFinalized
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
                    return rollbackCopy(touched, temporary: writer.temporaryURL(at: touched.index))
                }
                func refreshSource() -> Bool {
                    guard touched.needsSourceIdentityRefresh else { return true }
                    guard let sourcePath = FileOperationJournal.exactPathBytes(for: touched.file.source),
                          let sourceFile = sourceFilesByPath[sourcePath] else { return false }
                    return (try? sourceFile.refreshScannedIdentityFromDisk()) != nil
                }
                if rollbackMove(
                    touched,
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
                        job.reconcile(
                            position, expected: try? writer.plannedIdentity(at: job.files[position].index),
                            from: job.files[position].file.source, .none,
                            to: temporary, .temporary(temporary)
                        )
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
                        folders = try (
                            directory(for: file.source),
                            directory(for: temporary),
                            directory(for: file.target)
                        )
                        job.files[position].folders = folders
                        if !didOpenMoveDirectories {
                            didOpenMoveDirectories = true
                            testHooks.afterMoveDirectoriesOpened()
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
                            if isVisible(file.source) {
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
                            job.recordPartialCopy(position, at: temporary, in: folders.temporary)
                            failed(.staging)(error, position)
                            job.giveUp(position)
                        }
                    } else {
                        do {
                            if file.role == .retiredXMPSource || file.role == .applicationXMP {
                                if file.role == .retiredXMPSource { try testHooks.beforeXMPSourceRetirement() }
                                var moved = Set<XMPExactFileSystemPath>()
                                for prior in job.files[..<position]
                                where prior.item == job.files[position].item && prior.file.role == .media {
                                    guard case .destination = prior.location,
                                          let identity = prior.identity else {
                                        throw XMPFamilyMembership.Changed()
                                    }
                                    try FileOperationJournal.requireIdentity(identity, at: prior.file.target, includeStatusChange: true)
                                    moved.insert(try XMPExactFileSystemPath(url: prior.file.source))
                                }
                                try item.xmpMembership?.validate(removing: moved)
                                // A plan without a reviewed membership: any owner
                                // forbids retirement.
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
                    let flushed = Result { try TransferJob.flush(folders.map(\.temporary) + folders.map(\.source)) }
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
                    let subject = try job.subject(
                        position, at: temporaries[position],
                        includeStatusChange: job.files[position].file.role != .preparedXMP
                    )
                    try job.requirePreparedContent(position, at: subject.url)
                    return subject
                }, failed: failed(.safetyRecord))

                func publishFailed(_ error: Error, _ position: Int, temporary: URL) {
                    var wasRenamed = false
                    if case .destination = job.files[position].location { wasRenamed = true }
                    if wasRenamed || job.files[position].identity == nil {
                        job.reconcile(
                            position, expected: job.files[position].identity,
                            from: temporary, .temporary(temporary),
                            to: job.files[position].file.target, .destination
                        )
                    }
                    failed(.publishing)(error, position)
                    job.giveUp(position)
                }
                for position in step where job.isLive(position) {
                    guard let temporary = temporaries[position] else { continue }
                    do {
                        try job.subject(
                            position, at: temporary,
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
                        try job.confirmPublished(position)
                    } catch { publishFailed(error, position, temporary: temporary) }
                }
                if isBatch {
                    let published = job.live(step)
                    let folders = published.compactMap { job.files[$0].folders }
                    let flushed = Result { try TransferJob.flush(folders.map(\.target) + folders.map(\.temporary)) }
                    for position in published where job.isLive(position) {
                        guard let temporary = temporaries[position] else { continue }
                        do {
                            try flushed.get()
                            try job.files[position].folders?.temporary.requireCurrentPath()
                            try job.files[position].folders?.target.requireCurrentPath()
                            try job.confirmPublished(position)
                        } catch { publishFailed(error, position, temporary: temporary) }
                    }
                }

                for position in step where job.isLive(position) {
                    job.record(.completed, [position], check: { position in
                        let file = job.files[position].file
                        return try job.subject(
                            position, at: file.target, includeStatusChange: file.role != .preparedXMP
                        )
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
                // The photos have moved, durably, even if the old source packet
                // could not be retired: without their ids the session would
                // keep items whose files are gone. Launch recovery repeats the
                // retirement.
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
}
