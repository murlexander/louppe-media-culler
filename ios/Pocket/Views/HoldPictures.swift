import Foundation

/// Which pictures to have ready while a finger slides through a row of photos: the one in view, then
/// its neighbours on both sides by turns, so that going back is as quick as going on. Everything further
/// away is let go, so a card of 3,000 shots costs no more than one of twenty.
@MainActor final class HoldPictures {
    /// How many to each side. All of them together fill a quarter of what the loader keeps.
    nonisolated static let reach = 4

    private var requests: [String: ImageLoader.Request?] = [:]

    /// The places to load, the most urgent first.
    nonisolated static func window(around index: Int, count: Int, reach: Int = reach) -> [Int] {
        ([index] + (0..<reach).flatMap { [index + $0 + 1, index - $0 - 1] }).filter { (0..<count).contains($0) }
    }

    func look(at index: Int, of photos: [Photo]) {
        let wanted = Self.window(around: index, count: photos.count).map { photos[$0].id }, near = Set(wanted)
        for (id, request) in requests where !near.contains(id) { ImageLoader.shared.cancel(request); requests[id] = nil }
        for id in wanted where requests[id] == nil {
            requests.updateValue(ImageLoader.shared.load(id, .preview, isNear: id != wanted[0]) { _ in }, forKey: id)
            CloudState.shared.check(id)
        }
    }

    func stop() {
        for request in requests.values { ImageLoader.shared.cancel(request) }
        requests = [:]
    }
}
