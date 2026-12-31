import Observation
import Photos
import UIKit

/// PHAssets by identifier. Shots on a card have none.
enum PhotoAssets {
    static func fetch(_ ids: [String]) -> [String: PHAsset] {
        var result: [String: PHAsset] = [:]
        let ids = ids.filter { !CardPhoto.isOnCard($0) }
        guard !ids.isEmpty else { return [:] }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options).enumerateObjects { asset, _, _ in
            result[asset.localIdentifier] = asset
        }
        return result
    }
}

/// Counts the edits seen for a photo, so that views showing it load it again.
@MainActor @Observable final class PhotoEdits {
    static let shared = PhotoEdits()
    private(set) var count: [String: Int] = [:]

    func changed(_ id: String) { count[id, default: 0] += 1 }
}

/// Pictures by photo identifier, from Photos or from a card. Nothing here may use the network: an
/// original that is only in iCloud shows its smaller local copy.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    enum Size: Hashable {
        /// A grid tile, by its side in pixels.
        case tile(Int)
        /// Large enough to fill a phone, small enough to flip through twenty of them.
        case preview
    }

    /// Photos keeps a small copy of every photo with this shorter side. A tile that asks for a little more is made
    /// from the large copy, at fifteen times the work (measured in the simulator of iOS 27.3).
    nonisolated static let quickSide = 360

    /// The side to ask for while tiles only pass by: the small copy, where it is almost as large as the tile.
    nonisolated static func passing(_ side: Int) -> Int { side <= quickSide * 5 / 4 ? min(side, quickSide) : side }

    /// Something asked for that may still be cancelled.
    enum Request { case library(PHImageRequestID), card(Task<Void, Never>) }

    private var assets: [String: PHAsset] = [:]
    private let tiles = NSCache<NSString, UIImage>()
    /// The side each tile was made for. 0 stands for a rough one, such as the thumbnail the camera wrote.
    private var sides: [String: Int] = [:]
    private let previews = NSCache<NSString, UIImage>()
    private let manager = PHCachingImageManager()

    init() {
        tiles.totalCostLimit = 120 << 20
        previews.totalCostLimit = 200 << 20
    }

    /// Looks up assets once for a whole trip, away from the main thread.
    func prepare(_ ids: [String]) async {
        let missing = ids.filter { assets[$0] == nil && !CardPhoto.isOnCard($0) }
        guard !missing.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) { PhotoAssets.fetch(missing) }.value
        assets.merge(found) { $1 }
    }

    private var asked: Set<String> = []
    private var asking: Task<Void, Never>?

    /// Looks up a cover of Home. All that are drawn at the same time ask Photos one question, away from the main thread.
    func find(_ id: String) async {
        await CoverPack.shared.check()
        guard assets[id] == nil, !CardPhoto.isOnCard(id) else { return }
        asked.insert(id)
        if asking == nil {
            asking = Task {
                let ids = Array(asked)
                (asking, asked) = (nil, [])
                await prepare(ids)
            }
        }
        await asking?.value
    }

    /// The remembered covers, before anything else is asked of Photos.
    func lookFirst(_ ids: @escaping @Sendable () -> Set<String>) async -> (ids: Set<String>, found: [String: PHAsset]) {
        let answer = await Task.detached(priority: .userInitiated) {
            let ids = ids()
            return (ids: ids, found: PhotoAssets.fetch(Array(ids)))
        }.value
        assets.merge(answer.found) { _, new in new }
        return answer
    }

    /// Looks up the photos of the tiles about to be drawn in one question. Asked one by one, a grid that opens
    /// before `prepare` has ended would hold up the main thread for each of them.
    func lookUp(_ ids: [String]) {
        let missing = ids.filter { assets[$0] == nil && !CardPhoto.isOnCard($0) }
        if missing.count > 1 { assets.merge(PhotoAssets.fetch(missing)) { $1 } }
    }

    /// For a source that has just opened, and what Photos says of each photo at this moment. Those known
    /// before stay as they are: `refresh` tells by them that a photo has been edited since.
    func look(_ ids: [String]) async -> [String: PHAsset] {
        let found = await Task.detached(priority: .userInitiated) { PhotoAssets.fetch(ids) }.value
        assets.merge(found) { old, _ in old }
        return found
    }

    /// A finger is on a trip or an album. What its grid opens with is read while the tap ends: the newest photos, as
    /// many as an iPad shows.
    func expect(_ photos: [Photo]) async {
        let ids = photos.suffix(80).filter { !$0.isScreenshot }.suffix(40).map(\.id)
        await prepare(ids)
        glance(ids)
    }

    /// Drops pictures of photos that were edited or deleted in Photos since they were loaded.
    func refresh() async {
        let old = assets
        guard !old.isEmpty else { return }
        let changed = await Task.detached(priority: .userInitiated) {
            let now = PhotoAssets.fetch(Array(old.keys))
            return old.compactMap { id, asset in now[id]?.modificationDate == asset.modificationDate ? nil : (id: id, asset: now[id]) }
        }.value
        for (id, asset) in changed {
            assets[id] = asset
            forget(id)
        }
        CoverPack.shared.drop(Set(changed.lazy.filter { $0.asset == nil }.map(\.id)))
    }

    /// Lets go of every picture of a photo that no longer looks like them, the large one he may
    /// be looking at too, and tells the views that show it to read it again.
    func forget(_ id: String) {
        tiles.removeObject(forKey: id as NSString)
        previews.removeObject(forKey: id as NSString)
        sides[id] = nil
        sharp[id] = nil
        sharpFailed.remove(id)
        if let entry = sharpening.removeValue(forKey: id) { cancel(entry.request) }
        PhotoEdits.shared.changed(id)
    }

    func asset(_ id: String) -> PHAsset? {
        if CardPhoto.isOnCard(id) { return nil }
        if let asset = assets[id] { return asset }
        assets[id] = PhotoAssets.fetch([id])[id]
        return assets[id]
    }

    /// The best picture at hand, for showing something at once.
    func ready(_ id: String) -> UIImage? {
        previews.object(forKey: id as NSString) ?? tiles.object(forKey: id as NSString)
    }

    func readyTile(_ id: String) -> UIImage? { tiles.object(forKey: id as NSString) }

    /// The tile at hand if it was made for this side or a larger one.
    func wholeTile(_ id: String, atLeast side: Int) -> UIImage? { whole(id, .tile(side)) }
    func isKnown(_ id: String) -> Bool { assets[id] != nil }

    /// Whether the picture that fills a phone is at hand, so that the viewer need not read it ahead.
    func hasPreview(_ id: String) -> Bool { previews.object(forKey: id as NSString) != nil }

    /// Calls back on the main thread, first with a rough copy if one is quicker. `isNear` is for
    /// shots beside the one in view: a card gives out one at a time, and that one goes first.
    /// `finished` hears when nothing more will come, whether a picture came or not.
    @discardableResult
    func load(_ id: String, _ size: Size, isNear: Bool = false, then show: @escaping @MainActor (UIImage) -> Void, finished: (@MainActor () -> Void)? = nil) -> Request? {
        if CardPhoto.isOnCard(id) { return loadFromCard(id, size, isNear ? .near : .inView, then: show, finished: finished).map(Request.card) }
        guard let asset = asset(id) else { finished?(); return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        if let ready = whole(id, size) { show(ready); finished?(); return nil }
        let (pixels, mode) = Self.target(size)
        var best: UIImage?
        return .library(manager.requestImage(for: asset, targetSize: pixels, contentMode: mode, options: options) { image, info in
            let isRough = info?[PHImageResultIsDegradedKey] as? Bool ?? false
            MainActor.assumeIsolated {
                // The asset has been edited meanwhile, and a newer request is on its way.
                guard self.assets[id]?.modificationDate == asset.modificationDate else { finished?(); return }
                // A rough copy never takes the place of a better picture that is there already.
                if let image, !isRough || !self.hasBetter(than: image, id, size) { best = image; show(image) }
                // The rest is in iCloud, so the rough copy is the best there is, and is asked for again.
                if !isRough, let best { if image == nil, case .tile = size { self.keep(best, of: id, .tile(0)) } else { self.keep(best, of: id, size) } }
                if !isRough || image == nil { finished?() }
            }
        })
    }

    /// The small copy that Photos keeps of every photo, for the covers of a first start. Each is read on a thread
    /// of its own, while the main one builds the screen. The sharp picture follows by `load`.
    @concurrent static func small(_ asset: PHAsset, _ size: Size) async -> UIImage? {
        let options = PHImageRequestOptions(), (pixels, mode) = target(size)
        options.isNetworkAccessAllowed = false
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        var found: UIImage?
        PHImageManager.default().requestImage(for: asset, targetSize: pixels, contentMode: mode, options: options) { image, _ in found = image }
        return await found?.byPreparingForDisplay() ?? found
    }

    nonisolated private static func target(_ size: Size) -> (CGSize, PHImageContentMode) {
        switch size {
        case .tile(let side): (CGSize(width: side, height: side), .aspectFill)
        case .preview: (CGSize(width: 1400, height: 1400), .aspectFit)
        }
    }

    /// The picture at hand, if it is as large as this size asks for.
    private func whole(_ id: String, _ size: Size) -> UIImage? {
        switch size {
        case .tile(let side): sides[id, default: 0] >= side ? readyTile(id) : nil
        case .preview: previews.object(forKey: id as NSString)
        }
    }

    private func hasBetter(than image: UIImage, _ id: String, _ size: Size) -> Bool {
        guard let ready = size == .preview ? ready(id) : readyTile(id) else { return false }
        return ready.size.width * ready.scale >= image.size.width * image.scale
    }

    private func keep(_ image: UIImage, of id: String, _ size: Size) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        switch size {
        case .tile(let side):
            tiles.setObject(image, forKey: id as NSString, cost: cost)
            sides[id] = side
        case .preview: previews.setObject(image, forKey: id as NSString, cost: cost)
        }
    }

    func cancel(_ request: Request?) {
        switch request {
        case .library(let request): manager.cancelImageRequest(request)
        case .card(let task): task.cancel()
        case nil: break
        }
    }

    // MARK: Cards

    /// The thumbnail that came with the listing.
    func roughTile(_ image: CGImage, of id: String) {
        guard tiles.object(forKey: id as NSString) == nil else { return }
        keep(UIImage(cgImage: image), of: id, .tile(0))
    }

    private func loadFromCard(_ id: String, _ size: Size, _ priority: CardQueue.Priority, then show: @escaping @MainActor (UIImage) -> Void, finished: (@MainActor () -> Void)?) -> Task<Void, Never>? {
        if let ready = whole(id, size) { show(ready); finished?(); return nil }
        // The grid may show larger tiles by now.
        if case .tile = size, let ready = readyTile(id) { show(ready) }
        return Task {
            defer { finished?() }
            // A failure shows on the tile and in the viewer, which watch `unreadable`.
            guard let image = try? await cardImage(id, size, priority), !Task.isCancelled else { return }
            keep(image, of: id, size)
            show(image)
        }
    }

    private func cardImage(_ id: String, _ size: Size, _ priority: CardQueue.Priority) async throws -> UIImage {
        switch size {
        case .preview: return UIImage(cgImage: try await CardPictures.shared.preview(id, priority))
        case .tile(let side):
            let image = UIImage(cgImage: try await CardPictures.shared.preview(id, .tile))
            // A square tile is filled by the shorter side.
            let scale = CGFloat(side) / min(image.size.width, image.size.height)
            guard scale < 1 else { return image }
            return await image.byPreparingThumbnail(ofSize: CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())) ?? image
        }
    }

    // MARK: Close up

    /// The longest side of a picture that is looked at closely: enough to judge focus at three
    /// times the size of a phone, and a quarter of the memory of a camera's whole picture.
    nonisolated static let sharpSide = 4096

    private var sharp: [String: UIImage] = [:]
    private var sharpening: [String: (number: Int, request: Request?)] = [:]
    private var sharpWaiting: [String: [@MainActor (UIImage) -> Void]] = [:]
    /// Photos that gave no large picture, such as one whose original is in iCloud. They are not asked again while he stays zoomed in.
    private var sharpFailed: Set<String> = []
    private var sharpCount = 0

    /// The photos he is looking at closely: the one in view first, then the ones beside it. Their
    /// large pictures are kept, so that flicking between them stays sharp. Every other large
    /// picture is let go, and an empty list lets go of them all.
    func keepSharp(_ ids: [String]) {
        for id in sharp.keys where !ids.contains(id) { sharp[id] = nil }
        for (id, entry) in sharpening where !ids.contains(id) {
            // Forgotten first: a request that answers while it is cancelled has not failed.
            sharpening[id] = nil
            cancel(entry.request)
        }
        for id in sharpWaiting.keys where !ids.contains(id) { sharpWaiting[id] = nil }
        if ids.isEmpty { sharpFailed = [] }
        for (index, id) in ids.enumerated() where sharp[id] == nil && sharpening[id] == nil && !sharpFailed.contains(id) {
            sharpen(id, isNear: index > 0)
        }
        #if DEBUG
        FlickClock.kept(sharpKept.count)
        #endif
    }

    /// The large pictures that are kept now, for tests.
    var sharpKept: Set<String> { Set(sharp.keys).union(sharpening.keys) }

    func sharpPicture(_ id: String) -> UIImage? { sharp[id] }

    /// Calls back once when the large picture of a photo that is kept has been read.
    func whenSharp(_ id: String, then show: @escaping @MainActor (UIImage) -> Void) {
        sharpWaiting[id, default: []].append(show)
    }

    private func sharpen(_ id: String, isNear: Bool) {
        sharpCount += 1
        let number = sharpCount
        if CardPhoto.isOnCard(id) {
            sharpening[id] = (number, .card(Task {
                var image: UIImage?, isFile = true
                do { image = try await sharpFromCard(id, isNear: isNear) } catch {
                    // A card that was pulled or gives nothing out says nothing about the file.
                    // The picture is asked for again when the card is back.
                    if case .disconnected? = error as? CardError { isFile = false }
                    if case .closed? = error as? CardError { isFile = false }
                }
                if !Task.isCancelled { took(image, of: id, number, isFile: isFile) }
            }))
            return
        }
        guard let asset = asset(id) else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        sharpening[id] = (number, nil)
        let side = CGFloat(Self.sharpSide)
        let request = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options) { image, _ in
            MainActor.assumeIsolated { self.took(image, of: id, number) }
        }
        if sharpening[id]?.number == number { sharpening[id]?.request = .library(request) }
    }

    /// `isFile` says that a picture that did not come is missing because of the file itself.
    private func took(_ image: UIImage?, of id: String, _ number: Int, isFile: Bool = true) {
        // Let go of meanwhile, or asked for again.
        guard sharpening[id]?.number == number else { return }
        sharpening[id] = nil
        guard let image else {
            guard isFile else { return }
            sharpFailed.insert(id)
            sharpWaiting[id] = nil
            return
        }
        sharp[id] = image
        for show in sharpWaiting.removeValue(forKey: id) ?? [] { show(image) }
    }

    private func sharpFromCard(_ id: String, isNear: Bool) async throws -> UIImage {
        // The picture that fills the phone goes first. It is what he sees meanwhile, and a camera
        // gives out one file at a time: the large one must not hold up the photos beside it.
        _ = try await CardPictures.shared.preview(id, isNear ? .near : .inView)
        guard let origin = CardPictures.shared.origin(id) else { throw CardError.disconnected }
        // A video has its first frame, and nothing larger.
        guard origin.shot.still != nil || origin.shot.raw != nil else { throw CardError.unreadable(origin.shot.shown.name) }
        // Like the smaller one, it is read again when it failed only because the app had left the front.
        return UIImage(cgImage: try await Foreground.shared.unpaused {
            let (key, queue) = (id + " sharp", origin.queue)
            // Three times the size of the others, and another photo may come into view meanwhile.
            return try await queue.run(key, .near) { try await PictureFile(file: origin.shot.sharpest, card: origin.card) { try await queue.giveWay(key, .near) }.picture(side: Self.sharpSide) }
        })
    }

    private func tileOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        return options
    }

    /// Large pictures of a card that are read before they scroll into view. Its tiles are not: they have
    /// the camera's thumbnail until then, and a camera gives out one picture at a time.
    private var ahead: [String: (number: Int, request: Request?)] = [:]
    private var aheadCount = 0

    private func readAhead(_ id: String) {
        guard ahead[id] == nil, !hasPreview(id) else { return }
        aheadCount += 1
        let number = aheadCount
        ahead[id] = (number, nil)
        let request = load(id, .preview, isNear: true, then: { _ in }, finished: { [weak self] in if self?.ahead[id]?.number == number { self?.ahead[id] = nil } })
        if ahead[id]?.number == number { ahead[id]?.request = request }
    }

    private var glancing: Set<String> = []

    /// Reads the small copies of photos that are still further away, so that going through them fast shows no
    /// black. On a card the thumbnails of the list do that.
    func glance(_ ids: [String], side: Int = ImageLoader.quickSide) {
        for id in ids where assets[id] != nil && ready(id) == nil && !glancing.contains(id) {
            glancing.insert(id)
            load(id, .tile(side), then: { _ in }, finished: { [weak self] in self?.glancing.remove(id) })
        }
    }

    func startCaching(_ ids: [String], _ size: Size) {
        if size == .preview { for id in ids where CardPhoto.isOnCard(id) && !CardPictures.shared.unreadable.contains(id) { readAhead(id) } }
        let (pixels, mode) = Self.target(size)
        manager.startCachingImages(for: ids.compactMap { assets[$0] }, targetSize: pixels, contentMode: mode, options: tileOptions())
    }

    func stopCaching(_ ids: [String], _ size: Size) {
        let (pixels, mode) = Self.target(size)
        manager.stopCachingImages(for: ids.compactMap { assets[$0] }, targetSize: pixels, contentMode: mode, options: tileOptions())
        for id in ids { cancel(ahead.removeValue(forKey: id)?.request) }
    }

    /// When the tiles have another size or stand elsewhere.
    func stopCaching() {
        manager.stopCachingImagesForAllAssets()
        for entry in ahead.values { cancel(entry.request) }
        ahead = [:]
    }

    /// The best copy on the device, up to what Vision needs for the lines of a receipt. A photo that
    /// is only in iCloud still has a small one.
    nonisolated static func pictureForReading(_ asset: PHAsset) async -> CGImage? {
        for side in [1200.0, 360, 120] {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            let answer = Best()
            let image: CGImage? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options) { image, info in
                    if let image = image?.cgImage { answer.image = image }
                    guard info?[PHImageResultIsDegradedKey] as? Bool != true, !answer.isDone else { return }
                    answer.isDone = true
                    continuation.resume(returning: answer.image)
                }
            }
            if let image { return image }
        }
        return nil
    }

    /// Photos calls back several times, one after another.
    private final class Best: @unchecked Sendable { var image: CGImage?; var isDone = false }
}

