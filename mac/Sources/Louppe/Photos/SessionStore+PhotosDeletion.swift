import Foundation
import Photos

/// Clean Up in an Apple Photos review: the items go to Recently Deleted in Photos, never to the Finder Trash.
/// `NativePhotosDeletionLibrary` is the only code that deletes there.
extension SessionStore {
    /// Asks Photos what can go before the confirmation names it.
    func requestPhotosDeletion(_ mode: CleanUpMode) {
        let candidates = photosDeletionCandidates(for: mode), snapshotID = photosBatch?.snapshot.id
        guard !candidates.isEmpty else { return }
        let check = CancelFlag()
        beginPhotosDeletion(check: check)
        Task {
            var problem: String?, plan: PhotosDeletionPlan?
            do { plan = try await photosDeletionPlan(mode, candidates, check) } catch is CancellationError {} catch { problem = Self.photosDeletionProblem(error) }
            endPhotosDeletion()
            guard !check.isSet, photosBatch?.snapshot.id == snapshotID else { return }
            if let plan, !plan.assetIDs.isEmpty {
                photosDeletionPlan = plan
                pendingCleanUp = mode
            } else {
                cleanUpError = problem ?? ([L10n.text("None of these items can be deleted.")] + (plan?.leftOutLines ?? [])).joined(separator: "\n")
            }
        }
    }

    /// Deletes exactly what the confirmation named, or nothing. What counts as deleted is what Photos no longer has.
    func performPhotosDeletion(_ mode: CleanUpMode) {
        guard canCleanUp, let plan = photosDeletionPlan, plan.mode == mode else { return }
        let snapshotID = photosBatch?.snapshot.id
        pendingCleanUp = nil
        photosDeletionPlan = nil
        flushPendingFilter()
        videoPlayback.stop()
        beginPhotosDeletion()
        Task {
            let problem = await delete(plan) { self.photosBatch?.snapshot.id == snapshotID && self.photosDeletionCandidates(for: mode) == plan.candidates }
            endPhotosDeletion()
            cleanUpError = problem
            #if APP_STORE
            appStoreReviewPrompt.jobDidSettle(store: self)
            #endif
        }
    }

    /// Returns what to report: nothing after a complete deletion or a No to macOS's own question.
    private func delete(_ plan: PhotosDeletionPlan, ifStill isCurrent: () -> Bool) async -> String? {
        guard await persistCurrentSessionIfNeededBeforeDiscard()?.canDiscardInMemoryState != false else {
            return persistenceWarning ?? L10n.text("Your latest ratings are not saved. Retry before closing Louppe.")
        }
        var failure: String?
        do {
            let fresh = try await photosDeletionPlan(plan.mode, plan.candidates, CancelFlag())
            guard fresh == plan, isCurrent() else { throw PhotosDeletionError.changed }
            try await photosDeletion.delete(plan)
        } catch PHPhotosError.userCancelled { return nil
        } catch let error as PhotosDeletionError { return Self.photosDeletionProblem(error)
        } catch { failure = error.localizedDescription }
        guard let left = try? await photosDeletion.deletability(of: Array(plan.assetIDs), cancellation: CancelFlag()) else {
            photosReviewIsOutdated()
            return [L10n.text("Louppe couldn’t check what Photos deleted. Use Rescan Folder to see what is left."), failure].compactMap(\.self).joined(separator: "\n")
        }
        let gone = plan.assetIDs.subtracting(left.keys)
        if !gone.isEmpty { await removeDeletedPhotos(gone) }
        recordFinishedJob(.photosCleanUp(isComplete: gone == plan.assetIDs, mode: plan.mode))
        if gone == plan.assetIDs { return nil }
        let result = gone.isEmpty ? L10n.text("Nothing was deleted.")
            : L10n.plural("%@ of %lld items were deleted. The others are still in Photos.", plan.assetIDs.count, arguments: [L10n.number(gone.count)])
        return [result, failure].compactMap(\.self).joined(separator: "\n")
    }

    /// Off the main actor: this can be a whole library.
    private func photosDeletionPlan(_ mode: CleanUpMode, _ candidates: [PhotosDeletionPlan.Candidate], _ cancellation: CancelFlag) async throws -> PhotosDeletionPlan {
        let library = photosDeletion
        return try await Task.detached(priority: .userInitiated) {
            PhotosDeletionPlan(mode: mode, candidates: candidates,
                               deletability: try await library.deletability(of: candidates.map(\.assetID), cancellation: cancellation))
        }.value
    }

    private func photosDeletionCandidates(for mode: CleanUpMode) -> [PhotosDeletionPlan.Candidate] {
        cleanUpTargets(for: mode).compactMap { index in
            items[index].primaryFile.photosMedia.map { .init(assetID: $0.assetID, rating: items[index].rating) }
        }
    }

    private static func photosDeletionProblem(_ error: any Error) -> String {
        switch error {
        case PhotosDeletionError.permissionDenied: L10n.text("Allow read and write access to the Photos library, then try again.")
        case PhotosDeletionError.changed: L10n.text("The items changed after you were asked. Nothing was deleted. Choose them again.")
        default: error.localizedDescription
        }
    }
}

// MARK: - The confirmation's words

