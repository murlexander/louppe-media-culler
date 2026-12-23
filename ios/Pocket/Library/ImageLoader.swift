import Photos
import UIKit

/// PHAssets by identifier.
enum PhotoAssets {
    static func fetch(_ ids: [String]) -> [String: PHAsset] {
        var result: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            result[asset.localIdentifier] = asset
        }
        return result
    }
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

    func asset(_ id: String) -> PHAsset? {
        if let asset = assets[id] { return asset }
        assets[id] = PhotoAssets.fetch([id])[id]
        return assets[id]
    }

    /// After the library changed, cached pictures may be out of date.
    func forget() {
        assets = [:]
        tiles.removeAllObjects()
        previews.removeAllObjects()
    }

    /// The best picture at hand, for showing something at once.
    func ready(_ id: String) -> UIImage? {
        previews.object(forKey: id as NSString) ?? tiles.object(forKey: id as NSString)
    }

    func readyTile(_ id: String) -> UIImage? { tiles.object(forKey: id as NSString) }

    /// Calls back on the main thread, first with a rough copy if one is quicker. `missing` runs
    /// when the original is only in iCloud.
    @discardableResult
    func load(_ id: String, _ size: Size, missing: (@MainActor () -> Void)? = nil,
              then show: @escaping @MainActor (UIImage) -> Void) -> PHImageRequestID? {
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
        return manager.requestImage(for: asset, targetSize: pixels, contentMode: mode, options: options) { image, info in
            guard let image else {
                if info?[PHImageResultIsInCloudKey] as? Bool == true { MainActor.assumeIsolated { missing?() } }
                return
            }
            let rough = info?[PHImageResultIsDegradedKey] as? Bool ?? false
            MainActor.assumeIsolated {
                let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
                if !rough {
                    switch size {
                    case .tile: self.tiles.setObject(image, forKey: id as NSString, cost: cost)
                    case .preview: self.previews.setObject(image, forKey: id as NSString, cost: cost)
                    case .original: break
                    }
                }
                show(image)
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

    /// A copy for Vision: large enough to make out the lines of a receipt.
    nonisolated static func pictureForReading(_ asset: PHAsset) async -> CGImage? {
        for mode in [PHImageRequestOptionsDeliveryMode.highQualityFormat, .fastFormat] {
            let options = PHImageRequestOptions()
            options.deliveryMode = mode
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            let image: CGImage? = await withCheckedContinuation { continuation in
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1200, height: 1200), contentMode: .aspectFit, options: options) { image, _ in
                    continuation.resume(returning: image?.cgImage)
                }
            }
            if let image { return image }
        }
        return nil
    }
}
