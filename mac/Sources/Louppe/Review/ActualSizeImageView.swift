import SwiftUI
import AppKit

/// The 100% viewport. One instance survives Gallery navigation, so the next
/// photo opens at the same place.
struct ActualSizeImageView: NSViewRepresentable {
    @Environment(\.mediaReadAccess) private var mediaReadAccess
    let item: PhotoItem
    let preview: NSImage?
    let showsClippingWarnings: Bool
    var showsFocusPeaking = false
    /// Fit-preview strokes, drawn wherever the canvas shows preview pixels.
    var peakingLayer: NSImage? = nil
    let viewport: ActualSizeViewport
    let onDoubleClick: () -> Void
    let onLoading: (Bool) -> Void
    var zoomScale: CGFloat = 1
    var onZoomScaleChanged: (CGFloat, Bool) -> Void = { _, _ in }
    var previewIsRAW = false
    var decoder: AppleRawDecoder = .appleDefault
    var retryGeneration: UInt64 = 0
    var onRenderingFailure: (Bool) -> Void = { _ in }
    var onRepresentation: (PhotoRepresentation) -> Void = { _ in }
    /// The photo's size when it is known before its file is read. The preview
    /// then takes the photo's place at once, and sharp tiles cover it later.
    var standInPixels: CGSize? = nil
    /// The file isn't on this Mac yet, so there is nothing to read.
    var awaitsFile = false

    func makeNSView(context: Context) -> ActualSizeScrollView {
        ActualSizeScrollView()
    }

    func updateNSView(
        _ scrollView: ActualSizeScrollView,
        context: Context
    ) {
        scrollView.configure(
            item: item,
            preview: preview,
            showsClippingWarnings: showsClippingWarnings,
            showsFocusPeaking: showsFocusPeaking,
            peakingLayer: peakingLayer,
            viewport: viewport,
            onDoubleClick: onDoubleClick,
            onLoading: onLoading,
            zoomScale: zoomScale,
            onZoomScaleChanged: onZoomScaleChanged,
            previewIsRAW: previewIsRAW,
            decoder: decoder,
            retryGeneration: retryGeneration,
            onRenderingFailure: onRenderingFailure,
            onRepresentation: onRepresentation,
            sourceAccess: mediaReadAccess,
            standInPixels: standInPixels,
            awaitsFile: awaitsFile
        )
    }

    static func dismantleNSView(
        _ scrollView: ActualSizeScrollView,
        coordinator: ()
    ) {
        scrollView.prepareForRemoval()
    }
}

@MainActor
final class ActualSizeScrollView: NSScrollView {
    private let canvas = ActualSizeCanvasView()
    var displayedSourceKey: String? { canvas.source?.key }
    private var tilePipeline = HighResolutionImagePipeline.shared

    #if LOUPPE_TEST_SEAMS
    convenience init(tilePipeline: HighResolutionImagePipeline) {
        self.init(frame: .zero)
        self.tilePipeline = tilePipeline
        canvas.tilePipeline = tilePipeline
    }

    private var sourceLoader: (@MainActor (PhotoItem, AppleRawDecoder) async -> ZoomImageSource?)?
    convenience init(sourceLoader: @escaping @MainActor (PhotoItem, AppleRawDecoder) async -> ZoomImageSource?) {
        self.init(frame: .zero)
        self.sourceLoader = sourceLoader
    }
    #endif

    private func loadSource(
        for item: PhotoItem, decoder: AppleRawDecoder, sourceAccess: MediaReadAccess?
    ) async -> ZoomImageSource? {
        #if LOUPPE_TEST_SEAMS
        if let sourceLoader { return await sourceLoader(item, decoder)?.retainingSourceAccess(sourceAccess) }
        #endif
        return await tilePipeline.source(for: item, decoder: decoder, sourceAccess: sourceAccess)
    }

