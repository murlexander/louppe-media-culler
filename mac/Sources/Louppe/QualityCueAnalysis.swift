import Foundation

/// Small evidence index: the session holds one value per photo and
/// `QualityCueEvidenceCache` keeps complete ones across openings. Histograms
/// remain in the existing bounded pipeline caches; folder indexing retains
/// counts, never bitmaps/bins.
struct QualityCueEvidence: Equatable, Sendable {
    let revision: PhotoContentRevision
    let sampleCount: Int
    let shadowCount: Int
    let highlightCount: Int
    let width: Int
    let height: Int
    let source: HistogramAnalysisSource
    let rawFallback: Bool
    /// Measured from the thumbnail by the folder-wide walk. Exact evidence,
    /// measured when the photo is shown, replaces it and is never replaced by it.
    let isApproximate: Bool

    init(item: PhotoItem, analysis: HistogramAnalysis?, source: HistogramAnalysisSource,
         rawFallback: Bool = false, isApproximate: Bool = false) {
        revision = item.contentRevision
        sampleCount = analysis?.sampleCount ?? 0
        shadowCount = analysis?.shadowCount ?? 0
        highlightCount = analysis?.highlightCount ?? 0
        width = analysis?.width ?? 0
        height = analysis?.height ?? 0
        self.source = source
        self.rawFallback = rawFallback
        self.isApproximate = isApproximate
    }

    var analysis: HistogramAnalysis? {
        guard sampleCount > 0 else { return nil }
        return HistogramAnalysis(bins: [], sampleCount: sampleCount,
                                 shadowCount: shadowCount, highlightCount: highlightCount,
                                 width: width, height: height)
    }

    static func measure(_ item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> Self {
        if RawHistogramPipeline.supportsAnalysis(for: item),
           let raw = await RawHistogramPipeline.shared.analysis(for: item, purpose: .backgroundQuality, sourceAccess: sourceAccess) {
            return Self(item: item, analysis: raw, source: .rawDecode)
        }
        guard !Task.isCancelled else {
            return Self(item: item, analysis: nil, source: .renderedPreview)
        }
        let preview = await HistogramPipeline.shared.analysis(for: item, purpose: .backgroundQuality, sourceAccess: sourceAccess)
        return Self(item: item, analysis: preview, source: .renderedPreview,
                    rawFallback: item.isRaw)
    }

    /// Gallery's exact measurement of a whole-image (JPEG XL) photo: the Fit
    /// preview Gallery has cached or is decoding, never a decode of its own.
    /// Nil: no Fit to share yet.
    static func measureSharedFit(_ item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> Self? {
        switch await HistogramPipeline.shared.sharedFitAnalysis(for: item, sourceAccess: sourceAccess) {
        case .measured(let analysis):
            return Self(item: item, analysis: analysis, source: .renderedPreview)
        case .failed:
            return Self(item: item, analysis: nil, source: .renderedPreview)
        case .noFit:
            return nil
        }
    }

    /// The walk's estimate from the thumbnail (a RAW file's embedded preview):
    /// no Fit-size decode and no RAW render. Nil: no cheap source yet, which
    /// `buildsThumbnail` resolves by building the missing thumbnail.
    static func approximate(_ item: PhotoItem, sourceAccess: MediaReadAccess? = nil,
                            buildsThumbnail: Bool = false) async -> Self? {
        switch await HistogramPipeline.shared.approximateAnalysis(
            for: item, sourceAccess: sourceAccess, buildsThumbnail: buildsThumbnail) {
        case .measured(let analysis):
            return Self(item: item, analysis: analysis, source: .renderedPreview, isApproximate: true)
        case .failed:
            return Self(item: item, analysis: nil, source: .renderedPreview, isApproximate: true)
        case .noCheapSource:
            return nil
        }
    }
}
