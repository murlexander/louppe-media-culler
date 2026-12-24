import SwiftUI
import UniformTypeIdentifiers

/// The top of the Home screen: what is plugged in, or how to plug something in.
struct CardsSection: View {
    @Environment(PocketModel.self) private var model
    let open: (CardSession) -> Void

    private var cards: CardCenter { model.cards }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Card or Camera").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let cut = cards.importer.interrupted { interrupted(cut) }
            if let progress = cards.importer.progress { ImportLine(progress: progress) }
            ForEach(cards.sessions) { session in
                Button { open(session) } label: { CardRow(session: session, picks: model.picks(in: Set(session.shots.keys)).count) }
                    .buttonStyle(.plain)
            }
            if cards.sessions.isEmpty { nothing }
            ChooseFolderButton(open: open)
        }
    }

    @ViewBuilder private var nothing: some View {
        switch cards.access {
        case .unknown:
            VStack(alignment: .leading, spacing: 10) {
                Text(cards.hasNoAnswer ? "iOS did not answer the request for access." : "Choose photos before you import them. iOS asks once for access to cameras and card readers.")
                    .foregroundStyle(Color.quiet)
                Button(cards.hasNoAnswer ? "Try Again" : "Allow Access") { Task { await cards.askForAccess() } }
                    .buttonStyle(.glassProminent).tint(.louppeFilledAccent).disabled(cards.isAsking)
            }
        case .denied:
            VStack(alignment: .leading, spacing: 10) {
                Text("Louppe Pocket has no access to cameras and card readers. Allow Camera in Settings. A folder on a drive works without it.").foregroundStyle(Color.quiet)
                SettingsButton()
            }
        case .restricted:
            Text("This device does not allow apps to read cameras and card readers. A folder on a drive may still work.").foregroundStyle(Color.quiet)
        case .allowed:
            Text("Plug in a card reader or a camera. It appears here by itself.").foregroundStyle(Color.quiet)
        }
    }

    private func interrupted(_ cut: Importer.Outcome) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(CardWords.interrupted(cut)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("OK") { cards.importer.readInterruption() }.buttonStyle(.glass)
        }
        .accessibilityIdentifier("interrupted")
    }
}

struct CardRow: View {
    let session: CardSession
    let picks: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: session.isCamera ? "camera" : "sdcard").font(.title2).foregroundStyle(Color.louppeAccent).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.name).font(.headline)
                Text(CardWords.state(session.state, photos: session.photos.count - session.videoCount, videos: session.videoCount))
                    .font(.subheadline).foregroundStyle(Color.quiet).monospacedDigit()
            }
            Spacer(minLength: 8)
            if session.state == .listing || session.state == .waiting { ProgressView() }
            if picks > 0 { Text("\(picks) Yes").font(.subheadline).foregroundStyle(Color.yes).monospacedDigit() }
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("card")
    }
}

/// For drives and cards that iOS shows only in Files.
struct ChooseFolderButton: View {
    @Environment(PocketModel.self) private var model
    let open: (CardSession) -> Void
    @State private var isChoosing = false
    @State private var problem: String?

    var body: some View {
        Button("Choose Folder", systemImage: "folder") { isChoosing = true }
            .buttonStyle(.glass)
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): open(model.cards.open(folder: folder))
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .alert("Folder Not Opened", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { } message: { Text(problem ?? "") }
    }
}

/// An import underway, wherever its sheet is not.
struct ImportLine: View {
    let progress: Importer.Progress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(progress.isPaused ? "Import paused" : "Importing \(min(progress.arrived + 1, progress.total)) of \(progress.total)").monospacedDigit()
            ProgressView(value: Double(progress.bytes), total: Double(max(1, progress.totalBytes)))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("importing")
    }
}
