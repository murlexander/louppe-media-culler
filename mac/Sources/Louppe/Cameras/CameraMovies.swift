import AVFoundation
import ObjectiveC
import UniformTypeIdentifiers

/// Clips play straight from the camera: the player asks for the parts it needs next.
extension CameraFolder {
    private static let scheme = "louppe-camera"
    private nonisolated(unsafe) static let key = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

    /// An asset that reads `url`, wherever it is.
    static func asset(_ url: URL) -> AVURLAsset {
        guard let folder = containing(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return AVURLAsset(url: url) }
        parts.scheme = scheme
        guard let address = parts.url else { return AVURLAsset(url: url) }
        let asset = AVURLAsset(url: address), feed = MovieFeed(folder: folder, url: url)
        asset.resourceLoader.setDelegate(feed, queue: feed.queue)
        // The loader doesn't keep its delegate.
        objc_setAssociatedObject(asset, key, feed, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    /// The photo or clip an asset from `asset(_:)` stands for.
    static func file(of asset: AVURLAsset) -> URL {
        guard asset.url.scheme == scheme else { return asset.url }
        return URL(fileURLWithPath: asset.url.path)
    }

    /// Small reads anywhere in a file.
    struct Bytes {
        let read: (Range<UInt64>) -> Data?
        let count: UInt64?

        init?(_ url: URL, isCancelled: @escaping () -> Bool = { false }) {
            if let folder = CameraFolder.containing(url) {
                count = folder.size(of: url).map(UInt64.init)
                read = { try? folder.bytes(Int64($0.lowerBound)..<Int64($0.upperBound), of: url, priority: Int(QOS_CLASS_UTILITY.rawValue), isCancelled: isCancelled) }
            } else {
                guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
                count = try? file.seekToEnd()
                read = { range in
                    guard (try? file.seek(toOffset: range.lowerBound)) != nil else { return nil }
                    return try? file.read(upToCount: range.count)
                }
            }
        }
    }
}

private final class MovieFeed: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "louppe.camera.movie", qos: .userInitiated, attributes: .concurrent)
    private let folder: CameraFolder
    private let url: URL

    init(folder: CameraFolder, url: URL) {
        self.folder = folder
        self.url = url
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard let size = folder.size(of: url) else { return false }
        if let information = request.contentInformationRequest {
            information.contentType = UTType(filenameExtension: url.pathExtension)?.identifier
            information.contentLength = size
            information.isByteRangeAccessSupported = true
        }
        guard let wanted = request.dataRequest else {
            request.finishLoading()
            return true
        }
        queue.async { [self] in
            var offset = wanted.requestedOffset
            let end = wanted.requestsAllDataToEndOfResource ? size : min(size, offset + Int64(wanted.requestedLength))
            do {
                while offset < end {
                    // The first answer is small, so a clip starts and skips at once.
                    let next = min(end, offset + (offset == wanted.requestedOffset ? 512 << 10 : 2 << 20))
                    let data = try folder.bytes(offset..<next, of: url, priority: Int(QOS_CLASS_USER_INTERACTIVE.rawValue)) { request.isCancelled }
                    if request.isCancelled { return }
                    wanted.respond(with: data)
                    offset = next
                }
                request.finishLoading()
            } catch is CancellationError {
                if !request.isCancelled { request.finishLoading(with: CancellationError()) }
            } catch { request.finishLoading(with: error) }
        }
        return true
    }
}
