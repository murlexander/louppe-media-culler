import Foundation

/// One min/max envelope column, normalized to full-scale PCM. Keeping the
/// signed bounds preserves phase and makes a left/right imbalance visible
/// without retaining decoded audio samples.
struct AudioLevelEnvelope: Equatable, Sendable {
    let minimum: Float
    let maximum: Float
    /// Root-mean-square amplitude for this short time slice. The waveform
    /// keeps using the signed bounds, while the live meter uses RMS so a
    /// single stray sample does not look like sustained loudness.
    let rootMeanSquare: Float
}

/// The compact, read-only result shown in the Info panel. `peak` is a sample
/// peak in dBFS terms; it intentionally does not claim inter-sample true peak.
struct AudioLevelChannel: Equatable, Sendable {
    let envelope: [AudioLevelEnvelope]
    let peak: Float

    func loudnessDecibels(at normalizedPosition: Double) -> Double? {
        guard !envelope.isEmpty else { return nil }
        let position = min(max(normalizedPosition, 0), 1)
        let index = min(
            envelope.count - 1,
            Int((position * Double(envelope.count)).rounded(.down))
        )
        return AudioLevelProcessor.decibels(
            forAmplitude: envelope[index].rootMeanSquare
        )
    }
}

struct AudioLevelAnalysis: Equatable, Sendable {
    let channels: [AudioLevelChannel]
    /// True when the measured track is the default option of an audible group
    /// with alternatives (usually languages). The player can choose another
    /// option, automatically or from Info's Audio track menu, so views show
    /// these levels only while it plays the default option.
    var requiresDefaultAudibleOption = false
}

/// What a levels or waveform view shows for one item.
enum AudioLevelPresentation: Equatable {
    case levels(AudioLevelAnalysis)
    case preparing
    case unavailable
    /// The player uses another language than the measured default track.
    case defaultTrackOnly

    /// `audibleSelection` matters only while the shared player holds this item.
    static func resolve(
        analysis: AudioLevelAnalysis?,
        loadFailed: Bool,
        playerHoldsItem: Bool,
        audibleSelection: VideoPlaybackController.AudibleSelection
    ) -> Self {
        guard let analysis else { return loadFailed ? .unavailable : .preparing }
        guard analysis.requiresDefaultAudibleOption, playerHoldsItem else { return .levels(analysis) }
        switch audibleSelection {
        case .defaultOption: return .levels(analysis)
        case .pending: return .preparing
        case .otherOption: return .defaultTrackOnly
        case .unreadable: return .unavailable
        }
    }
}

/// Pure PCM aggregation shared by the reader and focused regression tests.
/// Each channel is deliberately independent: stereo is never mixed down.
enum AudioLevelProcessor {
    static let defaultEnvelopeBinCount = 84
    static let temporalBinsPerSecond = 20
    static let minimumTemporalBinCount = 256
    static let maximumTemporalBinCount = 6_000

    static func decibels(forAmplitude amplitude: Float) -> Double? {
        guard amplitude.isFinite, amplitude > 0 else { return nil }
        return 20 * log10(Double(min(amplitude, 1)))
    }

    static func temporalBinCount(for duration: TimeInterval?) -> Int {
        guard let duration, duration.isFinite, duration > 0 else {
            return defaultEnvelopeBinCount
        }
        let requested = Int(
            min(
                duration * Double(temporalBinsPerSecond),
                Double(maximumTemporalBinCount)
            ).rounded(.up)
        )
        return min(
            max(requested, minimumTemporalBinCount),
            maximumTemporalBinCount
        )
    }
}

struct AudioLevelAccumulator {
    private let binCount: Int
    private var minimums: [[Float]]
    private var maximums: [[Float]]
    private var sumSquares: [[Double]]
    private var sampleCounts: [[Int]]
    private var peaks: [Float]
    private var hasSamples = false

    init(channelCount: Int, binCount: Int) {
        self.binCount = max(1, binCount)
        minimums = Array(
            repeating: Array(repeating: 0, count: max(1, binCount)),
            count: channelCount
        )
        maximums = Array(
            repeating: Array(repeating: 0, count: max(1, binCount)),
            count: channelCount
        )
        sumSquares = Array(
            repeating: Array(repeating: 0, count: max(1, binCount)),
            count: channelCount
        )
        sampleCounts = Array(
            repeating: Array(repeating: 0, count: max(1, binCount)),
            count: channelCount
        )
        peaks = Array(repeating: 0, count: channelCount)
    }

    mutating func append(
        interleavedSamples: [Float],
        channelCount: Int,
        frame: Int,
        normalizedPosition: Double
    ) {
        guard channelCount == peaks.count else { return }
        let boundedPosition = min(max(normalizedPosition, 0), 1)
        let bin = min(
            binCount - 1,
            Int((boundedPosition * Double(binCount)).rounded(.down))
        )
        let offset = frame * channelCount
        guard offset >= 0,
              offset + channelCount <= interleavedSamples.count
        else { return }
        for channel in 0..<channelCount {
            let value = Self.sanitized(interleavedSamples[offset + channel])
            minimums[channel][bin] = min(minimums[channel][bin], value)
            maximums[channel][bin] = max(maximums[channel][bin], value)
            sumSquares[channel][bin] += Double(value * value)
            sampleCounts[channel][bin] += 1
            peaks[channel] = max(peaks[channel], abs(value))
        }
        hasSamples = true
    }

    var analysis: AudioLevelAnalysis? {
        guard hasSamples else { return nil }
        return AudioLevelAnalysis(channels: minimums.indices.map { channel in
            AudioLevelChannel(
                envelope: minimums[channel].indices.map { index in
                    AudioLevelEnvelope(
                        minimum: minimums[channel][index],
                        maximum: maximums[channel][index],
                        rootMeanSquare: sampleCounts[channel][index] > 0
                            ? Float(sqrt(
                                sumSquares[channel][index]
                                    / Double(sampleCounts[channel][index])
                            ))
                            : 0
                    )
                },
                peak: peaks[channel]
            )
        })
    }

    private static func sanitized(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(max(value, -1), 1)
    }
}
