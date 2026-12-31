import Foundation

enum Decision: String, Codable, Sendable { case yes, no }

/// Yes, No or neither for every photo, the order of the post, and the stacks he made by hand.
///
/// Marks belong to files. A mark under the name of a shot on a card is about each of its files, and stands
/// for as long as they are marked alike. Once he marks one file by itself, each has its own.
struct Decisions: Equatable, Sendable {
    private(set) var marks: [String: Decision] = [:]
    /// Everything marked Yes, in post order.
    private(set) var order: [String] = []
    /// Stacks made by splitting or joining: the group of each photo in one.
    private(set) var groups: [String: String] = [:]
    /// Photos' own names for marked photos, which stay the same on another phone.
    private(set) var cloud: [String: String] = [:]
    private(set) var history: [Step] = []
    /// The files of each shot, as its card showed them last. Not saved: a card tells it anew.
    private(set) var files: [String: Set<CardFile.Kind>] = [:]

    enum Act: Equatable, Sendable { case yes, no, clear, order, split, join }

    struct Step: Equatable, Sendable {
        var act: Act
        /// The photos he did it to, as he saw them: a shot, or one of its files.
        var asked: [String] = []
        /// What the photos were marked before.
        var marks: [String: Decision?] = [:]
        var order: [String]
        /// The photos put in a new order, as they lay before.
        var moved: [String] = []
        var groups: [String: String?] = [:]
        var at = ContinuousClock.now

        /// The same change, whenever it was made.
        static func == (one: Step, other: Step) -> Bool {
            one.act == other.act && one.asked == other.asked && one.marks == other.marks && one.order == other.order && one.moved == other.moved && one.groups == other.groups
        }

        func touches(_ ids: Set<String>) -> Bool {
            func isHere(_ id: String) -> Bool { Decisions.isAmong(id, ids) }
            return marks.keys.contains(where: isHere) || moved.contains(where: isHere) || groups.keys.contains(where: isHere)
        }
    }

    struct Undone: Equatable, Sendable { var act: Act; var ids: [String] }

    static let deepestUndo = 200

    /// Yes, No or neither. A shot whose files are marked differently is Yes if one of them is, and No only
    /// if all are.
    subscript(id: String) -> Decision? {
        guard CardPhoto.isOnCard(id) else { return marks[id] }
        if CardPhoto.kind(of: id) != nil { return marks[id] ?? marks[CardPhoto.shot(of: id)] }
        guard let parts = parts(of: id) else { return marks[id] }
        return parts.values.contains(.yes) ? .yes : parts.values.allSatisfy { $0 == .no } ? .no : nil
    }

    /// What each file of a shot is marked, where one has a mark of its own.
    private func parts(of shot: String) -> [CardFile.Kind: Decision?]? {
        let raw = marks[CardPhoto.file(.raw, of: shot)], still = marks[CardPhoto.file(.still, of: shot)]
        guard raw != nil || still != nil else { return nil }
        let whole = marks[shot]
        return Dictionary(uniqueKeysWithValues: (files[shot] ?? [.raw, .still]).map { ($0, $0 == .raw ? raw ?? whole : still ?? whole) })
    }

    /// Whether every file of a photo is marked so.
    func isWhole(_ id: String, _ decision: Decision) -> Bool {
        guard CardPhoto.isOnCard(id), CardPhoto.kind(of: id) == nil, let parts = parts(of: id) else { return self[id] == decision }
        return parts.values.allSatisfy { $0 == decision }
    }

    /// The one file marked Yes of a shot that has two.
    func onlyYes(of shot: String) -> CardFile.Kind? {
        guard CardPhoto.isOnCard(shot), files[shot]?.isSuperset(of: [.raw, .still]) == true, let parts = parts(of: shot) else { return nil }
        let kept = parts.filter { $0.value == .yes }.keys
        return kept.count == 1 ? kept.first : nil
    }

