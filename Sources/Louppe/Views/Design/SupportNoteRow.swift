import SwiftUI

/// The one-time support note at the foot of a clean finished job's result
/// panel: one line, its buttons and a ✕. No button is the default, so Return
/// never opens a payment page; none is purple, since none is the panel's
/// main action.
struct SupportNoteRow: View {
    static let dismissHitTarget: CGFloat = 36

    let kind: SupportNoteKind
    /// Store: opens the tip window.
    let openTip: () -> Void
    let dismiss: () -> Void
    let didAppear: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 8) {
            Divider()
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // Translated labels that don't fit side by side stack.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { actions }
                VStack(spacing: 6) { actions }
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .onAppear(perform: didAppear)
    }

    private var message: String {
        switch kind {
        case .tip: L10n.text("Louppe is free. Tips are optional and unlock nothing.")
        case .starOrTip: L10n.text("Louppe is free and open source. Stars and tips are optional.")
        }
    }

    @ViewBuilder
    private var actions: some View {
        Group {
            switch kind {
            case .tip:
                Button(L10n.text("Leave a Tip…"), action: openTip)
            case .starOrTip:
                Button(L10n.text("Star on GitHub")) { openURL(AppBuildInfo.sourceCodeURL) }
                #if !APP_STORE
                Button(L10n.text("Support Louppe")) { openURL(AppBuildInfo.directTipURL) }
                #endif
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(Color.primary)
        dismissButton
    }

    private var dismissButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(L10n.text("Hide This Note"))
        .accessibilityLabel(L10n.text("Hide This Note"))
        // A larger invisible hit area that doesn't grow the row.
        .background {
            Color.clear
                .frame(width: Self.dismissHitTarget, height: Self.dismissHitTarget)
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
        }
    }
}
