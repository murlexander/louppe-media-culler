import SwiftUI

/// The Browser: an optional vertical column of thumbnails along the left edge
/// of the Gallery view, with a small gray group label above each sort group
/// (shooting day, camera, subfolder… depending on the active sort key).
struct BrowserView: View {
    /// The padded thumbnail column plus a native non-overlay scrollbar gutter.
    static let width = ReviewCollectionMetrics.browserWidth

    @ObservedObject var store: SessionStore
    @Environment(\.locale) private var locale
    @State private var collectionController = ReviewCollectionController()
    @State private var suppressNextFollow = false
    var initialViewportReceipt: ReviewCollectionViewportReceipt? = nil
    var onViewportRestored: ((ReviewCollectionViewportReceipt) -> Void)? = nil

    var body: some View {
        // Read here too: macOS 14 may not follow what a GeometryReader's closure reads.
        let _ = (store.currentIndex, store.currentItem?.id)
        let archiveGeneration = store.archiveViewportGeneration
        GeometryReader { geometry in
            BrowserCollectionContent(
                store: store,
                entries: store.browserEntries,
                viewportSize: geometry.size,
                locale: locale,
                onPlainClick: { index in
                    if index != store.currentIndex { suppressNextFollow = true }
                    store.setIndex(index)
                },
                controller: collectionController,
                groups: store.gridGroups
            )
            .equatable()
            .environment(\.mediaReadAccess, store.mediaReadAccess)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onAppear {
                collectionController.onViewportChange = { receipt in
                            store.recordPinnedViewport(physicalFileID: receipt.physicalFileID,
                                                       topOffset: Double(receipt.topOffset), surface: .browser,
                                                       archiveGeneration: archiveGeneration)
                        }
                collectionController.onViewportRestored = { receipt in
                    guard archiveGeneration == store.archiveViewportGeneration else { return }
                    onViewportRestored?(receipt)
                }
                // A restored receipt positions the viewport without following;
                // the current tile still needs tracking for later reorders.
                collectionController.currentID = store.currentItem?.id
                if let initialViewportReceipt {
                    collectionController.restoreViewport(initialViewportReceipt)
                } else if let id = store.currentItem?.id {
                    collectionController.follow(id: id)
                }
            }
            .onChange(of: initialViewportReceipt) { _, receipt in
                if let receipt { collectionController.restoreViewport(receipt) }
            }
            .onChange(of: store.currentItem?.id) {
                collectionController.currentID = store.currentItem?.id
                if suppressNextFollow {
                    suppressNextFollow = false
                } else if let id = store.currentItem?.id {
                    collectionController.follow(id: id)
                }
            }
        }
    }
}

/// Store publications update realized rows directly without reconstructing
/// the full lazy collection's identity map on each navigation or selection.
struct BrowserCollectionContent: View, Equatable {
    private struct ProjectionSource: Equatable {
        let owner: ObjectIdentifier
        let groups: [PreparedSessionIndex.VisibleGroup]
    }
    @State private var projectionCache = ReviewCollectionProjectionCache<ProjectionSource>()
    let store: SessionStore
    let entries: [PreparedSessionIndex.VisibleEntry]
    let viewportSize: CGSize
    let locale: Locale
    let onPlainClick: (Int) -> Void

    // Shared immutable storage takes Array equality's identity fast path for
    // current/selection publications. Headers still invalidate on regrouping.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store
            && lhs.viewportSize == rhs.viewportSize
            && lhs.locale == rhs.locale
            && lhs.entries == rhs.entries
            && lhs.groups == rhs.groups
    }

    var controller: ReviewCollectionController? = nil
    var groups: [PreparedSessionIndex.VisibleGroup]? = nil

    var body: some View {
        let groups = groups ?? store.gridGroups
        let source = ProjectionSource(owner: ObjectIdentifier(store), groups: groups)
        let projection = projectionCache.resolve(for: source) {
            return ReviewCollectionProjection(groups: groups, items: store.items, owner: source.owner)
        }
        ReviewCollection(projection: projection,
                         style: .browser, controller: controller,
                         tiles: MediaTileSource(store: store, isGrid: false, open: onPlainClick))
    }
}
