import Foundation

/// Indices are for drawing the current items. IDs survive a rescan or a
/// structural rebuild.
struct SelectionState: Equatable {
    private(set) var indices: Set<Int> = []
    private(set) var itemIDs: Set<String> = []

    /// Drops indices outside the current items.
    mutating func replace(with candidates: Set<Int>, items: [PhotoItem]) {
        let valid = candidates.filter { items.indices.contains($0) }
        itemIDs = Set(valid.map { items[$0].id })
        if indices != valid { indices = valid }
    }

    func effectiveSelection(
        currentIndex: Int,
        currentIsVisible: Bool,
        itemCount: Int
    ) -> Set<Int> {
        if !indices.isEmpty { return indices }
        guard currentIsVisible,
              (0..<itemCount).contains(currentIndex) else { return [] }
        return [currentIndex]
    }

    mutating func retainVisible(items: [PhotoItem], preparedIndex: PreparedSessionIndex) {
        replace(with: indices.filter { preparedIndex.location(forItemIndex: $0) != nil }, items: items)
    }

    /// Returns a replacement current index when the old current photo is no
    /// longer in the restored selection.
    mutating func restore(
        itemIDs desiredItemIDs: Set<String>,
        items: [PhotoItem],
        preparedIndex: PreparedSessionIndex,
        currentIndex: Int
    ) -> Int? {
        let visible = desiredItemIDs.compactMap { preparedIndex.itemIndex(forID: $0) }
            .filter { preparedIndex.location(forItemIndex: $0) != nil }
        replace(with: Set(visible), items: items)
        return replacementCurrentIndex(
            currentIndex: currentIndex,
            preparedIndex: preparedIndex
        )
    }

    /// Filtering and structural restores keep the displayed photo inside a
    /// surviving explicit selection, in the current review order.
    func replacementCurrentIndex(
        currentIndex: Int,
        preparedIndex: PreparedSessionIndex
    ) -> Int? {
        guard !indices.isEmpty, !indices.contains(currentIndex) else {
            return nil
        }
        return indices.min {
            (preparedIndex.location(forItemIndex: $0)?.position ?? $0)
                < (preparedIndex.location(forItemIndex: $1)?.position ?? $1)
        }
    }

    mutating func selectRange(from anchorIndex: Int, to targetIndex: Int,
                              items: [PhotoItem], preparedIndex: PreparedSessionIndex) {
        guard let target = preparedIndex.location(forItemIndex: targetIndex)?.position else { return }
        let anchor = preparedIndex.location(forItemIndex: anchorIndex)?.position ?? target
        replace(with: Set(preparedIndex.visibleIndices[min(anchor, target)...max(anchor, target)]), items: items)
    }

    /// Returns a replacement current index when the current item just left
    /// the selection.
    mutating func toggle(
        _ index: Int,
        currentIndex: Int,
        currentIsVisible: Bool,
        items: [PhotoItem]
    ) -> Int? {
        guard items.indices.contains(index) else { return nil }
        var updated = effectiveSelection(
            currentIndex: currentIndex,
            currentIsVisible: currentIsVisible,
            itemCount: items.count
        )
        if updated.contains(index), updated.count > 1 {
            updated.remove(index)
        } else {
            updated.insert(index)
        }
        replace(
            with: updated == [currentIndex] ? [] : updated,
            items: items
        )
        guard !indices.isEmpty, !indices.contains(currentIndex) else {
            return nil
        }
        return indices.contains(index) ? index : indices.min()
    }

    mutating func selectToEdge(from currentIndex: Int, forward: Bool,
                               items: [PhotoItem], preparedIndex: PreparedSessionIndex) {
        guard let position = preparedIndex.location(forItemIndex: currentIndex)?.position else { return }
        let visible = preparedIndex.visibleIndices
        replace(with: Set(forward ? visible[position...] : visible[...position]), items: items)
    }

    /// Grid leaves current alone during a drag, so it can't auto-scroll beneath
    /// the pointer. This is the anchor after it.
    func committedAnchor(currentIndex: Int) -> Int? {
        guard !indices.isEmpty,
              !indices.contains(currentIndex) else { return nil }
        return indices.min()
    }
}
