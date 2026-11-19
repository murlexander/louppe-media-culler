import SwiftUI

/// Each native collection cell observes this shared access token directly;
/// separately hosted collection cells do not inherit parent SwiftUI environments.
struct PhotosThumbnailView: View {
    let reference: PhotosMediaReference
    /// Reports the loaded image's size so tile badges can follow the photo.
    /// Only real sizes are reported: a reload keeps the last known aspect.
    var onImageSize: ((CGSize) -> Void)? = nil
    @ObservedObject private var access: PhotosMediaAccess
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var failure: String?
    @State private var retry: UInt64 = 0
    init(reference: PhotosMediaReference, onImageSize: ((CGSize) -> Void)? = nil) {
        self.reference = reference
        self.onImageSize = onImageSize
        self.access = reference.session.access
    }
    var body: some View {
        GeometryReader { geometry in
            let pixels = min(1_024, max(256, Int(max(geometry.size.width, geometry.size.height) * displayScale)))
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else if let failure {
                    VStack(spacing: 4) {
                        Image(systemName: "icloud.slash").foregroundStyle(.secondary)
                        Button(L10n.text("Retry")) { retry &+= 1 }.controlSize(.mini)
                        SettingsLink { Text(L10n.text("Open Settings…")) }.controlSize(.mini)
                    }
                    .help(failure)
                    .accessibilityLabel(failure)
                } else { ProgressView().controlSize(.small).accessibilityLabel(L10n.text("Loading review image")) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: "\(reference.assetID)|\(pixels)|\(access.generation)|\(retry)") {
                image = nil; failure = nil
                do {
                    let result = try await reference.session.image(assetID: reference.assetID, pixels: pixels)
                    try Task.checkCancellation()
                    image = result.image
                    if result.pixels.width > 0, result.pixels.height > 0 { onImageSize?(result.pixels) }
                } catch is CancellationError {} catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
        .onDisappear { image = nil }
    }
}

/// A PhotoKit preview has no 100% claim. Source-pixel zoom/RAW and video use a
/// leased exact-original file and the existing bounded renderer/player.
struct PhotosGalleryView: View {
    @ObservedObject var store: SessionStore
    let item: PhotoItem
    let reference: PhotosMediaReference
    @Environment(\.displayScale) private var displayScale
#if LOUPPE_TEST_SEAMS
    @Environment(\.photosPreviewOverlayWorkStarted) private var overlayWorkStarted
#endif
    @State private var preview: PhotosReviewImage?
    @State private var imageFraction: Double = 0
    @State private var imageFailure: String?
    @State private var originalFailure: String?
    @State private var original: PhotosOriginalLease?
    @State private var requestedOriginal = false
    @State private var loadingOriginal = false
    @State private var retry: UInt64 = 0
    @State private var originalRetry: UInt64 = 0
    @State private var fraction: Double = 0
    /// X and P drawn from the displayed review preview, never the original.
    @State private var clipping: PreviewLayer?
    @State private var peaking: PreviewLayer?
    @State private var peakingMeasuredLongEdge: CGFloat?
    private var wantsOriginal: Bool { requestedOriginal || store.zoomMode == .actual }
    // The menu gate, so a second selected item turns both off on either path.
    private var showsClippingWarnings: Bool { store.showClippingWarnings && store.canToggleClippingWarnings }
    private var showsFocusPeaking: Bool { store.showFocusPeaking && store.canToggleFocusPeaking }

    /// A layer derived from one decoded review preview.
    private struct PreviewLayer {
        let source: UUID
        let image: NSImage
    }

    private struct PreviewLayerLoadID: Hashable {
        let source: UUID?
        let measuredLongEdge: CGFloat?
    }
    private var showsOriginalPlaceholder: Bool { wantsOriginal && originalFailure == nil }
    /// X and P work only for a preview on screen; original detail and its
    /// placeholder hide it.
    private var visiblePreview: PhotosReviewImage? {
        original == nil && !showsOriginalPlaceholder ? preview : nil
    }

    var body: some View {
        GeometryReader { geometry in
            let pixels = min(PhotosMediaSession.maximumPreviewPixels,
                             Int(max(geometry.size.width, geometry.size.height) * displayScale))
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text(original == nil ? previewLabel : L10n.text("Original file"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if original != nil {
                        Button(L10n.text("Use Review Preview")) { original = nil; requestedOriginal = false; store.zoomToFit() }
                    } else if loadingOriginal {
                        ProgressView(value: fraction).frame(width: 75)
                        Button(L10n.text("Cancel")) { requestedOriginal = false; store.zoomToFit(); originalRetry &+= 1 }
                    } else if originalFailure == nil {
                        Button(item.isVideo ? L10n.text("Load Original Video") : L10n.text("Open Original Detail")) {
                            requestedOriginal = true; originalRetry &+= 1
                        }
                    }
                }
                .padding(.horizontal, 12)
                if let original {
                    originalContent(original.item)
                } else {
                    ZStack {
                        if showsOriginalPlaceholder {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.badge.arrow.down")
                                Text(loadingOriginal ? L10n.text("Loading original detail…") : L10n.text("Original detail unavailable"))
                                    .foregroundStyle(.secondary)
                            }
                        } else if let preview {
                            reviewPreview(preview)
                        } else if imageFailure == nil {
                            VStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                if imageFraction > 0 {
                                    Text(L10n.text("Downloading review image: \(Int(imageFraction * 100))%"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if let imageFailure, preview == nil, !showsOriginalPlaceholder {
                            ContentUnavailableView {
                                Label(L10n.text("Review image unavailable"), systemImage: "icloud.slash")
                            } description: { Text(imageFailure) } actions: {
                                Button(L10n.text("Retry")) { retry &+= 1 }
                                SettingsLink { Text(L10n.text("Open Settings…")) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture(count: 2) { requestedOriginal = true; store.zoomToActual(at: .center) }
                }
                if let originalFailure {
                    StatusBanner(systemImage: "icloud.slash", emphasis: .warning, placement: .inline) {
                        Text(originalFailure)
                    } actions: {
                        Button(L10n.text("Retry Original")) { requestedOriginal = true; originalRetry &+= 1 }
                        SettingsLink { Text(L10n.text("Open Settings…")) }
                    }
                }
            }
            .padding(.vertical, 8)
            .task(id: "\(item.id)|\(pixels)|\(retry)|\(store.photosReviewGeneration)") {
                let revision = item.contentRevision
                preview = nil; imageFailure = nil; imageFraction = 0
                let recorder = PhotosBatchProgressRecorder()
                let sampling = Task { @MainActor in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        if let value = recorder.take() { imageFraction = value.downloadFraction }
                    }
                }
                defer { sampling.cancel() }
                do {
                    let result = try await reference.session.image(assetID: reference.assetID, pixels: pixels) { value in
                        recorder.update(PhotosBatchProgress(completed: 0, total: 1, downloadFraction: value))
                    }
                    try Task.checkCancellation()
                    guard item.contentRevision == revision else { return }
                    preview = result
                } catch is CancellationError {} catch { if !Task.isCancelled { imageFailure = error.localizedDescription } }
            }
            .task(id: PreviewLayerLoadID(source: showsClippingWarnings ? visiblePreview?.id : nil,
                                         measuredLongEdge: nil)) {
                await loadClipping(from: showsClippingWarnings ? visiblePreview : nil)
            }
            .task(id: PreviewLayerLoadID(source: showsFocusPeaking ? visiblePreview?.id : nil,
                                         measuredLongEdge: peakingMeasuredLongEdge)) {
                await loadPeaking(from: showsFocusPeaking ? visiblePreview : nil, measuredLongEdge: peakingMeasuredLongEdge)
            }
            // Consent changes update the session, but only an explicit action
            // retries original detail/playback after a failure.
            .task(id: "\(item.id)|\(wantsOriginal)|\(originalRetry)") {
                originalFailure = nil
                guard wantsOriginal, original == nil else { return }
                loadingOriginal = true; fraction = 0
                let recorder = PhotosBatchProgressRecorder()
                let sampling = Task { @MainActor in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        if let value = recorder.take() { fraction = value.downloadFraction }
                    }
                }
                defer { sampling.cancel(); loadingOriginal = false }
                do {
                    let lease = try await reference.session.original(for: item) { value in
                        recorder.update(PhotosBatchProgress(completed: 0, total: 1, downloadFraction: value))
                    }
                    try Task.checkCancellation()
                    original = lease
                } catch is CancellationError {} catch { if !Task.isCancelled { originalFailure = error.localizedDescription } }
            }
        }
        .onChange(of: item.contentRevision) { _, _ in
            original = nil; preview = nil; imageFailure = nil; originalFailure = nil; requestedOriginal = false
            clipping = nil; peaking = nil; peakingMeasuredLongEdge = nil
        }
        .onDisappear { original = nil }
    }

    /// Gallery's Fit presentation for files: the clipping tint replaces the
    /// pixels and peaking strokes measured at the displayed size lie on top.
    private func reviewPreview(_ preview: PhotosReviewImage) -> some View {
        let source = preview.id, image = preview.image
        let tinted = showsClippingWarnings ? clipping.flatMap { $0.source == source ? $0.image : nil } : nil
        let strokes = showsFocusPeaking ? peaking.flatMap { $0.source == source ? $0.image : nil } : nil
        return Image(nsImage: tinted ?? image).resizable().aspectRatio(contentMode: .fit)
            .overlay {
                if let strokes {
                    Image(nsImage: strokes).resizable()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.onChange(of: showsFocusPeaking ? FocusPeakingProcessor.measuredLongEdge(
                        forDisplayed: max(geometry.size.width, geometry.size.height) * displayScale
                    ) : nil, initial: true) { _, edge in
                        if let edge, edge != peakingMeasuredLongEdge { peakingMeasuredLongEdge = edge }
                    }
                }
            }
            .accessibilityLabel(item.displayName)
    }

    /// Photos previews have no file representation; the key names the one
    /// decoded result, so a new decode of the same size never reuses a layer.
    private func previewRepresentation(_ preview: PhotosReviewImage, _ source: CGImage) -> String {
        "photos-review|\(preview.id.uuidString)|\(source.width)x\(source.height)"
    }

    private func loadClipping(from preview: PhotosReviewImage?) async {
        guard let preview, let source = preview.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            if clipping != nil { clipping = nil }
            return
        }
        let id = preview.id
        try? await Task.sleep(nanoseconds: FullImageView.navigationDebounceNanoseconds)
        guard !Task.isCancelled else { return }
#if LOUPPE_TEST_SEAMS
        overlayWorkStarted?(.clipping)
#endif
        guard let tinted = await ClippingPreviewPipeline.shared.image(
                forKey: previewRepresentation(preview, source) + "|clipping", source: source),
              !Task.isCancelled else { return }
        clipping = PreviewLayer(source: id, image: tinted)
    }

    private func loadPeaking(from preview: PhotosReviewImage?, measuredLongEdge: CGFloat?) async {
        guard let preview, let measuredLongEdge,
              let source = preview.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            if preview == nil, peaking != nil { peaking = nil }
            return
        }
        let id = preview.id
        let pipeline = FocusPeakingPipeline.shared
        let key = FocusPeakingPipeline.key(representation: previewRepresentation(preview, source), source: source,
                                           measuredLongEdge: measuredLongEdge)
        if let cached = pipeline.cachedMask(forKey: key) {
            peaking = PreviewLayer(source: id, image: cached)
            return
        }
        try? await Task.sleep(nanoseconds: FullImageView.navigationDebounceNanoseconds)
        guard !Task.isCancelled else { return }
#if LOUPPE_TEST_SEAMS
        overlayWorkStarted?(.peaking)
#endif
        guard let mask = await pipeline.mask(forKey: key, source: source, measuredLongEdge: measuredLongEdge),
              !Task.isCancelled else { return }
        peaking = PreviewLayer(source: id, image: mask)
    }

    private var previewLabel: String {
        if showsOriginalPlaceholder { return L10n.text("Original detail requested · review preview hidden") }
        if let preview {
            return L10n.text("Unadjusted review preview · \(Int(preview.pixels.width)) × \(Int(preview.pixels.height)) pixels · not original detail")
        }
        return L10n.text("Unadjusted review preview · not original detail")
    }

    @ViewBuilder private func originalContent(_ resolved: PhotoItem) -> some View {
        if resolved.isVideo {
            GalleryVideoPlayerView(item: resolved, playback: store.videoPlayback)
        } else {
            FullImageView(item: resolved, zoomMode: $store.zoomMode,
                showsClippingWarnings: showsClippingWarnings,
                showsFocusPeaking: showsFocusPeaking,
                actualSizeViewport: store.actualSizeViewport, zoomScale: store.photoZoomScale,
                onZoomToActual: { store.zoomToActual(at: $0) }, onZoomToFit: { store.zoomToFit() },
                onZoomScaleChanged: { store.reportPhotoZoomScaleFromGesture($0, ended: $1) },
                onFittedScaleMeasured: { scale, _, mode in
                    store.reportFittedPhotoZoomScale(scale, revision: item.contentRevision, mode: mode)
                },
                onZoomFromFit: { scale, position, anchor, _ in
                    store.setPhotoZoomScale(scale, at: position, viewportAnchor: anchor)
                },
                onRepresentation: { representation, _ in
                    store.reportPhotoRepresentation(representation, revision: item.contentRevision)
                }) { loading in store.fullImageLoads += loading ? 1 : -1 }
        }
    }
}

#if LOUPPE_TEST_SEAMS
enum PhotosPreviewOverlay: Hashable {
    case clipping, peaking
}

private struct PhotosPreviewOverlayWorkStartedKey: EnvironmentKey {
    static let defaultValue: (@MainActor (PhotosPreviewOverlay) -> Void)? = nil
}

extension EnvironmentValues {
    /// Reports when a review preview's X or P work reaches its pipeline.
    var photosPreviewOverlayWorkStarted: (@MainActor (PhotosPreviewOverlay) -> Void)? {
        get { self[PhotosPreviewOverlayWorkStartedKey.self] }
        set { self[PhotosPreviewOverlayWorkStartedKey.self] = newValue }
    }
}
#endif
