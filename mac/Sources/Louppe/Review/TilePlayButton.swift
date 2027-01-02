import SwiftUI

/// Play over an audio or video tile.
struct TilePlayButton: View {
    let item: PhotoItem
    let isPlaying: Bool
    let toggle: () -> Void

    var body: some View {
        let title = isPlaying
            ? L10n.text("Pause \(L10n.label(item.mediaKind.singularLabel))")
            : L10n.text("Play \(L10n.label(item.mediaKind.singularLabel))")
        let symbol = Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .frame(width: 24, height: 24)
        Group {
            if #available(macOS 26.0, *) {
                // No fixed ink: glass sets its label's appearance from the
                // frame behind it, so Play reads over white frames too.
                Button(action: toggle) { symbol }
                    .buttonStyle(.glass)
            } else {
                Button(action: toggle) { symbol.foregroundStyle(.white) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .tint(isPlaying ? Color.louppeFilledAccent : Color(nsColor: .darkGray))
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(title)
        .accessibilityLabel(title)
    }
}