    /// Whether files of a shot have marks of their own, instead of one that they share.
    func isByFile(_ shot: String) -> Bool { marks[CardPhoto.file(.raw, of: shot)] != nil || marks[CardPhoto.file(.still, of: shot)] != nil }

    /// Those of these files of a shot that are marked Yes.
    func yes(_ kinds: Set<CardFile.Kind>, of shot: String) -> Set<CardFile.Kind> {
        kinds.filter { self[$0 == .video ? shot : CardPhoto.file($0, of: shot)] == .yes }
    }

    /// The files of a shot that are marked Yes.
    func yes(of shot: String) -> Set<CardFile.Kind> { yes(files[shot] ?? [], of: shot) }

    /// The shots with a file marked Yes, in post order, each with nothing but the files marked so, and whether its
    /// files have marks of their own.
    func picked(of shots: [String: CardPhoto]) -> [(shot: CardPhoto, isByFile: Bool)] {
        var seen = Set<String>()
        return order.compactMap { pick($0, of: shots) }.filter { seen.insert($0.shot.id).inserted }
    }

    /// The same as whether there is one, which the first of them answers.
    func hasPick(of shots: [String: CardPhoto]) -> Bool { order.contains { pick($0, of: shots) != nil } }

    /// `picks`, `yes` and `isByFile` in one. Each of them makes the names of the files anew, which for a
    /// thousand picks takes longer than a finger notices.
    private func pick(_ name: String, of shots: [String: CardPhoto]) -> (shot: CardPhoto, isByFile: Bool)? {
        guard CardPhoto.isOnCard(name) else { return nil }
        let id = CardPhoto.shot(of: name)
        guard let shot = shots[id] else { return nil }
        let whole = marks[id], own = (raw: marks[CardPhoto.file(.raw, of: id)], still: marks[CardPhoto.file(.still, of: id)])
        let isByFile = own.raw != nil || own.still != nil
        let raw = (own.raw ?? whole) == .yes, still = (own.still ?? whole) == .yes
        // The card may have shown other files of this shot than it does now.
        guard isByFile ? (files[id] ?? [.raw, .still]).contains(where: { $0 == .raw ? raw : still }) : whole == .yes else { return nil }
        if (shot.raw == nil || raw) && (shot.still == nil || still) { return (shot, isByFile) }
        if shot.raw != nil, raw { return (shot.only(.raw), isByFile) }
        return shot.still != nil && still ? (shot.only(.still), isByFile) : nil
    }

    /// Marks of photos on a card, by the names they are shown under.
    func marks(of ids: Set<String>) -> [String: Decision] {
        var result: [String: Decision] = [:]
        // Mostly no file has a mark of its own, and then the name alone says it.
        let isByFile = marks.keys.contains { CardPhoto.kind(of: $0) != nil }
        for id in ids {
            if let decision = isByFile || CardPhoto.kind(of: id) != nil ? self[id] : marks[id] { result[id] = decision }
        }
        return result
    }

    /// A card shows these files. One that it showed before and has no more counts no longer.
    mutating func list(_ shots: [CardPhoto]) {
        for (id, kinds) in Dictionary(shots.map { ($0.id, $0.kinds) }, uniquingKeysWith: { $0.union($1) }) where files[id] != kinds { files[id] = kinds }
    }

    /// Whether something that is kept under one name is about one of these photos: the same photo, the shot
    /// that a file belongs to, or a file of the shot.
    private static func isAmong(_ id: String, _ ids: Set<String>) -> Bool {
        if ids.contains(id) { return true }
        guard CardPhoto.isOnCard(id) else { return false }
        let shot = CardPhoto.shot(of: id)
        return ids.contains(shot) || ids.contains(CardPhoto.file(.still, of: shot)) || ids.contains(CardPhoto.file(.raw, of: shot))
    }

