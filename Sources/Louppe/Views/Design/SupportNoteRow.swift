import SwiftUI

/// The one-time support note at the foot of a clean finished job's result
/// panel: one line and its buttons, with no ✕ of its own. It shows once, and
/// closing the panel retires it. No button is the default, so Return never
/// opens a payment page. Caption text and small buttons with secondary
/// labels keep it an aside under the result above the line.
struct SupportNoteRow: View {
    let kind: SupportNoteKind
    /// Store: opens the tip window.
    let openTip: () -> Void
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
                HStack(spacing: 8) { actions }
                VStack(spacing: 6) { actions }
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
        case .starOrTip: L10n.paragraph(L10n.text("Louppe is free and open source. Tips are optional."))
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
        // Primary labels: secondary fell below 3:1 on dark glass, and the
        // default tint would make a second purple action beside Show in Finder.
        .tint(Color.primary)
    }
}
