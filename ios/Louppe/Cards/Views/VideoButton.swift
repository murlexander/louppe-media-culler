import AVKit
import SwiftUI

/// Plays a video from its card. A camera on a cable gives out no address, so its video is copied
/// here first, when he asks for it.
struct VideoButton: View {
    let photo: Photo
    @State private var clip: Clip?
    @State private var part: Double?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    struct Clip: Identifiable { let id = UUID(); let player: AVPlayer; let done: () -> Void }

    var body: some View {
        VStack(spacing: 10) {
            if let part {
                ProgressView(value: part).frame(width: 160)
                Button("Stop") { work?.cancel() }.buttonStyle(.glass)
            } else {
                Button(photo.duration.map { "Play, \(CardWords.length($0))" } ?? "Play", systemImage: "play.fill") { work = Task { await play() } }
                    .buttonStyle(.glass).controlSize(.large)
            }
            if let problem { Text(problem).font(.subheadline).padding(8).background(.black.opacity(0.7), in: .rect(cornerRadius: 8)) }
        }
        .foregroundStyle(.white)
        .fullScreenCover(item: $clip) { clip in
            VideoPlayer(player: clip.player)
                .ignoresSafeArea()
                .overlay(alignment: .topLeading) {
                    Button("Close", systemImage: "xmark") { self.clip = nil }.labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
                }
                .onAppear { clip.player.play() }
                .onDisappear { clip.player.pause(); clip.done() }
        }
        .onDisappear { work?.cancel() }
    }

    private func play() async {
        problem = nil
        defer { part = nil }
        do {
            clip = try await VideoClip.open(photo.id) { part = $0 }
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }
}

@MainActor enum VideoClip {
    static func open(_ id: String, progress: @escaping @MainActor (Double) -> Void) async throws -> VideoButton.Clip {
        guard let origin = CardPictures.shared.origin(id), let file = origin.shot.video else { throw CardError.disconnected }
        if let address = try await origin.card.address(of: file) {
            let isScoped = address.startAccessingSecurityScopedResource()
            return VideoButton.Clip(player: AVPlayer(url: address)) { if isScoped { address.stopAccessingSecurityScopedResource() } }
        }
        guard Importer.freeSpace > file.size + Importer.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
        let place = URL.temporaryDirectory.appending(path: "video-\(UUID().uuidString).\(file.type)")
        progress(0)
        do {
            try await origin.queue.run("video " + id, .inView) {
                try await origin.card.copy(file, to: place) { done in Task { @MainActor in progress(Double(done) / Double(file.size)) } }
            }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        return VideoButton.Clip(player: AVPlayer(url: place)) { try? FileManager.default.removeItem(at: place) }
    }
}
