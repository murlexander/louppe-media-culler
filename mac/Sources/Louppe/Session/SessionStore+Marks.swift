import Foundation

/// Yes, No, stars and colors.
extension SessionStore {
    /// One undoable decision for the current photo or selection, cleared when
    /// every target already has it (`Rating.resolvingDecisionToggle`). Only a new
    /// mark advances, and only with the Review preference on.
    func rate(_ rating: Rating) {
        guard canRateSelection else { return }
        flushPendingFilter()
        guard mapAdmitsAction() else { return }
        // One locked read per file serves the toggle, the tallies and Undo.
        guard let before = beforeImages(for: effectiveSelection.sorted()) else { return }
        let resolved = rating.resolvingDecisionToggle(for: before.decisions)
        // The order before the decision can filter or re-sort the photo: advancing
        // from the order after it would skip the next item.
        let previousOrder = visibleIndices
        let previousIndex = currentIndex
        let previousPosition = preparedIndex.location(forItemIndex: currentIndex)?.position
        let advances = resolved != .undecided
            && ReviewPreferences.load(from: reviewDefaults).advancesAfterDecision
        // Advance from the last marked target in display order, so that a batch is
        // left behind. The current item counts only as a target. A running maximum
        // keeps a whole-folder mark from allocating every position.
        var advanceAnchor: Int?
        if advances {
            for index in before.targets {
                guard let position = preparedIndex.location(forItemIndex: index)?.position else { continue }
                if position > advanceAnchor ?? Int.min { advanceAnchor = position }
            }
        }
        applyRating(resolved, before: before)
        if advances {
            clearSelection()
            advanceAfterDecision(
                position: advanceAnchor,
                in: previousOrder
            )
        } else if preparedIndex.location(forItemIndex: previousIndex) == nil {
            // A hidden photo can't stay current.
            restoreVisibleCurrentAfterDecision(
                position: previousPosition,
                in: previousOrder
            )
        }
    }

    /// A click on a tile's decision badge cycles it. On part of a multi-selection
    /// the whole selection follows in one undoable step and stays selected.
    func toggleRating(at index: Int) {
        // The Info panel's decision button also works beside the map.
        guard canRate, mapAdmitsAction() else { return }
        flushPendingFilter()
        guard items.indices.contains(index) else { return }
        let next: Rating
        switch items[index].rating {
        case .undecided: next = .yes
        case .yes: next = .no
        case .no: next = .undecided
        }
        let targets = targets(at: index)
        if targets == [index] { setIndex(index) }
        if let before = beforeImages(for: targets) { applyRating(next, before: before) }
    }

    /// A tile's menu or VoiceOver decision. Yes and No toggle as with F and D but
    /// never advance, because the action belongs to one tile. On part of a
    /// multi-selection it covers the whole selection in one undoable step.
    func rate(_ rating: Rating, at index: Int) {
        guard canRate else { return }
        flushPendingFilter()
        guard items.indices.contains(index) else { return }
        let targets = targets(at: index)
        if targets == [index] { setIndex(index) }
        rate(rating, all: targets)
    }

    /// A map pin's menu names its own photos.
    func rate(_ rating: Rating, all indices: [Int]) {
        guard canRate else { return }
        flushPendingFilter()
        guard let before = beforeImages(for: indices) else { return }
        applyRating(rating.resolvingDecisionToggle(for: before.decisions), before: before)
    }

    /// An action on one tile of a multi-selection covers the selection.
    func targets(at index: Int) -> [Int] {
        selectedIndices.count > 1 && selectedIndices.contains(index) ? selectedIndices.sorted() : [index]
    }

    /// `before` must have been read in this main-actor turn.
    private func applyRating(_ rating: Rating, before: BeforeImages) {
        let items = self.items
        undoHistory.push(.metadata(.decision, before.files, previousFileID: currentItemID))
        let now = Date()
        let marked: PhotoItemRatingState = switch rating {
        case .yes: .yes
        case .no: .no
        case .undecided: .undecided
        }
        // Marks live in shared storage whose reference doesn't change, so write
        // them all before publishing, or lazy rows draw the old ones.
        for (index, previousState) in zip(before.targets, before.decisions) {
            items[index].setRating(rating, ratedAt: now)
            tally.move(from: previousState, to: marked)
        }
        if rating != .undecided { userDidMark() }
        publishMetadataMutation(.decision, affectedFileIDs: before.files.map(\.fileID),
                                knownDecisions: KnownDecisions(itemIndices: before.targets, state: marked),
                                keepsDecisionFilterMembership: keepsDecisionFilterMembership(from: before.decisions, to: marked))
        scheduleSave()
    }

    /// Undo's before-images and each target's decision from the same locked read.
    private struct BeforeImages {
        let targets: [Int]
        let files: [PhotoFileMetadataSnapshot]
        let decisions: [PhotoItemRatingState]
    }