    private var sourceTask: Task<Void, Never>?
    private var currentContentRevision: PhotoContentRevision?
    private var currentSourceKey: String?
    private var currentRetryGeneration: UInt64 = 0
    private var sourceGeneration: UInt64 = 0
    private var representationGeneration: UInt64 = 0
    private var appliedPositionRequestGeneration: UInt64?
    private var backingScale: CGFloat = 1
    private var isApplyingViewport = false
    private var viewport: ActualSizeViewport?
    private var onLoading: (Bool) -> Void = { _ in }
    private var onZoomScaleChanged: (CGFloat, Bool) -> Void = { _, _ in }
    private var pendingPlacement: (position: NormalizedImagePosition, anchor: CGPoint)?
    private var isNativeMagnifying = false
    private var nativeMagnificationHasEnded = false
    private var displayedItemName = L10n.text("photo")
    private var panStart: (windowPoint: CGPoint, contentOrigin: CGPoint)?
    private var zoomAnimationTask: Task<Void, Never>?
    private var animatedViewportPosition: NormalizedImagePosition?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        minMagnification = ActualSizeGeometry.minimumZoom
        maxMagnification = ActualSizeGeometry.maximumZoom
        documentView = canvas
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(liveMagnificationStarted(_:)),
            name: NSScrollView.willStartLiveMagnifyNotification,
            object: self
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(liveMagnificationEnded(_:)),
            name: NSScrollView.didEndLiveMagnifyNotification,
            object: self
        )
        canvas.onTileActivityChanged = { [weak self] active in
            self?.onLoading(active)
        }
        canvas.onPanStart = { [weak self] point in
            self?.beginPhotoPan(at: point) ?? false
        }
        canvas.onPanMove = { [weak self] point in
            self?.movePhotoPan(to: point)
        }
        canvas.onPanEnd = { [weak self] in
            self?.endPhotoPan()
        }
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func configure(
        item: PhotoItem,
        preview: NSImage?,
        showsClippingWarnings: Bool,
        showsFocusPeaking: Bool = false,
        peakingLayer: NSImage? = nil,
        viewport: ActualSizeViewport,
        onDoubleClick: @escaping () -> Void = {},
        onLoading: @escaping (Bool) -> Void,
        zoomScale: CGFloat = 1,
        onZoomScaleChanged: @escaping (CGFloat, Bool) -> Void = { _, _ in },
        previewIsRAW: Bool = false,
        decoder: AppleRawDecoder = .appleDefault,
        retryGeneration: UInt64 = 0,
        onRenderingFailure: @escaping (Bool) -> Void = { _ in },
        onRepresentation: @escaping (PhotoRepresentation) -> Void = { _ in },
        sourceAccess: MediaReadAccess? = nil,
        standInPixels: CGSize? = nil,
        awaitsFile: Bool = false
    ) {
        self.viewport = viewport
        self.onLoading = onLoading
        self.onZoomScaleChanged = onZoomScaleChanged
        displayedItemName = item.displayName
        updateAccessibilityZoomLabel()
        let resetKeys = ReviewShortcutPreferences.load().hint(for: .actualSize, context: .galleryPhoto)
        setAccessibilityHelp(resetKeys.isEmpty
            ? L10n.text("Scroll or pinch to inspect; double-click for Fit. Navigation keeps the position.")
            : L10n.text("Scroll or pinch to inspect; double-click for Fit. Navigation keeps the position; \(resetKeys) resets it."))
        canvas.onDoubleClick = onDoubleClick
        representationGeneration &+= 1
        let representationGeneration = self.representationGeneration
        canvas.previewIsRAW = previewIsRAW
        canvas.onRenderingFailure = { [weak self] failed in
            let generation = self?.sourceGeneration
            Task { @MainActor [weak self] in
                guard let self, self.sourceGeneration == generation,
                      self.representationGeneration == representationGeneration else { return }
                onRenderingFailure(failed)
            }
        }
        canvas.onRepresentation = { [weak self] representation in
            guard let self else { return }
            let generation = self.sourceGeneration
            Task { @MainActor [weak self] in
                guard let self,
                      self.sourceGeneration == generation,
                      self.representationGeneration == representationGeneration,
                      self.currentContentRevision == item.contentRevision else { return }
                onRepresentation(representation)
            }
        }
        canvas.setPreview(preview)
        canvas.setPeakingLayer(showsFocusPeaking ? peakingLayer : nil)
        let clippingChanged = canvas.setOverlays(
            clipping: showsClippingWarnings, focusPeaking: showsFocusPeaking
        )

        let requestedRevision = item.contentRevision
        let sourceKey = HighResolutionImagePipeline.sourceKey(for: item, decoder: decoder)
        let itemChanged = currentContentRevision != requestedRevision || currentSourceKey != sourceKey || currentRetryGeneration != retryGeneration
        if itemChanged {
            if zoomAnimationTask != nil {
                // The store already asked for the centered 100%: don't let a frame of the
                // animation replace it.
                cancelZoomAnimation()
            } else {
                captureViewport()
            }
            pendingPlacement = nil
            currentContentRevision = requestedRevision
            currentSourceKey = sourceKey
            currentRetryGeneration = retryGeneration
            sourceGeneration &+= 1
            let generation = sourceGeneration
            sourceTask?.cancel()
            canvas.beginItem(key: "\(sourceKey)|retry-\(retryGeneration)")
            tilePipeline.cancelAllTileRequests()
            sourceTask = awaitsFile ? nil : Task { @MainActor [weak self] in
                guard let self else { return }
                let source = await self.loadSource(for: item, decoder: decoder, sourceAccess: sourceAccess)
                guard !Task.isCancelled,
                      self.sourceGeneration == generation,
                      self.currentContentRevision == requestedRevision
                else { return }
                self.install(source: source)
            }
        }

        if canvas.setStandInPixels(standInPixels) {
            let retained = viewport.position
            isApplyingViewport = true
            updateBackingScale()
            updateDocumentGeometry()
            scrollToViewportPosition(retained)
            isApplyingViewport = false
        }

        let requestedScale = ActualSizeGeometry.clampedZoom(zoomScale)
        let positionRequestChanged =
            appliedPositionRequestGeneration
                != viewport.positionRequestGeneration
        if zoomAnimationTask != nil,
           (requestedScale != 1 || positionRequestChanged) {
            cancelZoomAnimation()
        }
        if !isNativeMagnifying,
           zoomAnimationTask == nil,
           abs(magnification - requestedScale) > 0.001 {
            if !itemChanged,
               positionRequestChanged,
               requestedScale == 1,
               canvas.pixelSize != nil,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                appliedPositionRequestGeneration = viewport.positionRequestGeneration
                pendingPlacement = nil
                animateCenteredReset(to: viewport.position)
                return
            }
            let retained = viewport.position
            isApplyingViewport = true
            setMagnification(
                requestedScale,
                centeredAt: CGPoint(
                    x: contentView.bounds.midX,
                    y: contentView.bounds.midY
                )
            )
            updateDocumentGeometry()
            scrollToViewportPosition(retained)
            isApplyingViewport = false
            updateAccessibilityZoomLabel()
        }
        canvas.setUsesSourceTiles(magnification >= 1)
        canvas.reportRepresentation()

        if positionRequestChanged {
            appliedPositionRequestGeneration =
                viewport.positionRequestGeneration
            pendingPlacement = (
                viewport.position,
                viewport.placementAnchor
            )
            applyViewportPosition()
        } else if itemChanged, canvas.source != nil {
            applyViewportPosition()
        }
        if clippingChanged || canvas.source != nil {
            canvas.updateVisibleRect(contentView.documentVisibleRect)
        }
    }

    func prepareForRemoval() {
        endPhotoPan()
        let wasAnimating = zoomAnimationTask != nil
        cancelZoomAnimation()
        // S asks for the centered viewport before SwiftUI removes this view: don't
        // save the old position over that.
        if !wasAnimating,
           appliedPositionRequestGeneration
            == viewport?.positionRequestGeneration {
            captureViewport()
        }
        sourceTask?.cancel()
        sourceTask = nil
        sourceGeneration &+= 1
        currentContentRevision = nil
        currentSourceKey = nil
        canvas.prepareForRemoval()
        tilePipeline.cancelAllTileRequests()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard clipView === contentView else { return }
        if !isApplyingViewport, zoomAnimationTask == nil {
            captureViewport()
        }
        canvas.updateVisibleRect(clipView.documentVisibleRect)
    }

    override func scrollWheel(with event: NSEvent) {
        if zoomAnimationTask != nil {
            cancelZoomAnimation(publishingCurrentScale: true)
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        if zoomAnimationTask != nil {
            cancelZoomAnimation(publishingCurrentScale: true)
        }
        let terminal = event.phase.contains(.ended)
            || event.phase.contains(.cancelled)
        if event.phase.contains(.began) || (!terminal && !isNativeMagnifying) {
            nativeMagnificationHasEnded = false
        }
        if terminal && nativeMagnificationHasEnded {
            return
        }
        isNativeMagnifying = true
        super.magnify(with: event)
        if terminal {
            finishNativeMagnification()
        } else if isNativeMagnifying {
            didChangeNativeMagnification(ended: false)
        }
    }

    @objc private func liveMagnificationStarted(_ notification: Notification) {
        nativeMagnificationHasEnded = false
        isNativeMagnifying = true
    }

    @objc private func liveMagnificationEnded(_ notification: Notification) {
        finishNativeMagnification()
    }

    private func finishNativeMagnification() {
        guard isNativeMagnifying else { return }
        isNativeMagnifying = false
        nativeMagnificationHasEnded = true
        didChangeNativeMagnification(ended: true)
    }

    /// Dragging is measured in stable window points; dividing by the current
    /// magnification maps it into the flipped document's scroll coordinates.
    /// NSClipView constrains the result to the actual photo bounds.
    func beginPhotoPan(at windowPoint: CGPoint) -> Bool {
        guard canvas.pixelSize != nil,
              !isNativeMagnifying,
              canvas.frame.width > contentView.bounds.width + 1
                || canvas.frame.height > contentView.bounds.height + 1
        else { return false }
        cancelZoomAnimation(publishingCurrentScale: true)
        panStart = (windowPoint, contentView.bounds.origin)
        return true
    }

    func movePhotoPan(to windowPoint: CGPoint) {
        guard let panStart else { return }
        let scale = max(magnification, ActualSizeGeometry.minimumZoom)
        let target = CGPoint(
            x: panStart.contentOrigin.x
                - (windowPoint.x - panStart.windowPoint.x) / scale,
            y: panStart.contentOrigin.y
                + (windowPoint.y - panStart.windowPoint.y) / scale
        )
        contentView.scroll(to: CGPoint(
            x: min(max(target.x, 0), max(canvas.frame.width - contentView.bounds.width, 0)),
            y: min(max(target.y, 0), max(canvas.frame.height - contentView.bounds.height, 0))
        ))
        reflectScrolledClipView(contentView)
    }

    func endPhotoPan() {
        guard panStart != nil else { return }
        panStart = nil
        captureViewport()
    }

    /// S from a custom zoom is the only animated zoom. A fixed number of frames
    /// keeps position and zoom moving together.
    private func animateCenteredReset(to target: NormalizedImagePosition) {
        cancelZoomAnimation()
        let startScale = magnification
        let startPosition = ActualSizeGeometry.normalizedPosition(
            contentOffset: contentView.bounds.origin,
            documentSize: canvas.imageSize,
            viewportSize: contentView.bounds.size,
            preserving: target
        )
        animatedViewportPosition = startPosition
        zoomAnimationTask = Task { @MainActor [weak self] in
            for frame in 1...10 {
                do {
                    try await Task.sleep(nanoseconds: 18_000_000)
                } catch { return }
                guard let self, !Task.isCancelled else { return }
                let progress = CGFloat(frame) / 10
                let remaining = 1 - progress
                let eased = 1 - remaining * remaining * remaining
                let position = NormalizedImagePosition(
                    x: startPosition.x + (target.x - startPosition.x) * eased,
                    y: startPosition.y + (target.y - startPosition.y) * eased
                )
                self.animatedViewportPosition = position
                self.isApplyingViewport = true
                self.setMagnification(
                    startScale + (1 - startScale) * eased,
                    centeredAt: CGPoint(
                        x: self.contentView.bounds.midX,
                        y: self.contentView.bounds.midY
                    )
                )
                self.updateDocumentGeometry()
                self.scrollToViewportPosition(position)
                self.isApplyingViewport = false
                self.canvas.setUsesSourceTiles(self.magnification >= 1)
                self.canvas.updateVisibleRect(self.contentView.documentVisibleRect)
            }
            guard let self else { return }
            self.zoomAnimationTask = nil
            self.animatedViewportPosition = nil
            self.viewport?.update(position: target)
            self.updateAccessibilityZoomLabel()
        }
    }

    private func cancelZoomAnimation(publishingCurrentScale: Bool = false) {
        guard let zoomAnimationTask else { return }
        zoomAnimationTask.cancel()
        self.zoomAnimationTask = nil
        animatedViewportPosition = nil
        if publishingCurrentScale {
            captureViewport()
            onZoomScaleChanged(magnification, true)
        }
    }

    /// The scroll view has already changed its own transform when this runs.
    func didChangeNativeMagnification(ended: Bool) {
        updateAccessibilityZoomLabel()
        canvas.setUsesSourceTiles(magnification >= 1)
        updateDocumentGeometry()
        canvas.updateVisibleRect(contentView.documentVisibleRect)
        captureViewport()
        onZoomScaleChanged(magnification, ended)
    }

    private func updateAccessibilityZoomLabel() {
        let percent = Int((magnification * 100).rounded())
        setAccessibilityLabel(L10n.text("\(percent)% view of \(displayedItemName)"))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let retained = animatedViewportPosition ?? viewport?.position ?? .center
        let wasApplyingViewport = isApplyingViewport
        isApplyingViewport = true
        super.setFrameSize(newSize)
        updateDocumentGeometry()
        scrollToViewportPosition(retained)
        if zoomAnimationTask == nil { viewport?.update(position: retained) }
        isApplyingViewport = wasApplyingViewport
    }

    override func layout() {
        let retained = animatedViewportPosition ?? viewport?.position ?? .center
        isApplyingViewport = true
        super.layout()
        updateDocumentGeometry()
        if let viewport, zoomAnimationTask == nil {
            viewport.update(position: retained)
        }
        scrollToViewportPosition(retained)
        isApplyingViewport = false
        // Asked for before this view had a size.
        if pendingPlacement != nil { applyViewportPosition() }
        canvas.updateVisibleRect(contentView.documentVisibleRect)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let retained = animatedViewportPosition ?? viewport?.position ?? .center
        isApplyingViewport = true
        updateBackingScale()
        updateDocumentGeometry()
        scrollToViewportPosition(retained)
        if zoomAnimationTask == nil { viewport?.update(position: retained) }
        isApplyingViewport = false
        canvas.updateVisibleRect(contentView.documentVisibleRect)
    }

    private func install(source: ZoomImageSource?) {
        let retained = viewport?.position ?? .center
        isApplyingViewport = true
        updateBackingScale()
        canvas.setSource(source, backingScale: backingScale)
        canvas.setUsesSourceTiles(magnification >= 1)
        updateDocumentGeometry()
        if pendingPlacement != nil {
            applyViewportPosition()
        } else {
            scrollToViewportPosition(retained)
            viewport?.update(position: retained)
        }
        isApplyingViewport = false
        canvas.updateVisibleRect(contentView.documentVisibleRect)
        canvas.reportRepresentation()
    }

    private func updateBackingScale() {
        backingScale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 1
        canvas.setBackingScale(backingScale)
    }

    private func updateDocumentGeometry() {
        // The clip view's bounds are measured in document points. `contentSize`
        // stays in screen points while NSScrollView is magnified, which would
        // miscenter photos and restore the wrong normalized position below 100%.
        let viewportSize = contentView.bounds.size
        let imageSize = canvas.pixelSize.map {
            ActualSizeGeometry.documentSize(
                sourcePixels: $0,
                backingScale: backingScale
            )
        } ?? .zero
        let documentSize = CGSize(
            width: max(imageSize.width, viewportSize.width),
            height: max(imageSize.height, viewportSize.height)
        )
        canvas.updateGeometry(
            imageSize: imageSize,
            documentSize: documentSize
        )
    }

    private func applyViewportPosition() {
        guard canvas.pixelSize != nil, !contentView.bounds.isEmpty else { return }
        if let placement = pendingPlacement {
            let offset = ActualSizeGeometry.anchoredOffset(
                imagePosition: placement.position,
                viewportAnchor: placement.anchor,
                documentSize: canvas.imageSize,
                viewportSize: contentView.bounds.size
            )
            isApplyingViewport = true
            contentView.scroll(to: offset)
            super.reflectScrolledClipView(contentView)
            isApplyingViewport = false
            pendingPlacement = nil
            captureViewport()
        } else {
            scrollToViewportPosition(viewport?.position ?? .center)
        }
    }

    private func scrollToViewportPosition(
        _ position: NormalizedImagePosition
    ) {
        guard canvas.pixelSize != nil else { return }
        let offset = ActualSizeGeometry.contentOffset(
            for: position,
            documentSize: canvas.imageSize,
            viewportSize: contentView.bounds.size
        )
        let wasApplyingViewport = isApplyingViewport
        isApplyingViewport = true
        contentView.scroll(to: offset)
        super.reflectScrolledClipView(contentView)
        isApplyingViewport = wasApplyingViewport
    }

    private func captureViewport() {
        guard let viewport, canvas.pixelSize != nil else { return }
        let position = ActualSizeGeometry.normalizedPosition(
            contentOffset: contentView.bounds.origin,
            documentSize: canvas.imageSize,
            viewportSize: contentView.bounds.size,
            preserving: viewport.position
        )
        viewport.update(position: position)
    }
}
