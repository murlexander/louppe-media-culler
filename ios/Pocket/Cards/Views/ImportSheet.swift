import SwiftUI

/// Everything about importing the Yes photos of one card: before, during and after.
struct ImportSheet: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: CardSession
    @AppStorage("import parts") private var parts = ImportParts.both
    @State private var free: Int64 = 0
    @State private var showsAlbums = false

    private var importer: Importer { model.cards.importer }
    private var post: CardPost { CardPost(session, model: model) }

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
        let post = post, videos = post.open.count(where: \.photo.isVideo)
        return Form {
            Section {
                LabeledContent("Marked Yes", value: CardWords.count(post.open.count - videos, videos))
                if !post.assets.isEmpty { LabeledContent("Imported before", value: "\(post.assets.count)") }
                LabeledContent("Size", value: CardWords.size(post.bytes(parts)))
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
            Section {
                Button("Import \(post.open.count)") { start() }
                    .font(.headline).frame(maxWidth: .infinity)
                    .disabled(post.block(parts, free: free) != nil)
                    .accessibilityIdentifier("import")
                if !post.assets.isEmpty { album }
            } footer: { footer(post.block(parts, free: free)) }
        }
    }

    @ViewBuilder private func footer(_ block: CardPost.Block?) -> some View {
        switch block {
        case .nothing: Text("Every photo marked Yes is in your library.")
        case .disconnected: Text("\(session.name) is disconnected. Plug it in again to import.")
        case .busy(let other): Text("Photos from \(other) are being imported. This card can follow when that has ended.")
        case .space(let needed, let free): Text("This needs \(CardWords.size(needed)) and \(CardWords.size(free)) is free. Free some space or unmark some photos.")
        case nil: Text("Files are copied unchanged. Nothing on \(session.name) is changed or deleted.")
        }
    }

    private var album: some View { Button("Add \(post.assets.count) to Album") { showsAlbums = true } }

    private func start() { importer.start(post.open, parts: parts, from: session) }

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
        let words = CardWords.ending(outcome, device: UIDevice.current.model), post = post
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
                if words.canGoOn, !post.open.isEmpty {
                    Button(outcome.end == .done ? "Try Again" : "Continue with \(post.open.count)") { start() }.disabled(post.block(parts, free: free) != nil)
                }
                if !post.assets.isEmpty { album }
                Button("Done") { dismiss() }
            }
        }
    }
}