    /// The names that these photos have among those shown.
    static func names(_ ids: [String], in shown: Set<String>) -> [String] {
        var seen = Set<String>(), result: [String] = []
        func add(_ id: String) { if shown.contains(id), seen.insert(id).inserted { result.append(id) } }
        for id in ids {
            if shown.contains(id) || !CardPhoto.isOnCard(id) { add(id); continue }
            let shot = CardPhoto.shot(of: id)
            if shot != id { add(shot) } else { add(CardPhoto.file(.still, of: shot)); add(CardPhoto.file(.raw, of: shot)) }
        }
        return result
    }

    /// Those of these photos that are marked Yes, in post order.
    func picks(in ids: Set<String>) -> [String] { Self.names(order, in: ids).filter { self[$0] == .yes } }

    /// Those of these photos that have a mark, also a pair with only one file marked.
    func marked(in ids: Set<String>) -> [String] { Self.names(Array(marks.keys), in: ids) }

    func canUndo(in ids: Set<String>) -> Bool { history.reversed().contains { $0.touches(ids) } }

    /// Whether Undo has something to take back here that he did after this moment.
    func hasStep(after moment: ContinuousClock.Instant, in ids: Set<String>) -> Bool { history.contains { $0.at > moment && $0.touches(ids) } }

    // MARK: Marks

    /// Marks photos in one undoable step. Returns false when nothing changed.
    @discardableResult
    mutating func mark(_ changes: [(id: String, decision: Decision?)], as act: Act) -> Bool {
        var step = Step(act: act, order: order)
        for (id, decision) in changes where put(id, decision, &step) { step.asked.append(id) }
        guard !step.asked.isEmpty else { return false }
        remember(step)
        return true
    }

    /// Marks one photo and notes in the step what was there before.
    private mutating func put(_ id: String, _ decision: Decision?, _ step: inout Step) -> Bool {
        if CardPhoto.isOnCard(id) {
            if CardPhoto.kind(of: id) != nil {
                guard self[id] != decision else { return false }
                split(CardPhoto.shot(of: id), &step)
            } else {
                let own = [CardPhoto.file(.still, of: id), CardPhoto.file(.raw, of: id)].filter { marks[$0] != nil }
                if !own.isEmpty {
                    if let decision, isWhole(id, decision) { return false }
                    // The shot takes the place of the first of its files.
                    let place = order.firstIndex(where: own.contains)
                    for file in own { set(file, nil, &step) }
                    set(id, decision, &step, at: place)
                    return true
                }
            }
        }
        guard marks[id] != decision else { return false }
        set(id, decision, &step)
        return true
    }

    /// Gives each file of a shot the mark they share, at the same place in the post.
    private mutating func split(_ shot: String, _ step: inout Step) {
        guard let whole = marks[shot] else { return }
        let place = order.firstIndex(of: shot)
        set(shot, nil, &step)
        for file in [CardPhoto.file(.raw, of: shot), CardPhoto.file(.still, of: shot)] where marks[file] == nil { set(file, whole, &step, at: place) }
    }

    /// Sets what is kept under one name, and its place among the picks.
    private mutating func set(_ id: String, _ decision: Decision?, _ step: inout Step, at place: Int? = nil) {
        let old = marks[id]
        if step.marks[id] == nil { step.marks.updateValue(old, forKey: id) }
        guard old != decision else { return }
        marks[id] = decision
        if old == .yes { order.removeAll { $0 == id } }
        if decision == .yes { order.insert(id, at: place ?? order.count) }
    }

    @discardableResult
    mutating func mark(_ ids: [String], _ decision: Decision?) -> Bool {
        mark(ids.map { ($0, decision) }, as: decision == .yes ? .yes : decision == .no ? .no : .clear)
    }

    /// As F and D do in Louppe: the same key again makes the photo Unmarked. A shot with one file marked so
    /// gets the mark on both first.
    mutating func toggle(_ id: String, _ decision: Decision) {
        mark([id], isWhole(id, decision) ? nil : decision)
    }

