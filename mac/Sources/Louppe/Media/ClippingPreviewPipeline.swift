import AppKit

/// Cached clipping-warning counterparts for the existing 4,096-pixel Gallery
/// previews. Source decoding stays coalesced in ImagePipeline; only the pixel
/// transform has its own two-operation lane.
final class ClippingPreviewPipeline: @unchecked Sendable {
    static let shared = ClippingPreviewPipeline()

    private let lane: PixelLayerLane
    private let testingSource: (@Sendable (PhotoItem) async -> CGImage?)?
    private let transform: @Sendable (CGImage) -> CGImage?

    private init() {
        lane = PixelLayerLane(name: "louppe.clipping-preview", width: 2)
        testingSource = nil
        transform = ClippingWarningProcessor.overlay(on:)
    }

    #if LOUPPE_TEST_SEAMS
    init(operationQueue: OperationQueue,
         source: @escaping @Sendable (PhotoItem) async -> CGImage?,
         transform: @escaping @Sendable (CGImage) -> CGImage?) {
        lane = PixelLayerLane(name: "louppe.clipping-preview", width: 2, queue: operationQueue)
        testingSource = source
        self.transform = transform
    }

    func waiterCountForTesting(for item: PhotoItem) -> Int {
        lane.waiterCountForTesting(key: ImagePipeline.fullCacheKey(for: item, mode: .fast))
    }

    func waitForWorkForTesting() async { await lane.waitForWorkForTesting() }
    #endif

    private func sourceImage(for item: PhotoItem, mode: RawDisplayMode,
                             decoder: AppleRawDecoder, sourceAccess: MediaReadAccess?) async -> CGImage? {
        if let testingSource { return await testingSource(item) }
        let source = await ImagePipeline.shared.fullImage(for: item, mode: mode, decoder: decoder, sourceAccess: sourceAccess)
        return source?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    func cachedImage(for item: PhotoItem, mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault) -> NSImage? {
        lane.cached(ImagePipeline.fullCacheKey(for: item, mode: mode, decoder: decoder))
    }

    func image(for item: PhotoItem, mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault, sourceAccess: MediaReadAccess? = nil) async -> NSImage? {
        guard !Task.isCancelled, item.mediaKind == .photo, item.isSupported else { return nil }
        let key = ImagePipeline.fullCacheKey(for: item, mode: mode, decoder: decoder)
        if let cached = lane.cached(key) { return cached }
        guard let cgImage = await sourceImage(for: item, mode: mode, decoder: decoder, sourceAccess: sourceAccess),
              !Task.isCancelled else { return nil }
        return await image(forKey: key, source: cgImage)
    }

    /// The same transform, lane and cache for pixels another source already
    /// decoded, such as a Photos review preview. The key names that source.
    func image(forKey key: String, source: CGImage) async -> NSImage? {
        await lane.layer(forKey: key, source: source, render: transform)
    }
}
