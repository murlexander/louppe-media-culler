import Foundation

enum Decision: String, Codable, Sendable { case yes, no }

/// Yes, No or neither for every photo, the order of the post, and the stacks he made by hand.
struct Decisions: Equatable, Sendable {
    private(set) var marks: [String: Decision] = [:]
    /// Everything marked Yes, in post order.
    private(set) var order: [String] = []
    /// Stacks made by splitting or joining: the group of each photo in one.
    private(set) var groups: [String: String] = [:]
    /// Photos' own names for marked photos, which stay the same on another phone.
    private(set) var cloud: [String: String] = [:]
    private(set) var history: [Step] = []

    enum Act: Equatable, Sendable { case yes, no, clear, onlyThis, order, split, join }

    struct Step: Equatable, Sendable {
        var act: Act
        /// What the photos were marked before.
        var marks: [String: Decision?] = [:]
        var order: [String]
        /// The photos put in a new order, as they lay before.
        var moved: [String] = []
        var groups: [String: String?] = [:]

        func touches(_ ids: Set<String>) -> Bool {
            marks.keys.contains(where: ids.contains) || moved.contains(where: ids.contains) || groups.keys.contains(where: ids.contains)
        }
    }

    struct Undone: Equatable, Sendable { var act: Act; var ids: [String] }

    static let deepestUndo = 200

    subscript(id: String) -> Decision? { marks[id] }
    func canUndo(in ids: Set<String>) -> Bool { history.contains { $0.touches(ids) } }

    // MARK: Marks

    /// Marks photos in one undoable step. Returns false when nothing changed.
    @discardableResult
    mutating func mark(_ changes: [(id: String, decision: Decision?)], as act: Act) -> Bool {
        let real = changes.filter { marks[$0.id] != $0.decision }
        guard !real.isEmpty else { return false }
        remember(Step(act: act, marks: Dictionary(real.map { ($0.id, marks[$0.id]) }) { first, _ in first }, order: order))
        for (id, decision) in real {
            marks[id] = decision
            if decision == .yes { order.append(id) }
        }
        order.removeAll { marks[$0] != .yes }
        return true
    }

    @discardableResult
    mutating func mark(_ ids: [String], _ decision: Decision?) -> Bool {
        mark(ids.map { ($0, decision) }, as: decision == .yes ? .yes : decision == .no ? .no : .clear)
    }

    /// As F and D do in Louppe: the same key again makes the photo Unmarked.
    mutating func toggle(_ id: String, _ decision: Decision) {
        mark([id], marks[id] == decision ? nil : decision)
    }

    /// One shot Yes, and No for the others he has looked at. A shot he never saw large stays as it is.
    @discardableResult
    mutating func keepOnly(_ id: String, of ids: [String], seen: Set<String>) -> Bool {
        mark(ids.filter { $0 == id || seen.contains($0) || marks[$0] != nil }.map { ($0, $0 == id ? .yes : .no) }, as: .onlyThis)
    }

    // MARK: Order

    /// Puts some of the picks in a new order. The others, from another trip, keep their places.
    @discardableResult
    mutating func reorder(_ ids: [String]) -> Bool {
        let before = order
        guard arrange(ids) else { return false }
        remember(Step(act: .order, order: before, moved: before.filter(Set(ids).contains)))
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
    mutating func group(_ lists: [[String]], as act: Act) {
        let ids = lists.flatMap(\.self)
        remember(Step(act: act, order: order, groups: Dictionary(ids.map { ($0, groups[$0]) }) { first, _ in first }))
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
        let marked = step.marks.filter { ids.contains($0.key) }, moved = step.moved.filter(ids.contains), grouped = step.groups.filter { ids.contains($0.key) }
        for (id, decision) in marked { marks[id] = decision }
        for (id, group) in grouped { groups[id] = group }
        order.removeAll { marks[$0] != .yes }
        for (id, decision) in marked where decision == .yes && !order.contains(id) { restore(id, from: step.order) }
        if !moved.isEmpty { _ = arrange(moved.filter { marks[$0] == .yes }) }

        // A step may reach photos of another source that shares some with this one. That part waits.
        history[index].marks = step.marks.filter { !ids.contains($0.key) }
        history[index].groups = step.groups.filter { !ids.contains($0.key) }
        history[index].moved = step.moved.filter { !ids.contains($0) }
        if history[index].marks.isEmpty, history[index].groups.isEmpty, history[index].moved.isEmpty { history.remove(at: index) }
        let touched = Set(marked.keys).union(moved).union(grouped.keys)
        return Undone(act: step.act, ids: step.order.filter(touched.contains) + touched.subtracting(step.order).sorted())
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
        guard marks[id] == .yes, marks[new] == nil else { return }
        marks[new] = .yes
        order.insert(new, at: order.firstIndex(of: id)! + 1)
    }

    /// Takes in decisions that could only be read now. What he has marked meanwhile wins.
    mutating func adopt(_ saved: Decisions) {
        marks = saved.marks.merging(marks) { $1 }
        groups = saved.groups.merging(groups) { $1 }
        cloud = saved.cloud.merging(cloud) { $1 }
        order = (saved.order + order.filter { !saved.order.contains($0) }).filter { marks[$0] == .yes }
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
        for (id, saved) in try container.decode([String: Loose].self, forKey: .marks) {
            if let decision = saved.text.flatMap(Decision.init) { result.marks[id] = decision } else { skipped += 1 }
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