    // MARK: Order

    /// Puts some of the picks in a new order. The others, from another trip, keep their places.
    @discardableResult
    mutating func reorder(_ ids: [String]) -> Bool {
        let before = self
        var step = Step(act: .order, asked: ids, order: order)
        // A file that goes its own way needs a place of its own.
        for id in ids where CardPhoto.kind(of: id) != nil && marks[id] == nil { split(CardPhoto.shot(of: id), &step) }
        let kept = Set(order), entries = ids.map { Self.names([$0], in: kept) }
        guard entries.allSatisfy({ !$0.isEmpty }), arrange(entries.flatMap(\.self)) else { self = before; return false }
        let moving = Set(ids)
        step.moved = step.order.filter { Self.isAmong($0, moving) }
        remember(step)
        return true
    }

    private mutating func arrange(_ ids: [String]) -> Bool {
        let moving = Set(ids)
        guard moving.count == ids.count, moving.isSubset(of: Set(order)) else { return false }
        var next = ids.makeIterator()
        let result = order.map { moving.contains($0) ? next.next()! : $0 }
        guard result != order else { return false }
        order = result
        return true
    }

    // MARK: Stacks by hand

    /// Makes each list a stack of its own, whatever the photos look like.
    /// The files of a shot stay together, in the first list that has one of them.
    mutating func group(_ lists: [[String]], as act: Act) {
        var seen = Set<String>()
        let asked = lists.flatMap(\.self), lists = lists.map { $0.map(CardPhoto.shot(of:)).filter { seen.insert($0).inserted } }
        remember(Step(act: act, asked: asked, order: order, groups: Dictionary(lists.flatMap(\.self).map { ($0, groups[$0]) }) { first, _ in first }))
        for list in lists {
            let name = UUID().uuidString
            for id in list { groups[id] = name }
        }
    }

    // MARK: Undo

    /// Takes back the last step made on these photos. Steps on other photos stay.
    @discardableResult
    mutating func undo(in ids: Set<String>) -> Undone? {
        guard let index = history.lastIndex(where: { $0.touches(ids) }) else { return nil }
        let step = history[index]
        func isHere(_ id: String) -> Bool { Self.isAmong(id, ids) }
        let marked = step.marks.filter { isHere($0.key) }, moved = step.moved.filter(isHere), grouped = step.groups.filter { isHere($0.key) }
        for (id, decision) in marked { marks[id] = decision }
        for (id, group) in grouped { groups[id] = group }
        order.removeAll { marks[$0] != .yes }
        let kept = Set(order)
        for id in step.order where marked[id] == .some(.some(.yes)) && !kept.contains(id) { restore(id, from: step.order) }
        if !moved.isEmpty { _ = arrange(moved.filter { marks[$0] == .yes }) }

        // A step may reach photos of another source that shares some with this one. That part waits.
        history[index].asked = step.asked.filter { !isHere($0) }
        history[index].marks = step.marks.filter { !isHere($0.key) }
        history[index].groups = step.groups.filter { !isHere($0.key) }
        history[index].moved = step.moved.filter { !isHere($0) }
        if history[index].marks.isEmpty, history[index].groups.isEmpty, history[index].moved.isEmpty { history.remove(at: index) }

        // Picks first, in post order.
        let places = Dictionary(step.order.enumerated().map { (CardPhoto.shot(of: $1), $0) }) { first, _ in first }
        func place(_ id: String) -> (Int, String, Int) {
            let shot = CardPhoto.shot(of: id)
            return (places[shot] ?? .max, shot, CardPhoto.kind(of: id) == .raw ? 1 : 0)
        }
        return Undone(act: step.act, ids: Self.names(step.asked, in: ids).sorted { place($0) < place($1) })
    }

