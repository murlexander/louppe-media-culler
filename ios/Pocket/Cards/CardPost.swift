import Foundation

/// The photos marked Yes on one card, and what is left to import of them. Of a shot with one file marked
/// Yes there is only that file here, so nothing else of it can be imported, whatever is chosen for pairs.
@MainActor struct CardPost {
    let session: CardSession
    private let importer: Importer
    /// In post order, whole shots.
    let picks: [String]
    /// Pairs of which one file was imported before the other was marked Yes. The mark says that he wants it,
    /// so it comes without a question, and no choice for pairs can still make one photo of the two.
    private let late: Set<String>
    private let shots: [CardPhoto]
    /// Marked Yes and never imported.
    let open: [CardPhoto]
    /// Marked Yes and imported before, though the app no longer finds them in the library.
    let missing: [CardPhoto]
    /// Marked Yes and in the library, by their names there.
    let assets: [String]

    init(_ session: CardSession, model: PocketModel) {
        self.session = session
        let known = model.cards.importer, decisions = model.decisions
        importer = known
        let picks = decisions.picks(in: Set(session.shots.keys)), shots = picks.compactMap { id -> CardPhoto? in
            guard let shot = session.shots[id] else { return nil }
            return decisions.onlyYes(of: id).map(shot.only) ?? shot
        }
        let late = Set(shots.filter { known.hasRest($0, .both) && known.cameWhole($0.id) }.map(\.id))
        (self.picks, self.shots, self.late) = (picks, shots, late)
        open = shots.filter { known.job($0, .both, rest: late.contains($0.id)) != nil }
        missing = shots.filter { known.isMissing($0) }
        assets = shots.flatMap(known.assets)
    }

    /// Whether the other file of this shot stays behind, because it is not marked Yes.
    func isOneFile(_ shot: CardPhoto) -> Bool { !shot.isPair && session.shots[shot.id]?.isPair == true }

    /// How many of these are the second file of a pair, marked after the first was imported.
    func seconds(_ jobs: [Importer.Job]) -> Int { jobs.count { late.contains($0.shot.id) && $0.files.count == 1 } }

    /// What to show for a shot: the whole of it, or the one file.
    func picture(_ shot: CardPhoto) -> String { isOneFile(shot) ? CardPhoto.file(shot.shown.kind, of: shot.id) : shot.id }

    /// The photos that still have to be imported, in post order.
    var left: [String] {
        let open = Set(open.map(\.id))
        return shots.filter { open.contains($0.id) || importer.assets(of: $0).isEmpty }.map(picture)
    }

    /// Whether the choice between RAW and JPEG matters.
    var hasPairs: Bool { shots.contains { $0.isPair && !late.contains($0.id) && importer.job($0, .both, again: true, rest: true) != nil } }

    /// Pairs of which only the other file is imported so far.
    func rest(_ parts: ImportParts) -> [CardPhoto] { shots.filter { !late.contains($0.id) && importer.hasRest($0, parts) } }

    /// What a tap on Import brings, in post order. `again` and `rest` are his answers to two questions:
    /// see `Importer.job`.
    func jobs(_ parts: ImportParts, again: Bool = false, rest: Bool = false) -> [Importer.Job] {
        shots.compactMap { late.contains($0.id) ? importer.job($0, .both, again: again, rest: true) : importer.job($0, parts, again: again, rest: rest) }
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
