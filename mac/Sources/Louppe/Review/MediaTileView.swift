import AppKit
import AVFoundation
import SwiftUI

/// What the tiles of one Browser or Grid share. Before the review is ready,
/// `opening` stands in for the store: its tiles only show, select and open.
struct MediaTileSource {
    var store: SessionStore?
    var opening: OpeningSessionState?
    /// Grid tiles have a decision button and a caption; a double-click opens them.
    let isGrid: Bool
    /// Show in Gallery, and Browser's unmodified click.
    var open: (Int) -> Void = { _ in }
    var onPointerCurrentChange: () -> Void = {}
    var imageSizes: GridTileImageSizes?

    @MainActor
    func state(of entry: ReviewCollectionEntry) -> MediaTileState? {
        store.flatMap { MediaTileState(store: $0, index: entry.index, id: entry.id) }
            ?? opening.flatMap { MediaTileState(opening: $0, index: entry.index, id: entry.id) }
    }
}

/// Holds one badge. Most tiles that take another photo keep it as it is.
private final class BadgeLayer: StillLayer {
    private var shown: (pictures: MediaTilePictures, key: MediaTilePictures.Key)?

    @MainActor func show(_ key: MediaTilePictures.Key, of pictures: MediaTilePictures) {
        guard shown?.key != key || shown?.pictures !== pictures else { return }
        shown = (pictures, key)
        sublayers = pictures.layers(for: key)
    }
}

/// The video that plays in a Grid tile. Not an `AVPlayerView`: AVKit ends that
/// view's observation on another thread some time after it goes, and the app
/// crashes when the player takes its next file at that moment.
private final class TileVideoLayer: AVPlayerLayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
}

/// A part of a tile that no picture can hold: Play's glass and an Apple Photos
/// picture. It is made for one photo and goes with it.
private final class MediaTilePart: NSHostingView<AnyView> {
    private let takesClicks: Bool

    init(_ content: AnyView, takesClicks: Bool) {
        self.takesClicks = takesClicks
        super.init(rootView: content)
        safeAreaRegions = []
    }

    @available(*, unavailable)
    required init(rootView: AnyView) { fatalError("init(rootView:) has not been implemented") }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { takesClicks ? super.hitTest(point) : nil }
    /// ⌃-click on Play opens the tile's menu.
    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
}

/// One photo, video or other file in Browser or Grid: a layer for the picture,
/// one for each badge and one for the caption, over a pointer surface that is
/// the view itself. `MediaTilePart` has the exceptions.
///
/// - What it shows of the store comes from `MediaTileState` and the quality
///   cues. The collection calls `refresh` after every publication; the tile
///   draws only a difference.
/// - It takes another photo in place. Whatever belongs to one photo ends then:
///   a press, keyboard focus, the thumbnail's load and VoiceOver's elements.
/// - Menu and VoiceOver elements are made when asked for, for the photo shown.
@MainActor
final class MediaTileView: TileClickView {
    private let media = StillLayer(), ring = StillLayer()
    private var badges: [BadgeLayer] = [], usedBadges = 0
    private var caption: MediaTileCaption?
    private var decision: MediaTileDecisionButton?
    private var play: MediaTilePart?, photosPicture: MediaTilePart?, video: TileVideoLayer?
    private var photosImageSize: CGSize?, playSize = CGSize.zero
    /// Layers and the parts' views are siblings: from `media` up.
    private enum Level { static let part: CGFloat = 1, ring: CGFloat = 2, badge: CGFloat = 3, play: CGFloat = 4 }
    private var cueLabel: HoverLabel?
    private var elements: [MediaTileElement] = []
    private(set) var source: MediaTileSource?
    private var entry: ReviewCollectionEntry?
    private var look: MediaTileLook?
    private(set) var state: MediaTileState?
    private(set) var cues: [CameraQualityWarning] = []
    private var cueInterest: (id: String, reset: UInt64)?
    private var thumbnail: ThumbnailImageState?
    private var loading: Task<Void, Never>?
    private var mediaRect = CGRect.zero
    #if LOUPPE_TEST_SEAMS
    private(set) var shownBadges: [MediaTilePictures.Badge] = []
    private var marker: ThumbnailRenderMarker.MarkerView?
    #endif