    /// Nothing can bring deleted photos back, so no step is about them any more. A step that also marked others
    /// goes on for those. An order or a stack that had one of them in it cannot be told as it was, so it is
    /// not undone, and neither are the ones it was built on. The marks stay.
    mutating func forgetSteps(of deleted: Set<String>) {
        var ordered = deleted, stacked = deleted
        history = history.reversed().compactMap { step in
            var step = step
            step.asked.removeAll(where: deleted.contains)
            step.marks = step.marks.filter { !deleted.contains($0.key) }
            if !ordered.isDisjoint(with: step.moved) { ordered.formUnion(step.moved); step.moved = [] }
            if !stacked.isDisjoint(with: step.groups.keys) { stacked.formUnion(step.groups.keys); step.groups = [:] }
            return step.marks.isEmpty && step.moved.isEmpty && step.groups.isEmpty ? nil : step
        }.reversed()
    }

    /// Puts a pick back beside the ones it lay between.
    private mutating func restore(_ id: String, from old: [String]) {
        guard let place = old.firstIndex(of: id) else { order.append(id); return }
        if let before = old[..<place].last(where: order.contains) {
            order.insert(id, at: order.firstIndex(of: before)! + 1)
        } else if let after = old[(place + 1)...].first(where: order.contains) {
            order.insert(id, at: order.firstIndex(of: after)!)
        } else {
            order.append(id)
        }
    }

    private mutating func remember(_ step: Step) {
        history.append(step)
        if history.count > Self.deepestUndo { history.removeFirst() }
    }

    // MARK: Another phone, a late file

    mutating func name(_ names: [String: String]) { cloud.merge(names) { $1 } }

    /// Photos known here under other names, as after moving to a new phone.
    mutating func rename(_ names: [String: String]) {
        func new(_ id: String) -> String { names[id] ?? id }
        marks = Dictionary(marks.map { (new($0.key), $0.value) }) { $1 }
        cloud = Dictionary(cloud.map { (new($0.key), $0.value) }) { $1 }
        groups = Dictionary(groups.map { (new($0.key), $0.value) }) { $1 }
        var seen = Set<String>()
        order = order.map(new).filter { seen.insert($0).inserted }
        history = []
    }

    /// A Yes on a card holds for the photo it became in the library too, at the same place in the
    /// post. What he has decided about that photo since then stays.
    mutating func carry(_ id: String, to new: String) {
        guard self[id] == .yes, marks[new] == nil, let place = order.firstIndex(where: { CardPhoto.shot(of: $0) == id }) else { return }
        marks[new] = .yes
        order.insert(new, at: place + 1)
    }

    /// Nothing was marked, put in order or grouped, and nothing read.
    var isUntouched: Bool { marks.isEmpty && groups.isEmpty && cloud.isEmpty && history.isEmpty }

    /// Takes in decisions that could only be read now. What he has marked meanwhile wins.
    mutating func adopt(_ saved: Decisions) {
        var all = saved, step = Step(act: .yes, order: [])
        all.files = files
        for id in order { _ = all.put(id, .yes, &step) }
        for (id, decision) in marks where decision != .yes { _ = all.put(id, decision, &step) }
        (marks, order) = (all.marks, all.order)
        groups = saved.groups.merging(groups) { $1 }
        cloud = saved.cloud.merging(cloud) { $1 }
    }
}

/// The saved form. Undo steps are not saved: they belong to one sitting.
extension Decisions: Codable {
    private enum Key: String, CodingKey { case version, marks, order, groups, cloud }

    /// Text, or nothing where something else was found. One bad entry must not cost the others.
    private struct Loose: Decodable {
        var text: String?
        init(from decoder: any Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
    }

    init(from decoder: any Decoder) throws { self = try Self.read(from: decoder).decisions }

