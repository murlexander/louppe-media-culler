import AppKit
import SwiftUI

struct GridView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.locale) private var locale
    @State private var collectionController = ReviewCollectionController()
    @State private var pointerCurrentID: String?
    var initialViewportReceipt: ReviewCollectionViewportReceipt? = nil
    var onViewportRestored: ((ReviewCollectionViewportReceipt) -> Void)? = nil

    var body: some View {
        // Read here too: macOS 14 may not follow what a GeometryReader's closure reads.
        let _ = (store.currentIndex, store.currentItem?.id)
        grid
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if LOUPPE_TEST_SEAMS
            .background(SessionRenderMarker(.grid))
            #endif
    }

    private var grid: some View {
        let archiveGeneration = store.archiveViewportGeneration
        return GeometryReader { geometry in
            Group {
                if let emptyState = ReviewEmptyState(store: store) {
                    ReviewEmptyStateView(store: store, state: emptyState, topPadding: 80)
                } else {
                    GridCollectionContent(
                        store: store,
                        groups: store.gridGroups,
                        thumbnailSize: store.gridThumbSize,
                        viewportSize: geometry.size,
                        locale: locale,
                        onPointerCurrentChange: suppressFollowForPointerAction,
                        controller: collectionController,
                        showsKnobMonth: store.sort.key == .captureDate && !store.groupedReview.isActive
                    )
                    .equatable()
                    .environment(\.mediaReadAccess, store.mediaReadAccess)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .background(Color.appBackground)
                    .onAppear {
                        pointerCurrentID = nil
                        collectionController.onViewportChange = { receipt in
                            store.recordPinnedViewport(physicalFileID: receipt.physicalFileID,
                                                       topOffset: Double(receipt.topOffset), surface: .grid,
                                                       archiveGeneration: archiveGeneration)
                        }
                        collectionController.onViewportRestored = { receipt in
                            guard archiveGeneration == store.archiveViewportGeneration else { return }
                            onViewportRestored?(receipt)
                        }
                        updateColumnCount(for: geometry.size.width)
                        collectionController.mount(at: initialViewportReceipt, currentID: store.currentItem?.id)
                    }
                    .onChange(of: geometry.size.width) { _, width in
                        updateColumnCount(for: width)
                    }
                    .onChange(of: store.gridThumbSize) { _, _ in
                        updateColumnCount(for: geometry.size.width)
                    }
                    .onChange(of: initialViewportReceipt) { _, receipt in
                        if let receipt { collectionController.restoreViewport(receipt) }
                    }
                    .onChange(of: store.currentItem?.id) {
                        collectionController.currentID = store.currentItem?.id
                        let pointerID = pointerCurrentID
                        pointerCurrentID = nil
                        if let id = store.currentItem?.id, id != pointerID {
                            collectionController.follow(id: id)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func updateColumnCount(for width: CGFloat) {
        store.setGridColumnCount(ReviewCollectionMetrics.gridColumnCount(
            paneWidth: width, thumbnailSize: store.gridThumbSize
        ))
    }

    private func suppressFollowForPointerAction() {
        // Capture the final identity after the synchronous pointer transaction,
        // including filtering. A transaction can return to the observed current;
        // that receipt must never suppress later navigation to a different ID.
        pointerCurrentID = store.currentItem?.id
    }
}

/// Only structural/layout inputs invalidate the collection. Realized cells
/// observe live review state themselves; the host still owns follow and gestures.
struct GridCollectionContent: View, Equatable {
    private struct ProjectionSource: Equatable {
        let owner: ObjectIdentifier
        let groups: [PreparedSessionIndex.VisibleGroup]
    }
    @State private var projectionCache = ReviewCollectionProjectionCache<ProjectionSource>()
    @State private var tileImageSizes = GridTileImageSizes()
    @Environment(\.layoutDirection) private var layoutDirection
    let store: SessionStore
    let groups: [PreparedSessionIndex.VisibleGroup]
    let thumbnailSize: CGFloat
    let viewportSize: CGSize
    let locale: Locale
    let onPointerCurrentChange: () -> Void

    // The callback targets the host's persistent State, so it does not change
    // while the store and collection identity stay the same. Array equality
    // fast-paths shared immutable storage on ordinary store publications.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store
            && lhs.thumbnailSize == rhs.thumbnailSize
            && lhs.viewportSize == rhs.viewportSize
            && lhs.locale == rhs.locale
            && lhs.groups == rhs.groups
            && lhs.showsKnobMonth == rhs.showsKnobMonth
    }

    var controller: ReviewCollectionController? = nil
    /// Dragging the scroller knob names the first visible item's capture
    /// month. Only chronological orders qualify; Grouped Review reorders.
    var showsKnobMonth = false

    var body: some View {
        let source = ProjectionSource(owner: ObjectIdentifier(store), groups: groups)
        let projection = projectionCache.resolve(for: source) {
            return ReviewCollectionProjection(groups: groups, items: store.items, owner: source.owner)
        }
        ReviewCollection(
            projection: projection,
            style: .grid(thumbnailSize: thumbnailSize),
            controller: controller,
            rubberBand: ReviewCollectionRubberBand(
                shouldBegin: { point, frames in
                    let playable = Set(frames.keys.filter {
                        store.items.indices.contains($0) && store.items[$0].isPlayableMedia
                    })
                    // Media of a local item belongs to drag-out; see GridPointerOrigin.
                    let draggable = Set(frames.keys.filter { store.canDragOriginal(at: $0) })
                    return GridRubberBandHitTest.shouldTrackCanvasDrag(
                        startingAt: point, tileFrames: frames, playableVideoIndices: playable,
                        rightToLeft: layoutDirection == .rightToLeft,
                        imageSizes: Dictionary(uniqueKeysWithValues: frames.keys.compactMap { index in
                            guard store.items.indices.contains(index) else { return nil }
                            let item = store.items[index]
                            guard let size = tileImageSizes[item.contentRevision]
                                ?? TileMediaGeometry.imageSize(for: item, loadedImage: ImagePipeline.shared.cachedThumbnail(for: item))
                            else { return nil }
                            return (index, size)
                        }),
                        draggableIndices: draggable)
                },
                changed: { rect, frames in
                    store.setSelection(Set(frames.filter { $0.value.intersects(rect) }.map(\.key)))
                },
                ended: { store.commitSelectionAnchor() }
            ),
            scrollerLabel: showsKnobMonth ? ReviewCollectionScrollerLabel { entry in
                // Read the live sort: SwiftUI may not update inside AppKit's tracking loop.
                guard store.sort.key == .captureDate, !store.groupedReview.isActive,
                      store.items.indices.contains(entry.index), store.items[entry.index].id == entry.id
                else { return nil }
                return store.items[entry.index].captureDate.map(AppDateFormat.yearAndMonth) ?? L10n.text("Unknown date")
            } : nil,
            tiles: MediaTileSource(store: store, isGrid: true,
                                   open: { GridCellActions(store: store, index: $0).openInGallery() },
                                   onPointerCurrentChange: onPointerCurrentChange, imageSizes: tileImageSizes)
        )
    }
}
