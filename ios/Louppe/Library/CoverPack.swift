import os
import Photos
import UIKit

/// How a cover is cropped. The same photo may be the cover of a trip and of an album.
enum CoverShape: String, Codable, Sendable { case trip, album }

struct Cover: Hashable, Codable, Sendable { let id: String; let shape: CoverShape }

/// The covers Home showed last time, for its first frame. One file holds them cropped and in the pixels of the
/// screen, so that nothing is decoded. 9 MB for a large iPhone are read in 3 ms (on a Mac, not from its cache). As one
/// JPEG they took 7 to 10 ms, as a HEIC 60, and mapped into memory, page by page, 20 to 60.
@MainActor
final class CoverPack {
    static let shared = CoverPack(url: URL.cachesDirectory.appending(path: "home-covers-1" + ending))

    /// Tests have a file of their own for each store.
    private static var ending: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["POCKET_STORE"].map { "-" + $0 } ?? ""
        #else
        ""
        #endif
    }

    struct Entry: Codable, Sendable {
        let cover: Cover
        let width: Int, height: Int
        /// Where its pixels begin in the file.
        var start = 0
        /// The photo's date of change, which tells whether it still looks like this.
        let modified: Date?
        /// Photos had only a small copy. A better one may have come since.
        let isRough: Bool

        /// Core Animation takes rows of this length as they are.
        var row: Int { (width * 4 + 63) & ~63 }
        var bytes: Int { row * height }
    }

    private let url: URL
    private typealias Entries = [Cover: (entry: Entry, pixels: Pixels, image: UIImage)]
    private var known: Entries = [:]
    /// The file of last time, until somebody needs it.
    private var file: File?
    private var entries: Entries {
        get {
            if let file { (known, self.file) = (file.entries, nil) }
            return known
        }
        set { (known, file) = (newValue, nil) }
    }

    /// Reads the file on other threads. Asked before the end, it waits: long since done when the first screen is drawn.
    private final class File: @unchecked Sendable {
        private let reading = DispatchGroup()
        private var found: Entries = [:]
        var entries: Entries { reading.wait(); return found }

        init(_ url: URL) {
            DispatchQueue.global(qos: .userInteractive).async(group: reading) { [self] in
                guard let (entries, pixels) = CoverFile.read(url) else { return }
                for entry in entries { found[entry.cover] = pixels.image(entry).map { (entry, pixels, UIImage(cgImage: $0)) } }
            }
        }
    }
    private var isOpen = false
    private var writing: Task<Void, Never>?
    private var checking: Task<Set<String>, Never>?

    init(url: URL) { self.url = url }

    /// Opens the file of last time. It is read on other threads while the first screen is built. Photos is asked
    /// about `others` too, the covers that Home remembers by name, so that it is one question.
    func open(asking others: Set<String> = []) {
        guard !isOpen else { return }
        isOpen = true
        // Left there if the app ended while it wrote.
        unlink(draft.path)
        let file = File(url)
        self.file = file
        checking = Task.immediate {
            let (ids, assets) = await ImageLoader.shared.lookFirst { others.union(file.entries.keys.map(\.id)) }
            guard !ids.isEmpty else { return [] }
            let gone = ids.filter { assets[$0] == nil }
            drop(gone)
            // He may have cropped something out. The old picture leaves the screen, and `keep` writes the new one.
            hide(Set(entries.values.lazy.map(\.entry).filter { $0.modified != assets[$0.cover.id]?.modificationDate }.map(\.cover.id)))
            return gone
        }
    }

    /// The first thing Photos is asked after the start: whether the remembered covers are still there and visible.
    /// Answers with those that are not. Their pictures have left the screen and the disk by then.
    @discardableResult
    func check() async -> Set<String> { await checking?.value ?? [] }

    /// Without access to all photos nothing is remembered.
    func forget() {
        writing?.cancel()
        (writing, checking) = (nil, nil)
        (isOpen, isWritten) = (false, true)
        entries = [:]
        remove()
    }

    /// The file, and one that was being written.
    private func remove() { for file in [url, draft] { unlink(file.path) } }
    private var draft: URL { url.appendingPathExtension("new") }

    private func take(_ entry: Entry, _ pixels: Pixels) { entries[entry.cover] = pixels.image(entry).map { (entry, pixels, UIImage(cgImage: $0)) } }

    // MARK: Showing

    func picture(for id: String, _ shape: CoverShape) -> UIImage? {
        guard let found = entries[Cover(id: id, shape: shape)] else { return nil }
        return found.pixels.isThere ? found.image : nil
    }

    /// Whether the remembered picture is as good as one that Photos would give now.
    func isCurrent(_ asset: PHAsset, _ shape: CoverShape) -> Bool {
        guard let entry = entries[Cover(id: asset.localIdentifier, shape: shape)]?.entry else { return false }
        return !entry.isRough && Self.isSame(entry, asset.modificationDate, Self.pixels(shape))
    }

    /// Another window may need a little more or less. That is no reason to read and write it all again.
    private static func isSame(_ entry: Entry, _ modified: Date?, _ size: (width: Int, height: Int)) -> Bool {
        entry.modified == modified && entry.height * 10 >= size.height * 9 && entry.height <= size.height * 2
    }

    /// Photos that were deleted or hidden. The file goes at once, and the next `keep` writes one without them.
    func drop(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        // It may hold one of them. The look at the library that follows a deletion ends with another `keep`.
        writing?.cancel()
        if hide(gone) { remove() }
    }

    @discardableResult
    private func hide(_ ids: Set<String>) -> Bool {
        let covers = entries.keys.filter { ids.contains($0.id) }
        guard !covers.isEmpty else { return false }
        for cover in covers { entries[cover] = nil }
        isWritten = false
        // Whoever shows them reads them anew.
        for id in Set(covers.map(\.id)) { PhotoEdits.shared.changed(id) }
        return true
    }

    // MARK: Writing

    /// Whether the file holds what `entries` says.
    private var isWritten = true

    /// The covers Home shows now, by what Photos says and not by what was remembered. They are written once Home
    /// has been still for a moment, and only when one of them is another or looks different.
    func keep(_ covers: [Cover]) {
        writing?.cancel()
        writing = Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await write(covers)
        }
    }

    /// One picture of the next file: from the last one, from memory or from Photos.
    private struct Part: @unchecked Sendable {
        let cover: Cover, asset: PHAsset, size: (width: Int, height: Int)
        var old: (entry: Entry, pixels: Pixels)?
        var tile: UIImage?
    }

    private func write(_ covers: [Cover]) async {
        await ImageLoader.shared.prepare(covers.map(\.id))
        var seen: Set<Cover> = []
        let parts = covers.filter { seen.insert($0).inserted }.compactMap { cover -> Part? in
            guard let asset = ImageLoader.shared.asset(cover.id) else { return nil }
            let size = Self.pixels(cover.shape), old = entries[cover]
            if let old, old.pixels.isThere, Self.isSame(old.entry, asset.modificationDate, size) { return Part(cover: cover, asset: asset, size: size, old: (old.entry, old.pixels)) }
            return Part(cover: cover, asset: asset, size: size, tile: ImageLoader.shared.wholeTile(cover.id, atLeast: min(size.width, size.height)))
        }
        guard !parts.isEmpty else { return drop(Set(entries.keys.map(\.id))) }
        let isSame = isWritten && Set(parts.map(\.cover)) == Set(entries.keys)
        guard !isSame || parts.contains(where: { $0.old?.entry.isRough != false }), !Task.isCancelled else { return }
        let url = url, draft = draft
        let made = await Task.detached(priority: .utility) { () -> [(entry: Entry, pixels: Pixels)]? in
            var isNew = !isSame, made: [(entry: Entry, pixels: Pixels)] = []
            for part in parts {
                if let old = part.old, !old.entry.isRough { made.append(old); continue }
                guard let (entry, pixels) = Self.draw(part) else { if let old = part.old { made.append(old) }; continue }
                if let old = part.old, entry.isRough { made.append(old); continue }
                made.append((entry, pixels))
                isNew = true
            }
            guard isNew else { return nil }
            do { try CoverFile.write(made, to: draft); return made } catch { unlink(draft.path); return nil }
        }.value
        guard let made else { return }
        // Here and not there: access may have been taken away meanwhile, and then no file may come back.
        guard !Task.isCancelled, rename(draft.path, url.path) == 0 else { unlink(draft.path); return }
        isWritten = true
        let before = Set(entries.keys.map(\.id))
        entries = [:]
        for (entry, pixels) in made { take(entry, pixels) }
        // Another page may still show one that Home no longer has. It asks Photos for it now.
        before.subtracting(made.map(\.entry.cover.id)).forEach(PhotoEdits.shared.changed)
    }

    nonisolated private static func draw(_ part: Part) -> (Entry, Pixels)? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = false
        options.resizeMode = .fast
        var image = part.tile, isRough = false
        for mode in [PHImageRequestOptionsDeliveryMode.highQualityFormat, .fastFormat] where image == nil {
            options.deliveryMode = mode
            isRough = mode == .fastFormat
            PHImageManager.default().requestImage(for: part.asset, targetSize: CGSize(width: part.size.width, height: part.size.height), contentMode: .aspectFill, options: options) { found, _ in image = found }
        }
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let entry = Entry(cover: part.cover, width: part.size.width, height: part.size.height, modified: part.asset.modificationDate, isRough: isRough)
        guard let pixels = Pixels(drawing: image, entry) else { return nil }
        return (entry, pixels)
    }

    /// As large as Home draws them, and no larger than the copy that Photos keeps ready.
    private static func pixels(_ shape: CoverShape) -> (width: Int, height: Int) {
        let window = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
        let traits = window?.traitCollection ?? .current, isLarge = traits.preferredContentSizeCategory.isAccessibilityCategory, scale = max(1, traits.displayScale)
        switch shape {
        case .trip:
            let height = (isLarge ? 112 : 76) * scale
            return (Int((height * 3 / 4).rounded()), Int(height))
        case .album:
            let width = (window?.bounds.width ?? 440) - 32, columns = HomeCount.columns(in: width, atLeast: isLarge ? 280 : 104, spacing: 12)
            let side = min(ImageLoader.quickSide, Int(((width - 12 * CGFloat(columns - 1)) / CGFloat(columns) * scale).rounded(.up)))
            return (side, side)
        }
    }
}

