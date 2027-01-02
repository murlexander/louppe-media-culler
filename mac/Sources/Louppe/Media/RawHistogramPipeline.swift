import CoreImage
import Foundation
import os

/// Luminance measurement for a bounded, linear-response Core Image RAW
/// decode. The decode intentionally differs from ImagePipeline's fast
/// embedded-preview path and never produces a source-resolution bitmap.
enum RawHistogramProcessor {
    static let shadowLuminanceUpperBound: Float = 0.002
    static let highlightLuminanceLowerBound: Float = 0.995

    private static let outputColorSpace = CGColorSpace(
        name: CGColorSpace.extendedLinearSRGB
    )
    private static let context: CIContext? = {
        guard let outputColorSpace else { return nil }
        return CIContext(options: [
            .useSoftwareRenderer: true,
            .workingColorSpace: outputColorSpace,
            .workingFormat: CIFormat.RGBAh,
            .highQualityDownsample: false,
        ])
    }()

    static func analyze(
        rgba pixels: [Float],
        width: Int,
        height: Int
    ) -> HistogramAnalysis? {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }

        var bins = Array(repeating: 0, count: 256)
        var sampleCount = 0
        var shadowCount = 0
        var highlightCount = 0

        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = pixels[offset]
            let green = pixels[offset + 1]
            let blue = pixels[offset + 2]
            let alpha = pixels[offset + 3]
            guard alpha > 0,
                  red.isFinite, green.isFinite, blue.isFinite
            else { continue }

            // Core Image's default working space is linear-light. Rendering
            // to extended-linear sRGB keeps values outside 0...1 available;
            // only the chart bin is clamped, while clipping counts use the
            // actual decoded value.
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            let chartValue = min(max(luminance, 0), 1)
            let bin = min(Int(chartValue * 255), 255)
            bins[bin] += 1
            sampleCount += 1
            if luminance <= shadowLuminanceUpperBound {
                shadowCount += 1
            }
            if luminance >= highlightLuminanceLowerBound {
                highlightCount += 1
            }
        }

        guard sampleCount > 0 else { return nil }
        return HistogramAnalysis(
            bins: bins,
            sampleCount: sampleCount,
            shadowCount: shadowCount,
            highlightCount: highlightCount,
            width: width, height: height
        )
    }

    static func analyze(url: URL) -> HistogramAnalysis? {
        guard let outputColorSpace, let context,
              let filter = RawImageRendering.filter(url: url)
        else { return nil }

        let nativeSize = filter.nativeSize
        let nativeMaximum = max(nativeSize.width, nativeSize.height)
        guard nativeMaximum.isFinite, nativeMaximum > 0 else { return nil }

        filter.isDraftModeEnabled = false
        filter.scaleFactor = Float(min(
            1,
            RawHistogramPipeline.analysisPixelSize / nativeMaximum
        ))
        // Disable the presentation-oriented tone curves. The result is still
        // a demosaiced, white-balanced Core Image RAW decode—not a proprietary
        // per-photosite camera histogram—but is substantially closer to the
        // RAW data than the embedded rendered preview.
        filter.boostAmount = 0
        if filter.isLocalToneMapSupported {
            filter.localToneMapAmount = 0
        }
        if #available(macOS 26.0, *),
           filter.isHighlightRecoverySupported {
            filter.isHighlightRecoveryEnabled = false
        }
        filter.extendedDynamicRangeAmount = 1
        filter.isGamutMappingEnabled = false

        guard var image = filter.outputImage else { return nil }
        var extent = image.extent.integral
        guard extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0
        else { return nil }

        // Some decoders round their native scale. Apply one final lazy scale
        // if needed so the render allocation remains strictly bounded.
        let maximum = max(extent.width, extent.height)
        if maximum > RawHistogramPipeline.analysisPixelSize {
            let scale = RawHistogramPipeline.analysisPixelSize / maximum
            image = image.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale),
                highQualityDownsample: false
            )
            extent = image.extent.integral
        }

        let width = Int(ceil(extent.width))
        let height = Int(ceil(extent.height))
        guard width > 0, height > 0,
              width <= Int(RawHistogramPipeline.analysisPixelSize) + 1,
              height <= Int(RawHistogramPipeline.analysisPixelSize) + 1
        else { return nil }

        var pixels = Array(repeating: Float(0), count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            context.render(
                image,
                toBitmap: baseAddress,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(
                    x: extent.minX,
                    y: extent.minY,
                    width: CGFloat(width),
                    height: CGFloat(height)
                ),
                format: .RGBAf,
                colorSpace: outputColorSpace
            )
        }
        return analyze(rgba: pixels, width: width, height: height)
    }
}

/// Delayed, cancellable RAW-only analysis. One utility operation can run at a
/// time, duplicate requests share it, and only small content-revision-keyed
/// histogram values survive in the LRU cache.
final class RawHistogramPipeline: @unchecked Sendable {
    typealias RequestPurpose = HistogramRequestPurpose

    typealias Decoder = @Sendable (URL) -> HistogramAnalysis?

    static let shared = RawHistogramPipeline()
    static let analysisPixelSize: CGFloat = 1024
    static let analysisDelayNanoseconds: UInt64 = 700_000_000
    static let resultCacheLimit = 128
    /// Result-key version, also part of the persisted cue-evidence context.
    static let analysisVersion = "raw-histogram-v1-appleDefault-linear-1024"

    private let delayNanoseconds: UInt64
    private let decoder: Decoder
    private let lane: HistogramRequestLane

    init(
        delayNanoseconds: UInt64 = analysisDelayNanoseconds,
        resultCacheLimit: Int = resultCacheLimit,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        decoder: @escaping Decoder = { url in
            RawHistogramProcessor.analyze(url: url)
        }
    ) {
        self.delayNanoseconds = delayNanoseconds
        self.decoder = decoder
        lane = HistogramRequestLane(name: "louppe.histogram.raw", width: 1, cacheLimit: max(resultCacheLimit, 1),
                                    foregroundWork: foregroundWork)
    }

    static func supportsAnalysis(for item: PhotoItem) -> Bool {
        item.mediaKind == .photo && item.isSupported && item.isRaw
    }

    func cachedAnalysis(for item: PhotoItem) -> HistogramAnalysis? {
        guard Self.supportsAnalysis(for: item) else { return nil }
        return lane.cached(Self.cacheKey(for: item))
    }

    func analysis(for item: PhotoItem, purpose: RequestPurpose = .info, sourceAccess: MediaReadAccess? = nil) async -> HistogramAnalysis? {
        guard Self.supportsAnalysis(for: item), !Task.isCancelled else {
            return nil
        }
        if let cached = cachedAnalysis(for: item) { return cached }

        // Info defers expensive sensor decoding while the user navigates.
        // Bounded background quality batches already own their scheduling.
        if purpose == .info {
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        if let cached = cachedAnalysis(for: item) { return cached }

        let revision = MediaSourceRevision(item)
        return await lane.analysis(forKey: Self.cacheKey(for: item), purpose: purpose, sourceAccess: sourceAccess) { [decoder] in
            revision.read { decoder(revision.url) }
        }
    }

    private static func cacheKey(for item: PhotoItem) -> String {
        ImagePipeline.cacheKey(for: item) + "|" + analysisVersion
    }

    #if LOUPPE_TEST_SEAMS
    func waiterCountForTesting(for item: PhotoItem) -> Int {
        lane.waiterCountForTesting(key: Self.cacheKey(for: item))
    }
    #endif
}
