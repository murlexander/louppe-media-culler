import Observation
import Photos
import UIKit

/// PHAssets by identifier.
enum PhotoAssets {
    static func fetch(_ ids: [String]) -> [String: PHAsset] {
        var result: [String: PHAsset] = [:]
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
    fileprivate(set) var count: [String: Int] = [:]
}

/// Pictures from Photos. Nothing here may use the network: an original that is only in iCloud
/// shows its smaller local copy.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    enum Size: Hashable {
        /// A grid tile, by its side in pixels.
        case tile(Int)
        /// Large enough to fill a phone, small enough to flip through twenty of them.
        case preview
        case original
    }

    private var assets: [String: PHAsset] = [:]
    private let tiles = NSCache<NSString, UIImage>()
    private let previews = NSCache<NSString, UIImage>()
    private let manager = PHCachingImageManager()

    init() {
        tiles.totalCostLimit = 120 << 20
        previews.totalCostLimit = 200 << 20
    }

    /// Looks up assets once for a whole trip, away from the main thread.
    func prepare(_ ids: [String]) async {
        let missing = ids.filter { assets[$0] == nil }
        guard !missing.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) { PhotoAssets.fetch(missing) }.value
        assets.merge(found) { $1 }
    }

    /// Drops pictures of photos that were edited or deleted in Photos since they were loaded.
    func refresh() async {
        let old = assets
        let now = await Task.detached(priority: .userInitiated) { PhotoAssets.fetch(Array(old.keys)) }.value
        for (id, asset) in old where now[id]?.modificationDate != asset.modificationDate {
            assets[id] = now[id]
            tiles.removeObject(forKey: id as NSString)
            previews.removeObject(forKey: id as NSString)
            PhotoEdits.shared.count[id, default: 0] += 1
        }
    }

    func asset(_ id: String) -> PHAsset? {
        if let asset = assets[id] { return asset }
        assets[id] = PhotoAssets.fetch([id])[id]
        return assets[id]
    }

    /// The best picture at hand, for showing something at once.
    func ready(_ id: String) -> UIImage? {
        previews.object(forKey: id as NSString) ?? tiles.object(forKey: id as NSString)
    }

    func readyTile(_ id: String) -> UIImage? { tiles.object(forKey: id as NSString) }

    /// Calls back on the main thread, first with a rough copy if one is quicker.
    @discardableResult
    func load(_ id: String, _ size: Size, then show: @escaping @MainActor (UIImage) -> Void) -> PHImageRequestID? {
        guard let asset = asset(id) else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        var pixels = CGSize(width: 1400, height: 1400)
        var mode = PHImageContentMode.aspectFit
        switch size {
        case .tile(let side): pixels = CGSize(width: side, height: side); mode = .aspectFill
        case .preview:
            if let ready = previews.object(forKey: id as NSString) { show(ready); return nil }
        case .original: pixels = PHImageManagerMaximumSize; options.deliveryMode = .highQualityFormat
        }
        func keep(_ image: UIImage) {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
            switch size {
            case .tile: tiles.setObject(image, forKey: id as NSString, cost: cost)
            case .preview: previews.setObject(image, forKey: id as NSString, cost: cost)
            case .original: break
            }
        }
        var best: UIImage?
        return manager.requestImage(for: asset, targetSize: pixels, contentMode: mode, options: options) { image, info in
            let isRough = info?[PHImageResultIsDegradedKey] as? Bool ?? false
            MainActor.assumeIsolated {
                // The asset has been edited meanwhile, and a newer request is on its way.
                guard self.assets[id]?.modificationDate == asset.modificationDate else { return }
                if let image { best = image; show(image) }
                // The rest is in iCloud, so the rough copy is the best there is.
                if !isRough, let best { keep(best) }
            }
        }
    }

    func cancel(_ request: PHImageRequestID?) {
        if let request { manager.cancelImageRequest(request) }
    }

    private func tileOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        return options
    }

    func startCaching(_ ids: [String], side: Int) {
        manager.startCachingImages(for: ids.compactMap { assets[$0] }, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: tileOptions())
    }

    func stopCaching(_ ids: [String], side: Int) {
        manager.stopCachingImages(for: ids.compactMap { assets[$0] }, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: tileOptions())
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

    /// Answers at once when it knows.
    func check(_ id: String, then answer: @escaping (Bool) -> Void = { _ in }) {
        if known.contains(id) { return answer(away.contains(id)) }
        waiting[id, default: []].append(answer)
        if waiting[id]!.count == 1 { line.append(id); next() }
    }

    /// Photos may have been downloaded or sent off since.
    func forget() { known = [] }

    private func next() {
        // The tile asked for last is the one in view.
        while running < 4, let id = line.popLast() {
            running += 1
            Task {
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
        guard let shown = resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }) else { return false }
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
