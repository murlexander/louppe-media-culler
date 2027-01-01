import AppKit
import SwiftUI

/// The actions behind the Grid's clicks and VoiceOver's.
@MainActor
struct GridCellActions {
    let store: SessionStore
    let index: Int
    var onPointerCurrentChange: () -> Void = {}

    func selectPhoto(
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) {
        store.handleThumbnailClick(at: index, modifiers: modifiers) {
            let changesCurrent = index != store.currentIndex
            store.setIndex(index)
            if changesCurrent { onPointerCurrentChange() }
        }
    }

    func openInGallery() {
        store.setIndex(index)
        store.viewMode = .gallery
    }

    /// Every press counts, whatever AppKit's click count says: photographers
    /// cycle quickly, and a second or third click is still meant.
    func cycleRating() {
        guard store.canRate,
              store.items.indices.contains(index)
        else {
            return
        }
        let ratesExistingSelection =
            store.selectedIndices.count > 1
            && store.selectedIndices.contains(index)
        let changesCurrent = !ratesExistingSelection && index != store.currentIndex
        store.toggleRating(at: index)
        if changesCurrent { onPointerCurrentChange() }
    }
}

/// Where a Grid pointer-down belongs. One classification decides both the
/// rubber band (canvas only) and the media drag surface (media only), so a
/// gesture has exactly one owner from mouse-down to mouse-up.
enum GridPointerOrigin: Equatable {
    /// Gaps, letterbox, captions and ineligible media: rubber-band selection.
    case canvas
    /// Fitted media of a tile whose originals can be dragged out.
    case media(Int)
    /// Decision or Play target: the native control owns it.
    case control
}

/// Classifies where a Grid drag starts from the tile geometry selection
/// already has, without a GeometryReader for every control.
enum GridRubberBandHitTest {
    private static let ratingControlRegionSize = TileBadgeLayout.decisionTargetSize + TileBadgeLayout.inset
    /// Conservatively covers the native large circular Play button without
    /// making the surrounding photo difficult to use as a drag origin.
    private static let playbackControlRegionSize = TileBadgeLayout.playbackTargetSize

    static func shouldTrackCanvasDrag(
        startingAt point: CGPoint,
        tileFrames: [Int: CGRect],
        playableVideoIndices: Set<Int>,
        rightToLeft: Bool = false,
        imageSizes: [Int: CGSize] = [:],
        draggableIndices: Set<Int> = []
    ) -> Bool {
        origin(startingAt: point, tileFrames: tileFrames, playableVideoIndices: playableVideoIndices,
               rightToLeft: rightToLeft, imageSizes: imageSizes,
               draggableIndices: draggableIndices) == .canvas
    }

    static func origin(
        startingAt point: CGPoint,
        tileFrames: [Int: CGRect],
        playableVideoIndices: Set<Int>,
        rightToLeft: Bool = false,
        imageSizes: [Int: CGSize] = [:],
        draggableIndices: Set<Int> = []
    ) -> GridPointerOrigin {
        guard let (index, tileFrame) = tileFrames.first(where: {
            $0.value.contains(point)
        }) else {
            return .canvas
        }

        // The square above the filename.
        let slotFrame = CGRect(
            x: tileFrame.minX,
            y: tileFrame.minY,
            width: tileFrame.width,
            height: tileFrame.width
        )
        guard slotFrame.contains(point) else { return .canvas }
        let mediaFrame = TileMediaGeometry.fittedRect(in: slotFrame, imageSize: imageSizes[index],
                                                      alignment: .bottom)

        // The same target the tile lays out, widened by the shared inset
        // toward the photo's top trailing corner.
        let target = TileBadgeLayout.decisionTarget(inPhoto: mediaFrame)
        let ratingFrame = CGRect(
            x: rightToLeft ? mediaFrame.minX : mediaFrame.maxX - ratingControlRegionSize,
            y: target.minY - TileBadgeLayout.inset,
            width: ratingControlRegionSize,
            height: ratingControlRegionSize
        )
        if ratingFrame.contains(point) { return .control }
        if playableVideoIndices.contains(index) {
            let halfPlaybackSize = playbackControlRegionSize / 2
            let playbackFrame = CGRect(
                x: mediaFrame.midX - halfPlaybackSize,
                y: mediaFrame.midY - halfPlaybackSize,
                width: playbackControlRegionSize,
                height: playbackControlRegionSize
            )
            if playbackFrame.contains(point) { return .control }
        }

        if draggableIndices.contains(index), mediaFrame.contains(point) { return .media(index) }
        return .canvas
    }
}