    init(isGrid: Bool, isOpening: Bool = false) {
        // Whether a double tap counts is settled here.
        super.init(onSingleClick: { _ in }, onDoubleClick: isGrid || isOpening ? {} : nil)
        onSingleClick = { [weak self] in self?.click($0) }
        if isGrid || isOpening { onDoubleClick = { [weak self] in self?.openInGallery() } }
        dragPlan = { [weak self] point, _ in self?.drag(from: point) }
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for part in [media, ring] {
            part.cornerRadius = ReviewTileMetrics.mediaCornerRadius
            part.cornerCurve = .continuous
            layer?.addSublayer(part)
        }
        ring.zPosition = Level.ring
        media.masksToBounds = true
        media.minificationFilter = .linear
        if isGrid { makeCaption() }
        if isGrid, !isOpening { makeDecision() }
    }

    // MARK: What it shows

    func show(_ entry: ReviewCollectionEntry, source: MediaTileSource, look: MediaTileLook) {
        let isRedrawn = self.look.map(look.differs) ?? true
        self.entry = entry
        self.source = source
        self.look = look
        refresh(redrawing: isRedrawn)
    }

    /// Lets the photo go before the tile waits for another.
    func clear() {
        endPicture()
        endPhoto(next: nil)
        (source, entry, state, thumbnail, cueInterest) = (nil, nil, nil, nil, nil)
        media.contents = nil
    }

    func refresh(redrawing: Bool = false) {
        guard let source, let entry, let look, let new = source.state(of: entry) else { return }
        let store = source.store, newCues = store?.qualityCues.warnings(for: new.item) ?? []
        if let store, cueInterest?.id != entry.id || cueInterest?.reset != store.qualityCues.interestReset {
            cueInterest = (entry.id, store.qualityCues.interestReset)
            store.qualityCues.prioritize(for: new.item)
        }
        let old = state
        guard redrawing || new != old || newCues != cues else { return }
        if photoID != entry.id { endPhoto(next: entry.id) }
        if old?.revision != new.revision {
            endPicture()
            thumbnail = ThumbnailImageState(revision: new.revision, image: ImagePipeline.shared.cachedThumbnail(for: new.item))
        }
        state = new
        cues = newCues
        decision?.isEnabled = new.canRate && look.isEnabled
        if redrawing || old?.item.displayName != new.item.displayName {
            caption?.show(new.item.displayName, color: look.caption, pictures: look.pictures)
        }
        arrange()
        if loading == nil, thumbnail?.image == nil, new.item.hasVisualPreview, new.item.primaryFile.photosMedia == nil,
           source.opening == nil || new.item.mediaKind == .photo {
            load(new.item, access: store?.mediaReadAccess ?? source.opening?.sourceAccess)
        }
        updateElements()
    }

    private func endPicture() {
        loading?.cancel()
        loading = nil
        reportImageSize(nil)
        for part in [play, photosPicture] { part?.removeFromSuperview() }
        (play, photosPicture, photosImageSize) = (nil, nil, nil)
        endVideo()
    }

    private func endVideo() {
        video?.removeFromSuperlayer()
        video?.player = nil
        video = nil
    }

    /// A press, keyboard focus and VoiceOver's elements never reach the next photo.
    private func endPhoto(next id: String?) {
        photoID = id
        decision?.photoID = id
        for element in elements { element.tile = nil }
        elements = []
    }

    private func load(_ item: PhotoItem, access: MediaReadAccess?) {
        let revision = item.contentRevision, isOpening = source?.opening != nil
        loading = Task { [weak self] in
            // The camera's own small picture is here long before the photo.
            let small = !isOpening && ImagePipeline.isJPEGOnCamera(item)
                ? await ImagePipeline.shared.headerPreview(for: item, sourceAccess: access) : nil
            guard !Task.isCancelled else { return }
            if let small { self?.accept(small, revision) }
            let loaded = await ImagePipeline.shared.thumbnail(for: item, sourceAccess: access)
            guard !Task.isCancelled else { return }
            self?.accept(loaded ?? small, revision)
        }
    }

    private func accept(_ image: NSImage?, _ revision: PhotoContentRevision) {
        thumbnail?.accept(image, revision: revision)
        arrange()
    }

    private func reportImageSize(_ size: CGSize?) {
        if let revision = state?.revision { source?.imageSizes?.report(size, for: revision, from: ObjectIdentifier(self)) }
    }

    private func makeCaption() {
        let caption = MediaTileCaption()
        caption.needsDisplayOnBoundsChange = true
        layer?.addSublayer(caption)
        self.caption = caption
    }

    private func makeDecision() {
        let decision = MediaTileDecisionButton { [weak self] in self?.cycleDecision() }
        addSubview(decision)
        self.decision = decision
    }

