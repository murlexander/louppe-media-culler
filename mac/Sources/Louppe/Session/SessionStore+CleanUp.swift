import Foundation

/// Moving files to the Trash and restoring them.
extension SessionStore {
    private var cleanUpCandidates: [Int] {
        cleanUpScope.candidateIndices(
            all: cleanUpScope == .all ? archiveActionIndices : [],
            filtered: visibleIndices,
            selected: effectiveSelection
        )
    }

    func makeCleanUpAvailability() -> CleanUpAvailability {
        let pairs = pairMemberCleanUpPairs
        return CleanUpAvailability(
            items: items,
            jpegIndices: pairs.compactMap { itemIndexByFileID[$0.jpeg.id] },
            rawIndices: pairs.compactMap { itemIndexByFileID[$0.raw.id] },
            folderScope: archiveScopeIndices, filtered: visibleIndices, selected: effectiveSelection)
    }

    func cleanUpScopeCount(for scope: CleanUpScope) -> Int {
        switch scope {
        case .all: return archiveScopeCount
        case .filtered: return visibleIndices.count
        case .selected: return effectiveSelection.count
        }
    }

    func cleanUpTargets(for mode: CleanUpMode) -> [Int] {
        switch mode {
        case .selection:
            return effectiveSelection.sorted()
        case .trashNo:
            return cleanUpCandidates.filter { items[$0].rating == .no }
        case .keepOnlyYes:
            return cleanUpCandidates.filter {
                !items[$0].hasMixedRatings && items[$0].rating != .yes
            }
        case .pairedJPEGs, .pairedRAWs:
            return []
        }
    }

    /// Trash Paired JPEGs and RAWs name JPEG, so HEIF and JPEG XL companions are
    /// never their target.
    private var pairMemberCleanUpPairs: [(raw: PhotoFile, jpeg: PhotoFile)] {
        rawJPEGPairs.filter { FolderScanner.rawCompanionTier($0.jpeg.url.pathExtension) == 0 }
    }

    /// One snapshot per qualifying pair, whether the review shows both files as
    /// one item or two. The removed member decides the scope.
    private func pairComponentCleanUpTargets(
        for mode: CleanUpMode
    ) -> [CleanUpPhotoSnapshot] {
        guard mode == .pairedJPEGs || mode == .pairedRAWs else { return [] }
        let candidateIndices = Set(cleanUpCandidates)
        return pairMemberCleanUpPairs.compactMap { pair in
            let target = mode == .pairedJPEGs ? pair.jpeg : pair.raw
            guard let index = itemIndexByFileID[target.id],
                  candidateIndices.contains(index)
            else { return nil }
            return CleanUpPhotoSnapshot(
                index: index,
                item: PhotoItem(primaryFile: target),
                validationFiles: [pair.raw, pair.jpeg]
            )
        }
    }

    private func cleanUpSnapshots(for mode: CleanUpMode) -> [CleanUpPhotoSnapshot] {
        switch mode {
        case .pairedJPEGs, .pairedRAWs:
            return pairComponentCleanUpTargets(for: mode)
        case .selection, .trashNo, .keepOnlyYes:
            return cleanUpTargets(for: mode).compactMap { index in
                items.indices.contains(index)
                    ? CleanUpPhotoSnapshot(index: index, item: items[index])
                    : nil
            }
        }
    }

    /// Constant time, from counters that boundaries rebuild and marks update.
    /// Confirmation and execution always resolve fresh physical targets.
    func hasCleanUpTargets(for mode: CleanUpMode) -> Bool {
        _ = reviewStateRevision
        if viewMode == .map, takesSelection(mode), !mapHasTarget { return false }
        if mode == .selection { return !effectiveSelection.isEmpty }
        // The selection first: a menu that never read it isn't told of another one.
        return (cleanUpScope != .selected || !effectiveSelection.isEmpty)
            && cleanUpAvailability.contains(mode, in: cleanUpScope)
    }

    private func takesSelection(_ mode: CleanUpMode) -> Bool { mode == .selection || cleanUpScope == .selected }

