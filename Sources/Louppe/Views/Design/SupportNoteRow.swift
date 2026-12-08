import SwiftUI

/// The one-time support note at the foot of a clean finished job's result
/// panel: one line, its buttons and the panel's round ✕. No button is the
/// default, so Return never opens a payment page; none is purple, since none
/// is the panel's main action. Small buttons and caption text keep it under
/// the result above the line.
struct SupportNoteRow: View {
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
            // Translated labels that don't fit side by side stack; the ✕
            // stays beside them, never on a row of its own.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions; hideButton }
                HStack(spacing: 8) {
                    VStack(spacing: 6) { actions }
                    hideButton
                }
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .onAppear(perform: didAppear)
    }

    private var message: String {
        switch kind {
        case .tip: L10n.paragraph(L10n.text("Louppe is free. Tips are optional and unlock nothing."))
        #if !APP_STORE
        case .starOrTip: L10n.paragraph(L10n.text("Louppe is free and open source. Stars and tips are optional."))
        #endif
        }
    }

    @ViewBuilder
    private var actions: some View {
        Group {
            switch kind {
            case .tip:
                Button(L10n.text("Leave a Tip…"), action: openTip)
            #if !APP_STORE
            case .starOrTip:
                Button(L10n.text("Star on GitHub")) { openURL(AppBuildInfo.sourceCodeURL) }
                Button(L10n.text("Support Louppe")) { openURL(AppBuildInfo.directTipURL) }
            #endif
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(Color.primary)
    }

    /// The panel's own ✕: same bezel, gray glyph and 36-point target.
    private var hideButton: some View {
        RoundCloseButton(title: L10n.text("Hide This Note"), action: dismiss)
    }
}
