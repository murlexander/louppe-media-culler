import SwiftUI

/// Share, and while the files are being made, how far that is, with Cancel in the same place.
struct ShareButton: View {
    @Environment(LouppeModel.self) private var model
    let count: Int
    let action: () -> Void

    var body: some View {
        let progress = model.sharing.progress, shown = progress?.isShown == true ? progress : nil
        Button {
            // The second tap of two is not meant for Cancel, which was not there yet.
            if shown != nil { model.sharing.cancel() } else if progress == nil { action() }
        } label: {
            Label { Text(shown == nil ? "Share" : "Cancel") } icon: {
                Image(systemName: "square.and.arrow.up").opacity(shown == nil ? 1 : 0)
                    .overlay { if let shown { ring(shown.done / Double(shown.total)) } }
                    .moves(with: shown)
            }
        }
        .background { Anchor(sharing: model.sharing) }
        // A bar of iOS drops an accessibility value.
        .accessibilityLabel(shown.map { "Cancel sharing, \(Int($0.done)) of \($0.total)" } ?? (count > 1 ? "Share, " + CardWords.count(count) : "Share"))
        .accessibilityIdentifier("share")
    }

    private func ring(_ part: Double) -> some View {
        Gauge(value: min(1, part)) {} currentValueLabel: { Image(systemName: "stop.fill") }
            .gaugeStyle(.accessoryCircularCapacity)
            .fixedSize()
            .scaleEffect(0.5)
            .frame(width: 30, height: 30)
    }

    private struct Anchor: UIViewRepresentable {
        let sharing: Sharing

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            sharing.anchor(view)
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}
