import AVFoundation
import Combine
import XCTest
@testable import Louppe

final class AudioTrackSelectionTests: XCTestCase {
    func testSingleEnabledDefaultRequiresExplicitFallbackForAlternatives() async throws {
        for enabled in [[true, false], [false, true], [true, true], [false, false]] {
            for fallback in [false, true] {
                try await checkEnabledTracks(enabled, fallback: fallback)
            }
        }
    }

    private func checkEnabledTracks(_ enabled: [Bool], fallback: Bool) async throws {
        let fixture = try AlternateAudioFixture(enabled: enabled,
                                                groups: enabled.allSatisfy({ $0 }) ? .none : .shared)
        defer { fixture.remove() }
        let url = fixture.url
        if fallback { try await addDefaultAudioFallback(to: url) }
        let original = try Data(contentsOf: url)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2, "Fixture must contain distinct selectable tracks")
        let item = try fixture.item()
        let pipeline = AudioLevelPipeline()
        let analysis = await pipeline.analysis(for: item)
        var actualEnabled: [Bool] = []
        for track in tracks { actualEnabled.append(try await track.load(.isEnabled)) }
        XCTAssertEqual(actualEnabled, enabled)
        if enabled.filter({ $0 }).count == 1 {
            // With a fallback the alternative is the same recording; without
            // one, the English and French tracks are language options of one
            // alternate group and the enabled track is measured.
            let levels = try XCTUnwrap(analysis, "One enabled track has an unambiguous authored default")
            XCTAssertEqual(levels.channels.count, enabled[0] ? 1 : 2)
            XCTAssertEqual(levels.channels[0].peak, enabled[0] ? 0.125 : 0.75, accuracy: 0.01)
            if !enabled[0] { XCTAssertEqual(levels.channels[1].peak, 0.5, accuracy: 0.01) }
            XCTAssertEqual(levels.requiresDefaultAudibleOption, !fallback,
                           "Language options are shown only while the player keeps the default option")
            let repeated = await pipeline.analysis(for: item)
            XCTAssertEqual(repeated, analysis)
        } else {
            XCTAssertNil(analysis, "Ambiguous alternatives must remain unavailable")
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
}

/// A disposable copy of the English (mono, 0.125) + French (stereo) fixture
/// with edited QuickTime tkhd enabled flags and alternate groups.
struct AlternateAudioFixture {
    enum Groups { case shared, none, different }
    let folder: URL
    let url: URL

    init(enabled: [Bool], groups: Groups) throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AudioTrackSelection/alternate-levels.mov")
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeAudioSelection-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("alternate-levels.mov")
        var bytes = try Data(contentsOf: source)
        var offset = 0
        for (index, isEnabled) in enabled.enumerated() {
            let header = try XCTUnwrap(bytes.range(of: Data("tkhd".utf8), in: offset..<bytes.count))
            bytes[header.lowerBound + 7] = isEnabled ? 3 : 2
            switch groups {
            case .shared:
                break
            case .none:
                // Separate groups permit two simultaneous enabled tracks;
                // AVFoundation normalizes invalid dual-enabled alternatives.
                bytes[header.lowerBound + 38] = 0
                bytes[header.lowerBound + 39] = 0
            case .different:
                if index == 1 { bytes[header.lowerBound + 39] &+= 1 }
            }
            offset = header.upperBound
        }
        try bytes.write(to: url)
    }

    func item(duration: Double? = 1) throws -> PhotoItem {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
            cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: duration,
            audioIsPlayable: true, primaryModificationDate: values.contentModificationDate,
            fileSize: Int64(try XCTUnwrap(values.fileSize)))
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
final class AudibleSelectionPlaybackTests: XCTestCase {
    private func waitFor(_ expected: VideoPlaybackController.AudibleSelection,
                         in playback: VideoPlaybackController, _ message: String,
                         or alternative: VideoPlaybackController.AudibleSelection? = nil) async throws {
        let reached = expectation(description: message)
        reached.assertForOverFulfill = false
        let subscription = playback.$audibleSelection.sink { if $0 == expected || $0 == alternative { reached.fulfill() } }
        await fulfillment(of: [reached], timeout: 10)
        subscription.cancel()
    }

