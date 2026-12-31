import SwiftUI
import UniformTypeIdentifiers

/// The top of the Home screen: what is plugged in, and the way to a folder.
struct CardsSection: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.openURL) private var openURL
    let open: (CardSession) -> Void
    @State private var isHelping = false

    private var cards: CardCenter { model.cards }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Card or Camera").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { isHelping = true } label: { Image(systemName: "questionmark.circle").font(.title3).frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect).pointed(.rect(cornerRadius: 10, style: .continuous)) }
                    .foregroundStyle(Color.quiet)
                    .accessibilityLabel("Camera Not Showing")
            }
            .sheet(isPresented: $isHelping) { CameraHelp() }
            if let cut = cards.importer.interrupted { interrupted(cut) }
            ImportUnderway()
            // A folder needs no permission, and must not hide that a camera does.
            if cards.sessions.allSatisfy(\.isFolder) { nothing }
            // Counted once for all of the ways to lay it out, and also under a grid, at every mark there.
            let posts = cards.sessions.map { CardPost($0, model: model) }
            // The last is for large text, and for more devices than fit beside each other. A long name is cut
            // before the button goes under it.
            ViewThatFits(in: .horizontal) {
                ForEach([16, 12, 8], id: \.self) { padding in
                    HStack(spacing: 8) {
                        access(padding)
                        devices(posts).frame(idealWidth: 150)
                        ChooseFolderButton(padding: padding, open: open).fixedSize()
                    }
                    .moves(with: cards.sessions.map { "\($0.id) \($0.state) \($0.photos.count)" } + cards.waiting.map(\.id))
                    // As wide as the page: a row that grew from its middle threw the button to the left when a card came.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 10) {
                    access(16, wraps: true)
                    devices(posts)
                    ChooseFolderButton(open: open)
                }
            }
        }
        // At the largest sizes this section alone filled the first screen, with the trips out of sight.
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    @ViewBuilder private func devices(_ posts: [CardPost]) -> some View {
        ForEach(posts, id: \.session.id) { post in
            let session = post.session
            Button { open(session) } label: { CardPill(session: session, picks: post.open.count, imported: post.assets.count) }
                .buttonStyle(.plain)
                .reached { open(session) }
        }
        ForEach(cards.waiting) { DrivePill(drive: $0, open: open) }
    }

    @ViewBuilder private var nothing: some View {
        switch cards.access {
        case .unknown:
            if cards.hasNoAnswer { Text("iOS did not answer the request for access.").foregroundStyle(Color.quiet) }
        case .denied:
            Text("Camera access is off in Settings.").foregroundStyle(Color.quiet)
        case .restricted:
            Text("This device does not allow apps to read cameras and card readers.").foregroundStyle(Color.quiet)
        case .allowed:
            EmptyView()
        }
    }

    /// The way to let the app read cameras and cards, in the row of Choose Folder.
    @ViewBuilder private func access(_ padding: CGFloat, wraps: Bool = false) -> some View {
        if cards.sessions.allSatisfy(\.isFolder) {
            switch cards.access {
            case .unknown:
                Button(cards.hasNoAnswer ? "Try Again" : "Connect Camera or Card") { Task { await cards.askForAccess() } }
                    .buttonStyle(HomeButton(padding: padding, height: 50, wraps: wraps)).disabled(cards.isAsking)
            case .denied: Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.buttonStyle(HomeButton(padding: padding, height: 50, wraps: wraps))
            case .restricted, .allowed: EmptyView()
            }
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
    @Environment(LouppeModel.self) private var model
    var body: some View { if let progress = model.cards.importer.progress { ImportLine(progress: progress) } }
}

/// What is plugged in. It is the one thing on the Home screen that was not there a moment ago, so it is
/// filled with the app's color, and as wide as what it says. One that was pulled out or can't be read is not.
struct CardPill: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let session: CardSession
    /// Marked Yes and still to import.
    let picks: Int
    var imported = 0

    var body: some View {
        HStack(spacing: 8) {
            // Large text needs the width more than the pill needs a picture.
            if isReading { ProgressView().controlSize(.small).tint(.white).frame(width: 24) } else if !textSize.isAccessibilitySize {
                Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(session.name).font(.subheadline.weight(.semibold))
                Text(words).font(.caption).monospacedDigit()
            }
            .lineLimit(textSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.85)
        }
        .asPill(isUsable: isUsable)
        .accessibilityIdentifier("card")
    }

    private var isReading: Bool { session.state == .listing || session.state == .waiting }
    private var isUsable: Bool { if isReading { true } else { session.state == .open } }

    private var words: String {
        // Why it can't be read takes more room, and stands where a tap leads.
        if case .closed = session.state { return "Can’t be read" }
        if session.state == .open, picks > 0 { return "\(picks) to import" }
        if session.state == .open, imported > 0 { return "\(imported) imported" }
        return CardWords.state(session.state, session.photos.count, isSlow: session.isSlow)
    }

    private var symbol: String {
        switch session.state {
        case .disconnected: "cable.connector.slash"
        case .closed: "exclamationmark.triangle"
        default: session.isCamera ? "camera" : "sdcard"
        }
    }
}

