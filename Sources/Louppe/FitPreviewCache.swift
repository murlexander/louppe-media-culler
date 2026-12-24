import AppKit

/// Decoded Fit previews within a count and byte limit. Unlike `NSCache`, which
/// after a jump keeps older photos and drops the ones just decoded, this keeps
/// the photo on screen and its prefetch window; the photo used longest ago
/// leaves first.
// @unchecked Sendable: `lock` guards all mutable state.
final class FitPreviewCache: @unchecked Sendable {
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
    /// The photo on screen first, then its neighbours, most wanted first.
    private var window: [String] = []
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])

    init(countLimit: Int, costLimit: Int) {
        self.countLimit = countLimit
        self.costLimit = costLimit
        memoryPressure.setEventHandler { [weak self] in self?.keepOnlyCurrent() }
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

    func insert(_ image: NSImage, forKey key: String, cost newCost: Int) {
        // Freeing 40-50 MiB of pixels stays outside the lock.
        let evicted: [Entry] = lock.withLock {
            uses &+= 1
            let replaced = entries.updateValue(Entry(image: image, cost: newCost, lastUse: uses), forKey: key)
            cost += newCost - (replaced?.cost ?? 0)
            return [replaced].compactMap { $0 } + evictLocked()
        }
        withExtendedLifetime(evicted) {}
    }

    /// The photo on screen, then its neighbours in decode order.
    func setWindow(_ keys: [String]) { lock.withLock { window = keys } }

    func removeAll() {
        let removed = lock.withLock {
            defer { entries = [:]; cost = 0 }
            return entries
        }
        withExtendedLifetime(removed) {}
    }

    /// Memory pressure: the view holds the photo on screen anyway.
    func keepOnlyCurrent() {
        let removed = lock.withLock {
            let all = entries
            entries = entries.filter { $0.key == window.first }
            cost = entries.values.reduce(0) { $0 + $1.cost }
            return all
        }
        withExtendedLifetime(removed) {}
    }

    /// Outside the window the longest unused goes first. A window over the
    /// limit by itself loses its last neighbours, never the photo on screen.
    private func evictLocked() -> [Entry] {
        var evicted: [Entry] = []
        while entries.count > countLimit || cost > costLimit {
            let leaving = entries.lazy.filter { !self.window.contains($0.key) }
                .min { $0.value.lastUse < $1.value.lastUse }?.key
                ?? window.dropFirst().last { entries[$0] != nil }
            guard let leaving, let entry = entries.removeValue(forKey: leaving) else { break }
            cost -= entry.cost
            evicted.append(entry)
        }
        return evicted
    }
}