    fileprivate static func read(from decoder: any Decoder) throws -> (decisions: Decisions, skipped: Int) {
        let container = try decoder.container(keyedBy: Key.self)
        var result = Decisions(), skipped = 0
        // All at once is quicker, and only a file with a bad entry has to be read one by one.
        if let marks = try? container.decode([String: Decision].self, forKey: .marks) { result.marks = marks } else {
            for (id, saved) in try container.decode([String: Loose].self, forKey: .marks) {
                if let decision = saved.text.flatMap(Decision.init) { result.marks[id] = decision } else { skipped += 1 }
            }
        }
        // This version never keeps a mark for a shot beside marks for its files. An older one, which knows
        // only shots, was used since then, and what he marked there is newer.
        for id in result.marks.keys where CardPhoto.isOnCard(id) && CardPhoto.kind(of: id) == nil {
            for kind in [CardFile.Kind.raw, .still] { result.marks[CardPhoto.file(kind, of: id)] = nil }
        }
        // The marks are the truth: the order may neither invent nor lose a pick.
        let saved = (try? container.decode([Loose].self, forKey: .order))?.compactMap(\.text) ?? []
        var seen = Set<String>()
        result.order = saved.filter { result.marks[$0] == .yes && seen.insert($0).inserted }
        result.order += result.marks.filter { $0.value == .yes && !seen.contains($0.key) }.keys.sorted()
        result.groups = ((try? container.decode([String: Loose].self, forKey: .groups)) ?? [:]).compactMapValues(\.text)
        result.cloud = ((try? container.decode([String: Loose].self, forKey: .cloud)) ?? [:]).compactMapValues(\.text)
        return (result, skipped)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(marks, forKey: .marks)
        try container.encode(order, forKey: .order)
        try container.encode(groups, forKey: .groups)
        try container.encode(cloud, forKey: .cloud)
    }
}

/// The file that keeps decisions between launches, and a second copy of it. Writes happen in
/// order, off the main thread.
actor DecisionFile {
    let url: URL
    nonisolated var copy: URL { url.deletingPathExtension().appendingPathExtension("copy.json") }

    init(url: URL) { self.url = url }

    static let standard = DecisionFile(url: URL.applicationSupportDirectory.appending(path: "decisions.json"))

    struct Loaded: Sendable {
        enum State: Equatable, Sendable {
            case good
            /// So many marks could not be read; the rest are here.
            case partial(Int)
            /// The file was damaged and the second copy took its place.
            case restored
            /// Both were damaged.
            case lost
        }
        var decisions = Decisions()
        var state = State.good
    }

    /// The file is there but cannot be read now, as before the first unlock after a restart.
    /// Nothing may be written until it can.
    struct Unavailable: Error {}

    private struct Contents: Decodable {
        let decisions: Decisions, skipped: Int
        init(from decoder: any Decoder) throws { (decisions, skipped) = try Decisions.read(from: decoder) }
    }

    /// Nil when there is no file.
    private nonisolated func bytes(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil } catch { throw Unavailable() }
    }

    nonisolated func load() throws -> Loaded {
        let main = try bytes(url)
        if let main, let found = try? JSONDecoder().decode(Contents.self, from: main) {
            if found.skipped > 0 { keepAside(main) }
            return Loaded(decisions: found.decisions, state: found.skipped > 0 ? .partial(found.skipped) : .good)
        }
        let second = try bytes(copy)
        if main == nil, second == nil { return Loaded() }
        // Damaged bytes are kept beside the file, never thrown away.
        if let main { keepAside(main) }
        if let second, let found = try? JSONDecoder().decode(Contents.self, from: second) { return Loaded(decisions: found.decisions, state: .restored) }
        if let second { keepAside(second) }
        return Loaded(state: .lost)
    }

    private nonisolated func keepAside(_ data: Data) {
        let name = "\(url.deletingPathExtension().lastPathComponent).damaged-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4)).json"
        try? data.write(to: url.deletingLastPathComponent().appending(path: name))
    }

    func save(_ decisions: Decisions) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(decisions)
        try data.write(to: url, options: .atomic)
        try data.write(to: copy, options: .atomic)
    }
}
