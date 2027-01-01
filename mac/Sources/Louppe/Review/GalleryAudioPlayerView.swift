import SwiftUI

/// Waveform and controls share AVPlayer with Gallery video and Grid playback.
struct GalleryAudioPlayerView: View {
    @Environment(\.mediaReadAccess) private var sourceAccess
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController
    @State private var waveform: AudioLevelAnalysis?
    @State private var waveformRevision: PhotoContentRevision?
    @State private var waveformLoadFailed = false
    @State private var isScrubbing = false
    @State private var scrubPosition = 0.0
    @State private var volume = 1.0
    @State private var isMuted = false

    var body: some View {
        Group {
            if !item.audioIsPlayable {
                unsupportedView
            } else if let error = playback.errorMessage,
                      playback.represents(item) {
                ContentUnavailableView(
                    L10n.text("Can't play this audio"),
                    systemImage: "waveform.badge.exclamationmark",
                    description: Text(error)
                )
            } else {
                VStack(spacing: 18) {
                    Group {
                        switch waveformPresentation {
                        case .levels(let waveform):
                            FollowsPlaybackClock(clock: playback.clock) {
                                AudioWaveformView(
                                    analysis: waveform,
                                    progress: playback.normalizedPlaybackPosition(in: item)
                                )
                            }
                        case .unavailable:
                            waveformNotice(L10n.text("Waveform unavailable"), symbol: "waveform.badge.exclamationmark")
                        case .defaultTrackOnly:
                            waveformNotice(L10n.text("Waveform covers the default audio track only"), symbol: "waveform")
                        case .preparing:
                            waveformNotice(L10n.text("Preparing waveform…"), symbol: nil)
                        }
                    }
                    .frame(maxWidth: 760, minHeight: 150, maxHeight: 240)
                    .padding(.horizontal, 36)
                    VStack(spacing: 5) {
                        Text(item.displayName)
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                        Text(MediaDurationFormat.display(playback.duration(of: item)))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    GalleryMediaTransportView(
                        item: item,
                        playback: playback,
                        isScrubbing: $isScrubbing,
                        scrubPosition: $scrubPosition,
                        volume: $volume,
                        isMuted: $isMuted,
                        compact: true
                    )
                        .frame(maxWidth: 560)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            playback.prepare(item, sourceAccess: sourceAccess)
            volume = Double(playback.player.volume)
            isMuted = playback.player.isMuted
        }
        .onChange(of: item.contentRevision) { playback.prepare(item, sourceAccess: sourceAccess) }
        .task(id: item.contentRevision) {
            let requestedRevision = item.contentRevision
            waveform = nil
            waveformLoadFailed = false
            waveformRevision = requestedRevision
            let loaded = await AudioLevelPipeline.shared.analysis(for: item, sourceAccess: sourceAccess)
            guard !Task.isCancelled,
                  waveformRevision == requestedRevision else { return }
            waveform = loaded
            waveformLoadFailed = loaded == nil
        }
    }

    private func waveformNotice(_ text: String, symbol: String?) -> some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var waveformPresentation: AudioLevelPresentation {
        let current = waveformRevision == item.contentRevision
        return .resolve(analysis: current ? waveform : nil, loadFailed: current && waveformLoadFailed,
                        playerHoldsItem: playback.represents(item), audibleSelection: playback.audibleSelection)
    }

    private var unsupportedView: some View {
        ContentUnavailableView(
            L10n.text("Audio isn't supported"),
            systemImage: "waveform.badge.exclamationmark",
            description: Text(L10n.text("macOS can’t play this audio format. You can still rate and export it — \(item.displayName)"))
        )
    }
}
