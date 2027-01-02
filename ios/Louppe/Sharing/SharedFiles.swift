import Foundation
import Photos
import UniformTypeIdentifiers

/// A photo or video that goes out.
enum ShareItem: Sendable {
    /// By its name in Photos.
    case library(String)
    case card(CardFile, any Card, CardQueue)
    /// Its card is not connected, and it was never imported.
    case gone
}

/// The files for the share sheet, made one after another in one folder and in the order of the photos.
/// What is missing is counted, so that the app can say so before anything goes out.
struct SharedFiles: Equatable, Sendable {
    /// Whether Photos may download an original that is only in iCloud. It holds for the photos of one tap on
    /// Share and for nothing else in the app.
    static let mayDownload = true

    var total: Int
    var files: [URL] = []
    /// Originals that are only in iCloud and did not come from there.
    var inCloud = 0
    var unreadable = 0
    /// Not tried any more, because the card went or the disk is full.
    var left = 0
    var end = Importer.End.done

    var isWhole: Bool { files.count == total }
}

/// Makes the files. Tests put other photos and another disk in place of the real ones.
@MainActor struct ShareMaker {
    var photos: any PhotoOriginals = LibraryOriginals()
    var freeSpace: @Sendable () -> Int64 = { Importer.freeSpace }

    /// Throws only when it was cancelled. `moved` hears how many are done, with the part of the one underway.
    func make(_ items: [ShareItem], in folder: URL, moved: @escaping @MainActor (Double) -> Void) async throws -> SharedFiles {
        var made = SharedFiles(total: items.count), names: Set<String> = []
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            // The card is gone. Photos in the library can still be had.
            if case .card = item, made.end != .done { made.left += 1; continue }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                made.files.append(try await copy(item, to: folder, &names) { part in Task { @MainActor in moved(Double(index) + min(1, part)) } })
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                CardLog.shared.write("sharing ended for one: \(CardLog.describe(error))")
                if Self.isInCloud(error) { made.inCloud += 1; continue }
                var end = Importer.end(for: error)
                // A pulled cable can look like a broken file for a moment, until iOS says so.
                if end == nil, case .card(_, let card, _) = item, await Importer.isGone(card) { end = .disconnected }
                guard let end else { made.unreadable += 1; continue }
                made.end = end
                made.left += 1
                if end == .full { made.left += items.count - index - 1; break }
            }
            moved(Double(index + 1))
        }
        return made
    }

    private func copy(_ item: ShareItem, to folder: URL, _ names: inout Set<String>, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        switch item {
        case .gone: throw CardError.disconnected
        case .library(let id):
            // On the way out of the app nothing may hold Photos up.
            await Foreground.shared.waitForUse()
            guard let original = await photos.original(id), let file = original.shown else { throw CardError.unreadable("A photo") }
            let place = folder.appending(path: Self.free(original.name(of: file), names))
            try await whole(at: place, size: file.size ?? 0) {
                // A download that broke off because the app left the front starts again when it is back.
                try await Foreground.shared.unpaused {
                    try? FileManager.default.removeItem(at: place)
                    try await photos.copy(file, to: place, freeSpace: freeSpace, progress: progress)
                }
            }
            names.insert(place.lastPathComponent.lowercased())
            return place
        case .card(let file, let card, let queue):
            let place = folder.appending(path: Self.free(file.name, names))
            try await whole(at: place, size: file.size) {
                try await Foreground.shared.unpaused {
                    // What an attempt left that was cut off in the background.
                    try? FileManager.default.removeItem(at: place)
                    try await queue.run("share " + file.path, .importing) { try await card.copy(file, to: place) { progress(Double($0) / Double(file.size)) } }
                }
                // A pulled card can end a file early without any error.
                let size = try FileManager.default.attributesOfItem(atPath: place.path)[.size] as? Int64
                guard let size, file.isWhole(size) else { throw CardError.incomplete(file.name) }
            }
            names.insert(place.lastPathComponent.lowercased())
            return place
        }
    }

    /// A file that did not come whole does not stay.
    private func whole(at place: URL, size: Int64, _ work: () async throws -> Void) async throws {
        guard freeSpace() > size + Importer.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
        do { try await work() } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    /// Two cameras may both have an IMG_0001.JPG.
    static func free(_ name: String, _ taken: Set<String>) -> String {
        let name = name.replacingOccurrences(of: "/", with: "-")
        guard taken.contains(name.lowercased()) else { return name }
        let type = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        return (2...).lazy.map { "\(base) \($0)" + (type.isEmpty ? "" : "." + type) }.first { !taken.contains($0.lowercased()) }!
    }

    nonisolated static func isInCloud(_ error: any Error) -> Bool {
        switch (error as? PHPhotosError)?.code {
        case .networkAccessRequired, .networkError: true
        default: (error as NSError).domain == "CloudPhotoLibraryErrorDomain"
        }
    }
}

