import AppKit

/// The look for locations after a folder remembered without them has opened.
enum MapLocationCheck {
    case settled, running
    /// The drive went away or a folder was replaced: a missing location may
    /// still only mean "not read".
    case unfinished
}

/// The map as a third view of the session: what its clicks and keys reach.
extension SessionStore {
    /// The map key: to the map, or back to the view it was opened from.
    func toggleMap() {
        viewMode = viewMode == .map ? mapReview.previousView : .map
    }

    /// Zoom In and Zoom Out change Grid's thumbnails or the map.
    var canZoomView: Bool { viewMode == .grid || viewMode == .map && mapReview.showsPhotos(of: self) }

    func zoomView(larger: Bool) {
        if viewMode == .map { mapReview.zoom(larger: larger) } else { zoomGrid(larger: larger) }
    }

    // MARK: - What a key may touch

    /// On the map a mark or a move to the Trash reaches a selection made on
    /// purpose, or else the current photo while its whole pin is in view. This
    /// answers menus and buttons: there is such a target, if perhaps off screen.
    var mapHasTarget: Bool {
        mapReview.showsPhotos(of: self) && (selectedIndices.count > 1 || isOnMap(loneMapTarget))
    }

    /// The one photo an action would reach without a selection of several. A
    /// selection of one shows no count, so its pin must be in view as well.
    private var loneMapTarget: Int { selectedIndices.first ?? currentIndex }

    /// Nothing is selected, so the current photo's own pin has nothing to add.
    func isOnlyTheCurrentPhoto(_ indices: [Int]) -> Bool { selectedIndices.isEmpty && indices == [currentIndex] }

    /// The gate for every such action without photos of its own. With the
    /// current photo off screen it only brings that into view: the person sees
    /// what the next press will reach.
    func mapAdmitsAction() -> Bool {
        guard viewMode == .map else { return true }
        guard mapHasTarget else { return false }
        return selectedIndices.count > 1 || mapReview.bringIntoView(loneMapTarget)
    }

    // MARK: - Selection

    /// A click on a pin. One photo becomes current; a group is selected. ⇧
    /// adds the pin's photos, and ⌘ adds or removes them. Nothing in between
    /// is touched: the order of the list cannot be seen on a map.
    func selectOnMap(_ indices: [Int], modifiers: NSEvent.ModifierFlags) {
        guard !isFileOperationRunning, let first = indices.first else { return }
        let pin = Set(indices)
        guard modifiers.contains(.command) || modifiers.contains(.shift) else {
            if indices.count == 1 { setIndex(first) } else { select(pin) }
            return
        }
        // As in Grid, the current photo belongs to a selection being extended,
        // but only while its pin can be seen.
        var selection = selectedIndices
        if selection.isEmpty, isOnMap(currentIndex), mapReview.isInView(currentIndex) { selection = [currentIndex] }
        if modifiers.contains(.command), pin.isSubset(of: selection) {
            selection.subtract(pin)
        } else {
            selection.formUnion(pin)
        }
        select(selection)
    }

    private func select(_ selection: Set<Int>) {
        // One photo alone is current, not a selection.
        if selection.count == 1, let only = selection.first { return setIndex(only) }
        setSelection(selection)
        commitSelectionAnchor()
    }

    /// Visible and located, so it has a pin.
    func isOnMap(_ index: Int) -> Bool {
        items.indices.contains(index) && items[index].location != nil && visiblePosition(ofItem: index) != nil
    }

    /// ⌘A on the map: every photo that has a pin.
    func selectAllOnMap() {
        guard !isFileOperationRunning else { return }
        select(Set(visibleIndices.filter { items[$0].location != nil }))
    }

    /// ⌘⇧← and ⌘⇧→ on the map, from a current photo that can be seen.
    func selectToEdgeOnMap(forward: Bool) {
        guard !isFileOperationRunning, let position = visiblePosition(ofItem: currentIndex),
              !isOnMap(currentIndex) || mapReview.bringIntoView(currentIndex) else { return }
        let range = forward ? visibleIndices[position...] : visibleIndices[...position]
        select(Set(range.filter { items[$0].location != nil }))
    }

    /// The next photo with a pin in that direction, or nil at the end.
    func nextOnMap(_ delta: Int) -> Int? {
        guard let position = visiblePosition(ofItem: currentIndex) else {
            return visibleIndices.first { items[$0].location != nil }
        }
        return delta > 0 ? visibleIndices[(position + 1)...].first { items[$0].location != nil }
            : visibleIndices[..<position].last { items[$0].location != nil }
    }

    /// The current photo, or the selected ones, that the map cannot show, for
    /// the notice over it. Marks reach the selected ones only.
    var unlocatedTargets: [Int] {
        selectedIndices.isEmpty
            ? (currentItem.map { $0.location == nil } ?? false ? [currentIndex] : [])
            : selectedIndices.filter { items.indices.contains($0) && items[$0].location == nil }.sorted()
    }

    /// Whatever was selected, only the opened photo stays in play.
    func openInGalleryFromMap(_ index: Int? = nil) {
        guard !isFileOperationRunning, let index = index ?? (currentItem == nil ? nil : currentIndex) else { return }
        setIndex(index)
        viewMode = .gallery
    }

    func showOnly(_ area: GeoArea) { filter.place = .area(area) }

    func showAllPlaces() { filter.place = nil }

    /// Files without a location cannot stand on the map, so they show in Grid.
    func showItemsWithoutLocation() {
        filter.place = .withoutLocation
        viewMode = .grid
    }
}
