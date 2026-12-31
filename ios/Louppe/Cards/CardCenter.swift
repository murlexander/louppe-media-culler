import Foundation
import Observation

/// The cards and cameras that are plugged in, and whether iOS lets the app see them.
@MainActor @Observable final class CardCenter {
    /// iOS’s permission for cameras and card readers. A folder chosen by hand needs none.
    enum Access: String { case unknown, denied, restricted, allowed }

    private(set) var access = Access.unknown
    private(set) var isAsking = false
    /// iOS was asked for permission and gave no answer.
    private(set) var hasNoAnswer = false
    private(set) var sessions: [CardSession] = []
    let importer: Importer
    private let drives = Drives()
    /// Drives that Louppe can’t open by itself, once it is clear that no other way leads to them.
    private var closed: [Drive] = []
    /// Those of them that are still there, and not open.
    var waiting: [Drive] { closed.filter { drive in drives.all.contains(drive) && !sessions.contains { $0.isConnected && !$0.isClosed && ($0.drive?.id == drive.id || $0.name == drive.name) } } }
    /// Where the choice below is remembered.
    static let separateKey = "raw and jpeg separately"
    private static let accessKey = "camera access"
    /// RAW and JPEG of the same shot are shown as two photos, unless he chose otherwise. One choice for all cards.
    var isSeparate = true {
        didSet { for session in sessions { session.isSeparate = isSeparate } }
    }
    /// Told which files the shots of every card have.
    @ObservationIgnored var listed: ([CardPhoto]) -> Void = { _ in }

    @ObservationIgnored private let finder: (any CardFinder)?
    @ObservationIgnored private var began: ContinuousClock.Instant?
    private var isStarted: Bool { began != nil }
    @ObservationIgnored private let pictures: CardPictures
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(finder: (any CardFinder)? = nil, importer: Importer, pictures: CardPictures = .shared) {
        (self.finder, self.importer, self.pictures) = (finder, importer, pictures)
    }

    /// What he chose, and what iOS last said about cameras, so that Home need not wait for its answer.
    func recall(from defaults: UserDefaults = .standard) {
        if let chosen = defaults.object(forKey: Self.separateKey) as? Bool { isSeparate = chosen }
        if !isStarted, let last = defaults.string(forKey: Self.accessKey).flatMap(Access.init) { access = last }
    }

    /// Looks for cards and cameras from now on.
    func start() {
        guard !isStarted else { return }
        began = .now
        finder?.start(center: self)
        // Without a finder this is a test of something else.
        guard finder != nil else { return }
        drives.arrived = { [weak self] drive, folder in
            guard let self else { return }
            closed.removeAll { $0.id == drive.id }
            closed.append(drive)
            // `ICDeviceBrowser` was first, or he was.
            if let folder, waiting.contains(drive) { open(folder: folder, on: drive) }
        }
        drives.start()
    }

