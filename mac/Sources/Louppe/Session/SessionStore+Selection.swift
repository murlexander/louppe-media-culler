import AppKit

/// Selecting several items.
extension SessionStore {
    func restoreSelection(itemIDs: Set<String>) {
        let replacementCurrent = selectionState.restore(
            itemIDs: itemIDs, items: items, preparedIndex: preparedIndex, currentIndex: currentIndex)
        if let replacementCurrent { currentIndex = replacementCurrent }
    }

    func restoreCurrentItem(itemID: String?, fallbackIndex: Int) {
        restoreCurrent(itemID.flatMap { preparedIndex.itemIndex(forID: $0) }, fallbackIndex: fallbackIndex)
    }

    func restoreCurrent(_ index: Int?, fallbackIndex: Int) {
        currentIndex = items.isEmpty ? 0 : index ?? min(max(fallbackIndex, 0), items.count - 1)
    }

    /// The multi-selection, otherwise the current photo.
    var effectiveSelection: Set<Int> {
        _ = selectedIndices // A view follows this, not `selectionState`.
        return selectionState.effectiveSelection(
            currentIndex: currentIndex,
            currentIsVisible: preparedIndex.location(forItemIndex: currentIndex) != nil,
            itemCount: items.count
        )
    }

    func visiblePosition(ofItem index: Int) -> Int? {
        preparedIndex.location(forItemIndex: index)?.position
    }

    var effectiveDecisionState: PhotoItemRatingState {
        effectiveMarks.decision
    }

    var effectiveStarRatingState: PhotoItemStarRatingState {
        effectiveMarks.stars
    }

    var effectiveColorLabelState: PhotoItemColorLabelState {
        effectiveMarks.color
    }

    /// Info asks several times per update, so a multi-selection is read once.
    private var effectiveMarks: PhotoItemMetadataState {
        _ = reviewStateRevision
        let isMultiple = selectedIndices.count > 1
        if isMultiple, let cachedSelectionMarks { return cachedSelectionMarks }
        let items = self.items
        var common: PhotoItemMetadataState?
        for index in effectiveSelection where items.indices.contains(index) {
            let next = items[index].metadataState
            common = common?.common(with: next) ?? next
            if common?.isMixedThroughout == true { break }
        }
        let marks = common ?? .unmarked
        if isMultiple { cachedSelectionMarks = marks }
        return marks
    }

    var multiSelectionSummary: PhotoSelectionSummary? {
        guard selectedIndices.count > 1 else { return nil }
        if let cachedSelectionSummary { return cachedSelectionSummary }
        let items = self.items
        let selected = selectedIndices.filter { items.indices.contains($0) }
        guard selected.count > 1 else { return nil }
        let summary = PhotoSelectionSummary(items: items, selected: selected)
        cachedSelectionSummary = summary
        return summary
    }

    func clearSelection() { selectionState.replace(with: [], items: items) }

    /// Browser and Grid share this, so clicks with a modifier act the same.
    func handleThumbnailClick(
        at index: Int,
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        plainClick: () -> Void
    ) {
        guard !isFileOperationRunning else { return }
        if modifiers.contains(.shift) {
            selectRange(to: index)
        } else if modifiers.contains(.command) {
            toggleSelection(of: index)
        } else {
            plainClick()
        }
    }

    /// ⇧-click. The current photo is the anchor and stays current, so another
    /// ⇧-click starts from the same photo.
    func selectRange(to index: Int) {
        guard !isFileOperationRunning else { return }
        selectionState.selectRange(from: currentIndex, to: index, items: items, preparedIndex: preparedIndex)
    }

    func toggleSelection(of index: Int) {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectOnMap([index], modifiers: .command) }
        let replacementCurrent = selectionState.toggle(
            index,
            currentIndex: currentIndex,
            currentIsVisible: preparedIndex.location(forItemIndex: currentIndex) != nil,
            items: items
        )
        // Keep the current photo inside the selection so F/D act where expected.
        if let replacementCurrent {
            currentIndex = replacementCurrent
            prefetchAroundCurrent()
        }
    }

    /// ⌘⇧← and ⌘⇧→, the current photo included.
    func selectToEdge(forward: Bool) {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectToEdgeOnMap(forward: forward) }
        selectionState.selectToEdge(from: currentIndex, forward: forward, items: items, preparedIndex: preparedIndex)
    }

    /// On the map, only photos that have a pin.
    func selectAllVisible() {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectAllOnMap() }
        selectionState.replace(with: Set(visibleIndices), items: items)
    }

    /// A rubber band in the Grid, live. `currentIndex` stays: moving it during the
    /// drag would scroll the Grid under the pointer.
    func setSelection(_ indices: Set<Int>) {
        guard !isFileOperationRunning else { return }
        selectionState.replace(with: indices, items: items)
    }

    /// Parks the current photo on a selected one after a rubber band, so the
    /// keyboard marks what was just outlined.
    func commitSelectionAnchor() {
        guard !isFileOperationRunning else { return }
        guard let anchor =
                selectionState.committedAnchor(currentIndex: currentIndex)
        else { return }
        currentIndex = anchor
        prefetchAroundCurrent()
    }
}
