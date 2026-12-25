import Foundation

/// Keeps the pictures around the one in view at hand: nearest first, more in the direction he
/// moves, and nothing further away. What falls out of that window stops being read.
@MainActor final class Preloader {
    /// How many photos ahead and behind are kept ready.
    nonisolated static let ahead = 5, behind = 2

    private var requests: [String: ImageLoader.Request] = [:]

    /// The places to read, in the order to read them. `heading` is 1 forwards and -1 backwards.
    nonisolated static func order(around place: Int, count: Int, heading: Int) -> [Int] {
        let way = heading < 0 ? -1 : 1
        var steps: [Int] = []
        for distance in 1...ahead {
            steps.append(way * distance)
            // The way back is as near as the way on, so it comes second, never last.
            if distance <= behind { steps.append(-way * distance) }
        }
        return steps.map { place + $0 }.filter { (0..<count).contains($0) }
    }

    func aim(at place: Int, in ids: [String], heading: Int) {
        let wanted = Self.order(around: place, count: ids.count, heading: heading).map { ids[$0] }
        for (id, request) in requests where !wanted.contains(id) {
            ImageLoader.shared.cancel(request)
            requests[id] = nil
        }
        for id in wanted where requests[id] == nil && !ImageLoader.shared.hasPreview(id) {
            requests[id] = ImageLoader.shared.load(id, .preview, isNear: true) { _ in }
        }
        for id in wanted { CloudState.shared.check(id) }
    }

    func stop() {
        for request in requests.values { ImageLoader.shared.cancel(request) }
        requests = [:]
    }
}
