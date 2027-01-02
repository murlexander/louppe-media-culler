import AVKit
import SwiftUI

enum MediaTrackOptionsResult {
    case loaded(subtitles: AVMediaSelectionGroup?, audio: AVMediaSelectionGroup?)
    case failed

    @MainActor
    static func load(from asset: AVAsset) async throws -> Self {
        do {
            try Task.checkCancellation()
            let subtitles = try await asset.loadMediaSelectionGroup(for: .legible)
            try Task.checkCancellation()
            let audio = try await asset.loadMediaSelectionGroup(for: .audible)
            try Task.checkCancellation()
            return .loaded(subtitles: subtitles, audio: audio)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return .failed
        }
    }
}

/// The player bar's subtitles button. A file with several audio tracks gets
/// them in the same menu. The current AVPlayerItem owns every choice, so Gallery
/// and Grid share it. A video always shows the button, so the bar never moves;
/// an audio file shows it only when there is something to choose.
struct MediaTracksButton: View {
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController

    private struct LoadRequest: Equatable {
        let item: ObjectIdentifier?
        let retry: UInt64
    }

    @State private var retryGeneration: UInt64 = 0
    @State private var loadedItem: AVPlayerItem?
    @State private var options: MediaTrackOptionsResult?
    /// The player item announces a new choice; its selection isn't observable.
    @State private var selectionGeneration: UInt64 = 0

    private var current: AVPlayerItem? {
        playback.represents(item) ? playback.player.currentItem : nil
    }

    private var currentOptions: MediaTrackOptionsResult? {
        loadedItem === current ? options : nil
    }

    private var isShown: Bool {
        guard item.mediaKind == .audio else { return true }
        switch currentOptions {
        case .loaded(_, let audio): return (audio?.options.count ?? 0) > 1
        case .failed: return true
        case nil: return false
        }
    }

    var body: some View {
        ZStack {
            if isShown {
                MediaTracksPopUpButton(
                    player: playback.player, item: current, options: currentOptions,
                    isAudio: item.mediaKind == .audio, generation: selectionGeneration,
                    retry: { retryGeneration &+= 1 }
                )
                .frame(width: 36, height: 36)
            }
        }
        .task(id: LoadRequest(item: current.map(ObjectIdentifier.init), retry: retryGeneration)) {
            loadedItem = nil
            options = nil
            guard let current, let result = try? await MediaTrackOptionsResult.load(from: current.asset),
                  !Task.isCancelled, current === self.current else { return }
            loadedItem = current
            options = result
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)) { notification in
            if notification.object as? AVPlayerItem === current { selectionGeneration &+= 1 }
        }
    }
}
