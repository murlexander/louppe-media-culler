import SwiftUI

/// Everything about importing the Yes photos of one card: before, during and after. It is as tall
/// as what it says, and its main button is at the bottom, where the thumb was when it opened.
struct ImportSheet: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let session: CardSession
    /// The photos in the grid while a filter is on.
    var shown: Set<String>?
    /// Told how many marks were cleared.
    let cleared: (Int) -> Void
    /// Goes to the grid of another folder, chosen in place of one whose drive is gone.
    let show: (CardSession) -> Void
    @State private var free: Int64 = 0
    @State private var showsAlbums = false
    /// What went into an album from here.
    @State private var added: String?
    /// His answers to two questions that only some cards raise: see `Importer.job`.
    @State private var again = false
    @State private var rest = false
    /// Kept for the next card. What it does stands under the switch, where there is something to guess.
    @AppStorage("guess location") private var guesses = false
    @State private var search = PlaceSearch()
    @State private var heights: [Part: CGFloat] = [:]

    private enum Part { case header, middle, actions }

    private var importer: Importer { model.cards.importer }
    private var post: CardPost { CardPost(session, model: model) }
    /// The list goes over every pick, so each part of the sheet makes it once.
    private func jobs(_ post: CardPost) -> [Importer.Job] { post.jobs(again: again, rest: rest) }
    /// Before, during and after.
    private var stage: Int { progress != nil ? 1 : outcome != nil ? 2 : 0 }
    private var progress: Importer.Progress? { importer.progress(of: session) }
    private var outcome: Importer.Outcome? { importer.outcome(of: session) }
    /// Its list broke off, so the import waits for him to have it read once more.
    private var isCutShort: Bool { session.isConnected && session.isCutShort && !session.isComplete }
    private var height: CGFloat { max(220, heights.values.reduce(0, +)) }

    var body: some View {
        NavigationStack {
            page
                .navigationTitle("Import").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction) } }
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { heights[.header] = $0 }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .frame(idealHeight: height)
        .moves(with: stage).moves(with: again).moves(with: rest).moves(with: search.found.places.isEmpty)
        // On glass they are plain fills, not glass again.
        .buttonBorderShape(.capsule)
        .presentationDetents([.height(height)])
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .onAppear { free = importer.freeSpace(); importer.told(session) }
        .onChange(of: session.knowsAllFiles ? session.revision : nil, initial: true) { if session.knowsAllFiles { search.look(for: session, in: model) } }
        // He may have made room in Settings meanwhile.
        .onChange(of: phase) { if phase == .active { free = importer.freeSpace() } }
        .onChange(of: importer.outcome) {
            free = importer.freeSpace()
            if let outcome {
                importer.told(session)
                AccessibilityNotification.Announcement(CardWords.ending(outcome, device: UIDevice.current.model).line).post()
            }
        }
        .onDisappear { importer.close(session) }
        .sheet(isPresented: $showsAlbums) { AlbumSheet(picks: post.assets, suggestedName: post.days) { words in
            showsAlbums = false
            added = words
            AccessibilityNotification.Announcement(words).post()
        } }
    }

    private var page: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    if let progress { running(progress) } else if let outcome { ended(outcome) } else { form }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
                .frame(maxWidth: .infinity)
                .measured { heights[.middle] = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: heights[.middle])
            Spacer(minLength: 0)
            actions
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
                // They keep their height while the sheet grows towards a new one.
                .fixedSize(horizontal: false, vertical: true)
                .measured { heights[.actions] = $0 }
        }
    }

    @ViewBuilder private var actions: some View {
        let post = post, jobs = jobs(post)
        VStack(spacing: 10) {
            if let added { Text(added).foregroundStyle(Color.quietOnGlass).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("added to album") }
            if let progress {
                Button { importer.stop() } label: { wide(progress.isStopping ? "Stopping" : "Stop") }.buttonStyle(.bordered).tint(.primary).disabled(progress.isStopping)
            } else if let outcome {
                if !post.assets.isEmpty { imported(post) }
                if !jobs.isEmpty {
                    Button { dismiss() } label: { wide("Done") }.buttonStyle(.bordered).tint(.primary)
                    wayBack
                    // After an import that brought everything, these were marked since.
                    Button { start() } label: { wide(outcome.left == 0 ? "Import \(jobs.count)" : outcome.end == .done ? "Try Again" : "Continue with \(jobs.count)") }
                        .buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
                        .disabled(post.block(jobs, free: free) != nil)
                } else {
                    Button { dismiss() } label: { wide("Done") }.buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
                }
            } else if jobs.isEmpty {
                if !post.assets.isEmpty { imported(post) }
                Button { dismiss() } label: { wide("Done") }.buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
            } else {
                wayBack
                Button { start() } label: { wide("Import \(jobs.count)") }.keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
                    .disabled(post.block(jobs, free: free) != nil)
                    .accessibilityIdentifier("import")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// What is left to do with the photos in the library, side by side where the text has room.
    @ViewBuilder private func imported(_ post: CardPost) -> some View {
        let marks = post.settled
        if marks.isEmpty { album(post) } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { album(post); clear(marks) }
                VStack(spacing: 10) { album(post); clear(marks) }
            }
        }
    }

    /// Counted as the grid counts them. The photos in the library lose their Yes as well.
    /// Without marks there is nothing left to say here, so the sheet closes.
    private func clear(_ marks: [String]) -> some View {
        let count = Decisions.names(marks, in: Set(session.photos.map(\.id))).count
        return Button {
            model.clear(marks)
            cleared(count)
            dismiss()
        } label: { wide(count == 1 ? "Clear 1 Mark" : "Clear \(count) Marks") }.buttonStyle(.bordered).tint(.primary).accessibilityIdentifier("clear marks")
    }

    private func album(_ post: CardPost) -> some View {
        Button { showsAlbums = true } label: { wide("Add \(post.assets.count) to Album") }.buttonStyle(.bordered).tint(.primary)
    }

    /// To a card that the import waits for, where that takes a tap.
    @ViewBuilder private var wayBack: some View {
        if isCutShort { Button { session.open() } label: { wide("Read \(session.name) Again") }.buttonStyle(.bordered).tint(.primary).accessibilityIdentifier("read again") }
        if !session.isConnected, session.isFolder { ReplaceFolderButton(session: session, show: show) }
    }

    private func wide(_ title: String) -> some View {
        Text(title).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6)
    }

    private func start() { importer.start(jobs(post), from: session, search: guesses ? search : nil) }

    // MARK: Before

    private var form: some View {
        let post = post, jobs = jobs(post), block = post.block(jobs, free: free)
        let others = post.rest
        return VStack(alignment: .leading, spacing: 14) {
            // What stands in the way comes first, where large text shows it without scrolling.
            if block != nil { note(block, post) }
            if !jobs.isEmpty {
                ScrollView(.horizontal) {
                    // A thousand photos may be marked, and each picture here is read from the card.
                    LazyHStack(spacing: 3) {
                        ForEach(jobs, id: \.key) { LibraryImage(id: post.picture($0.shot), size: .tile(200)).frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 8)) }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: 52)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(CardWords.count(jobs.count)).font(.title3.weight(.semibold))
                    Text("\(CardWords.size(jobs.reduce(0) { $0 + $1.size })), \(CardWords.size(free)) free")
                        .foregroundStyle(Color.quietOnGlass).monospacedDigit()
                    if let shown, let words = Self.hidden(jobs.count { job in !shown.contains(job.shot.id) && !job.files.contains { shown.contains(CardPhoto.file($0.kind, of: job.shot.id)) } }, of: jobs.count) {
                        Text(words).foregroundStyle(Color.quietOnGlass)
                    }
                    if let words = Self.second(post.seconds(jobs), of: jobs.count) { Text(words).foregroundStyle(Color.quietOnGlass) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import summary")
            }
            if let words = guess(jobs) { question("Guess Location", $guesses, "guess location", words) }
            if !post.missing.isEmpty {
                question("Import \(CardWords.count(post.missing.count)) again", $again, "again",
                         "Not found in Photos now. If they are hidden there, or not shared with Louppe, you will have them twice.")
            }
            if !others.isEmpty {
                question("Import the other file of \(CardWords.count(others.count))", $rest, "rest",
                         others.count == 1 ? "It becomes a second photo in your library." : "They become second photos in your library.")
            }
            if let words = CardWords.foreign(session.foreign) { Text(words).foregroundStyle(Color.quietOnGlass).accessibilityIdentifier("foreign") }
            if block == nil { note(block, post) }
            if !post.assets.isEmpty, !jobs.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(post.assets.count == 1 ? "1 more is in your library already." : "\(post.assets.count) more are in your library already.")
                        .foregroundStyle(Color.quietOnGlass).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { showsAlbums = true } label: { Text("Add to Album").frame(minHeight: 44).contentShape(.rect).pointed(.rect(cornerRadius: 10, style: .continuous)) }
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// An import brings every photo marked Yes, and not only those the filter leaves in the grid.
    static func hidden(_ count: Int, of total: Int) -> String? {
        if count == 0 { return nil }
        return count < total ? "The filter hides \(count) of them in the grid." : total == 1 ? "The filter hides it in the grid." : "The filter hides all of them in the grid."
    }

    /// The file that he marked Yes after the other one was imported.
    static func second(_ count: Int, of total: Int) -> String? {
        if count == 0 { return nil }
        if total == 1 { return "Its other file was imported before, so this one becomes a second photo." }
        return count == 1 ? "The other file of 1 of them was imported before, so it becomes a second photo." : "The other files of \(count.formatted()) of them were imported before, so they become second photos."
    }

    /// What the guess can do for these photos, or nil if that is nothing.
    private func guess(_ jobs: [Importer.Job]) -> String? {
        let found = search.found, ids = jobs.map(\.shot.id).filter { found.places[$0] != nil }
        return ids.isEmpty ? nil : CardWords.guess(ids.count, of: jobs.count, towns: ids.compactMap { found.towns[$0] })
    }

    /// Something he has to decide, off until he says so, with what follows from it.
    private func question(_ title: String, _ answer: Binding<Bool>, _ identifier: String, _ consequence: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: answer).tint(.louppeFilledAccent).frame(minHeight: 44).accessibilityIdentifier(identifier)
            Text(consequence).font(.footnote).foregroundStyle(Color.quietOnGlass).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 12))
    }

    /// Why it cannot start.
    @ViewBuilder private func note(_ block: CardPost.Block?, _ post: CardPost) -> some View {
        switch block {
        case .nothing:
            // Of a pair with one file there, the question about the other says it.
            if post.rest.isEmpty { trouble("checkmark.circle", !post.missing.isEmpty ? "Every photo marked Yes was imported before." : post.assets.isEmpty ? "Nothing is marked Yes on \(session.name)." : "Every photo marked Yes is in your library.") }
        case .listing:
            trouble("clock", "\(session.name) is still being read. The import can start when the list is complete.")
        case .cutShort(let why):
            trouble("exclamationmark.triangle", "\(why) The import waits until the list is complete.")
        case .busy(let other):
            trouble("clock", "Photos from \(other) are being imported. This card can follow when that has ended.")
        case .disconnected:
            trouble("cable.connector.slash", "\(session.name) is disconnected. Your marks are kept. " + (session.isFolder ? "Plug it in and choose the folder again to import." : "Plug it in again to import."))
        case .space(let needed, let free):
            trouble("externaldrive.badge.exclamationmark", "This needs \(CardWords.size(needed)) and \(CardWords.size(free)) is free. Free some space or unmark some photos.")
        case nil:
            EmptyView()
        }
    }

    private func trouble(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 12))
            .accessibilityIdentifier("import note")
    }

    // MARK: During

    private func running(_ progress: Importer.Progress) -> some View {
        VStack(spacing: 12) {
            Text("\(progress.arrived) of \(progress.total)").font(.largeTitle.bold()).rolls(with: progress.arrived).accessibilityIdentifier("arrived")
            ProgressView(value: Double(progress.bytes), total: Double(max(1, progress.totalBytes))).moves(with: progress.bytes)
            Text("\(CardWords.size(progress.bytes)) of \(CardWords.size(progress.totalBytes))").foregroundStyle(Color.quietOnGlass).monospacedDigit()
            Text(progress.isPaused ? "Paused while the app was in the background." : "Keep \(session.name) plugged in.")
                .font(.subheadline).foregroundStyle(Color.quietOnGlass).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    // MARK: After

    private func ended(_ outcome: Importer.Outcome) -> some View {
        let words = CardWords.ending(outcome, device: UIDevice.current.model), post = post
        return VStack(spacing: 10) {
            // Why it cannot go on yet. Not twice, if the import ended for that reason.
            let jobs = jobs(post)
            if !jobs.isEmpty, let block = post.block(jobs, free: free), !block.isSaid(by: outcome.end) { note(block, post).padding(.bottom, 6) }
            DrawnSymbol(name: words.symbol).font(.system(size: 44)).foregroundStyle(words.canGoOn ? Color.quietOnGlass : .yes).accessibilityHidden(true)
            Text(words.title).font(.title2.bold()).multilineTextAlignment(.center).accessibilityIdentifier("ending")
            Text(words.details).foregroundStyle(Color.quietOnGlass).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ending details")
            if !outcome.failures.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Not Imported").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(outcome.failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.name)
                            Text(failure.reason).font(.subheadline).foregroundStyle(Color.quietOnGlass).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 12))
                .padding(.top, 6)
            }
        }
        .padding(.top, 4)
    }
}

extension View {
    /// Tells the height this view takes when nothing holds it back.
    func measured(_ height: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height($0) }
    }
}