    // MARK: Layout

    override func setFrameSize(_ size: NSSize) {
        let isResized = size != frame.size
        super.setFrameSize(size)
        if isResized { arrange() }
    }

    /// The photo's place: Grid's square above the caption, or all of Browser's tile.
    private var slot: CGRect {
        source?.isGrid == true ? CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width) : bounds
    }

    private func arrange() {
        guard let source, let state, let look, bounds.width > 0 else { return }
        let slot = slot, image = thumbnail?.image, pictures = look.pictures, item = state.item
        let isInPhotos = item.primaryFile.photosMedia != nil
        let imageSize = isInPhotos ? photosImageSize : TileMediaGeometry.imageSize(for: item, loadedImage: image)
        reportImageSize(imageSize)
        #if LOUPPE_TEST_SEAMS
        shownBadges = []
        note(ThumbnailRender(revision: state.revision, hasImage: image != nil))
        #endif
        mediaRect = TileMediaGeometry.fittedRect(in: slot, imageSize: imageSize, alignment: source.isGrid ? .bottom : .center)
        let isDashed = look.dashesSelection && state.isSelected && !state.isCurrent
        media.frame = wholePixels(mediaRect)
        let drawing = source.opening == nil ? drawing(for: item, size: mediaRect.size) : nil, playsVideo = source.isGrid && item.isVideo && state.isInPlayer
        let isEmpty = image == nil && drawing == nil && !isInPhotos
        media.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        media.backgroundColor = isEmpty ? look.placeholder : nil
        media.contentsScale = pictures.scale
        ring.frame = media.frame
        ring.borderWidth = (state.isCurrent || state.isSelected) && !isDashed ? ReviewTileMetrics.selectionLineWidth : 0
        ring.borderColor = state.isCurrent ? look.currentInk : look.selectedInk

        usedBadges = 0
        if let drawing { place(drawing, mediaRect, level: Level.part) }
        if isEmpty {
            let icon = source.opening == nil ? MediaTilePictures.Badge.placeholder : .openingPlaceholder(isPhoto: item.mediaKind == .photo)
            let size = pictures.size(of: icon)
            place(icon, CGRect(x: mediaRect.midX - size.width / 2, y: mediaRect.midY - size.height / 2,
                                       width: size.width, height: size.height))
        }
        if isDashed { place(.dashedOutline(media.frame.size, isActive: look.isActive), media.frame) }
        if source.opening != nil {
            arrangeOpeningBadges(state)
        } else if source.isGrid {
            arrangeGridBadges(state, pictures)
        } else {
            arrangeBrowserBadges(state, pictures)
        }
        let top = slot.maxY + ReviewCollectionMetrics.captionSpacing
        caption?.room = bounds.width
        caption?.frame = wholePixels(CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top)))
        for layer in badges[usedBadges...] { layer.isHidden = true }
        arrangeParts(state, look, playsVideo: playsVideo)
    }

    /// The drawing that stands for media without a picture.
    private func drawing(for item: PhotoItem, size: CGSize) -> MediaTilePictures.Badge? {
        if item.primaryFile.photosMedia != nil { return nil }
        if item.isText { return .text(item.fileTypeLabel, size) }
        if item.isAudio, item.audioIsPlayable {
            return .audio(item.fileTypeLabel, duration: item.duration, isGrid: source?.isGrid == true, size)
        }
        return item.isSupported ? nil : .unsupported(item.fileTypeLabel, size)
    }

    private func arrangeParts(_ state: MediaTileState, _ look: MediaTileLook, playsVideo: Bool) {
        guard let source, let store = source.store else { return }
        let item = state.item, revision = state.revision, shape = RoundedRectangle(cornerRadius: ReviewTileMetrics.mediaCornerRadius)
        if let reference = item.primaryFile.photosMedia, photosPicture == nil {
            photosPicture = add(look.hosted(PhotosThumbnailView(reference: reference) { [weak self] size in
                guard let self, self.state?.revision == revision else { return }
                photosImageSize = size
                arrange()
            }.clipShape(shape)), at: Level.part)
        }
        photosPicture?.frame = media.frame
        if !playsVideo {
            endVideo()
        } else if video == nil {
            let video = TileVideoLayer()
            video.player = store.videoPlayback.player
            video.masksToBounds = true
            video.cornerRadius = ReviewTileMetrics.mediaCornerRadius
            video.cornerCurve = .continuous
            video.zPosition = Level.part
            layer?.addSublayer(video)
            self.video = video
        }
        video?.frame = media.frame
        guard source.isGrid, item.isPlayableMedia else {
            play?.removeFromSuperview()
            play = nil
            return
        }
        let button = look.hosted(TilePlayButton(item: item, isPlaying: state.isPlaying) { [weak self] in self?.togglePlayback(revision) })
        if play == nil {
            let part = add(button, at: Level.play, takesClicks: true)
            (play, playSize) = (part, part.fittingSize)
        }
        // SwiftUI rounds the button's parts to pixels where they land, so its
        // view starts on a whole point and holds the rest.
        let place = CGPoint(x: mediaRect.midX - playSize.width / 2, y: mediaRect.midY - playSize.height / 2)
        let start = CGPoint(x: place.x.rounded(.down), y: place.y.rounded(.down)), rest = CGSize(width: place.x - start.x, height: place.y - start.y)
        play?.rootView = AnyView(button.padding(.leading, rest.width).padding(.top, rest.height).environment(\.layoutDirection, .leftToRight))
        play?.frame = CGRect(origin: start, size: CGSize(width: playSize.width + rest.width, height: playSize.height + rest.height))
    }

    private func add(_ content: AnyView, at level: CGFloat, takesClicks: Bool = false) -> MediaTilePart {
        let part = MediaTilePart(content, takesClicks: takesClicks)
        addSubview(part, positioned: takesClicks ? .above : .below, relativeTo: nil)
        part.layer?.zPosition = level
        return part
    }

    /// Stars and color label, each in its full and its compact form.
    private func metadata(_ state: MediaTileState) -> [[MediaTilePictures.Badge]] {
        (state.marks.stars == .unrated ? [] : [[.stars(state.marks.stars, vertical: false), .stars(state.marks.stars, vertical: true)]])
            + (state.marks.color == .none ? [] : [[.label(state.marks.color, compact: false), .label(state.marks.color, compact: true)]])
    }

    /// The saved decision, as information only.
    private func arrangeOpeningBadges(_ state: MediaTileState) {
        guard state.areMarksKnown else { return }
        place(.decision(state.marks.decision, dimmed: false), mirrored(CGRect(
            x: mediaRect.maxX - TileBadgeLayout.inset - TileBadgeLayout.height, y: mediaRect.minY + TileBadgeLayout.inset,
            width: TileBadgeLayout.height, height: TileBadgeLayout.height)))
    }

    private func durationBadge(_ item: PhotoItem) -> MediaTilePictures.Badge? {
        item.isVideo || item.isAudio ? .duration(item.duration) : nil
    }

    private func arrangeGridBadges(_ state: MediaTileState, _ pictures: MediaTilePictures) {
        let forms = metadata(state), sizes = forms.map { $0.map(pictures.size) }
        let duration = durationBadge(state.item), durationSize = duration.map(pictures.size), isPlayable = state.item.isPlayableMedia
        let rects = TileBadgeLayout.gridBadges(
            media: mediaRect, metadata: sizes.map { .init(full: $0[0], compact: $0[1]) }, durationSize: durationSize,
            controls: .init(reservesCueRow: state.reservesCueRow, showsPlayback: isPlayable,
                            reservesCaption: state.item.isAudio && isPlayable))
        if let duration, let size = durationSize {
            place(duration, mirrored(CGRect(x: mediaRect.maxX - TileBadgeLayout.inset - size.width,
                                            y: mediaRect.maxY - TileBadgeLayout.inset - size.height, width: size.width, height: size.height)))
        }
        for (index, rect) in rects.enumerated() {
            if let rect { place(forms[index][rect.size == sizes[index][0] ? 0 : 1], mirrored(rect)) }
        }
        place(.decision(state.marks.decision, dimmed: !state.canRate), mirrored(TileBadgeLayout.decisionBadge(inPhoto: mediaRect)))
        decision?.frame = mirrored(TileBadgeLayout.decisionTarget(inPhoto: mediaRect))
        let size = MediaTilePictures.cueSize(count: cues.count, columns: max(1, cues.count))
        arrangeCues(CGRect(x: mediaRect.minX + TileBadgeLayout.inset, y: mediaRect.maxY - TileBadgeLayout.inset - size.height,
                           width: size.width, height: size.height))
    }

    private func arrangeBrowserBadges(_ state: MediaTileState, _ pictures: MediaTilePictures) {
        let forms = metadata(state), sizes = forms.map { $0.map(pictures.size) }, count = cues.count
        let duration = durationBadge(state.item)
        let plan = TileBadgeLayout.browserBadges(
            slot: slot, media: mediaRect, showsDecision: true,
            metadata: forms.indices.map { index in
                let full = sizes[index][0], compact = sizes[index][1]
                return .init(ideal: full, isCompactBesideMedia: state.marks.color != .none && index == forms.count - 1) {
                    $0 >= full.width ? full : compact
                }
            },
            durationWidth: duration.map { pictures.size(of: $0).width },
            cues: count == 0 ? nil : { width in
                MediaTilePictures.cueSize(count: count, columns: MediaTilePictures.cueColumns(count: count, width: width))
            },
            reservesBottomRow: state.reservesCueRow,
            // Up to 4 points short of the 122-point column's edge.
            overhang: ReviewCollectionMetrics.browserHorizontalInset - 4)
        if let rect = plan.decision { place(.decision(state.marks.decision, dimmed: false), mirrored(rect)) }
        for (index, rect) in plan.metadata.enumerated() {
            place(forms[index][rect.size == sizes[index][0] ? 0 : 1], mirrored(rect))
        }
        if let duration, let rect = plan.duration { place(duration, mirrored(rect)) }
        arrangeCues(plan.cues)
    }

    private func arrangeCues(_ place: CGRect?) {
        cueLabel?.isHidden = cues.isEmpty
        guard !cues.isEmpty, let place else { return }
        let rect = mirrored(place), label = cueLabel ?? HoverLabel()
        self.place(.cues(cues.map(\.kind.symbol), columns: MediaTilePictures.cueColumns(count: cues.count, width: rect.width)), rect)
        if cueLabel == nil {
            label.setAccessibilityElement(false)
            addSubview(label)
            cueLabel = label
        }
        label.frame = rect
        let text = cues.map(\.title).joined(separator: "\n")
        if label.toolTip != text { label.toolTip = text }
    }

    private func place(_ badge: MediaTilePictures.Badge, _ rect: CGRect, level: CGFloat = Level.badge) {
        guard let look else { return }
        if usedBadges == badges.count {
            let layer = BadgeLayer()
            layer.anchorPoint = .zero
            self.layer?.addSublayer(layer)
            badges.append(layer)
        }
        let layer = badges[usedBadges], placed = look.pictures.place(badge, at: rect.origin)
        usedBadges += 1
        layer.isHidden = false
        layer.zPosition = level
        layer.position = placed.origin
        layer.show(placed.key, of: look.pictures)
        #if LOUPPE_TEST_SEAMS
        shownBadges.append(badge)
        #endif
    }

    #if LOUPPE_TEST_SEAMS
    private func note(_ render: ThumbnailRender) {
        TileEvidence.note(render.revision, hasImage: render.hasImage)
        guard TileEvidence.mountsMarkers else { return }
        let marker = marker ?? ThumbnailRenderMarker.MarkerView(render)
        marker.value = render
        marker.frame = bounds
        if marker.superview == nil { addSubview(marker) }
        self.marker = marker
    }
    #endif

    private func mirrored(_ rect: CGRect) -> CGRect {
        guard look?.pictures.rightToLeft == true else { return rect }
        return CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private func wholePixels(_ rect: CGRect) -> CGRect {
        let scale = look?.pictures.scale ?? 1
        func edge(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let x = edge(rect.minX), y = edge(rect.minY)
        return CGRect(x: x, y: y, width: edge(rect.maxX) - x, height: edge(rect.maxY) - y)
    }

    // MARK: Pointer

    /// Nothing answers between the photo's square and the caption, once the review is ready.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let y = convert(point, from: superview).y - slot.maxY
        return hit === self && y >= 0 && y < ReviewCollectionMetrics.captionSpacing && decision != nil ? nil : hit
    }

    /// Drags start in the photo's place, never at the caption.
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool {
        source?.store != nil && slot.contains(convert(event.locationInWindow, from: nil))
    }

    /// The store and place of the photo shown, while the list still holds it there.
    private var listed: (source: MediaTileSource, store: SessionStore, index: Int, revision: PhotoContentRevision)? {
        // The photo's own revision: a rename that was undone leaves the shown one behind.
        guard let source, let state, let store = source.store, store.holdsItem(state.item.contentRevision, at: state.index) else { return nil }
        return (source, store, state.index, state.item.contentRevision)
    }

    private func actions(_ source: MediaTileSource, _ store: SessionStore, _ index: Int) -> GridCellActions {
        GridCellActions(store: store, index: index, onPointerCurrentChange: source.onPointerCurrentChange)
    }

    /// ⇧-click: range · ⌘-click: add/remove · click: make current.
    private func click(_ modifiers: NSEvent.ModifierFlags) {
        if let opening = source?.opening, let state {
            opening.select(state.item.id, extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
        }
        guard let (source, store, index, _) = listed else { return }
        if source.isGrid {
            actions(source, store, index).selectPhoto(modifiers: modifiers)
        } else {
            store.handleThumbnailClick(at: index, modifiers: modifiers) { source.open(index) }
        }
    }

    private func openInGallery() {
        if let opening = source?.opening, let state { opening.showInGallery(state.item.id) }
        if let (source, _, index, _) = listed { source.open(index) }
    }

    /// A press on Play can end after the tile took another photo.
    private func togglePlayback(_ revision: PhotoContentRevision) {
        guard let (source, store, index, shown) = listed, shown == revision else { return }
        if index != store.currentIndex {
            store.setIndex(index)
            source.onPointerCurrentChange()
        }
        store.videoPlayback.toggle(store.items[index])
    }

    private func cycleDecision() {
        if let (source, store, index, _) = listed { actions(source, store, index).cycleRating() }
    }

    /// Mouse-down does only this geometry; the originals resolve at the
    /// threshold. In Grid only a down on the photo itself, not its decision or
    /// the letterbox, drags; the rubber band's classification uses the same rule.
    private func drag(from point: CGPoint) -> OriginalFileDragArm.Resolver? {
        guard let (source, store, index, revision) = listed, store.canDragOriginal(at: index) else { return nil }
        guard source.isGrid else {
            let frame = bounds
            return { store.originalFileDragPlan(index: index, revision: revision, mediaFrame: frame) }
        }
        let frame = mediaRect
        guard GridRubberBandHitTest.origin(
            startingAt: point, tileFrames: [index: slot], playableVideoIndices: state?.item.isPlayableMedia == true ? [index] : [],
            rightToLeft: look?.pictures.rightToLeft == true, imageSizes: [index: frame.size],
            draggableIndices: [index]) == .media(index) else { return nil }
        return { store.originalFileDragPlan(index: index, revision: revision, mediaFrame: frame) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let (source, store, index, revision) = listed else { return nil }
        return MediaTileMenu(store: store, index: index, revision: revision) { source.open(index) }
    }

    // MARK: VoiceOver

    /// The elements of the photo shown, in reading order.
    private func madeElements() -> [MediaTileElement] {
        guard state != nil else { return [] }
        if elements.isEmpty { elements = MediaTileElement.Part.allCases.map { MediaTileElement($0, of: self) } }
        return elements.filter(\.isShown)
    }

    private func updateElements() {
        for element in elements { element.noteChange() }
    }

    override func accessibilityChildren() -> [Any]? {
        madeElements() + (play.map { NSAccessibility.unignoredChildren(from: [$0]) } ?? [])
    }
    override func accessibilityChildrenInNavigationOrder() -> [any NSAccessibilityElementProtocol]? {
        accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityElementProtocol }
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var found: Any?
        MainActor.assumeIsolated {
            if let play, play.accessibilityFrame().contains(point) { found = play.accessibilityHitTest(point) }
            if found != nil { return }
            found = madeElements().last { $0.accessibilityFrame().contains(point) }
        }
        return found ?? super.accessibilityHitTest(point)
    }
    fileprivate var decisionElement: MediaTileElement? { madeElements().first { $0.part == .decision } }

    fileprivate func frame(of part: MediaTileElement.Part) -> CGRect {
        switch part {
        case .media: source?.opening == nil ? slot : bounds
        case .decision: decision?.frame ?? .zero
        case .cues: cueLabel?.frame ?? .zero
        }
    }

    fileprivate func isEnabled(_ part: MediaTileElement.Part) -> Bool {
        part == .decision ? decision?.isEnabled == true : look?.isEnabled == true
    }

    fileprivate func press(_ part: MediaTileElement.Part) -> Bool {
        if let opening = source?.opening, let state {
            opening.select(state.item.id)
            return true
        }
        guard let (source, store, index, _) = listed else { return false }
        if part == .decision { decision?.press() } else if source.isGrid { store.setIndex(index) } else { source.open(index) }
        return true
    }

    fileprivate func showMenu(at frame: CGRect?) -> Bool {
        guard let frame, let event = NSApp.currentEvent, let menu = menu(for: event) else { return false }
        return menu.popUp(positioning: nil, at: CGPoint(x: frame.midX, y: frame.midY), in: self)
    }

    fileprivate var hasDecisionButton: Bool { decision != nil }
    fileprivate var decisionHasFocus: Bool { decision != nil && window?.firstResponder === decision }
    fileprivate func focusDecision(_ isFocused: Bool) {
        if isFocused { window?.makeFirstResponder(decision) } else if decisionHasFocus { window?.makeFirstResponder(nil) }
    }

    /// What VoiceOver offers besides a press, only as long as the list holds the photo there.
    fileprivate func namedActions() -> [(title: String, run: @MainActor () -> Bool)] {
        guard let state, let source, look?.isEnabled == true else { return [] }
        let index = state.index, item = state.item
        let selection = state.isSelected ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")
        func action(_ title: String, _ run: @escaping @MainActor () -> Void) -> (title: String, run: @MainActor () -> Bool) {
            (title, {
                guard source.store?.holdsItem(item.contentRevision, at: index) != false else { return false }
                run()
                return true
            })
        }
        let showTitle = source.isGrid ? L10n.text("Make Current") : L10n.text("Show in Gallery")
        guard let store = source.store else {
            guard let opening = source.opening else { return [] }
            let id = state.item.id
            return [action(selection) { opening.select(id, toggling: true) },
                    action(L10n.text("Open in Gallery")) { opening.showInGallery(id) },
                    action(showTitle) { opening.select(id) }]
        }
        let show = action(showTitle) { if source.isGrid { store.setIndex(index) } else { source.open(index) } }
        let marks = !state.canRate ? [] : MediaTileAccessibility.RatingAction.allCases.map { rating in
            action(L10n.label(rating.rawValue)) { store.rate(rating.rating, at: index) }
        } + [action(L10n.text("Clear Stars")) { store.setStarRating(nil, at: index) }]
            + zip(MediaTileAccessibility.setStarsTitles, StarRating.allCases).map { title, stars in
                action(title) { store.setStarRating(stars, at: index) }
            } + [action(L10n.text("Clear Color Label")) { store.setColorLabel(nil, at: index) }]
            + MediaTileAccessibility.setColorTitles.map { title, label in
                action(title) { store.setColorLabel(label, at: index) }
            }
        // In the order VoiceOver has always read them.
        return [action(selection) { store.toggleSelection(of: index) }] + marks.reversed()
            + [action(L10n.text("Open in Gallery")) { source.open(index) }, show]
    }
}

/// The filename under a Grid tile.
private final class MediaTileCaption: StillLayer {
    /// The tile's width. The layer itself covers whole pixels, or Grid's
    /// uneven widths would blur the name.
    var room: CGFloat = 0
    private var title = "", color = NSColor.secondaryLabelColor.cgColor
    private var pictures: MediaTilePictures?

    func show(_ title: String, color: CGColor, pictures: MediaTilePictures) {
        (self.title, self.color, self.pictures) = (title, color, pictures)
        contentsScale = pictures.scale
        setNeedsDisplay()
    }

    /// The same pixels as `ReviewGridCaption`: a plain name's width goes up to
    /// a whole pixel and is centered from there. SwiftUI itself draws a name it
    /// has to shorten, which Core Text does in other places, or one with emoji.
    override func draw(in context: CGContext) {
        guard let pictures else { return }
        let font = NSFont.preferredFont(forTextStyle: .caption1), scale = contentsScale, width = room
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        let length = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard length <= width, title.allSatisfy(\.isASCII) else {
            guard let image = MainActor.assumeIsolated({ [title] in pictures.caption(title, width: width) }) else { return }
            context.translateBy(x: 0, y: CGFloat(image.height) / scale)
            context.scaleBy(x: 1, y: -1)
            return context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        }
        let used = (length * scale).rounded(.up) / scale
        let x = ((width - used) / 2 * scale).rounded() / scale
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: pictures.rightToLeft ? x + used - length : x, y: (font.ascender * scale).rounded(.up) / scale)
        CTLineDraw(line, context)
    }
}