/// Pixels in memory, which goes when the last picture made of them does.
final class Pixels: @unchecked Sendable {
    let base: UnsafeMutableRawPointer, count: Int
    /// Until they have been read from the file.
    private let reading = DispatchGroup()
    private var isFailed = false
    private static let space = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let layout = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)

    /// Reads a file from this place on, in parts on several threads.
    init(file: Int32, from start: Int, count: Int) {
        (base, self.count) = (.allocate(byteCount: count, alignment: 64), count)
        reading.enter()
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            let part = 1 << 20, failures = OSAllocatedUnfairLock(initialState: 0)
            DispatchQueue.concurrentPerform(iterations: (count + part - 1) / part) { index in
                let place = index * part, size = min(part, count - place)
                if pread(file, base + place, size, off_t(start + place)) != size { failures.withLock { $0 += 1 } }
            }
            close(file)
            isFailed = failures.withLock { $0 } > 0
            reading.leave()
        }
    }

    /// Waits for the last of them.
    var isThere: Bool { reading.wait(); return !isFailed }

    /// Fills the crop, from the middle, as the screen does.
    init?(drawing image: UIImage, _ entry: CoverPack.Entry) {
        (base, count) = (.allocate(byteCount: entry.bytes, alignment: 64), entry.bytes)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: count)
        guard let context = CGContext(data: base, width: entry.width, height: entry.height, bitsPerComponent: 8, bytesPerRow: entry.row, space: Self.space, bitmapInfo: Self.layout.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(entry.height))
        context.scaleBy(x: 1, y: -1)
        let scale = max(CGFloat(entry.width) / image.size.width, CGFloat(entry.height) / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        UIGraphicsPushContext(context)
        // Upright, whichever way the photo was held.
        image.draw(in: CGRect(x: (CGFloat(entry.width) - size.width) / 2, y: (CGFloat(entry.height) - size.height) / 2, width: size.width, height: size.height))
        UIGraphicsPopContext()
    }

    deinit { base.deallocate() }

    /// Takes the pixels as they lie there.
    func image(_ entry: CoverPack.Entry) -> CGImage? {
        guard let provider = CGDataProvider(dataInfo: Unmanaged.passRetained(self).toOpaque(), data: base + entry.start, size: entry.bytes, releaseData: { info, _, _ in
            info.map { Unmanaged<Pixels>.fromOpaque($0).release() }
        }) else { return nil }
        return CGImage(width: entry.width, height: entry.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: entry.row, space: Self.space, bitmapInfo: Self.layout, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The name of the format, the length of the list, the list, and from a fixed place on the pixels.
private enum CoverFile {
    private static let name: UInt64 = 0x3150_5643_5550_4F4C
    private static let head = 32768

    /// Nil without a file, or when it cannot be read now. One that was read and makes no sense is deleted.
    static func read(_ url: URL) -> (entries: [CoverPack.Entry], pixels: Pixels)? {
        let file = Darwin.open(url.path, O_RDONLY)
        guard file >= 0 else { return nil }
        var state = stat(), bytes = [UInt8](repeating: 0, count: head)
        let read = pread(file, &bytes, head, 0)
        guard fstat(file, &state) == 0, read >= 0 else { close(file); return nil }
        let count = Int(state.st_size) - head
        let entries = bytes.withUnsafeBytes { bytes -> [CoverPack.Entry]? in
            let length = Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard read == head, count > 0, bytes.loadUnaligned(as: UInt64.self) == name, length <= head - 12 else { return nil }
            return try? JSONDecoder().decode([CoverPack.Entry].self, from: Data(bytes[12..<12 + length]))
        }
        guard let entries, entries.allSatisfy({ (1...4096).contains($0.width) && (1...4096).contains($0.height) && $0.start >= 0 && $0.start <= count - $0.bytes }) else {
            close(file)
            unlink(url.path)
            return nil
        }
        return (entries, Pixels(file: file, from: head, count: count))
    }

    static func write(_ parts: [(entry: CoverPack.Entry, pixels: Pixels)], to url: URL) throws {
        var start = 0, entries: [CoverPack.Entry] = []
        for part in parts {
            var entry = part.entry
            entry.start = start
            start += entry.bytes
            entries.append(entry)
        }
        let list = try JSONEncoder().encode(entries)
        guard !entries.isEmpty, list.count + 12 <= Self.head else { throw CocoaError(.fileWriteUnknown) }
        var head = Data()
        withUnsafeBytes(of: name) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(list.count)) { head.append(contentsOf: $0) }
        head.append(list)
        // Readable from the first time the phone is unlocked, also when iOS starts the app ahead of time.
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: head + Data(count: Self.head - head.count))
        for (part, entry) in zip(parts, entries) {
            try file.write(contentsOf: Data(bytesNoCopy: part.pixels.base + part.entry.start, count: entry.bytes, deallocator: .none))
        }
        // On the disk before it takes its name, or a phone that dies now has a file without pixels.
        try file.synchronize()
    }
}
