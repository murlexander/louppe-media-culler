import AppKit
import SwiftUI

/// The Grid view: click a photo to make it current, use its rating control to
/// cycle the decision, double-click to open it in the Gallery view, and
/// click-and-drag to rubber-band-select several photos at once. Days are
/// separated by a horizontal line and each day starts on a fresh row.
/// ⌘+/⌘− resize the tiles; W toggles photo info.
struct GridView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.locale) private var locale
    @State private var collectionController = ReviewCollectionController()
    @State private var pointerCurrentID: String?
    var initialViewportReceipt: ReviewCollectionViewportReceipt? = nil
    var onViewportRestored: ((ReviewCollectionViewportReceipt) -> Void)? = nil

    var body: some View {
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
                        showsKnobMonth: store.sort.key == .captureDate && !store.isGroupedReviewActive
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
                        // A restored receipt positions the viewport without following;
                        // the current tile still needs tracking for later reorders.
                        collectionController.currentID = store.currentItem?.id
                        if let initialViewportReceipt {
                            collectionController.restoreViewport(initialViewportReceipt)
                        } else if let id = store.currentItem?.id {
                            collectionController.follow(id: id)
                        }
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
                guard store.sort.key == .captureDate, !store.isGroupedReviewActive,
                      store.items.indices.contains(entry.index), store.items[entry.index].id == entry.id
                else { return nil }
                return store.items[entry.index].captureDate.map(AppDateFormat.yearAndMonth) ?? L10n.text("Unknown date")
            } : nil,
            tiles: MediaTileSource(store: store, isGrid: true,
                                   open: { GridCellActions(store: store, index: $0).openInGallery() },
                                   onPointerCurrentChange: onPointerCurrentChange, imageSizes: tileImageSizes)
        ) { entry in
            AnyView(GridCell(store: store, index: entry.index, id: entry.id,
                             onPointerCurrentChange: onPointerCurrentChange,
                             tileImageSizes: tileImageSizes))
        }
    }
}

/// One live Grid tile. Like BrowserRow, it observes the store directly because
/// macOS lazy containers can retain an already-created value subtree after the
/// shared per-file rating storage changes. Keeping the observation here makes
/// the badge, selection frame, and accessibility value update immediately; the
/// tile is rebuilt only when its `MediaTileState` differs.
struct GridCell: View {
    @ObservedObject var store: SessionStore
    /// Playback starts, stops and ends without a store publication.
    @ObservedObject private var playState: PlayStatePublication
    let index: Int
    let id: String
    let onPointerCurrentChange: () -> Void
    let tileImageSizes: GridTileImageSizes

    init(store: SessionStore, index: Int, id: String, onPointerCurrentChange: @escaping () -> Void,
         tileImageSizes: GridTileImageSizes) {
        self.store = store
        playState = store.videoPlayback.playStatePublication
        self.index = index
        self.id = id
        self.onPointerCurrentChange = onPointerCurrentChange
        self.tileImageSizes = tileImageSizes
    }

    #if LOUPPE_TEST_SEAMS
    static var didEvaluateBody: ((String) -> Void)?
    #endif

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = Self.didEvaluateBody?(id)
        #endif
        if let state = MediaTileState(store: store, index: index, id: id) {
            GridTile(store: store, state: state, onPointerCurrentChange: onPointerCurrentChange,
                     tileImageSizes: tileImageSizes)
                .equatable()
        }
    }
}

