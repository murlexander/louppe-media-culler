import AppKit

/// The small preview in the header of a JPEG XL photo, or of a JPEG on a camera.
// @unchecked Sendable: `lock` guards everything that changes.
final class HeaderPreviewPipeline: @unchecked Sendable {
    private let diskCache: ThumbnailDiskCache
    /// Header reads: tiny, serial, never on a decode lane.
    private let queue = DispatchQueue(label: "louppe.header-preview", qos: .userInitiated)
    private let lock = NSLock()
    // Pictures are kept for the window only, and nil for a header that has
    // none, so each is read once.
    private var inFlight: [String: Request] = [:]
    private var window: Set<String> = []
    private var previews: [String: NSImage?] = [:]
    #if LOUPPE_TEST_SEAMS
    /// Runs before each header read, so a test can hold one.
    var beforeReadForTesting: (@Sendable (URL) -> Void)?
    #endif

    init(diskCache: ThumbnailDiskCache) { self.diskCache = diskCache }

    /// The camera's own small preview from the header of a JPEG XL photo or a
    /// JPEG on a camera, shown until the thumbnail or the full preview arrives.
    /// It never decodes the photo.
    /// Nil when the disk has a thumbnail, which is sharper.
    func preview(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> NSImage? {
        guard ImagePipeline.hasHeaderPreview(item), !Task.isCancelled else { return nil }
        let key = ImagePipeline.cacheKey(for: item)
        if let known = lock.withLock({ previews[key] }) { return known }
        // Before the queue, which a sleeping drive can hold.
        guard !FileManager.default.fileExists(atPath: diskCache.url(for: key).path)
        else { return nil }
        let revision = MediaSourceRevision(item)
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    return continuation.resume(returning: nil)
                }
                if let pending = inFlight[key] {
                    pending.readAccess.retainIfNeeded(sourceAccess)
                    pending.waiters[waiter] = continuation
                    return lock.unlock()
                }
                let request = Request(readAccess: MediaOperationReadAccess(sourceAccess), waiters: [waiter: continuation])
                inFlight[key] = request
                lock.unlock()
                queue.async { [self] in read(request, key: key, revision: revision) }
            }
        } onCancel: {
            cancel(waiter, key: key)
        }
    }

    /// Only these photos' previews are kept.
    func prefetch(_ photos: [PhotoItem], sourceAccess: MediaReadAccess?) -> Task<Void, Never>? {
        let keys = Set(photos.map(ImagePipeline.cacheKey))
        lock.withLock {
            window = keys
            previews = previews.filter { keys.contains($0.key) }
        }
        guard !photos.isEmpty else { return nil }
        return Task.detached(priority: .userInitiated) { [self] in
            for photo in photos where !Task.isCancelled { _ = await preview(for: photo, sourceAccess: sourceAccess) }
        }
    }

    /// Synchronous lookup for the frame of a step.
    func cached(for item: PhotoItem) -> NSImage? {
        guard ImagePipeline.hasHeaderPreview(item) else { return nil }
        return lock.withLock { previews[ImagePipeline.cacheKey(for: item)] ?? nil }
    }

    /// Guarded by `lock`.
    private final class Request: @unchecked Sendable {
        let readAccess: MediaOperationReadAccess
        var waiters: [UUID: CheckedContinuation<NSImage?, Never>]
        var isReading = false

        init(readAccess: MediaOperationReadAccess, waiters: [UUID: CheckedContinuation<NSImage?, Never>]) {
            self.readAccess = readAccess
            self.waiters = waiters
        }
    }

    private func read(_ request: Request, key: String, revision: MediaSourceRevision) {
        let isWanted = lock.withLock {
            request.isReading = inFlight[key] === request
            return request.isReading
        }
        guard isWanted else { return }
        #if LOUPPE_TEST_SEAMS
        beforeReadForTesting?(revision.url)
        #endif
        let image = autoreleasepool { revision.read { JPEGXLHeaderPreview.image(url: revision.url) } }
        let waiters = lock.withLock {
            inFlight[key] = nil
            if window.contains(key) { previews[key] = .some(image) }
            return request.waiters
        }
        request.readAccess.finish()
        waiters.values.forEach { $0.resume(returning: image) }
    }

    /// Holding an arrow key on a sleeping drive leaves many requests behind one
    /// read. One nobody waits for any more gives its folder access back at once;
    /// the executing read keeps its own until it exits.
    private func cancel(_ waiter: UUID, key: String) {
        let (continuation, retired) = lock.withLock { () -> (CheckedContinuation<NSImage?, Never>?, Request?) in
            guard let request = inFlight[key], let continuation = request.waiters.removeValue(forKey: waiter) else { return (nil, nil) }
            guard request.waiters.isEmpty, !request.isReading else { return (continuation, nil) }
            inFlight[key] = nil
            return (continuation, request)
        }
        retired?.readAccess.finish()
        continuation?.resume(returning: nil)
    }
}
