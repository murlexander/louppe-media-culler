import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import os

/// Bounded, coalesced whole-clip audio analysis. It retains only a small
/// numeric LRU keyed by scan-time content identity; no decoded audio or file
/// metadata is written to disk or to the original media.
final class AudioLevelPipeline: @unchecked Sendable {
    static let shared = AudioLevelPipeline()
    static let resultCacheLimit = 64
    /// 64 maximum-resolution stereo results. Multichannel recordings consume
    /// proportionally more of the same numeric budget and therefore evict
    /// older results sooner.
    static let resultEnvelopeLimit = 768_000

    private final class PendingAnalysis {
        var waiters: [UUID: CheckedContinuation<AudioLevelAnalysis?, Never>]
        let operation: BlockOperation
        let readAccess: MediaOperationReadAccess

        init(
            waiters: [UUID: CheckedContinuation<AudioLevelAnalysis?, Never>],
            operation: BlockOperation,
            readAccess: MediaOperationReadAccess
        ) {
            self.waiters = waiters
            self.operation = operation
            self.readAccess = readAccess
        }
    }

    private let queue = AudioLevelPipeline.makeQueue("louppe.audio-levels")
    /// A file whose length the scan couldn't read may hang its reader for as
    /// long as the volume does; it must not hold every other file's analysis.
    private let unreadQueue = AudioLevelPipeline.makeQueue("louppe.audio-levels.unread")

