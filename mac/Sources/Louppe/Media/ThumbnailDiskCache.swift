import AppKit
import ImageIO
import OSLog

/// Grid thumbnails on disk: reading them back, queued writes, the size ceiling
/// and pruning. The pipeline owns one and decides which pixels to keep.
// @unchecked Sendable: `lock` guards everything that changes.
final class ThumbnailDiskCache: @unchecked Sendable {
    private let foregroundWork: ForegroundWorkCoordinator
    private let queue = DispatchQueue(label: "louppe.thumbnail-disk-cache", qos: .utility)
    let root: URL
    // A fast scroll decodes faster than one lane writes; what doesn't fit is decoded again later.
    // Count also bounds tiny images/queue bookkeeping; the active write counts.
    // A thumbnail the cue walk built may go one over the limit.
    static let pendingWriteByteLimit = 24 * 1024 * 1024
    static let pendingWriteCountLimit = 96
    private let lock = NSLock()
    private var writes: [URL: CGImage] = [:]
    private var writeOrder: [URL] = []
    private var writeBytes = 0
    private var drainScheduled = false
    private var writeWaiters: [CheckedContinuation<Void, Never>] = []
    /// The 512 MiB disk ceiling. A pass that finds more evicts the oldest
    /// entries down to the ceiling minus one live-maintenance interval.
    static let defaultByteLimit: Int64 = 512 * 1024 * 1024
    /// Live enforcement between daily passes: bytes this process may write
    /// before its first pass, and the eviction hysteresis below the ceiling.
    static let liveMaintenanceWriteInterval: Int64 = 64 * 1024 * 1024
    private let byteLimit: Int64
    private let liveMaintenanceInterval: Int64?
    private let maintenanceRecordsDefaults: Bool
    // Guarded by `lock`. One maintenance pass at a time; later passes
    // start from completed writes, never from per-thumbnail directory walks.
    private var maintenanceRunning = false
    private var knownBytes: Int64?
    private var bytesSinceMaintenance: Int64 = 0
    private var maintenanceFailureStreak = 0
    private var maintenancePassCount = 0
    private var maintenanceStartCount = 0
    private var activeMaintenancePasses = 0
    private var peakMaintenancePasses = 0
    private let testingRemover: (@Sendable (URL) throws -> Void)?
    private static let maintenanceLogger = Logger(subsystem: "com.alexandermarkin.louppe",
                                                  category: "ThumbnailCacheMaintenance")
    private static let lastPruneDefaultsKey =
        "LouppeThumbnailCacheLastPrune"

    static var sharedRoot: URL {
        (RebuildableCacheLocation.root ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Louppe/Thumbnails", isDirectory: true)
    }

    init(root: URL, schedulesMaintenance: Bool, byteLimit: Int64, liveMaintenanceWriteInterval: Int64?,
         foregroundWork: ForegroundWorkCoordinator, remover: (@Sendable (URL) throws -> Void)?) {
        self.foregroundWork = foregroundWork
        self.root = root
        testingRemover = remover
        self.byteLimit = max(1, byteLimit)
        // Test hosts never prune unless a focused test injects small limits.
        liveMaintenanceInterval = schedulesMaintenance
            ? Self.liveMaintenanceWriteInterval
            : liveMaintenanceWriteInterval.map { max(1, $0) }
        maintenanceRecordsDefaults = schedulesMaintenance
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard schedulesMaintenance else { return }
        let lastPrunedAt = UserDefaults.standard.object(
            forKey: Self.lastPruneDefaultsKey
        ) as? Date
        if Self.shouldPrune(
            lastPrunedAt: lastPrunedAt,
            now: Date()
        ) {
            // Cache maintenance can stat thousands of files. Give launch,
            // Gallery rendering, and the first Grid switch uncontested I/O;
            // one delayed daily pass is sufficient for a 90-day cache.
            queue.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.startMaintenanceIfIdle()
            }
        }
    }

    func url(for key: String) -> URL { root.appendingPathComponent(Self.fileName(for: key)) }

    /// The stored thumbnail, or pixels still waiting for their write.
    /// `v5Key` names the same pixels in an older cache.
    func image(at url: URL, v5Key: @autoclosure () -> String) -> CGImage? {
        if let stored = Self.storedThumbnail(at: url) { return stored }
        // A background build's pixels wait here until their write lands.
        if let unwritten = lock.withLock({ writes[url] }) { return unwritten }
        return promoteV5Thumbnail(self.url(for: v5Key()), to: url)
    }