extension PhotosDeletionPlan {
    var title: String {
        switch mode {
        case .trashNo: L10n.plural("Delete %lld items marked No from Photos?", assetIDs.count)
        case .keepOnlyYes: L10n.plural("Delete %lld No or Unmarked items from Photos?", assetIDs.count)
        case .selection, .pairedJPEGs, .pairedRAWs: L10n.plural("Delete %lld items from Photos?", assetIDs.count)
        }
    }

    /// Why the rest stays.
    var leftOutLines: [String] {
        [lockedCount == 0 ? nil : L10n.plural("%lld items are left out because Photos can’t delete them: they are shared, synced or already gone.", lockedCount),
         burstCount == 0 ? nil : L10n.plural("%lld burst shots are left out: Photos could delete the rest of the burst with them.", burstCount)]
            .compactMap(\.self)
    }
}

extension SessionStore {
    func photosDeletionMessage(_ plan: PhotosDeletionPlan) -> String {
        var parts: [String] = []
        if plan.mode == .keepOnlyYes {
            parts.append(L10n.plural("Includes %lld No and %lld Unmarked items. Stars and color labels do not protect them.",
                                     counts: [plan.noCount, plan.assetIDs.count - plan.noCount]))
        }
        parts.append(L10n.text("You can recover deleted items from Recently Deleted in Photos for about 30 days. Only the person who added an item to an iCloud Shared Library can recover it. With iCloud Photos, deleted items leave all your devices. Louppe can’t undo this."))
        if photosBatch?.snapshot.query.albumID != nil {
            parts.append(L10n.text("They leave your whole Photos library, not only this album."))
        }
        parts += plan.leftOutLines
        if plan.mode != .selection {
            switch cleanUpScope {
            case .all where isFilterActive:
                parts.append(L10n.plural("All %lld items of this review are considered, even those hidden by filters.", items.count))
            case .filtered where isFilterActive:
                parts.append(L10n.plural("Only %lld visible items are considered; %lld hidden items stay untouched.",
                                         counts: [visibleIndices.count, items.count - visibleIndices.count]))
            case .selected:
                parts.append(L10n.plural("Only %lld selected items are considered.", cleanUpScopeCount(for: .selected)))
            case .all, .filtered: break
            }
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - What it changes in the session

extension SessionStore {
    func beginPhotosDeletion(check: CancelFlag? = nil) {
        photosDeletionCheck = check
        activeFileOperation = .photosDeletion
        beginProgressFlow(.photosDeletion, origin: .sheet)
    }

    func endPhotosDeletion() {
        endProgressFlow()
        photosDeletionCheck = nil
        activeFileOperation = nil
    }

    /// The next Rescan asks Photos again: the list still names deleted items.
    func photosReviewIsOutdated() { photosBatch?.hasDeletedItems = true }

    /// Items that Photos no longer has leave the review. Nothing brings them back here, so there is no Undo
    /// step, and earlier steps only about them go too. Their saved decisions stay: an item recovered in Photos
    /// gets its marks back.
    func removeDeletedPhotos(_ assetIDs: Set<String>) async {
        photosReviewIsOutdated()
        let before = items, sort = sort
        // The file-operation gate keeps the items as they are meanwhile.
        let (kept, facets, index) = await Task.detached(priority: .userInitiated) {
            let kept = before.filter { !($0.primaryFile.photosMedia.map { assetIDs.contains($0.assetID) } ?? false) }
            let facets = SessionOpeningFacets(items: kept)
            var index = PreparedSessionIndex()
            index.rebuildItems(kept, sort: sort, subfolderGroupIDs: facets.subfolderGroupIDs)
            return (kept, facets, index)
        }.value
        let previousItemID = currentItemID, previousIndex = currentIndex
        let removedBefore = items.prefix(previousIndex).count { $0.primaryFile.photosMedia.map { assetIDs.contains($0.assetID) } ?? false }
        clearSelection()
        groupedReview.invalidate(rebuildLayout: false)
        items = kept
        emptySessionReason = items.isEmpty ? .deletedFromPhotos : nil
        rebuildDerivedData(physicalPairs: [], openingFacets: facets, openingIndex: index, openingSort: sort)
        restoreCurrentItem(itemID: previousItemID, fallbackIndex: previousIndex - removedBefore)
        undoHistory.keepMarks(ofFiles: { itemIndexByFileID[$0] != nil })
        applyFilterToAvailableData()
        markSessionChanged()
        saveSession()
    }

    /// Projects the current pairing mode again after one member of a pair leaves or
    /// returns. The scanner stays the only authority on what pairs.
    func reprojectItems(
        adding addedItems: [PhotoItem],
        removingFileIDs: Set<String> = [],
        loadMissingMetadata: Bool = true
    ) -> FolderScanner.PairingProjection? {
        guard let sourceFolder else { return nil }
        let physicalItems = (items + addedItems).flatMap { item in
            item.individualFiles.compactMap { file in
                removingFileIDs.contains(file.id)
                    ? nil
                    : PhotoItem(primaryFile: file)
            }
        }
        return try? FolderScanner.projectPairingMode(
            rawJPEGPairingMode,
            from: physicalItems,
            root: sourceFolder,
            loadMissingMetadata: loadMissingMetadata
        )
    }
}
