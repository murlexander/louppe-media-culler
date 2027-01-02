import Foundation
import AppKit
import CoreImage
import os

/// Bounded, coalesced histogram work. At most two 1,024-pixel analysis
/// previews are decoded at once; the cache retains tiny value results, never
/// decoded bitmaps. Whole-image formats measure the Fit preview instead, so
/// Info does not decode a photo that Gallery is already decoding.
final class HistogramPipeline: @unchecked Sendable {
    typealias RequestPurpose = HistogramRequestPurpose
    typealias Decoder = @Sendable (URL) -> HistogramAnalysis?

    static let shared = HistogramPipeline()
    static let analysisPixelSize: CGFloat = 1024
    /// Results are numbers, never pixels.
    static let resultCacheLimit = 256
    /// Result-key versions, also part of the persisted cue-evidence context.
    static let analysisVersion = "histogram-v1-srgb-1024"
    static let wholeImageAnalysisVersion = "histogram-v2-fit-srgb-1024"
    static let approximateAnalysisVersion = "histogram-approx-v1-thumbnail-320"

    /// Gallery's exact cue measurement of a whole-image photo. `noFit`:
    /// Gallery has no Fit preview cached or decoding to share yet.
    enum SharedFitResult: Sendable {
        case measured(HistogramAnalysis), failed, noFit
    }

    private let imagePipeline: ImagePipeline
    private let decoder: Decoder
    private let lane: HistogramRequestLane
    #if LOUPPE_TEST_SEAMS
    private let sourceDecodes = OSAllocatedUnfairLock(initialState: 0)
    #endif

    /// Isolated workers/queues make resource and cancellation contracts testable;
    /// production uses the shared instance with the same two-operation ceiling.
    init(
        decoder: @escaping Decoder = { url in
            ImagePipeline.decodeImage(url: url, maxPixel: HistogramPipeline.analysisPixelSize)
                .flatMap(ClippingWarningProcessor.analyze)
        },
        operationQueue: OperationQueue = OperationQueue(),
        foregroundWork: ForegroundWorkCoordinator = .shared,
        imagePipeline: ImagePipeline = .shared
    ) {
        self.imagePipeline = imagePipeline
        self.decoder = decoder
        lane = HistogramRequestLane(name: "louppe.histogram", width: 2, cacheLimit: Self.resultCacheLimit,
                                    foregroundWork: foregroundWork, queue: operationQueue)
    }

    func analysis(for item: PhotoItem, purpose: RequestPurpose = .info, sourceAccess: MediaReadAccess? = nil) async -> HistogramAnalysis? {
        await analysis(for: item, purpose: purpose, sourceAccess: sourceAccess, sharedFit: nil)
    }

    /// Measures the Fit preview Gallery has cached or is decoding and never
    /// decodes the photo itself, whichever of the two asked first. After
    /// `noFit` the caller asks again once Gallery has published. Same result
    /// key as `analysis`, so Info and the cue share one measurement.
    func sharedFitAnalysis(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> SharedFitResult {
        guard ImagePipeline.decodesWholeImage(item), item.isSupported else { return .failed }
        let key = Self.cacheKey(for: item)
        if let cached = lane.cached(key) { return .measured(cached) }
        guard let fit = await imagePipeline.fullImageIfCachedOrInFlight(for: item, sourceAccess: sourceAccess)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            // Info may have measured the photo meanwhile.
            return lane.cached(key).map(SharedFitResult.measured) ?? .noFit
        }
        return await analysis(for: item, purpose: .backgroundQuality, sourceAccess: sourceAccess, sharedFit: fit)
            .map(SharedFitResult.measured) ?? .failed
    }

