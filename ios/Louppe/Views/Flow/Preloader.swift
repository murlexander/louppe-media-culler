import Foundation

/// Keeps the pictures around the one in view at hand: the photo in view, then the nearest first,
/// more in the direction he moves, and nothing further away. What falls out of reach stops being read.
///
/// It holds the reading of the photo in view too. The pane lets go of a photo as soon as another
/// takes its place, and a slow card would begin that photo again when he comes back to it.
@MainActor final class Preloader {
    /// How many photos ahead and behind are read.
    nonisolated static let ahead = 5, behind = 2
    /// How many photos ahead have their small picture ready, for a fast run through them.
    nonisolated static let glances = 25

    typealias Load = @MainActor (_ id: String, _ isNear: Bool, _ finished: @escaping @MainActor () -> Void) -> ImageLoader.Request?

    private let has: @MainActor (String) -> Bool
    private let load: Load
    private let cancel: @MainActor (ImageLoader.Request?) -> Void
    private let look: @MainActor (String) -> Void
    private let glance: @MainActor ([String]) -> Void
    private var requests: [String: (number: Int, request: ImageLoader.Request?)] = [:]
    private var count = 0

    /// `has` says that nothing needs reading, `load` reads, `cancel` stops a reading, and `look`
    /// is told of every photo within reach. `glance` is told of those further on.
    init(has: @escaping @MainActor (String) -> Bool, load: @escaping Load, cancel: @escaping @MainActor (ImageLoader.Request?) -> Void, look: @escaping @MainActor (String) -> Void = { _ in }, glance: @escaping @MainActor ([String]) -> Void = { _ in }) {
        (self.has, self.load, self.cancel, self.look, self.glance) = (has, load, cancel, look, glance)
    }

    convenience init() {
        // A file that cannot be read is not read again at every flick.
        self.init(has: { ImageLoader.shared.hasPreview($0) || CardPictures.shared.unreadable.contains($0) },
                  load: { id, isNear, finished in ImageLoader.shared.load(id, .preview, isNear: isNear, then: { _ in }, finished: finished) },
                  cancel: { ImageLoader.shared.cancel($0) },
                  look: { CloudState.shared.check($0) },
                  glance: { ImageLoader.shared.glance($0) })
    }

    /// The places to read, in the order to read them, beginning with the one in view. `heading`
    /// is 1 forwards and -1 backwards.
    nonisolated static func order(around place: Int, count: Int, heading: Int) -> [Int] {
        let way = heading < 0 ? -1 : 1
        var steps = [0]
        for distance in 1...ahead {
            steps.append(way * distance)
            // The way back is as near as the way on, so it comes second, never last.
            if distance <= behind { steps.append(-way * distance) }
        }
        return steps.map { place + $0 }.filter { (0..<count).contains($0) }
    }

    /// The places whose reading goes on once it has begun: one further either way than is ever
    /// read ahead. Turning round between two photos then stops nothing.
    nonisolated static func kept(around place: Int, count: Int) -> ClosedRange<Int> {
        max(0, place - ahead - 1)...max(0, min(count - 1, place + ahead + 1))
    }

    /// What is being read now.
    var reading: Set<String> { Set(requests.keys) }

    func aim(at place: Int, in ids: [String], heading: Int) {
        guard !ids.isEmpty else { return stop() }
        Foreground.shared.moved = .now
        let kept = Set(ids[Self.kept(around: place, count: ids.count)])
        for (id, entry) in requests where !kept.contains(id) {
            cancel(entry.request)
            requests[id] = nil
        }
        for index in Self.order(around: place, count: ids.count, heading: heading) {
            let id = ids[index]
            look(id)
            if requests[id] == nil, !has(id) { start(id, isNear: index != place) }
        }
        glance(heading < 0 ? ids[max(0, place - Self.glances)..<place].reversed() : Array(ids[place..<min(ids.count, place + 1 + Self.glances)]))
    }

    private func start(_ id: String, isNear: Bool) {
        count += 1
        let number = count
        requests[id] = (number, nil)
        // A reading that ended, well or badly, is forgotten. A card that comes back is asked again.
        let request = load(id, isNear) { [weak self] in
            if self?.requests[id]?.number == number { self?.requests[id] = nil }
        }
        if requests[id]?.number == number { requests[id]?.request = request }
    }

    func stop() {
        for entry in requests.values { cancel(entry.request) }
        requests = [:]
    }
}