    /// Files count a RAW+JPEG pair as two. Needed once, for the confirmation.
    func cleanUpCounts(for mode: CleanUpMode) -> (photos: Int, files: Int, bytes: Int64) {
        _ = reviewStateRevision
        if mode == .pairedJPEGs || mode == .pairedRAWs {
            let targets = pairComponentCleanUpTargets(for: mode)
            return (
                targets.count,
                targets.count,
                targets.reduce(0) { $0 + $1.item.fileSize }
            )
        }
        let doomed = cleanUpTargets(for: mode).map { items[$0] }
        return (
            doomed.count,
            doomed.reduce(0) { $0 + $1.allURLs.count },
            doomed.reduce(0) { $0 + $1.totalFileSize }
        )
    }

    var selectionCleanUpTitle: String {
        let count = effectiveSelection.count
        return count > 1 ? L10n.plural("Trash %lld Selected…", count) : L10n.text("Trash Selected…")
    }

    func cleanUpDecisionBreakdown(for mode: CleanUpMode) -> (no: Int, undecided: Int) {
        let targets = cleanUpTargets(for: mode)
        return (
            targets.reduce(0) { $0 + (items[$1].rating == .no ? 1 : 0) },
            targets.reduce(0) { $0 + (items[$1].rating == .undecided ? 1 : 0) }
        )
    }

    func requestCleanUp(_ mode: CleanUpMode) {
        guard canCleanUp else { return }
        cleanUpStalePhotos = []
        photosDeletionPlan = nil
        flushPendingFilter()
        guard hasCleanUpTargets(for: mode), !takesSelection(mode) || mapAdmitsAction() else { return }
        if photosBatch != nil { return requestPhotosDeletion(mode) }
        pendingCleanUp = mode
    }

    /// Moves every rejected photo to the Trash, never a permanent delete, and one
    /// ⌘Z brings the batch back. A photo leaves only when all its files did; after
    /// a partial failure its files are put back.
    func performCleanUp(_ mode: CleanUpMode) {
        if photosBatch != nil { return performPhotosDeletion(mode) }
        guard !isNewFileOperationBlocked, !isRefreshingCamera else { return }
        flushPendingFilter()
        guard !takesSelection(mode) || mapAdmitsAction() else { return }
        // Resolve targets before the selection goes: indices are about to shift.
        let snapshots = cleanUpSnapshots(for: mode)
        guard !snapshots.isEmpty else { return }
        let previousIndex = currentIndex
        let previousItemID = currentItemID
        cleanUpGeneration &+= 1
        let generation = cleanUpGeneration
        pendingCleanUp = nil
        clearSelection()
        videoPlayback.stop()
        activeFileOperation = .cleanUp
        let total = snapshots.reduce(0) { $0 + $1.item.allURLs.count }
        cleanUpProgress = CleanUpProgress(action: .movingToTrash, done: 0, total: total)
        let progressReporter = makeCleanUpProgressReporter(action: .movingToTrash, generation: generation)
        let jpegSurvivorByRawID = Dictionary(
            uniqueKeysWithValues: rawJPEGPairs.map { ($0.raw.id, $0.jpeg) }
        )
        let runOnCamera = cameraCleanUp(snapshots, progress: progressReporter)

#if LOUPPE_TEST_SEAMS
        let makeFileManagerForTesting = makeCleanUpFileManagerForTesting
        let journalDirectoryForTesting = cleanUpJournalDirectoryForTesting
#endif
        Task.detached(priority: .userInitiated) { [weak self] in
#if LOUPPE_TEST_SEAMS
            let result = runOnCamera?() ?? CleanUpWorker.moveToTrash(
                snapshots, journalDirectory: journalDirectoryForTesting,
                fileManager: makeFileManagerForTesting?() ?? FileManager(), progress: progressReporter
            )
#else
            let result = runOnCamera?() ?? CleanUpWorker.moveToTrash(snapshots, progress: progressReporter)
#endif
            var preparedSurvivors: [PhotoItem] = []
            var survivorMetadataError: String?
            if mode == .pairedRAWs {
                let removedRAWIDs = Set(
                    result.succeeded.flatMap {
                        $0.item.individualFiles.map(\.id)
                    }
                )
                let jpegFiles = removedRAWIDs.compactMap {
                    jpegSurvivorByRawID[$0]
                }
                do {
                    let prepared = try FolderScanner.prepareStandaloneFiles(jpegFiles)
                    preparedSurvivors = prepared.map { PhotoItem(primaryFile: $0) }
                } catch {
                    // Keep the old records as identity-bound placeholders: never adopt
                    // a replacement's metadata, nor undo or hide the completed moves.
                    preparedSurvivors = jpegFiles.map { PhotoItem(primaryFile: $0) }
                    survivorMetadataError = error.localizedDescription
                }
            }
            await self?.finishCleanUp(
                result,
                mode: mode,
                preparedSurvivors: preparedSurvivors,
                survivorMetadataError: survivorMetadataError,
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                generation: generation
            )
        }
    }

