import AppKit

/// Decoded Fit previews within a count and byte limit. Unlike `NSCache`, which
/// after a jump keeps older photos and drops the ones just decoded, this always
/// drops the photo used longest ago. Prefetch marks its photos as used, so the
/// photo on screen leaves last.
// @unchecked Sendable: `lock` guards all mutable state.
final class DecodedImageCache: @unchecked Sendable {
    private struct Entry {
        let image: NSImage
        let cost: Int
        var lastUse: UInt64
    }

    private let countLimit: Int
    private let costLimit: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var cost = 0
    private var uses: UInt64 = 0
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])

    init(countLimit: Int, costLimit: Int) {
        self.countLimit = countLimit
        self.costLimit = costLimit
        memoryPressure.setEventHandler { [weak self] in self?.keepOnlyLastUsed() }
        memoryPressure.activate()
    }

    deinit { memoryPressure.cancel() }

    func image(forKey key: String) -> NSImage? {
        lock.withLock {
            guard entries[key] != nil else { return nil }
            uses &+= 1
            entries[key]!.lastUse = uses
            return entries[key]!.image
        }
    }

    /// Returns what left the cache. A caller holding a lock keeps it until it
    /// unlocks: freeing 40-50 MiB of pixels takes time.
    @discardableResult
    func insert(_ image: NSImage, forKey key: String, cost newCost: Int) -> [NSImage] {
        lock.withLock {
            uses &+= 1
            var removed: [NSImage] = []
            if let replaced = entries.updateValue(Entry(image: image, cost: newCost, lastUse: uses), forKey: key) {
                cost -= replaced.cost
                removed.append(replaced.image)
            }
            cost += newCost
            while entries.count > countLimit || cost > costLimit,
                  let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
                entries[oldest.key] = nil
                cost -= oldest.value.cost
                removed.append(oldest.value.image)
            }
            return removed
        }
    }

    /// Most wanted first: the first key leaves last.
    func markUsed(_ keys: [String]) {
        lock.withLock {
            for key in keys.reversed() where entries[key] != nil {
                uses &+= 1
                entries[key]!.lastUse = uses
            }
        }
    }

    func removeAll() {
        let removed = lock.withLock {
            defer { entries = [:]; cost = 0 }
            return entries
        }
        withExtendedLifetime(removed) {}
    }

    /// Memory pressure: the photo used last is normally the one on screen,
    /// which the view holds anyway.
    func keepOnlyLastUsed() {
        let removed = lock.withLock {
            let all = entries
            entries = entries.filter { $0.value.lastUse == uses }
            cost = entries.values.reduce(0) { $0 + $1.cost }
            return all
        }
        withExtendedLifetime(removed) {}
    }
}