/// The files Photos has of one photo or video.
struct PhotoOriginal: Sendable {
    struct File: Sendable {
        var kind: PHAssetResourceType
        var name: String
        var type: UTType
        var size: Int64?
        nonisolated(unsafe) var resource: PHAssetResource?
    }

    var isVideo = false
    var isEdited = false
    /// Slow motion counts as an edit, though no file is made of it.
    var isSlowMotion = false
    var files: [File]

    private func first(_ kind: PHAssetResourceType) -> File? { files.first { $0.kind == kind } }

    /// The file that looks as Photos shows it. An edit whose picture is not there is not replaced by the
    /// photo as it was before. Of a RAW with a JPEG or HEIF, it is the latter, whichever Photos calls the photo.
    var shown: File? {
        if let edited = first(isVideo ? .fullSizeVideo : .fullSizePhoto) { return edited }
        guard !isEdited || isSlowMotion else { return nil }
        if isVideo { return first(.video) }
        let both = [first(.photo), first(.alternatePhoto)].compactMap(\.self)
        return both.first { !$0.type.conforms(to: .rawImage) } ?? both.first
    }

    /// Photos calls every edited picture FullSizeRender, so it goes out under the name of the photo.
    func name(of file: File) -> String {
        let own = (first(isVideo ? .video : .photo) ?? file).name
        let type = (file.name as NSString).pathExtension
        let base = (own as NSString).deletingPathExtension
        return (base.isEmpty ? "Photo" : base) + "." + (type.isEmpty ? file.type.preferredFilenameExtension ?? "" : type)
    }
}

/// What sharing asks of Photos.
protocol PhotoOriginals: Sendable {
    /// Nil when the library no longer has it.
    func original(_ id: String) async -> PhotoOriginal?
    func copy(_ file: PhotoOriginal.File, to place: URL, freeSpace: @escaping @Sendable () -> Int64, progress: @escaping @Sendable (Double) -> Void) async throws
}

struct LibraryOriginals: PhotoOriginals {
    @concurrent func original(_ id: String) async -> PhotoOriginal? {
        guard let asset = PhotoAssets.fetch([id])[id] else { return nil }
        return PhotoOriginal(isVideo: asset.mediaType == .video, isEdited: asset.hasAdjustments, isSlowMotion: asset.mediaSubtypes.contains(.videoHighFrameRate), files: PHAssetResource.assetResources(for: asset).map { resource in
            var size: Int64?
            if #available(iOS 27, *) { size = resource.dataSize.map(Int64.init) }
            return .init(kind: resource.type, name: resource.originalFilename, type: resource.contentType, size: size, resource: resource)
        })
    }

    /// What is on the device is taken from there. Only what is not may be downloaded.
    @concurrent func copy(_ file: PhotoOriginal.File, to place: URL, freeSpace: @escaping @Sendable () -> Int64, progress: @escaping @Sendable (Double) -> Void) async throws {
        do { return try await copy(file, to: place, isDownload: false, freeSpace: freeSpace, progress: progress) } catch {
            if error is CancellationError || Importer.end(for: error) != nil || !SharedFiles.mayDownload { throw error }
            try? FileManager.default.removeItem(at: place)
            do { try await copy(file, to: place, isDownload: true, freeSpace: freeSpace, progress: progress) } catch let second {
                // The first answer says where the original is, and the second may only say that something failed.
                throw ShareMaker.isInCloud(error) && Importer.end(for: second) == nil ? error : second
            }
        }
    }

