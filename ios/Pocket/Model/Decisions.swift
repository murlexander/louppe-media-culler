import Foundation

/// Louppe's model. Unmarked is the absence of a decision.
enum Decision: String, Codable, Sendable {
    case yes, no
}

/// Every decision, the order of the picks, and how to take the last ones back.
struct Decisions: Equatable, Sendable {
    private(set) var marks: [String: Decision] = [:]
    /// Everything marked Yes, in post order.
    private(set) var order: [String] = []
    private(set) var history: [Step] = []

    struct Step: Equatable, Sendable {
        var marks: [String: Decision?]
        var order: [String]
    }

    static let deepestUndo = 200

    subscript(id: String) -> Decision? { marks[id] }
    var canUndo: Bool { !history.isEmpty }

    /// Marks photos in one undoable step. Returns false when nothing changed.
    @discardableResult
    mutating func mark(_ changes: [(id: String, decision: Decision?)]) -> Bool {
        let real = changes.filter { marks[$0.id] != $0.decision }
        guard !real.isEmpty else { return false }
        remember(real.map(\.id))
        for (id, decision) in real {
            marks[id] = decision
            if decision == .yes { order.append(id) }
        }
        order.removeAll { marks[$0] != .yes }
        return true
    }

    @discardableResult
    mutating func mark(_ ids: [String], _ decision: Decision?) -> Bool {
        mark(ids.map { ($0, decision) })
    }

    /// As F and D do in Louppe: the same key again makes the photo Unmarked.
    mutating func toggle(_ id: String, _ decision: Decision) {
        mark([id], marks[id] == decision ? nil : decision)
    }

    /// One shot Yes, its neighbours No.
    @discardableResult
    mutating func keepOnly(_ id: String, of ids: [String]) -> Bool {
        mark(ids.map { ($0, $0 == id ? .yes : .no) })
    }

    /// Puts some of the picks in a new order. The others, from another trip, keep their places.
    @discardableResult
    mutating func reorder(_ ids: [String]) -> Bool {
        let moving = Set(ids)
        guard moving.count == ids.count, moving.isSubset(of: Set(order)) else { return false }
        var next = ids.makeIterator()
        let result = order.map { moving.contains($0) ? next.next()! : $0 }
        guard result != order else { return false }
        remember([])
        order = result
        return true
    }

    /// Takes back the last step and returns the photos it touched.
    @discardableResult
    mutating func undo() -> [String] {
        guard let step = history.popLast() else { return [] }
        for (id, decision) in step.marks { marks[id] = decision }
        order = step.order
        return Array(step.marks.keys)
    }

    private mutating func remember(_ ids: [String]) {
        history.append(Step(marks: Dictionary(uniqueKeysWithValues: Set(ids).map { ($0, marks[$0]) }), order: order))
        if history.count > Self.deepestUndo { history.removeFirst() }
    }
}

/// The saved form. Undo steps are not saved: they belong to one sitting.
extension Decisions: Codable {
    private enum Key: String, CodingKey { case version, marks, order }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "Version \(version)")
        }
        marks = try container.decode([String: Decision].self, forKey: .marks)
        let saved = try container.decode([String].self, forKey: .order)
        // The marks are the truth: the order may neither invent nor lose a pick.
        var seen = Set<String>()
        order = saved.filter { marks[$0] == .yes && seen.insert($0).inserted }
        order += marks.filter { $0.value == .yes && !seen.contains($0.key) }.keys.sorted()
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(marks, forKey: .marks)
        try container.encode(order, forKey: .order)
    }
}

/// The file that keeps decisions between launches. Writes happen in order, off the main thread.
actor DecisionFile {
    let url: URL

    init(url: URL) { self.url = url }

    static let standard = DecisionFile(url: URL.applicationSupportDirectory.appending(path: "decisions.json"))

    /// A file that cannot be read is moved aside, never overwritten.
    nonisolated func load() throws -> Decisions {
        guard FileManager.default.fileExists(atPath: url.path) else { return Decisions() }
        do {
            return try JSONDecoder().decode(Decisions.self, from: Data(contentsOf: url))
        } catch {
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: aside)
            throw error
        }
    }

    func save(_ decisions: Decisions) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(decisions).write(to: url, options: .atomic)
    }
}
