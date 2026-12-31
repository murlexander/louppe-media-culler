import Foundation

/// The photos marked Yes on one card, and what is left to import of them. Of a shot with one file marked
/// Yes there is only that file here, so nothing else of it can be imported, whatever is chosen for pairs.
@MainActor struct CardPost {
    let session: CardSession
    private let importer: Importer
    private let decisions: Decisions
    /// In post order, whole shots.
    let picks: [String]
    /// Shots with marks on their files. Those say what he wants, so the choice for pairs is not about them.
    private let own: Set<String>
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

    init(_ session: CardSession, model: LouppeModel) {
        self.session = session
        let known = model.cards.importer, decisions = model.decisions
        (importer, self.decisions) = (known, decisions)
        // Only what this card holds now, and of that each file whose own mark is Yes.
        let shots = decisions.picks(in: session.ids).compactMap { id -> CardPhoto? in
            guard let shot = session.shots[id] else { return nil }
            let kept = decisions.yes(shot.kinds, of: id)
            return kept == shot.kinds ? shot : kept.first.map(shot.only)
        }
        let own = Set(shots.map(\.id).filter(decisions.isByFile))
        let late = Set(shots.filter { known.hasRest($0, .both) && (own.contains($0.id) || known.cameWhole($0.id)) }.map(\.id))
        (picks, self.shots, self.own, self.late) = (shots.map(\.id), shots, own, late)
        open = shots.filter { known.job($0, .both, rest: late.contains($0.id)) != nil }
        missing = shots.filter { known.isMissing($0) }
        assets = shots.flatMap(known.assets)
    }

    /// The videos among those in the library, by the same names.
    var videos: Set<String> { Set(shots.filter(\.photo.isVideo).flatMap(importer.assets)) }

    /// Whether the other file of this shot stays behind, because it is not marked Yes.
    func isOneFile(_ shot: CardPhoto) -> Bool { !shot.isPair && session.shots[shot.id]?.isPair == true }

    /// How many of these bring both files because each of them is marked.
    func bothFiles(_ jobs: [Importer.Job]) -> Int { jobs.count { own.contains($0.shot.id) && $0.files.count == 2 } }

    /// Whether the choice for pairs leaves some of these pairs alone.
    func hasExceptions(_ jobs: [Importer.Job]) -> Bool { jobs.contains { session.shots[$0.shot.id]?.isPair == true && !isUpToTheChoice($0.shot) } }

    /// The choice between RAW and JPEG is about pairs that were marked as one photo.
    private func isUpToTheChoice(_ shot: CardPhoto) -> Bool { shot.isPair && !own.contains(shot.id) && !late.contains(shot.id) }

    /// How many of these are the second file of a pair, marked after the first was imported.
    func seconds(_ jobs: [Importer.Job]) -> Int { jobs.count { late.contains($0.shot.id) && $0.files.count == 1 } }

    /// The name of what comes of a shot: the whole of it, or the one file. Taking it from the list takes the
    /// mark from that alone, and not from a file that is in the library already.
    func picture(_ shot: CardPhoto) -> String {
        if isOneFile(shot) { return CardPhoto.file(shot.shown.kind, of: shot.id) }
        if late.contains(shot.id), let files = importer.job(shot, .both, rest: true)?.files, files.count == 1 { return CardPhoto.file(files[0].kind, of: shot.id) }
        return shot.id
    }

    /// The photos that still have to be imported, in post order.
    var left: [String] {
        let open = Set(open.map(\.id))
        return shots.filter { open.contains($0.id) || importer.assets(of: $0).isEmpty }.map(picture)
    }

    /// The marks of files that are in the library, which have done their work, by the names they are kept under.
    /// A mark that a pair shares stays as long as one of its files is not there. Left to that file alone, it would
    /// ask for a file that the choice for pairs has left out. While the card is being read, that file may still come.
    var settled: [String] {
        shots.flatMap { shot in
            let there = importer.there(shot)
            if own.contains(shot.id) || late.contains(shot.id) { return shot.kinds.intersection(there).map { CardPhoto.file($0, of: shot.id) } }
            return session.knowsAllFiles && (decisions.files[shot.id] ?? shot.kinds).isSubset(of: there) ? [shot.id] : []
        }
    }

    /// What Share takes, which is what the bar shows: the photos that are left to import, and once there are
    /// none, those that were imported, by their names in the library.
    var shared: [String] { let left = left; return left.isEmpty ? assets : left }

    /// The days of the photos that were imported, to name an album after.
    var days: String {
        let photos = shots.filter { !importer.assets(of: $0).isEmpty }.map(\.photo), dates = photos.map(\.date)
        guard let first = dates.min(), let last = dates.max() else { return session.name }
        return LouppeModel.name(of: first..<last, in: photos.lazy.compactMap(\.zone).first ?? .current)
    }

    /// Whether the choice between RAW and JPEG matters.
    var hasPairs: Bool { shots.contains { isUpToTheChoice($0) && importer.job($0, .both, again: true, rest: true) != nil } }

    /// Pairs of which only the other file is imported so far.
    func rest(_ parts: ImportParts) -> [CardPhoto] { shots.filter { !late.contains($0.id) && importer.hasRest($0, parts) } }

    /// What a tap on Import brings, in post order. `again` and `rest` are his answers to two questions:
    /// see `Importer.job`.
    func jobs(_ parts: ImportParts, again: Bool = false, rest: Bool = false) -> [Importer.Job] {
        shots.compactMap { shot in
            let isAnswered = own.contains(shot.id) || late.contains(shot.id)
            var job = importer.job(shot, isAnswered ? .both : parts, again: again, rest: isAnswered || rest)
            // Of a shot with one file nobody can know whether he would have wanted the other.
            if session.shots[shot.id]?.isPair != true { job?.isWhole = false }
            return job
        }
    }

    enum Block: Equatable {
        case nothing, disconnected, space(needed: Int64, free: Int64)
        /// Its list is not complete yet, so the other file of a pair may still come.
        case listing
        /// Its list broke off, and why. `CardSession.open` tries once more.
        case cutShort(String)
        /// Another card is being imported from. Its name.
        case busy(String)

        /// Whether the words about the end of an import give this reason already.
        func isSaid(by end: Importer.End) -> Bool {
            switch (self, end) {
            case (.disconnected, .disconnected), (.space, .full): true
            case (.cutShort(let why), .refused(let said)): why == said
            default: false
            }
        }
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
