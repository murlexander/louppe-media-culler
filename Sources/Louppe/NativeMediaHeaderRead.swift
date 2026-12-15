import Foundation
import OSLog

/// Bridges one AVFoundation header read into the scanner's synchronous,
/// bounded workers without main-actor I/O.
///
/// AVFoundation's async `load` wraps `loadValues(forKeys:)` and ignores task
/// cancellation. On the 15-second timeout or a cancelled scan the bridge calls
/// the asset's `cancelLoading()`, which ends the pending loads, but a file
/// open blocked in the kernel keeps running on AVFoundation's queue and the
/// asset's deallocation waits for it. So the bridge owns the asset and drops
/// it on its own release queue, joining that release for a short grace
/// period. A release still waiting after that is abandoned: the late result is
/// discarded and the read counts against a small global limit until the
/// asset (and its file descriptor) is gone. While the limit is reached, new
/// reads report metadata unavailable without opening the file, so a volume
/// that hangs every read cannot pile up native work.
enum NativeMediaHeaderRead {
    static let timeout: TimeInterval = 15
    static let cancellationGrace: TimeInterval = 1
    /// How often a waiting worker checks its scan's cancellation flag.
    static let cancellationPollInterval: TimeInterval = 0.05

    private static let logger = Logger(
        subsystem: "com.alexandermarkin.louppe",
        category: "Media header reads"
    )
    /// Releases may block in AVFoundation's deallocation; never on a scan
    /// worker or Swift's cooperative pool.
    private static let releaseQueue = DispatchQueue(
        label: "com.alexandermarkin.louppe.media-header-release",
        qos: .utility, attributes: .concurrent
    )

    /// Counts abandoned reads until their native resource is released.
    /// Admission is checked before each read, so the count stays below
    /// `limit` plus the readers already admitted when the limit was reached
    /// (at most the scanner's eight workers and the Photos original lane).
    final class Ledger: @unchecked Sendable {
        static let shared = Ledger(limit: 4)

        let limit: Int
        private let lock = NSLock()
        private var abandoned = 0
        private var refusalLogged = false
#if LOUPPE_TEST_SEAMS
        private var drainWaiters: [CheckedContinuation<Void, Never>] = []
#endif

        init(limit: Int) { self.limit = limit }

        var abandonedCount: Int { lock.withLock { abandoned } }

        fileprivate func admits() -> Bool {
            lock.withLock {
                guard abandoned >= limit else { refusalLogged = false; return true }
                if !refusalLogged {
                    refusalLogged = true
                    NativeMediaHeaderRead.logger.error(
                        "Media header reads report unavailable: \(self.abandoned, privacy: .public) abandoned reads are still running"
                    )
                }
                return false
            }
        }

        fileprivate func abandon() {
            let count = lock.withLock { abandoned += 1; return abandoned }
            NativeMediaHeaderRead.logger.error(
                "Abandoned a media header read still running after cancellation (\(count, privacy: .public) abandoned)"
            )
        }

        fileprivate func release() {
#if LOUPPE_TEST_SEAMS
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                abandoned -= 1
                guard abandoned == 0 else { return [] }
                defer { drainWaiters.removeAll() }
                return drainWaiters
            }
            for waiter in waiters { waiter.resume() }
#else
            lock.withLock { abandoned -= 1 }
#endif
        }

#if LOUPPE_TEST_SEAMS
        /// Returns once every abandoned read has finished.
        func drained() async {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock {
                    if abandoned == 0 { return true }
                    drainWaiters.append(continuation)
                    return false
                }
                if ready { continuation.resume() }
            }
        }
#endif
    }

    /// Sole strong owner of the native resource outside a running load.
    private final class Holder<Resource: AnyObject & Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var resource: Resource?

        init(_ resource: Resource) { self.resource = resource }

        func with<T>(_ body: (Resource) async -> T) async -> T? {
            guard let resource = lock.withLock({ self.resource }) else { return nil }
            return await body(resource)
        }

        func use(_ body: (Resource) -> Void) {
            lock.withLock { resource }.map(body)
        }

        /// Drops the last reference here; deallocation may block.
        func release() {
            let last = lock.withLock { () -> Resource? in
                defer { resource = nil }
                return resource
            }
            withExtendedLifetime(last) {}
        }
    }

    /// One read's result handoff and release accounting. Lock order: read,
    /// then ledger.
    private final class Read<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private let ledger: Ledger
        private var value: Value?
        private var isReleased = false
        private var abandoned = false
        /// Signalled once the load returned and dropped its references.
        let done = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)

        init(ledger: Ledger) { self.ledger = ledger }

        func finish(_ result: Value?) {
            lock.withLock { value = result }
            done.signal()
        }

        var result: Value? { lock.withLock { value } }

        func markReleased() {
            lock.withLock {
                isReleased = true
                if abandoned { ledger.release() } else { released.signal() }
            }
        }

        func abandonIfUnreleased() {
            lock.withLock {
                guard !isReleased else { return }
                abandoned = true
                ledger.abandon()
            }
        }
    }

    /// Opens a resource, runs `load` on a detached task and waits for it on
    /// the calling thread. Returns `unavailable` when the ledger is full, on
    /// timeout, or once `isCancelled` turns true; a result that arrives after
    /// either is dropped. `open` must return a new resource the caller keeps
    /// no reference to, so its last release happens here.
    static func run<Resource: AnyObject & Sendable, Value: Sendable>(
        timeout: TimeInterval = timeout,
        cancellationGrace: TimeInterval = cancellationGrace,
        ledger: Ledger = .shared,
        unavailable: Value,
        isCancelled: () -> Bool,
        open: () -> Resource,
        cancel: @escaping @Sendable (Resource) -> Void,
        load: @escaping @Sendable (Resource) async -> Value
    ) -> Value {
        guard !isCancelled(), ledger.admits() else { return unavailable }
        let read = Read<Value>(ledger: ledger)
        let holder = Holder(open())
        let task = Task.detached(priority: .userInitiated) {
            read.finish(await holder.with(load))
        }
        let deadline = DispatchTime.now() + timeout
        var finished = false
        while true {
            let slice = min(deadline, .now() + cancellationPollInterval)
            if read.done.wait(timeout: slice) == .success { finished = true; break }
            if isCancelled() || DispatchTime.now() >= deadline { break }
        }
        // `load` checks task cancellation before each per-track load, which
        // the asset's `cancelLoading()` doesn't cover; asset loads requested
        // after `cancelLoading()` fail at once. Finished and cancelled reads
        // share this release: the grace starts here, so a stalled
        // `cancelLoading()` or deallocation ends up abandoned and counted.
        if !finished { task.cancel() }
        releaseQueue.async {
            if !finished {
                holder.use(cancel)
                read.done.wait()
            }
            holder.release()
            read.markReleased()
        }
        if read.released.wait(timeout: .now() + cancellationGrace) == .timedOut {
            read.abandonIfUnreleased()
        }
        guard finished, !isCancelled() else { return unavailable }
        return read.result ?? unavailable
    }
}
