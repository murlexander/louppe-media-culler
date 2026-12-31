import CoreGraphics
import Foundation
import ImageIO
import Photos
import Vision

/// Reads pictures in the background: a feature print for stacking, and whether the picture is a
/// camera photo at all. Results are kept on disk, so a trip is read once.
actor Analyzer {
    static let shared = Analyzer(folder: URL.cachesDirectory.appending(path: "readings-4"))

    /// What a look inside is for. Grouping needs the kinds too, and prints to compare.
    enum Purpose: Sendable { case kinds, grouping }

    private let folder: URL
    private var months: [String: [String: PhotoReading]] = [:]
    private var changed: Set<String> = []

    init(folder: URL) { self.folder = folder }

    // MARK: Saved readings, one file a month

    /// Includes readings of an earlier version of a photo, which serve until it has been read again.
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

    /// How many are still to be read.
    func open(_ photos: [Photo], for purpose: Purpose = .grouping) -> Int { photos.count { isOpen($0, for: purpose) } }

    /// Unread, edited since, or read from a small copy: the full one may have arrived.
    private func isOpen(_ photo: Photo, for purpose: Purpose) -> Bool {
        guard let reading = month(of: photo)[photo.id] else { return true }
        if purpose == .grouping, reading.isKindOnly == true { return true }
        return reading.modified != photo.modified || reading.side < min(PhotoReading.fullSide, max(photo.width, photo.height))
    }

    /// How many pictures are read between two saves.
    static let savedAfter = 240

    /// Reads what is not known yet, a few pictures at a time, and reports in batches. Every photo
    /// gets a reading, an empty one if there is no picture of it on the device at all.
    func read(_ photos: [Photo], for purpose: Purpose = .grouping, batch: Int = 24, report: @escaping @Sendable ([String: PhotoReading]) async -> Void) async {
        let unknown = photos.filter { isOpen($0, for: purpose) }
        var start = 0, unsaved = 0
        while start < unknown.count, !Task.isCancelled {
            let slice = Array(unknown[start..<min(start + batch, unknown.count)])
            start += batch
            await Foreground.shared.waitForUseAtRest()
            let assets = PhotoAssets.fetch(slice.map(\.id))
            let readings = await withTaskGroup(of: (Photo, PhotoReading)?.self) { group in
                var waiting = slice.makeIterator()
                func next() {
                    guard let photo = waiting.next() else { return }
                    let asset = assets[photo.id], old = month(of: photo)[photo.id]
                    group.addTask(priority: .utility) {
                        await Foreground.shared.waitForUseAtRest()
                        guard !Task.isCancelled else { return nil }
                        if CardPhoto.isOnCard(photo.id) { return await PictureReader.read(onCard: photo).map { (photo, $0) } }
                        guard let asset else { return nil }
                        let reading = await PictureReader.read(asset, photo: photo, for: purpose, old: old)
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
            // iOS may end the app while it waits, and thousands of pictures would be read again.
            unsaved += readings.count
            if unsaved >= Self.savedAfter { save(); unsaved = 0 }
            await report(Dictionary(uniqueKeysWithValues: readings.map { ($0.0.id, $0.1) }))
        }
        save()
    }
}

enum PictureReader {
    /// The simulator's feature prints are random: the same picture read twice differs as much as
    /// two scenes do. It uses a plain description instead. The limits come from Tools/calibrate.
    #if targetEnvironment(simulator)
    static let similarity = PlainPrint.similarity
    #else
    static let similarity: Float = 1.02
    #endif
    static let framing: Float = 1.5

    static func read(_ asset: PHAsset, photo: Photo, for purpose: Analyzer.Purpose = .grouping, old: PhotoReading? = nil) async -> PhotoReading {
        // Videos stand alone, and Photos says which are recordings of the screen.
        if photo.isVideo { return PhotoReading(kind: photo.isScreenshot ? .recording : .camera, print: [], side: PhotoReading.fullSide, modified: photo.modified) }
        // Photos says so itself, so without grouping there is nothing to look for inside.
        if purpose == .kinds, photo.isScreenshot { return PhotoReading(kind: .screenshot, print: [], side: PhotoReading.fullSide, modified: photo.modified, isKindOnly: true) }
        let image = await ImageLoader.pictureForReading(asset)
        let side = image.map { max($0.width, $0.height) } ?? 0
        // Known from the same copy, though the prints may be missing.
        let known = old.flatMap { $0.modified == photo.modified && $0.side >= side ? $0 : nil }
        if let known, purpose == .kinds || known.isKindOnly != true { return known }
        guard let image else { return PhotoReading(kind: photo.isScreenshot ? .screenshot : .camera, print: [], side: 0, modified: photo.modified) }
        let isSmall = side < PhotoReading.fullSide
        let isSaved = known != nil || photo.isScreenshot || photo.coordinate != nil ? false : await FileFacts.read(asset)?.isFromTheWeb == true
        return await withCheckedContinuation { continuation in
            queue.addOperation {
                // A small copy is enough to group a photo, not to read text in it.
                let kind: PhotoKind = known?.kind ?? (photo.isScreenshot ? .screenshot : isSaved ? .saved : !isSmall && ReceiptFinder.isReceipt(image) ? .receipt : .camera)
                if purpose == .kinds { return continuation.resume(returning: PhotoReading(kind: kind, print: [], side: side, modified: photo.modified, isKindOnly: true)) }
                continuation.resume(returning: PhotoReading(kind: kind, print: featurePrint(of: image) ?? [], layout: layout(of: image), side: side, modified: photo.modified))
            }
        }
    }

    /// Everything on a card came from a camera, so nothing there is looked at for being a receipt or
    /// a saved picture. Nil when the card cannot be read now, and it is tried again next time.
    static func read(onCard photo: Photo) async -> PhotoReading? {
        // Videos stand alone.
        if photo.isVideo { return PhotoReading(kind: .camera, print: [], side: PhotoReading.fullSide, modified: photo.modified) }
        guard let image = try? await CardPictures.shared.preview(photo.id, .ahead) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.addOperation {
                continuation.resume(returning: PhotoReading(kind: .camera, print: featurePrint(of: image) ?? [], layout: layout(of: image),
                                                            side: max(image.width, image.height), modified: photo.modified))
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

    /// The simulator's print already is the layout.
    private static func layout(of image: CGImage) -> [Float] {
        #if targetEnvironment(simulator)
        return []
        #else
        return PlainPrint.make(image) ?? []
        #endif
    }

    static func visionPrint(of image: CGImage) -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let result = request.results?.first, result.elementType == .float else { return nil }
        return result.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// What a file says about where it came from.
struct FileFacts: Equatable, Sendable {
    var camera: String?
    var hasDate = false
    var type: String?
    var side = 0

    /// Only pictures that are surely no photo of his: small ones in a format no camera writes, with
    /// neither a camera nor a date inside. Film scans, exports and photos sent in a message often
    /// name no camera either, and stay in the grid.
    var isFromTheWeb: Bool {
        camera == nil && !hasDate && side > 0 && side < 2000 && ["public.png", "com.compuserve.gif", "org.webmproject.webp"].contains(type)
    }

    init(camera: String? = nil, hasDate: Bool = false, type: String?, side: Int) {
        (self.camera, self.hasDate, self.type, self.side) = (camera, hasDate, type, side)
    }

    fileprivate init?(_ source: CGImageSource) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any], exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        camera = (tiff?[kCGImagePropertyTIFFMake] as? String).flatMap { $0.isEmpty ? nil : $0 }
        hasDate = exif?[kCGImagePropertyExifDateTimeOriginal] != nil
        type = CGImageSourceGetType(source) as String?
        side = max(width, height)
    }

    /// Nil when the original is not on the device, or the file could not be read. Only the start of
    /// the file is loaded.
    static func read(_ asset: PHAsset) async -> FileFacts? {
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
        var continuation: CheckedContinuation<FileFacts?, Never>?
        var cancel: (@Sendable () -> Void)?

        func append(_ more: Data) {
            lock.lock()
            guard !done else { return lock.unlock() }
            data.append(more)
            CGImageSourceUpdateData(source, data as CFData, false)
            if let facts = FileFacts(source) { return resume(facts) }
            lock.unlock()
        }

        func finish() {
            lock.lock()
            guard !done else { return lock.unlock() }
            CGImageSourceUpdateData(source, data as CFData, true)
            resume(FileFacts(source))
        }

        /// Called with the lock held.
        private func resume(_ answer: FileFacts?) {
            done = true
            let waiting = continuation, stop = cancel
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: answer)
            stop?()
        }
    }
}