    /// Returns once a card that was plugged in before the start of the app is here. iOS names it about a tenth of a second
    /// after the search began (X-T50, 90 to 125 ms), and never says that there is none.
    func looked() async {
        await Launch.firstFrame()
        let end = (began ?? .now) + .milliseconds(250)
        while sessions.isEmpty, access == .allowed, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func session(_ id: String) -> CardSession? { sessions.first { $0.id == id } }

    /// Whether this shot was on a card that is no longer plugged in.
    func isGone(_ shot: String) -> Bool {
        let holders = sessions.filter { $0.shots[shot] != nil }
        return !holders.isEmpty && holders.allSatisfy { !$0.isConnected }
    }

    // MARK: Permission

    func accessChanged(_ new: Access) {
        if access != new { access = new }
        UserDefaults.standard.set(new.rawValue, forKey: Self.accessKey)
        hasNoAnswer = false
        if new == .allowed { for session in sessions { session.open() } }
    }

    func askForAccess() async {
        guard !isAsking else { return }
        isAsking = true
        hasNoAnswer = false
        start()
        await finder?.askForAccess()
        isAsking = false
        hasNoAnswer = access == .unknown
    }

    /// Permission may have changed in Settings.
    func cameBack() { if isStarted { finder?.cameBack() } }

    // MARK: Coming and going

    /// Something was plugged in. Reading its list starts at once, if it may.
    @discardableResult
    func connect(_ card: any Card, needsAccess: Bool = false) -> CardSession {
        // A grid that waits for a card without a shot to know it by goes on with the next card of that name.
        if !needsAccess || access == .allowed, let old = sessions.first(where: { $0.state == .disconnected && $0.isShown && $0.shots.isEmpty && $0.name == card.name && $0.isFolder == card.isFolder }) {
            old.reconnect(card)
            return old
        }
        let session = CardSession(card, pictures: pictures)
        session.isSeparate = isSeparate
        session.listed = { [weak self] in self?.listed($0) }
        session.found = { [weak self, weak session] in
            guard let self, let session else { return }
            if session.state == .disconnected { rejoin(session); forget() } else { match(session) }
        }
        sessions.append(session)
        if !needsAccess || access == .allowed { session.open() }
        Task { await pictures.trim() }
        return session
    }

    func disconnect(_ card: any Card) {
        guard let session = sessions.first(where: { $0.card === card }) else { return }
        session.disconnect()
        Task { await pictures.trim() }
    }

    /// A folder chosen by hand. iOS says nothing when its drive is pulled out, so it is looked at.
    /// `drive` is the one he tapped, or the one it was found on again.
    @discardableResult
    func open(folder: URL, on drive: Drive? = nil) -> CardSession {
        // The same folder chosen twice is one card.
        if let open = sessions.first(where: { $0.isConnected && (($0.card as? LoggedCard)?.inner as? FolderCard)?.isAt(folder) == true }) { return open }
        let session = connect(LoggedCard(FolderCard(folder)))
        // Once iOS lets it in, which it does from there on.
        session.drive = drives.remember(folder, meant: drive)
        if watch == nil {
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    for card in sessions.compactMap(\.card) where !card.isPresent { disconnect(card) }
                    // Nothing is left to look at until he chooses a folder again.
                    guard sessions.contains(where: { $0.isConnected && $0.isFolder }) else { watch = nil; return }
                }
            }
        }
        return session
    }

    /// The grid of a card was left. A card that is gone has no other place.
    func left(_ session: CardSession) {
        session.isShown = false
        // The grid says how many are imported, so nothing is left to read when all have arrived.
        if importer.outcome(of: session)?.left == 0 { importer.close(session) }
        forget()
    }

    /// One whose import ended out of his sight stays until he has read how many photos arrived.
    private func forget() {
        sessions.removeAll { $0.state == .disconnected && !$0.isShown && !importer.isBusy(with: $0) && importer.outcome(of: $0) == nil }
    }

    /// The shots tell whether a card has been here before: names and addresses change with the reader.
    private func match(_ new: CardSession) {
        guard let old = sessions.first(where: { $0 !== new && $0.state == .disconnected && $0.isSameCard(as: new) }), !new.isShown else { return }
        hand(new, to: old)
    }

    /// The card came back before iOS said that it had gone, as it may after a while in the background.
    private func rejoin(_ old: CardSession) {
        guard old.isShown, let new = sessions.first(where: { $0 !== old && $0.isConnected && !$0.isShown && !importer.isBusy(with: $0) && old.isSameCard(as: $0) }) else { return }
        hand(new, to: old)
    }

    private func hand(_ new: CardSession, to old: CardSession) {
        guard let card = new.handOver() else { return }
        sessions.removeAll { $0 === new }
        old.drive = new.drive
        old.reconnect(card)
    }
}

/// Finds cards by itself. Folders are chosen by hand and need none.
@MainActor protocol CardFinder: AnyObject {
    func start(center: CardCenter)
    /// Returns when there is an answer, or when none came.
    func askForAccess() async
    func cameBack()
}
