import Foundation

/// The decodes that run ahead of navigation. `SessionStore` chooses the photos;
/// this keeps the running work and hands it from one window to the next.
@MainActor
final class NeighbourPrefetch {
    struct Settings: Equatable {
        var mode = RawDisplayMode.load()
        var decoder = AppleRawDecoder.load()
    }

    struct Window {
        let current: PhotoItem?
        /// In decoding order.
        let neighbours: [PhotoItem]
        /// Nil unless 100% is on screen.
        let actualSizeNeighbours: [PhotoItem]?
        let sourceAccess: MediaReadAccess?
    }

    private(set) var settings = Settings()
    private var debounce: DispatchWorkItem?
    private var fullImages: Task<Void, Never>?
    private var actualSizeSources: Task<Void, Never>?
    private var standIns: Task<Void, Never>?
    private var handedOverFullImages: Task<Void, Never>?
    private var handedOverSources: Task<Void, Never>?
    /// The new photo's Fit decode, asked for at the press. Its view joins it.
    private var stepRequest: (revision: PhotoContentRevision, task: Task<Void, Never>)?

    /// Direction of travel first; 0 is a jump. Pipelines decode in this order.
    static func offsets(direction: Int) -> [Int] {
        direction == 0 ? [1, -1, 2, 3] : [1, 2, 3, -1].map { $0 * direction }
    }

    /// 100% prepares the photo three away last. It is also the first to make room.
    static func actualSizeOffsets(direction: Int) -> [Int] {
        direction == 0 ? offsets(direction: 0) : [1, 2, -1, 3].map { $0 * direction }
    }

    /// True if they changed, so the neighbours have to be decoded again.
    func reloadSettings() -> Bool {
        let previous = settings
        settings = Settings()
        return settings != previous
    }

    func cancel() {
        ImagePipeline.shared.cancelWholeImageThumbnailYield()
        handOver(to: nil)
        retireWindow()
    }

    /// Navigation hands the old window over instead of cancelling it: it may be the
    /// only waiter of the new current photo's running decode, which would then be
    /// thrown away and repeated. The next window joins that decode, then retires
    /// the old one.
    func handOver(to current: @autoclosure () -> PhotoContentRevision?) {
        debounce?.cancel()
        debounce = nil
        // A filter or zoom change keeps the request while its photo stays.
        if let request = stepRequest, request.revision != current() {
            request.task.cancel()
            stepRequest = nil
        }
        guard fullImages != nil || actualSizeSources != nil else { return }
        retireHandedOver()
        handedOverFullImages = fullImages
        handedOverSources = actualSizeSources
        fullImages = nil
        actualSizeSources = nil
    }

    /// For a current photo without neighbours to prepare.
    func retireWindow() {
        retireHandedOver()
        prepareStandIns([], sourceAccess: nil)
    }

    private func retireHandedOver() {
        handedOverFullImages?.cancel()
        handedOverSources?.cancel()
        handedOverFullImages = nil
        handedOverSources = nil
    }

    func preheat(_ session: PhotosMediaSession, assetIDs: [String]) {
        retireHandedOver()
        fullImages = Task { await session.preheat(assetIDs: assetIDs) }
    }

    func start(_ window: Window, requestsCurrent: Bool, inQuickSteps: Bool) {
        settings = Settings()
        let settings = settings, current = window.current, neighbours = window.neighbours
        // Before any pause: key repeat never leaves one. 100% shows no stand-in.
        prepareStandIns(window.actualSizeNeighbours == nil ? [current].compactMap { $0 } + neighbours.prefix(2) : [],
                        sourceAccess: window.sourceAccess)
        if requestsCurrent, window.actualSizeNeighbours == nil, let current {
            requestStep(to: current, sourceAccess: window.sourceAccess)
        }
        guard !neighbours.isEmpty else { return retireHandedOver() }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            debounce = nil
            // The new window cancels the old one once it has joined the current
            // photo's decode. 100% joins its own recipe at once.
            let replaced = handedOverFullImages
            handedOverFullImages = nil
            retireHandedOver()
            fullImages = ImagePipeline.shared.prefetchFullImages(
                items: neighbours, after: current, mode: settings.mode, decoder: settings.decoder,
                sourceAccess: window.sourceAccess, replacing: replaced, inQuickSteps: inQuickSteps)
            if let photos = window.actualSizeNeighbours, !photos.isEmpty {
                actualSizeSources = HighResolutionImagePipeline.shared.prefetchSources(
                    items: photos, around: current, decoder: settings.decoder, sourceAccess: window.sourceAccess)
            }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func prepareStandIns(_ photos: [PhotoItem], sourceAccess: MediaReadAccess?) {
        standIns?.cancel()
        standIns = ImagePipeline.shared.prefetchHeaderPreviews(
            for: photos, mode: settings.mode, decoder: settings.decoder, sourceAccess: sourceAccess)
    }

    /// The decode the photo's view asks for after its redraw: same size, RAW mode,
    /// decoder and priority. Key repeat and 100% leave it to the view.
    private func requestStep(to photo: PhotoItem, sourceAccess: MediaReadAccess?) {
        let settings = settings
        guard photo.mediaKind == .photo, photo.isSupported,
              ImagePipeline.shared.cachedFullImage(for: photo, mode: settings.mode, decoder: settings.decoder) == nil else { return }
        stepRequest = (photo.contentRevision, Task.detached(priority: .userInitiated) {
            _ = await ImagePipeline.shared.fullImage(for: photo, mode: settings.mode, decoder: settings.decoder, sourceAccess: sourceAccess)
        })
    }
}
