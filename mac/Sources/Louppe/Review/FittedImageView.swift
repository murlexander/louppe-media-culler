import AppKit
import SwiftUI

/// Only as large as the photo, so that a double-click beside it does nothing.
struct ZoomableFittedImage: View {
    @Environment(\.mediaReadAccess) private var mediaReadAccess
    @Environment(\.originalFileDragProvider) private var dragProvider
    @Environment(\.displayScale) private var displayScale
    let item: PhotoItem
    let mode: ZoomMode
    let image: NSImage
    /// Transparent focus-peaking strokes for the same photo, scaled with it.
    var peakingLayer: NSImage? = nil
    /// The peaking measurement size for the photo's displayed pixels,
    /// reported only while peaking is on so navigation costs nothing extra.
    var measuresPeaking = false
    var onPeakingMeasuredLongEdge: (CGFloat?) -> Void = { _ in }
    var decoder: AppleRawDecoder = .appleDefault
    /// Off for a JPEG XL header's preview: measuring opens the file again and
    /// redraws the zoom control, which shows no percentage before Fit is ready.
    var measuresScale = true
    /// The photo's size when it needs no measuring (`PhotoStandIn`).
    var knownPixels: CGSize? = nil
    /// Only the settled full preview prepares the 100% recipe after a dwell.
    var warmsZoomSource = true
    var maximumSize: CGSize? = nil
    let pinchResetGeneration: UInt64
    let onMeasuredScale: (CGFloat, PhotoContentRevision, ZoomMode) -> Void
    let onDoubleClick: (NormalizedImagePosition) -> Void
    let onMagnify: (NormalizedImagePosition, CGPoint, CGFloat, CGSize, CGFloat) -> Void
    @State private var livePinchFactor: CGFloat = 1
    @State private var livePinchPosition: NormalizedImagePosition = .center
    @State private var sourcePixelSize: CGSize?
    @State private var measuredRevision: PhotoContentRevision?
    @State private var containerSize: CGSize = .zero
    /// The wait after the Fit preview before the 100% recipe is built, so photos passed
    /// quickly never decode whole. JPEG XL also waits until 100% was used once.
    static let zoomSourceDwellNanoseconds: UInt64 = 500_000_000

