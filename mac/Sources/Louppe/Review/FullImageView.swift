import SwiftUI
import AppKit

/// Stands in for a photo whose file isn't on this Mac yet (Apple Photos), and
/// stays until that file is decoded.
struct PhotoStandIn {
    var image: NSImage?
    /// Names these exact pixels for clipping and peaking. Nil for a thumbnail,
    /// which gets neither.
    var representation: String?
    /// The photo's own size, which gives a real scale before the file is there.
    var sourcePixels: CGSize?
    /// The item has its file now.
    var hasFile = false
    /// No picture can be had.
    var failed = false
}

/// The big central image in the Gallery view, with fit / 100% / phone-size zoom.
struct FullImageView: View {
    @Environment(\.mediaReadAccess) private var mediaReadAccess
    /// Key-repeat protection before clipping or peaking work; Photos previews share it.
    static let navigationDebounceNanoseconds = FitRequestTiming.debounceNanoseconds
    #if LOUPPE_TEST_SEAMS
    static var fitRequestTimingForTesting: (debounceNanoseconds: UInt64, isolatedStepInterval: Duration)? {
        get { FitRequestTiming.forTesting }
        set { FitRequestTiming.forTesting = newValue }
    }
    #endif
    @Environment(\.openWindow) private var openWindow
    @AppStorage(RawDisplayMode.preferenceKey) private var rawDisplayMode = RawDisplayMode.fast
    @AppStorage(AppleRawDecoder.preferenceKey) private var rawDecoder = AppleRawDecoder.appleDefault

    let item: PhotoItem
    private let imagePipeline: ImagePipeline
    @Binding var zoomMode: ZoomMode
    let showsClippingWarnings: Bool
    let showsFocusPeaking: Bool
    let actualSizeViewport: ActualSizeViewport
    let zoomScale: CGFloat
    /// Fit/phone-size double-click asks the store to enter 100% at this point.
    let onZoomToActual: (NormalizedImagePosition) -> Void
    /// A second double-click in 100% asks the store to return to Fit.
    let onZoomToFit: () -> Void
    let onZoomScaleChanged: (CGFloat, Bool) -> Void
    let onFittedScaleMeasured: (CGFloat, PhotoContentRevision, ZoomMode) -> Void
    let onZoomFromFit: (CGFloat, NormalizedImagePosition, CGPoint, PhotoContentRevision) -> Void
    /// The toolbar's spinner shows it, not the photo area.
    var onLoading: (Bool) -> Void
    let onRepresentation: (PhotoRepresentation, PhotoContentRevision) -> Void
    let onPreviewFallback: (PhotoContentRevision) -> Void
    let standIn: PhotoStandIn?
    /// Whether a zoomed stand-in's file can't be drawn. RAW files say so here.
    let onStandInFileFailure: (Bool) -> Void

    /// The red tint over a stand-in's own pixels.
    @State private var standInTint: (representation: String, image: NSImage)?
    @State private var image: NSImage?
    /// The previous size tier's pixels for the same `DecodeKey`.
    @State private var tierStandIn: NSImage?
    @State private var displayCoverage = ImagePipeline.displayCoverage
    @State private var loaded: DecodeKey
    @State private var loadedSizing = FitDecodeSizing.bounded
    @State private var fallbackRevision: PhotoContentRevision?
    @State private var actualRenderingFailed = false
    @State private var clippingImage: NSImage?
    @State private var peaking: PeakingLayer?
    /// Fit and phone-size layers are measured at the photo's displayed size
    /// (in 1.25× steps), reported by the fitted view.
    @State private var peakingMeasuredLongEdge: CGFloat?
    /// The thumbnail, until the real decode is there.
    @State private var preview: NSImage?
    /// A JPEG XL photo's camera preview, shown while it has no thumbnail either.
    /// Fit and phone size only: 100% would magnify its 160 pixels.
    @State private var headerPreview: NSImage?
    @State private var failedToLoad = false
    @State private var previewRetryGeneration: UInt64 = 0
    @State private var fittedPinchGeneration: UInt64 = 0
    @State private var fittedPinchResetGeneration: UInt64 = 0
    @State private var clippingKey: DecodeKey
    @State private var previewChanges = PreviewChangeClock()

