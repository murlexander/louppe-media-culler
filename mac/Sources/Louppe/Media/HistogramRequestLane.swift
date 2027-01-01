import Foundation

/// Who asked. Info is on screen now; the quality walk waits for quiet moments.
enum HistogramRequestPurpose: Sendable {
    case info, backgroundQuality
}

/// One bounded queue of histogram work. Requests for the same photo share a
/// single measurement, and a small cache keeps the results, never pixels.
///
/// A request is waiting, running, or gone. Every waiter is resumed exactly
/// once, by whoever takes it out of `inFlight` or `retiredWaiters`.
final class HistogramRequestLane: @unchecked Sendable {
    private struct Waiter {
        let continuation: CheckedContinuation<HistogramAnalysis?, Never>
        /// A session's folder-access lease must outlive native reads that cannot
        /// stop mid-decode. Info navigation can retire its own interest immediately.
        let waitsForWorkerExit: Bool
    }

    private final class Request {
        let id = UUID()
        let operation = BlockOperation()
        let readAccess: MediaOperationReadAccess
        var waiters: [UUID: Waiter] = [:]
        var admissionTask: Task<Void, Never>?
        var submitted = false

        init(sourceAccess: MediaReadAccess?) {
            readAccess = MediaOperationReadAccess(sourceAccess)
        }
    }

    private let foregroundWork: ForegroundWorkCoordinator
    private let queue: OperationQueue
    private let cacheLimit: Int
    private let lock = NSLock()
    private var cache: [String: HistogramAnalysis] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: [String: Request] = [:]
    /// Retired requests cannot publish/cache or be confused with a renewed key.
    private var retiredWaiters: [UUID: [CheckedContinuation<HistogramAnalysis?, Never>]] = [:]

    init(name: String, width: Int, cacheLimit: Int, foregroundWork: ForegroundWorkCoordinator,
         queue: OperationQueue = OperationQueue()) {
        queue.name = name
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .utility
        self.queue = queue
        self.cacheLimit = cacheLimit
        self.foregroundWork = foregroundWork
    }

    func cached(_ key: String) -> HistogramAnalysis? {
        lock.withLock { touchedResult(key) }
    }

    func analysis(forKey key: String, purpose: HistogramRequestPurpose, sourceAccess: MediaReadAccess?,
                  work: @escaping @Sendable () -> HistogramAnalysis?) async -> HistogramAnalysis? {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = touchedResult(key) {
                    lock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                let request: Request
                if let shared = inFlight[key] {
                    request = shared
                    request.readAccess.retainIfNeeded(sourceAccess)
                } else {
                    request = makeRequest(key: key, sourceAccess: sourceAccess, work: work)
                    inFlight[key] = request
                    if purpose == .backgroundQuality {
                        request.operation.queuePriority = .low
                        request.operation.qualityOfService = .utility
                        request.admissionTask = submitWhenQuiet(key: key, operation: request.operation)
                    }
                }
                request.waiters[waiterID] = Waiter(
                    continuation: continuation,
                    waitsForWorkerExit: purpose == .backgroundQuality
                )
                if purpose == .info {
                    request.operation.queuePriority = .high
                    request.operation.qualityOfService = .userInitiated
                    request.admissionTask?.cancel()
                    request.admissionTask = nil
                }
                let operation = request.operation
                lock.unlock()
                if purpose == .info { submit(key: key, operation: operation) }
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(waiterID, for: key)
        }
    }

    private func makeRequest(key: String, sourceAccess: MediaReadAccess?,
                             work: @escaping @Sendable () -> HistogramAnalysis?) -> Request {
        let request = Request(sourceAccess: sourceAccess)
        let id = request.id
        let readAccess = request.readAccess
        let operation = request.operation
        operation.completionBlock = { [weak self] in
            readAccess.finish()
            self?.resumeRetiredWaiters(of: id)
        }
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let operation, !operation.isCancelled else { return }
            defer { readAccess.finish() }
            finish(key: key, operation: operation, result: autoreleasepool(invoking: work))
        }
        return request
    }

    private func submitWhenQuiet(key: String, operation: BlockOperation) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [weak self, weak operation, foregroundWork] in
            guard await foregroundWork.waitForBackgroundAdmission(), !Task.isCancelled,
                  let self, let operation else { return }
            submit(key: key, operation: operation)
        }
    }

    private func submit(key: String, operation: BlockOperation) {
        let admitted = lock.withLock {
            guard let request = inFlight[key], request.operation === operation,
                  !request.submitted, !operation.isCancelled else { return false }
            request.submitted = true
            request.admissionTask = nil
            return true
        }
        if admitted { queue.addOperation(operation) }
    }

    private func finish(key: String, operation: BlockOperation, result: HistogramAnalysis?) {
        lock.lock()
        guard let request = inFlight[key], request.operation === operation else {
            lock.unlock()
            return
        }
        inFlight.removeValue(forKey: key)
        if let result, !operation.isCancelled {
            cache[key] = result
            touch(key)
            while cacheOrder.count > cacheLimit {
                cache.removeValue(forKey: cacheOrder.removeFirst())
            }
        }
        lock.unlock()
        for waiter in request.waiters.values { waiter.continuation.resume(returning: result) }
    }

    /// Dropping the final waiter also drops the queued analysis. A running
    /// decode is allowed to finish safely, but it cannot publish a stale
    /// result because its in-flight entry has already been removed.
    /// Cancelled background waiters settle after native worker exit so their
    /// scheduler retains folder access; Info waiters remain immediate.
    private func cancelWaiter(_ waiterID: UUID, for key: String) {
        lock.lock()
        guard let request = inFlight[key], let waiter = request.waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }
        if request.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            request.admissionTask?.cancel()
            // Cancel before checking execution: a queued operation that starts
            // concurrently must either skip its block or own the running lane.
            request.operation.cancel()
            if !request.submitted { request.readAccess.finish() }
        }
        if waiter.waitsForWorkerExit, request.operation.isExecuting {
            retiredWaiters[request.id, default: []].append(waiter.continuation)
            lock.unlock()
            return
        }
        lock.unlock()
        waiter.continuation.resume(returning: nil)
    }

    private func resumeRetiredWaiters(of id: UUID) {
        let waiters = lock.withLock { retiredWaiters.removeValue(forKey: id) ?? [] }
        for waiter in waiters { waiter.resume(returning: nil) }
    }

    /// Call with the lock held.
    private func touchedResult(_ key: String) -> HistogramAnalysis? {
        guard let result = cache[key] else { return nil }
        touch(key)
        return result
    }

    private func touch(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    #if LOUPPE_TEST_SEAMS
    func waiterCountForTesting(key: String) -> Int {
        lock.withLock { inFlight[key]?.waiters.count ?? 0 }
    }
    #endif
}
