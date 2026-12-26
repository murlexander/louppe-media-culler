import SwiftUI

/// Everything about importing the Yes photos of one card: before, during and after. It is as tall
/// as what it says, and its main button is at the bottom, where the thumb was when it opened.
struct ImportSheet: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    let session: CardSession
    /// The photos in the grid while a filter is on.
    var shown: Set<String>?
    @AppStorage("import parts") private var parts = ImportParts.both
    @State private var free: Int64 = 0
    @State private var showsAlbums = false
    /// His answers to two questions that only some cards raise: see `Importer.job`.
    @State private var again = false
    @State private var rest = false
    @State private var heights: [Part: CGFloat] = [:]

    private enum Part { case header, middle, actions }

    private var importer: Importer { model.cards.importer }
    private var post: CardPost { CardPost(session, model: model) }
    private var jobs: [Importer.Job] { post.jobs(parts, again: again, rest: rest) }
    private var progress: Importer.Progress? { importer.progress(of: session) }
    private var outcome: Importer.Outcome? { importer.outcome(of: session) }
    /// Its list broke off, so the import waits for him to have it read once more.
    private var isCutShort: Bool { session.isConnected && session.isCutShort && !session.isComplete }
    private var height: CGFloat { max(220, heights.values.reduce(0, +)) }

    var body: some View {
        VStack(spacing: 0) {
            // The header and the buttons keep their height while the sheet grows towards a new one.
            header.fixedSize(horizontal: false, vertical: true).measured { heights[.header] = $0 }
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
                .fixedSize(horizontal: false, vertical: true)
                .measured { heights[.actions] = $0 }
        }
        .frame(idealHeight: height)
        .presentationDetents([.height(height)])
        // Something to read, so it stands on a plain ground as the album sheet does, not on glass over photos.
        .presentationBackground(Color(uiColor: .systemBackground))
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        .onAppear { free = importer.freeSpace() }
        .onChange(of: importer.outcome) {
            free = importer.freeSpace()
            if let outcome {
                let words = CardWords.ending(outcome, device: UIDevice.current.model)
                AccessibilityNotification.Announcement("\(words.title). \(words.details)").post()
            }
        }
        .onDisappear { importer.close(session) }
        .sheet(isPresented: $showsAlbums) { AlbumSheet(picks: post.assets, suggestedName: session.name) }
    }

    private var header: some View {
        ZStack {
            Text("Import").font(.headline).accessibilityAddTraits(.isHeader)
            HStack {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                Spacer()
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    @ViewBuilder private var actions: some View {
        let post = post, jobs = jobs
        VStack(spacing: 10) {
            if progress != nil {
                Button { importer.stop() } label: { wide("Stop") }.buttonStyle(.glass)
            } else if let outcome {
                let canGoOn = CardWords.ending(outcome, device: "").canGoOn && !jobs.isEmpty
                if !post.assets.isEmpty { album(post) }
                if canGoOn {
                    Button { dismiss() } label: { wide("Done") }.buttonStyle(.glass)
                    if isCutShort { readAgain }
                    Button { start() } label: { wide(outcome.end == .done ? "Try Again" : "Continue with \(jobs.count)") }
                        .buttonStyle(.glassProminent).tint(.louppeFilledAccent)
                        .disabled(post.block(jobs, free: free) != nil)
                } else {
                    Button { dismiss() } label: { wide("Done") }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
                }
            } else if jobs.isEmpty {
                if !post.assets.isEmpty { album(post) }
                Button { dismiss() } label: { wide("Done") }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
            } else {
                if isCutShort { readAgain }
                Button { start() } label: { wide("Import \(jobs.count)") }
                    .buttonStyle(.glassProminent).tint(.louppeFilledAccent)
                    .disabled(post.block(jobs, free: free) != nil)
                    .accessibilityIdentifier("import")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func album(_ post: CardPost) -> some View {
        Button { showsAlbums = true } label: { wide("Add \(post.assets.count) to Album") }.buttonStyle(.glass)
    }

    private var readAgain: some View {
        Button { session.open() } label: { wide("Read \(session.name) Again") }.buttonStyle(.glass).accessibilityIdentifier("read again")
    }

    private func wide(_ title: String) -> some View {
        Text(title).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6)
    }

    private func start() { importer.start(jobs, from: session) }

    // MARK: Before

    private var form: some View {
        let post = post, jobs = jobs, videos = jobs.count(where: \.shot.photo.isVideo), block = post.block(jobs, free: free)
        let still = Self.stillName(post), others = post.rest(parts)
        return VStack(alignment: .leading, spacing: 14) {
            // What stands in the way comes first, where large text shows it without scrolling.
            if block != nil { note(block, post) }
            if !jobs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(jobs, id: \.key) { LibraryImage(id: post.picture($0.shot), size: .tile(200)).frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 8)) }
                    }
                }
                .scrollIndicators(.hidden)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(CardWords.count(jobs.count - videos, videos)).font(.title3.weight(.semibold))
                    Text("\(CardWords.size(jobs.reduce(0) { $0 + $1.size })), and \(CardWords.size(free)) is free on this \(UIDevice.current.model)")
                        .foregroundStyle(Color.quiet).monospacedDigit()
                    if let shown, let words = Self.hidden(jobs.count { job in !shown.contains(job.shot.id) && !job.files.contains { shown.contains(CardPhoto.file($0.kind, of: job.shot.id)) } }, of: jobs.count) {
                        Text(words).foregroundStyle(Color.quiet)
                    }
                    if let words = Self.oneFile(jobs.map(\.shot).filter(post.isOneFile), of: jobs.count, still: still) { Text(words).foregroundStyle(Color.quiet) }
                    if let words = Self.bothFiles(post.bothFiles(jobs), of: jobs.count) { Text(words).foregroundStyle(Color.quiet) }
                    if let words = Self.second(post.seconds(jobs), of: jobs.count) { Text(words).foregroundStyle(Color.quiet) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import summary")
            }
            if post.hasPairs { pairs(still, isForOthers: post.hasExceptions(jobs)) }
            if !post.missing.isEmpty {
                question("Import \(CardWords.count(post.missing.count)) Again", $again, "again",
                         "Imported before, and Louppe Pocket can’t find them in Photos now. If they are hidden there, or outside the photos it may see, you will have them twice.")
            }
            if !others.isEmpty {
                question("Import the Other File of \(CardWords.count(others.count))", $rest, "rest",
                         "Only the RAW or only the \(still) was imported before. Photos can’t add a file to a photo it has, so the other file becomes a second photo.")
            }
            if block == nil { note(block, post) }
            if !post.assets.isEmpty, !jobs.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(post.assets.count == 1 ? "1 more is in your library already." : "\(post.assets.count) more are in your library already.")
                        .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { showsAlbums = true } label: { Text("Add to Album").frame(minHeight: 44).contentShape(.rect) }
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

    /// Of a pair with one file marked Yes, only that file comes, whatever is chosen for the others.
    static func oneFile(_ shots: [CardPhoto], of total: Int, still: String) -> String? {
        guard !shots.isEmpty else { return nil }
        let raws = shots.count { $0.raw != nil }
        let name = raws == shots.count ? "the RAW" : raws == 0 ? "the \(still)" : "one file"
        if total == 1 { return "Only \(name), because the other file is not marked Yes." }
        return "\(shots.count) of them with only \(name), because the other file is not marked Yes."
    }

    /// Of a pair with a mark on each file, both come, whatever is chosen for the others.
    static func bothFiles(_ count: Int, of total: Int) -> String? {
        if count == 0 { return nil }
        return total == 1 ? "With both files, because each has its own Yes." : "\(count) of them with both files, because each file has its own Yes."
    }

    /// The file that he marked Yes after the other one was imported.
    static func second(_ count: Int, of total: Int) -> String? {
        if count == 0 { return nil }
        if total == 1 { return "Its other file was imported before, so this one becomes a second photo." }
        return count == 1 ? "The other file of 1 of them was imported before, so it becomes a second photo." : "The other files of \(count) of them were imported before, so they become second photos."
    }

    /// One row for a choice he makes once. The size above follows it.
    /// It is about pairs marked as one photo. The lines above speak of the others.
    private func pairs(_ still: String, isForOthers: Bool) -> some View {
        let both = "RAW + \(still)", name = isForOthers ? "Other photos with a RAW and a \(still)" : "Photos with a RAW and a \(still)"
        return VStack(alignment: .leading, spacing: 8) {
            let choice = Picker(name, selection: $parts) {
                Text(both).tag(ImportParts.both)
                Text(still).tag(ImportParts.jpeg)
                Text("RAW").tag(ImportParts.raw)
            }
            if textSize.isAccessibilitySize {
                Text(name).font(.subheadline).foregroundStyle(Color.quiet)
                choice.pickerStyle(.menu).labelsHidden().frame(minHeight: 44)
            } else {
                Text(name).font(.subheadline).foregroundStyle(Color.quiet)
                choice.pickerStyle(.segmented).controlSize(.large)
            }
            Text(Self.explain(parts, still: still, card: session.name))
                .font(.footnote).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("parts note")
        }
    }

    /// What the camera wrote beside its RAWs.
    static func stillName(_ post: CardPost) -> String {
        let types = Set(post.picks.compactMap { post.session.shots[$0] }.filter(\.isPair).compactMap(\.still?.type))
        return !types.isEmpty && types.isSubset(of: ["hif", "heif", "heic"]) ? "HEIF" : "JPEG"
    }

    static func explain(_ parts: ImportParts, still: String, card: String) -> String {
        switch parts {
        case .both: "Each becomes one photo in your library, with both files inside."
        case .jpeg: "Only the \(still) is imported. The RAW stays on \(card) and can follow later, as a second photo."
        case .raw: "Only the RAW is imported. The \(still) stays on \(card) and can follow later, as a second photo."
        }
    }

    /// Something he has to decide, off until he says so, with what follows from it.
    private func question(_ title: String, _ answer: Binding<Bool>, _ identifier: String, _ consequence: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: answer).tint(.louppeFilledAccent).frame(minHeight: 44).accessibilityIdentifier(identifier)
            Text(consequence).font(.footnote).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemFill), in: .rect(cornerRadius: 12))
    }

    /// Why it cannot start, or what it will not do.
    @ViewBuilder private func note(_ block: CardPost.Block?, _ post: CardPost) -> some View {
        switch block {
        case .nothing:
            trouble("checkmark.circle", !post.missing.isEmpty ? "Every photo marked Yes was imported before." : post.assets.isEmpty ? "Nothing is marked Yes on \(session.name)." : "Every photo marked Yes is in your library.")
        case .listing:
            trouble("clock", "\(session.name) is still being read. The import can start when the list is complete, so that no pair loses a file.")
        case .cutShort(let why):
            trouble("exclamationmark.triangle", "\(why) The import waits until the list is complete, so that no pair loses a file.")
        case .busy(let other):
            trouble("clock", "Photos from \(other) are being imported. This card can follow when that has ended.")
        case .disconnected:
            trouble("cable.connector.slash", "\(session.name) is disconnected. Your marks are kept. Plug it in again to import.")
        case .space(let needed, let free):
            trouble("externaldrive.badge.exclamationmark", "This needs \(CardWords.size(needed)) and \(CardWords.size(free)) is free. Free some space or unmark some photos.")
        case nil:
            Text("Files are copied unchanged. Nothing on \(session.name) is changed or deleted.")
                .font(.footnote).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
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
            Text("\(progress.arrived) of \(progress.total)").font(.largeTitle.bold()).monospacedDigit().contentTransition(.numericText()).accessibilityIdentifier("arrived")
            ProgressView(value: Double(progress.bytes), total: Double(max(1, progress.totalBytes)))
            Text("\(CardWords.size(progress.bytes)) of \(CardWords.size(progress.totalBytes))").foregroundStyle(Color.quiet).monospacedDigit()
            Text(progress.isPaused ? "Paused while the app was in the background." : "Leave \(session.name) plugged in and Louppe Pocket open.")
                .font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    // MARK: After

    private func ended(_ outcome: Importer.Outcome) -> some View {
        let words = CardWords.ending(outcome, device: UIDevice.current.model), post = post
        return VStack(spacing: 10) {
            // Why it cannot go on yet, though the card is back. Not twice, if the import ended for that reason.
            if words.canGoOn, session.isConnected, !session.isComplete, outcome.end != .refused(session.problem ?? "") { note(post.block(jobs, free: free), post).padding(.bottom, 6) }
            Image(systemName: words.symbol).font(.system(size: 44)).foregroundStyle(words.canGoOn ? Color.quiet : .yes).accessibilityHidden(true)
            Text(words.title).font(.title2.bold()).multilineTextAlignment(.center).accessibilityIdentifier("ending")
            Text(words.details).foregroundStyle(Color.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ending details")
            if !words.canGoOn {
                Text("Nothing on \(outcome.card) was changed. You can unplug it.")
                    .font(.subheadline).foregroundStyle(Color.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("unplug")
            }
            if !outcome.failures.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Not Imported").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(outcome.failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.name)
                            Text(failure.reason).font(.subheadline).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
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

private extension View {
    /// Tells the height this view takes when nothing holds it back.
    func measured(_ height: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height($0) }
    }
}