    /// When the previewed photo last changed. A reference, so recording it
    /// never invalidates the view.
    private final class PreviewChangeClock {
        private var id: PreviewLoadID?
        private var last: ContinuousClock.Instant?
        private var isolated = true

        /// Whether the change to `id` came long enough after the one before
        /// it. The preview and stand-in tasks get one answer, in either order.
        func isIsolated(_ id: PreviewLoadID, after interval: Duration) -> Bool {
            guard self.id != id else { return isolated }
            let now = ContinuousClock.now
            isolated = last.map { now - $0 >= interval } ?? true
            self.id = id
            last = now
            return isolated
        }
    }

    /// Which pixels a decode gives. Its size tiers line up with each other.
    private struct DecodeKey: Hashable {
        let revision: PhotoContentRevision
        let mode: RawDisplayMode
        let decoder: AppleRawDecoder
    }

    private struct PeakingLayer {
        let image: NSImage
        let key: DecodeKey
        /// Set when the strokes were measured on a stand-in. They fit its file too.
        let standIn: String?
    }

    /// Nil while peaking is off, so navigation starts no peaking task.
    private struct PeakingLoadID: Hashable {
        let key: DecodeKey
        let sizing: FitDecodeSizing
        let source: ObjectIdentifier
        let standIn: String?
        /// Nil at 100%: below it the canvas shows the decode itself.
        let measuredLongEdge: CGFloat?
    }

    private struct ClippingLoadID: Hashable {
        let key: DecodeKey
        let isEnabled: Bool
    }

    private struct PreviewLoadID: Hashable {
        let key: DecodeKey
        let sizing: FitDecodeSizing
        let retryGeneration: UInt64
    }

    private struct StandInLoadID: Hashable {
        let preview: PreviewLoadID
        let fullIsLoaded: Bool
    }

    private var fitSizing: FitDecodeSizing {
        FitDecodeSizing(item: item, mode: displayMode, coverage: displayCoverage)
    }

    private func sizingIsCurrent(_ sizing: FitDecodeSizing) -> Bool {
        fitSizing == sizing && FitDecodeSizing(item: item, mode: displayMode, coverage: ImagePipeline.displayCoverage) == sizing
    }

    /// Whether a task that began for these pixels should still go on.
    private func stillLoads(_ key: DecodeKey, _ sizing: FitDecodeSizing) -> Bool {
        !Task.isCancelled && rawDecoder == key.decoder && loaded == key && loadedSizing == sizing
    }

    private var displayMode: RawDisplayMode {
        fallbackRevision == item.contentRevision ? .fast : rawDisplayMode
    }