/// A drive that iOS shows only in Files. It opens iOS’s own picker, where he chooses the drive itself.
private struct DrivePill: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    let drive: Drive
    let open: (CardSession) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                if !textSize.isAccessibilitySize { Image(systemName: "externaldrive").font(.body.weight(.medium)).frame(width: 24).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(drive.name).font(.subheadline.weight(.semibold))
                    Text("Choose in Files").font(.caption)
                }
                .lineLimit(textSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.85)
            }
            .asPill(isUsable: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("drive")
        .reached(open: choose)
        .modifier(FolderChoosing(isChoosing: $isChoosing, drive: drive, open: open))
    }

    private func choose() { FolderChoosing.begin($isChoosing, in: model, on: drive, then: open) }
}

private extension View {
    /// Filled with the app’s color while it can be used.
    func asPill(isUsable: Bool) -> some View {
        foregroundStyle(isUsable ? AnyShapeStyle(.white) : AnyShapeStyle(Color.quiet))
            .padding(.leading, 14).padding(.trailing, 20).padding(.vertical, 6)
            .frame(minHeight: 50)
            .glassEffect(.regular.tint(isUsable ? .louppeFilledAccent : nil).interactive(), in: .capsule)
            .contentShape(.capsule)
            .pointed(.capsule)
            .accessibilityElement(children: .combine)
    }
}

/// For drives and cards that iOS shows only in Files.
struct ChooseFolderButton: View {
    @Environment(LouppeModel.self) private var model
    var padding: CGFloat = 16
    let open: (CardSession) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button("Choose Folder", systemImage: "folder", action: choose)
            .buttonStyle(HomeButton(padding: padding, height: 50))
            .reached(open: choose)
            .modifier(FolderChoosing(isChoosing: $isChoosing, open: open))
    }

    private func choose() { FolderChoosing.begin($isChoosing, in: model, then: open) }
}

/// iOS's own picker for a folder.
struct FolderChoosing: ViewModifier {
    @Environment(LouppeModel.self) private var model
    @Binding var isChoosing: Bool
    var drive: Drive?
    let open: (CardSession) -> Void
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): open(model.cards.open(folder: folder, on: drive))
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .alert("Folder Not Opened", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { } message: { Text(problem ?? "") }
    }

    static func begin(_ isChoosing: Binding<Bool>, in model: LouppeModel, on drive: Drive? = nil, then open: (CardSession) -> Void) {
        if let folder = scripted { open(model.cards.open(folder: folder, on: drive)) } else { isChoosing.wrappedValue = true }
    }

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
            Text(progress.isPaused ? "Import paused" : "Importing \(min(progress.arrived + 1, progress.total)) of \(progress.total)").rolls(with: progress.arrived)
            ProgressView(value: Double(progress.bytes), total: Double(max(1, progress.totalBytes))).moves(with: progress.bytes)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("importing")
    }
}
