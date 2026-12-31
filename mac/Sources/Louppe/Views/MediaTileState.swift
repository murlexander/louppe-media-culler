import Foundation

/// Everything a Browser or Grid tile shows of the store. `BrowserRow` and
/// `GridCell` read it when the store publishes and when the current photo, the
/// selection or marks change, and rebuild the tile only when it differs, so the
/// rule for `BrowserTile` and `GridTile` is:
///
/// - What they show comes from here. A store value read in their `body` instead
///   would go stale; add it here.
/// - The store they hold is for actions and for child views that observe it
///   (`QualityCueTileIcons`, `MediaTileContextMenu`).
/// - An action first checks that the list still holds this photo at `index`.
///
/// View state and environment values (layout direction, appearance, language,
/// accent) need no entry: SwiftUI re-runs a body that reads them.
struct MediaTileState: Equatable {
    let index: Int
    /// All that the scan and pairing know, but none of what copies of an item
    /// share; `revision` and `marks` snapshot that.
    let item: PhotoItem
    let revision: PhotoContentRevision
    let marks: PhotoItemMetadataState
    let isCurrent: Bool
    let isSelected: Bool
    let canRate: Bool
    /// Room kept for cue icons, also while there are none.
    let reservesCueRow: Bool
    /// Grid's Play button. `GridCell` also observes `PlayStatePublication` for it.
    let isPlaying: Bool

    /// Nil when the list no longer holds the photo there: a tile reads the
    /// store on its own, before the collection learns of a new list.
    @MainActor
    init?(store: SessionStore, index: Int, id: String) {
        guard store.items.indices.contains(index), store.items[index].id == id else { return nil }
        self.index = index
        item = store.items[index]
        revision = item.contentRevision
        _ = store.reviewStateRevision
        marks = item.metadataState
        isCurrent = index == store.currentIndex
        isSelected = store.selectedIndices.contains(index)
        canRate = store.canRate
        reservesCueRow = item.mediaKind == .photo && store.qualityCuePreferences.hasEnabledRules
        isPlaying = store.videoPlayback.isPlaying && store.videoPlayback.isActive(item)
    }
}
