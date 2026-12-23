import CoreGraphics
import Foundation
import ImageIO
import Photos
import Vision

/// Reads pictures in the background: a feature print for stacking, and whether the picture is a
/// camera photo at all. Results are kept on disk, so a trip is read once.
actor Analyzer {
    static let shared = Analyzer(folder: URL.cachesDirectory.appending(path: "readings-2"))

    private let folder: URL
    private var months: [String: [String: PhotoReading]] = [:]
    private var changed: Set<String> = []

    init(folder: URL) { self.folder = folder }

    // MARK: Saved readings, one file a month

    func known(_ photos: [Photo]) -> [String: PhotoReading] {
        var result: [String: PhotoReading] = [:]
        for photo in photos {
            if let reading = month(of: photo)[photo.id] { result[photo.id] = reading }
        }
        return result
    }

    private static func key(_ photo: Photo) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: photo.date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    private func month(of photo: Photo) -> [String: PhotoReading] {
        let key = Self.key(photo)
        if let loaded = months[key] { return loaded }
        let saved = (try? Data(contentsOf: folder.appending(path: key))).flatMap {
            try? PropertyListDecoder().decode([String: PhotoReading].self, from: $0)
        } ?? [:]
        months[key] = saved
        return saved
    }

    private func store(_ readings: [(Photo, PhotoReading)]) {
        for (photo, reading) in readings {
            _ = month(of: photo)
            months[Self.key(photo)]![photo.id] = reading
            changed.insert(Self.key(photo))
        }
    }

    func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for key in changed {
            if let data = try? encoder.encode(months[key]) { try? data.write(to: folder.appending(path: key), options: .atomic) }
        }
        changed = []
    }

    // MARK: Reading

    /// Reads what is not known yet, a few pictures at a time, and reports in batches.
    func read(_ photos: [Photo], batch: Int = 24, report: @escaping @Sendable ([String: PhotoReading]) async -> Void) async {
        let unknown = photos.filter { month(of: $0)[$0.id] == nil }
        var start = 0
        while start < unknown.count, !Task.isCancelled {
            let slice = Array(unknown[start..<min(start + batch, unknown.count)])
            start += batch
            let assets = PhotoAssets.fetch(slice.map(\.id))
            let readings = await withTaskGroup(of: (Photo, PhotoReading)?.self) { group in
                var waiting = slice.makeIterator()
                func next() {
                    guard let photo = waiting.next() else { return }
                    let asset = assets[photo.id]
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled, let asset, let reading = await PictureReader.read(asset, photo: photo) else { return nil }
                        return (photo, reading)
                    }
                }
                for _ in 0..<3 { next() }
                var done: [(Photo, PhotoReading)] = []
                while let result = await group.next() {
                    if let result { done.append(result) }
                    next()
                }
                return done
            }
            store(readings)
            await report(Dictionary(uniqueKeysWithValues: readings.map { ($0.0.id, $0.1) }))
        }
        save()
    }
}

enum PictureReader {
    /// The simulator's feature prints are random: the same picture read twice differs as much as
    /// two scenes do. It uses a plain description instead. Both limits come from Tools/calibrate.
    #if targetEnvironment(simulator)
    static let similarity = PlainPrint.similarity
    #else
    static let similarity: Float = 0.7
    #endif

    static func read(_ asset: PHAsset, photo: Photo) async -> PhotoReading? {
        guard let image = await ImageLoader.pictureForReading(asset) else { return nil }
        let isSaved = photo.isScreenshot ? false : await hasCamera(asset) == false
        return await withCheckedContinuation { continuation in
            queue.addOperation {
                guard let print = featurePrint(of: image) else { return continuation.resume(returning: nil) }
                let kind: PhotoKind = photo.isScreenshot ? .screenshot : isSaved ? .saved : ReceiptFinder.look(at: image).isReceipt ? .receipt : .camera
                continuation.resume(returning: PhotoReading(kind: kind, print: print))
            }
        }
    }

    /// Vision blocks its thread and waits for others of the same kind. On Swift's shared threads,
    /// enough requests at once wait for each other for ever, so they get threads of their own.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    static func featurePrint(of image: CGImage) -> [Float]? {
        #if targetEnvironment(simulator)
        return PlainPrint.make(image)
        #else
        return visionPrint(of: image)
        #endif
    }

    static func visionPrint(of image: CGImage) -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let result = request.results?.first, result.elementType == .float else { return nil }
        return result.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Whether the file names the camera that took it. Nil when the original is not on the device,
    /// or the file could not be read. Only the start of the file is loaded.
    static func hasCamera(_ asset: PHAsset) async -> Bool? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let original = resources.first(where: { $0.type == .photo }) ?? resources.first else { return nil }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let head = HeadOfFile()
        return await withCheckedContinuation { continuation in
            head.continuation = continuation
            let request = PHAssetResourceManager.default().requestData(for: original, options: options) { data in
                head.append(data)
            } completionHandler: { _ in
                head.finish()
            }
            head.cancel = { PHAssetResourceManager.default().cancelDataRequest(request) }
        }
    }

    /// Collects data until the properties can be read, then stops the request.
    private final class HeadOfFile: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let source = CGImageSourceCreateIncremental(nil)
        private var done = false
        var continuation: CheckedContinuation<Bool?, Never>?
        var cancel: (@Sendable () -> Void)?

        func append(_ more: Data) {
            lock.lock()
            guard !done else { return lock.unlock() }
            data.append(more)
            let answer = properties(final: false)
            if let answer { return resume(answer) }
            lock.unlock()
        }

        func finish() {
            lock.lock()
            guard !done else { return lock.unlock() }
            resume(data.isEmpty ? nil : properties(final: true) ?? false)
        }

        private func properties(final: Bool) -> Bool? {
            CGImageSourceUpdateData(source, data as CFData, final)
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  properties[kCGImagePropertyPixelWidth] != nil else { return nil }
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            return (tiff?[kCGImagePropertyTIFFMake] as? String)?.isEmpty == false
        }

        /// Called with the lock held.
        private func resume(_ answer: Bool?) {
            done = true
            let waiting = continuation, stop = cancel
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: answer)
            stop?()
        }
    }
}
