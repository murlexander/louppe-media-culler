import Foundation

/// The photos marked Yes on one card, and what is left to import of them.
@MainActor struct CardPost {
    let session: CardSession
    private let importer: Importer
    /// In post order.
    let picks: [String]
    private let shots: [CardPhoto]
    /// Marked Yes and never imported.
    let open: [CardPhoto]
    /// Marked Yes and imported before, though the app no longer finds them in the library.
    let missing: [CardPhoto]
    /// Marked Yes and in the library, by their names there.
    let assets: [String]

    init(_ session: CardSession, model: PocketModel) {
        self.session = session
        let known = model.cards.importer, imported = known.imported
        importer = known
        picks = model.picks(in: Set(session.shots.keys))
        shots = picks.compactMap { session.shots[$0] }
        open = shots.filter { known.job($0, .both) != nil }
        missing = shots.filter { known.isMissing($0) }
        assets = picks.compactMap { imported[$0] }
    }

    /// Whether the choice between RAW and JPEG matters.
    var hasPairs: Bool { shots.contains { $0.isPair && importer.job($0, .both, again: true, rest: true) != nil } }

    /// Pairs of which only the other file is imported so far.
    func rest(_ parts: ImportParts) -> [CardPhoto] { shots.filter { importer.hasRest($0, parts) } }

    /// What a tap on Import brings, in post order. `again` and `rest` are his answers to two questions:
    /// see `Importer.job`.
    func jobs(_ parts: ImportParts, again: Bool = false, rest: Bool = false) -> [Importer.Job] {
        shots.compactMap { importer.job($0, parts, again: again, rest: rest) }
    }

    enum Block: Equatable {
        case nothing, disconnected, space(needed: Int64, free: Int64)
        /// Its list is not complete yet, so the other file of a pair may still come.
        case listing
        /// Its list broke off, and why. `CardSession.open` tries once more.
        case cutShort(String)
        /// Another card is being imported from. Its name.
        case busy(String)
    }

    /// Why the import cannot start, if it cannot.
    func block(_ jobs: [Importer.Job], free: Int64) -> Block? {
        if jobs.isEmpty { return .nothing }
        if session.card == nil { return .disconnected }
        if !session.isComplete { return session.problem.map(Block.cutShort) ?? .listing }
        if let other = importer.progress { return .busy(other.card) }
        let needed = jobs.reduce(0) { $0 + $1.size } + Importer.reserve
        return free < needed ? .space(needed: needed, free: free) : nil
    }
}
