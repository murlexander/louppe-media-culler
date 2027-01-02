import Foundation

/// Lets a distant current photo's unread metadata go first.
final class OpeningMetadataInterest: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String?

    func setCurrentPhysicalFileID(_ id: String?) {
        lock.lock()
        current = id
        lock.unlock()
    }

    var currentPhysicalFileID: String? {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

/// One coalescing buffer per opening, so workers never enqueue a UI task per
/// file.
final class SessionOpeningMetadataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: PhotoItem] = [:]

    func append(_ item: PhotoItem) {
        lock.withLock { pending[item.id] = item }
    }

    func take() -> [PhotoItem] {
        lock.withLock {
            let result = Array(pending.values)
            pending.removeAll(keepingCapacity: true)
            return result
        }
    }
}
