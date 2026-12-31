import SwiftUI

enum SupportSheet: Identifiable, Hashable {
    case letter(Letter), question
    /// `isAnswer`: he comes from the letter, which has said who asks.
    case tips(isAnswer: Bool)
    var id: Self { self }
}

/// Shows Alex's letter on a quiet Home screen, a second after everything has settled, and the tips when he asks
/// for them. The letter never comes with news, an import or a card, and never while he opens something. The
/// question about the counts follows the same rules, comes once, and moves a letter to the next visit.
struct SupportHosting: ViewModifier {
    @Environment(LouppeModel.self) private var model
    @Environment(Support.self) private var support
    @Environment(Counts.self) private var counts
    @Environment(Tips.self) private var tips
    @Environment(\.scenePhase) private var phase
    @Binding var sheet: SupportSheet?
    /// Home is on the screen, and not still the wait for it.
    let isHome: Bool
    /// He has gone somewhere from Home, or a sheet of Home is open.
    let isElsewhere: Bool

    private var isBusy: Bool {
        isElsewhere || sheet != nil || model.problem != nil || model.isUnsaved || !model.cards.sessions.isEmpty
            || model.cards.importer.progress != nil || model.cards.importer.interrupted != nil
    }
    private var isReady: Bool { phase == .active && isHome && !model.photos.isEmpty && !isBusy && (support.due != nil || counts.isDue) }

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet) { shown in
                switch shown {
                case .letter(let letter): LetterSheet(letter: letter, end: support.end) { sheet = .tips(isAnswer: true) }
                case .tips(let isAnswer): TipSheet(isAnswer: isAnswer)
                case .question: QuestionSheet()
                }
            }
            .onChange(of: isBusy, initial: true) { _, busy in if busy { postpone() } }
            .onChange(of: phase) { _, new in
                switch new {
                case .background: support.wentAway()
                case .active:
                    if support.cameBack() { counts.newVisit() }
                    // He came back to an open trip or card, which is no change of `isBusy`.
                    if isBusy { postpone() }
                default: break
                }
            }
            .task(id: isReady) {
                guard isReady else { return }
                // Someone who tipped on the Mac is known only once Apple has said so.
                if !counts.isDue { await tips.asked() }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                // The folder picker and iOS's own questions belong to other views.
                guard isReady, !Self.isCovered else { return postpone() }
                if counts.isDue {
                    support.postpone()
                    counts.showed()
                    sheet = .question
                } else if let letter = support.due {
                    support.showed()
                    sheet = .letter(letter)
                }
            }
    }

    private func postpone() {
        support.postpone()
        counts.postpone()
    }

    private static var isCovered: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains { $0.rootViewController?.presentedViewController != nil }
    }
}

private struct LetterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let letter: Letter
    let end: () -> Void
    let tip: () -> Void

    var body: some View {
        SupportPage {
            Text(letter == .first ? "Hey, Alex here" : "Hey, it’s Alex again").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            switch letter {
            case .first:
                Text("I’m a photographer, and I made Louppe to pick the good photos quickly when there are too many.")
                Text("It’s free, and it will stay that way. If it saves you time, you can support my work.")
            case .again:
                Text("I hope Louppe saves you time. If it does, you can support my work with a tip.")
            }
        } actions: {
            Button(action: tip) { wide("Leave a Tip") }.buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
            if letter == .again {
                Button { end(); dismiss() } label: { wide("Don’t Ask Again") }.buttonStyle(.bordered).tint(.primary)
            }
        }
    }
}

/// Asks once. Closing it is no answer, and nothing is sent without one. Neither answer stands out.
private struct QuestionSheet: View {
    @Environment(Counts.self) private var counts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SupportPage {
            Text("Share anonymous stats with Louppe?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Five counts, each sent once, with no photos or IDs. They tell me whether people find Louppe useful.")
            Text("You can change this under Support Louppe at the end of Home.").foregroundStyle(Color.quiet)
            Link("What’s Sent", destination: Self.explanation).frame(minHeight: 44)
        } actions: {
            Button { answer(true) } label: { wide("Share") }.buttonStyle(.bordered).tint(.primary)
            Button { answer(false) } label: { wide("Don’t Share") }.buttonStyle(.bordered).tint(.primary)
        }
    }

    static let explanation = URL(string: "https://louppe.eu/privacy/#iphone-ipad")!

    private func answer(_ share: Bool) {
        counts.isSharing = share
        dismiss()
    }
}

