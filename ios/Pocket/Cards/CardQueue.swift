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

    private struct Entry { let number: Int, key: String; var priority: Priority; let go: CheckedContinuation<Void, any Error> }

    private let width: Int
    private var running = 0
    private var count = 0
    private var waiting: [Entry] = []

    init(width: Int) { self.width = width }

    func run<T: Sendable>(_ key: String, _ priority: Priority, _ work: @Sendable () async throws -> T) async throws -> T {
        try await enter(key, priority)
        defer { leave() }
        return try await work()
    }

    /// Something else now needs what is waiting under this name. Of the photos in view and of
    /// the tiles the one asked for last goes first, so one that is asked for again counts as new.
    func raise(_ key: String, to priority: Priority) {
        // One that was given up may still stand here for a moment, before the one that replaced it.
        guard let index = waiting.lastIndex(where: { $0.key == key }), waiting[index].priority <= priority else { return }
        guard priority == .tile || priority == .inView else { return waiting[index].priority = priority }
        var entry = waiting.remove(at: index)
        entry.priority = priority
        waiting.append(entry)
    }

    private func enter(_ key: String, _ priority: Priority) async throws {
        try Task.checkCancellation()
        if running < width { running += 1; return }
        count += 1
        let number = count
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { go.resume(throwing: CancellationError()); return }
                waiting.append(Entry(number: number, key: key, priority: priority, go: go))
            }
        } onCancel: { Task { await self.drop(number) } }
    }

    private func drop(_ number: Int) {
        guard let index = waiting.firstIndex(where: { $0.number == number }) else { return }
        waiting.remove(at: index).go.resume(throwing: CancellationError())
    }

    private func leave() {
        let top = waiting.map(\.priority).max()
        // Of the tiles, the one asked for last is in view. Everything else goes in turn.
        let next = top == .tile || top == .inView ? waiting.lastIndex { $0.priority == top } : waiting.firstIndex { $0.priority == top }
        // The place passes straight on, so `running` stays as it is.
        if let next { waiting.remove(at: next).go.resume() } else { running -= 1 }
    }
}