    private static func makeQueue(_ name: String) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        // Full-clip PCM decoding competes with playback and thumbnails, so
        // only one analysis may run at a time.
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }
    private let lock = NSLock()
    private var cache: [String: AudioLevelAnalysis] = [:]
    private var cacheOrder: [String] = []
    private var cachedEnvelopeCount = 0
    private var inFlight: [String: PendingAnalysis] = [:]

    typealias Decoder = @Sendable (
        URL, TimeInterval?, @escaping @Sendable () -> Bool
    ) -> AudioLevelAnalysis?
    private let decoder: Decoder

    init(decoder: @escaping Decoder = { url, duration, isCancelled in
        AudioLevelPipeline.decode(url: url, duration: duration, isCancelled: isCancelled)
    }) {
        self.decoder = decoder
    }

    func analysis(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> AudioLevelAnalysis? {
        guard (item.isVideo || item.isAudio), item.isPlayableMedia else {
            return nil
        }
        let key = ImagePipeline.cacheKey(for: item)
        let revision = MediaSourceRevision(item)
        let duration = item.duration
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = cache[key] {
                    touch(key)
                    lock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                if let pending = inFlight[key] {
                    pending.readAccess.retainIfNeeded(sourceAccess)
                    pending.waiters[requestID] = continuation
                    lock.unlock()
                    return
                }

                let operation = BlockOperation()
                let readAccess = MediaOperationReadAccess(sourceAccess)
                operation.addExecutionBlock { [weak self, weak operation] in
                    defer { readAccess.finish() }
                    guard let self, let operation, !operation.isCancelled
                    else { return }
                    let result = revision.read {
                        self.decoder(revision.url, duration, { operation.isCancelled })
                    }
                    self.finish(key: key, operation: operation, result: result)
                }
                operation.qualityOfService = .utility
                inFlight[key] = PendingAnalysis(
                    waiters: [requestID: continuation],
                    operation: operation, readAccess: readAccess
                )
                lock.unlock()
                (duration == nil ? unreadQueue : queue).addOperation(operation)
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(requestID, for: key)
        }
    }

    private static func decode(
        url: URL,
        duration: TimeInterval?,
        isCancelled: () -> Bool
    ) -> AudioLevelAnalysis? {
        let result = OSAllocatedUnfairLock<AudioLevelAnalysis?>(initialState: nil)
        let completed = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .utility) {
            let analysis = await decodeAsync(url: url, duration: duration)
            result.withLock { $0 = analysis }
            completed.signal()
        }
        while completed.wait(timeout: .now() + 0.05) == .timedOut {
            if isCancelled() {
                task.cancel()
                // Keep the serial queue slot until the detached reader exits;
                // releasing it here can overlap two whole-clip decodes.
            }
        }
        return isCancelled() ? nil : result.withLock { $0 }
    }

    private static func languageKey(of track: AVAssetTrack) async -> String? {
        if let tag = try? await track.load(.extendedLanguageTag), let key = languageKey(tag) { return key }
        return languageKey(try? await track.load(.languageCode))
    }

    /// ISO 639 language ("eng" and "en" both give "en"); undetermined is nil.
    private static func languageKey(_ identifier: String?) -> String? {
        guard let identifier,
              let code = Locale(identifier: identifier).language.languageCode?.identifier.lowercased(),
              !code.isEmpty, code != "und" else { return nil }
        return code
    }

    private static func fetched(_ url: URL) async -> URL? {
        let stop = CancelFlag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) { try? CameraFolder.readable(url, isCancelled: { stop.isSet }).url }.value
        } onCancel: { stop.set() }
    }

    private static func decodeAsync(
        url: URL,
        duration: TimeInterval?
    ) async -> AudioLevelAnalysis? {
        guard !Task.isCancelled else { return nil }
        // Sound is read from a file only, so a clip on a camera comes over first, unless that takes long.
        guard CameraFolder.containing(url).map({ ($0.size(of: url) ?? 0) <= 300 << 20 }) ?? true,
              let url = await fetched(url) else { return nil }
        let asset = AVURLAsset(url: url)
        // A scan whose header read never ran leaves no duration. Without one
        // every sample would land in the first column, and that waveform would
        // stay cached for the session.
        var measuredDuration = duration ?? 0
        if !measuredDuration.isFinite || measuredDuration <= 0 {
            measuredDuration = (try? await asset.load(.duration))?.seconds ?? 0
        }
        let duration = measuredDuration
        guard duration.isFinite, duration > 0,
              let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return nil }
        var enabled: [AVAssetTrack] = []
        for track in tracks {
            guard let isEnabled = try? await track.load(.isEnabled) else { return nil }
            if isEnabled { enabled.append(track) }
        }
        // iPhone Spatial Audio commonly has an enabled stereo fallback and a
        // disabled spatial track (Apple TN3177). Measure the authored default,
        // never mix alternatives or guess when multiple tracks are enabled.
        guard enabled.count == 1, let track = enabled.first,
              !Task.isCancelled,
              let reader = try? AVAssetReader(asset: asset)
        else { return nil }
        var hasSelectableAlternatives = false
        if tracks.count > 1 {
            for alternative in tracks where alternative.trackID != track.trackID {
                // An explicit fallback association proves that the disabled
                // track represents this same recording (spatial audio).
                if let fallbacks = try? await alternative.loadAssociatedTracks(ofType: .audioFallback),
                   fallbacks.count == 1, fallbacks[0].trackID == track.trackID { continue }
                hasSelectableAlternatives = true
            }
            if hasSelectableAlternatives {
                // Other alternatives (languages) are measured only when every
                // audio track shares the enabled track's authored alternate
                // group, checked by track ID, and the audible group's default
                // option is the measured track. Options expose no track ID, so
                // each track's language must be unique and match one option.
                // Views then follow the player's selection (AVPlayerItemTrack's
                // isEnabled keeps the file's flags after a selection change).
                guard let movieTracks = try? await AVMovie(url: url).loadTracks(withMediaType: .audio),
                      Set(movieTracks.map(\.trackID)) == Set(tracks.map(\.trackID)),
                      let group = movieTracks.first(where: { $0.trackID == track.trackID })?.alternateGroupID,
                      group != 0, movieTracks.allSatisfy({ $0.alternateGroupID == group }),
                      let audible = try? await asset.loadMediaSelectionGroup(for: .audible),
                      let defaultOption = audible.defaultOption,
                      !Task.isCancelled else { return nil }
                var trackLanguages: [CMPersistentTrackID: String] = [:]
                for candidate in tracks {
                    guard let language = await Self.languageKey(of: candidate) else { return nil }
                    trackLanguages[candidate.trackID] = language
                }
                let optionLanguages = audible.options.map { Self.languageKey($0.locale?.identifier) }
                guard Set(trackLanguages.values).count == tracks.count,
                      optionLanguages.count == tracks.count,
                      Set(optionLanguages.compactMap { $0 }) == Set(trackLanguages.values),
                      Self.languageKey(defaultOption.locale?.identifier) == trackLanguages[track.trackID]
                else { return nil }
            }
        }
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
            ]
        )
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var accumulator: AudioLevelAccumulator?
        var channelCount: Int?
        while reader.status == .reading,
              let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  stream.mChannelsPerFrame > 0,
                  stream.mChannelsPerFrame <= 32,
                  stream.mSampleRate.isFinite,
                  stream.mSampleRate > 0,
                  let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer)
            else { continue }

            let currentChannelCount = Int(stream.mChannelsPerFrame)
            guard channelCount == nil || channelCount == currentChannelCount else {
                reader.cancelReading()
                return nil
            }
            channelCount = currentChannelCount
            if accumulator == nil {
                accumulator = AudioLevelAccumulator(
                    channelCount: currentChannelCount,
                    binCount: AudioLevelProcessor.temporalBinCount(
                        for: duration
                    )
                )
            }

            let byteCount = CMBlockBufferGetDataLength(blockBuffer)
            guard byteCount > 0,
                  byteCount.isMultiple(of: MemoryLayout<Float>.stride)
            else { continue }
            var samples = Array(
                repeating: Float.zero,
                count: byteCount / MemoryLayout<Float>.stride
            )
            let copied = samples.withUnsafeMutableBytes { bytes in
                guard let baseAddress = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: byteCount,
                    destination: baseAddress
                )
            }
            guard copied == kCMBlockBufferNoErr else { continue }

            let frames = min(
                CMSampleBufferGetNumSamples(sampleBuffer),
                samples.count / currentChannelCount
            )
            let start = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            for frame in 0..<frames {
                if frame.isMultiple(of: 4_096), Task.isCancelled {
                    reader.cancelReading()
                    return nil
                }
                let position = (start + Double(frame) / stream.mSampleRate) / duration
                accumulator?.append(
                    interleavedSamples: samples,
                    channelCount: currentChannelCount,
                    frame: frame,
                    normalizedPosition: position
                )
            }
        }
        guard reader.status == .completed, var analysis = accumulator?.analysis else { return nil }
        analysis.requiresDefaultAudibleOption = hasSelectableAlternatives
        return analysis
    }

    private func finish(key: String, operation: BlockOperation, result: AudioLevelAnalysis?) {
        lock.lock()
        guard let pending = inFlight[key], pending.operation === operation else {
            lock.unlock()
            return
        }
        inFlight.removeValue(forKey: key)
        if let result, !operation.isCancelled {
            if let previous = cache[key] {
                cachedEnvelopeCount -= Self.envelopeCount(in: previous)
            }
            cache[key] = result
            cachedEnvelopeCount += Self.envelopeCount(in: result)
            touch(key)
            while cacheOrder.count > Self.resultCacheLimit
                    || cachedEnvelopeCount > Self.resultEnvelopeLimit {
                let removed = cacheOrder.removeFirst()
                if let removedResult = cache.removeValue(forKey: removed) {
                    cachedEnvelopeCount -= Self.envelopeCount(
                        in: removedResult
                    )
                }
            }
        }
        let waiters = pending.waiters.values
        lock.unlock()
        for waiter in waiters {
            waiter.resume(returning: result)
        }
    }

    private func cancelWaiter(_ requestID: UUID, for key: String) {
        lock.lock()
        guard let pending = inFlight[key],
              let waiter = pending.waiters.removeValue(forKey: requestID)
        else {
            lock.unlock()
            return
        }
        if pending.waiters.isEmpty {
            // Cancel even an executing whole-clip reader. Its operation keeps
            // the serial slot until the detached task confirms completion.
            inFlight.removeValue(forKey: key)
            pending.operation.cancel()
        }
        lock.unlock()
        waiter.resume(returning: nil)
    }

    private func touch(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    private static func envelopeCount(in analysis: AudioLevelAnalysis) -> Int {
        analysis.channels.reduce(0) { $0 + $1.envelope.count }
    }
}