    func finishCleanUp(
        _ result: TrashBatchResult,
        mode: CleanUpMode,
        preparedSurvivors: [PhotoItem],
        survivorMetadataError: String?,
        previousItemID: String?,
        previousIndex: Int,
        generation: UInt64
    ) {
        guard generation == cleanUpGeneration, isCleaningUp else { return }
        cameraCleanUpStop = nil
        if result.requiresRecovery {
            activeFileOperation = nil
            cleanUpProgress = nil
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            return
        }
        if !result.stalePhotos.isEmpty {
            activeFileOperation = nil
            cleanUpProgress = nil
            cleanUpStalePhotos = result.stalePhotos
            cleanUpError = Self.cleanUpStaleScanMessage(
                for: result.stalePhotos,
                mode: mode
            )
            return
        }
        let removed = result.succeeded.map {
            RemovedPhoto(index: $0.index, item: $0.item, trashedFiles: $0.files)
        }
        if !removed.isEmpty {
            let isPairComponentCleanUp = mode == .pairedJPEGs
                || mode == .pairedRAWs
            let removedIndices = Set(removed.map(\.index))
            if isPairComponentCleanUp {
                let removedFileIDs = Set(
                    removed.flatMap { $0.item.individualFiles.map(\.id) }
                )
                if let projection = reprojectItems(
                    adding: preparedSurvivors,
                    removingFileIDs: removedFileIDs,
                    loadMissingMetadata: survivorMetadataError == nil
                ) {
                    items = projection.items
                }
            } else {
                items = items.enumerated()
                    .filter { !removedIndices.contains($0.offset) }
                    .map(\.element)
            }
            emptySessionReason = items.isEmpty ? .trashedUndoable : nil
            let removedBefore = isPairComponentCleanUp
                ? 0
                : removed.filter { $0.index < previousIndex }.count
            if camera == nil {
                undoHistory.push(.cleanUp(
                    removed,
                    previousItemID: previousItemID,
                    previousIndex: previousIndex,
                    pairComponents: isPairComponentCleanUp
                ))
            } else { undoHistory.removeAll() } // As after Move: nothing goes back to a camera.
            finishReplacingItems(currentID: previousItemID, fallbackIndex: previousIndex - removedBefore)
        }
        activeFileOperation = nil
        cleanUpProgress = nil
        cleanUpStalePhotos = []
        if let survivorMetadataError {
            pairingMetadataError = L10n.text("The completed moves to Trash were preserved. ")
                + survivorMetadataError
        }
        if result.failedPhotos > 0 {
            var message: String
            if let problem = result.cameraProblem {
                message = L10n.plural("%lld items stayed on the camera.", result.failedPhotos) + " " + problem
            } else if result.inconsistentPhotos > 0 {
                message = L10n.plural("%lld items couldn't be moved completely. ", result.failedPhotos)
                    + L10n.text("For \(L10n.number(result.inconsistentPhotos)), rollback also failed; check both the source folder and Trash.")
            } else {
                message = L10n.plural("%lld items couldn't be moved to the Trash and stayed in the folder.", result.failedPhotos)
            }
            if result.journalFailure {
                message += L10n.text(" Louppe's file-safety checks stopped the operation before another file was touched.")
            }
            cleanUpError = message
        }
        else if let problem = result.cameraProblem { cleanUpError = problem }
        if result.leftPartOfAPhoto { rescan() }
        recordFinishedJob(.cleanUp(result, mode: mode, survivorsFailed: survivorMetadataError != nil))
        #if APP_STORE
        appStoreReviewPrompt.jobDidSettle(store: self)
        #endif
    }