    /// A scan whose header read never ran leaves no length: the waveform and
    /// the timeline take it from the file and the ready player instead.
    func testMediaWithoutAScannedLengthKeepsItsWaveformAndTimeline() async throws {
        let fixture = try AlternateAudioFixture(enabled: [true, false], groups: .shared)
        defer { fixture.remove() }
        let unread = try fixture.item(duration: nil)
        let loaded = await AudioLevelPipeline().analysis(for: unread)
        let envelope = try XCTUnwrap(loaded).channels[0].envelope
        XCTAssertGreaterThanOrEqual(envelope.count, AudioLevelProcessor.minimumTemporalBinCount)
        let measured = envelope.filter { $0.maximum > 0.01 }.count
        XCTAssertGreaterThan(measured, envelope.count / 2, "Samples spread along the timeline")

        let playback = VideoPlaybackController()
        XCTAssertNil(playback.duration(of: unread))
        playback.prepare(unread)
        try await waitFor(.defaultOption, in: playback, "ready", or: .otherOption)
        for _ in 0..<200 where playback.duration(of: unread) == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try XCTUnwrap(playback.duration(of: unread)), 1, accuracy: 0.1)
        XCTAssertTrue(playback.seek(unread, to: 0.5))
        XCTAssertEqual(playback.normalizedPlaybackPosition(in: unread), 0.5, accuracy: 0.05)
        playback.stop()
        XCTAssertNil(playback.duration(of: unread), "Another item never inherits this length")
    }

    /// A hung recording the scan couldn't read must not stop other waveforms.
    func testHungUnreadFileLeavesOtherAnalysesRunning() async throws {
        let fixture = try AlternateAudioFixture(enabled: [true, false], groups: .shared)
        defer { fixture.remove() }
        let hang = DispatchSemaphore(value: 0)
        let pipeline = AudioLevelPipeline(decoder: { _, duration, _ in
            if duration == nil { _ = hang.wait(timeout: .now() + 15) }
            return AudioLevelAnalysis(channels: [])
        })
        let unread = try fixture.item(duration: nil)
        let other = fixture.folder.appendingPathComponent("other.mov")
        try FileManager.default.copyItem(at: fixture.url, to: other)
        let values = try other.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let healthy = PhotoItem(id: other.path, primaryURL: other, pairedURL: nil, captureDate: nil,
            cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1, audioIsPlayable: true,
            primaryModificationDate: values.contentModificationDate, fileSize: Int64(values.fileSize ?? 0))
        let hung = Task { _ = await pipeline.analysis(for: unread) }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        let result = await pipeline.analysis(for: healthy)
        XCTAssertNotNil(result)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        hang.signal()
        await hung.value
    }

    /// A file the player can't open ends the levels spinner.
    func testUnplayableItemReportsAnUnreadableSelection() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeBroken-\(UUID()).m4a")
        try Data(repeating: 7, count: 4096).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let playback = VideoPlaybackController()
        playback.prepare(PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
            cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: nil, audioIsPlayable: true,
            primaryModificationDate: values.contentModificationDate, fileSize: 4096))
        for _ in 0..<500 where playback.errorMessage == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(playback.errorMessage)
        XCTAssertEqual(playback.audibleSelection, .unreadable)
        playback.stop()
    }
}

/// Adds an explicit QuickTime fallback reference using AVFoundation, only to a
/// disposable fixture. Original fixture bytes and playback code stay untouched.
func addDefaultAudioFallback(to url: URL) async throws {
    let movie = try AVMutableMovie(url: url, options: nil)
    let tracks = try await movie.loadTracks(withMediaType: .audio)
    guard tracks.count == 2,
          let first = tracks[0] as? AVMutableMovieTrack,
          let second = tracks[1] as? AVMutableMovieTrack else { throw CocoaError(.coderInvalidValue) }
    first.extendedLanguageTag = "und"
    second.extendedLanguageTag = "und"
    let firstEnabled = try await first.load(.isEnabled)
    let defaultTrack = firstEnabled ? first : second
    let alternative = firstEnabled ? second : first
    alternative.addTrackAssociation(to: defaultTrack, type: .audioFallback)
    try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
}
