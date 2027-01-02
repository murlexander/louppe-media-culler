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

    /// The files of a list that wait. The newest photo is the one they most likely look for, and a full camera takes
    /// minutes. It is asked for once for each of thousands of files, so they stand in a heap: each one is newer than
    /// the two at twice its place.
    private struct Newest {
        private(set) var all: [Entry] = []

        mutating func add(_ entry: Entry) {
            all.append(entry)
            rise(all.count - 1)
        }

        mutating func remove(at index: Int) -> Entry {
            all.swapAt(index, all.count - 1)
            let entry = all.removeLast()
            if index < all.count { sink(index); rise(index) }
            return entry
        }

        mutating func putFirst(_ index: Int) {
            all[index].age.date = .distantFuture
            rise(index)
        }

        private mutating func rise(_ index: Int) {
            var index = index
            while index > 0, all[(index - 1) / 2].age < all[index].age {
                all.swapAt(index, (index - 1) / 2)
                index = (index - 1) / 2
            }
        }

        private mutating func sink(_ index: Int) {
            var index = index
            while true {
                var newest = index
                for below in [2 * index + 1, 2 * index + 2] where below < all.count && all[newest].age < all[below].age { newest = below }
                guard newest != index else { return }
                all.swapAt(index, newest)
                index = newest
            }
        }
    }

    private let width: Int
    private var running = 0
    private var count = 0
    /// All but the files of a list.
    private var waiting: [Entry] = []
    private var listing = Newest()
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
        guard let top = [next.map { waiting[$0].priority }, listing.all.isEmpty ? nil : .listing].compactMap(\.self).max(), top > priority else { return }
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
        if let index = listing.all.firstIndex(where: { $0.key == key }) { listing.putFirst(index) }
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
                let entry = Entry(number: number, key: key, priority: priority, age: age, go: go)
                if priority == .listing { listing.add(entry) } else { waiting.append(entry) }
            }
        } onCancel: { Task { await self.drop(number) } }
    }

    private func drop(_ number: Int) {
        if let index = waiting.firstIndex(where: { $0.number == number }) {
            waiting.remove(at: index).go.resume(throwing: CancellationError())
        } else if let index = listing.all.firstIndex(where: { $0.number == number }) {
            listing.remove(at: index).go.resume(throwing: CancellationError())
        }
    }

    private func leave() {
        running -= 1
        fill()
    }

    private func mayRun(_ priority: Priority) -> Bool { lists == 0 || priority > .tile }

    private func fill() {
        while running < width {
            // What the list waits for comes after the photos in view and before the tiles.
            if let next, waiting[next].priority > .listing || listing.all.isEmpty {
                running += 1
                waiting.remove(at: next).go.resume()
            } else if !listing.all.isEmpty {
                running += 1
                listing.remove(at: 0).go.resume()
            } else { return }
        }
    }

    /// Of all but the files of a list.
    private var next: Int? {
        guard let top = waiting.map(\.priority).max(), mayRun(top) else { return nil }
        return switch top {
        // The one asked for last is in view.
        case .tile, .inView: waiting.lastIndex { $0.priority == top }
        default: waiting.firstIndex { $0.priority == top }
        }
    }
}