    /// Test synchronization boundary for best-effort cache promotions/writes.
    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if drainScheduled {
                writeWaiters.append(continuation)
                lock.unlock()
            } else {
                lock.unlock()
                continuation.resume()
            }
        }
    }

    /// `builtForDisk`: a background thumbnail, decoded for this write and
    /// held nowhere else. Reserve one extra thumbnail slot against a tile
    /// burst. The cue walk doesn't wait for its writes.
    func enqueueWrite(image: CGImage, url: URL, builtForDisk: Bool = false) {
        lock.lock()
        let cost = ImagePipeline.cost(of: image)
        guard writes[url] == nil else {
            lock.unlock()
            return // Already queued for this key.
        }
        let reservedCount = builtForDisk ? 1 : 0
        let reservedBytes = builtForDisk ? cost : 0
        guard writes.count < Self.pendingWriteCountLimit + reservedCount,
              cost <= Self.pendingWriteByteLimit + reservedBytes - writeBytes else {
            lock.unlock()
            return // Cache output is optional; visible pixels have priority.
        }
        let startsDrain = !drainScheduled
        drainScheduled = true
        writes[url] = image
        writeOrder.append(url)
        writeBytes += cost
        lock.unlock()
        if startsDrain {
            // One task owns the drain, with one queued write at a time. Waiting
            // for admission occupies neither the disk queue nor a decode lane.
            Task.detached(priority: .utility) { [self] in await drainWrites() }
        }
    }

    private func drainWrites() async {
        while true {
            let state: ((url: URL, image: CGImage)?, [CheckedContinuation<Void, Never>]) = lock.withLock {
                guard let url = writeOrder.first, let image = writes[url] else {
                    drainScheduled = false
                    let waiters = writeWaiters
                    writeWaiters.removeAll()
                    return (nil, waiters)
                }
                return ((url, image), [])
            }
            guard let write = state.0 else {
                for waiter in state.1 { waiter.resume() }
                return
            }
            // The active candidate stays charged to the byte/count limits while
            // suspended. These optional cache bytes never delay visible pixels.
            _ = await foregroundWork.waitForBackgroundAdmission()
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let written: Int64 = autoreleasepool {
                        let rep = NSBitmapImageRep(cgImage: write.image)
                        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
                              (try? jpeg.write(to: write.url, options: .atomic)) != nil else { return 0 }
                        return Int64(jpeg.count)
                    }
                    let startsMaintenance = lock.withLock {
                        writeBytes -= ImagePipeline.cost(of: write.image)
                        writes.removeValue(forKey: write.url)
                        writeOrder.removeFirst()
                        bytesSinceMaintenance += written
                        return claimLiveMaintenanceLocked()
                    }
                    if startsMaintenance { runClaimedMaintenance() }
                    continuation.resume()
                }
            }
        }
    }

    /// A picture of the disk cache. It is a tile's size already, so nothing about it needs reading first.
    private static func storedThumbnail(at url: URL) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: ImagePipeline.thumbPixelSize] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, ImagePipeline.sourceOptions as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return ImagePipeline.surfaceBacked(image) ?? image
    }

    /// v5 keys add the mount root and device number to every v6 field, so a
    /// v5 entry for the current identity holds valid v6 pixels. One atomic
    /// rename moves it without re-encoding and removes the v5 name. If a
    /// racing operation already moved it, read the v6 file that it left.
    /// A corrupt promoted file falls through to a fresh source decode, whose
    /// atomic write replaces it.
    private func promoteV5Thumbnail(_ v5URL: URL, to url: URL) -> CGImage? {
        guard v5URL != url else { return nil }
        let renamed = v5URL.withUnsafeFileSystemRepresentation { source in
            url.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return false }
                return Darwin.rename(source, destination) == 0
            }
        }
        guard renamed || FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Self.storedThumbnail(at: url)
    }

    static func fileName(for key: String) -> String {
        // Stable, filesystem-safe name derived from the cache key.
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx.jpg", hash)
    }

    static func shouldPrune(
        lastPrunedAt: Date?,
        now: Date
    ) -> Bool {
        guard let lastPrunedAt else { return true }
        let elapsed = now.timeIntervalSince(lastPrunedAt)
        // A clock correction or corrupt future timestamp must not suppress
        // maintenance until wall time eventually catches up.
        guard elapsed >= 0 else { return true }
        return elapsed >= 24 * 60 * 60
    }

    /// Called under `lock` after a completed write. Before this process
    /// knows the cache total, one interval of writes starts a pass; afterwards
    /// a pass starts only when the known total plus later writes exceeds the
    /// ceiling. The flag prevents overlapping launch and live passes.
    private func claimLiveMaintenanceLocked() -> Bool {
        guard let interval = liveMaintenanceInterval, !maintenanceRunning,
              bytesSinceMaintenance >= Self.maintenanceBackoffBytes(
                interval: interval, consecutiveFailures: maintenanceFailureStreak)
        else { return false }
        let due = knownBytes.map { $0 + bytesSinceMaintenance > byteLimit }
            ?? (bytesSinceMaintenance >= interval)
        if due { maintenanceRunning = true }
        return due
    }

    /// Writes required before a live pass retries after failed passes: one
    /// interval, doubling per consecutive failure up to eight. A successful
    /// pass resets the streak; the daily launch pass ignores it.
    static func maintenanceBackoffBytes(interval: Int64, consecutiveFailures: Int) -> Int64 {
        guard consecutiveFailures > 0 else { return 0 }
        let factor = Int64(1) << min(consecutiveFailures - 1, 3)
        let (bytes, overflow) = interval.multipliedReportingOverflow(by: factor)
        return overflow ? .max : bytes
    }

    private func startMaintenanceIfIdle() {
        let claimed = lock.withLock {
            guard !maintenanceRunning else { return false }
            maintenanceRunning = true
            return true
        }
        if claimed { runClaimedMaintenance() }
    }

    private func runClaimedMaintenance() {
        Task.detached(priority: .utility) { [self] in
            lock.withLock {
                bytesSinceMaintenance = 0
                maintenanceStartCount += 1
                activeMaintenancePasses += 1
                peakMaintenancePasses = max(peakMaintenancePasses, activeMaintenancePasses)
            }
            let result = await pruneWithAdmission()
            let (continues, failures) = lock.withLock {
                activeMaintenancePasses -= 1
                maintenanceRunning = false
                maintenancePassCount += 1
                // Writes during the pass may already be in the walked total;
                // counting them again only makes the next pass earlier.
                // Undeleted files remain in a fully listed total.
                knownBytes = result.totalIsKnown ? result.remainingBytes : nil
                maintenanceFailureStreak = result.succeeded ? 0 : maintenanceFailureStreak + 1
                // Writes that finished during the pass could not claim it; chain
                // one more pass now rather than waiting for a later write.
                return (result.succeeded && claimLiveMaintenanceLocked(), maintenanceFailureStreak)
            }
            if result.succeeded {
                if maintenanceRecordsDefaults {
                    UserDefaults.standard.set(Date(), forKey: Self.lastPruneDefaultsKey)
                }
            } else {
                // Counts and error codes only; cache paths stay out of logs.
                let error = result.firstDeletionError.map { "\($0.domain):\($0.code)" } ?? "none"
                Self.maintenanceLogger.error("""
                    Thumbnail cache maintenance failed: listed=\(result.totalIsKnown, privacy: .public) \
                    failedDeletions=\(result.failedDeletions, privacy: .public) \
                    failedBytes=\(result.failedDeletionBytes, privacy: .public) \
                    error=\(error, privacy: .public) consecutiveFailures=\(failures, privacy: .public)
                    """)
            }
            if continues { runClaimedMaintenance() }
        }
    }

    /// One utility task and one serial-queue batch at a time. Admission has a
    /// fixed maximum deferral, so repeated interaction cannot starve pruning.
    private func pruneWithAdmission(
        onBatch: (@Sendable (Int) -> Void)? = nil
    ) async -> PruneResult {
        let pass = PrunePass(root: root, limit: byteLimit,
                             target: Self.evictionTarget(limit: byteLimit, interval: liveMaintenanceInterval),
                             remover: testingRemover)
        while await foregroundWork.waitForBackgroundAdmission() {
            let done = await withCheckedContinuation { continuation in
                queue.async {
                    let done = autoreleasepool { pass.processBatch() }
                    onBatch?(pass.lastBatchCount)
                    continuation.resume(returning: done)
                }
            }
            if done { return pass.result(completed: true) }
        }
        return pass.result(completed: false)
    }

    /// Hysteresis keeps a full cache from walking its directory after every
    /// few writes; tiny injected limits keep at least half of the ceiling.
    static func evictionTarget(limit: Int64, interval: Int64?) -> Int64 {
        max(limit / 2, limit - (interval ?? liveMaintenanceWriteInterval))
    }

    #if LOUPPE_TEST_SEAMS
    func pruneForTesting(onBatch: (@Sendable (Int) -> Void)? = nil) async -> Bool {
        await pruneWithAdmission(onBatch: onBatch).succeeded
    }

    var maintenanceForTesting: (running: Bool, passes: Int, knownBytes: Int64?, consecutiveFailures: Int) {
        lock.withLock { (maintenanceRunning, maintenancePassCount, knownBytes, maintenanceFailureStreak) }
    }

    func startMaintenanceForTesting() { startMaintenanceIfIdle() }

    /// Claimed passes, including any not yet running their first batch.
    var maintenanceStartsForTesting: Int {
        lock.withLock { maintenanceStartCount + (maintenanceRunning && activeMaintenancePasses == 0 ? 1 : 0) }
    }

    var maintenancePeakConcurrencyForTesting: Int { lock.withLock { peakMaintenancePasses } }
    #endif

    /// Outcome of one maintenance pass. Files that could not be deleted stay
    /// in `remainingBytes`; any failed deletion makes the pass a failure.
    struct PruneResult: Sendable {
        /// The whole directory was listed, so `remainingBytes` is the total.
        var totalIsKnown: Bool
        var failedDeletions: Int
        var failedDeletionBytes: Int64
        var firstDeletionError: (domain: String, code: Int)?
        var remainingBytes: Int64
        var succeeded: Bool { totalIsKnown && failedDeletions == 0 }
    }

    /// Accessed serially by the disk queue.
    /// Directory enumeration does not prefetch resource values for all entries.
    private final class PrunePass: @unchecked Sendable {
        static let batchLimit = 64
        private let root: URL
        private let limit: Int64
        private let target: Int64
        private let fm: FileManager
        private let remove:(URL) throws -> Void
        private let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        private let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        private var enumerator: FileManager.DirectoryEnumerator?
        private var started = false
        private var enumerated = false
        private var files: [(url: URL, size: Int64, date: Date)] = []
        private var total: Int64 = 0
        private var evictionIndex = 0
        private var listingSucceeded = true
        private var failedDeletions = 0
        private var failedDeletionBytes: Int64 = 0
        private var firstDeletionError: (domain: String, code: Int)?
        private(set) var lastBatchCount = 0

        init(root: URL, limit: Int64, target: Int64,
             remover: (@Sendable (URL) throws -> Void)? = nil) {
            self.root = root
            self.limit = limit
            self.target = min(limit, max(0, target))
            let fm = FileManager()
            self.fm = fm
            if let remover { remove = remover } else { remove = { try fm.removeItem(at: $0) } }
        }

        /// `completed` is false when admission ended the pass early.
        func result(completed: Bool) -> PruneResult {
            PruneResult(totalIsKnown: completed && enumerated && listingSucceeded,
                            failedDeletions: failedDeletions, failedDeletionBytes: failedDeletionBytes,
                            firstDeletionError: firstDeletionError, remainingBytes: total)
        }

        /// An undeleted file is still on disk: callers keep it in `total`.
        private func delete(_ url: URL, size: Int64) -> Bool {
            do {
                try remove(url)
                return true
            } catch {
                failedDeletions += 1
                failedDeletionBytes += size
                if firstDeletionError == nil {
                    let error = error as NSError
                    firstDeletionError = (error.domain, error.code)
                }
                return false
            }
        }

        func processBatch() -> Bool {
            lastBatchCount = 0
            if !started {
                started = true
                enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                           options: [.skipsSubdirectoryDescendants],
                                           errorHandler: { [weak self] _, _ in
                    self?.listingSucceeded = false
                    return false
                })
                guard enumerator != nil else { listingSucceeded = false; return true }
            }
            if !enumerated {
                for _ in 0..<Self.batchLimit {
                    guard let url = enumerator?.nextObject() as? URL else {
                        enumerated = true
                        enumerator = nil
                        files.sort { $0.date < $1.date }
                        return total <= limit || !listingSucceeded
                    }
                    lastBatchCount += 1
                    guard let values = try? url.resourceValues(forKeys: keys),
                          values.isRegularFile == true else { continue }
                    let date = values.contentModificationDate ?? .distantPast
                    let size = Int64(values.fileSize ?? 0)
                    if date < cutoff {
                        // Not an eviction candidate: one attempt per pass.
                        if !delete(url, size: size) { total += size }
                    } else {
                        files.append((url, size, date))
                        total += size
                    }
                }
                return false
            }
            // Only an over-limit total reaches eviction. Evicting to the lower
            // target means the next live pass needs another interval of writes.
            while evictionIndex < files.count && total > target
                    && lastBatchCount < Self.batchLimit {
                let file = files[evictionIndex]
                evictionIndex += 1
                lastBatchCount += 1
                if delete(file.url, size: file.size) { total -= file.size }
            }
            return total <= target || evictionIndex == files.count
        }
    }
}