    var body: some View {
        GeometryReader { geometry in
            let imageFrame = FittedImageGeometry.frame(
                imageSize: image.size,
                containerSize: geometry.size,
                maximumSize: maximumSize
            )
            if !imageFrame.isEmpty {
                Image(nsImage: image)
                    .resizable()
                    .frame(
                        width: imageFrame.width,
                        height: imageFrame.height
                    )
                    .overlay {
                        if let peakingLayer {
                            Image(nsImage: peakingLayer)
                                .resizable()
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                    .overlay {
                        FittedImageDoubleClickOverlay(
                            onDoubleClick: onDoubleClick,
                            dragPlan: dragProvider?.plan,
                            dragImage: image,
                            onMagnify: { position, factor, backingScale, ended in
                                livePinchPosition = position
                                livePinchFactor = min(max(factor, 0.25), 4)
                                guard ended else { return }
                                let anchor = CGPoint(
                                    x: (imageFrame.minX + position.x * imageFrame.width)
                                        / geometry.size.width,
                                    y: (imageFrame.minY + position.y * imageFrame.height)
                                        / geometry.size.height
                                )
                                onMagnify(
                                    position, anchor, factor,
                                    geometry.size, backingScale
                                )
                            }
                        )
                        .accessibilityHidden(true)
                    }
                    .scaleEffect(
                        livePinchFactor,
                        anchor: UnitPoint(
                            x: livePinchPosition.x,
                            y: livePinchPosition.y
                        )
                    )
                    .position(
                        x: imageFrame.midX,
                        y: imageFrame.midY
                    )
                    .accessibilityLabel(item.displayName)
                    .accessibilityAction(named: Text(L10n.text("View at 100%"))) {
                        onDoubleClick(.center)
                    }
                    .accessibilityHint(
                        L10n.text("Double-click to inspect this point at 100 percent.")
                    )
            }
            Color.clear.frame(width: 0, height: 0)
                .onChange(of: measuresPeaking ? FocusPeakingProcessor.measuredLongEdge(
                    forDisplayed: max(imageFrame.width, imageFrame.height) * displayScale
                ) : nil, initial: true) { _, edge in
                    if let edge { onPeakingMeasuredLongEdge(edge) }
                }
                .onAppear { containerSize = geometry.size }
                .onChange(of: geometry.size) { _, size in
                    containerSize = size
                }
        }
        .task(id: measuresScale ? "\(HighResolutionImagePipeline.sourceKey(for: item, decoder: decoder))|\(knownPixels ?? .zero)" : nil) {
            guard measuresScale else { return }
            if let knownPixels {
                measuredRevision = item.contentRevision
                sourcePixelSize = knownPixels
                return reportMeasuredScale()
            }
            let requestedItem = item
            let revision = requestedItem.contentRevision
            // Header properties, not the recipe: passing photos never decode
            // or retain a whole source just for the zoom readout.
            let pixelSize = await HighResolutionImagePipeline.shared.pixelSize(for: requestedItem, decoder: decoder, sourceAccess: mediaReadAccess)
            guard !Task.isCancelled else { return }
            measuredRevision = revision
            sourcePixelSize = pixelSize
            reportMeasuredScale()
            guard warmsZoomSource else { return }
            try? await Task.sleep(nanoseconds: Self.zoomSourceDwellNanoseconds)
            guard !Task.isCancelled else { return }
            // Cancelling this view task retires the admitted waiter.
            await HighResolutionImagePipeline.shared.warmSource(for: requestedItem, decoder: decoder, sourceAccess: mediaReadAccess)
        }
        .onChange(of: containerSize) { _, _ in reportMeasuredScale() }
        .onChange(of: displayScale) { _, _ in reportMeasuredScale() }
        .onChange(of: mode) { _, _ in
            livePinchFactor = 1
            reportMeasuredScale()
        }
        .onChange(of: item.contentRevision) { _, _ in
            livePinchFactor = 1
            sourcePixelSize = nil
        }
        .onChange(of: pinchResetGeneration) { _, _ in
            livePinchFactor = 1
        }
    }

    private func reportMeasuredScale() {
        guard measuredRevision == item.contentRevision,
              let sourcePixelSize,
              containerSize.width > 0,
              containerSize.height > 0 else { return }
        onMeasuredScale(
            ActualSizeGeometry.fitZoom(
                sourcePixels: sourcePixelSize,
                backingScale: displayScale,
                viewportSize: containerSize,
                maximumSize: maximumSize
            ),
            item.contentRevision,
            mode
        )
    }
}

/// Covers exactly the photo. Reports points from the top left, like the 100% viewport.
private struct FittedImageDoubleClickOverlay: NSViewRepresentable {
    let onDoubleClick: (NormalizedImagePosition) -> Void
    /// Fit and Phone only; 100% and custom zoom use the panning canvas.
    let dragPlan: (@MainActor (CGRect, NSImage?) -> OriginalFileDragPlan?)?
    let dragImage: NSImage
    let onMagnify: (NormalizedImagePosition, CGFloat, CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> FittedImageDoubleClickView {
        let view = FittedImageDoubleClickView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(
        _ nsView: FittedImageDoubleClickView,
        context: Context
    ) {
        nsView.onDoubleClick = onDoubleClick
        nsView.dragPlan = dragPlan
        nsView.dragImage = dragImage
        nsView.onMagnify = onMagnify
    }
}

@MainActor
final class FittedImageDoubleClickView: NSView {
    override var isFlipped: Bool { true }

    var onDoubleClick: (NormalizedImagePosition) -> Void = { _ in }
    var dragPlan: (@MainActor (CGRect, NSImage?) -> OriginalFileDragPlan?)?
    /// The pixels on screen, reused as the drag image (never re-decoded).
    var dragImage: NSImage?
    let dragArm = OriginalFileDragArm()
    var onMagnify: (NormalizedImagePosition, CGFloat, CGFloat, Bool) -> Void = { _, _, _, _ in }
    private var magnificationFactor: CGFloat = 1
    private var lastPinchPosition: NormalizedImagePosition?
    private var pinchIsActive = false
    private let touchActions = DirectTouchClickActions()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installMagnificationRecognizer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installMagnificationRecognizer()
    }

    private func installMagnificationRecognizer() {
        touchActions.doubleTap = { [weak self] point in
            guard let self, let position = FittedImageGeometry.normalizedPosition(at: point, in: self.bounds)
            else { return }
            self.onDoubleClick(position)
        }
        touchActions.install(on: self)
        // NSResponder's begin/endGesture callbacks are no longer delivered.
        addGestureRecognizer(NSMagnificationGestureRecognizer(
            target: self,
            action: #selector(handleMagnification(_:))
        ))
    }

    @objc func handleMagnification(_ recognizer: NSMagnificationGestureRecognizer) {
        let point = recognizer.location(in: self)
        let backingScale = window?.backingScaleFactor ?? 1
        switch recognizer.state {
        case .began, .changed:
            if recognizer.state == .began || !pinchIsActive { beginPinch() }
            updatePinch(factor: 1 + recognizer.magnification,
                        at: point, backingScale: backingScale)
        case .ended:
            guard pinchIsActive else { return }
            updatePinch(factor: 1 + recognizer.magnification,
                        at: point, backingScale: backingScale)
            finishPinch(backingScale: backingScale)
        case .cancelled, .failed:
            cancelPinch(backingScale: backingScale)
        default:
            break
        }
    }

    func beginPinch() {
        dragArm.disarm()
        pinchIsActive = true
        magnificationFactor = 1
        lastPinchPosition = nil
    }

    func updatePinch(factor: CGFloat, at point: CGPoint, backingScale: CGFloat) {
        magnificationFactor = max(0.01, factor)
        reportPinch(at: point, backingScale: backingScale)
    }

    private func reportPinch(at point: CGPoint, backingScale: CGFloat) {
        // Recognition can end just outside the image. Keep the first valid
        // anchor so the terminal callback still enters the pannable viewport.
        if lastPinchPosition == nil {
            lastPinchPosition = FittedImageGeometry.normalizedPosition(
                at: point,
                in: bounds
            )
        }
        if let lastPinchPosition {
            onMagnify(lastPinchPosition, magnificationFactor,
                      backingScale, false)
        }
    }

    func finishPinch(backingScale: CGFloat) {
        guard pinchIsActive else { return }
        pinchIsActive = false
        guard let lastPinchPosition else { return }
        onMagnify(lastPinchPosition, magnificationFactor,
                  backingScale, true)
        self.lastPinchPosition = nil
    }

    private func cancelPinch(backingScale: CGFloat) {
        guard pinchIsActive else { return }
        pinchIsActive = false
        if let lastPinchPosition {
            onMagnify(lastPinchPosition, 1, backingScale, false)
        }
        self.lastPinchPosition = nil
        magnificationFactor = 1
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else {
            // A first down may become a copy-only drag of the originals.
            // The provider and pixels are the pressed photo's: this view is
            // reused when the keyboard steps to a cached photo, and a
            // gesture that outlives its photo is cancelled, never retargeted.
            var resolve: OriginalFileDragArm.Resolver?
            if !pinchIsActive, let pressedPlan = dragPlan {
                let pressedImage = dragImage
                resolve = { [weak self] () -> OriginalFileDragPlan? in
                    guard let self else { return nil }
                    return pressedPlan(self.bounds, pressedImage)
                }
            }
            dragArm.arm(event: event, at: convert(event.locationInWindow, from: nil), resolve: resolve)
            return
        }
        dragArm.disarm()
        let point = convert(event.locationInWindow, from: nil)
        guard let position = FittedImageGeometry.normalizedPosition(
            at: point,
            in: bounds
        ) else {
            return
        }
        onDoubleClick(position)
    }

    /// A photo in an inactive window can still be dragged out, as in Finder.
    /// A single click only arms the drag, so this adds no click-through action.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { dragPlan != nil }

    /// A drag leaves an inactive window behind its drop target; a plain click
    /// orders it front on mouse-up as usual.
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { dragPlan != nil }

    override func mouseDragged(with event: NSEvent) {
        guard !pinchIsActive else { dragArm.disarm(); return }
        dragArm.dragged(event, to: convert(event.locationInWindow, from: nil), in: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragArm.mouseUp()
    }
}
