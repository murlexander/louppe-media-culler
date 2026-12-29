import SwiftUI

/// In place of the grid while a card has nothing to show.
struct CardEmpty: View {
    let session: CardSession
    /// Goes to the grid of another card.
    let show: (CardSession) -> Void

    /// A camera in a mode for remote control or for its maker's app opens like any other, and lists nothing.
    private var nothing: String {
        if let words = CardWords.foreign(session.foreign) { return words }
        guard session.isCamera, let guide = CameraGuide.find(session.maker, session.name), let mode = guide.mode else { return "\(session.name) holds none that Louppe can read." }
        return "\(session.name) shares none. If it holds some, set \(mode.setting) to \(mode.value) on the camera and plug it in again."
    }

    var body: some View {
        switch session.state {
        case .waiting, .listing:
            ContentUnavailableView { ProgressView() } description: { Text(session.isSlow ? "Still reading the list of \(session.name). A full card may take minutes." : "Looking for photos on \(session.name)").foregroundStyle(Color.quiet) }
        case .open:
            ContentUnavailableView("No Photos or Videos", systemImage: "sdcard", description: Text(nothing).foregroundStyle(Color.quiet))
        case .disconnected:
            ContentUnavailableView {
                Label("Disconnected", systemImage: "cable.connector.slash")
            } description: {
                Text(session.isFolder ? "Plug \(session.name) in and choose the folder again." : "Plug \(session.name) in again.").foregroundStyle(Color.quiet)
            } actions: { if session.isFolder { ChooseFolderButton { if $0 !== session { show($0) } } } }
        case .closed(let why):
            ContentUnavailableView {
                Label("Can’t Open \(session.name)", systemImage: "exclamationmark.triangle")
            } description: { Text(why).foregroundStyle(Color.quiet) } actions: { Button("Try Again") { session.open() }.buttonStyle(.glass).controlSize(.large) }
        }
    }
}

/// For a folder whose drive was pulled out: iOS does not say when it is back, so he chooses it again. The
/// open grid goes on with the same photos, and gives way to the grid of any other folder.
struct ReplaceFolderButton: View {
    let session: CardSession
    let show: (CardSession) -> Void
    @State private var chosen: CardSession?

    private var next: CardSession.Successor? { chosen.map(session.successor) }

    var body: some View {
        Group { if chosen == nil { ChooseFolderButton { chosen = $0 } } else { ProgressView() } }
            .onChange(of: next, initial: true) {
                guard let next, next != .unknown, let chosen else { return }
                self.chosen = nil
                if next == .other { show(chosen) }
            }
    }
}

/// Above the grid when something is wrong with the card, though its photos are there.
struct CardBanner: View {
    let session: CardSession
    let show: (CardSession) -> Void

    var body: some View {
        if let text {
            HStack(spacing: 10) {
                Label(text, systemImage: session.isConnected ? "exclamationmark.triangle" : "cable.connector.slash")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !session.isConnected, session.isFolder { ReplaceFolderButton(session: session, show: show) }
                if session.isConnected, session.isCutShort { Button("Try Again") { session.open() }.buttonStyle(.glass).controlSize(.large) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("card banner")
        }
    }

    private var text: String? {
        if !session.isConnected { return "Disconnected. Your marks are kept." }
        // A file that can't be read has a sign on its tile. This says that the rest is not held up by it.
        let unread = session.shots.values.count(where: \.isUnread)
        if unread > 0, session.problem == (unread == 1 ? "1 file can’t be read." : "\(unread) files can’t be read.") {
            return unread == 1 ? "1 file can’t be read. The import leaves it out." : "\(unread) files can’t be read. The import leaves them out."
        }
        return session.problem
    }
}

/// What is special about a photo: only in iCloud, imported already, not readable, or on a card that is gone.
struct PhotoStatus: View {
    @Environment(LouppeModel.self) private var model
    let id: String

    var body: some View {
        if CardPhoto.isOnCard(id) {
            if let file { Text(file).accessibilityIdentifier("file") }
            if model.cards.isGone(CardPhoto.shot(of: id)) {
                Label("Disconnected", systemImage: "cable.connector.slash").accessibilityIdentifier("disconnected")
            } else if CardPictures.shared.unreadable.contains(id) {
                Label("Can’t be read", systemImage: "exclamationmark.triangle").accessibilityIdentifier("unreadable")
            } else if model.isImported(id) {
                Label("In Photos", systemImage: GridCell.importedSymbol).accessibilityIdentifier("in Photos")
            }
        } else {
            CloudLabel(id: id)
        }
    }

    /// Which file of a pair this is, or which one a mixed pair is marked Yes for.
    private var file: String? {
        let shot = CardPhoto.shot(of: id)
        guard let pair = model.cards.sessions.lazy.compactMap({ $0.shots[shot] }).first else { return nil }
        if let kind = CardPhoto.kind(of: id) { return pair.fileName(kind) }
        return model.decisions.onlyYes(of: id).map { "Only the \(pair.fileName($0)) is marked Yes" }
    }
}