/// Which photos have only a small copy here, the original being in iCloud. It asks for the first
/// bytes of the file and never for a download.
@MainActor @Observable final class CloudState {
    static let shared = CloudState()
    private(set) var away: Set<String> = []
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var waiting: [String: [(Bool) -> Void]] = [:]
    @ObservationIgnored private var line: [String] = []
    @ObservationIgnored private var running = 0

    /// The most that wait for an answer: more than any screen shows. After a long scroll the tiles that are
    /// long out of sight would otherwise be looked at for minutes, and hold up the pictures of those in view.
    static let longestLine = 400

    /// Answers at once when it knows.
    func check(_ id: String, then answer: @escaping (Bool) -> Void = { _ in }) {
        if known.contains(id) { return answer(away.contains(id)) }
        waiting[id, default: []].append(answer)
        guard waiting[id]!.count == 1 else { return }
        line.append(id)
        if line.count > Self.longestLine { waiting[line.removeFirst()] = nil }
        next()
    }

    /// The tile that asked shows another photo now. Each answer reads from a file, and nobody waits for this one.
    func leave(_ id: String) {
        guard waiting[id]?.count == 1, let place = line.lastIndex(of: id) else { return }
        line.remove(at: place)
        waiting[id] = nil
    }

    /// Photos may have been downloaded or sent off since.
    func forget() { known = [] }

