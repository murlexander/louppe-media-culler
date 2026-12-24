import SwiftUI

/// Everything about importing the Yes photos of one card: before, during and after.
struct ImportSheet: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: CardSession
    @AppStorage("import parts") private var parts = ImportParts.both
    @State private var free: Int64 = 0
    @State private var showsAlbums = false
    @State private var again = false
    @State private var rest = false

    private var importer: Importer { model.cards.importer }
    private var post: CardPost { CardPost(session, model: model) }
    private var jobs: [Importer.Job] { post.jobs(parts, again: again, rest: rest) }

    var body: some View {
        NavigationStack {
            Group {
                if let progress = importer.progress(of: session) { running(progress) } else if let outcome = importer.outcome(of: session) { ended(outcome) } else { form }
            }
            .navigationTitle("Import").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.large])
        .onAppear { free = importer.freeSpace() }
        .onChange(of: importer.outcome) { free = importer.freeSpace() }
        .onDisappear { importer.close(session) }
        .sheet(isPresented: $showsAlbums) { AlbumSheet(picks: post.assets, suggestedName: session.name) }
    }

    // MARK: Before

    private var form: some View {
        let post = post, jobs = jobs, videos = post.open.count(where: \.photo.isVideo), others = post.rest(parts)
        return Form {
            Section {
                LabeledContent("Marked Yes", value: CardWords.count(post.open.count - videos, videos))
                if !post.assets.isEmpty { LabeledContent("Imported before", value: "\(post.assets.count)") }
                LabeledContent("Size", value: CardWords.size(jobs.reduce(0) { $0 + $1.size }))
                LabeledContent("Free on this \(UIDevice.current.model)", value: CardWords.size(free))
            }
            if post.hasPairs {
                Section {
                    Picker("Photos with a RAW and a JPEG", selection: $parts) {
                        Text("RAW and JPEG").tag(ImportParts.both)
                        Text("JPEG only").tag(ImportParts.jpeg)
                        Text("RAW only").tag(ImportParts.raw)
                    }
                    .pickerStyle(.inline).labelsHidden()
                } header: { Text("Photos with a RAW and a JPEG") } footer: {
                    Text("Together they are one photo in your library. HEIF counts as JPEG here. Photos with a single file are imported as they are.")
                }
            }
            if !post.missing.isEmpty {
                Section { Toggle("Import \(CardWords.count(post.missing.count)) Again", isOn: $again).accessibilityIdentifier("again") } footer: {
                    Text("Imported before, but Louppe Pocket can’t find them in Photos now. They may be deleted, hidden or outside the photos you allow it to see. If they are still there, you will have them twice.")
                }
            }
            if !others.isEmpty {
                Section { Toggle("Import the Other File of \(CardWords.count(others.count))", isOn: $rest).accessibilityIdentifier("rest") } footer: {
                    Text("Only the RAW or only the JPEG was imported before. Photos can’t add a file to a photo it has, so the other file becomes a second photo.")
                }
            }
            Section {
                Button("Import \(jobs.count)") { start() }
                    .font(.headline).frame(maxWidth: .infinity)
                    .disabled(post.block(jobs, free: free) != nil)
                    .accessibilityIdentifier("import")
                tryAgain
                if !post.assets.isEmpty { album }
            } footer: { footer(post.block(jobs, free: free)) }
        }
    }

    @ViewBuilder private func footer(_ block: CardPost.Block?) -> some View {
        switch block {
        case .nothing: Text(post.missing.isEmpty ? "Every photo marked Yes is in your library." : "Every photo marked Yes was imported before.")
        case .disconnected: Text("\(session.name) is disconnected. Plug it in again to import.")
        case .listing: Text("\(session.name) is still being read. The import can start when the list is complete, so that no pair loses a file.")
        case .cutShort(let why): Text("\(why) The import waits until the list is complete, so that no pair loses a file.")
        case .busy(let other): Text("Photos from \(other) are being imported. This card can follow when that has ended.")
        case .space(let needed, let free): Text("This needs \(CardWords.size(needed)) and \(CardWords.size(free)) is free. Free some space or unmark some photos.")
        case nil: Text("Files are copied unchanged. Nothing on \(session.name) is changed or deleted.")
        }
    }

    @ViewBuilder private var tryAgain: some View {
        if session.isConnected, session.isCutShort, !session.isComplete { Button("Read \(session.name) Again") { session.open() }.accessibilityIdentifier("read again") }
    }

    private var album: some View { Button("Add \(post.assets.count) to Album") { showsAlbums = true } }

    private func start() { importer.start(jobs, from: session) }

    // MARK: During

    private func running(_ progress: Importer.Progress) -> some View {
        VStack(spacing: 18) {
            Spacer()
            Text("\(progress.arrived) of \(progress.total)").font(.largeTitle.bold()).monospacedDigit().contentTransition(.numericText()).accessibilityIdentifier("arrived")
            ProgressView(value: Double(progress.bytes), total: Double(max(1, progress.totalBytes)))
            Text("\(CardWords.size(progress.bytes)) of \(CardWords.size(progress.totalBytes))").foregroundStyle(Color.quiet).monospacedDigit()
            Text(progress.isPaused ? "Paused while the app was in the background." : "Leave \(session.name) plugged in and Louppe Pocket open.").foregroundStyle(Color.quiet).multilineTextAlignment(.center)
            Spacer()
            Button("Stop", role: .cancel) { importer.stop() }.buttonStyle(.glass).controlSize(.large)
        }
        .padding(24)
    }

    // MARK: After

    private func ended(_ outcome: Importer.Outcome) -> some View {
        let words = CardWords.ending(outcome, device: UIDevice.current.model), post = post, jobs = jobs
        return List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: words.symbol).font(.system(size: 44)).foregroundStyle(Color.quiet).accessibilityHidden(true)
                    Text(words.title).font(.title2.bold()).multilineTextAlignment(.center).accessibilityIdentifier("ending")
                    Text(words.details).foregroundStyle(Color.quiet).multilineTextAlignment(.center).accessibilityIdentifier("ending details")
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            if !outcome.failures.isEmpty {
                Section("Not Imported") {
                    ForEach(outcome.failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.name)
                            Text(failure.reason).font(.subheadline).foregroundStyle(Color.quiet)
                        }
                    }
                }
            }
            Section {
                if words.canGoOn, !jobs.isEmpty {
                    Button(outcome.end == .done ? "Try Again" : "Continue with \(jobs.count)") { start() }.disabled(post.block(jobs, free: free) != nil)
                    tryAgain
                }
                if !post.assets.isEmpty { album }
                Button("Done") { dismiss() }
            } footer: { if words.canGoOn, session.isConnected, !session.isComplete { footer(post.block(jobs, free: free)) } }
        }
    }
}
