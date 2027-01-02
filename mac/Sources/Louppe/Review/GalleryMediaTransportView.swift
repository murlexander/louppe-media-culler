import SwiftUI

/// One AVPlayer-backed transport for Gallery video and audio. Audio uses two
/// rows so the controls remain usable when the Gallery pane is narrow.
struct GalleryMediaTransportView: View {
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController
    @Binding var isScrubbing: Bool
    @Binding var scrubPosition: Double
    @Binding var volume: Double
    @Binding var isMuted: Bool
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                stackedTransport
            } else {
                ViewThatFits(in: .horizontal) {
                    wideTransport
                        .frame(minWidth: 540)
                    stackedTransport
                        .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 14)))
                }
            }
        }
    }

    private var wideTransport: some View {
        HStack(spacing: 6) {
            playbackControls
            timeline
            trailingControls
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .frame(height: 48)
        .modifier(FloatingControlSurface(shape: Capsule()))
    }

    private var stackedTransport: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                playbackControls
                Spacer(minLength: 0)
                trailingControls
            }
            .padding(.trailing, 8)
            timeline
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
    }

    private var timeline: some View {
        MediaTimeline(item: item, playback: playback, clock: playback.clock,
                      isScrubbing: $isScrubbing, scrubPosition: $scrubPosition)
    }

    private var playbackControls: some View {
        HStack(spacing: 0) {
            controlButton(systemName: "gobackward.15", help: L10n.text("Skip back 15 seconds")) {
                playback.seek(item, by: -15)
            }
            controlButton(
                systemName: playback.isPlaying ? "pause.fill" : "play.fill",
                help: playback.isPlaying ? L10n.text("Pause") : L10n.text("Play")
            ) {
                playback.toggle(item)
            }
            controlButton(systemName: "goforward.15", help: L10n.text("Skip forward 15 seconds")) {
                playback.seek(item, by: 15)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var trailingControls: some View {
        HStack(spacing: 0) {
            PlaybackSpeedMenu(playback: playback)
            MediaTracksButton(item: item, playback: playback)
            controlButton(
                systemName: isMuted || volume == 0
                    ? "speaker.slash.fill" : "speaker.wave.2.fill",
                help: isMuted ? L10n.text("Unmute") : L10n.text("Mute")
            ) {
                playback.player.isMuted.toggle()
                isMuted = playback.player.isMuted
            }
            Slider(value: chosenVolume, in: 0...1)
                .frame(minWidth: 44, maxWidth: compact ? 74 : 82)
                .padding(.leading, 4)
                .accessibilityLabel(L10n.text("Volume"))
        }
    }

    /// Only the slider writes here. A new player view copies the player's volume
    /// into `volume`, and that must not turn muted sound back on.
    private var chosenVolume: Binding<Double> {
        Binding(
            get: { volume },
            set: { value in
                volume = value
                playback.player.volume = Float(value)
                if value > 0, playback.player.isMuted {
                    playback.player.isMuted = false
                    isMuted = false
                }
            }
        )
    }

    private func controlButton(
        systemName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Redraws its content as playback moves, and nothing around it.
struct FollowsPlaybackClock<Content: View>: View {
    @ObservedObject var clock: PlaybackClock
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The time and the slider change 20 times a second. Each is an overlay on a
/// placeholder of its size, because a change in the row itself makes SwiftUI
/// lay out the whole window again.
private struct MediaTimeline: View {
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController
    @ObservedObject var clock: PlaybackClock
    @Binding var isScrubbing: Bool
    @Binding var scrubPosition: Double

    private var duration: Double { playback.duration(of: item) ?? 0 }

    private var displayedTime: Double {
        isScrubbing ? scrubPosition * duration : clock.seconds
    }

    private var timelineValue: Binding<Double> {
        Binding(
            get: {
                isScrubbing
                    ? scrubPosition
                    : playback.normalizedPlaybackPosition(in: item)
            },
            set: { value in
                // Reading `scrubPosition` back gives the old value until the next redraw.
                let position = min(max(value, 0), 1)
                scrubPosition = position
                if isScrubbing {
                    playback.scrub(item, to: position * duration)
                } else {
                    playback.seek(item, to: position * duration)
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            // Every digit is as wide as a zero, so only a new digit resizes this.
            Text(String(MediaDurationFormat.display(displayedTime).map { $0.isNumber ? "0" : $0 }))
                .frame(minWidth: 42, alignment: .trailing)
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(MediaDurationFormat.display(displayedTime))
                        .accessibilityHidden(true)
                }
                .font(.caption.monospacedDigit())
            SliderSpace().overlay {
                Slider(
                    value: timelineValue,
                    in: 0...1,
                    onEditingChanged: { editing in
                        if editing {
                            scrubPosition = playback.normalizedPlaybackPosition(in: item)
                        } else {
                            playback.endScrub(item)
                        }
                        isScrubbing = editing
                    }
                )
                .disabled(duration <= 0)
                .onDisappear {
                    // A key can switch views in the middle of a drag.
                    playback.endScrub(item)
                    isScrubbing = false
                }
                .accessibilityLabel(L10n.text("Timeline"))
                .accessibilityValue(L10n.text("\(MediaDurationFormat.accessibility(displayedTime)) of \(MediaDurationFormat.accessibility(playback.duration(of: item)))"))
            }
            Text(MediaDurationFormat.display(playback.duration(of: item)))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 42, alignment: .leading)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct SliderSpace: View {
    var body: some View { Slider(value: .constant(0)).hidden() }
}