    private func next() {
        // The tile asked for last is the one in view.
        // Few at a time: each holds up everyone else who asks Photos something.
        while running < 2, !line.isEmpty {
            running += 1
            Task {
                await Foreground.shared.waitForUseAtRest()
                guard let id = line.popLast() else { running -= 1; return }
                let isAway = await Self.isAway(ImageLoader.shared.asset(id))
                running -= 1
                known.insert(id)
                if isAway != away.contains(id) { if isAway { away.insert(id) } else { away.remove(id) } }
                for answer in waiting.removeValue(forKey: id) ?? [] { answer(isAway) }
                next()
            }
        }
    }

    private nonisolated static func isAway(_ asset: PHAsset?) async -> Bool {
        guard let asset else { return false }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let shown = [.fullSizePhoto, .photo, .fullSizeVideo, .video].lazy.compactMap({ type in resources.first { $0.type == type } }).first else { return false }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            let request = PHAssetResourceManager.default().requestData(for: shown, options: options) { _ in
                once.answer(false)
            } completionHandler: { error in
                once.answer(error != nil)
            }
            once.stop { PHAssetResourceManager.default().cancelDataRequest(request) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isDone = false
        private var cancel: (() -> Void)?
        var continuation: CheckedContinuation<Bool, Never>?

        func answer(_ value: Bool) {
            lock.lock(); defer { lock.unlock() }
            guard !isDone else { return }
            isDone = true
            continuation?.resume(returning: value)
            cancel?()
        }

        func stop(_ cancel: @escaping () -> Void) {
            lock.lock(); defer { lock.unlock() }
            if isDone { cancel() } else { self.cancel = cancel }
        }
    }
}
