import Foundation
import CoreImage
import ImageIO

/// A lazy, oriented Core Image recipe for one source file. Holding this object
/// allocates no pixels for RAW and up to a whole decoded photo for other formats
/// (`decodedByteCount`); individual source-pixel tiles are rendered on demand.
final class ZoomImageSource: @unchecked Sendable {
    let key: String
    let image: CIImage
    let pixelSize: CGSize
    let sourceRevision: MediaSourceRevision?
    let decoder: AppleRawDecoder
    let sourceAccess: MediaReadAccess?
    /// An upper estimate of what this recipe holds; zero for RAW.
    let decodedByteCount: Int

    init(key: String, image: CIImage, pixelSize: CGSize, sourceRevision: MediaSourceRevision? = nil, decoder: AppleRawDecoder = .appleDefault, sourceAccess: MediaReadAccess? = nil, decodedByteCount: Int = 0) {
        self.key = key
        self.image = image
        self.pixelSize = pixelSize
        self.sourceRevision = sourceRevision
        self.decoder = decoder
        self.sourceAccess = sourceAccess
        self.decodedByteCount = decodedByteCount
    }

    /// Cache recipes hold a capability, never a permanently open scope. Each
    /// later tile starts its own operation lease from this exact authority.
    func retainingSourceAccess(_ authority: MediaReadAccess?) -> ZoomImageSource {
        guard let authority else { return self }
        return ZoomImageSource(key: key, image: image, pixelSize: pixelSize,
                               sourceRevision: sourceRevision, decoder: decoder,
                               sourceAccess: authority, decodedByteCount: decodedByteCount)
    }
}

struct ZoomTileCoordinate: Hashable, Sendable {
    let column: Int
    let row: Int

    func pixelRect(
        sourceSize: CGSize,
        tilePixels: Int = HighResolutionImagePipeline.tilePixelSize
    ) -> CGRect? {
        guard column >= 0, row >= 0, tilePixels > 0 else { return nil }
        let x = CGFloat(column * tilePixels)
        let y = CGFloat(row * tilePixels)
        guard x < sourceSize.width, y < sourceSize.height else { return nil }
        return CGRect(
            x: x,
            y: y,
            width: min(CGFloat(tilePixels), sourceSize.width - x),
            height: min(CGFloat(tilePixels), sourceSize.height - y)
        )
    }
}

struct ZoomImageTile: @unchecked Sendable {
    let coordinate: ZoomTileCoordinate
    let pixelRect: CGRect
    let image: CGImage
}

/// Bounded source-region renderer used only by Gallery 100% mode.
///
/// Core Image keeps the source lazy. The operation queue limits expensive RAW
/// work to two tiles at a time, and the LRU stores at most 128 MiB of decoded
/// tile pixels. Requests for the same file/tile are coalesced.
final class HighResolutionImagePipeline: @unchecked Sendable {
    static let shared = HighResolutionImagePipeline()
    static let tilePixelSize = 1024
    static let tileCacheCostLimit = 128 * 1024 * 1024

    private struct TileKey: Hashable {
        let sourceKey: String
        let coordinate: ZoomTileCoordinate
        let showsClippingWarnings: Bool
        let showsFocusPeaking: Bool
    }

    private final class PendingSource {
        var waiters: [UUID: CheckedContinuation<ZoomImageSource?, Never>]
        let operation: BlockOperation
        let readAccess: MediaOperationReadAccess
        var admissionTask: Task<Void, Never>?
        var submitted = false
        /// Neighbour or dwell work that no visible caller has promoted.
        var isPrefetch = false
        /// `releasedSources` when the newest waiter asked.
        var releasedSources = 0

        init(
            waiters: [UUID: CheckedContinuation<ZoomImageSource?, Never>],
            operation: BlockOperation,
            readAccess: MediaOperationReadAccess
        ) {
            self.waiters = waiters
            self.operation = operation
            self.readAccess = readAccess
        }
    }

    private final class PendingTile {
        var waiters: [CheckedContinuation<ZoomImageTile?, Never>]
        let operation: BlockOperation
        let readAccess: MediaOperationReadAccess

        init(
            waiters: [CheckedContinuation<ZoomImageTile?, Never>],
            operation: BlockOperation,
            readAccess: MediaOperationReadAccess
        ) {
            self.waiters = waiters
            self.operation = operation
            self.readAccess = readAccess
        }
    }

    private struct TileCacheEntry {
        let tile: ZoomImageTile
        let cost: Int
        var lastAccess: UInt64
    }

