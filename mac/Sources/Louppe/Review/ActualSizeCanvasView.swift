import AppKit

@MainActor
final class ActualSizeCanvasView: NSView {
    private struct DisplayTile {
        let image: NSImage
        let pixelRect: CGRect
    }

    override var isFlipped: Bool { true }

    private(set) var source: ZoomImageSource?
    private var standInPixels: CGSize?
    /// Nil while the photo's place isn't known; the preview is then fitted.
    var pixelSize: CGSize? { source?.pixelSize ?? standInPixels }
    private(set) var imageSize: CGSize = .zero
    var onTileActivityChanged: (Bool) -> Void = { _ in }
    var onDoubleClick: () -> Void = {}
    var onPanStart: (CGPoint) -> Bool = { _ in false }
    var onPanMove: (CGPoint) -> Void = { _ in }
    var onPanEnd: () -> Void = {}
    private var isPhotoPanning = false
    private let touchActions = DirectTouchClickActions()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // NSScrollView owns direct-touch panning and magnification. Only the
        // photo's double-tap action needs a bridge from its pointer handler.
        touchActions.doubleTap = { [weak self] point in
            guard let self else { return }
            let displayedFrame = self.pixelSize == nil ? self.fittedPreviewFrame() : self.imageFrame
            if displayedFrame.contains(point) { self.onDoubleClick() }
        }
        touchActions.install(on: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    var previewIsRAW = false
    var onRepresentation: (PhotoRepresentation) -> Void = { _ in }
    var onRenderingFailure: (Bool) -> Void = { _ in }
    private var visibleCoordinates: Set<ZoomTileCoordinate> = []
    private var failedCoordinates: Set<ZoomTileCoordinate> = []
    private var sourceFailed = false

    var tilePipeline = HighResolutionImagePipeline.shared

    private var itemKey: String?
    private var preview: NSImage?
    private var peakingLayer: NSImage?
    private var backingScale: CGFloat = 1
    private var imageFrame: CGRect = .zero
    private var tiles: [ZoomTileCoordinate: DisplayTile] = [:]
    private var pending: [ZoomTileCoordinate: UUID] = [:]
    private var wanted: Set<ZoomTileCoordinate> = []
    private var generation: UInt64 = 0
    private var reportsTileActivity = false
    private var showsClippingWarnings = false
    private var showsFocusPeaking = false
    private var usesSourceTiles = true

    func beginItem(key: String) {
        guard itemKey != key else { return }
        cancelPhotoPan()
        stopReportingActivity()
        itemKey = key
        sourceFailed = false
        visibleCoordinates = []
        failedCoordinates = []
        source = nil
        standInPixels = nil
        discardTiles()
        imageSize = .zero
        imageFrame = bounds
        needsDisplay = true
    }

    /// The new generation also turns away the tiles still on their way.
    private func discardTiles() {
        generation &+= 1
        tiles = [:]
        pending = [:]
        wanted = []
    }

    /// True when it changed where the photo lies.
    func setStandInPixels(_ size: CGSize?) -> Bool {
        guard standInPixels != size else { return false }
        standInPixels = size
        needsDisplay = true
        return source == nil
    }

    func setPreview(_ preview: NSImage?) {
        guard self.preview !== preview else { return }
        self.preview = preview
        needsDisplay = true
    }

    func setPeakingLayer(_ layer: NSImage?) {
        guard peakingLayer !== layer else { return }
        peakingLayer = layer
        needsDisplay = true
    }

    func setUsesSourceTiles(_ value: Bool) {
        guard usesSourceTiles != value else { return }
        usesSourceTiles = value
        failedCoordinates = []
        if !value {
            stopReportingActivity()
            discardTiles()
            if let source {
                tilePipeline.retainTileRequests(
                    sourceKey: source.key,
                    coordinates: [],
                    showsClippingWarnings: showsClippingWarnings,
                    showsFocusPeaking: showsFocusPeaking
                )
            }
        }
        reportRepresentation()
        needsDisplay = true
    }

    /// Clipping and peaking are baked into tiles, so a change re-requests them.
    @discardableResult
    func setOverlays(clipping: Bool, focusPeaking: Bool) -> Bool {
        guard showsClippingWarnings != clipping || showsFocusPeaking != focusPeaking else { return false }
        stopReportingActivity()
        showsClippingWarnings = clipping
        showsFocusPeaking = focusPeaking
        failedCoordinates = []
        discardTiles()
        tilePipeline.cancelAllTileRequests()
        needsDisplay = true
        return true
    }

    func setSource(
        _ source: ZoomImageSource?,
        backingScale: CGFloat
    ) {
        self.source = source
        sourceFailed = source == nil
        failedCoordinates = []
        visibleCoordinates = []
        self.backingScale = validScale(backingScale)
        discardTiles()
        needsDisplay = true
    }

    func setBackingScale(_ value: CGFloat) {
        let scale = validScale(value)
        guard scale != backingScale else { return }
        backingScale = scale
        // Tiles are keyed and stored in source pixels, so a display-scale
        // change only alters their point-space destination rectangles.
        needsDisplay = true
    }

    func updateGeometry(imageSize: CGSize, documentSize: CGSize) {
        self.imageSize = imageSize
        if frame.size != documentSize {
            setFrameSize(documentSize)
        }
        let nextImageFrame = CGRect(
            x: max((documentSize.width - imageSize.width) / 2, 0),
            y: max((documentSize.height - imageSize.height) / 2, 0),
            width: imageSize.width,
            height: imageSize.height
        )
        guard imageFrame != nextImageFrame else { return }
        imageFrame = nextImageFrame
        needsDisplay = true
    }

    func updateVisibleRect(_ visibleRect: CGRect) {
        guard usesSourceTiles,
              let source, imageFrame.width > 0, imageFrame.height > 0
        else { return }
        let intersection = visibleRect.intersection(imageFrame)
        guard !intersection.isNull, !intersection.isEmpty else { return }
        let sourceRect = CGRect(
            x: (intersection.minX - imageFrame.minX) * backingScale,
            y: (intersection.minY - imageFrame.minY) * backingScale,
            width: intersection.width * backingScale,
            height: intersection.height * backingScale
        )
        let tilePixels = CGFloat(HighResolutionImagePipeline.tilePixelSize)
        let maximumColumn = max(
            Int(ceil(source.pixelSize.width / tilePixels)) - 1,
            0
        )
        let maximumRow = max(
            Int(ceil(source.pixelSize.height / tilePixels)) - 1,
            0
        )
        let firstColumn = max(Int(floor(sourceRect.minX / tilePixels)) - 1, 0)
        let lastColumn = min(
            Int(floor(max(sourceRect.maxX - 1, 0) / tilePixels)) + 1,
            maximumColumn
        )
        let firstRow = max(Int(floor(sourceRect.minY / tilePixels)) - 1, 0)
        let lastRow = min(
            Int(floor(max(sourceRect.maxY - 1, 0) / tilePixels)) + 1,
            maximumRow
        )
        var coordinates: Set<ZoomTileCoordinate> = []
        if firstColumn <= lastColumn, firstRow <= lastRow {
            for row in firstRow...lastRow {
                for column in firstColumn...lastColumn {
                    coordinates.insert(
                        ZoomTileCoordinate(column: column, row: row)
                    )
                }
            }
        }
        visibleCoordinates = Set(coordinates.filter { coordinate in
            guard let rect = coordinate.pixelRect(sourceSize: source.pixelSize) else { return false }
            let intersection = rect.intersection(sourceRect)
            return !intersection.isNull && !intersection.isEmpty
        })
        failedCoordinates.formIntersection(coordinates)
        wanted = coordinates
        // Retire identities before the pipeline resumes cancelled waiters. A
        // rapid return to this region must create new requests, and old nil
        // completions must not remove or fail those replacement requests.
        pending = pending.filter { coordinates.contains($0.key) }
        tiles = tiles.filter { coordinates.contains($0.key) }
        tilePipeline.retainTileRequests(
            sourceKey: source.key,
            coordinates: coordinates,
            visible: visibleCoordinates,
            showsClippingWarnings: showsClippingWarnings,
            showsFocusPeaking: showsFocusPeaking
        )
        requestMissingTiles(source: source, center: CGPoint(x: sourceRect.midX, y: sourceRect.midY))
    }

    func prepareForRemoval() {
        cancelPhotoPan()
        // AppKit may still call layout and scroll while this view leaves its window.
        // Without a source, those calls can't ask for new tiles.
        source = nil
        itemKey = nil
        discardTiles()
        stopReportingActivity()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let displayedFrame = pixelSize == nil ? fittedPreviewFrame() : imageFrame
        if event.clickCount == 2, displayedFrame.contains(point) {
            onDoubleClick()
            return
        }
        if event.clickCount == 1, onPanStart(event.locationInWindow) {
            isPhotoPanning = true
            NSCursor.closedHand.push()
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPhotoPanning else {
            super.mouseDragged(with: event)
            return
        }
        onPanMove(event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        if isPhotoPanning {
            cancelPhotoPan()
        } else {
            super.mouseUp(with: event)
        }
    }

    private func cancelPhotoPan() {
        guard isPhotoPanning else { return }
        isPhotoPanning = false
        onPanEnd()
        NSCursor.pop()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if pixelSize == nil {
            let rect = fittedPreviewFrame()
            if !rect.isEmpty { drawPreview(in: rect) }
            return
        }
        drawPreview(in: imageFrame)
        guard usesSourceTiles else { return }
        NSGraphicsContext.current?.imageInterpolation = .none
        for tile in tiles.values {
            let rect = displayRect(of: tile.pixelRect)
            guard rect.intersects(dirtyRect) else { continue }
            tile.image.draw(
                in: rect,
                from: .zero,
                operation: .copy,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.none]
            )
        }
    }

    private func displayRect(of pixelRect: CGRect) -> CGRect {
        CGRect(
            x: imageFrame.minX + pixelRect.minX / backingScale,
            y: imageFrame.minY + pixelRect.minY / backingScale,
            width: pixelRect.width / backingScale,
            height: pixelRect.height / backingScale
        )
    }

    private func drawPreview(in rect: CGRect) {
        guard let preview else { return }
        NSGraphicsContext.current?.imageInterpolation = .high
        preview.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        drawPeakingOverPreview(in: rect)
    }

    /// Below 100% the canvas shows preview pixels, so their strokes come from
    /// the Fit layer. From 100% up a stretched Fit layer would draw thick soft
    /// bands that disagree with the tiles' one-pixel strokes, so strokes wait
    /// for the tiles.
    private func drawPeakingOverPreview(in rect: CGRect) {
        guard !usesSourceTiles else { return }
        peakingLayer?.draw(in: rect, from: .zero, operation: .sourceOver,
                           fraction: 1, respectFlipped: true, hints: nil)
    }

    private func fittedPreviewFrame() -> CGRect {
        guard let preview else { return .zero }
        return FittedImageGeometry.frame(
            imageSize: preview.size,
            containerSize: bounds.size
        )
    }

    /// Visible tiles first, nearest the middle of the viewport first.
    private func requestMissingTiles(source: ZoomImageSource, center: CGPoint) {
        let missing = wanted.subtracting(tiles.keys).subtracting(pending.keys).subtracting(failedCoordinates)
        guard !missing.isEmpty else {
            updateActivityReport()
            return
        }
        let tilePixels = CGFloat(HighResolutionImagePipeline.tilePixelSize)
        let requests = missing.map { coordinate in
            (coordinate, UUID(), hypot((CGFloat(coordinate.column) + 0.5) * tilePixels - center.x,
                                       (CGFloat(coordinate.row) + 0.5) * tilePixels - center.y))
        }.sorted { a, b in
            let aVisible = visibleCoordinates.contains(a.0)
            return aVisible == visibleCoordinates.contains(b.0) ? a.2 < b.2 : aVisible
        }.map { ($0.0, $0.1) }
        for (coordinate, requestID) in requests { pending[coordinate] = requestID }
        updateActivityReport()
        let requestGeneration = generation
        let pipeline = tilePipeline
        let clipping = showsClippingWarnings
        let focusPeaking = showsFocusPeaking
        for (coordinate, requestID) in requests {
            Task { @MainActor [weak self] in
                guard let isVisible = self?.isVisible(coordinate, for: requestID) else { return }
                let tile = await pipeline.tile(
                    for: source,
                    coordinate: coordinate,
                    showsClippingWarnings: clipping,
                    showsFocusPeaking: focusPeaking,
                    queuePriority: isVisible ? .veryHigh : .normal
                )
                guard let self else { return }
                guard self.generation == requestGeneration,
                      self.pending[coordinate] == requestID else { return }
                self.pending.removeValue(forKey: coordinate)
                defer { self.updateActivityReport() }
                guard self.source?.key == source.key,
                      self.wanted.contains(coordinate) else { return }
                guard let tile else {
                    self.failedCoordinates.insert(coordinate)
                    return
                }
                let rect = self.displayRect(of: tile.pixelRect)
                self.tiles[coordinate] = DisplayTile(
                    image: NSImage(cgImage: tile.image, size: rect.size),
                    pixelRect: tile.pixelRect
                )
                self.setNeedsDisplay(rect)
            }
        }
    }

    /// Nil once the request was replaced or retired.
    private func isVisible(_ coordinate: ZoomTileCoordinate, for requestID: UUID) -> Bool? {
        pending[coordinate] == requestID ? visibleCoordinates.contains(coordinate) : nil
    }

    func reportRepresentation() {
        let failed = sourceFailed || !failedCoordinates.isDisjoint(with: visibleCoordinates)
        onRenderingFailure(failed)
        onRepresentation(PhotoRepresentation.viewport(
            hasSource: source != nil,
            usesTiles: usesSourceTiles,
            visibleTilesReady: !visibleCoordinates.isEmpty && visibleCoordinates.isSubset(of: Set(tiles.keys)),
            hasPreview: preview != nil,
            previewIsRAW: previewIsRAW,
            failed: failed
        ))
    }

    private func updateActivityReport() {
        reportRepresentation()
        let active = !pending.isEmpty
        guard active != reportsTileActivity else { return }
        reportsTileActivity = active
        onTileActivityChanged(active)
    }

    private func stopReportingActivity() {
        guard reportsTileActivity else { return }
        reportsTileActivity = false
        onTileActivityChanged(false)
    }

    private func validScale(_ value: CGFloat) -> CGFloat {
        value.isFinite && value > 0 ? value : 1
    }
}