    /// `sharedFit`: Fit pixels the caller already holds; the worker measures
    /// them and starts no decode.
    private func analysis(for item: PhotoItem, purpose: RequestPurpose, sourceAccess: MediaReadAccess?,
                          sharedFit: CGImage?) async -> HistogramAnalysis? {
        guard item.mediaKind == .photo, item.isSupported else { return nil }
        let key = Self.cacheKey(for: item)
        let measuresFit = ImagePipeline.decodesWholeImage(item)
        if measuresFit, sharedFit == nil {
            // Let a Fit that is already decoding finish; the worker then
            // finds it cached. Joining starts none, so Info in Grid decodes.
            if lane.cached(key) == nil {
                _ = await imagePipeline.fullImageIfCachedOrInFlight(for: item, sourceAccess: sourceAccess)
            }
        }
        let revision = MediaSourceRevision(item)
        return await lane.analysis(forKey: key, purpose: purpose, sourceAccess: sourceAccess) { [self] in
            measuresFit
                ? fitAnalysis(for: item, revision: revision, sharedFit: sharedFit)
                : decodedAnalysis(revision, decoder)
        }
    }

    private static func cacheKey(for item: PhotoItem) -> String {
        ImagePipeline.cacheKey(for: item)
            + "|" + (ImagePipeline.decodesWholeImage(item) ? wholeImageAnalysisVersion : analysisVersion)
    }

    /// The cached Fit preview, else the same bounded decode on this lane,
    /// uncached. Both pass through `analysisPreview`, so Info and the
    /// background walk count identical samples whichever one ran.
    private func fitAnalysis(for item: PhotoItem, revision: MediaSourceRevision, sharedFit: CGImage?) -> HistogramAnalysis? {
        // Cached pixels were revision-checked by the decode that produced them.
        if let fit = sharedFit
            ?? imagePipeline.cachedFullImage(for: item)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return Self.analysisPreview(ofFit: fit).flatMap(ClippingWarningProcessor.analyze)
        }
        return decodedAnalysis(revision) { url in
            ImagePipeline.decodeFitImage(url: url, sizing: .bounded)
                .flatMap(Self.analysisPreview(ofFit:))
                .flatMap(ClippingWarningProcessor.analyze)
        }
    }

    private func decodedAnalysis(_ revision: MediaSourceRevision, _ decode: (URL) -> HistogramAnalysis?) -> HistogramAnalysis? {
        #if LOUPPE_TEST_SEAMS
        sourceDecodes.withLock { $0 += 1 }
        #endif
        return revision.read { decode(revision.url) }
    }

    /// The one 4,096 → 1,024 reduction for histograms measured from a Fit
    /// preview, on the GPU: the same step on the CPU costs more than a second
    /// small decode. A preview within the analysis size is measured as it is.
    static func analysisPreview(ofFit image: CGImage) -> CGImage? {
        let longEdge = CGFloat(max(image.width, image.height))
        guard longEdge > analysisPixelSize else { return image }
        let scale = analysisPixelSize / longEdge
        let size = CGRect(x: 0, y: 0, width: max(1, (CGFloat(image.width) * scale).rounded()),
                          height: max(1, (CGFloat(image.height) * scale).rounded()))
        let small = CIImage(cgImage: image).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
        return previewContext.createCGImage(small, from: size, format: .RGBA8, colorSpace: srgb)
    }

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// Scales the coded values, as Core Graphics does.
    private static let previewContext = CIContext(options: [.workingColorSpace: srgb, .cacheIntermediates: false])

    /// Clipping counts from the photo's 320 px thumbnail. The thumbnail pipeline
    /// reads it from its caches, or builds it in the background and keeps it on
    /// disk, so the photo's tile decodes nothing later.
    func approximateAnalysis(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> HistogramAnalysis? {
        guard item.mediaKind == .photo, item.isSupported else { return nil }
        let thumbnail = await imagePipeline.thumbnail(for: item, sourceAccess: sourceAccess, background: true)
        guard !Task.isCancelled else { return nil }
        return thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(ClippingWarningProcessor.analyze)
    }

    #if LOUPPE_TEST_SEAMS
    func waiterCountForTesting(for item: PhotoItem) -> Int {
        lane.waiterCountForTesting(key: Self.cacheKey(for: item))
    }

    /// Source decodes this pipeline started for its own analysis previews.
    var sourceDecodesForTesting: Int { sourceDecodes.withLock { $0 } }
    #endif
}
