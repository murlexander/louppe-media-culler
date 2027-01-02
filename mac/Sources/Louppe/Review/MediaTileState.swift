import Foundation

/// Everything a Browser or Grid tile shows of the store, besides its quality
/// cues. `MediaTileView` reads it after every publication, `reviewWillChange`
/// included, and draws again only when it differs, so a store value the tile
/// reads anywhere else would go stale: add it here. Appearance, language and
/// accent are in `MediaTileLook`.
struct MediaTileState: Equatable {
    let index: Int
    /// All that the scan and pairing know, but none of what copies of an item
    /// share; `revision` and `marks` snapshot that.
    let item: PhotoItem
    let revision: PhotoContentRevision
    let marks: PhotoItemMetadataState
    /// Files from the cache carry no saved marks.
    let areMarksKnown: Bool
    let isCurrent: Bool
    let isSelected: Bool
    let canRate: Bool
    /// Room kept for cue icons, also while there are none.
    let reservesCueRow: Bool
    /// Grid shows the video in place of its picture, playing or paused.
    let isInPlayer: Bool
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
        areMarksKnown = true
        isCurrent = index == store.currentIndex
        isSelected = store.selectedIndices.contains(index)
        canRate = store.canRate
        reservesCueRow = item.mediaKind == .photo && store.qualityCues.preferences.hasEnabledRules
        isInPlayer = store.videoPlayback.isActive(item)
        isPlaying = isInPlayer && store.videoPlayback.isPlaying
    }

    @MainActor
    init?(opening: OpeningSessionState, index: Int, id: String) {
        guard opening.items.indices.contains(index), opening.items[index].id == id else { return nil }
        self.index = index
        item = opening.items[index]
        revision = item.contentRevision
        marks = item.metadataState
        areMarksKnown = opening.showsSavedMarks
        isCurrent = opening.currentItem?.id == id
        isSelected = opening.selectedIDs.contains(id)
        (canRate, reservesCueRow, isInPlayer, isPlaying) = (false, false, false, false)
    }
}