    private let renderQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "louppe.decode.actual-size"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let context = CIContext()
    /// Core Image's GPU service can be unavailable in restricted tests or
    /// after a transient graphics-process failure. The CPU context is a
    /// deterministic fallback rather than leaving 100% view blurry.
    private let softwareContext = CIContext(
        options: [.useSoftwareRenderer: true]
    )
    private let outputColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB)
        ?? CGColorSpaceCreateDeviceRGB()
    /// Unclamped linear light, so a half-float intermediate keeps a RAW
    /// recipe's values for the filters that read it.
    private let linearColorSpace =
        CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        ?? CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private var sourceCache: [String: ZoomImageSource] = [:]
    /// The first cached one makes room. Prefetch ranks its window here before
    /// the recipes exist, so one that is ready keeps its place.
    private var sourceCacheOrder: [String] = []
    /// A photo that had to go isn't decoded again only to go once more.
    private var lastEvicted: (key: String, decodedByteCount: Int)?
    private var sourceInFlight: [String: PendingSource] = [:]
    /// How often a closing folder freed its recipes. Guarded by lock.
    private var releasedSources = 0
    private var tileCache: [TileKey: TileCacheEntry] = [:]
    private var tileCacheCost = 0
    private var tileAccessCounter: UInt64 = 0
    private var tileInFlight: [TileKey: PendingTile] = [:]
    // Guarded by lock. Unpromoted recipe prefetch waits for background
    // admission and holds at most one of the two tile lanes.
    private var prefetchLane = PrefetchLane<String>()
    // Guarded by lock. Set by the first visible recipe request for a
    // whole-image format, which is how 100% asks for one.
    private var wholeImageZoomUsed = false
    #if LOUPPE_TEST_SEAMS
    // Configure before starting workers; pauses after lane ownership transfers.
    var beforePrefetchHandoffSubmissionForTesting: (@Sendable () -> Void)?
    private var recipeBuilds = 0
    #endif
    private let foregroundWork: ForegroundWorkCoordinator
    /// Header reads for the Fit readout: tiny, serial, never on a tile lane.
    private let pixelSizeQueue = DispatchQueue(label: "louppe.zoom-pixel-size", qos: .userInitiated)
    private var pixelSizeCache: [String: CGSize] = [:]
    private let testingSource: (@Sendable (MediaSourceRevision, String, AppleRawDecoder) -> ZoomImageSource?)?

    private let testingTile: (@Sendable (ZoomImageSource, ZoomTileCoordinate) -> ZoomImageTile?)?
    private let testingPixelSize: (@Sendable (MediaSourceRevision) -> CGSize?)?

    private init() {
        testingSource = nil; testingTile = nil; testingPixelSize = nil
        foregroundWork = .shared
    }

    /// Fault-injected source construction still passes through revision checks,
    /// waiter ownership and the real operation queue (shared with tile work).
    init(
        testingSourceConcurrency: Int,
        tileRenderer: (@Sendable (ZoomImageSource, ZoomTileCoordinate) -> ZoomImageTile?)? = nil,
        pixelSize: (@Sendable (MediaSourceRevision) -> CGSize?)? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        source: @escaping @Sendable (MediaSourceRevision, String, AppleRawDecoder) -> ZoomImageSource?
    ) {
        self.foregroundWork = foregroundWork
        testingSource = source
        testingTile = tileRenderer
        testingPixelSize = pixelSize
        renderQueue.maxConcurrentOperationCount = max(1, testingSourceConcurrency)
    }

    func source(for item: PhotoItem, decoder: AppleRawDecoder = .appleDefault, sourceAccess: MediaReadAccess? = nil) async -> ZoomImageSource? {
        if ImagePipeline.decodesWholeImage(item) { withStateLock { wholeImageZoomUsed = true } }
        let result = await source(
            for: item,
            decoder: decoder,
            qualityOfService: .userInitiated,
            queuePriority: .veryHigh,
            sourceAccess: sourceAccess
        )
        // A reconnect may provide a fresh exact grant for the same revision.
        // Rewrap immutably; existing readers retain their original authority.
        return result?.retainingSourceAccess(sourceAccess)
    }

    private func source(
        for item: PhotoItem,
        decoder: AppleRawDecoder,
        qualityOfService: QualityOfService,
        queuePriority: Operation.QueuePriority,
        sourceAccess: MediaReadAccess?,
        waitsForAdmission: Bool = true
    ) async -> ZoomImageSource? {
        guard !Task.isCancelled else { return nil }
        let key = Self.sourceKey(for: item, decoder: decoder)
        let revision = MediaSourceRevision(item)
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = sourceCache[key] {
                    let cached = cached.retainingSourceAccess(sourceAccess)
                    sourceCache[key] = cached
                    if queuePriority == .veryHigh { touchSource(key) }
                    lock.unlock()
                    continuation.resume(returning: cached)
                    return
                }
                if let pending = sourceInFlight[key] {
                    pending.readAccess.retainIfNeeded(sourceAccess)
                    pending.waiters[waiterID] = continuation
                    pending.releasedSources = releasedSources
                    var next: (String, BlockOperation)?
                    if queuePriority == .veryHigh {
                        pending.operation.queuePriority = .veryHigh
                        pending.operation.qualityOfService = .userInitiated
                        pending.admissionTask?.cancel()
                        pending.admissionTask = nil
                        if pending.isPrefetch {
                            pending.isPrefetch = false
                            next = prefetchLane.release(ObjectIdentifier(pending.operation), isLive: isLivePrefetchLocked)
                        }
                    }
                    let operation = pending.operation
                    lock.unlock()
                    if queuePriority == .veryHigh { submitSource(key: key, operation: operation) }
                    if let next { submitSource(key: next.0, operation: next.1) }
                    return
                }

                let readAccess = MediaOperationReadAccess(sourceAccess)
                let operation = BlockOperation()
                let operationID = ObjectIdentifier(operation)
                // Queued cancellation may skip the execution block entirely.
                operation.completionBlock = { [weak self] in
                    readAccess.finish()
                    self?.prefetchSourceExited(operationID)
                }
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else { return }
                    defer { readAccess.finish() }
                    #if LOUPPE_TEST_SEAMS
                    self.withStateLock { self.recipeBuilds += 1 }
                    #endif
                    let source = autoreleasepool {
                        revision.read {
                            if let testingSource = self.testingSource {
                                return testingSource(revision, key, decoder)
                            }
                            return self.makeSource(revision: revision, key: key, decoder: decoder)
                        }
                    }
                    self.finishSource(key: key, operation: operation, source: source)
                }
                operation.qualityOfService = qualityOfService
                operation.queuePriority = queuePriority
                let pending = PendingSource(waiters: [waiterID: continuation], operation: operation, readAccess: readAccess)
                pending.isPrefetch = queuePriority == .low
                pending.releasedSources = releasedSources
                sourceInFlight[key] = pending
                if pending.isPrefetch, waitsForAdmission {
                    // Neighbour recipes yield to navigation like full previews.
                    pending.admissionTask = Task.detached(priority: .utility) { [weak self, weak operation, foregroundWork] in
                        guard await foregroundWork.waitForBackgroundAdmission(), !Task.isCancelled,
                              let self, let operation else { return }
                        self.submitSource(key: key, operation: operation)
                    }
                }
                lock.unlock()
                if !pending.isPrefetch || !waitsForAdmission { submitSource(key: key, operation: operation) }
            }
        } onCancel: { [weak self] in
            self?.cancelSourceWaiter(waiterID, key: key)
        }
    }

    /// Identity-checked under the state lock, as in `ImagePipeline.submit`.
    private func submitSource(key: String, operation: BlockOperation) {
        let admitted = withStateLock {
            guard let pending = sourceInFlight[key], pending.operation === operation,
                  !pending.submitted, !operation.isCancelled else { return false }
            pending.admissionTask = nil
            if pending.isPrefetch, !prefetchLane.claim(key, operation) { return false }
            pending.submitted = true
            return true
        }
        if admitted { renderQueue.addOperation(operation) }
    }

    private func isLivePrefetchLocked(_ key: String, _ operation: BlockOperation) -> Bool {
        guard let pending = sourceInFlight[key] else { return false }
        return pending.operation === operation && pending.isPrefetch && !pending.submitted && !operation.isCancelled
    }

    private func prefetchSourceExited(_ operation: ObjectIdentifier) {
        let next = withStateLock { prefetchLane.release(operation, isLive: isLivePrefetchLocked) }
        if let next {
            #if LOUPPE_TEST_SEAMS
            beforePrefetchHandoffSubmissionForTesting?()
            #endif
            submitSource(key: next.0, operation: next.1)
        }
    }

    /// Fit dwell: prepare the current photo's recipe as neighbour work, so
    /// a later zoom finds it without paying for every photo passed by. The
    /// dwell replaces admission; the recipe still holds only the neighbour lane.
    /// A whole-image recipe decodes and retains the photo, so the dwell builds
    /// one only after 100% has shown such a photo in this process.
    func warmSource(for item: PhotoItem, decoder: AppleRawDecoder = .appleDefault, sourceAccess: MediaReadAccess? = nil) async {
        guard item.mediaKind == .photo, item.isSupported else { return }
        if ImagePipeline.decodesWholeImage(item), !withStateLock({ wholeImageZoomUsed }) { return }
        // On screen now, whatever its place in the last 100% window.
        withStateLock { touchSource(Self.sourceKey(for: item, decoder: decoder)) }
        _ = await source(for: item, decoder: decoder, qualityOfService: .utility, queuePriority: .low,
                         sourceAccess: sourceAccess, waitsForAdmission: false)
    }

    /// Retain and replace this handle with the session's neighbour window.
    /// The photo on screen and four neighbours fill the source cache, so no
    /// neighbour pushes that photo's recipe out. They run in the caller's
    /// order, one waiter at a time, each after background admission. The last
    /// one makes room first, and isn't built when its decoded photo won't fit.
    @discardableResult
    func prefetchSources(items: [PhotoItem], around shown: PhotoItem? = nil, decoder: AppleRawDecoder = AppleRawDecoder.load(), sourceAccess: MediaReadAccess? = nil) -> Task<Void, Never> {
        guard !Task.isCancelled else { return Task {} }
        var window = shown.map { [Self.sourceKey(for: $0, decoder: decoder)] } ?? []
        var neighbours: [PhotoItem] = []
        for item in items where item.mediaKind == .photo && item.isSupported {
            let key = Self.sourceKey(for: item, decoder: decoder)
            guard !window.contains(key) else { continue }
            window.append(key)
            neighbours.append(item)
            if neighbours.count == Self.sourceCacheLimit - 1 { break }
        }
        // Older photos make room, then this window from its end.
        withStateLock {
            sourceCacheOrder.removeAll { sourceCache[$0] == nil }
            window.reversed().forEach(touchSource)
        }
        return Task.detached(priority: .utility) { [self, neighbours, window] in
            for item in neighbours {
                guard !Task.isCancelled else { break }
                guard hasRoom(for: item, in: window, decoder: decoder) else { continue }
                _ = await source(for: item, decoder: decoder, qualityOfService: .utility, queuePriority: .low, sourceAccess: sourceAccess)
            }
        }
    }

    /// Whether a photo fits when the four before it in the window have recipes.
    /// Until its own size is known it counts as the largest of them, as in one shoot.
    private func hasRoom(for item: PhotoItem, in window: [String], decoder: AppleRawDecoder) -> Bool {
        withStateLock {
            let key = Self.sourceKey(for: item, decoder: decoder)
            guard sourceCache[key] == nil else { return true }
            let held = window.prefix { $0 != key }.compactMap { sourceCache[$0]?.decodedByteCount }
            let own = item.isRaw ? 0 : lastEvicted?.key == key ? lastEvicted!.decodedByteCount : held.max() ?? 0
            return held.count < Self.sourceCacheLimit - 1 || held.reduce(own, +) <= Self.fifthDecodedByteLimit
        }
    }

    /// Oriented source pixels for the Fit zoom readout. ImageIO header
    /// properties give the recipe's extent without building it: a JPEG XL
    /// recipe decodes and retains the whole image. RAW formats outside
    /// `headerSizedRawExtensions` keep the recipe, whose crop can differ.
    func pixelSize(for item: PhotoItem, decoder: AppleRawDecoder = .appleDefault, sourceAccess: MediaReadAccess? = nil) async -> CGSize? {
        guard !Task.isCancelled else { return nil }
        let key = Self.sourceKey(for: item, decoder: decoder)
        let known: CGSize? = withStateLock { sourceCache[key]?.pixelSize ?? pixelSizeCache[key] }
        if let known { return known }
        let ext = item.primaryURL.pathExtension.lowercased()
        if FolderScanner.rawExtensions.contains(ext), !Self.headerSizedRawExtensions.contains(ext) {
            return await source(for: item, decoder: decoder, sourceAccess: sourceAccess)?.pixelSize
        }
        let revision = MediaSourceRevision(item)
        let readAccess = MediaOperationReadAccess(sourceAccess)
        let retired = PixelSizeRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pixelSizeQueue.async { [self] in
                    // The executing read owns its lease until it exits.
                    defer { readAccess.finish() }
                    guard !retired.isCancelled else { return continuation.resume(returning: nil) }
                    let size = autoreleasepool {
                        revision.read {
                            if let testingPixelSize { return testingPixelSize(revision) }
                            return Self.orientedPixelSize(url: revision.url)
                        }
                    }
                    if let size {
                        withStateLock {
                            if pixelSizeCache.count >= Self.pixelSizeCacheLimit { pixelSizeCache.removeAll(keepingCapacity: true) }
                            pixelSizeCache[key] = size
                        }
                    }
                    continuation.resume(returning: size)
                }
            }
        } onCancel: {
            retired.cancel()
        }
    }

    /// Header and recipe extents matched for every sampled NEF and RAF,
    /// including rotated files.
    static let headerSizedRawExtensions: Set<String> = ["nef", "raf"]
    static let pixelSizeCacheLimit = 1024

    /// The primary image's pixel dimensions with EXIF orientation applied,
    /// as `CIImage(contentsOf:options: [.applyOrientationProperty: true])`
    /// and `CIRAWFilter` report them.
    static func orientedPixelSize(url: URL) -> CGSize? {
        CameraFolder.read(url, .details) { orientedPixelSize(readable: $0.url) }
    }

    private static func orientedPixelSize(readable url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        // Orientations 5–8 transpose the stored pixels.
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }

    private final class PixelSizeRequest: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private func cancelSourceWaiter(_ waiterID: UUID, key: String) {
        var next: (String, BlockOperation)?
        lock.lock()
        guard let pending = sourceInFlight[key], let waiter = pending.waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }
        if pending.waiters.isEmpty {
            sourceInFlight.removeValue(forKey: key)
            pending.admissionTask?.cancel()
            // Cancellation cannot release a running synchronous recipe's lane.
            pending.operation.cancel()
            if !pending.submitted {
                pending.readAccess.finish()
                next = prefetchLane.release(ObjectIdentifier(pending.operation), isLive: isLivePrefetchLocked)
            }
        }
        lock.unlock()
        waiter.resume(returning: nil)
        if let next { submitSource(key: next.0, operation: next.1) }
    }

    #if LOUPPE_TEST_SEAMS
    func sourceWaiterCountForTesting(for item: PhotoItem, decoder: AppleRawDecoder = .appleDefault) -> Int {
        withStateLock { sourceInFlight[Self.sourceKey(for: item, decoder: decoder)]?.waiters.count ?? 0 }
    }

    var prefetchLaneForTesting: (held: Bool, parked: Int) {
        withStateLock { (prefetchLane.isHeld, prefetchLane.parkedCount) }
    }

    func sourceIsCachedForTesting(for item: PhotoItem, decoder: AppleRawDecoder = .appleDefault) -> Bool {
        withStateLock { sourceCache[Self.sourceKey(for: item, decoder: decoder)] != nil }
    }

    /// 100% recipes this pipeline started building; cache hits do not count.
    var recipeBuildsForTesting: Int { withStateLock { recipeBuilds } }

    func forgetWholeImageZoomForTesting() { withStateLock { wholeImageZoomUsed = false } }

    func waitForSourceWorkForTesting() async {
        await withCheckedContinuation { continuation in
            let barrier = BlockOperation { continuation.resume() }
            for operation in renderQueue.operations { barrier.addDependency(operation) }
            renderQueue.addOperation(barrier)
        }
    }
    #endif

    /// `queuePriority`: `.normal` for the margin around the viewport, so its
    /// tiles never run before one the photographer is waiting to see.
    func tile(
        for source: ZoomImageSource,
        coordinate: ZoomTileCoordinate,
        showsClippingWarnings: Bool = false,
        showsFocusPeaking: Bool = false,
        queuePriority: Operation.QueuePriority = .veryHigh
    ) async -> ZoomImageTile? {
        guard coordinate.pixelRect(sourceSize: source.pixelSize) != nil else {
            return nil
        }
        let key = TileKey(
            sourceKey: source.key,
            coordinate: coordinate,
            showsClippingWarnings: showsClippingWarnings,
            showsFocusPeaking: showsFocusPeaking
        )
        return await withCheckedContinuation { continuation in
            lock.lock()
            if var cached = tileCache[key] {
                tileAccessCounter &+= 1
                cached.lastAccess = tileAccessCounter
                tileCache[key] = cached
                lock.unlock()
                continuation.resume(returning: cached.tile)
                return
            }
            if let pending = tileInFlight[key] {
                pending.readAccess.retainIfNeeded(source.sourceAccess)
                pending.waiters.append(continuation)
                pending.operation.queuePriority = queuePriority
                lock.unlock()
                return
            }

            let readAccess = MediaOperationReadAccess(source.sourceAccess)
            let operation = BlockOperation()
            operation.completionBlock = { readAccess.finish() }
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let self, let operation, !operation.isCancelled else { return }
                defer { readAccess.finish() }
                let tile = autoreleasepool {
                    self.validatedTile(
                        source: source,
                        coordinate: coordinate,
                        showsClippingWarnings: showsClippingWarnings,
                        showsFocusPeaking: showsFocusPeaking
                    )
                }
                self.finishTile(key: key, operation: operation, tile: tile)
            }
            operation.qualityOfService = .userInitiated
            operation.queuePriority = queuePriority
            tileInFlight[key] = PendingTile(
                waiters: [continuation],
                operation: operation,
                readAccess: readAccess
            )
            lock.unlock()
            renderQueue.addOperation(operation)
        }
    }

    /// Cancels queued work the current viewport no longer needs. A tile that
    /// is already inside Core Image may finish, but its removed request has no
    /// waiter and cannot be displayed over a newer photo. Queued tiles in
    /// `visible` move ahead of the margin.
    func retainTileRequests(
        sourceKey: String,
        coordinates: Set<ZoomTileCoordinate>,
        visible: Set<ZoomTileCoordinate> = [],
        showsClippingWarnings: Bool = false,
        showsFocusPeaking: Bool = false
    ) {
        cancelTileRequests { key in
            key.sourceKey != sourceKey
                || key.showsClippingWarnings != showsClippingWarnings
                || key.showsFocusPeaking != showsFocusPeaking
                || !coordinates.contains(key.coordinate)
        }
        withStateLock {
            for (key, pending) in tileInFlight {
                pending.operation.queuePriority = visible.contains(key.coordinate) ? .veryHigh : .normal
            }
        }
    }

    func cancelTileRequests(exceptSourceKey sourceKey: String?) {
        cancelTileRequests { key in
            sourceKey == nil || key.sourceKey != sourceKey
        }
    }

    var cachedTileCost: Int {
        withStateLock { tileCacheCost }
    }

    var cachedTileCount: Int {
        withStateLock { tileCache.count }
    }

    /// The folder closed: nothing zooms into its photos any more. A recipe
    /// still being built stays out of the cache, unless someone asks again.
    func releaseSourcesAndTiles() {
        let released = withStateLock {
            releasedSources += 1
            defer { sourceCache = [:]; sourceCacheOrder = []; tileCache = [:]; tileCacheCost = 0 }
            return (sourceCache, tileCache)
        }
        // The pixels are freed outside the lock.
        withExtendedLifetime(released) {}
    }

    func removeAllTiles() {
        withStateLock {
            tileCache.removeAll(keepingCapacity: false)
            tileCacheCost = 0
        }
        context.clearCaches()
        softwareContext.clearCaches()
    }

    static func sourceKey(for item: PhotoItem, decoder: AppleRawDecoder) -> String {
        let key = ImagePipeline.cacheKey(for: item)
        return item.isRaw ? "\(key)|apple-raw-source-v2|\(decoder.rawValue)" : key
    }

    private func makeSource(revision: MediaSourceRevision, key: String, decoder: AppleRawDecoder) -> ZoomImageSource? {
        let url = revision.url
        let ext = url.pathExtension.lowercased()
        let original: CIImage?
        if FolderScanner.rawExtensions.contains(ext) {
            original = RawImageRendering.image(url: url, decoder: decoder)
        } else {
            original = (try? CameraFolder.readable(url)).flatMap {
                CIImage(contentsOf: $0.url, options: [.applyOrientationProperty: true])
            }
        }
        guard let original else { return nil }
        let extent = original.extent.integral
        guard extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else { return nil }
        let normalized = original.transformed(
            by: CGAffineTransform(
                translationX: -extent.minX,
                y: -extent.minY
            )
        )
        return ZoomImageSource(
            key: key,
            image: normalized,
            pixelSize: extent.size,
            sourceRevision: revision,
            decoder: FolderScanner.rawExtensions.contains(ext) ? decoder : .appleDefault,
            decodedByteCount: FolderScanner.rawExtensions.contains(ext)
                ? 0
                : Self.decodedByteCount(extent.size, depth: original.properties[kCGImagePropertyDepth as String] as? Int, ext: ext)
        )
    }

    /// Four bytes a pixel, or eight above 8 bits or when the depth is unknown.
    /// JPEG and HEIC stay in the file's own color layout, which is smaller:
    /// three at 8 bits (4:4:4), four in a 10-bit HEIC (4:2:2, the most cameras write).
    static func decodedByteCount(_ size: CGSize, depth: Int?, ext: String) -> Int {
        let bytes: Int
        switch (ext, depth) {
        case ("jpg", let depth?), ("jpeg", let depth?): bytes = depth <= 8 ? 3 : 8
        case ("heic", let depth?), ("heif", let depth?), ("hif", let depth?): bytes = depth <= 8 ? 3 : 4
        case (_, let depth?): bytes = depth <= 8 ? 4 : 8
        case (_, nil): bytes = 8
        }
        return Int(size.width * size.height) * bytes
    }

    private func validatedTile(
        source: ZoomImageSource,
        coordinate: ZoomTileCoordinate,
        showsClippingWarnings: Bool,
        showsFocusPeaking: Bool
    ) -> ZoomImageTile? {
        // A cached CIImage recipe can open the URL lazily on its first render.
        // Validate each new tile, not just the original recipe construction.
        let render = { () -> ZoomImageTile? in
            if let url = source.sourceRevision?.url, (try? CameraFolder.readable(url)) == nil { return nil }
            if let testingTile = self.testingTile { return testingTile(source, coordinate) }
            return self.renderTile(source: source, coordinate: coordinate,
                                   showsClippingWarnings: showsClippingWarnings,
                                   showsFocusPeaking: showsFocusPeaking)
        }
        if let revision = source.sourceRevision { return revision.read(render) }
        return render()
    }

    private func renderTile(
        source: ZoomImageSource,
        coordinate: ZoomTileCoordinate,
        showsClippingWarnings: Bool,
        showsFocusPeaking: Bool
    ) -> ZoomImageTile? {
        guard let topLeftRect = coordinate.pixelRect(
            sourceSize: source.pixelSize
        ) else { return nil }
        // Core Image uses a lower-left origin; the document view and retained
        // viewport use a photographer-friendly upper-left origin.
        let coreImageRect = CGRect(
            x: topLeftRect.minX,
            y: source.pixelSize.height - topLeftRect.maxY,
            width: topLeftRect.width,
            height: topLeftRect.height
        )
        // Peaking reads beyond the tile, so its filters see the neighbouring
        // pixels and tiles meet without seams. Without clipping the strokes
        // render in the same pass as the photo.
        if showsClippingWarnings, showsFocusPeaking {
            return clippingAndPeakingTile(source: source, rect: coreImageRect, topLeftRect: topLeftRect,
                                          coordinate: coordinate)
        }
        let photo = showsFocusPeaking
            ? FocusPeakingProcessor.overlay(for: source.image, linearLight: true).composited(over: source.image)
            : source.image
        guard let rendered = render(photo, from: coreImageRect, decoder: source.decoder) else { return nil }
        var image = rendered
        if showsClippingWarnings {
            guard let warned =
                    ClippingWarningProcessor.overlay(on: rendered)
            else { return nil }
            image = warned
        }
        return ZoomImageTile(
            coordinate: coordinate,
            pixelRect: topLeftRect,
            image: image
        )
    }

    /// Peaking reaches this far beyond a tile: noise blur, Sobel, the
    /// coherence blur and the keyline, with room to spare.
    static let peakingTileMargin: CGFloat = 32

    /// With both overlays on, the source (often a RAW recipe) is rendered
    /// once, with a margin, in linear half floats. The clipping tint comes
    /// from its tile area; strokes are measured on it, never on the tint,
    /// and drawn over the tint.
    private func clippingAndPeakingTile(
        source: ZoomImageSource,
        rect: CGRect,
        topLeftRect: CGRect,
        coordinate: ZoomTileCoordinate
    ) -> ZoomImageTile? {
        let padded = rect.insetBy(dx: -Self.peakingTileMargin, dy: -Self.peakingTileMargin)
            .intersection(CGRect(origin: .zero, size: source.pixelSize))
        guard let pixels = render(source.image, from: padded, decoder: source.decoder,
                                  format: .RGBAf, colorSpace: linearColorSpace) else { return nil }
        let photo = CIImage(cgImage: pixels)
            .transformed(by: CGAffineTransform(translationX: padded.minX, y: padded.minY))
        guard let rendered = render(photo, from: rect, decoder: source.decoder),
              let warned = ClippingWarningProcessor.overlay(on: rendered) else { return nil }
        let tinted = CIImage(cgImage: warned)
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        guard let combined = render(FocusPeakingProcessor.overlay(for: photo, linearLight: true).composited(over: tinted),
                                    from: rect, decoder: source.decoder) else { return nil }
        return ZoomImageTile(coordinate: coordinate, pixelRect: topLeftRect, image: combined)
    }

    private func render(_ image: CIImage, from rect: CGRect, decoder: AppleRawDecoder,
                        format: CIFormat = .RGBA8, colorSpace: CGColorSpace? = nil) -> CGImage? {
        let colorSpace = colorSpace ?? outputColorSpace
        return context.createCGImage(image, from: rect, format: format, colorSpace: colorSpace)
            ?? (decoder == .appleDefault
                ? softwareContext.createCGImage(image, from: rect, format: format, colorSpace: colorSpace)
                : nil)
    }

    private func finishSource(
        key: String,
        operation: BlockOperation,
        source: ZoomImageSource?
    ) {
        lock.lock()
        guard let pending = sourceInFlight[key], pending.operation === operation else {
            lock.unlock()
            return
        }
        sourceInFlight.removeValue(forKey: key)
        let source = source?.retainingSourceAccess(pending.readAccess.sourceAccess)
        if let source, !operation.isCancelled, pending.releasedSources == releasedSources {
            sourceCache[key] = source
            if !pending.isPrefetch || !sourceCacheOrder.contains(key) { touchSource(key) }
            while sourceCache.count > Self.sourceCacheLimit
                || sourceCache.count == Self.sourceCacheLimit
                    && sourceCache.values.reduce(0, { $0 + $1.decodedByteCount }) > Self.fifthDecodedByteLimit,
                let first = sourceCacheOrder.firstIndex(where: { sourceCache[$0] != nil }) {
                let evicted = sourceCacheOrder.remove(at: first)
                lastEvicted = (evicted, sourceCache.removeValue(forKey: evicted)?.decodedByteCount ?? 0)
            }
        }
        let waiters = Array(pending.waiters.values)
        lock.unlock()
        for waiter in waiters {
            waiter.resume(returning: source)
        }
    }

    private func finishTile(
        key: TileKey,
        operation: BlockOperation,
        tile: ZoomImageTile?
    ) {
        lock.lock()
        guard let pending = tileInFlight[key], pending.operation === operation else {
            lock.unlock()
            return
        }
        tileInFlight.removeValue(forKey: key)
        if let tile, !operation.isCancelled {
            tileAccessCounter &+= 1
            let cost = tile.image.bytesPerRow * tile.image.height
            tileCache[key] = TileCacheEntry(
                tile: tile,
                cost: cost,
                lastAccess: tileAccessCounter
            )
            tileCacheCost += cost
            evictTilesIfNeeded()
        }
        let waiters = pending.waiters
        lock.unlock()
        for waiter in waiters {
            waiter.resume(returning: tile)
        }
    }

    private static let sourceCacheLimit = 5
    /// Every recipe but a RAW one can hold a decoded photo. Four are always
    /// kept, whatever their size; a fifth only while all of them fit in this.
    /// Counted by `decodedByteCount`: 0.9 GB for five 61 MP JPEGs, 0.8 GB for
    /// five 40 MP 10-bit HEICs or 8-bit JPEG XL photos, 1.5 GB for five 102 MP JPEGs.
    static let fifthDecodedByteLimit = 1_000_000_000

    private func touchSource(_ key: String) {
        sourceCacheOrder.removeAll { $0 == key }
        sourceCacheOrder.append(key)
    }

    private func evictTilesIfNeeded() {
        while tileCacheCost > Self.tileCacheCostLimit,
              let oldest = tileCache.min(by: {
                  $0.value.lastAccess < $1.value.lastAccess
              }) {
            tileCacheCost -= oldest.value.cost
            tileCache.removeValue(forKey: oldest.key)
        }
    }

    private func cancelTileRequests(
        matching shouldCancel: (TileKey) -> Bool
    ) {
        lock.lock()
        let keys = tileInFlight.keys.filter(shouldCancel)
        let cancelled = keys.compactMap { key -> PendingTile? in
            let pending = tileInFlight.removeValue(forKey: key)
            pending?.operation.cancel()
            return pending
        }
        lock.unlock()
        for pending in cancelled {
            for waiter in pending.waiters {
                waiter.resume(returning: nil)
            }
        }
    }

    private func withStateLock<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
