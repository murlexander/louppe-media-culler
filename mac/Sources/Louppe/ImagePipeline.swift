import Accelerate
import Foundation
import AppKit
import ImageIO
import AVFoundation
import MetalPerformanceShaders
import OSLog
import VideoToolbox

/// When the Fit photo is asked for after a step, for the view and the session alike.
@MainActor
enum FitRequestTiming {
    nonisolated static let debounceNanoseconds: UInt64 = 40_000_000
    /// A photo change this long after the previous one is not key repeat.
    nonisolated static let isolatedStepInterval: Duration = .milliseconds(150)
    #if LOUPPE_TEST_SEAMS
    /// Stretched by tests so a busy machine cannot blur immediate and debounced requests.
    static var forTesting: (debounceNanoseconds: UInt64, isolatedStepInterval: Duration)?
    #endif
    static var current: (debounceNanoseconds: UInt64, isolatedStepInterval: Duration) {
        #if LOUPPE_TEST_SEAMS
        if let forTesting { return forTesting }
        #endif
        return (debounceNanoseconds, isolatedStepInterval)
    }
}

/// One operation owns this lease from registration through synchronous worker
/// exit. A coalescing join may supply missing authority, but never clears it.
/// Neither cache identity nor a normalized source URL can create authority.
final class MediaOperationReadAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var token: MediaReadAccess.Token?
    private var authority: MediaReadAccess?
    private var finished = false

    init(_ authority: MediaReadAccess?) { retainIfNeeded(authority) }

    func retainIfNeeded(_ authority: MediaReadAccess?) {
        lock.withLock {
            guard !finished, token == nil, let authority else { return }
            self.authority = authority
            token = authority.begin()
        }
    }

    var sourceAccess: MediaReadAccess? { lock.withLock { authority } }

    func finish() {
        let released = lock.withLock {
            finished = true
            let released = token
            token = nil
            return released
        }
        withExtendedLifetime(released) {}
    }
}

/// How a Fit preview that is not a RAW render is requested. Only formats
/// with a measured gain leave `.bounded`: HEIC, JPEG XL, NEF previews and
/// the rest decode no faster at native or exact scales.
enum FitDecodeSizing: Hashable, Sendable {
    /// The original request: long edge at most 4,096 pixels.
    case bounded
    /// JPEG decoder scales sized to cover this display tier.
    case exactScale(coverage: CGSize)
    /// RAF camera previews are about 4,416 pixels; resampling them to 4,096
    /// more than doubled the decode.
    case embeddedPreview

    init(item: PhotoItem, mode: RawDisplayMode, coverage: CGSize?) {
        guard !mode.rendersRAW(for: item) else { self = .bounded; return }
        switch item.primaryURL.pathExtension.lowercased() {
        case "jpg", "jpeg":
            if let coverage, coverage.width > 0, coverage.height > 0 {
                self = .exactScale(coverage: coverage)
            } else {
                self = .bounded
            }
        case "raf": self = .embeddedPreview
        default: self = .bounded
        }
    }

    /// The size tier in full-preview cache keys; `.bounded` keeps old keys.
    var keySuffix: String {
        switch self {
        case .bounded: return ""
        case .exactScale(let coverage): return "|fit-scaled-\(Int(coverage.width))x\(Int(coverage.height))"
        case .embeddedPreview: return "|fit-embedded"
        }
    }
}

/// One decode lane for unpromoted neighbour work. Callers guard it with their
/// own lock. The owner stays referenced until it exits, so its identifier
/// cannot be reused; parked work runs in arrival order once admitted.
struct PrefetchLane<Request> {
    private var owner: BlockOperation?
    private var parked: [(request: Request, operation: BlockOperation)] = []

    /// True when `operation` holds the lane; otherwise it is parked.
    mutating func claim(_ request: Request, _ operation: BlockOperation) -> Bool {
        if owner == nil || owner === operation {
            owner = operation
            return true
        }
        if !parked.contains(where: { $0.operation === operation }) { parked.append((request, operation)) }
        return false
    }

    /// Retires `operation` from the lane or the parked list. Freeing the
    /// lane hands it to the oldest parked work that is still live.
    mutating func release(
        _ operation: ObjectIdentifier,
        isLive: (Request, BlockOperation) -> Bool
    ) -> (Request, BlockOperation)? {
        guard let current = owner, ObjectIdentifier(current) == operation else {
            parked.removeAll { ObjectIdentifier($0.operation) == operation }
            return nil
        }
        owner = nil
        while !parked.isEmpty {
            let next = parked.removeFirst()
            if isLive(next.request, next.operation) {
                owner = next.operation
                return next
            }
        }
        return nil
    }

    var isHeld: Bool { owner != nil }
    var parkedCount: Int { parked.count }
}

