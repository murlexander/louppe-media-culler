import SwiftUI

enum SupportSheet: Identifiable, Hashable {
    case letter(Letter), tips
    var id: Self { self }
}

/// Shows Alex's letter on a quiet Home screen, a second after everything has settled, and the tips when he asks
/// for them. The letter never comes with news, an import or a card, and never while he opens something.
struct SupportHosting: ViewModifier {
    @Environment(PocketModel.self) private var model
    @Environment(Support.self) private var support
    @Environment(\.scenePhase) private var phase
    @Binding var sheet: SupportSheet?
    /// He has gone somewhere from Home, or a sheet of Home is open.
    let isElsewhere: Bool

    private var isBusy: Bool {
        isElsewhere || sheet != nil || model.problem != nil || model.isUnsaved || !model.cards.sessions.isEmpty
            || model.cards.importer.progress != nil || model.cards.importer.interrupted != nil
    }
    private var isReady: Bool { phase == .active && model.isLoaded && !model.photos.isEmpty && !isBusy && support.due != nil }

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet) { shown in
                switch shown {
                case .letter(let letter): LetterSheet(letter: letter, end: support.end) { sheet = .tips }
                case .tips: TipSheet()
                }
            }
            .onChange(of: isBusy, initial: true) { _, busy in if busy { support.postpone() } }
            .onChange(of: phase) { _, new in
                switch new {
                case .background: support.wentAway()
                case .active: support.cameBack()
                default: break
                }
            }
            .task(id: isReady) {
                guard isReady else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                // The folder picker and iOS's own questions belong to other views.
                guard isReady, let letter = support.due, !Self.isCovered else { return support.postpone() }
                support.showed()
                sheet = .letter(letter)
            }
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
                Text("I’m a photographer, and I make Louppe. It’s free for everyone, and it will stay that way.")
                Text("If you like it, you can help me keep building it.")
            case .again:
                Text("You’ve been using Louppe for a while now, so I hope it’s useful.")
                Text("It’s still free. If you’d like to help me keep building it, you can leave a tip.")
            }
        } actions: {
            Button(action: tip) { wide("Leave a Tip") }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
            if letter == .again {
                Button { end(); dismiss() } label: { wide("Don’t Ask Again") }.buttonStyle(.glass)
            }
        }
    }
}

struct TipSheet: View {
    @Environment(Tips.self) private var tips

    var body: some View {
        SupportPage(title: "Support Louppe") {
            Text("I make Louppe, and it’s free for everyone. Tips help me keep building it.")
            Text("A tip is a one-time purchase and doesn’t unlock anything.").foregroundStyle(Color.quiet)
            switch tips.purchase {
            case .none, .running: EmptyView()
            case .pending: Text("Your tip is waiting for approval. Apple completes it after that.")
            case .completed: Text("Thank you! This helps me keep building Louppe.").font(.headline)
            case .failed(let words): Text("The tip did not go through. \(words)")
            }
            if case .failed(let words) = tips.offer { Text(words) }
            // Apple asks for the second link in the app, and GeoNames for the credit.
            VStack(alignment: .leading, spacing: 0) {
                Link("Contact Alex", destination: URL(string: "mailto:a@alex-markin.com")!).frame(minHeight: 44)
                Link("Privacy Policy", destination: URL(string: "https://louppe.eu/privacy/")!).frame(minHeight: 44)
            }
            Text("Place names: GeoNames, CC BY 4.0").font(.footnote).foregroundStyle(Color.quiet)
        } actions: {
            switch tips.offer {
            case .loading: ProgressView().frame(maxWidth: .infinity, minHeight: 50)
            case .failed: Button { Task { await tips.load() } } label: { wide("Try Again") }.buttonStyle(.glass)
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
                    .buttonStyle(.glass)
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { heights[0] = $0 }
        }
        .frame(idealHeight: height)
        .presentationDetents([.height(height)])
        .presentationBackground(Color(uiColor: .systemBackground))
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
    }
}

private func wide(_ title: String) -> some View {
    Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6)
}