/// Grid's decision target: a button that draws nothing. The tile can take
/// another photo during a press, or while the button has the keyboard, and that
/// ends both. An `NSButton` tracks a press in a loop of its own, which nothing
/// can end.
final class MediaTileDecisionButton: NSView {
    private let action: () -> Void
    private var isPressed = false
    private let touchActions = DirectTouchClickActions()
    var isEnabled = true
    var photoID: String? {
        didSet {
            guard photoID != oldValue else { return }
            isPressed = false
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        toolTip = L10n.text("Change Yes/No decision")
        touchActions.singleTap = { [weak self] _, _ in self?.press() }
        touchActions.install(on: self, includesSingleTap: true, includesDoubleTap: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func press() { if isEnabled { action() } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = isEnabled }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if isPressed, bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
        isPressed = false
    }

    // The keyboard reaches it with Full Keyboard Access; a click leaves the
    // keyboard where it is.
    override var acceptsFirstResponder: Bool {
        isEnabled && NSApp.isFullKeyboardAccessEnabled && NSApp.currentEvent?.type != .leftMouseDown
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { press() } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { superview?.accessibilityHitTest(point) }
    override var accessibilityFocusedUIElement: Any? { (superview as? MediaTileView)?.decisionElement }
}

/// One of the things VoiceOver finds in a tile. It belongs to one photo: when
/// the tile lets that photo go, the element loses its tile and does nothing
/// more, however long a client keeps it.
@MainActor
final class MediaTileElement: NSAccessibilityElement {
    enum Part: CaseIterable { case media, decision, cues }
    let part: Part
    fileprivate(set) weak var tile: MediaTileView?
    private var lastValue: String?

    init(_ part: Part, of tile: MediaTileView) {
        self.part = part
        self.tile = tile
        super.init()
        lastValue = value
    }

    var isShown: Bool {
        switch part {
        case .media: true
        case .decision: tile?.hasDecisionButton == true
        case .cues: tile?.hasDecisionButton == true && tile?.cues.isEmpty == false
        }
    }

    func noteChange() {
        guard value != lastValue else { return }
        lastValue = value
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private var state: MediaTileState? { tile?.state }
    private var value: String? {
        guard let state else { return nil }
        return switch part {
        case .media: MediaTileAccessibility.value(for: state.item, marks: state.marks, areMarksKnown: state.areMarksKnown,
                                                   isCurrent: state.isCurrent, isSelected: state.isSelected)
        case .decision: MediaTileAccessibility.decisionDescription(for: state.marks.decision)
        case .cues: tile?.cues.map { "\($0.title): \($0.compactValue)" }.joined(separator: ", ")
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { part == .cues ? .image : .button }
    override func accessibilityRoleDescription() -> String? { accessibilityRole()?.description(with: nil) }
    override func accessibilityLabel() -> String? {
        guard let name = state?.item.displayName else { return nil }
        return switch part {
        case .media: name
        case .decision: L10n.text("Change decision for \(name)")
        case .cues: L10n.text("Quality cues for \(name)")
        }
    }
    override func accessibilityValue() -> Any? { value }
    override func accessibilityHelp() -> String? {
        switch part {
        case .media: state.map { MediaTileAccessibility.actionHint(canRate: $0.canRate) }
        case .decision: L10n.text("Change Yes/No decision")
        case .cues: nil
        }
    }
    override func isAccessibilitySelected() -> Bool { part == .media && (state?.isCurrent == true || state?.isSelected == true) }
    override func isAccessibilityEnabled() -> Bool { tile?.isEnabled(part) == true }
    override func accessibilityParent() -> Any? { tile.flatMap { NSAccessibility.unignoredAncestor(of: $0) } }
    override func accessibilityFrame() -> NSRect {
        tile.map { NSAccessibility.screenRect(fromView: $0, rect: $0.frame(of: part)) } ?? .zero
    }
    override func accessibilityWindow() -> Any? { tile?.window }
    override func accessibilityTopLevelUIElement() -> Any? { tile?.window }
    override func isAccessibilityFocused() -> Bool { part == .decision && tile?.decisionHasFocus == true }
    override func setAccessibilityFocused(_ isFocused: Bool) { if part == .decision { tile?.focusDecision(isFocused) } }

    override func accessibilityPerformPress() -> Bool {
        guard part != .cues, isAccessibilityEnabled() else { return false }
        return tile?.press(part) == true
    }
    override func accessibilityPerformShowMenu() -> Bool { tile?.showMenu(at: tile?.frame(of: part)) == true }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard part == .media else { return nil }
        return tile?.namedActions().map { action in
            NSAccessibilityCustomAction(name: action.title) { MainActor.assumeIsolated { action.run() } }
        }
    }
}
