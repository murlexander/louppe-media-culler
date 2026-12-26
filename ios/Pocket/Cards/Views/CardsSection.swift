import SwiftUI
import UniformTypeIdentifiers

/// The top of the Home screen: what is plugged in, and the way to a folder.
struct CardsSection: View {
    @Environment(PocketModel.self) private var model
    let open: (CardSession) -> Void
    @State private var isHelping = false

    private var cards: CardCenter { model.cards }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Card or Camera").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { isHelping = true } label: { Image(systemName: "questionmark.circle").font(.title3).frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect) }
                    .foregroundStyle(Color.quiet)
                    .accessibilityLabel("Camera Not Showing")
            }
            .sheet(isPresented: $isHelping) { CameraHelp() }
            if let cut = cards.importer.interrupted { interrupted(cut) }
            ImportUnderway()
            ForEach(cards.sessions) { session in
                let post = CardPost(session, model: model)
                Button { open(session) } label: { CardRow(session: session, picks: post.open.count, imported: post.assets.count) }
                    .buttonStyle(.plain)
            }
            // A folder needs no permission, and must not hide that a camera does.
            if cards.sessions.allSatisfy(\.isFolder) { nothing }
            ChooseFolderButton(open: open)
        }
        // At the largest sizes this section alone filled the first screen, with the trips out of sight.
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    @ViewBuilder private var nothing: some View {
        switch cards.access {
        case .unknown:
            VStack(alignment: .leading, spacing: 10) {
                if cards.hasNoAnswer { Text("iOS did not answer the request for access.").foregroundStyle(Color.quiet) }
                Button(cards.hasNoAnswer ? "Try Again" : "Allow Access") { Task { await cards.askForAccess() } }
                    .buttonStyle(.glassProminent).tint(.louppeFilledAccent).controlSize(.large).disabled(cards.isAsking)
            }
        case .denied:
            VStack(alignment: .leading, spacing: 10) {
                Text("Camera access is off in Settings.").foregroundStyle(Color.quiet)
                SettingsButton().controlSize(.large)
            }
        case .restricted:
            Text("This device does not allow apps to read cameras and card readers.").foregroundStyle(Color.quiet)
        case .allowed:
            EmptyView()
        }
    }

    private func interrupted(_ cut: Importer.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(CardWords.interrupted(cut), systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            Button("OK") { cards.importer.readInterruption() }.buttonStyle(.glass).controlSize(.large)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("interrupted")
    }
}

/// Stands apart, so that the picks of every card are not counted again with every bit of an import.
private struct ImportUnderway: View {
    @Environment(PocketModel.self) private var model
    var body: some View { if let progress = model.cards.importer.progress { ImportLine(progress: progress) } }
}

/// What is plugged in. It is the one thing on the Home screen that was not there a moment ago, so
/// it stands on the app's colour.
struct CardRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let session: CardSession
    /// Marked Yes and still to import.
    let picks: Int
    var imported = 0

    var body: some View {
        HStack(spacing: 12) {
            // Large text needs the width more than the row needs a picture.
            if !textSize.isAccessibilitySize { Image(systemName: symbol).font(.title2).foregroundStyle(Color.louppeAccent).frame(width: 36).accessibilityHidden(true) }
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.name).font(.headline)
                    Text(CardWords.state(session.state, photos: session.photos.count - session.videoCount, videos: session.videoCount, isSlow: session.isSlow))
                        .font(.subheadline).foregroundStyle(Color.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                if session.state == .listing || session.state == .waiting { ProgressView() }
                if picks > 0 {
                    Text("\(picks) to import").font(.subheadline.weight(.semibold)).foregroundStyle(Color.yes).monospacedDigit()
                } else if imported > 0 {
                    Text("\(imported) imported").font(.subheadline).foregroundStyle(Color.quiet).monospacedDigit()
                }
            }
            if textSize.isAccessibilitySize { Spacer(minLength: 0) }
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.quiet).accessibilityHidden(true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(minHeight: 68)
        .background(Color.louppeAccent.opacity(0.14), in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("card")
    }

    private var symbol: String {
        switch session.state {
        case .disconnected: "cable.connector.slash"
        case .closed: "exclamationmark.triangle"
        default: session.isCamera ? "camera" : "sdcard"
        }
    }
}

/// For drives and cards that iOS shows only in Files.
struct ChooseFolderButton: View {
    @Environment(PocketModel.self) private var model
    let open: (CardSession) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var isChoosing = false
    @State private var problem: String?

    var body: some View {
        // Large text makes the button tall enough by itself.
        Button("Choose Folder", systemImage: "folder") { if let folder = Self.scripted { open(model.cards.open(folder: folder)) } else { isChoosing = true } }
            .buttonStyle(.glass).controlSize(textSize.isAccessibilitySize ? .regular : .large)
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): open(model.cards.open(folder: folder))
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .alert("Folder Not Opened", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { } message: { Text(problem ?? "") }
    }
}

extension ChooseFolderButton {
    /// For tests, which cannot use iOS's own picker: `POCKET_CHOOSE` is the folder that a tap chooses.
    private static var scripted: URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment["POCKET_CHOOSE"].map { URL(fileURLWithPath: $0) }
        #else
        nil
        #endif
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