/// Decodes images with ImageIO (extracting embedded previews for RAW files),
/// caches thumbnails in memory + on disk, and prefetches around the current photo.
// @unchecked Sendable: safe to share across threads — NSCache and the queues
// are thread-safe; the only mutable dictionary is protected by `inFlightLock`.
final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline()

    private let foregroundWork: ForegroundWorkCoordinator
    /// Visible full-preview decodes only; no interaction quiet window. It keeps
    /// the shared coordinator's 750 ms per-wait escape.
    private let visibleFullDecodes = ForegroundWorkCoordinator(quietInterval: .zero)
    private let thumbCache = NSCache<NSString, NSImage>()
    private let fullCache: FitPreviewCache
    private let fullDecodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "louppe.decode.full"
        // Two large decodes keep navigation responsive without allowing fast
        // key-repeat to saturate every CPU core and multiply peak memory.
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let thumbnailDecodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "louppe.decode.thumbnail"
        // Thumbnails are small (320 px, ~0.4 MB decoded), so a wider lane
        // fills a fresh Grid noticeably faster without the peak-memory risk
        // that keeps the full-size queue at two. A separate queue also means
        // the current photo's full decode never waits behind tile backlog.
        queue.maxConcurrentOperationCount = ImagePipeline.thumbnailLaneWidth
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Header reads for the JPEG XL stand-in: tiny, serial, never on a decode lane.
    private let headerPreviewQueue = DispatchQueue(label: "louppe.header-preview", qos: .userInitiated)
    // Guarded by inFlightLock. Pictures are kept for the window only, and nil
    // for a header that has none, so each is read once.
    private var headerPreviewsInFlight: [String: HeaderPreviewRequest] = [:]
    private var headerPreviewWindow: Set<String> = []
    private var headerPreviews: [String: NSImage?] = [:]
    /// JPEG XL has no preview fit for a tile: each thumbnail decodes the whole image
    /// on many threads. On the shared lane four at once help a cold Grid, but in
    /// Gallery they made the visible photo's Fit decode about five times
    /// slower. After Gallery navigation to an uncached photo, JPEG XL thumbnails
    /// requested until that photo's full preview finishes (at most one second)
    /// use this lane one at a time; its backlog then drains at full width.
    private let wholeImageThumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "louppe.decode.thumbnail.whole-image"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// A video whose length the scan couldn't read may hang the frame reader
    /// for its full 15-second limit. Those wait here, so a few of them can't
    /// hold every photo's thumbnail lane.
    private let unreadVideoThumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "louppe.decode.thumbnail.unread-video"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    static let wholeImageThumbnailExtensions: Set<String> = ["jxl"]
    /// The same rule for the other consumers: without an embedded preview or
    /// a reduced-size decode, a histogram or 100% recipe also costs the whole image.
    static func decodesWholeImage(_ item: PhotoItem) -> Bool {
        item.mediaKind == .photo && wholeImageThumbnailExtensions.contains(item.primaryURL.pathExtension.lowercased())
    }
    /// A JPEG that a camera sends over its cable: whole, for want of a larger
    /// preview, while its header usually came when the folder opened.
    static func isJPEGOnCamera(_ item: PhotoItem) -> Bool {
        item.mediaKind == .photo && JPEGXLHeaderPreview.isJPEG(item.primaryURL) && CameraFolder.containing(item.primaryURL) != nil
    }
    /// Shows the small preview in its header until the photo is there.
    static func hasHeaderPreview(_ item: PhotoItem) -> Bool { decodesWholeImage(item) || isJPEGOnCamera(item) }
    static let thumbnailLaneWidth = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    // Guarded by inFlightLock.
    private var visibleFullDecodeCount = 0
    /// Prefetch windows still decoding the photo on screen or the nearest neighbour.
    private var leadingWindowCount = 0
    private var wholeImageYield: (generation: UInt64, since: ContinuousClock.Instant)?
    private var wholeImageYieldGeneration: UInt64 = 0
    private let diskQueue = DispatchQueue(label: "louppe.thumbnail-disk-cache", qos: .utility)
    private let diskCacheRoot: URL
    // A fast scroll decodes faster than one lane writes; what doesn't fit is decoded again later.
    // Count also bounds tiny images/queue bookkeeping; the active write counts.
    // The cue walk may reserve one more thumbnail and drains before its next build.
    static let pendingDiskWriteByteLimit = 24 * 1024 * 1024
    static let pendingDiskWriteCountLimit = 96
    static let neighbourPrefetchLimit = 4 // Existing [+1, +2, +3, -1] window.
    private let diskWriteLock = NSLock()
    private var diskWrites: [URL: CGImage] = [:]
    private var diskWriteOrder: [URL] = []
    private var diskWriteBytes = 0
    private var diskDrainScheduled = false
    private var diskWriteWaiters: [CheckedContinuation<Void, Never>] = []
    /// The 512 MiB disk ceiling. A pass that finds more evicts the oldest
    /// entries down to the ceiling minus one live-maintenance interval.
    static let diskCacheByteLimit: Int64 = 512 * 1024 * 1024
    /// Live enforcement between daily passes: bytes this process may write
    /// before its first pass, and the eviction hysteresis below the ceiling.
    static let liveMaintenanceWriteInterval: Int64 = 64 * 1024 * 1024
    private let diskByteLimit: Int64
    private let liveMaintenanceInterval: Int64?
    private let maintenanceRecordsDefaults: Bool
    // Guarded by diskWriteLock. One maintenance pass at a time; later passes
    // start from completed writes, never from per-thumbnail directory walks.
    private var maintenanceRunning = false
    private var knownDiskBytes: Int64?
    private var diskBytesSinceMaintenance: Int64 = 0
    private var maintenanceFailureStreak = 0
    private var maintenancePassCount = 0
    private var maintenanceStartCount = 0
    private var activeMaintenancePasses = 0
    private var peakMaintenancePasses = 0

    private enum DecodeKind: Hashable { case thumbnail, wholeImageThumbnail, unreadVideoThumbnail, full }
    private static func thumbnailKind(for item: PhotoItem) -> DecodeKind {
        if item.isVideo, item.duration == nil { return .unreadVideoThumbnail }
        return decodesWholeImage(item) ? .wholeImageThumbnail : .thumbnail
    }
    private struct DecodeRequest: Hashable {
        let kind: DecodeKind
        let key: String
    }
    private final class PendingDecode {
        var waiters: [UUID: CheckedContinuation<NSImage?, Never>]
        let operation: BlockOperation
        let readAccess: MediaOperationReadAccess
        var admissionTask: Task<Void, Never>?
        var submitted = false
        /// Neighbour work that has not been promoted by a visible caller.
        var isPrefetch = false
        /// Admitted after visible full decodes only, not shared demand.
        var leadsNeighbours = false
        /// A thumbnail only background work has asked for (the cue walk):
        /// its pixels go to the disk cache, not the memory cache.
        var isBackgroundThumbnail = false
        /// A cue waiter requires disk output even if a tile joins/promotes it.
        var needsThumbnailDiskWrite = false
        /// `releasedFullImages` when the newest waiter asked.
        var releasedFullImages = 0

        init(waiters: [UUID: CheckedContinuation<NSImage?, Never>], operation: BlockOperation, readAccess: MediaOperationReadAccess) {
            self.waiters = waiters
            self.operation = operation
            self.readAccess = readAccess
        }
    }
    private struct DecodedImage {
        let image: NSImage
        let cost: Int
        let diskWrite: (image: CGImage, url: URL)?

        init(_ image: CGImage, diskURL: URL? = nil) {
            self.image = NSImage(cgImage: image, size: .zero)
            cost = ImagePipeline.cost(of: image)
            diskWrite = diskURL.map { (image, $0) }
        }
    }
    private let testingDecoder: (@Sendable (URL, CGFloat) -> CGImage?)?
    private let testingDiskWriter: (@Sendable (CGImage, URL) -> Void)?
    private let testingDiskRemover: (@Sendable (URL) throws -> Void)?
    private static let maintenanceLogger = Logger(subsystem: "com.alexandermarkin.louppe",
                                                  category: "ThumbnailCacheMaintenance")

    private final class GeneratedImageBox: @unchecked Sendable {
        private let lock = NSLock()
        private var image: CGImage?

        func store(_ image: CGImage?) {
            lock.lock()
            self.image = image
            lock.unlock()
        }

        func load() -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            return image
        }
    }
    private let inFlightLock = NSLock()
    private var inFlight: [DecodeRequest: PendingDecode] = [:]
    /// How often a closing folder freed its previews. Guarded by inFlightLock.
    private var releasedFullImages = 0
    // Guarded by inFlightLock. Unpromoted neighbour work occupies at most one
    // full-decode lane, so the current photo always has the other.
    private var prefetchLane = PrefetchLane<DecodeRequest>()
    #if LOUPPE_TEST_SEAMS
    /// Runs before each JPEG XL header read, so a test can hold one.
    var beforeHeaderPreviewForTesting: (@Sendable (URL) -> Void)?
    // Guarded by inFlightLock. Source files decoded after every cache missed.
    private var thumbnailSourceDecodes = 0
    private var fullSourceDecodes = 0
    #endif
    private static let lastDiskPruneDefaultsKey =
        "LouppeThumbnailCacheLastPrune"

    static let thumbPixelSize: CGFloat = 320
    static let fullPixelSize: CGFloat = 4096
    static let fullCacheByteLimit = 384 * 1024 * 1024

    private convenience init() {
        // Test hosts get a disposable per-process root and no daily pruning,
        // so hidden test decodes cannot fill or evict a person's thumbnails.
        self.init(
            diskCacheRoot: Self.sharedDiskCacheRoot,
            schedulesMaintenance: !RebuildableCacheLocation.isTestHost
        )
    }

    static var sharedDiskCacheRoot: URL {
        (RebuildableCacheLocation.root ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Louppe/Thumbnails", isDirectory: true)
    }

    /// Isolated cache instance for focused tests. Production code always uses
    /// `shared`; this initializer deliberately skips UserDefaults and pruning.
    convenience init(
        testingDiskCacheRoot: URL,
        thumbnailConcurrency: Int? = nil,
        fullConcurrency: Int? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        diskCacheByteLimit: Int64 = ImagePipeline.diskCacheByteLimit,
        fullCacheByteLimit: Int = ImagePipeline.fullCacheByteLimit,
        liveMaintenanceWriteInterval: Int64? = nil,
        decoder: (@Sendable (URL, CGFloat) -> CGImage?)? = nil,
        // After `decoder`, so existing trailing decoder closures still bind to it.
        diskCacheRemover: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.init(
            diskCacheRoot: testingDiskCacheRoot,
            schedulesMaintenance: false,
            foregroundWork: foregroundWork,
            diskCacheByteLimit: diskCacheByteLimit,
            fullCacheByteLimit: fullCacheByteLimit,
            liveMaintenanceWriteInterval: liveMaintenanceWriteInterval,
            testingDiskRemover: diskCacheRemover,
            testingDecoder: decoder
        )
        if let thumbnailConcurrency {
            thumbnailDecodeQueue.maxConcurrentOperationCount = max(1, thumbnailConcurrency)
        }
        if let fullConcurrency {
            fullDecodeQueue.maxConcurrentOperationCount = max(1, fullConcurrency)
        }
    }

    convenience init(
        testingDiskCacheRoot: URL,
        thumbnailConcurrency: Int? = nil,
        fullConcurrency: Int? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        testingDiskWriter: @escaping @Sendable (CGImage, URL) -> Void,
        decoder: (@Sendable (URL, CGFloat) -> CGImage?)? = nil
    ) {
        self.init(
            diskCacheRoot: testingDiskCacheRoot,
            schedulesMaintenance: false,
            foregroundWork: foregroundWork,
            testingDiskWriter: testingDiskWriter,
            testingDecoder: decoder
        )
        if let thumbnailConcurrency { thumbnailDecodeQueue.maxConcurrentOperationCount = max(1, thumbnailConcurrency) }
        if let fullConcurrency { fullDecodeQueue.maxConcurrentOperationCount = max(1, fullConcurrency) }
    }

    private init(
        diskCacheRoot: URL,
        schedulesMaintenance: Bool,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        diskCacheByteLimit: Int64 = ImagePipeline.diskCacheByteLimit,
        fullCacheByteLimit: Int = ImagePipeline.fullCacheByteLimit,
        liveMaintenanceWriteInterval: Int64? = nil,
        testingDiskWriter: (@Sendable (CGImage, URL) -> Void)? = nil,
        testingDiskRemover: (@Sendable (URL) throws -> Void)? = nil,
        testingDecoder: (@Sendable (URL, CGFloat) -> CGImage?)? = nil
    ) {
        self.foregroundWork = foregroundWork
        self.diskCacheRoot = diskCacheRoot
        self.testingDecoder = testingDecoder
        self.testingDiskWriter = testingDiskWriter
        self.testingDiskRemover = testingDiskRemover
        diskByteLimit = max(1, diskCacheByteLimit)
        fullCache = FitPreviewCache(countLimit: 8, costLimit: fullCacheByteLimit)
        // Test hosts never prune unless a focused test injects small limits.
        liveMaintenanceInterval = schedulesMaintenance
            ? Self.liveMaintenanceWriteInterval
            : liveMaintenanceWriteInterval.map { max(1, $0) }
        maintenanceRecordsDefaults = schedulesMaintenance
        thumbCache.countLimit = 1200
        thumbCache.totalCostLimit = 256 * 1024 * 1024
        try? FileManager.default.createDirectory(at: diskCacheRoot, withIntermediateDirectories: true)
        guard schedulesMaintenance else { return }
        let lastPrunedAt = UserDefaults.standard.object(
            forKey: Self.lastDiskPruneDefaultsKey
        ) as? Date
        if Self.shouldPruneDiskCache(
            lastPrunedAt: lastPrunedAt,
            now: Date()
        ) {
            // Cache maintenance can stat thousands of files. Give launch,
            // Gallery rendering, and the first Grid switch uncontested I/O;
            // one delayed daily pass is sufficient for a 90-day cache.
            diskQueue.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.startMaintenanceIfIdle()
            }
        }
    }

    // MARK: - Public API

    /// Synchronous memory-cache-only lookups — cheap enough to call during
    /// view construction. They let the Gallery view show *something* the very
    /// frame the photo changes (the prefetched full image, or the Browser
    /// thumbnail as a low-res preview) instead of flashing an empty pane.
    func cachedFullImage(for item: PhotoItem, mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault, sizing: FitDecodeSizing? = nil) -> NSImage? {
        let sizing = sizing ?? FitDecodeSizing(item: item, mode: mode, coverage: Self.displayCoverage)
        return fullCache.image(forKey: Self.fullCacheKey(for: item, mode: mode, decoder: decoder, sizing: sizing))
    }

    func cachedThumbnail(for item: PhotoItem) -> NSImage? {
        thumbCache.object(forKey: Self.cacheKey(for: item) as NSString)
    }

    /// The folder closed: nothing shows its Fit previews any more. A decode
    /// that is still running answers its waiters but stays out of the cache,
    /// unless someone asks for it again.
    func releaseFullImages() {
        inFlightLock.withLock { releasedFullImages += 1 }
        fullCache.removeAll()
    }

    #if LOUPPE_TEST_SEAMS
    /// Leaves the disk cache, so a speed test can scroll thumbnails it must read back.
    func dropMemoryCachesForTesting() {
        thumbCache.removeAllObjects()
        fullCache.removeAll()
    }
    #endif

    /// Test synchronization boundary for best-effort cache promotions/writes.
    func waitForPendingDiskWrites() async {
        await withCheckedContinuation { continuation in
            diskWriteLock.lock()
            if diskDrainScheduled {
                diskWriteWaiters.append(continuation)
                diskWriteLock.unlock()
            } else {
                diskWriteLock.unlock()
                continuation.resume()
            }
        }
    }

    /// `background`: the cue walk building a thumbnail nobody is looking at.
    /// Same key, coalescing and disk cache as a tile's request, but it waits
    /// for background admission like neighbour prefetch and is no foreground
    /// demand, and its pixels are written to disk and left out of the memory
    /// cache, so they evict no tile on screen. A tile that asks meanwhile
    /// joins, starts the decode at once and caches the result as usual.
    func thumbnail(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil, background: Bool = false) async -> NSImage? {
        guard !item.isAudio && !item.isText, !Task.isCancelled else { return nil }
        let key = Self.cacheKey(for: item)
        if let cached = thumbCache.object(forKey: key as NSString) { return cached }
        let revision = MediaSourceRevision(item)
        return await decodeOnce(
            kind: Self.thumbnailKind(for: item),
            key: key,
            qualityOfService: background ? .utility : .userInitiated,
            queuePriority: background ? .low : .normal,
            sourceAccess: sourceAccess
        ) { [self] in
            loadThumbnailSync(item: item, revision: revision, key: key)
        }
    }

    /// The camera's own small preview from the header of a JPEG XL photo or a
    /// JPEG on a camera, shown until the thumbnail or the full preview arrives.
    /// It never decodes the photo.
    /// Nil when the disk has a thumbnail, which is sharper.
    func headerPreview(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> NSImage? {
        guard Self.hasHeaderPreview(item), !Task.isCancelled else { return nil }
        let key = Self.cacheKey(for: item)
        if let known = inFlightLock.withLock({ headerPreviews[key] }) { return known }
        // Before the queue, which a sleeping drive can hold.
        guard !FileManager.default.fileExists(atPath: diskCacheRoot.appendingPathComponent(Self.diskFileName(for: key)).path)
        else { return nil }
        let revision = MediaSourceRevision(item)
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                inFlightLock.lock()
                guard !Task.isCancelled else {
                    inFlightLock.unlock()
                    return continuation.resume(returning: nil)
                }
                if let pending = headerPreviewsInFlight[key] {
                    pending.readAccess.retainIfNeeded(sourceAccess)
                    pending.waiters[waiter] = continuation
                    return inFlightLock.unlock()
                }
                let request = HeaderPreviewRequest(readAccess: MediaOperationReadAccess(sourceAccess), waiters: [waiter: continuation])
                headerPreviewsInFlight[key] = request
                inFlightLock.unlock()
                headerPreviewQueue.async { [self] in read(request, key: key, revision: revision) }
            }
        } onCancel: {
            cancelHeaderPreview(waiter, key: key)
        }
    }

    /// The photo on screen, then the next ones, so a step shows its stand-in in
    /// its own frame. One read at a time: behind a sleeping drive nothing else
    /// waits. Only these photos' previews are kept.
    func prefetchHeaderPreviews(for items: [PhotoItem], mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault,
                                sourceAccess: MediaReadAccess? = nil) -> Task<Void, Never>? {
        let photos = items.filter {
            Self.hasHeaderPreview($0) && cachedThumbnail(for: $0) == nil && cachedFullImage(for: $0, mode: mode, decoder: decoder) == nil
        }
        let keys = Set(photos.map(Self.cacheKey))
        inFlightLock.withLock {
            headerPreviewWindow = keys
            headerPreviews = headerPreviews.filter { keys.contains($0.key) }
        }
        guard !photos.isEmpty else { return nil }
        return Task.detached(priority: .userInitiated) { [self] in
            for photo in photos where !Task.isCancelled { _ = await headerPreview(for: photo, sourceAccess: sourceAccess) }
        }
    }

    /// Synchronous lookup for the frame of a step.
    func cachedHeaderPreview(for item: PhotoItem) -> NSImage? {
        guard Self.hasHeaderPreview(item) else { return nil }
        return inFlightLock.withLock { headerPreviews[Self.cacheKey(for: item)] ?? nil }
    }

    /// Guarded by inFlightLock.
    private final class HeaderPreviewRequest: @unchecked Sendable {
        let readAccess: MediaOperationReadAccess
        var waiters: [UUID: CheckedContinuation<NSImage?, Never>]
        var isReading = false

        init(readAccess: MediaOperationReadAccess, waiters: [UUID: CheckedContinuation<NSImage?, Never>]) {
            self.readAccess = readAccess
            self.waiters = waiters
        }
    }

    private func read(_ request: HeaderPreviewRequest, key: String, revision: MediaSourceRevision) {
        let isWanted = inFlightLock.withLock {
            request.isReading = headerPreviewsInFlight[key] === request
            return request.isReading
        }
        guard isWanted else { return }
        #if LOUPPE_TEST_SEAMS
        beforeHeaderPreviewForTesting?(revision.url)
        #endif
        let image = autoreleasepool { revision.read { JPEGXLHeaderPreview.image(url: revision.url) } }
        let waiters = inFlightLock.withLock {
            headerPreviewsInFlight[key] = nil
            if headerPreviewWindow.contains(key) { headerPreviews[key] = .some(image) }
            return request.waiters
        }
        request.readAccess.finish()
        waiters.values.forEach { $0.resume(returning: image) }
    }

    /// Holding an arrow key on a sleeping drive leaves many requests behind one
    /// read. One nobody waits for any more gives its folder access back at once;
    /// the executing read keeps its own until it exits.
    private func cancelHeaderPreview(_ waiter: UUID, key: String) {
        let (continuation, retired) = inFlightLock.withLock { () -> (CheckedContinuation<NSImage?, Never>?, HeaderPreviewRequest?) in
            guard let request = headerPreviewsInFlight[key], let continuation = request.waiters.removeValue(forKey: waiter) else { return (nil, nil) }
            guard request.waiters.isEmpty, !request.isReading else { return (continuation, nil) }
            headerPreviewsInFlight[key] = nil
            return (continuation, request)
        }
        retired?.readAccess.finish()
        continuation?.resume(returning: nil)
    }

    func fullImage(for item: PhotoItem, mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault, sizing: FitDecodeSizing? = nil, sourceAccess: MediaReadAccess? = nil) async -> NSImage? {
        guard !item.isAudio && !item.isText, !Task.isCancelled else { return nil }
        // One coverage snapshot sizes both the key and the decode.
        let sizing = sizing ?? FitDecodeSizing(item: item, mode: mode, coverage: Self.displayCoverage)
        let key = Self.fullCacheKey(for: item, mode: mode, decoder: decoder, sizing: sizing)
        if let cached = fullCache.image(forKey: key) { return cached }
        return await fullImage(
            for: MediaSourceRevision(item),
            key: key,
            qualityOfService: .userInitiated,
            queuePriority: .veryHigh,
            rendersRAW: mode.rendersRAW(for: item),
            sizing: sizing,
            decoder: decoder,
            sourceAccess: sourceAccess
        )
    }

    /// The cached Fast-mode Fit preview, or the result of one already in
    /// flight; never starts a decode. The joined waiter is cancellable like
    /// any other, but neither promotes the work nor counts as foreground demand.
    func fullImageIfCachedOrInFlight(for item: PhotoItem, sourceAccess: MediaReadAccess? = nil) async -> NSImage? {
        guard !item.isAudio && !item.isText, !Task.isCancelled else { return nil }
        let key = Self.fullCacheKey(for: item, mode: .fast)
        if let cached = fullCache.image(forKey: key) { return cached }
        let request = DecodeRequest(kind: .full, key: key)
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                inFlightLock.lock()
                let cancelled = Task.isCancelled
                let cached = cancelled ? nil : fullCache.image(forKey: key)
                guard !cancelled, cached == nil, let pending = inFlight[request] else {
                    inFlightLock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                pending.readAccess.retainIfNeeded(sourceAccess)
                pending.waiters[waiterID] = continuation
                inFlightLock.unlock()
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(waiterID, for: request)
        }
    }

    private func fullImage(
        for revision: MediaSourceRevision,
        key: String,
        qualityOfService: QualityOfService,
        queuePriority: Operation.QueuePriority,
        rendersRAW: Bool = false,
        sizing: FitDecodeSizing,
        decoder: AppleRawDecoder = .appleDefault,
        sourceAccess: MediaReadAccess? = nil,
        leadsNeighbours: Bool = false,
        overlapsVisibleDecode: Bool = false,
        onRegistered: (@Sendable () -> Void)? = nil
    ) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        return await decodeOnce(
            kind: .full,
            key: key,
            qualityOfService: qualityOfService,
            queuePriority: queuePriority,
            sourceAccess: sourceAccess,
            leadsNeighbours: leadsNeighbours,
            overlapsVisibleDecode: overlapsVisibleDecode,
            onRegistered: onRegistered
        ) { [self] in
            loadFullSync(revision: revision, key: key, rendersRAW: rendersRAW, sizing: sizing, decoder: decoder)
        }
    }

    /// The session retains this handle and cancels it on navigation, folder,
    /// projection or decoder changes. Cancellation propagates to each neighbour
    /// waiter without cancelling a foreground caller sharing the same decode.
    @discardableResult
    func prefetchFullImages(
        items: [PhotoItem],
        after current: PhotoItem? = nil,
        mode: RawDisplayMode = .fast,
        decoder: AppleRawDecoder = .appleDefault,
        sourceAccess: MediaReadAccess? = nil,
        replacing previous: Task<Void, Never>? = nil,
        nearestWaitsForVisibleDecodeOnly: Bool = true,
        inQuickSteps: Bool = false
    ) -> Task<Void, Never> {
        guard !Task.isCancelled else {
            previous?.cancel()
            return Task {}
        }
        let coverage = Self.displayCoverage
        var keys = Set<String>()
        // The photo on screen, then its neighbours in decode order.
        var wanted: [String] = []
        var neighbours: [(item: PhotoItem, key: String, sizing: FitDecodeSizing)] = []
        // The visible photo first: its view joins or promotes this waiter, and
        // no neighbour can race ahead of the view's debounced request.
        var leading = nearestWaitsForVisibleDecodeOnly ? 1 : 0
        if let current, current.mediaKind == .photo, current.isSupported {
            let sizing = FitDecodeSizing(item: current, mode: mode, coverage: coverage)
            let key = Self.fullCacheKey(for: current, mode: mode, decoder: decoder, sizing: sizing)
            wanted.append(key)
            if fullCache.image(forKey: key) == nil {
                neighbours.append((current, key, sizing))
                leading += 1
            }
        }
        for item in items where item.mediaKind == .photo && item.isSupported {
            let sizing = FitDecodeSizing(item: item, mode: mode, coverage: coverage)
            let key = Self.fullCacheKey(for: item, mode: mode, decoder: decoder, sizing: sizing)
            guard keys.insert(key).inserted else { continue }
            wanted.append(key)
            if fullCache.image(forKey: key) == nil { neighbours.append((item, key, sizing)) }
            if keys.count == Self.neighbourPrefetchLimit { break }
        }
        // In the caller's order (direction of travel first), one at a time:
        // each neighbour waits for admission only after the previous decode.
        // The nearest uncached one starts as soon as the visible decode ends.
        inFlightLock.withLock { leadingWindowCount += 1 }
        // When the cache is full, the last neighbours make room, not the photo
        // on screen or the next one.
        fullCache.markUsed(wanted)
        // In a run of steps faster than one decode, a photo that waits for the one before it
        // is never sharp in time. The next two then queue at once, so both lanes stay busy.
        let quick = neighbours.prefix(3)
        let overlapping = inQuickSteps && quick.allSatisfy { !Self.decodesWholeImage($0.item) && !mode.rendersRAW(for: $0.item) }
            ? quick.indices.dropFirst() : 0..<0
        let unregistered = OSAllocatedUnfairLock(initialState: 1 + overlapping.count)
        return Task.detached(priority: .utility) { [self, neighbours, leading, wanted] in
            // `previous` may own the only waiter of a decode this window needs:
            // cancel it after the first waiters here are registered.
            defer { previous?.cancel() }
            var leads = true
            func endLead() {
                guard leads else { return }
                leads = false
                inFlightLock.withLock { leadingWindowCount -= 1 }
                endWholeImageYield(generation: nil)
            }
            defer { endLead() }
            let releasePrevious: @Sendable () -> Void = {
                if unregistered.withLock({ $0 -= 1; return $0 == 0 }) { previous?.cancel() }
            }
            @Sendable func decode(_ index: Int, overlaps: Bool = false, onRegistered: (@Sendable () -> Void)?) async {
                let neighbour = neighbours[index]
                _ = await fullImage(
                    for: MediaSourceRevision(neighbour.item),
                    key: neighbour.key,
                    qualityOfService: .utility,
                    queuePriority: .low,
                    rendersRAW: mode.rendersRAW(for: neighbour.item),
                    sizing: neighbour.sizing,
                    decoder: decoder,
                    sourceAccess: sourceAccess,
                    leadsNeighbours: index < leading,
                    overlapsVisibleDecode: overlaps,
                    onRegistered: onRegistered
                )
            }
            await withTaskGroup(of: Void.self) { group in
                for index in overlapping {
                    group.addTask { await decode(index, overlaps: true, onRegistered: releasePrevious) }
                }
                for index in neighbours.indices {
                    guard !Task.isCancelled else { break }
                    if index >= leading { endLead() }
                    if overlapping.contains(index) {
                        await group.next()
                    } else {
                        await decode(index, onRegistered: index == 0 ? releasePrevious : nil)
                    }
                    if !Task.isCancelled { fullCache.markUsed(wanted) }
                }
            }
        }
    }

    /// Each caller owns a cancellable waiter, while live callers still share
    /// one bounded operation. Retiring the last waiter removes queued work;
    /// an uncancellable ImageIO call retains its queue slot until it exits.
    private func decodeOnce(
        kind: DecodeKind,
        key: String,
        qualityOfService: QualityOfService,
        queuePriority: Operation.QueuePriority,
        sourceAccess: MediaReadAccess? = nil,
        leadsNeighbours: Bool = false,
        overlapsVisibleDecode: Bool = false,
        onRegistered: (@Sendable () -> Void)? = nil,
        work: @escaping @Sendable () -> DecodedImage?
    ) async -> NSImage? {
        let demand = queuePriority == .low ? nil : foregroundWork.beginForegroundDemand()
        defer { demand?.finish() }
        let isVisibleFull = kind == .full && queuePriority == .veryHigh
        let fitDemand = isVisibleFull ? visibleFullDecodes.beginForegroundDemand() : nil
        if isVisibleFull { inFlightLock.withLock { visibleFullDecodeCount += 1 } }
        defer {
            fitDemand?.finish()
            if isVisibleFull {
                inFlightLock.withLock { visibleFullDecodeCount -= 1 }
                endWholeImageYield(generation: nil)
            }
        }
        let request = DecodeRequest(kind: kind, key: key)
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Every path below unlocks first: the waiter is registered or answered.
                defer { onRegistered?() }
                inFlightLock.lock()
                guard !Task.isCancelled else {
                    inFlightLock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                let cached: NSImage?
                switch kind {
                case .thumbnail, .wholeImageThumbnail, .unreadVideoThumbnail: cached = thumbCache.object(forKey: key as NSString)
                case .full: cached = fullCache.image(forKey: key)
                }
                if let cached {
                    inFlightLock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                if let pending = inFlight[request] {
                    pending.readAccess.retainIfNeeded(sourceAccess)
                    pending.waiters[waiterID] = continuation
                    // The folder may have closed and opened again meanwhile.
                    pending.releasedFullImages = releasedFullImages
                    if queuePriority == .low, kind != .full { pending.needsThumbnailDiskWrite = true }
                    // Visible work can promote an existing neighbour prefetch,
                    // and a tile the cue walk's thumbnail build.
                    var next: (DecodeRequest, BlockOperation)?
                    let promotes = queuePriority == .veryHigh
                        || (pending.isBackgroundThumbnail && queuePriority != .low)
                    if promotes {
                        pending.operation.queuePriority = queuePriority
                        pending.operation.qualityOfService = qualityOfService
                        pending.admissionTask?.cancel()
                        pending.admissionTask = nil
                        pending.isBackgroundThumbnail = false
                        // Promoted work no longer counts against the neighbour lane.
                        if pending.isPrefetch {
                            pending.isPrefetch = false
                            next = prefetchLane.release(ObjectIdentifier(pending.operation), isLive: isLivePrefetchLocked)
                        }
                    }
                    // The nearest neighbour may join work an older window queued
                    // farther out; it no longer waits on shared demand.
                    if leadsNeighbours, pending.isPrefetch, !pending.submitted, !pending.leadsNeighbours {
                        pending.admissionTask?.cancel()
                        pending.leadsNeighbours = true
                        pending.admissionTask = admissionTask(for: request, operation: pending.operation, leads: true)
                    }
                    let operation = pending.operation
                    if overlapsVisibleDecode { pending.admissionTask?.cancel() }
                    inFlightLock.unlock()
                    if promotes || overlapsVisibleDecode { submit(request, operation: operation) }
                    if let next { submit(next.0, operation: next.1) }
                    return
                }

                let readAccess = MediaOperationReadAccess(sourceAccess)
                let operation = BlockOperation()
                // Queued cancellation may skip the execution block entirely.
                let operationID = ObjectIdentifier(operation)
                operation.completionBlock = { [weak self] in
                    readAccess.finish()
                    self?.prefetchOperationExited(operationID)
                }
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else { return }
                    // Waiter cancellation can return before native decoding.
                    // The executing block, rather than its view/task, owns I/O.
                    defer { readAccess.finish() }
                    let result = autoreleasepool { work() }
                    self.finish(request, operation: operation, result: result)
                }
                operation.qualityOfService = qualityOfService
                operation.queuePriority = queuePriority
                let pending = PendingDecode(waiters: [waiterID: continuation], operation: operation, readAccess: readAccess)
                // The neighbour lane is one of the two full-decode lanes;
                // thumbnails have their own queue.
                pending.isPrefetch = queuePriority == .low && kind == .full
                pending.isBackgroundThumbnail = queuePriority == .low && kind != .full
                pending.needsThumbnailDiskWrite = pending.isBackgroundThumbnail
                pending.releasedFullImages = releasedFullImages
                inFlight[request] = pending
                if queuePriority == .low, !overlapsVisibleDecode {
                    pending.leadsNeighbours = leadsNeighbours
                    pending.admissionTask = admissionTask(for: request, operation: operation, leads: leadsNeighbours)
                }
                inFlightLock.unlock()
                if queuePriority != .low || overlapsVisibleDecode { submit(request, operation: operation) }
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(waiterID, for: request)
        }
    }

    /// Gallery navigation: let the new photo's full preview decode without
    /// several whole-image thumbnails competing for the CPU.
    func yieldWholeImageThumbnails(to item: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder) {
        guard item.mediaKind == .photo, item.isSupported,
              cachedFullImage(for: item, mode: mode, decoder: decoder) == nil else { return }
        let generation: UInt64 = inFlightLock.withLock {
            wholeImageYieldGeneration &+= 1
            wholeImageYield = (wholeImageYieldGeneration, .now)
            wholeImageThumbnailQueue.maxConcurrentOperationCount = 1
            return wholeImageYieldGeneration
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.endWholeImageYield(generation: generation)
        }
    }

    /// A finished visible decode ends the yield unless navigation just began
    /// one whose view has not requested its decode yet (40 ms debounce).
    private func endWholeImageYield(generation: UInt64?) {
        inFlightLock.withLock {
            guard let yield = wholeImageYield else { return }
            if let generation {
                // The deadline is a hard cap, even if Fit is still decoding.
                guard generation == yield.generation else { return }
            } else {
                guard visibleFullDecodeCount == 0, leadingWindowCount == 0,
                      ContinuousClock.now - yield.since >= .milliseconds(150) else { return }
            }
            wholeImageYield = nil
            wholeImageThumbnailQueue.maxConcurrentOperationCount = Self.thumbnailLaneWidth
        }
    }

    /// Leaving Gallery or retiring a session also widens any existing backlog.
    func cancelWholeImageThumbnailYield() {
        inFlightLock.withLock {
            wholeImageYield = nil
            wholeImageThumbnailQueue.maxConcurrentOperationCount = Self.thumbnailLaneWidth
        }
    }

    /// The nearest neighbour waits only for the visible photo's full decode,
    /// not for Browser thumbnails or other demand; both keep the 750 ms escape.
    private func admissionTask(for request: DecodeRequest, operation: BlockOperation, leads: Bool) -> Task<Void, Never> {
        let admission = leads ? visibleFullDecodes : foregroundWork
        return Task.detached(priority: .utility) { [weak self, weak operation, admission] in
            // A cue thumbnail has no visible consumer and needs a whole-image
            // decode. Keep yielding while demand is held, including beyond
            // the coordinator's per-wait escape; visible joins bypass this.
            while true {
                guard await admission.waitForBackgroundAdmission(), !Task.isCancelled else { return }
                if request.kind == .full || admission.shouldAdmitBackgroundWork(deferredSince: .now) { break }
                // Overflow can bypass the admission hint; never spin there.
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let self, let operation else { return }
            self.submit(request, operation: operation)
        }
    }

    /// Submission is identity-checked under the same lock as coalescing and
    /// retirement. A visible join can bypass admission without a second decode.
    private func submit(_ request: DecodeRequest, operation: BlockOperation) {
        let (admitted, yielding) = inFlightLock.withLock {
            guard let pending = inFlight[request], pending.operation === operation,
                  !pending.submitted, !operation.isCancelled else { return (false, false) }
            pending.admissionTask = nil
            // An admitted neighbour waits here while another holds the lane.
            if pending.isPrefetch, !prefetchLane.claim(request, operation) { return (false, false) }
            pending.submitted = true
            return (true, wholeImageYield != nil)
        }
        guard admitted else { return }
        switch request.kind {
        case .thumbnail: thumbnailDecodeQueue.addOperation(operation)
        case .wholeImageThumbnail:
            (yielding ? wholeImageThumbnailQueue : thumbnailDecodeQueue).addOperation(operation)
        case .unreadVideoThumbnail: unreadVideoThumbnailQueue.addOperation(operation)
        case .full: fullDecodeQueue.addOperation(operation)
        }
    }

    private func cancelWaiter(_ waiterID: UUID, for request: DecodeRequest) {
        var next: (DecodeRequest, BlockOperation)?
        inFlightLock.lock()
        guard let pending = inFlight[request],
              let waiter = pending.waiters.removeValue(forKey: waiterID)
        else {
            inFlightLock.unlock()
            return
        }
        // A thumbnail in the middle of its decode is kept: its tile only scrolled away.
        if pending.waiters.isEmpty, request.kind == .full || !pending.operation.isExecuting {
            inFlight.removeValue(forKey: request)
            pending.admissionTask?.cancel()
            // BlockOperation cancellation never releases an executing lane:
            // its synchronous block must return before the next worker starts.
            pending.operation.cancel()
            if !pending.submitted {
                pending.readAccess.finish()
                next = prefetchLane.release(ObjectIdentifier(pending.operation), isLive: isLivePrefetchLocked)
            }
        }
        inFlightLock.unlock()
        waiter.resume(returning: nil)
        if let next { submit(next.0, operation: next.1) }
    }

    private func isLivePrefetchLocked(_ request: DecodeRequest, _ operation: BlockOperation) -> Bool {
        guard let pending = inFlight[request] else { return false }
        return pending.operation === operation && pending.isPrefetch && !pending.submitted && !operation.isCancelled
    }

    /// Called after an operation's block exits or its queued cancellation
    /// completes; only then can the next neighbour take the lane.
    private func prefetchOperationExited(_ operation: ObjectIdentifier) {
        let next = inFlightLock.withLock { prefetchLane.release(operation, isLive: isLivePrefetchLocked) }
        if let next {
            submit(next.0, operation: next.1)
        }
    }

    private func finish(_ request: DecodeRequest, operation: BlockOperation, result: DecodedImage?) {
        inFlightLock.lock()
        guard let pending = inFlight[request], pending.operation === operation else {
            inFlightLock.unlock()
            return
        }
        inFlight.removeValue(forKey: request)
        var evicted: [NSImage] = []
        if let result, !operation.isCancelled {
            switch request.kind {
            case .thumbnail, .wholeImageThumbnail, .unreadVideoThumbnail:
                if !pending.isBackgroundThumbnail {
                    thumbCache.setObject(result.image, forKey: request.key as NSString, cost: result.cost)
                }
            case .full:
                if pending.releasedFullImages == releasedFullImages {
                    evicted = fullCache.insert(result.image, forKey: request.key, cost: result.cost)
                }
            }
            if let write = result.diskWrite {
                // Only a live operation may warm memory or schedule disk I/O.
                enqueueDiskWrite(image: write.image, url: write.url, builtForDisk: pending.needsThumbnailDiskWrite)
            }
        }
        let waiters = Array(pending.waiters.values)
        inFlightLock.unlock()
        for waiter in waiters { waiter.resume(returning: result?.image) }
        withExtendedLifetime(evicted) {}
    }

    /// `builtForDisk`: a background thumbnail, decoded for this write and
    /// held nowhere else. Reserve one extra thumbnail slot against a tile
    /// burst; the cue walk drains writes before building the next thumbnail.
    private func enqueueDiskWrite(image: CGImage, url: URL, builtForDisk: Bool = false) {
        diskWriteLock.lock()
        let cost = Self.cost(of: image)
        guard diskWrites[url] == nil else {
            diskWriteLock.unlock()
            return // Already queued for this key.
        }
        let reservedCount = builtForDisk ? 1 : 0
        let reservedBytes = builtForDisk ? cost : 0
        guard diskWrites.count < Self.pendingDiskWriteCountLimit + reservedCount,
              cost <= Self.pendingDiskWriteByteLimit + reservedBytes - diskWriteBytes else {
            diskWriteLock.unlock()
            return // Cache output is optional; visible pixels have priority.
        }
        let startsDrain = !diskDrainScheduled
        diskDrainScheduled = true
        diskWrites[url] = image
        diskWriteOrder.append(url)
        diskWriteBytes += cost
        diskWriteLock.unlock()
        if startsDrain {
            // One task owns the drain, with one queued write at a time. Waiting
            // for admission occupies neither the disk queue nor a decode lane.
            Task.detached(priority: .utility) { [self] in await drainDiskWrites() }
        }
    }

    private func drainDiskWrites() async {
        while true {
            let state: ((url: URL, image: CGImage)?, [CheckedContinuation<Void, Never>]) = diskWriteLock.withLock {
                guard let url = diskWriteOrder.first, let image = diskWrites[url] else {
                    diskDrainScheduled = false
                    let waiters = diskWriteWaiters
                    diskWriteWaiters.removeAll()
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
                diskQueue.async { [self] in
                    let written: Int64 = autoreleasepool {
                        if let testingDiskWriter {
                            testingDiskWriter(write.image, write.url)
                            return Int64((try? write.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                        }
                        let rep = NSBitmapImageRep(cgImage: write.image)
                        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
                              (try? jpeg.write(to: write.url, options: .atomic)) != nil else { return 0 }
                        return Int64(jpeg.count)
                    }
                    let startsMaintenance = diskWriteLock.withLock {
                        diskWriteBytes -= Self.cost(of: write.image)
                        diskWrites.removeValue(forKey: write.url)
                        diskWriteOrder.removeFirst()
                        diskBytesSinceMaintenance += written
                        return claimLiveMaintenanceLocked()
                    }
                    if startsMaintenance { runClaimedMaintenance() }
                    continuation.resume()
                }
            }
        }
    }

    #if LOUPPE_TEST_SEAMS
    func evictThumbnailForTesting(for item: PhotoItem) {
        thumbCache.removeObject(forKey: Self.cacheKey(for: item) as NSString)
    }

    var diskCacheRootForTesting: URL { diskCacheRoot }

    func waitForFullWorkForTesting() async {
        await withCheckedContinuation { continuation in
            let barrier = BlockOperation { continuation.resume() }
            for operation in fullDecodeQueue.operations { barrier.addDependency(operation) }
            fullDecodeQueue.addOperation(barrier)
        }
    }

    var visibleAdmissionWaitingForTesting: Int { visibleFullDecodes.waitingCountForTesting }

    var prefetchLaneForTesting: (held: Bool, parked: Int) {
        inFlightLock.withLock { (prefetchLane.isHeld, prefetchLane.parkedCount) }
    }

    func decodeWaiterCountForTesting(for item: PhotoItem, full: Bool = false) -> Int {
        let key = full ? Self.fullCacheKey(for: item, mode: .fast) : Self.cacheKey(for: item)
        let request = DecodeRequest(kind: full ? .full : Self.thumbnailKind(for: item), key: key)
        return inFlightLock.withLock { inFlight[request]?.waiters.count ?? 0 }
    }

    /// Source decodes started so far; memory and disk-cache hits do not count.
    var sourceDecodesForTesting: (thumbnail: Int, full: Int) {
        inFlightLock.withLock { (thumbnailSourceDecodes, fullSourceDecodes) }
    }
    #endif

    // MARK: - Decoding

    private func loadThumbnailSync(item: PhotoItem, revision: MediaSourceRevision, key: String) -> DecodedImage? {
        guard !item.isAudio && !item.isText else { return nil }
        // Try the on-disk thumbnail cache first.
        let diskURL = diskCacheRoot.appendingPathComponent(
            Self.diskFileName(for: key)
        )
        if let cgImage = Self.storedThumbnail(at: diskURL) {
            return DecodedImage(cgImage)
        }
        // A background build's pixels wait here until their write lands.
        if let unwritten = diskWriteLock.withLock({ diskWrites[diskURL] }) {
            return DecodedImage(unwritten)
        }
        if let promoted = promoteV5Thumbnail(for: item, to: diskURL) {
            return promoted
        }

        // v6/v5 bind the cache to scan-time physical identity. Identity-less
        // v4/v3 thumbnails are only candidates for synthetic/legacy items
        // that have no scanned identity of their own. Once identity is known,
        // no timestamp comparison can prove which inode produced old cache
        // bytes on every supported filesystem, so production scans take the
        // one-time cold migration and fail closed.
        for legacyKey in Self.compatibilityThumbnailCacheKeys(for: item) {
            let legacyURL = diskCacheRoot.appendingPathComponent(
                Self.diskFileName(for: legacyKey)
            )
            guard Self.compatibilityThumbnailIsSafe(
                at: legacyURL,
                for: item
            ), let cgImage = Self.storedThumbnail(at: legacyURL) else { continue }

            // Re-encode validated compatibility pixels only if the operation
            // still owns live waiters when it finishes.
            return DecodedImage(cgImage, diskURL: diskURL)
        }

        #if LOUPPE_TEST_SEAMS
        inFlightLock.withLock { thumbnailSourceDecodes += 1 }
        #endif
        defer { JPEGDecoder.warmUp() }
        let cgImage = revision.read {
            if let testingDecoder { return testingDecoder(revision.url, Self.thumbPixelSize) }
            return item.isVideo
                ? decodeFirstVideoFrame(url: revision.url, maxPixel: Self.thumbPixelSize)
                : Self.decodeImage(url: revision.url, maxPixel: Self.thumbPixelSize)
        }
        guard let cgImage else { return nil }
        return DecodedImage(Self.surfaceBacked(cgImage) ?? cgImage, diskURL: diskURL)
    }

    /// A picture of the disk cache. It is a tile's size already, so nothing about it needs reading first.
    private static func storedThumbnail(at url: URL) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: thumbPixelSize] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return surfaceBacked(image) ?? image
    }

    /// v5 keys add the mount root and device number to every v6 field, so a
    /// v5 entry for the current identity holds valid v6 pixels. One atomic
    /// rename moves it without re-encoding and removes the v5 name. If a
    /// racing operation already moved it, read the v6 file that it left.
    /// A corrupt promoted file falls through to a fresh source decode, whose
    /// atomic write replaces it.
    private func promoteV5Thumbnail(for item: PhotoItem, to diskURL: URL) -> DecodedImage? {
        let v5URL = diskCacheRoot.appendingPathComponent(
            Self.diskFileName(for: Self.v5ThumbnailCacheKey(for: item))
        )
        guard v5URL != diskURL else { return nil }
        let renamed = v5URL.withUnsafeFileSystemRepresentation { source in
            diskURL.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return false }
                return Darwin.rename(source, destination) == 0
            }
        }
        guard renamed || FileManager.default.fileExists(atPath: diskURL.path),
              let cgImage = Self.storedThumbnail(at: diskURL)
        else { return nil }
        return DecodedImage(cgImage)
    }

    private func loadFullSync(revision: MediaSourceRevision, key: String, rendersRAW: Bool, sizing: FitDecodeSizing, decoder: AppleRawDecoder) -> DecodedImage? {
        #if LOUPPE_TEST_SEAMS
        inFlightLock.withLock { fullSourceDecodes += 1 }
        #endif
        defer { JPEGDecoder.warmUp() }
        guard let fit = revision.read({ () -> FitDecode? in
            if let testingDecoder { return testingDecoder(revision.url, Self.fullPixelSize).map { FitDecode(image: $0) } }
            return rendersRAW
                ? RawImageRendering.preview(url: revision.url, maximumPixelSize: Self.fullPixelSize, decoder: decoder).map { FitDecode(image: $0) }
                : CameraFolder.read(revision.url, .preview) { Self.decodeFit($0, sizing: sizing) }
        }) else { return nil }
        return DecodedImage(fit.isInSurface ? fit.image : Self.surfaceBacked(fit.image) ?? fit.image)
    }

    private struct FitDecode {
        let image: CGImage
        var isInSurface = false
    }

    /// The same pixels, in the same color space, in a surface the window
    /// server color-matches itself. Core Animation converts any other bitmap on
    /// the CPU at first show, while the main thread waits: 14-75 ms at Fit size.
    /// nil keeps the decoded bitmap: gray, more than 8 bits, or transparent.
    static func surfaceBacked(_ image: CGImage) -> CGImage? {
        guard image.bitsPerComponent == 8, let space = image.colorSpace, space.model == .rgb else { return nil }
        guard let buffer = JPEGDecoder.surface(width: image.width, height: image.height),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        let copied = {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
            if !reorder(image, into: base, rowBytes: rowBytes) {
                guard let context = CGContext(
                    data: base, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: rowBytes, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) else { return false }
                context.setBlendMode(.copy)
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return true
            default:
                // JPEG XL always reports alpha, so look for some.
                return (0..<image.height).allSatisfy { row in
                    let pixels = UnsafeBufferPointer(
                        start: (base + row * rowBytes).assumingMemoryBound(to: UInt32.self), count: image.width)
                    return pixels.reduce(UInt32.max, &) >= 0xFF00_0000
                }
            }
        }()
        return copied ? Self.image(of: buffer, space: space) : nil
    }

    private static func image(of surface: CVPixelBuffer, space: CGColorSpace) -> CGImage? {
        CVBufferSetAttachment(surface, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        var result: CGImage?
        VTCreateCGImageFromCVPixelBuffer(surface, options: nil, imageOut: &result)
        return result
    }

    /// Made once, by the first decode lane that needs it. Nil where the GPU can't
    /// read the decoder's memory.
    private static let shrinker: (device: any MTLDevice, queue: any MTLCommandQueue)? = {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, MPSSupportsMTLDevice(device),
              let queue = device.makeCommandQueue() else { return nil }
        return (device, queue)
    }()

    /// Set once the system's decoder lays pixels out in another way than the GPU reads here,
    /// as an older macOS may, so that only one photo is decoded twice.
    private static let unreadableLayout = OSAllocatedUnfairLock(initialState: false)

    /// The Fit preview of a JPEG that no decoder scale brings near 4,096 pixels: decoded
    /// at its own size and shrunk on the GPU, straight into the surface the window shows.
    /// ImageIO shrinks on one core, which takes longer than the decode. From 8,192 pixels
    /// up it halves the photo while decoding, so those stay with it, as does anything unusual.
    private static func shrunkFit(_ source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetType(source) as String? == "public.jpeg", !unreadableLayout.withLock({ $0 }), let (device, queue) = shrinker,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
              props[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelRGB as String,
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              case let scale = fullPixelSize / CGFloat(max(width, height)), scale < 1, scale > 0.5,
              // ImageIO also stretches a scan whose pixels aren't square.
              props[kCGImagePropertyDPIWidth] as? Double == props[kCGImagePropertyDPIHeight] as? Double,
              // A mirrored photo is unusual.
              let turn = [1: kRotate0DegreesClockwise, 3: kRotate180DegreesClockwise, 6: kRotate90DegreesClockwise, 8: kRotate270DegreesClockwise][
                props[kCGImagePropertyOrientation] as? Int ?? 1],
              // Metal's objects hold the large bitmap until their pool ends.
              let (photo, space) = autoreleasepool(invoking: { shrunk(source, width: width, height: height, scale: scale, device: device, queue: queue) })
        else { return nil }
        return (turn == 0 ? photo : turned(photo, by: turn)).flatMap { image(of: $0, space: space) }
    }

    private static func shrunk(_ source: CGImageSource, width: Int, height: Int, scale: CGFloat,
                               device: any MTLDevice, queue: any MTLCommandQueue) -> (CVPixelBuffer, CGColorSpace)? {
        // Asked for as a thumbnail of its own size, a photo comes in memory that the GPU can read where it is.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(width, height)] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), image.width == width, image.height == height else { return nil }
        guard image.bitsPerPixel == 32, image.alphaInfo == .noneSkipFirst, image.byteOrderInfo == .orderDefault else {
            unreadableLayout.withLock { $0 = true }
            return nil
        }
        guard let space = image.colorSpace, let pixels = image.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels),
              CFDataGetLength(pixels) >= image.bytesPerRow * height,
              let shrunk = JPEGDecoder.surface(width: Int((CGFloat(width) * scale).rounded()), height: Int((CGFloat(height) * scale).rounded())),
              let target = CVPixelBufferGetIOSurface(shrunk)?.takeUnretainedValue() else { return nil }
        // Metal takes whole pages. The photo starts a little into its first one.
        let page = Int(getpagesize()), start = Int(bitPattern: bytes) % page
        let length = (start + image.bytesPerRow * height + page - 1) / page * page
        let inputLayout = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        inputLayout.storageMode = .shared
        // The bytes are a skipped one, red, green and blue.
        inputLayout.swizzle = MTLTextureSwizzleChannels(red: .green, green: .blue, blue: .alpha, alpha: .one)
        let outputLayout = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: CVPixelBufferGetWidth(shrunk), height: CVPixelBufferGetHeight(shrunk), mipmapped: false)
        outputLayout.usage = [.shaderRead, .shaderWrite]
        let alignment = device.minimumLinearTextureAlignment(for: .rgba8Unorm)
        guard start % alignment == 0, image.bytesPerRow % alignment == 0,
              let input = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes - start), length: length, options: .storageModeShared, deallocator: nil)?
                .makeTexture(descriptor: inputLayout, offset: start, bytesPerRow: image.bytesPerRow),
              let output = device.makeTexture(descriptor: outputLayout, iosurface: target, plane: 0),
              let commands = queue.makeCommandBuffer() else { return nil }
        let scaler = MPSImageLanczosScale(device: device)
        // Otherwise the edges fade out.
        scaler.edgeMode = .clamp
        // The scaler's working copy is larger than the photo and outlives it. In strips it is an eighth of that.
        let strips = 8
        for strip in 0..<strips {
            let top = output.height * strip / strips, bottom = output.height * (strip + 1) / strips
            scaler.clipRect = MTLRegionMake2D(0, top, output.width, bottom - top)
            // It counts a strip's rows from the strip's own top.
            var transform = MPSScaleTransform(scaleX: Double(output.width) / Double(width), scaleY: Double(output.height) / Double(height),
                                              translateX: 0, translateY: Double(-top))
            withUnsafePointer(to: &transform) { scaler.scaleTransform = $0 }
            scaler.encode(commandBuffer: commands, sourceTexture: input, destinationTexture: output)
        }
        commands.commit()
        withExtendedLifetime((image, pixels)) { commands.waitUntilCompleted() }
        return commands.status == .completed ? (shrunk, space) : nil
    }

    private static func turned(_ photo: CVPixelBuffer, by turn: Int) -> CVPixelBuffer? {
        let isQuarter = turn != kRotate180DegreesClockwise
        let width = CVPixelBufferGetWidth(photo), height = CVPixelBufferGetHeight(photo)
        guard let result = JPEGDecoder.surface(width: isQuarter ? height : width, height: isQuarter ? width : height),
              CVPixelBufferLockBaseAddress(photo, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(photo, .readOnly) }
        guard CVPixelBufferLockBaseAddress(result, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        func pixels(_ buffer: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer), height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                          width: vImagePixelCount(CVPixelBufferGetWidth(buffer)), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        }
        var source = pixels(photo), target = pixels(result)
        return vImageRotate90_ARGB8888(&source, &target, UInt8(turn), [0, 0, 0, 255], vImage_Flags(kvImageDoNotTile)) == kvImageNoError ? result : nil
    }

    /// Decoded photos only need their bytes in another order: a third of the
    /// time Core Graphics takes to draw them. False for any other layout.
    private static func reorder(_ image: CGImage, into base: UnsafeMutableRawPointer, rowBytes: Int) -> Bool {
        guard image.bitsPerPixel == 32, image.decode == nil else { return false }
        let little = image.byteOrderInfo == .order32Little
        guard little || image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big else { return false }
        // Where blue, green, red and alpha sit in the source pixel.
        let order: [UInt8]
        switch image.alphaInfo {
        case .last, .premultipliedLast, .noneSkipLast: order = little ? [1, 2, 3, 0] : [2, 1, 0, 3]
        case .first, .premultipliedFirst, .noneSkipFirst: order = little ? [0, 1, 2, 3] : [3, 2, 1, 0]
        default: return false
        }
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return false }
        let hasAlpha = image.alphaInfo != .noneSkipFirst && image.alphaInfo != .noneSkipLast
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(image.height),
                                   width: vImagePixelCount(image.width), rowBytes: image.bytesPerRow)
        var target = vImage_Buffer(data: base, height: source.height, width: source.width, rowBytes: rowBytes)
        // Mask 1 writes 255 over the alpha of an image without one. On this
        // lane only: spread over all cores it ends 3 ms sooner but takes
        // three times the CPU.
        return vImagePermuteChannelsWithMaskedInsert_ARGB8888(
            &source, &target, order, hasAlpha ? 0 : 1, [0, 0, 0, 255], vImage_Flags(kvImageDoNotTile)) == kvImageNoError
    }

    /// Exact first displayable movie frame. This runs on the existing bounded
    /// thumbnail queue, never the main actor, and shares image thumbnails'
    /// memory/disk caching and request coalescing.
    private func decodeFirstVideoFrame(url: URL, maxPixel: CGFloat) -> CGImage? {
        let asset = CameraFolder.asset(url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let box = GeneratedImageBox()
        let semaphore = DispatchSemaphore(value: 0)
        generator.generateCGImageAsynchronously(for: .zero) { image, _, _ in
            box.store(image)
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 15) == .success else {
            generator.cancelAllCGImageGeneration()
            return nil
        }
        return box.load()
    }

    /// ImageIO decode. For RAW files this pulls the embedded preview rather than
    /// doing a full demosaic, which is what keeps the app fast.
    ///
    /// Many JPEGs carry a tiny embedded thumbnail (~160px). Asking ImageIO to
    /// reuse it would return that tiny image upscaled — visibly pixelated. So:
    /// try the fast embedded path first, and if the result is much smaller than
    /// what we asked for, fall back to a real decode of the full image.
    static func decodeImage(url: URL, maxPixel: CGFloat) -> CGImage? {
        CameraFolder.read(url, .preview) { file in
            if file.isWhole, let jpeg = jpeg(in: file.url, covering: maxPixel) {
                // Similar-photo hashes ask for less than a tile. Other pixels would change their groups.
                if maxPixel >= thumbPixelSize, jpeg.data.count >= hardwareTileByteFloor, let image = hardwareDecode(jpeg, longEdge: { _ in maxPixel }) { return image }
                if jpeg.isNikonPreview, let image = decodeImage(
                    source: jpeg.source, isWhole: true, pixelSize: storedPixelSize(of: jpeg.source), maxPixel: maxPixel) { return image }
            }
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            return decodeImage(source: source, isWhole: file.isWhole, pixelSize: storedPixelSize(of: source), maxPixel: maxPixel)
        }
    }

    private static var sourceOptions: [CFString: Any] { [kCGImageSourceShouldCache: false] }

    /// ImageIO makes a tile of a smaller JPEG sooner: it decodes that at an eighth of its size.
    private static let hardwareTileByteFloor = 400_000

    /// A JPEG in memory: a whole file, or the camera's own preview from a RAW.
    private struct JPEG {
        let data: Data
        let source: CGImageSource
        var isNikonPreview = false
        /// How the photo is turned, when the JPEG itself isn't what ImageIO asks.
        var orientation: Int?

        init?(_ data: Data) {
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
            (self.data, self.source) = (data, source)
        }
    }

    /// Nil when ImageIO has to read the file itself.
    private static func jpeg(in url: URL, covering maxPixel: CGFloat) -> JPEG? {
        switch url.pathExtension.lowercased() {
        case "nef": return nikonPreview(in: url, covering: maxPixel)
        case "raf":
            guard JPEGDecoder.shared != nil, maxPixel >= thumbPixelSize, let raw = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(raw, 0, sourceOptions as CFDictionary) as? [CFString: Any],
                  let data = CameraFileLayout.rafPreview(in: url), let frame = JPEGDecoder.Frame(data),
                  // As in `decodeImage`: a smaller preview gives way to the RAW itself.
                  CGFloat(max(frame.width, frame.height)) >= min(maxPixel, fullPixelSize) * 0.9 else { return nil }
            var preview = JPEG(data)
            preview?.orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            return preview
        case "jpg", "jpeg":
            guard JPEGDecoder.shared != nil, maxPixel >= thumbPixelSize, let file = try? FileHandle(forReadingFrom: url),
                  let size = try? file.seekToEnd(), maxPixel >= fullPixelSize || size >= hardwareTileByteFloor,
                  (try? file.seek(toOffset: 0)) != nil, let start = try? file.read(upToCount: 1 << 17),
                  !carriesPicture(start, covering: maxPixel) else { return nil }
            return (try? Data(contentsOf: url)).flatMap(JPEG.init)
        default: return nil
        }
    }

    /// A phone puts a picture as large as a tile in the photo's Exif block. ImageIO shows that one, sooner than any decode.
    private static func carriesPicture(_ start: Data, covering maxPixel: CGFloat) -> Bool {
        guard let at = start.dropFirst(2).range(of: Data([0xff, 0xd8, 0xff]))?.lowerBound,
              let size = JPEG(Data(start[at...])).flatMap({ storedPixelSize(of: $0.source) }) else { return false }
        return max(size.width, size.height) >= maxPixel * 0.9
    }

    /// `jpeg` through the Mac's JPEG decoder, upright, in the size and color space ImageIO gives it. Nil for anything unusual.
    private static func hardwareDecode(_ jpeg: JPEG, longEdge: (CGSize) -> CGFloat) -> CGImage? {
        guard let decoder = JPEGDecoder.shared, let frame = JPEGDecoder.Frame(jpeg.data),
              case let longEdge = longEdge(CGSize(width: frame.width, height: frame.height)),
              // The decoder halves the color of a 4:4:4 photo, which shows when the photo itself isn't halved.
              frame.sampling != 0x11 || 2 * longEdge <= CGFloat(max(frame.width, frame.height)),
              let props = CGImageSourceCopyPropertiesAtIndex(jpeg.source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
              // ImageIO also stretches a scan whose pixels aren't square.
              props[kCGImagePropertyDPIWidth] as? Double == props[kCGImagePropertyDPIHeight] as? Double,
              let space = CGImageSourceCreateImageAtIndex(jpeg.source, 0, sourceOptions as CFDictionary)?.colorSpace, space.model == .rgb,
              // ImageIO calls the preview in a RAF sRGB, also when the camera was set to Adobe RGB.
              jpeg.orientation == nil || space.name == CGColorSpace.sRGB,
              let photo = decoder.picture(jpeg.data, frame: frame, orientation: jpeg.orientation ?? props[kCGImagePropertyOrientation] as? Int ?? 1,
                                          longEdge: longEdge) else { return nil }
        return image(of: photo, space: space)
    }

    /// The smallest JPEG in a Nikon RAW that covers the request. ImageIO finds the camera's
    /// pictures too, but through the system's RAW engine, which takes several times as long.
    /// Nil for anything unusual: ImageIO then reads the file itself.
    private static func nikonPreview(in url: URL, covering maxPixel: CGFloat) -> JPEG? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ range: Range<Int64>) throws -> Data {
            try file.seek(toOffset: UInt64(range.lowerBound))
            return try file.read(upToCount: range.count) ?? Data()
        }
        return try? withoutActuallyEscaping(read) { read in
            guard let previews = try CameraFileLayout.nikonPreviews(size: Int64(file.seekToEnd()), read: read) else { return nil }
            for range in previews.jpegs {
                // The header, which tells the size, is under a kilobyte.
                guard let size = try JPEG(read(range.prefix(4096))).flatMap({ storedPixelSize(of: $0.source) }), max(size.width, size.height) >= maxPixel,
                      abs(size.width / size.height / previews.shape - 1) < 0.02 else { continue }
                let jpeg = try read(range)
                guard jpeg.count == range.count, jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]) else { return nil }
                // Only the RAW says how the photo is turned, so the JPEG gets an Exif block that does.
                let exif = [0xff, 0xd8, 0xff, 0xe1, 0, 34] + Array("Exif\0\0MM\0*".utf8)
                    + [0, 0, 0, 8, 0, 1, 1, 0x12, 0, 3, 0, 0, 0, 1, 0, previews.turn, 0, 0, 0, 0, 0, 0]
                var preview = JPEG(Data(exif) + jpeg.dropFirst(2))
                preview?.isNikonPreview = true
                return preview
            }
            return nil
        }
    }

    private static func storedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }

    /// Fit preview decode. `.bounded` is the original 4,096-pixel request;
    /// the other cases request a size ImageIO produces without resampling.
    static func decodeFitImage(url: URL, sizing: FitDecodeSizing) -> CGImage? {
        CameraFolder.read(url, .preview) { decodeFit($0, sizing: sizing)?.image }
    }

    private static func decodeFit(_ file: CameraFolder.Readable, sizing: FitDecodeSizing) -> FitDecode? {
        if file.isWhole, let jpeg = jpeg(in: file.url, covering: fullPixelSize) {
            let image = hardwareDecode(jpeg) { size in
                switch sizing {
                case .bounded: fullPixelSize
                case .embeddedPreview: fitOutputPixelBound
                case .exactScale(let coverage): exactScalePixelSize(orientedSize: size, coverage: coverage)
                }
            }
            if let image = image ?? (jpeg.isNikonPreview ? shrunkFit(jpeg.source) : nil) { return FitDecode(image: image, isInSurface: true) }
            if jpeg.isNikonPreview, let image = decodeImage(
                source: jpeg.source, isWhole: true, pixelSize: storedPixelSize(of: jpeg.source), maxPixel: fullPixelSize) {
                return FitDecode(image: image)
            }
        }
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let pixelSize = storedPixelSize(of: source)
        var request = fullPixelSize, embedded: CGFloat?
        switch sizing {
        case .bounded: break
        // A camera preview up to the hard bound returns as stored; the
        // undersized check and full fallback still use the usual bound.
        case .embeddedPreview: embedded = fitOutputPixelBound
        case .exactScale(let coverage):
            if let pixelSize { request = exactScalePixelSize(orientedSize: pixelSize, coverage: coverage) }
        }
        if file.isWhole, embedded == nil, request == fullPixelSize, let image = shrunkFit(source) {
            return FitDecode(image: image, isInSurface: true)
        }
        return decodeImage(source: source, isWhole: file.isWhole, pixelSize: pixelSize, maxPixel: request,
                           embeddedMaxPixel: embedded, embeddedAcceptancePixelSize: fullPixelSize).map { FitDecode(image: $0) }
    }

    /// The smallest JPEG decoder scale (1/8, 1/4, 1/2) whose output still
    /// covers the photo fitted to `coverage` and the 3,840-pixel custom-zoom
    /// floor, else native size within the
    /// hard bound, else the original bounded request. Never more than
    /// `fitOutputPixelBound` pixels on the long edge.
    static func exactScalePixelSize(orientedSize: CGSize, coverage: CGSize) -> CGFloat {
        let long = max(orientedSize.width, orientedSize.height)
        guard long > fullPixelSize, orientedSize.width > 0, orientedSize.height > 0,
              coverage.width > 0, coverage.height > 0 else { return fullPixelSize }
        let fitted = min(1, coverage.width / orientedSize.width, coverage.height / orientedSize.height)
        // Keep enough detail for custom zoom below 100%, even on small displays.
        let required = max(min(long, 3840), min(fullPixelSize, (long * fitted).rounded(.up)))
        for divisor: CGFloat in [8, 4, 2] {
            // libjpeg rounds scaled dimensions up.
            let scaled = (long / divisor).rounded(.up)
            if scaled >= required && scaled <= fitOutputPixelBound { return scaled }
        }
        return long <= fitOutputPixelBound ? long : fullPixelSize
    }

    /// Nil for part of a camera's file whose preview is too small: the real image isn't there yet.
    private static func decodeImage(
        source: CGImageSource,
        isWhole: Bool,
        pixelSize: CGSize?,
        maxPixel: CGFloat,
        embeddedMaxPixel: CGFloat? = nil,
        embeddedAcceptancePixelSize: CGFloat? = nil
    ) -> CGImage? {
        // Exact-scale Fit requests must not lower the old embedded-preview
        // acceptance threshold. The fallback still decodes at the exact scale.
        var target = max(maxPixel, embeddedAcceptancePixelSize ?? maxPixel)
        if let pixelSize {
            target = min(target, max(pixelSize.width, pixelSize.height))
        }

        let fastOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: embeddedMaxPixel ?? maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let fast = CGImageSourceCreateThumbnailAtIndex(source, 0, fastOptions as CFDictionary)
        if let fast, CGFloat(max(fast.width, fast.height)) >= target * 0.9 {
            return fast
        }
        guard isWhole else { return nil }

        // Embedded preview was too small — decode the real image at full quality.
        let fullOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, fullOptions as CFDictionary) ?? fast
    }

    static func fullCacheKey(for item: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder = .appleDefault) -> String {
        fullCacheKey(for: item, mode: mode, decoder: decoder,
                     sizing: FitDecodeSizing(item: item, mode: mode, coverage: displayCoverage))
    }

    static func fullCacheKey(for item: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder, sizing: FitDecodeSizing) -> String {
        let key = cacheKey(for: item)
        return mode.rendersRAW(for: item) ? "\(key)|apple-raw-presentation-v2|\(decoder.rawValue)" : key + sizing.keySuffix
    }

    // MARK: - Fit sizing

    /// Hard long-edge limit for Fit outputs that skip resampling: 12.5% over
    /// the 4,096-pixel bound, about 7 MiB more per decoded 3:2 image.
    static let fitOutputPixelBound: CGFloat = 4608

    /// Largest active display in backing pixels. No Fit viewport can show
    /// more, and window resizing never changes it, so it is the size tier.
    /// nil (no display) keeps the bounded request.
    static var displayCoverage: CGSize? { DisplayCoverage.shared.current }
    static let displayCoverageDidChange = Notification.Name("louppe.display-coverage-changed")

    private final class DisplayCoverage: @unchecked Sendable {
        static let shared = DisplayCoverage()
        private let lock = NSLock()
        private var value: CGSize?
        private var observer: NSObjectProtocol?

        private init() {
            value = Self.measure()
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
            ) { [weak self] _ in
                self?.update(Self.measure())
            }
        }

        var current: CGSize? { lock.withLock { value } }

        func update(_ newValue: CGSize?) {
            let changed = lock.withLock {
                guard value != newValue else { return false }
                value = newValue
                return true
            }
            if changed { NotificationCenter.default.post(name: ImagePipeline.displayCoverageDidChange, object: nil) }
        }

        /// CoreGraphics display modes are safe off the main thread.
        private static func measure() -> CGSize? {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
            var width = 0, height = 0
            for display in displays.prefix(Int(count)) {
                guard let mode = CGDisplayCopyDisplayMode(display) else { continue }
                let rotated = Int(CGDisplayRotation(display).rounded()) % 180 == 90
                width = max(width, rotated ? mode.pixelHeight : mode.pixelWidth)
                height = max(height, rotated ? mode.pixelWidth : mode.pixelHeight)
            }
            return width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
        }
    }

    // MARK: - Cache keys

    /// Internal so the performance checks can enforce that cache lookup stays
    /// independent of the live filesystem after scanning.
    static func cacheKey(for item: PhotoItem) -> String {
        // Relative IDs repeat across folders and survive same-folder rescans.
        // v5 added the scan-time physical identity to byte-exact path, content
        // timestamps, size, and kind so a replacement cannot share pixels.
        // v6 lets a volume UUID replace the transient device number and mount
        // root, so a remounted drive keeps its thumbnails.
        "\(item.contentRevision.cacheIdentity)|v6"
    }

    /// Exact v5 key for the current identity: a promotion source only.
    static func v5ThumbnailCacheKey(for item: PhotoItem) -> String {
        "\(item.contentRevision.v5CacheIdentity)|v5"
    }

    /// Immediately previous key. It is only a compatibility candidate after
    /// its cache-file creation date proves it cannot predate the scanned file.
    static func previousThumbnailCacheKey(for item: PhotoItem) -> String {
        let mtime = item.primaryModificationDate?.timeIntervalSince1970 ?? 0
        let absoluteIdentity = FolderScanner.fileSystemIdentityPath(
            for: item.primaryURL
        )
        return "\(absoluteIdentity)|\(mtime)|\(item.mediaKind.rawValue)|v4"
    }

    /// Previous thumbnail key, used only as a one-way compatibility read for
    /// ASCII filesystem paths where decoded and byte identity cannot diverge.
    static func legacyThumbnailCacheKey(for item: PhotoItem) -> String? {
        let path = item.primaryURL.path
        guard path.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        let mtime = item.primaryModificationDate?.timeIntervalSince1970 ?? 0
        return "\(path)|\(mtime)|\(item.mediaKind.rawValue)|v3"
    }

    private static func compatibilityThumbnailCacheKeys(
        for item: PhotoItem
    ) -> [String] {
        var keys = [previousThumbnailCacheKey(for: item)]
        if let v3 = legacyThumbnailCacheKey(for: item) {
            keys.append(v3)
        }
        return keys
    }

    static func compatibilityThumbnailIsSafe(
        at cacheURL: URL,
        for item: PhotoItem
    ) -> Bool {
        let revision = item.contentRevision
        guard revision.stableFileIdentity == nil,
              let sourceFloor = revision.compatibilityCacheFloorDate,
              let values = try? cacheURL.resourceValues(
                forKeys: [.isRegularFileKey, .contentModificationDateKey]
              ),
              values.isRegularFile == true,
              let cacheDate = values.contentModificationDate
        else {
            return false
        }
        return cacheDate >= sourceFloor
    }

    static func diskFileName(for key: String) -> String {
        // Stable, filesystem-safe name derived from the cache key.
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx.jpg", hash)
    }

    private static func cost(of image: CGImage) -> Int {
        image.bytesPerRow * image.height
    }

    static func shouldPruneDiskCache(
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

    /// Called under diskWriteLock after a completed write. Before this process
    /// knows the cache total, one interval of writes starts a pass; afterwards
    /// a pass starts only when the known total plus later writes exceeds the
    /// ceiling. The flag prevents overlapping launch and live passes.
    private func claimLiveMaintenanceLocked() -> Bool {
        guard let interval = liveMaintenanceInterval, !maintenanceRunning,
              diskBytesSinceMaintenance >= Self.maintenanceBackoffBytes(
                interval: interval, consecutiveFailures: maintenanceFailureStreak)
        else { return false }
        let due = knownDiskBytes.map { $0 + diskBytesSinceMaintenance > diskByteLimit }
            ?? (diskBytesSinceMaintenance >= interval)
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
        let claimed = diskWriteLock.withLock {
            guard !maintenanceRunning else { return false }
            maintenanceRunning = true
            return true
        }
        if claimed { runClaimedMaintenance() }
    }

    private func runClaimedMaintenance() {
        Task.detached(priority: .utility) { [self] in
            diskWriteLock.withLock {
                diskBytesSinceMaintenance = 0
                maintenanceStartCount += 1
                activeMaintenancePasses += 1
                peakMaintenancePasses = max(peakMaintenancePasses, activeMaintenancePasses)
            }
            let result = await pruneDiskCacheWithAdmission()
            let (continues, failures) = diskWriteLock.withLock {
                activeMaintenancePasses -= 1
                maintenanceRunning = false
                maintenancePassCount += 1
                // Writes during the pass may already be in the walked total;
                // counting them again only makes the next pass earlier.
                // Undeleted files remain in a fully listed total.
                knownDiskBytes = result.totalIsKnown ? result.remainingBytes : nil
                maintenanceFailureStreak = result.succeeded ? 0 : maintenanceFailureStreak + 1
                // Writes that finished during the pass could not claim it; chain
                // one more pass now rather than waiting for a later write.
                return (result.succeeded && claimLiveMaintenanceLocked(), maintenanceFailureStreak)
            }
            if result.succeeded {
                if maintenanceRecordsDefaults {
                    UserDefaults.standard.set(Date(), forKey: Self.lastDiskPruneDefaultsKey)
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
    private func pruneDiskCacheWithAdmission(
        onBatch: (@Sendable (Int) -> Void)? = nil
    ) async -> DiskPruneResult {
        let pass = DiskCachePrunePass(root: diskCacheRoot, limit: diskByteLimit,
                                      target: Self.evictionTarget(limit: diskByteLimit,
                                                                  interval: liveMaintenanceInterval),
                                      remover: testingDiskRemover)
        while await foregroundWork.waitForBackgroundAdmission() {
            let done = await withCheckedContinuation { continuation in
                diskQueue.async {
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
    func pruneDiskCacheForTesting(onBatch: (@Sendable (Int) -> Void)? = nil) async -> Bool {
        await pruneDiskCacheWithAdmission(onBatch: onBatch).succeeded
    }

    var diskMaintenanceForTesting: (running: Bool, passes: Int, knownBytes: Int64?, consecutiveFailures: Int) {
        diskWriteLock.withLock { (maintenanceRunning, maintenancePassCount, knownDiskBytes, maintenanceFailureStreak) }
    }

    func startDiskMaintenanceForTesting() { startMaintenanceIfIdle() }

    /// Claimed passes, including any not yet running their first batch.
    var diskMaintenanceStartsForTesting: Int {
        diskWriteLock.withLock { maintenanceStartCount + (maintenanceRunning && activeMaintenancePasses == 0 ? 1 : 0) }
    }

    var diskMaintenancePeakConcurrencyForTesting: Int { diskWriteLock.withLock { peakMaintenancePasses } }
    #endif

    /// Outcome of one maintenance pass. Files that could not be deleted stay
    /// in `remainingBytes`; any failed deletion makes the pass a failure.
    struct DiskPruneResult: Sendable {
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
    private final class DiskCachePrunePass: @unchecked Sendable {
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

        var succeeded: Bool { listingSucceeded && failedDeletions == 0 }

        /// `completed` is false when admission ended the pass early.
        func result(completed: Bool) -> DiskPruneResult {
            DiskPruneResult(totalIsKnown: completed && enumerated && listingSucceeded,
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
