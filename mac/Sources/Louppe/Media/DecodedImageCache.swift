import AppKit

/// Decoded Fit previews, or thumbnails, within a count and byte limit. Unlike
/// `NSCache`, which can keep older photos and drop the ones just decoded, this
/// always drops the photo used longest ago. Prefetch marks its photos as used, so
/// the photo on screen leaves last.
// @unchecked Sendable: `lock` guards all mutable state.
final class DecodedImageCache: @unchecked Sendable {
    /// `entries` owns these. The links only give the order of use, so that the
    /// main thread never waits for a search through every thumbnail.
    private final class Entry {
        let key: String
        let image: NSImage
        let cost: Int
        unowned(unsafe) var older: Entry?
        unowned(unsafe) var newer: Entry?

        init(key: String, image: NSImage, cost: Int) {
            self.key = key
            self.image = image
            self.cost = cost
        }
    }

    private let countLimit: Int
    private let costLimit: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var oldest: Entry?
    private var newest: Entry?
    private var cost = 0
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])

    /// Under memory pressure only the `keptUnderPressure` images used last stay.
    /// The views hold what is on screen anyway.
    init(countLimit: Int, costLimit: Int, keptUnderPressure: Int) {
        self.countLimit = countLimit
        self.costLimit = costLimit
        memoryPressure.setEventHandler { [weak self] in self?.keepLastUsed(keptUnderPressure) }
        memoryPressure.activate()
    }

    deinit { memoryPressure.cancel() }

    func image(forKey key: String) -> NSImage? {
        lock.withLock {
            guard let entry = entries[key] else { return nil }
            markUsed(entry)
            return entry.image
        }
    }

    /// Returns what left the cache. A caller holding a lock keeps it until it
    /// unlocks: freeing 40-50 MiB of pixels takes time.
    @discardableResult
    func insert(_ image: NSImage, forKey key: String, cost newCost: Int) -> [NSImage] {
        lock.withLock {
            var removed: [NSImage] = []
            if let replaced = entries[key] { removed.append(remove(replaced)) }
            let entry = Entry(key: key, image: image, cost: newCost)
            entries[key] = entry
            append(entry)
            cost += newCost
            while entries.count > countLimit || cost > costLimit, let oldest {
                removed.append(remove(oldest))
            }
            return removed
        }
    }

    /// Most wanted first: the first key leaves last.
    func markUsed(_ keys: [String]) {
        lock.withLock {
            for key in keys.reversed() {
                if let entry = entries[key] { markUsed(entry) }
            }
        }
    }

    func removeAll() { keepLastUsed(0) }

    func keepLastUsed(_ count: Int) {
        let removed = lock.withLock {
            var removed: [NSImage] = []
            while entries.count > count, let oldest { removed.append(remove(oldest)) }
            return removed
        }
        withExtendedLifetime(removed) {}
    }

    #if LOUPPE_TEST_SEAMS
    func removeForTesting(_ key: String) {
        lock.withLock { if let entry = entries[key] { _ = remove(entry) } }
    }
    #endif

    // The functions below need `lock`.

    private func markUsed(_ entry: Entry) {
        guard entry !== newest else { return }
        unlink(entry)
        append(entry)
    }

    private func remove(_ entry: Entry) -> NSImage {
        unlink(entry)
        cost -= entry.cost
        entries[entry.key] = nil
        return entry.image
    }

    private func append(_ entry: Entry) {
        entry.older = newest
        newest?.newer = entry
        newest = entry
        if oldest == nil { oldest = entry }
    }

    private func unlink(_ entry: Entry) {
        if let older = entry.older { older.newer = entry.newer } else { oldest = entry.newer }
        if let newer = entry.newer { newer.older = entry.older } else { newest = entry.older }
        entry.older = nil
        entry.newer = nil
    }
}
