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
    var onViewportChange: ((ReviewCollectionViewportReceipt) -> Void)? = nil
    var onViewportRestored: ((ReviewCollectionViewportReceipt) -> Void)? = nil

    var body: some View {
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
                            onViewportChange?(receipt)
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

    #if LOUPPE_TEST_SEAMS
    static var didConstruct: (() -> Void)?
    static var didBuildProjection: (() -> Void)?
    static var didConstructSnapshot: ((Self) -> Void)?
    #endif

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = Self.didConstruct?()
        let _ = Self.didConstructSnapshot?(self)
        #endif
        let groups = groups ?? store.gridGroups
        let source = ProjectionSource(owner: ObjectIdentifier(store), groups: groups)
        let projection = projectionCache.resolve(for: source) {
            #if LOUPPE_TEST_SEAMS
            Self.didBuildProjection?()
            #endif
            let items = store.items
            return ReviewCollectionProjection(sections: groups.map { group in
                ReviewCollectionSection(
                    id: String(describing: group.id), title: group.title,
                    entries: group.entries.compactMap { entry in
                        guard items.indices.contains(entry.index) else { return nil }
                        return ReviewCollectionEntry(id: entry.id, index: entry.index,
                            physicalFileIDs: items[entry.index].physicalFileIDs)
                    }
                )
            }, owner: source.owner)
        }
        ReviewCollection(projection: projection,
                         style: .browser, controller: controller) { entry in
            AnyView(BrowserRow(store: store, index: entry.index, id: entry.id) { onPlainClick(entry.index) })
        }
    }
}

/// One Browser strip row. It observes the store directly: the LazyVStack's
/// diff of already-created rows is not a reliable invalidation path on macOS
/// (rows froze their badges and current-photo frame until the view was
/// recreated, most visibly after Clear All Decisions), so a row must never
/// depend on the container to learn about store changes. Do not turn this
/// back into a plain value subtree.
struct BrowserRow: View {
    @ObservedObject var store: SessionStore
    let index: Int
    let id: String
    /// Runs on an unmodified click; the parent supplies it so the
    /// suppress-follow flag stays BrowserView @State.
    let onPlainClick: () -> Void

    #if LOUPPE_TEST_SEAMS
    static var didEvaluateBody: ((String) -> Void)?
    #endif

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = Self.didEvaluateBody?(id)
        #endif
        // The bounds check stays inside the row: it re-renders independently
        // of the parent, and visibleIndices must never outlive items.
        if store.items.indices.contains(index), store.items[index].id == id {
            let item = store.items[index]
            ThumbnailView(
                    item: item,
                    isCurrent: item.id == store.currentItem?.id,
                    isSelected: store.selectedIndices.contains(index),
                    // This observed row rebuilds the thumbnail's scalar
                    // metadata snapshots when shared file decisions change.
                    showsRatingBadge: true,
                    badgePlacement: .browser(reservesCueRow: item.mediaKind == .photo
                        && store.qualityCuePreferences.hasEnabledRules),
                    browserCues: AnyView(QualityCueTileIcons(store: store, item: item, wraps: true)),
                    tileOverlay: AnyView(
                        ZStack {
                            // Native pointer surface; the cue icons let clicks through:
                            // ⇧-click: range · ⌘-click: add/remove · click: jump,
                            // committed on mouse-up. A drag past 8 points copies
                            // the originals out instead; one-finger touch scrolls.
                            GridImmediateClickSurface(
                                onSingleClick: { modifiers in
                                    store.handleThumbnailClick(at: index, modifiers: modifiers,
                                                               plainClick: onPlainClick)
                                },
                                onDoubleClick: nil,
                                dragPlan: { _, bounds in
                                    guard store.canDragOriginal(at: index) else { return nil }
                                    let revision = item.contentRevision
                                    return { store.originalFileDragPlan(index: index, revision: revision,
                                                                        mediaFrame: bounds) }
                                },
                                photoID: item.id
                            )
                            .accessibilityHidden(true)
                        }
                    )
                )
                .frame(width: ReviewCollectionMetrics.browserTileWidth,
                       height: ReviewCollectionMetrics.browserTileHeight)
                .mediaTileAccessibility(
                    item: item,
                    isCurrent: item.id == store.currentItem?.id,
                    isSelected: store.selectedIndices.contains(index),
                    showActionTitle: L10n.text("Show in Gallery"),
                    isStillListed: { store.holdsItem(item.contentRevision, at: index) },
                    show: onPlainClick,
                    open: onPlainClick,
                    canRate: store.canRate,
                    rate: { rating in
                        store.rate(rating, at: index)
                    },
                    setStars: { stars in
                        store.setStarRating(stars, at: index)
                    },
                    setColor: { label in
                        store.setColorLabel(label, at: index)
                    },
                    toggleSelection: {
                        store.toggleSelection(of: index)
                    }
                )
                .contextMenu {
                    MediaTileContextMenu(store: store, index: index, revision: item.contentRevision, open: onPlainClick)
                }
        }
    }
}
