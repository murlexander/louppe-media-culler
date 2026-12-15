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
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AudioTrackSelection/alternate-levels.mov")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeAudioSelection-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("alternate-levels.mov")
        var bytes = try Data(contentsOf: source)
        // Only edit this disposable fixture's documented QuickTime tkhd enabled
        // flags. Its tracks have deliberately different levels and channel counts.
        var offset = 0
        for isEnabled in enabled {
            let header = try XCTUnwrap(bytes.range(of: Data("tkhd".utf8), in: offset..<bytes.count))
            bytes[header.lowerBound + 7] = isEnabled ? 3 : 2
            if enabled.allSatisfy({ $0 }) {
                // Separate groups permit two simultaneous enabled tracks;
                // AVFoundation normalizes invalid dual-enabled alternatives.
                bytes[header.lowerBound + 38] = 0
                bytes[header.lowerBound + 39] = 0
            }
            offset = header.upperBound
        }
        try bytes.write(to: url)
        if fallback { try await addDefaultAudioFallback(to: url) }
        let original = try Data(contentsOf: url)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2, "Fixture must contain distinct selectable tracks")
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let item = PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
            cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1,
            audioIsPlayable: true, primaryModificationDate: values.contentModificationDate,
            fileSize: Int64(try XCTUnwrap(values.fileSize)))
        let pipeline = AudioLevelPipeline()
        let analysis = await pipeline.analysis(for: item)
        var actualEnabled: [Bool] = []
        for track in tracks { actualEnabled.append(try await track.load(.isEnabled)) }
        XCTAssertEqual(actualEnabled, enabled)
        if enabled.filter({ $0 }).count == 1 {
            // With a fallback the alternative is the same recording; without
            // one, the English and French tracks are language options of one
            // audible group and the enabled default is measured.
            let levels = try XCTUnwrap(analysis, "One enabled track has an unambiguous authored default")
            XCTAssertEqual(levels.channels.count, enabled[0] ? 1 : 2)
            XCTAssertEqual(levels.channels[0].peak, enabled[0] ? 0.125 : 0.75, accuracy: 0.01)
            if !enabled[0] { XCTAssertEqual(levels.channels[1].peak, 0.5, accuracy: 0.01) }
            XCTAssertEqual(levels.requiresDefaultAudibleOption, !fallback,
                           "Language options are shown only while the player keeps the default")
            let repeated = await pipeline.analysis(for: item)
            XCTAssertEqual(repeated, analysis)
        } else {
            XCTAssertNil(analysis, "Ambiguous alternatives must remain unavailable")
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
}

@MainActor
final class AudibleSelectionPlaybackTests: XCTestCase {
    /// The shared player reports whether it plays the audible group's default
    /// option, after automatic criteria and after a manual Audio track choice.
    func testPlayerReportsDefaultAndOtherAudibleOptions() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeAudibleSelection-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("alternate-levels.mov")
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/AudioTrackSelection/alternate-levels.mov"),
            to: url)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let item = PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
            cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1,
            audioIsPlayable: true, primaryModificationDate: values.contentModificationDate,
            fileSize: Int64(try XCTUnwrap(values.fileSize)))

        for (languages, expected) in [(["en"], VideoPlaybackController.AudibleSelection.defaultOption),
                                      (["fr"], .otherOption)] {
            let playback = VideoPlaybackController()
            playback.player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(preferredLanguages: languages, preferredMediaCharacteristics: nil),
                forMediaCharacteristic: .audible)
            playback.prepare(item)
            try await waitFor(expected, in: playback, "Automatic criteria \(languages)")

            let playerItem = try XCTUnwrap(playback.player.currentItem)
            let loadedGroup = try await playerItem.asset.loadMediaSelectionGroup(for: .audible)
            let group = try XCTUnwrap(loadedGroup)
            XCTAssertEqual(group.options.count, 2)
            let automatic = playerItem.currentMediaSelection.selectedMediaOption(in: group)
            XCTAssertEqual(automatic?.extendedLanguageTag.map { String($0.prefix(2)) }, languages[0],
                           "AVPlayer itself chose this language")
            let other = try XCTUnwrap(group.options.first { $0 != group.defaultOption })
            playerItem.select(other, in: group)
            try await waitFor(.otherOption, in: playback, "Manual choice of the other language")
            playerItem.select(group.defaultOption, in: group)
            try await waitFor(.defaultOption, in: playback, "Manual choice of the default language")
            playback.stop()
            XCTAssertEqual(playback.audibleSelection, .pending)
        }
    }

    private func waitFor(_ expected: VideoPlaybackController.AudibleSelection,
                         in playback: VideoPlaybackController, _ message: String) async throws {
        let reached = expectation(description: message)
        let subscription = playback.$audibleSelection.sink { if $0 == expected { reached.fulfill() } }
        await fulfillment(of: [reached], timeout: 10)
        subscription.cancel()
    }

    func testPresentationFollowsThePlayersSelectionOnlyForLanguageDefaults() {
        let channel = AudioLevelChannel(envelope: [], peak: 0.5)
        var language = AudioLevelAnalysis(channels: [channel])
        language.requiresDefaultAudibleOption = true
        let plain = AudioLevelAnalysis(channels: [channel])
        typealias P = AudioLevelPresentation
        for selection in [VideoPlaybackController.AudibleSelection.pending, .defaultOption, .otherOption] {
            XCTAssertEqual(P.resolve(analysis: plain, isLoading: false, loadFailed: false,
                                     playerHoldsItem: true, audibleSelection: selection), .levels(plain))
            XCTAssertEqual(P.resolve(analysis: language, isLoading: false, loadFailed: false,
                                     playerHoldsItem: false, audibleSelection: selection), .levels(language),
                           "Without this item in the player, Info shows paused rows with no levels")
        }
        XCTAssertEqual(P.resolve(analysis: language, isLoading: false, loadFailed: false,
                                 playerHoldsItem: true, audibleSelection: .defaultOption), .levels(language))
        XCTAssertEqual(P.resolve(analysis: language, isLoading: false, loadFailed: false,
                                 playerHoldsItem: true, audibleSelection: .pending), .preparing)
        XCTAssertEqual(P.resolve(analysis: language, isLoading: false, loadFailed: false,
                                 playerHoldsItem: true, audibleSelection: .otherOption), .unavailable)
        XCTAssertEqual(P.resolve(analysis: nil, isLoading: true, loadFailed: false,
                                 playerHoldsItem: true, audibleSelection: .defaultOption), .preparing)
        XCTAssertEqual(P.resolve(analysis: nil, isLoading: false, loadFailed: true,
                                 playerHoldsItem: true, audibleSelection: .defaultOption), .unavailable)
        XCTAssertEqual(P.resolve(analysis: nil, isLoading: false, loadFailed: false,
                                 playerHoldsItem: false, audibleSelection: .pending), .idle)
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