struct TipSheet: View {
    let isAnswer: Bool
    @Environment(Tips.self) private var tips
    @Environment(Counts.self) private var counts

    var body: some View {
        @Bindable var counts = counts
        SupportPage {
            Text(isAnswer ? "Leave a Tip" : "Hey, Alex here").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if !isAnswer { Text("I’m a photographer, and I made Louppe to pick the good photos quickly when there are too many. It’s free. If it saves you time, a tip supports my work.") }
            Text("A tip is paid once and unlocks nothing.").foregroundStyle(Color.quiet)
            switch tips.purchase {
            case .none, .running: EmptyView()
            case .pending: Text("Your tip is waiting for approval. Apple completes it after that.")
            case .completed: Text("Thank you! This helps me keep building Louppe.").font(.headline)
            case .failed(let words): Text("The tip did not go through. \(words)")
            }
            if case .failed(let words) = tips.offer { Text(words) }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Share Anonymous Stats", isOn: $counts.isSharing).tint(.louppeFilledAccent)
                Text("Five counts, each sent once, with no photos or IDs.").font(.footnote).foregroundStyle(Color.quiet)
            }
            // Apple asks for the second link in the app, and GeoNames for the credit.
            VStack(alignment: .leading, spacing: 0) {
                Link("Contact Alex", destination: URL(string: "mailto:alex@louppe.eu")!).frame(minHeight: 44)
                Link("Privacy Policy", destination: URL(string: "https://louppe.eu/privacy/")!).frame(minHeight: 44)
            }
            Text("Place names: GeoNames, CC BY 4.0").font(.footnote).foregroundStyle(Color.quiet)
        } actions: {
            switch tips.offer {
            case .loading: ProgressView().frame(maxWidth: .infinity, minHeight: 50)
            case .failed: Button { Task { await tips.load() } } label: { wide("Try Again") }.buttonStyle(.bordered).tint(.primary)
            case .ready(let offered):
                ForEach(offered) { tip in
                    Button { Task { await tips.buy(tip) } } label: {
                        HStack {
                            Text(tip.name)
                            Spacer(minLength: 12)
                            Text(tip.price).monospacedDigit()
                        }
                        .font(.headline).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered).tint(.primary)
                    .disabled(tips.purchase == .running || tips.purchase == .pending)
                }
            }
        }
        .task { await tips.load() }
        .onDisappear { tips.closed() }
        .onChange(of: tips.purchase) { _, new in
            if new == .completed { AccessibilityNotification.Announcement("Thank you! This helps me keep building Louppe.").post() }
        }
    }
}

/// As tall as what it says, with its buttons at the bottom, like the import sheet.
private struct SupportPage<Words: View, Actions: View>: View {
    @Environment(\.dismiss) private var dismiss
    var title = ""
    @ViewBuilder let words: Words
    @ViewBuilder let actions: Actions
    @State private var heights: [Int: CGFloat] = [:]

    private var height: CGFloat { max(220, heights.values.reduce(0, +)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) { words.fixedSize(horizontal: false, vertical: true) }
                        .padding(.horizontal, 20).padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .measured { heights[1] = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: heights[1])
                Spacer(minLength: 0)
                VStack(spacing: 10) { actions }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
                    .fixedSize(horizontal: false, vertical: true)
                    .measured { heights[2] = $0 }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction) } }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { heights[0] = $0 }
        }
        .frame(idealHeight: height)
        .buttonBorderShape(.capsule)
        .presentationDetents([.height(height)])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
    }
}

private func wide(_ title: String) -> some View {
    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6)
}
