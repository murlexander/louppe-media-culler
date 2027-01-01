import Photos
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
    @State private var failure: PhotosLoadProblem?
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
                    Image(systemName: failure.symbol)
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .quaternarySystemFill))
                        .help(failure.text(isVideo: false))
                        .accessibilityLabel(failure.text(isVideo: false))
                } else { ProgressView().controlSize(.small).accessibilityLabel(L10n.text("Loading photo preview")) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: "\(reference.assetID)|\(pixels)|\(access.generation)") { await load(pixels: pixels) }
        }
        .onDisappear { image = nil }
    }

    /// A tile has no button. It tries again by itself while it is on screen,
    /// soon when Photos was busy and now and then when iCloud can't be reached.
    /// Nothing else gets better by asking again.
    private func load(pixels: Int) async {
        while !Task.isCancelled {
            do {
                let result = try await reference.session.image(assetID: reference.assetID, pixels: pixels)
                try Task.checkCancellation()
                (image, failure) = (result.image, nil)
                if result.pixels.width > 0, result.pixels.height > 0 { onImageSize?(result.pixels) }
                return
            } catch PhotosRepresentationError.busy {
                try? await Task.sleep(for: .milliseconds(500))
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                let allowed = await reference.session.allowsImageDownloads
                let problem = PhotosLoadProblem(error, downloadsAllowed: allowed)
                failure = problem
                // The permission changes `access`, which starts this again.
                guard problem == .offline else { return }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

/// Why an Apple Photos item can't be shown, in words a person can act on.
enum PhotosLoadProblem: Equatable {
    /// Not on this Mac, and Louppe may not download it.
    case inICloud
    case offline
    case tooLarge
    case failed
    /// The system's own sentence. `canRetry` is false once the review is closed.
    case other(String, canRetry: Bool)

    init(_ error: any Error, downloadsAllowed: Bool) {
        switch error {
        case PhotosRepresentationError.cloud, PhotosLibraryError.iCloudDownloadRequired:
            self = downloadsAllowed ? .offline : .inICloud
        case PhotosLibraryError.batchTooLarge: self = .tooLarge
        case PhotosRepresentationError.retired, PhotosLibraryError.staleSelection:
            self = .other(error.localizedDescription, canRetry: false)
        case PhotosLibraryError.permissionDenied: self = .other(error.localizedDescription, canRetry: true)
        default:
            let failure = error as NSError
            if failure.domain == NSURLErrorDomain
                || (failure.domain == PHPhotosErrorDomain && failure.code == PHPhotosError.Code.networkError.rawValue) {
                self = .offline
            } else if failure.domain == NSCocoaErrorDomain || failure.domain == NSPOSIXErrorDomain {
                self = .other(error.localizedDescription, canRetry: true) // Such as a full disk.
            } else { self = .failed }
        }
    }

    var canRetry: Bool {
        switch self {
        case .inICloud, .offline, .failed: true
        case .tooLarge: false
        case .other(_, let canRetry): canRetry
        }
    }
    var symbol: String { self == .inICloud || self == .offline ? "icloud" : "exclamationmark.triangle" }

    func text(isVideo: Bool) -> String {
        switch self {
        case .inICloud: isVideo ? L10n.text("This video is in iCloud.") : L10n.text("This photo is in iCloud.")
        case .offline: L10n.text("Louppe can’t reach iCloud. Check your internet connection.")
        case .tooLarge: L10n.text("This file is too large to open here. The limit is 5 GB.")
        case .failed: isVideo ? L10n.text("This video couldn’t be loaded.") : L10n.text("This photo couldn’t be loaded.")
        case .other(let text, _): text
        }
    }
}

/// An Apple Photos item in Gallery, which looks and zooms like a file. The
/// picture from Photos stands in while the full file loads: for a photo when
/// it is zoomed, for a video when it is played. The file stays until the
/// person moves on. Louppe never claims the stand-in is 100% detail.
struct PhotosGalleryView: View {
    @ObservedObject var store: SessionStore
    let item: PhotoItem
    let reference: PhotosMediaReference
    @Environment(\.displayScale) private var displayScale

    /// State of one photo, never shown for the next one.
    private struct Held<Value> {
        let revision: PhotoContentRevision
        let value: Value
    }
    private struct Picture {
        let image: PhotosReviewImage
        /// The size it was asked for. Zero for a tile's picture standing in.
        let requested: Int
    }
    @State private var heldPicture: Held<Picture>?
    @State private var heldPixels: Held<CGSize>?
    @State private var heldPictureProblem: Held<PhotosLoadProblem>?
    @State private var heldFile: Held<PhotosOriginalLease>?
    @State private var heldFileProblem: Held<PhotosLoadProblem>?
    /// A download slow enough to show. Loading itself shows in the toolbar.
    @State private var progress: Held<Double>?
    @State private var pictureRetry: UInt64 = 0
    @State private var fileRetry: UInt64 = 0
    @State private var playsOnceAllowed = false

    private struct PictureLoadID: Hashable {
        let revision: PhotoContentRevision
        let pixels: Int
        let retry, access: UInt64
    }
    private struct FileLoadID: Hashable {
        let revision: PhotoContentRevision
        let isWanted: Bool
        /// Taking the permission back stops a download that runs.
        let retry, access: UInt64
    }

    private func current<Value>(_ held: Held<Value>?) -> Value? {
        held?.revision == item.contentRevision ? held?.value : nil
    }
    private var picture: Picture? { current(heldPicture) }
    private var file: PhotosOriginalLease? { current(heldFile) }
    private var wantsFile: Bool {
        item.isVideo ? store.photosVideoToPlay == item.contentRevision : store.zoomMode == .actual
    }
    private var problem: PhotosLoadProblem? {
        // At Fit the picture is enough, whatever happened to a photo's file.
        if item.isVideo || wantsFile, let problem = current(heldFileProblem) { return problem }
        return file == nil ? current(heldPictureProblem) : nil
    }

    var body: some View {
        GeometryReader { geometry in
            let pixels = PhotosMediaSession.requestedPixels(Int(max(geometry.size.width, geometry.size.height) * displayScale))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { if picture == nil, let problem { missingPicture(problem) } }
                .overlay(alignment: .bottom) { notices }
                .task(id: PictureLoadID(revision: item.contentRevision, pixels: pixels, retry: pictureRetry,
                                        access: store.photosReviewGeneration)) { await loadPicture(pixels: pixels) }
                .task(id: FileLoadID(revision: item.contentRevision, isWanted: wantsFile, retry: fileRetry,
                                     access: store.photosReviewGeneration)) { await loadFile() }
        }
        .onChange(of: item.contentRevision) { _, _ in releaseFile() }
        .onChange(of: store.photosReviewGeneration) { _, _ in
            guard current(heldFileProblem) == .inICloud, store.photosDownloadsFromICloud else { return }
            heldFileProblem = nil // A zoomed photo's file now loads by itself.
            if playsOnceAllowed { store.photosVideoToPlay = item.contentRevision }
            playsOnceAllowed = false
        }
        .onDisappear { releaseFile() }
    }

    @ViewBuilder private var content: some View {
        if item.isVideo {
            if let file {
                GalleryVideoPlayerView(item: file.item, playback: store.videoPlayback, poster: picture?.image.image)
            } else {
                videoStill
            }
        } else {
            FullImageView(item: file?.item ?? item, zoomMode: $store.zoomMode,
                showsClippingWarnings: store.showClippingWarnings && store.canToggleClippingWarnings,
                showsFocusPeaking: store.showFocusPeaking && store.canToggleFocusPeaking,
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
                },
                onLoading: { loading in store.fullImageLoads += loading ? 1 : -1 },
                standIn: standIn,
                onStandInFileFailure: { failed in
                    if failed {
                        if current(heldFileProblem) != .failed { heldFileProblem = Held(revision: item.contentRevision, value: .failed) }
                    } else if current(heldFileProblem) != nil { heldFileProblem = nil }
                })
        }
    }

    private var standIn: PhotoStandIn {
        let image = picture?.image
        let pixels = image?.image.cgImage(forProposedRect: nil, context: nil, hints: nil).map { CGSize(width: $0.width, height: $0.height) }
        return PhotoStandIn(
            image: image?.image,
            // A new decode of the same size never reuses an earlier one's marks.
            representation: picture.flatMap { $0.requested > 0 ? "photos|\($0.image.id.uuidString)" : nil },
            sourcePixels: current(heldPixels).map { Self.sourcePixels($0, like: pixels) },
            hasFile: file != nil,
            failed: current(heldPictureProblem) != nil)
    }

    /// Photos' size in the picture's shape: some records store it unrotated,
    /// and a crop that Photos can't undo for Louppe would stretch the picture.
    static func sourcePixels(_ size: CGSize, like picture: CGSize?) -> CGSize {
        guard let picture, picture.width > 0, picture.height > 0, size.width > 0, size.height > 0 else { return size }
        let scale = max(picture.width, picture.height) / max(size.width, size.height)
        func fits(_ size: CGSize) -> Bool {
            abs(size.width * scale - picture.width) <= max(1.5, picture.width * 0.02)
                && abs(size.height * scale - picture.height) <= max(1.5, picture.height * 0.02)
        }
        if fits(size) { return size }
        let turned = CGSize(width: size.height, height: size.width)
        if fits(turned) { return turned }
        return CGSize(width: (picture.width / scale).rounded(), height: (picture.height / scale).rounded())
    }

    // MARK: - Video

    private var videoStill: some View {
        ZStack {
            if let image = picture?.image.image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).accessibilityLabel(item.displayName)
            }
            if picture != nil || problem == nil {
                PhotosPlayButton(isLoading: wantsFile, progress: current(progress)) { _ = store.toggleCurrentPlayableMedia() }
            }
        }
    }

    // MARK: - Problems and progress

    private func missingPicture(_ problem: PhotosLoadProblem) -> some View {
        ContentUnavailableView {
            Label(problem.text(isVideo: item.isVideo), systemImage: problem.symbol)
        } actions: {
            if problem.canRetry { remedy(problem) }
        }
    }

    /// Above the zoom control, which floats over the same edge.
    private var notices: some View {
        Group {
            if let problem {
                if picture == nil {
                    EmptyView() // `missingPicture` says it.
                } else if problem == .inICloud {
                    PhotosDownloadButton(isVideo: item.isVideo) { solve(problem) }
                } else {
                    PhotosNotice(problem: problem, isVideo: item.isVideo) { remedy(problem) }
                }
            } else if !item.isVideo, let progress = current(progress) {
                PhotosDownloadProgress(fraction: progress)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, PhotoZoomControl.bottomMargin + (item.isVideo ? 0 : PhotoZoomControl.height + 8))
    }

    private func remedy(_ problem: PhotosLoadProblem) -> some View {
        Button(problem == .inICloud ? L10n.text("Download from iCloud") : L10n.text("Try Again")) { solve(problem) }
    }

    private func solve(_ problem: PhotosLoadProblem) {
        let isForFile = current(heldFileProblem) == problem && (item.isVideo || wantsFile)
        if problem == .inICloud {
            // What failed loads again once the open review has the permission.
            playsOnceAllowed = item.isVideo && isForFile
            store.allowPhotosDownloads()
        } else if !isForFile {
            pictureRetry &+= 1
        } else if item.isVideo {
            store.photosVideoToPlay = item.contentRevision
        } else {
            heldFile = nil // It may be a file that can't be read.
            heldFileProblem = nil
            fileRetry &+= 1
        }
    }

    // MARK: - Loading

    private func loadPicture(pixels: Int) async {
        let revision = item.contentRevision, session = reference.session, assetID = reference.assetID
        if let picture, picture.requested >= pixels, !(picture.image.isFallback && store.photosDownloadsFromICloud) { return }
        heldPictureProblem = nil
        store.fullImageLoads += 1
        defer { store.fullImageLoads -= 1 }
        if picture == nil {
            heldPixels = nil
            if let near = await session.cachedImage(assetID: assetID), !Task.isCancelled {
                heldPicture = Held(revision: revision, value: Picture(image: near, requested: 0))
            }
            let size = await session.pixelSize(assetID: assetID)
            guard !Task.isCancelled else { return }
            heldPixels = size.map { Held(revision: revision, value: $0) }
        }
        while !Task.isCancelled {
            do {
                let image = try await reportingProgress { try await session.image(assetID: assetID, pixels: pixels, progress: $0) }
                try Task.checkCancellation()
                heldPicture = Held(revision: revision, value: Picture(image: image, requested: pixels))
                // A soft stand-in must not pass for a blurry photo.
                heldPictureProblem = image.isFallback
                    ? Held(revision: revision, value: store.photosDownloadsFromICloud ? .offline : .inICloud) : nil
                return
            } catch PhotosRepresentationError.busy {
                try? await Task.sleep(for: .milliseconds(500))
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                heldPictureProblem = Held(revision: revision, value: PhotosLoadProblem(error, downloadsAllowed: store.photosDownloadsFromICloud))
                return
            }
        }
    }

    /// Leaving the photo, zooming out or pressing Play again cancels this.
    private func loadFile() async {
        guard wantsFile, file == nil else { return }
        let item = item, revision = item.contentRevision
        heldFileProblem = nil
        // Photos passed at key-repeat speed ask for nothing.
        try? await Task.sleep(nanoseconds: FullImageView.navigationDebounceNanoseconds)
        guard !Task.isCancelled else { return }
        store.fullImageLoads += 1
        defer { store.fullImageLoads -= 1 }
        while !Task.isCancelled {
            do {
                let lease = try await reportingProgress { try await reference.session.original(for: item, progress: $0) }
                try Task.checkCancellation()
                heldFile = Held(revision: revision, value: lease)
                if item.isVideo {
                    store.photosVideoFile = lease.item
                    store.photosVideoToPlay = nil
                    if lease.item.isPlayableMedia { store.videoPlayback.toggle(lease.item) }
                }
                return
            } catch PhotosRepresentationError.busy {
                try? await Task.sleep(for: .milliseconds(500))
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                heldFileProblem = Held(revision: revision, value: PhotosLoadProblem(error, downloadsAllowed: store.photosDownloadsFromICloud))
                if item.isVideo { store.photosVideoToPlay = nil }
                return
            }
        }
    }

    private func releaseFile() {
        if let file = heldFile?.value.item, store.videoPlayback.represents(file) { store.videoPlayback.stop() }
        if store.photosVideoFile != nil { store.photosVideoFile = nil }
        if store.photosVideoToPlay != nil { store.photosVideoToPlay = nil }
        heldFile = nil
        heldFileProblem = nil
        playsOnceAllowed = false
    }

    private func reportingProgress<Value: Sendable>(
        _ load: (@escaping @Sendable (Double) -> Void) async throws -> Value
    ) async throws -> Value {
        let revision = item.contentRevision, recorder = PhotosBatchProgressRecorder()
        let sampling = Task { @MainActor in
            // A quick load shows only the toolbar's spinner.
            try? await Task.sleep(for: .milliseconds(600))
            while !Task.isCancelled {
                if let value = recorder.take()?.downloadFraction, value > 0, value < 1 {
                    progress = Held(revision: revision, value: value)
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { sampling.cancel(); progress = nil }
        return try await load { recorder.update(PhotosBatchProgress(completed: 0, total: 1, downloadFraction: $0)) }
    }
}

/// Play over a video's still. While the video loads it stops the download.
private struct PhotosPlayButton: View {
    let isLoading: Bool
    let progress: Double?
    let action: () -> Void

    var body: some View {
        let title = isLoading ? L10n.text("Cancel") : L10n.text("Play \(L10n.label(MediaKind.video.singularLabel))")
        let symbol = ZStack {
            if isLoading, progress == nil {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: isLoading ? "xmark" : "play.fill").font(.title2)
            }
        }.frame(width: 36, height: 36)
        Group {
            if #available(macOS 26.0, *) {
                Button(action: action) { symbol }.buttonStyle(.glass)
            } else {
                Button(action: action) { symbol.foregroundStyle(.white) }.buttonStyle(.borderedProminent)
            }
        }
        .tint(Color(nsColor: .darkGray))
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .overlay {
            if isLoading, let progress {
                Circle().trim(from: 0, to: progress)
                    .stroke(Color.louppeAccent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .allowsHitTesting(false)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(progress.map { "\(Int($0 * 100))%" } ?? "")
    }
}

/// All a photo or video in iCloud needs while downloads are off.
private struct PhotosDownloadButton: View {
    let isVideo: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let explanation = PhotosLoadProblem.inICloud.text(isVideo: isVideo) + " " + PhotosDownloadsDescription.text
        Button(action: action) {
            Label(L10n.text("Download from iCloud"), systemImage: "icloud.and.arrow.down")
                .font(.callout)
                .padding(.horizontal, 12)
                .frame(height: PhotoZoomControl.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: reduceTransparency, contrast: contrast))
        .help(explanation)
        .accessibilityHint(explanation)
    }
}

/// One short line and the button that solves it, readable over any photo.
private struct PhotosNotice<Remedy: View>: View {
    let problem: PhotosLoadProblem
    let isVideo: Bool
    @ViewBuilder let remedy: () -> Remedy
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label.lineLimit(1).fixedSize()
                if problem.canRetry { remedy().fixedSize() }
            }
            VStack(spacing: 8) {
                label.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if problem.canRetry { remedy() }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 12), reduceTransparency: reduceTransparency,
                                         contrast: contrast, role: .message))
        .frame(maxWidth: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photosNotice")
    }

    private var label: some View {
        Label(problem.text(isVideo: isVideo), systemImage: problem.symbol).font(.callout)
    }
}

/// Small, and out of the photo's way.
private struct PhotosDownloadProgress: View {
    let fraction: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).accessibilityHidden(true)
            ProgressView(value: fraction).controlSize(.small).frame(width: 90)
                .accessibilityLabel(L10n.text("Downloading from iCloud"))
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: reduceTransparency, contrast: contrast, role: .panel))
        .help(L10n.text("Downloading from iCloud"))
    }
}
