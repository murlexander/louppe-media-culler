import SwiftUI

/// Alex's letter: who makes Louppe and how to help. Return presses nothing,
/// so it never opens a payment page; Escape closes.
struct SupportLetterView: View {
    let letter: SupportLetter
    var route: SupportRoute = .current
    var openedSupportPage: () -> Void = {}
    var dontAskAgain: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(letter == .again ? L10n.text("Hey, it’s Alex again") : L10n.text("Hey, Alex here"))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(L10n.paragraph(paragraph))
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
                .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 480, alignment: .leading)
        .background(Color.appBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("louppe.supportLetter")
    }

    private var paragraphs: [String] {
        switch letter {
        case .release116:
            [L10n.text("Louppe 1.16 gets you to your best photos faster, most of all in big folders."),
             L10n.text("You can also choose straight from a camera on a cable, or pick out the photos from one place on a map."),
             L10n.text("Louppe for iPhone and iPad is coming in the next few weeks."),
             L10n.text("I make Louppe, and it’s free for everyone. If it saves you time, you can support my work.")]
        case .support:
            [L10n.text("I’m a photographer, and I made Louppe to pick the good photos quickly when there are too many."),
             L10n.text("It’s free for everyone, and it will stay that way. If it saves you time, you can support my work.")]
        case .again:
            [L10n.text("You’ve been using Louppe for a while now, so I hope it saves you time."),
             L10n.text("It’s still free. If you’d like to support my work, you can leave a tip.")]
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch route {
        case .tip:
            SheetActions {
                if letter == .again { dontAskAgainButton }
            } trailing: {
                closeButton
                SheetPrimaryButton(L10n.text("Leave a Tip…"), runsOnReturn: false) {
                    dismiss()
                    #if APP_STORE
                    openWindow(id: TipView.windowID)
                    #endif
                }
            }
        #if !APP_STORE
        case .direct:
            SheetActions {
                if letter == .again {
                    dontAskAgainButton
                } else {
                    Button(L10n.text("Star on GitHub")) { openURL(AppBuildInfo.sourceCodeURL) }
                }
            } trailing: {
                closeButton
                SheetPrimaryButton(L10n.text("Support Louppe"), runsOnReturn: false) {
                    dismiss()
                    openedSupportPage()
                    openURL(AppBuildInfo.directTipURL)
                }
            }
        #endif
        }
    }

    private var dontAskAgainButton: some View {
        Button(L10n.text("Don’t Ask Again")) {
            dontAskAgain()
            dismiss()
        }
    }

    private var closeButton: some View {
        SheetCancelButton(L10n.text("Close")) { dismiss() }
    }
}

/// Presents the letter due at this launch once Welcome has been quiet for a
/// second: no error, result, job, sheet or open panel. Opening anything first
/// leaves it for a later launch (`postponeSupportLetter`).
struct SupportLetterHosting: ViewModifier {
    @ObservedObject var store: SessionStore
    @ObservedObject var asks: SupportAsks
    /// The window has no sheet and no folder-opening error.
    let isWindowQuiet: Bool

    private var presentable: SupportLetter? {
        guard isWindowQuiet, asks.allows(.supportLetter), store.isWelcomeQuiet else { return nil }
        return asks.dueLetter
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.supportLetter) { letter in
                SupportLetterView(letter: letter, openedSupportPage: { asks.didOpenSupportPage() },
                                  dontAskAgain: { asks.endLetters() })
                    .onAppear { asks.letterDidAppear() }
            }
            .task(id: presentable) {
                guard let presentable else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                // An open panel is app-modal and attaches no sheet.
                guard store.isWelcomeQuiet, NSApp.modalWindow == nil else {
                    store.postponeSupportLetter()
                    return
                }
                store.supportLetter = presentable
            }
    }
}
