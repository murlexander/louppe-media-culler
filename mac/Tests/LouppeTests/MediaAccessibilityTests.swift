import AVKit
import XCTest
import SwiftUI
@testable import Louppe

@MainActor
final class MediaAccessibilityTests: XCTestCase {
    func testAutomaticSDHAndDescribedAudioSelectionsReachGalleryAndGrid() async throws {
        let item = try fixtureCopy()
        let controller = configuredController()
        defer { controller.stop() }
        controller.prepare(item)
        let (playerItem, subtitles, audio) = try await groups(for: controller)
        try await waitUntil {
            playerItem.currentMediaSelection.selectedMediaOption(in: subtitles)?
                .hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility) == true
                && playerItem.currentMediaSelection.selectedMediaOption(in: audio)?
                .hasMediaCharacteristic(.describesVideoForAccessibility) == true
        }
        XCTAssertTrue(controller.player.appliesMediaSelectionCriteriaAutomatically)
        XCTAssertTrue(playerItem.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: subtitles))
        XCTAssertTrue(playerItem.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: audio))
        XCTAssertTrue(subtitles.options.contains { $0.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) })

        let gallery = GalleryVideoSurfaceView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        gallery.configure(player: controller.player, presentationSize: CGSize(width: 640, height: 360))
        XCTAssertTrue(gallery.playerLayer.player === controller.player)
        let grid = AVPlayerView()
        NativeVideoPlayer.configure(grid, player: controller.player, controls: .none)
        XCTAssertTrue(grid.player === controller.player)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(playerItem.currentMediaSelection.selectedMediaOption(in: subtitles)?
            .hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility) == true)
        XCTAssertTrue(playerItem.currentMediaSelection.selectedMediaOption(in: audio)?
            .hasMediaCharacteristic(.describesVideoForAccessibility) == true)
        XCTAssertFalse(controller.isPlaying, "Preparing or attaching an accessible track must not autoplay")
    }

    private func configuredController() -> VideoPlaybackController {
        _ = NSApplication.shared
        let controller = VideoPlaybackController()
        controller.player.isMuted = true
        // Per-player preferences exercise the same AVFoundation selection path
        // without changing Alex's system caption/audio-description settings.
        controller.player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["en"], preferredMediaCharacteristics: [
                .transcribesSpokenDialogForAccessibility, .describesMusicAndSoundForAccessibility,
            ]), forMediaCharacteristic: .legible)
        controller.player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(
            preferredLanguages: ["en"], preferredMediaCharacteristics: [.describesVideoForAccessibility]),
            forMediaCharacteristic: .audible)
        return controller
    }

    private func groups(for controller: VideoPlaybackController) async throws
        -> (AVPlayerItem, AVMediaSelectionGroup, AVMediaSelectionGroup) {
        let playerItem = try XCTUnwrap(controller.player.currentItem)
        try await waitUntil { playerItem.status != .unknown }
        XCTAssertEqual(playerItem.status, .readyToPlay, playerItem.error?.localizedDescription ?? "")
        let loadedSubtitles = try await playerItem.asset.loadMediaSelectionGroup(for: .legible)
        let loadedAudio = try await playerItem.asset.loadMediaSelectionGroup(for: .audible)
        let subtitles = try XCTUnwrap(loadedSubtitles)
        let audio = try XCTUnwrap(loadedAudio)
        let sdh = try XCTUnwrap(subtitles.options.first {
            $0.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
                && $0.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility)
        })
        let french = try XCTUnwrap(subtitles.options.first { $0.locale?.language.languageCode?.identifier == "fr" })
        let described = try XCTUnwrap(audio.options.first { $0.hasMediaCharacteristic(.describesVideoForAccessibility) })
        let original = try XCTUnwrap(audio.options.first { !$0.hasMediaCharacteristic(.describesVideoForAccessibility) })
        if #available(macOS 27.0, *) {
            // macOS can add generated transcript choices. Check the authored
            // options remain selectable rather than fixing the group count.
            let selectableSubtitles = playerItem.selectableMediaSelectionOptions(in: subtitles)
            let selectableAudio = playerItem.selectableMediaSelectionOptions(in: audio)
            XCTAssertTrue(selectableSubtitles.contains(sdh))
            XCTAssertTrue(selectableSubtitles.contains(french))
            XCTAssertTrue(selectableAudio.contains(described))
            XCTAssertTrue(selectableAudio.contains(original))
        }
        return (playerItem, subtitles, audio)
    }

    private func fixtureCopy() throws -> PhotoItem {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AccessibilityMedia/captioned-described.mov")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeMediaAccessibility-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("captioned-described.mov")
        try FileManager.default.copyItem(at: source, to: url)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
                         cameraModel: nil, lensModel: nil, mediaKind: .video, duration: 8,
                         videoDimensions: CGSize(width: 640, height: 360), videoIsPlayable: true,
                         primaryModificationDate: values.contentModificationDate,
                         fileSize: Int64(try XCTUnwrap(values.fileSize)))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Native media selection did not settle before the deadline")
    }

}
