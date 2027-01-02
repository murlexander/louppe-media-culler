import SwiftUI
import AVKit

/// AVPlayerView always dims the whole video under the pointer, so Gallery uses
/// AVPlayerLayer. Its controls stay visible, which keeps keyboard and VoiceOver access.
struct GalleryVideoPlayerView: View {
    @Environment(\.mediaReadAccess) private var sourceAccess
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController
    /// Shown under the player until its first frame is drawn.
    var poster: NSImage? = nil
    @StateObject private var presentation = GalleryVideoPresentationController()
    @State private var isScrubbing = false
    @State private var scrubPosition = 0.0
    @State private var volume = 1.0
    @State private var isMuted = false

    var body: some View {
        Group {
            if !item.videoIsPlayable {
                unsupportedView
            } else if let error = playback.errorMessage,
                      playback.represents(item) {
                ContentUnavailableView(
                    L10n.text("Can't play this video"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else {
                ZStack {
                    Color.appBackground
                    if let poster {
                        Image(nsImage: poster).resizable().aspectRatio(contentMode: .fit).accessibilityHidden(true)
                    }
                    GalleryVideoSurface(
                        player: playback.player,
                        presentationSize: videoPresentationSize,
                        presentation: presentation
                    )
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Spacer()
                            GalleryVideoCornerControls(
                                isPictureInPictureActive: presentation.isPictureInPictureActive,
                                pictureInPictureSupported: presentation.pictureInPictureSupported,
                                togglePictureInPicture: { presentation.togglePictureInPicture() },
                                toggleFullScreen: { presentation.toggleFullScreen() }
                            )
                        }
                        Spacer()
                        GalleryMediaTransportView(
                            item: item,
                            playback: playback,
                            isScrubbing: $isScrubbing,
                            scrubPosition: $scrubPosition,
                            volume: $volume,
                            isMuted: $isMuted,
                            compact: false
                        )
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                    }
                    .accessibilityIdentifier("louppe.gallery.video.controls")
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    presentation.toggleFullScreen()
                }
            }
        }
        .onAppear {
            playback.prepare(item, sourceAccess: sourceAccess)
            volume = Double(playback.player.volume)
            isMuted = playback.player.isMuted
        }
        .onChange(of: item.contentRevision) { playback.prepare(item, sourceAccess: sourceAccess) }
    }

    private var videoPresentationSize: CGSize {
        guard let size = item.videoDimensions,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            return CGSize(width: 16, height: 9)
        }
        return size
    }

    private var unsupportedView: some View {
        ContentUnavailableView(
            L10n.text("Video isn't supported"),
            systemImage: "film",
            description: Text(L10n.text("macOS can’t play this video format. You can still rate and export it — \(item.displayName)"))
        )
    }
}

/// One glass capsule from macOS 26, two bordered circles before.
struct GalleryVideoCornerControls: View {
    let isPictureInPictureActive: Bool
    let pictureInPictureSupported: Bool
    var style = GalleryVideoCornerButton.Style.native
    let togglePictureInPicture: () -> Void
    let toggleFullScreen: () -> Void

    var body: some View {
        if style == .capsule {
            buttons
                .padding(.horizontal, 4)
                .modifier(FloatingControlSurface(shape: Capsule()))
                .padding(12)
        } else {
            // 36-point slots: 4 + 8 points keep the visible circles about
            // 12 points from the edge and apart.
            buttons.padding(8)
        }
    }

    private var buttons: some View {
        HStack(spacing: style == .capsule ? 0 : 4) {
            GalleryVideoCornerButton(
                systemName: isPictureInPictureActive ? "pip.exit" : "pip.enter",
                help: isPictureInPictureActive
                    ? L10n.text("Close Picture in Picture")
                    : L10n.text("Picture in Picture"),
                style: style,
                action: togglePictureInPicture
            )
            .disabled(!pictureInPictureSupported)
            GalleryVideoCornerButton(
                systemName: "arrow.up.left.and.arrow.down.right",
                help: L10n.text("Toggle full screen"),
                style: style,
                action: toggleFullScreen
            )
        }
    }
}

/// One corner action. Both styles take clicks across a 36 × 36-point label.
struct GalleryVideoCornerButton: View {
    enum Style {
        /// macOS 26+: a plain segment of the shared glass capsule.
        case capsule
        /// Earlier systems: a bordered circle around the framed label.
        case bordered

        static var native: Style {
            if #available(macOS 26.0, *) { return .capsule }
            return .bordered
        }
    }

    let systemName: String
    let help: String
    var style = Style.native
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if style == .capsule {
                Button(action: action) { label }
                    .buttonStyle(.plain)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.bordered).buttonBorderShape(.circle)
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }

    private var label: some View {
        // Only the macOS 26 capsule animates the swapped glyph.
        Image(systemName: systemName)
            .contentTransition(style == .capsule ? .symbolEffect(.replace) : .identity)
            .animation(reduceMotion || style != .capsule ? nil : .default, value: systemName)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
    }
}
