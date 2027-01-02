import AppKit
import os

/// Cached peaking layers for Gallery's decoded Fit previews, rendered one at
/// a time from pixels the caller already shows.
final class FocusPeakingPipeline: @unchecked Sendable {
    static let shared = FocusPeakingPipeline()
    private static let signposter = OSSignposter(subsystem: "com.alexandermarkin.louppe", category: "Focus Peaking")
    private static let logger = Logger(subsystem: "com.alexandermarkin.louppe", category: "Focus Peaking")

    /// Content revision and representation (`ImagePipeline.fullCacheKey`)
    /// plus the exact pixel size the layer was computed from.
    static func key(representation: String, source: CGImage, measuredLongEdge: CGFloat? = nil) -> String {
        let measured = measuredLongEdge.map { "|measured-\(Int($0))" } ?? ""
        return "\(representation)|focus-peaking-v1|\(source.width)x\(source.height)\(measured)"
    }

    private let lane = PixelLayerLane(name: "louppe.focus-peaking", width: 1)

    private init() {}

    func cachedMask(forKey key: String) -> NSImage? { lane.cached(key) }

    /// Peaking turned off.
    func removeAll() { lane.removeAll() }

    func mask(forKey key: String, source: CGImage, measuredLongEdge: CGFloat? = nil) async -> NSImage? {
        await lane.layer(forKey: key, source: source) { source in
            let measured = Int(measuredLongEdge ?? 0)
            let state = Self.signposter.beginInterval("mask", "\(source.width)x\(source.height) measured \(measured)")
            let start = ContinuousClock.now
            let mask = FocusPeakingProcessor.mask(for: source, measuredLongEdge: measuredLongEdge)
            Self.signposter.endInterval("mask", state)
            let elapsed = ContinuousClock.now - start
            Self.logger.debug("Peaking \(source.width)x\(source.height) measured \(measured) in \(elapsed.milliseconds) ms")
            return mask
        }
    }
}

private extension Duration {
    var milliseconds: Int {
        let (seconds, attoseconds) = components
        return Int(seconds * 1000 + attoseconds / 1_000_000_000_000_000)
    }
}
