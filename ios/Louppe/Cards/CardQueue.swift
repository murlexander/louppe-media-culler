import Foundation

/// Decides who may use a card next. A camera serves one at a time, and the photo in view must not
/// wait for five hundred others.
actor CardQueue {
    enum Priority: Int, Comparable, Sendable {
        /// Pictures to group by, before anyone asks.
        case ahead
        case importing, tile, listing
        /// Shots of the open stack, a slide away from the one in view.
        case near
        case inView
        static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
    }

    private struct Entry { let number: Int, key: String; var priority: Priority, age: CardFile.Age; let go: CheckedContinuation<Void, any Error> }

    private let width: Int
    private var running = 0
    private var count = 0
    private var waiting: [Entry] = []
    private var hurried: Set<String> = []
    /// Lists that are being read. Until they end, tiles keep the small picture that came with the list: a camera
    /// names no further file while it gives out a picture.
    private var lists = 0

    init(width: Int) { self.width = width }

    /// `age` matters for the list alone.
    func run<T: Sendable>(_ key: String, _ priority: Priority, _ age: CardFile.Age? = nil, _ work: @Sendable () async throws -> T) async throws -> T {
        try await enter(key, priority, age ?? CardFile.Age(date: .distantPast, path: key))
        defer { leave() }
        return try await work()
    }

    /// For work that comes in parts: whoever matters more goes first, and then this goes on.
    func giveWay(_ key: String, _ priority: Priority) async throws {
        guard let next, waiting[next].priority > priority else { return }
        leave()
        // Whatever ends the waiting, `run` leaves once more.
        do { try await enter(key, priority, CardFile.Age(date: .distantPast, path: key)) } catch { running += 1; throw error }
    }

    /// Runs the reading of a list, and lets tiles, imports and grouping follow when it ends, however it ends.
    func whileListing(_ work: @Sendable () async -> Void) async {
        lists += 1
        await work()
        lists -= 1
        fill()
    }

    /// Something else now needs what is waiting under this name. Of the photos in view and of
    /// the tiles the one asked for last goes first, so one that is asked for again counts as new.
    func raise(_ key: String, to priority: Priority) {
        defer { fill() }
        // One that was given up may still stand here for a moment, before the one that replaced it.
        guard let index = waiting.lastIndex(where: { $0.key == key }), waiting[index].priority <= priority else { return }
        guard priority == .tile || priority == .inView else { return waiting[index].priority = priority }
        var entry = waiting.remove(at: index)
        entry.priority = priority
        waiting.append(entry)
    }

    /// Of what is read for the list, this comes next, whatever its age, and again if it has to be read once more.
    func hurry(_ key: String) {
        hurried.insert(key)
        guard let index = waiting.lastIndex(where: { $0.key == key }) else { return }
        waiting[index].age.date = .distantFuture
    }

    private func enter(_ key: String, _ priority: Priority, _ age: CardFile.Age) async throws {
        try Task.checkCancellation()
        if running < width, mayRun(priority) { running += 1; return }
        count += 1
        let number = count
        var age = age
        if hurried.contains(key) { age.date = .distantFuture }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { go.resume(throwing: CancellationError()); return }
                waiting.append(Entry(number: number, key: key, priority: priority, age: age, go: go))
            }
        } onCancel: { Task { await self.drop(number) } }
    }

    private func drop(_ number: Int) {
        guard let index = waiting.firstIndex(where: { $0.number == number }) else { return }
        waiting.remove(at: index).go.resume(throwing: CancellationError())
    }

    private func leave() {
        running -= 1
        fill()
    }

    private func mayRun(_ priority: Priority) -> Bool { lists == 0 || priority > .tile }

    private func fill() {
        while running < width, let next {
            running += 1
            waiting.remove(at: next).go.resume()
        }
    }

    private var next: Int? {
        guard let top = waiting.map(\.priority).max(), mayRun(top) else { return nil }
        return switch top {
        // The one asked for last is in view.
        case .tile, .inView: waiting.lastIndex { $0.priority == top }
        // The newest photo is the one he most likely looks for, and a full camera takes minutes.
        case .listing: waiting.indices.filter { waiting[$0].priority == top }.max { waiting[$0].age < waiting[$1].age }
        default: waiting.firstIndex { $0.priority == top }
        }
    }
}
