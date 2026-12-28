import Foundation

/// Thread-safe cancellation signal. `Task.isCancelled` only reflects
/// cancellation on the task's own thread; parallel workers and queued blocks
/// run on other threads, so callers bridge task cancellation through this.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}