    init(
        item: PhotoItem,
        zoomMode: Binding<ZoomMode>,
        showsClippingWarnings: Bool = false,
        showsFocusPeaking: Bool = false,
        actualSizeViewport: ActualSizeViewport,
        zoomScale: CGFloat = 1,
        onZoomToActual: @escaping (NormalizedImagePosition) -> Void,
        onZoomToFit: @escaping () -> Void,
        onZoomScaleChanged: @escaping (CGFloat, Bool) -> Void = { _, _ in },
        onFittedScaleMeasured: @escaping (CGFloat, PhotoContentRevision, ZoomMode) -> Void = { _, _, _ in },
        onZoomFromFit: @escaping (CGFloat, NormalizedImagePosition, CGPoint, PhotoContentRevision) -> Void = { _, _, _, _ in },
        onPreviewFallback: @escaping (PhotoContentRevision) -> Void = { _ in },
        onRepresentation: @escaping (PhotoRepresentation, PhotoContentRevision) -> Void = { _, _ in },
        onLoading: @escaping (Bool) -> Void = { _ in },
        standIn: PhotoStandIn? = nil,
        onStandInFileFailure: @escaping (Bool) -> Void = { _ in },
        imagePipeline: ImagePipeline = .shared
    ) {
        self.standIn = standIn
        self.onStandInFileFailure = onStandInFileFailure
        self.item = item
        self.imagePipeline = imagePipeline
        self._zoomMode = zoomMode
        self.showsClippingWarnings = showsClippingWarnings
        self.showsFocusPeaking = showsFocusPeaking
        self.actualSizeViewport = actualSizeViewport
        self.zoomScale = zoomScale
        self.onZoomToActual = onZoomToActual
        self.onZoomToFit = onZoomToFit
        self.onZoomScaleChanged = onZoomScaleChanged
        self.onFittedScaleMeasured = onFittedScaleMeasured
        self.onZoomFromFit = onZoomFromFit
        self.onLoading = onLoading
        self.onRepresentation = onRepresentation
        self.onPreviewFallback = onPreviewFallback
        let unread = DecodeKey(revision: item.contentRevision, mode: .fast, decoder: .appleDefault)
        self._loaded = State(initialValue: unread)
        self._clippingKey = State(initialValue: unread)
        // Only the caches in memory: a prefetched neighbour appears at once at full
        // quality, anything else starts from its thumbnail.
        guard item.isSupported else { return }
        let mode = RawDisplayMode(rawValue: UserDefaults.standard.string(forKey: RawDisplayMode.preferenceKey) ?? "") ?? .fast
        let decoder = AppleRawDecoder.load()
        let key = DecodeKey(revision: item.contentRevision, mode: mode, decoder: decoder)
        self._loaded = State(initialValue: key)
        self._clippingKey = State(initialValue: key)
        let coverage = ImagePipeline.displayCoverage
        let sizing = FitDecodeSizing(item: item, mode: mode, coverage: coverage)
        self._displayCoverage = State(initialValue: coverage)
        self._loadedSizing = State(initialValue: sizing)
        let cachedFull = imagePipeline.cachedFullImage(for: item, mode: mode, decoder: decoder, sizing: sizing)
        self._image = State(initialValue: cachedFull)
        self._clippingImage = State(
            initialValue: ClippingPreviewPipeline.shared.cachedImage(for: item, mode: mode, decoder: decoder)
        )
        if cachedFull == nil, !mode.rendersRAW(for: item) {
            self._preview = State(initialValue: imagePipeline.cachedThumbnail(for: item))
        }
    }