/// The cell's content. It shows only `state`; see `MediaTileState`.
struct GridTile: View, Equatable {
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var decisionTarget = 0
    let store: SessionStore
    let state: MediaTileState
    let onPointerCurrentChange: () -> Void
    let tileImageSizes: GridTileImageSizes

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.tileImageSizes === rhs.tileImageSizes && lhs.state == rhs.state
    }

    #if LOUPPE_TEST_SEAMS
    static var didEvaluateBody: ((String) -> Void)?
    #endif

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = Self.didEvaluateBody?(state.item.id)
        #endif
        let item = state.item, index = state.index
        let actions = GridCellActions(
            store: store,
            index: index,
            onPointerCurrentChange: onPointerCurrentChange
        )
        let isStillListed = { store.holdsItem(item.contentRevision, at: index) }
        let select: (NSEvent.ModifierFlags) -> Void = { if isStillListed() { actions.selectPhoto(modifiers: $0) } }
        let open = { if isStillListed() { actions.openInGallery() } }
        VStack(spacing: ReviewCollectionMetrics.captionSpacing) {
            ZStack {
                // A representable has a 100x100 default ideal size. Keep
                // it in an overlay so it receives the media square's real
                // size without participating in the Grid cell's layout.
                Color.clear
                    .overlay {
                        GridImmediateClickSurface(
                            onSingleClick: select,
                            onDoubleClick: open,
                            dragPlan: { point, bounds in mediaDragResolver(item: item, point: point, slot: bounds) },
                            photoID: item.id
                        )
                        .mediaTileAccessibility(
                            item: item,
                            marks: state.marks,
                            isCurrent: state.isCurrent,
                            isSelected: state.isSelected,
                            showActionTitle: L10n.text("Make Current"),
                            isStillListed: isStillListed,
                            show: {
                                actions.makeCurrent()
                            },
                            open: {
                                actions.openInGallery()
                            },
                            canRate: state.canRate,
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
                    }

                ThumbnailView(
                    item: item,
                    marks: state.marks,
                    isCurrent: state.isCurrent,
                    isSelected: state.isSelected,
                    showsRatingBadge: false,
                    videoPlayback: store.videoPlayback,
                    mediaAlignment: .bottom,
                    gridControls: .init(reservesCueRow: state.reservesCueRow,
                                        showsPlayback: item.isPlayableMedia,
                                        reservesCaption: item.isAudio && item.isPlayableMedia),
                    tileOverlay: AnyView(tileControls(item: item, actions: actions)),
                    onImageSizeChange: tileImageSizes.report
                )
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)

            ReviewGridCaption(title: item.displayName)
                .accessibilityHidden(true)
                .overlay {
                    GridImmediateClickSurface(
                        onSingleClick: select,
                        onDoubleClick: open,
                        photoID: item.id
                    )
                    .accessibilityHidden(true)
                }
        }
        .frame(maxWidth: .infinity)
        .contextMenu {
            MediaTileContextMenu(store: store, index: index, revision: state.revision, open: actions.openInGallery)
        }
    }

    /// Only a down on this tile's fitted media (not its controls or letterbox)
    /// arms drag-out; the rubber band's classification uses the same rule.
    /// Mouse-down does only this geometry; the originals resolve at the threshold.
    private func mediaDragResolver(item: PhotoItem, point: CGPoint, slot: CGRect) -> OriginalFileDragArm.Resolver? {
        let index = state.index
        guard store.canDragOriginal(at: index), store.items[index].contentRevision == item.contentRevision
        else { return nil }
        let imageSize = tileImageSizes[item.contentRevision]
            ?? TileMediaGeometry.imageSize(for: item, loadedImage: ImagePipeline.shared.cachedThumbnail(for: item))
        let origin = GridRubberBandHitTest.origin(
            startingAt: point, tileFrames: [index: slot],
            playableVideoIndices: item.isPlayableMedia ? [index] : [],
            rightToLeft: layoutDirection == .rightToLeft,
            imageSizes: imageSize.map { [index: $0] } ?? [:],
            draggableIndices: [index])
        guard origin == .media(index) else { return nil }
        let media = TileMediaGeometry.fittedRect(in: slot, imageSize: imageSize, alignment: .bottom)
        let revision = item.contentRevision
        return { [store, index] in
            store.originalFileDragPlan(index: index, revision: revision, mediaFrame: media)
        }
    }

    private func tileControls(item: PhotoItem, actions: GridCellActions) -> some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay {
                DecisionBadgeLayout {
                    Button {
                        if store.holdsItem(item.contentRevision, at: state.index) { actions.cycleRating() }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(DecisionTargetStyle(photoID: item.id) { decisionTarget += 1 })
                    .id(decisionTarget)
                    .disabled(!state.canRate)
                    .help(L10n.text("Change Yes/No decision"))
                    .accessibilityLabel(L10n.text("Change decision for \(item.displayName)"))
                    .accessibilityValue(
                        MediaTileAccessibility.decisionDescription(
                            for: state.marks.decision
                        )
                    )

                    RatingBadge(
                        rating: state.marks.decision.effectiveRating,
                        isMixed: state.marks.decision == .mixed,
                        size: TileBadgeLayout.height
                    )
                    .opacity(state.canRate ? 1 : 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomLeading) {
                QualityCueTileIcons(store: store, item: item)
                    .padding(TileBadgeLayout.inset)
            }
            .overlay { playbackButton(item: item) }
    }

    /// Centered on the fitted media, not the square slot: Grid tiles
    /// bottom-align media, so the slot center can sit on a landscape
    /// clip's top edge. Matches GridRubberBandHitTest's playback frame.
    @ViewBuilder
    private func playbackButton(item: PhotoItem) -> some View {
        if item.isPlayableMedia {
            let isPlaying = state.isPlaying, index = state.index
            let title = isPlaying
                ? L10n.text("Pause \(L10n.label(item.mediaKind.singularLabel))")
                : L10n.text("Play \(L10n.label(item.mediaKind.singularLabel))")
            let toggle = {
                guard store.holdsItem(item.contentRevision, at: index) else { return }
                if index != store.currentIndex {
                    store.setIndex(index)
                    onPointerCurrentChange()
                }
                store.videoPlayback.toggle(item)
            }
            let symbol = Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .frame(width: 24, height: 24)
            Group {
                if #available(macOS 26.0, *) {
                    // No fixed ink: glass sets its label's appearance from the
                    // frame behind it, so Play reads over white frames too.
                    Button(action: toggle) { symbol }
                        .buttonStyle(.glass)
                } else {
                    Button(action: toggle) { symbol.foregroundStyle(.white) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .tint(isPlaying ? Color.louppeFilledAccent : Color(nsColor: .darkGray))
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .id(item.id)
            .help(title)
            .accessibilityLabel(title)
        }
    }
}

/// Draws nothing, like a plain button around a clear label. A press, keyboard
/// focus or VoiceOver element must end when the tile takes another photo, so
/// only then is the button replaced: a new one costs a third of a refilled tile.
struct DecisionTargetStyle: ButtonStyle {
    let photoID: String
    let replace: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Target(label: configuration.label, isPressed: configuration.isPressed, photoID: photoID, replace: replace)
    }

    /// A press that slid off still acts when it returns, though it no longer
    /// reads as pressed. SwiftUI doesn't tell when it ends, so a finished click
    /// also counts; the replacement it causes starts over.
    static func outlivesItsPhoto(isPressed: Bool, wasPressed: Bool, isFocused: Bool, wasReadByAccessibility: Bool) -> Bool {
        isPressed || wasPressed || isFocused || wasReadByAccessibility
    }

    private struct Target: View {
        @Environment(\.isFocused) private var isFocused
        @Environment(\.tileMenuUse) private var tileUse
        @State private var wasPressed = false
        let label: Configuration.Label
        let isPressed: Bool
        let photoID: String
        let replace: () -> Void

        var body: some View {
            label
                .onChange(of: isPressed) { wasPressed = true }
                .onChange(of: photoID) {
                    if outlivesItsPhoto(isPressed: isPressed, wasPressed: wasPressed, isFocused: isFocused,
                                        wasReadByAccessibility: tileUse?.wasReadByAccessibility == true) { replace() }
                }
        }
    }
}

/// A native pointer surface that commits a single click on mouse-up without
/// waiting for AppKit's double-click interval. The former exclusive pair of
/// SwiftUI TapGestures deliberately delayed selection until the double-click
/// recognizer failed. Here the first click selects immediately; a second click
/// arrives with `clickCount == 2` and opens the already-selected item.
struct GridImmediateClickSurface: NSViewRepresentable {
    let onSingleClick: (NSEvent.ModifierFlags) -> Void
    /// Nil keeps every click a single click (Browser's plain behavior).
    var onDoubleClick: (() -> Void)?
    /// Returns a plan when a mouse-down at this top-left point may drag the
    /// originals out. Drag never changes selection; only mouse-up clicks do.
    var dragPlan: (@MainActor (CGPoint, CGRect) -> OriginalFileDragArm.Resolver?)? = nil
    /// A tile host can take another photo mid-press; that ends the press.
    var photoID: String? = nil

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView(
            onSingleClick: onSingleClick,
            onDoubleClick: onDoubleClick
        )
        view.dragPlan = dragPlan
        view.photoID = photoID
        return view
    }

    func updateNSView(_ nsView: ClickView, context: Context) {
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.dragPlan = dragPlan
        nsView.photoID = photoID
    }

    class ClickView: NSView {
        private static let dragThresholdSquared: CGFloat = 8 * 8

        var onSingleClick: (NSEvent.ModifierFlags) -> Void
        var onDoubleClick: (() -> Void)?
        var dragPlan: (@MainActor (CGPoint, CGRect) -> OriginalFileDragArm.Resolver?)?
        var photoID: String? { didSet { if photoID != oldValue { cancelPress() } } }
        let dragArm = OriginalFileDragArm()
        private var mouseDownLocation: CGPoint?
        private var exceededDragThreshold = false
        private let touchActions = DirectTouchClickActions()

        // Top-left coordinates match the Grid document and GridPointerOrigin.
        override var isFlipped: Bool { true }

        init(
            onSingleClick: @escaping (NSEvent.ModifierFlags) -> Void,
            onDoubleClick: (() -> Void)?
        ) {
            self.onSingleClick = onSingleClick
            self.onDoubleClick = onDoubleClick
            super.init(frame: .zero)
            touchActions.singleTap = { [weak self] in
                guard let self, self.takes($0) else { return }
                self.window?.makeFirstResponder(nil)
                self.onSingleClick($1)
            }
            touchActions.doubleTap = { [weak self] in
                if let self, self.takes($0) { self.onDoubleClick?() }
            }
            touchActions.install(on: self, includesSingleTap: true,
                                 includesDoubleTap: onDoubleClick != nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// A touch also reaches the recognizers of views around the one it hit.
        private func takes(_ point: CGPoint) -> Bool { hitTest(convert(point, to: superview)) === self }

        private func cancelPress() {
            mouseDownLocation = nil
            exceededDragThreshold = false
            dragArm.disarm()
            for recognizer in gestureRecognizers where recognizer.isEnabled {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }

        override var acceptsFirstResponder: Bool { false }

        /// An inactive window stays put while a drag starts here; a plain
        /// click still activates and orders it front on mouse-up, as in Finder.
        override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { dragPlan != nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            // A photo click returns keyboard navigation to the session instead
            // of leaving Space/arrows owned by the last toolbar control.
            window?.makeFirstResponder(nil)
            let point = convert(event.locationInWindow, from: nil)
            mouseDownLocation = point
            exceededDragThreshold = false
            dragArm.arm(event: event, at: point,
                        resolve: event.clickCount == 1 ? dragPlan?(point, bounds) : nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownLocation else { return }
            let current = convert(event.locationInWindow, from: nil)
            let dx = current.x - start.x
            let dy = current.y - start.y
            if dx * dx + dy * dy >= Self.dragThresholdSquared {
                exceededDragThreshold = true
            }
            dragArm.dragged(event, to: current, in: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                mouseDownLocation = nil
                exceededDragThreshold = false
                dragArm.mouseUp()
            }
            guard let start = mouseDownLocation else { return }
            let end = convert(event.locationInWindow, from: nil)
            let dx = end.x - start.x
            let dy = end.y - start.y
            guard !exceededDragThreshold,
                  dx * dx + dy * dy < Self.dragThresholdSquared else {
                return
            }
            if event.clickCount >= 2, let onDoubleClick {
                onDoubleClick()
            } else {
                onSingleClick(event.modifierFlags)
            }
        }
    }
}

/// The actions shared by the Grid's pointer and accessibility entry points.
/// Keeping them separate from the view makes the hit-target behavior directly
/// regression-testable without duplicating SessionStore mutations in tests.
@MainActor
struct GridCellActions {
    let store: SessionStore
    let index: Int
    var onPointerCurrentChange: () -> Void = {}

    func makeCurrent() {
        store.setIndex(index)
    }

    func selectPhoto(
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) {
        store.handleThumbnailClick(at: index, modifiers: modifiers) {
            let changesCurrent = index != store.currentIndex
            makeCurrent()
            if changesCurrent { onPointerCurrentChange() }
        }
    }

    func openInGallery() {
        makeCurrent()
        store.viewMode = .gallery
    }

    /// One native Button activation always advances the rating exactly once.
    /// AppKit's click count is deliberately irrelevant: photographers often
    /// cycle rapidly, and a second/third click is still an intentional input.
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

/// Classifies the starting point of a Grid drag from the tile geometry already
/// needed for selection. Control locations are deterministic within each
/// fitted photo rectangle, so this avoids one GeometryReader and preference value
/// per rendered control while keeping native Button drags out of rubber-band
/// selection.
enum GridRubberBandHitTest {
    /// Include the decision target and its shared corner inset.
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
            // Gaps and padding are intentional selection-canvas origins.
            return .canvas
        }

        // GridCell's media area is a square at the top of the cell; the
        // filename beneath it remains an ordinary selection-canvas target.
        let slotFrame = CGRect(
            x: tileFrame.minX,
            y: tileFrame.minY,
            width: tileFrame.width,
            height: tileFrame.width
        )
        guard slotFrame.contains(point) else { return .canvas }
        let mediaFrame = TileMediaGeometry.fittedRect(in: slotFrame, imageSize: imageSizes[index],
                                                      alignment: .bottom)

        // The same target GridCell lays out, widened by the shared inset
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

        // Fitted media drags its originals; letterbox stays selection canvas.
        if draggableIndices.contains(index), mediaFrame.contains(point) { return .media(index) }
        return .canvas
    }
}
