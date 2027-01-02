import SwiftUI

/// The player bar's speed button. Its text is the current speed.
struct PlaybackSpeedMenu: View {
    @ObservedObject var playback: VideoPlaybackController

    var body: some View {
        Menu {
            Picker(L10n.text("Playback speed"), selection: Binding(
                get: { playback.playbackRate },
                set: { playback.setPlaybackRate($0) }
            )) {
                ForEach(VideoPlaybackController.availablePlaybackRates, id: \.self) { rate in
                    Text(verbatim: label(rate)).tag(rate)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(verbatim: label(playback.playbackRate))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(playback.playbackRate == 1 ? Color.primary : Color.louppeAccent)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(L10n.text("Playback speed"))
        .accessibilityLabel(L10n.text("Playback speed"))
        .accessibilityValue(label(playback.playbackRate))
    }

    private func label(_ rate: Double) -> String {
        rate.rounded() == rate ? "\(Int(rate))×" : "\(rate)×"
    }
}
