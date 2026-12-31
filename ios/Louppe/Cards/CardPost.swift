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
    /// The photos that still have to be imported, in post order, by the names `picture` gives them.
    let left: [String]

    /// The screen asks for this at every mark, so it goes over the picks once.
    init(_ session: CardSession, model: LouppeModel) {
        self.session = session
        let known = model.cards.importer, decisions = model.decisions
        (importer, self.decisions) = (known, decisions)
        // Only what this card holds now, and of that each file whose own mark is Yes.
        let all = session.shots, picked = decisions.picked(of: all), past = known.past
        var own = Set<String>(), late = Set<String>(), open: [CardPhoto] = [], missing: [CardPhoto] = [], assets: [String] = [], left: [String] = []
        for (shot, isByFile) in picked {
            let id = shot.id, files = shot.files(.both), past = past(id), there = past.there, found = past.assets(files)
            // Its files that were never imported, though another one was.
            let rest = past.isNew ? [] : files.filter { !there.contains($0.kind) && !past.lost.contains($0.kind) }
            let isLate = !rest.isEmpty && (isByFile || past.isWhole), isOpen = isLate || past.isNew
            if isByFile { own.insert(id) }
            if isLate { late.insert(id) }
            if isOpen { open.append(shot) }
            if past.isMissing(files) { missing.append(shot) }
            assets += found
            if isOpen || found.isEmpty { left.append(Self.picture(shot, isOneFile: Self.isOneFile(shot, of: all[id]), rest: isLate ? rest : [])) }
        }
        (picks, shots) = (picked.map(\.shot.id), picked.map(\.shot))
        (self.own, self.late, self.open, self.missing, self.assets, self.left) = (own, late, open, missing, assets, left)
    }

    /// The videos among those in the library, by the same names.
    var videos: Set<String> { Set(shots.filter(\.photo.isVideo).flatMap(importer.assets)) }

    /// Whether the other file of this shot stays behind, because it is not marked Yes.
    func isOneFile(_ shot: CardPhoto) -> Bool { Self.isOneFile(shot, of: session.shots[shot.id]) }
    private static func isOneFile(_ shot: CardPhoto, of whole: CardPhoto?) -> Bool { !shot.isPair && whole?.isPair == true }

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
        Self.picture(shot, isOneFile: isOneFile(shot), rest: late.contains(shot.id) ? importer.job(shot, .both, rest: true)?.files ?? [] : [])
    }

    /// `rest` are the files of a late pair that are left to import.
    private static func picture(_ shot: CardPhoto, isOneFile: Bool, rest: [CardFile]) -> String {
        isOneFile ? CardPhoto.file(shot.shown.kind, of: shot.id) : rest.count == 1 ? CardPhoto.file(rest[0].kind, of: shot.id) : shot.id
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
    var shared: [String] { left.isEmpty ? assets : left }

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