    static func cleanUpStaleScanMessage(
        for stalePhotos: [StaleCleanUpPhoto],
        mode: CleanUpMode = .keepOnlyYes
    ) -> String {
        let count = stalePhotos.count
        let examples = stalePhotos.prefix(3).map { "“\($0.displayName)”" }
        let names: String
        switch examples.count {
        case 0:
            names = ""
        case 1:
            names = " (\(examples[0]))"
        case 2:
            names = L10n.text(" (\(examples[0]) and \(examples[1]))")
        default:
            names = L10n.text(" (including \(examples.joined(separator: ", ")))")
        }
        let action: String
        switch mode {
        case .selection: action = L10n.text("Trash Selected")
        case .trashNo: action = L10n.text("Trash No")
        case .keepOnlyYes: action = L10n.text("Trash No + Unmarked")
        case .pairedJPEGs: action = L10n.text("Trash Paired JPEGs")
        case .pairedRAWs: action = L10n.text("Trash Paired RAWs")
        }
        return L10n.plural("%lld items changed after this folder was scanned%@. ", count, arguments: [names])
            + L10n.text("No files were moved. Use Rescan Folder, then choose \(action) and confirm the updated count.")
    }

    /// The photographer must start Clean Up again.
    func rescanAfterCleanUpStaleScan() {
        dismissCleanUpError()
        rescan()
    }

    func dismissCleanUpError() {
        cleanUpError = nil
        cleanUpStalePhotos = []
    }

    /// Reinserts in ascending index order, so every photo lands where it was.
    func undoCleanUp(
        _ removed: [RemovedPhoto],
        previousItemID: String?,
        previousIndex: Int,
        pairComponents: Bool
    ) {
        guard !isNewFileOperationBlocked else { return }
        let snapshots = removed.map {
            TrashedPhotoSnapshot(index: $0.index, item: $0.item, files: $0.trashedFiles)
        }
        cleanUpGeneration &+= 1
        let generation = cleanUpGeneration
        videoPlayback.stop()
        activeFileOperation = .cleanUp
        let total = snapshots.reduce(0) { $0 + $1.files.count }
        cleanUpProgress = CleanUpProgress(action: .restoring, done: 0, total: total)
        let progressReporter = makeCleanUpProgressReporter(action: .restoring, generation: generation)

#if LOUPPE_TEST_SEAMS
        let journalDirectoryForTesting = cleanUpJournalDirectoryForTesting
#endif
        Task.detached(priority: .userInitiated) { [weak self] in
#if LOUPPE_TEST_SEAMS
            let result = CleanUpWorker.restore(
                snapshots, journalDirectory: journalDirectoryForTesting, progress: progressReporter
            )
#else
            let result = CleanUpWorker.restore(snapshots, progress: progressReporter)
#endif
            await self?.finishUndoCleanUp(
                result,
                allRemovedIndices: Set(removed.map(\.index)),
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                pairComponents: pairComponents,
                generation: generation
            )
        }
    }

    private func makeCleanUpProgressReporter(
        action: CleanUpProgress.Action,
        generation: UInt64
    ) -> CleanUpWorker.Progress {
        { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, self.cleanUpGeneration == generation, self.isCleaningUp else { return }
                self.cleanUpProgress = CleanUpProgress(action: action, done: done, total: total)
            }
        }
    }

    private func finishUndoCleanUp(
        _ result: RestoreBatchResult,
        allRemovedIndices: Set<Int>,
        previousItemID: String?,
        previousIndex: Int,
        pairComponents: Bool,
        generation: UInt64
    ) {
        guard generation == cleanUpGeneration, isCleaningUp else { return }
        if result.requiresRecovery {
            activeFileOperation = nil
            cleanUpProgress = nil
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            return
        }
        if pairComponents,
           let projection = reprojectItems(
               adding: result.restored.map(\.item)
           ) {
            items = projection.items
        } else {
            items = CleanUpWorker.mergeRestoredItems(
                survivors: items,
                allRemovedIndices: allRemovedIndices,
                restored: result.restored
            )
        }
        emptySessionReason = items.isEmpty
            ? .unavailableAfterFailedRestore
            : nil
        if result.lostPhotos > 0 {
            // Some photos are gone for good (Trash emptied?). Older steps' indices no
            // longer fit `items` and could restore a mark onto the wrong photo.
            undoHistory.removeAll()
            cleanUpError = L10n.plural("%lld items couldn't be restored from the Trash — they may have been deleted there.", result.lostPhotos)
            if result.inconsistentPhotos > 0 {
                cleanUpError? += L10n.text(" For \(L10n.number(result.inconsistentPhotos)), rollback also failed; check both the source folder and Trash.")
            }
            if result.journalFailure {
                cleanUpError? += L10n.text(" Louppe's file-safety checks stopped the operation before another file was touched.")
            }
        }
        finishReplacingItems(currentID: previousItemID, fallbackIndex: previousIndex)
        activeFileOperation = nil
        cleanUpProgress = nil
    }
}