    /// In portions as Photos gives them out, so that no file is ever whole in memory and Cancel works at once.
    @concurrent private func copy(_ file: PhotoOriginal.File, to place: URL, isDownload: Bool, freeSpace: @escaping @Sendable () -> Int64, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let resource = file.resource else { throw CardError.unreadable(file.name) }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        if isDownload {
            options.isNetworkAccessAllowed = SharedFiles.mayDownload
        }
        // Of a download, which takes longer than the copy after it.
        options.progressHandler = { progress($0) }
        let sink = try Sink(place, freeSpace: freeSpace) { bytes in if let size = file.size, size > 0 { progress(Double(bytes) / Double(size)) } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sink.wait(continuation)
                let request = PHAssetResourceManager.default().requestData(for: resource, options: options) { sink.write($0) } completionHandler: { sink.end($0) }
                sink.started { PHAssetResourceManager.default().cancelDataRequest(request) }
            }
        } onCancel: { sink.end(CancellationError()) }
        guard sink.bytes > 0 else { throw CardError.incomplete(file.name) }
    }

    /// Takes the portions in, on whatever thread they come, until the file ends or something fails.
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock(), handle: Int32, freeSpace: () -> Int64, moved: (Int64) -> Void
        private var continuation: CheckedContinuation<Void, any Error>?
        private var cancel: (() -> Void)?
        private var result: Result<Void, any Error>?
        private var total: Int64 = 0, checked: Int64 = 0
        var bytes: Int64 { lock.withLock { total } }

        init(_ place: URL, freeSpace: @escaping () -> Int64, moved: @escaping (Int64) -> Void) throws {
            handle = Darwin.open(place.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            (self.freeSpace, self.moved) = (freeSpace, moved)
            guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        func wait(_ continuation: CheckedContinuation<Void, any Error>) {
            let result = lock.withLock { () -> Result<Void, any Error>? in
                if self.result == nil { self.continuation = continuation }
                return self.result
            }
            if let result { continuation.resume(with: result) }
        }

        func started(_ cancel: @escaping () -> Void) {
            let isOver = lock.withLock { () -> Bool in
                if result == nil { self.cancel = cancel }
                return result != nil
            }
            if isOver { cancel() }
        }

        func write(_ data: Data) {
            var problem: (any Error)?
            lock.withLock {
                guard result == nil else { return }
                data.withUnsafeBytes { buffer in
                    var done = 0
                    while done < buffer.count {
                        let wrote = Darwin.write(handle, buffer.baseAddress! + done, buffer.count - done)
                        guard wrote > 0 else { problem = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO); return }
                        done += wrote
                    }
                }
                total += Int64(data.count)
                // Its size may not be known before, and the phone itself needs some room.
                if problem == nil, total - checked > 64 << 20 {
                    checked = total
                    if freeSpace() < Importer.reserve { problem = CocoaError(.fileWriteOutOfSpace) }
                }
            }
            if let problem { end(problem) } else { moved(bytes) }
        }

        func end(_ error: (any Error)?) {
            let (waiting, stop) = lock.withLock { () -> (CheckedContinuation<Void, any Error>?, (() -> Void)?) in
                guard result == nil else { return (nil, nil) }
                result = error.map { .failure($0) } ?? .success(())
                Darwin.close(handle)
                defer { (continuation, cancel) = (nil, nil) }
                return (continuation, error == nil ? nil : cancel)
            }
            stop?()
            if let error { waiting?.resume(throwing: error) } else { waiting?.resume() }
        }
    }
}

/// The words.
extension SharedFiles {
    private static func are(_ count: Int, _ one: String, _ more: String) -> String { count == 1 ? "1 " + one : "\(count.formatted()) " + more }

    var title: String {
        if total == 1 { return "Can’t Share It" }
        return files.isEmpty ? "None of the \(total.formatted()) Can Be Shared" : "\((total - files.count).formatted()) of \(total.formatted()) Can’t Be Shared"
    }

    var reasons: String {
        var reasons: [String] = []
        if inCloud > 0 { reasons.append(total == 1 ? "Its original could not be downloaded from iCloud." : Self.are(inCloud, "could not be downloaded from iCloud.", "could not be downloaded from iCloud.")) }
        if unreadable > 0 { reasons.append(total == 1 ? "It can’t be read." : Self.are(unreadable, "can’t be read.", "can’t be read.")) }
        let why: String? = switch end {
        case .disconnected: "the card was disconnected."
        case .full: "there is not enough free space."
        case .refused(let why): why
        case .done, .stopped: nil
        }
        if let why, left > 0 { reasons.append(total == 1 ? why.prefix(1).uppercased() + why.dropFirst() : Self.are(left, "is missing: ", "are missing: ") + why) }
        return reasons.joined(separator: "\n")
    }
}