    var body: some View {
        let contentRevision = item.contentRevision
        let mode = displayMode
        let rendersRAW = mode.rendersRAW(for: item)
        let sizing = fitSizing
        let key = DecodeKey(revision: contentRevision, mode: mode, decoder: rawDecoder)
        let loadID = PreviewLoadID(key: key, sizing: sizing, retryGeneration: previewRetryGeneration)
        let currentLoad = loadedSizing == sizing && loaded == key
        let displayedImage = currentLoad
            ? image
            : imagePipeline.cachedFullImage(for: item, mode: mode, decoder: rawDecoder, sizing: sizing)
        // Keep full pixels across a tier change, including the interval before
        // the new task registers. Readiness still belongs to the requested tier.
        let retainedTierImage = loaded == key
            ? tierStandIn ?? (loadedSizing != sizing ? image : nil)
            : nil
        let currentHeaderPreview = rendersRAW || zoomMode == .actual ? nil : currentLoad
            ? headerPreview
            : imagePipeline.cachedHeaderPreview(for: item)
        let thumbnailPreview = rendersRAW ? nil : (currentLoad ? preview : imagePipeline.cachedThumbnail(for: item)) ?? currentHeaderPreview
        let displayedPreview = retainedTierImage ?? standIn?.image ?? thumbnailPreview
        let displayedClippingImage = clippingKey == key
            ? clippingImage
            : ClippingPreviewPipeline.shared.cachedImage(for: item, mode: mode, decoder: rawDecoder)
        let tintedStandIn = showsClippingWarnings
            ? standInTint.flatMap { $0.representation == standIn?.representation ? $0.image : nil }
            : nil
        let presentationImage = showsClippingWarnings
            ? displayedClippingImage ?? (tintedStandIn == nil ? displayedImage : nil)
            : displayedImage
        let presentationPreview = showsClippingWarnings
            ? displayedClippingImage ?? tintedStandIn ?? displayedPreview
            : displayedPreview
        // Peaking measures the decoded Fit pixels, never the thumbnail or the clipping
        // tint. The zoom canvas gets it in every mode too: it draws preview pixels below
        // 100% and while tiles load, and its own magnification decides when tiles come.
        let decodedImage = displayedImage ?? retainedTierImage
        let measuredStandIn = decodedImage == nil ? standIn?.representation : nil
        let peakingSource = showsFocusPeaking
            ? decodedImage ?? (measuredStandIn == nil ? nil : standIn?.image)
            : nil
        let peakingLoadID = peakingSource.map {
            PeakingLoadID(key: key, sizing: sizing, source: ObjectIdentifier($0), standIn: measuredStandIn,
                          measuredLongEdge: zoomMode == .actual ? nil : peakingMeasuredLongEdge)
        }
        let peakingLayer = showsFocusPeaking ? peaking.flatMap {
            $0.key == key || ($0.standIn != nil && $0.standIn == standIn?.representation) ? $0.image : nil
        } : nil
        Group {
            if !item.isSupported, standIn == nil {
                ContentUnavailableView {
                    Label(L10n.text("File isn't supported"), systemImage: "doc.questionmark")
                } description: {
                    Text(L10n.text("No preview for \(item.fileTypeLabel). You can still rate it — \(item.displayName)"))
                } actions: {
                    Button(L10n.text("Show in Finder")) { showInFinder() }
                        .disabled(CameraFolder.containing(item.primaryURL) != nil)
                    Button(L10n.text("Supported Formats")) {
                        openWindow(id: LouppeHelpWindow.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch zoomMode {
                case .actual:
                    ActualSizeImageView(
                        item: item,
                        preview: presentationImage ?? presentationPreview,
                        showsClippingWarnings: showsClippingWarnings,
                        showsFocusPeaking: showsFocusPeaking,
                        peakingLayer: peakingLayer,
                        viewport: actualSizeViewport,
                        onDoubleClick: onZoomToFit,
                        onLoading: onLoading,
                        zoomScale: zoomScale,
                        onZoomScaleChanged: onZoomScaleChanged,
                        previewIsRAW: rendersRAW && (presentationImage ?? retainedTierImage) != nil,
                        decoder: rawDecoder,
                        retryGeneration: previewRetryGeneration,
                        onRenderingFailure: { failed in
                            actualRenderingFailed = failed
                            if standIn?.hasFile == true { onStandInFileFailure(failed && !item.isRaw) }
                        },
                        onRepresentation: { representation in
                            guard zoomMode == .actual else { return }
                            onRepresentation(representation, contentRevision)
                        },
                        standInPixels: standIn?.sourcePixels,
                        awaitsFile: standIn?.hasFile == false
                    )
                // Three branches: each has its own identity, so a change between
                // them starts the fitted view's measuring again.
                case .fit where presentationImage != nil:
                    if let presentationImage {
                        fittedImage(presentationImage, mode: .fit, peakingLayer: peakingLayer)
                    }
                case .small where presentationImage != nil:
                    if let presentationImage {
                        fittedImage(presentationImage, mode: .small, peakingLayer: peakingLayer)
                    }
                case .fit, .small:
                    if currentLoad, failedToLoad, standIn == nil {
                        renderingFailure(rendersRAW: rendersRAW, contentRevision: contentRevision)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let presentationPreview {
                        // Blurry but instant; the full decode replaces it.
                        fittedImage(presentationPreview, mode: zoomMode, peakingLayer: peakingLayer,
                                    isPreview: true, measuresScale: presentationPreview !== currentHeaderPreview)
                    } else {
                        // Nothing cached yet: the toolbar's spinner says so.
                        Color.clear
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if zoomMode == .actual, item.isRaw, actualRenderingFailed {
                // Leave the inspection point and the rest of the tile viewport exposed.
                // An opaque message card: its text must read over any photo.
                renderingFailure(rendersRAW: true, contentRevision: contentRevision, isActualSize: true)
                    // ContentUnavailableView's secondary ink falls below 4.5:1 on the light card.
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
                    .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 12), role: .message))
                    .padding(12)
            }
        }
        .onChange(of: fittedRepresentation, initial: true) { _, representation in
            if zoomMode != .actual { onRepresentation(representation, contentRevision) }
        }
        .onChange(of: zoomMode) { _, mode in
            if mode != .actual { onRepresentation(fittedRepresentation, contentRevision) }
        }
        .onChange(of: contentRevision) { _, _ in
            actualRenderingFailed = false
            if zoomMode != .actual { onRepresentation(fittedRepresentation, contentRevision) }
        }
        .onChange(of: mode) { _, _ in actualRenderingFailed = false }
        .onChange(of: rawDisplayMode) { _, _ in fallbackRevision = nil }
        .onChange(of: rawDecoder) { _, _ in
            fallbackRevision = nil
            actualRenderingFailed = false
            fittedPinchGeneration &+= 1
            if zoomMode != .actual { onRepresentation(fittedRepresentation, contentRevision) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ImagePipeline.displayCoverageDidChange).receive(on: DispatchQueue.main)) { _ in
            displayCoverage = ImagePipeline.displayCoverage
        }
        .onAppear { displayCoverage = ImagePipeline.displayCoverage }
        .task(id: loadID) {
            let cachedFull = imagePipeline.cachedFullImage(for: item, mode: mode, decoder: key.decoder, sizing: sizing)
            tierStandIn = cachedFull == nil && loaded == key ? image ?? tierStandIn : nil
            loaded = key
            loadedSizing = sizing
            image = cachedFull
            preview = cachedFull == nil && !rendersRAW ? imagePipeline.cachedThumbnail(for: item) : nil
            headerPreview = cachedFull == nil && !rendersRAW ? imagePipeline.cachedHeaderPreview(for: item) : nil
            failedToLoad = false
            let timing = FitRequestTiming.current
            let isolatedStep = previewChanges.isIsolated(loadID, after: timing.isolatedStepInterval)
            guard item.isSupported, cachedFull == nil else { return }

            // Key repeat starts and cancels several tasks in a few milliseconds:
            // let stale ones go before they add work. An isolated step waits for nothing.
            if !isolatedStep {
                try? await Task.sleep(nanoseconds: timing.debounceNanoseconds)
            }
            guard stillLoads(key, sizing), sizingIsCurrent(sizing) else { return }
            onLoading(true)
            defer { onLoading(false) }
            let full = await imagePipeline.fullImage(
                for: item, mode: mode, decoder: key.decoder, sizing: sizing, sourceAccess: mediaReadAccess
            )
            guard stillLoads(key, sizing), sizingIsCurrent(sizing) else { return }
            image = full
            tierStandIn = nil
            failedToLoad = (full == nil)
        }
        .task(id: StandInLoadID(
            preview: loadID,
            fullIsLoaded: currentLoad && image != nil
        )) {
            // Its own task: a busy thumbnail lane must never hold up the full
            // preview, and publishing that preview retires this one.
            guard standIn == nil, item.isSupported, !rendersRAW,
                  imagePipeline.cachedFullImage(for: item, mode: mode, decoder: key.decoder) == nil,
                  imagePipeline.cachedThumbnail(for: item) == nil
            else { return }
            // An isolated step reads the thumbnail at once. A JPEG XL photo without
            // one would start a second whole-image decode, so it still waits for Fit.
            let timing = FitRequestTiming.current
            let isolatedStep = previewChanges.isIsolated(loadID, after: timing.isolatedStepInterval)
            if !isolatedStep || ImagePipeline.decodesWholeImage(item) {
                try? await Task.sleep(nanoseconds: timing.debounceNanoseconds)
                guard stillLoads(key, sizing), image == nil else { return }
            }
            let thumb = await imagePipeline.thumbnail(for: item, sourceAccess: mediaReadAccess)
            guard stillLoads(key, sizing), image == nil else { return }
            preview = thumb
        }
        .task(id: StandInLoadID(
            preview: loadID,
            fullIsLoaded: currentLoad && image != nil
        )) {
            // A JPEG XL photo, or a JPEG on a camera, without a thumbnail shows its
            // header's preview meanwhile, during key repeat too: the read is small.
            // Its own task: the photo's drive may be asleep, and a thumbnail on
            // this Mac must not wait for it.
            guard standIn == nil, item.isSupported, !rendersRAW, zoomMode != .actual,
                  ImagePipeline.hasHeaderPreview(item),
                  imagePipeline.cachedFullImage(for: item, mode: mode, decoder: key.decoder) == nil,
                  imagePipeline.cachedThumbnail(for: item) == nil
            else { return }
            let small = await imagePipeline.headerPreview(for: item, sourceAccess: mediaReadAccess)
            guard stillLoads(key, sizing), image == nil else { return }
            if headerPreview !== small { headerPreview = small }
        }
        .task(id: ClippingLoadID(key: key, isEnabled: showsClippingWarnings)) {
            let cached = ClippingPreviewPipeline.shared.cachedImage(for: item, mode: mode, decoder: key.decoder)
            clippingImage = cached
            clippingKey = key
            guard showsClippingWarnings, item.mediaKind == .photo, item.isSupported, cached == nil else { return }
            // Without this, key repeat would ask for a full decode of every photo it passes.
            try? await Task.sleep(nanoseconds: Self.navigationDebounceNanoseconds)
            guard !Task.isCancelled, rawDecoder == key.decoder, clippingKey == key else { return }
            onLoading(true)
            defer { onLoading(false) }
            let tinted = await ClippingPreviewPipeline.shared.image(
                for: item, mode: mode, decoder: key.decoder, sourceAccess: mediaReadAccess
            )
            guard !Task.isCancelled, rawDecoder == key.decoder, clippingKey == key else { return }
            clippingImage = tinted
        }
        .task(id: showsClippingWarnings && displayedClippingImage == nil ? standIn?.representation : nil) { await tintStandIn() }
        .task(id: peakingLoadID) { await loadPeaking(peakingLoadID, source: peakingSource) }
    }

    private func fittedImage(
        _ image: NSImage, mode: ZoomMode, peakingLayer: NSImage?, isPreview: Bool = false, measuresScale: Bool = true
    ) -> some View {
        let maximumSize = mode == .small ? CGSize(width: 400, height: 600) : nil
        return ZoomableFittedImage(
            item: item,
            mode: mode,
            image: image,
            peakingLayer: peakingLayer,
            measuresPeaking: showsFocusPeaking,
            onPeakingMeasuredLongEdge: { if peakingMeasuredLongEdge != $0 { peakingMeasuredLongEdge = $0 } },
            decoder: rawDecoder,
            measuresScale: measuresScale,
            knownPixels: isPreview ? standIn?.sourcePixels : nil,
            warmsZoomSource: !isPreview,
            maximumSize: maximumSize,
            pinchResetGeneration: fittedPinchResetGeneration,
            onMeasuredScale: onFittedScaleMeasured,
            onDoubleClick: onZoomToActual,
            onMagnify: { position, anchor, factor, size, backingScale in
                magnifyFittedImage(at: position, viewportAnchor: anchor, factor: factor, containerSize: size,
                                   backingScale: backingScale, maximumSize: maximumSize)
            }
        )
    }

    private func tintStandIn() async {
        guard showsClippingWarnings, standIn != nil else {
            if standInTint != nil { standInTint = nil }
            return
        }
        guard let standIn, let representation = standIn.representation,
              standInTint?.representation != representation,
              let source = standIn.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        try? await Task.sleep(nanoseconds: Self.navigationDebounceNanoseconds)
        guard !Task.isCancelled,
              let tinted = await ClippingPreviewPipeline.shared.image(forKey: representation + "|clipping", source: source),
              !Task.isCancelled else { return }
        standInTint = (representation, tinted)
    }

    private func loadPeaking(_ id: PeakingLoadID?, source: NSImage?) async {
        guard let id, let cgImage = source?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            if peaking != nil { peaking = nil }
            return
        }
        let representation = id.standIn
            ?? ImagePipeline.fullCacheKey(for: item, mode: id.key.mode, decoder: id.key.decoder, sizing: id.sizing)
        let key = FocusPeakingPipeline.key(representation: representation, source: cgImage,
                                           measuredLongEdge: id.measuredLongEdge)
        let pipeline = FocusPeakingPipeline.shared
        func publish(_ image: NSImage) {
            peaking = PeakingLayer(image: image, key: id.key, standIn: id.standIn)
        }
        if let cached = pipeline.cachedMask(forKey: key) { return publish(cached) }
        // Another photo's layer is never shown; release it now.
        if let current = peaking, current.key.revision != id.key.revision,
           current.standIn == nil || current.standIn != standIn?.representation { peaking = nil }
        try? await Task.sleep(nanoseconds: Self.navigationDebounceNanoseconds)
        guard !Task.isCancelled,
              let mask = await pipeline.mask(forKey: key, source: cgImage, measuredLongEdge: id.measuredLongEdge),
              !Task.isCancelled else { return }
        publish(mask)
    }

    private var fittedRepresentation: PhotoRepresentation {
        if let standIn, !standIn.hasFile || !item.isSupported {
            return standIn.image != nil ? .preview : standIn.failed ? .unavailable : .loadingPreview
        }
        let mode = displayMode
        let ready: PhotoRepresentation = mode.rendersRAW(for: item) ? .raw : .preview
        let loading: PhotoRepresentation = mode.rendersRAW(for: item) ? .loadingRAW : .loadingPreview
        guard loaded == DecodeKey(revision: item.contentRevision, mode: mode, decoder: rawDecoder), loadedSizing == fitSizing else {
            return imagePipeline.cachedFullImage(for: item, mode: mode, decoder: rawDecoder, sizing: fitSizing) == nil ? loading : ready
        }
        if image != nil { return ready }
        return failedToLoad ? .unavailable : loading
    }

    private func renderingFailure(
        rendersRAW: Bool,
        contentRevision: PhotoContentRevision,
        isActualSize: Bool = false
    ) -> some View {
        ContentUnavailableView {
            Label(rendersRAW ? L10n.text("RAW unavailable") : L10n.text("Can't preview this photo"),
                  systemImage: "exclamationmark.triangle")
        } description: {
            if rendersRAW {
                Text(rawDecoder.failureMessage)
            } else {
                Text(L10n.text("Can’t read \(item.displayName). It may be unavailable or unsupported by this Mac. You can still rate it."))
            }
        } actions: {
            if isActualSize {
                VStack(spacing: 8) {
                    renderingFailureActions(rendersRAW: rendersRAW, contentRevision: contentRevision, isActualSize: true)
                }
            } else {
                renderingFailureActions(rendersRAW: rendersRAW, contentRevision: contentRevision, isActualSize: false)
            }
        }
    }

    @ViewBuilder
    private func renderingFailureActions(
        rendersRAW: Bool,
        contentRevision: PhotoContentRevision,
        isActualSize: Bool
    ) -> some View {
        Button(rendersRAW ? L10n.text("Retry RAW") : L10n.text("Retry Preview")) {
            previewRetryGeneration &+= 1
        }
        if rendersRAW {
            if rawDecoder == .raw9 {
                Button(L10n.text("Use Apple Default")) { rawDecoder = .appleDefault }
            }
            Button(L10n.text("Use Preview")) {
                fallbackRevision = contentRevision
                onPreviewFallback(contentRevision)
                if isActualSize { onZoomToFit() }
            }
        }
        if !isActualSize {
            Button(L10n.text("Show in Finder")) { showInFinder() }
                .disabled(CameraFolder.containing(item.primaryURL) != nil)
        }
    }

    private func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([item.primaryURL])
    }

    private func magnifyFittedImage(
        at position: NormalizedImagePosition,
        viewportAnchor: CGPoint,
        factor: CGFloat,
        containerSize: CGSize,
        backingScale: CGFloat,
        maximumSize: CGSize?
    ) {
        fittedPinchGeneration &+= 1
        let generation = fittedPinchGeneration
        let requestedItem = item
        let revision = item.contentRevision
        let decoder = rawDecoder
        Task { @MainActor in
            // The zoomed view builds the recipe; the hand-off needs only its size.
            let pixelSize = if let known = standIn?.sourcePixels { known } else {
                await HighResolutionImagePipeline.shared.pixelSize(for: requestedItem, decoder: decoder, sourceAccess: mediaReadAccess)
            }
            guard generation == fittedPinchGeneration,
                  rawDecoder == decoder,
                  revision == item.contentRevision,
                  zoomMode != .actual
            else { return }
            guard let pixelSize else {
                fittedPinchResetGeneration &+= 1
                return
            }
            let fittedScale = ActualSizeGeometry.fitZoom(
                sourcePixels: pixelSize,
                backingScale: backingScale,
                viewportSize: containerSize,
                maximumSize: maximumSize
            )
            onZoomFromFit(
                ActualSizeGeometry.clampedZoom(fittedScale * factor),
                position,
                viewportAnchor,
                revision
            )
        }
    }
}

/// Only as large as the photo, so that a double-click beside it does nothing.
private struct ZoomableFittedImage: View {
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
