import AppKit

/// One bounded queue that turns Gallery's decoded preview into a layer drawn
/// over it: clipping colors or focus peaking. The caller hands over pixels it
/// already has; nothing is read from disk. Requests for the same layer share
/// one render, and retired waiters drop queued pixels.
final class PixelLayerLane: @unchecked Sendable {
    private final class Request {
        let operation = BlockOperation()
        var source: CGImage?
        var waiters: [UUID: CheckedContinuation<NSImage?, Never>] = [:]

        init(source: CGImage) { self.source = source }
    }

    /// Two layers and 128 MiB are targets: NSCache may evict earlier under
    /// memory pressure (the layer is then recomputed) and does not enforce
    /// the cost limit strictly.
    private let cache = NSCache<NSString, NSImage>()
    private let queue: OperationQueue
    private let lock = NSLock()
    private var inFlight: [String: Request] = [:]

    init(name: String, width: Int, queue: OperationQueue = OperationQueue()) {
        queue.name = name
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .userInitiated
        self.queue = queue
        cache.countLimit = 2
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    func cached(_ key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func layer(forKey key: String, source: CGImage,
               render: @escaping @Sendable (CGImage) -> CGImage?) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cached(key) { return cached }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = cached(key) {
                    lock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                if let shared = inFlight[key] {
                    shared.waiters[waiterID] = continuation
                    lock.unlock()
                    return
                }
                let request = Request(source: source)
                request.waiters[waiterID] = continuation
                let operation = request.operation
                // The request owns queued pixels. This block captures only
                // identity, so cancellation can release them immediately even
                // if OperationQueue retains the cancelled block.
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation,
                          let source = takeSource(key: key, operation: operation) else { return }
                    finish(key: key, operation: operation, rendered: autoreleasepool { render(source) })
                }
                operation.qualityOfService = .userInitiated
                inFlight[key] = request
                lock.unlock()
                queue.addOperation(operation)
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(waiterID, key: key)
        }
    }

    /// Frees the cached layers and retires queued or running work, whose
    /// results are then neither delivered nor cached.
    func removeAll() {
        lock.lock()
        let retired = Array(inFlight.values)
        inFlight.removeAll()
        for request in retired {
            request.source = nil
            request.operation.cancel()
        }
        cache.removeAllObjects()
        lock.unlock()
        for request in retired {
            for waiter in request.waiters.values { waiter.resume(returning: nil) }
        }
    }

    private func takeSource(key: String, operation: BlockOperation) -> CGImage? {
        lock.withLock {
            guard let request = inFlight[key], request.operation === operation,
                  !operation.isCancelled else { return nil }
            defer { request.source = nil }
            return request.source
        }
    }

    private func cancelWaiter(_ waiterID: UUID, key: String) {
        lock.lock()
        guard let request = inFlight[key], let waiter = request.waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }
        if request.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            request.source = nil
            // A running render still owns its place in the lane until it exits.
            request.operation.cancel()
        }
        lock.unlock()
        waiter.resume(returning: nil)
    }

    private func finish(key: String, operation: BlockOperation, rendered: CGImage?) {
        let image = rendered.map { NSImage(cgImage: $0, size: .zero) }
        lock.lock()
        guard let request = inFlight[key], request.operation === operation else {
            lock.unlock()
            return
        }
        inFlight.removeValue(forKey: key)
        if let rendered, let image, !operation.isCancelled {
            cache.setObject(image, forKey: key as NSString, cost: rendered.bytesPerRow * rendered.height)
        }
        lock.unlock()
        for waiter in request.waiters.values { waiter.resume(returning: image) }
    }

    #if LOUPPE_TEST_SEAMS
    func waiterCountForTesting(key: String) -> Int {
        lock.withLock { inFlight[key]?.waiters.count ?? 0 }
    }

    func waitForWorkForTesting() async {
        await withCheckedContinuation { continuation in
            let barrier = BlockOperation { continuation.resume() }
            for operation in queue.operations { barrier.addDependency(operation) }
            queue.addOperation(barrier)
        }
    }
    #endif
}