    private func beforeImages(for targets: [Int]) -> BeforeImages? {
        let items = self.items
        let valid = targets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return nil }
        // One slot per photo; pairs grow it. Undo charges the actual capacity.
        var files: [PhotoFileMetadataSnapshot] = []
        files.reserveCapacity(valid.count)
        var decisions: [PhotoItemRatingState] = []
        decisions.reserveCapacity(valid.count)
        for index in valid {
            let primary = items[index].primaryFile.metadataSnapshot
            let paired = items[index].pairedFile?.metadataSnapshot
            files.append(primary)
            if let paired { files.append(paired) }
            decisions.append(PhotoItemRatingState(primary: primary.rating, paired: paired?.rating))
        }
        return BeforeImages(targets: valid, files: files, decisions: decisions)
    }

    /// Stars and colors never touch the decision and never advance.
    func setStarRating(_ rating: StarRating?) {
        markSelection(.stars) { $0.setStars(rating, changedAt: $1) }
    }

    func setStarRating(_ rating: StarRating?, at index: Int) {
        mark(.stars, at: index) { $0.setStars(rating, changedAt: $1) }
    }

    func setColorLabel(_ label: PhotoColorLabel?) {
        markSelection(.color) { $0.setColor(label, changedAt: $1) }
    }

    func setColorLabel(_ label: PhotoColorLabel?, at index: Int) {
        mark(.color, at: index) { $0.setColor(label, changedAt: $1) }
    }

    private func markSelection(_ dimension: MetadataDimension, _ change: (PhotoItem, Date) -> Void) {
        guard canRateSelection else { return }
        flushPendingFilter()
        guard mapAdmitsAction() else { return }
        mark(dimension, effectiveSelection.sorted(), change)
    }

    private func mark(_ dimension: MetadataDimension, at index: Int, _ change: (PhotoItem, Date) -> Void) {
        guard canRate, items.indices.contains(index) else { return }
        flushPendingFilter()
        mark(dimension, targets(at: index), change)
    }

    private func mark(_ dimension: MetadataDimension, _ targets: [Int], _ change: (PhotoItem, Date) -> Void) {
        guard let before = beforeImages(for: targets) else { return }
        let items = self.items
        undoHistory.push(.metadata(dimension, before.files, previousFileID: currentItemID))
        let now = Date()
        for index in before.targets {
            let previousState = items[index].metadataState
            change(items[index], now)
            tally.move(from: previousState, to: items[index].metadataState)
        }
        publishMetadataMutation(dimension, affectedFileIDs: before.files.map(\.fileID))
        scheduleSave()
    }

    /// Up to 15 decisions clear at once; more ask first.
    func requestClearAllRatings() {
        guard !isFileOperationRunning, archiveRatedCount > 0 else { return }
        if archiveRatedCount > 15 {
            clearAllRatingsConfirmationCount = archiveRatedCount
            isClearAllRatingsConfirmationPresented = true
        } else {
            clearAllRatings()
        }
    }

    /// Clear decisions in the current folder scope; one Undo restores the batch.
    func clearAllRatings() {
        guard !isFileOperationRunning else { return }
        isClearAllRatingsConfirmationPresented = false
        let items = self.items
        let scoped = archiveActionIndices.map { items[$0] }
        let changes = scoped.flatMap { item -> [PhotoFileMetadataSnapshot] in
            guard item.hasAnyRating else { return [] }
            return item.metadataSnapshots.filter { $0.rating != .undecided }
        }
        guard !changes.isEmpty else { return }
        undoHistory.push(.metadata(.decision, changes, previousFileID: currentItemID))
        let now = Date()
        // A deliberate clear is newer review work. Undecided files and their dates
        // stay alone.
        let isFolderScoped = archiveScopeIndices != nil
        for item in scoped {
            let oldState = isFolderScoped ? item.ratingState : nil
            for file in item.individualFiles where file.rating != .undecided {
                file.setRating(.undecided, ratedAt: now)
            }
            if let oldState { tally.move(from: oldState, to: item.ratingState) }
        }
        if !isFolderScoped { tally.clearDecisions() }
        publishMetadataMutation(.decision, affectedFileIDs: changes.map(\.fileID))
        scheduleSave()
    }

    /// Constant time: menus and the palette read it on every publication.
    var canClearArchiveStarsAndLabels: Bool {
        _ = reviewStateRevision
        guard !isFileOperationRunning else { return false }
        if archiveScopeIndices != nil { return archiveScopeStarsOrLabelCount > 0 }
        return unratedStarCount < items.count || noColorCount < items.count
    }

    /// Same rule as Clear All Decisions. Counts only on request.
    func requestClearStarsAndLabels() {
        guard canClearArchiveStarsAndLabels else { return }
        let count = archiveScopeIndices != nil
            ? archiveScopeStarsOrLabelCount
            : items.reduce(0) { $0 + ($1.hasStarsOrColorLabel ? 1 : 0) }
        if count > 15 {
            clearStarsAndLabelsConfirmationCount = count
            isClearStarsAndLabelsConfirmationPresented = true
        } else {
            clearStarsAndLabels()
        }
    }

    /// Decisions and their dates stay. One Undo restores both fields and dates.
    func clearStarsAndLabels() {
        guard !isFileOperationRunning else { return }
        isClearStarsAndLabelsConfirmationPresented = false
        let items = self.items
        var changes: [PhotoFileMetadataSnapshot] = []
        var affected: [Int] = []
        for index in archiveActionIndices where items[index].hasStarsOrColorLabel {
            affected.append(index)
            for snapshot in items[index].metadataSnapshots
                where snapshot.starRating != nil || snapshot.colorLabel != nil {
                changes.append(snapshot)
            }
        }
        guard !changes.isEmpty else { return }
        undoHistory.push(.metadata([.stars, .color], changes, previousFileID: currentItemID))
        let now = Date()
        for index in affected {
            let previousState = items[index].metadataState
            // Empty fields keep their dates.
            for file in items[index].individualFiles {
                if file.starRating != nil { file.setStars(nil, changedAt: now) }
                if file.colorLabel != nil { file.setColor(nil, changedAt: now) }
            }
            tally.move(from: previousState, to: items[index].metadataState)
        }
        publishMetadataMutation([.stars, .color], affectedFileIDs: changes.map(\.fileID))
        scheduleSave()
    }
}
