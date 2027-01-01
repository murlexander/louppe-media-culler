import Foundation
import AppKit
import os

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
    let diskCache: ThumbnailDiskCache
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
    static let neighbourPrefetchLimit = 4 // Existing [+1, +2, +3, -1] window.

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

    static let thumbPixelSize: CGFloat = 320
    static let fullPixelSize: CGFloat = 4096
    static let fullCacheByteLimit = 384 * 1024 * 1024

    private convenience init() {
        // Test hosts get a disposable per-process root and no daily pruning,
        // so hidden test decodes cannot fill or evict a person's thumbnails.
        self.init(
            testingDiskCacheRoot: ThumbnailDiskCache.sharedRoot,
            schedulesMaintenance: !RebuildableCacheLocation.isTestHost
        )
    }

    /// Production code always uses `shared`. Tests call this directly and so
    /// skip UserDefaults and pruning.
    init(
        testingDiskCacheRoot diskCacheRoot: URL,
        schedulesMaintenance: Bool = false,
        thumbnailConcurrency: Int? = nil,
        fullConcurrency: Int? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        diskCacheByteLimit: Int64 = ThumbnailDiskCache.defaultByteLimit,
        fullCacheByteLimit: Int = ImagePipeline.fullCacheByteLimit,
        liveMaintenanceWriteInterval: Int64? = nil,
        decoder: (@Sendable (URL, CGFloat) -> CGImage?)? = nil,
        // After `decoder`, so trailing decoder closures bind to it.
        diskCacheRemover: (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.foregroundWork = foregroundWork
        diskCache = ThumbnailDiskCache(root: diskCacheRoot, schedulesMaintenance: schedulesMaintenance,
                                       byteLimit: diskCacheByteLimit, liveMaintenanceWriteInterval: liveMaintenanceWriteInterval,
                                       foregroundWork: foregroundWork, remover: diskCacheRemover)
        testingDecoder = decoder
        fullCache = FitPreviewCache(countLimit: 8, costLimit: fullCacheByteLimit)
        thumbCache.countLimit = 1200
        thumbCache.totalCostLimit = 256 * 1024 * 1024
        if let thumbnailConcurrency { thumbnailDecodeQueue.maxConcurrentOperationCount = max(1, thumbnailConcurrency) }
        if let fullConcurrency { fullDecodeQueue.maxConcurrentOperationCount = max(1, fullConcurrency) }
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
        guard !FileManager.default.fileExists(atPath: diskCache.url(for: key).path)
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
            loadFullSync(revision: revision, rendersRAW: rendersRAW, sizing: sizing, decoder: decoder)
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
            guard await admission.waitForBackgroundAdmission(), !Task.isCancelled, let self, let operation else { return }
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
                diskCache.enqueueWrite(image: write.image, url: write.url, builtForDisk: pending.needsThumbnailDiskWrite)
            }
        }
        let waiters = Array(pending.waiters.values)
        inFlightLock.unlock()
        for waiter in waiters { waiter.resume(returning: result?.image) }
        withExtendedLifetime(evicted) {}
    }

    #if LOUPPE_TEST_SEAMS
    func evictThumbnailForTesting(for item: PhotoItem) {
        thumbCache.removeObject(forKey: Self.cacheKey(for: item) as NSString)
    }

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
        let diskURL = diskCache.url(for: key)
        if let stored = diskCache.image(at: diskURL, v5Key: Self.v5ThumbnailCacheKey(for: item)) {
            return DecodedImage(stored)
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

    private func loadFullSync(revision: MediaSourceRevision, rendersRAW: Bool, sizing: FitDecodeSizing, decoder: AppleRawDecoder) -> DecodedImage? {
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

    static func fullCacheKey(for item: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder = .appleDefault) -> String {
        fullCacheKey(for: item, mode: mode, decoder: decoder,
                     sizing: FitDecodeSizing(item: item, mode: mode, coverage: displayCoverage))
    }

    static func fullCacheKey(for item: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder, sizing: FitDecodeSizing) -> String {
        let key = cacheKey(for: item)
        return mode.rendersRAW(for: item) ? "\(key)|apple-raw-presentation-v2|\(decoder.rawValue)" : key + sizing.keySuffix
    }

    // MARK: - Cache keys

    /// Internal so tests can enforce that cache lookup stays
    /// independent of the live filesystem after scanning.
    static func cacheKey(for item: PhotoItem) -> String {
        // Relative IDs repeat across folders and survive same-folder rescans.
        // The key holds the scanned file's identity, so a replacement never
        // shares its pixels.
        "\(item.contentRevision.cacheIdentity)|v6"
    }

    /// Exact v5 key for the current identity: a promotion source only.
    static func v5ThumbnailCacheKey(for item: PhotoItem) -> String {
        "\(item.contentRevision.v5CacheIdentity)|v5"
    }

    static func cost(of image: CGImage) -> Int {
        image.bytesPerRow * image.height
    }
}
