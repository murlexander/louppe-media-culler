import CoreGraphics
import Foundation
import ImageIO

/// Reads pictures out of files in portions, so that a tile never costs a whole RAW.
struct PictureFile: Sendable {
    let file: CardFile
    let card: any Card

    /// Enough for the header of a RAF, everything the camera wrote about the shot, and its thumbnail.
    static let headSize = 96 << 10

    /// What the start of a file tells.
    struct Head: Sendable {
        /// The camera's clock at the shot, digits only and with its hundredths. The same wherever the file is read.
        var stamp: String?
        var date: Date?
        var zone: TimeZone?
        var coordinate: Coordinate?
        var width = 0
        var height = 0
        var thumbnail: CGImage?
        /// For videos, in seconds.
        var duration: TimeInterval?
    }

    // MARK: Reading

    /// Cameras cap a single read, and answer more with nothing.
    private static let portion = 2 << 20

    private func bytes(_ offset: Int64, _ count: Int) async throws -> Data {
        guard offset >= 0, count >= 0, offset + Int64(count) <= file.size else { throw CardError.incomplete(file.name) }
        var data = Data(capacity: count)
        while data.count < count {
            try Task.checkCancellation()
            let wanted = min(Self.portion, count - data.count)
            let part = try await card.read(file, at: offset + Int64(data.count), count: wanted)
            guard part.count == wanted else { throw CardError.incomplete(file.name) }
            data.append(part)
        }
        return data
    }

    func head() async throws -> Head {
        if file.kind == .video { return try await movie() }
        let start = try await bytes(0, Int(min(Int64(Self.headSize), file.size)))
        if let jpeg = Self.jpegInRAF(start) {
            guard jpeg.offset < start.count else { throw CardError.unreadable(file.name) }
            return Self.facts(CGImageSourceCreateWithData(start[Int(jpeg.offset)...].asData as CFData, nil))
        }
        if start.starts(with: [0xFF, 0xD8]) { return Self.facts(CGImageSourceCreateWithData(start as CFData, nil)) }
        return try await throughImageIO(start: start) { Self.facts($0) }
    }

    /// The picture at about the size asked for, upright. `side` 0 asks for all there is.
    func picture(side: Int) async throws -> CGImage {
        let start = try await bytes(0, Int(min(160, file.size)))
        var data: Data?
        if let jpeg = Self.jpegInRAF(start) { data = try await bytes(jpeg.offset, jpeg.count) }
        if start.starts(with: [0xFF, 0xD8]) { data = try await bytes(0, Int(file.size)) }
        let image: CGImage?
        if let data {
            image = await Self.decoding { CGImageSourceCreateWithData(data as CFData, nil).flatMap { Self.render($0, side: side) } }
        } else {
            image = try await throughImageIO(start: start) { $0.flatMap { Self.render($0, side: side) } }
        }
        guard let image else { throw CardError.unreadable(file.name) }
        return image
    }

    // MARK: Fujifilm RAF

    /// The header of a RAF says where its JPEG lies: four bytes for the offset at 84 and four for the length at 88.
    static func jpegInRAF(_ start: Data) -> (offset: Int64, count: Int)? {
        guard start.count >= 92, start.starts(with: Array("FUJIFILMCCD-RAW ".utf8)) else { return nil }
        func number(_ at: Int) -> Int64 { start[start.startIndex + at..<start.startIndex + at + 4].reduce(0) { $0 << 8 | Int64($1) } }
        return (number(84), Int(number(88)))
    }

    // MARK: ImageIO

    private static func facts(_ source: CGImageSource?) -> Head {
        var head = Head()
        guard let source, let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return head }
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let turned = (all[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let width = all[kCGImagePropertyPixelWidth] as? Int ?? exif[kCGImagePropertyExifPixelXDimension] as? Int ?? 0
        let height = all[kCGImagePropertyPixelHeight] as? Int ?? exif[kCGImagePropertyExifPixelYDimension] as? Int ?? 0
        (head.width, head.height) = turned ? (height, width) : (width, height)
        let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff[kCGImagePropertyTIFFDateTime] as? String {
            let part = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String ?? "").filter(\.isNumber)
            head.zone = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(zone)
            head.date = date(taken, in: head.zone ?? .current)?.addingTimeInterval(Double("0." + part) ?? 0)
            if head.date != nil { head.stamp = taken.filter(\.isNumber) + (part.isEmpty ? "" : "." + part) }
        }
        if let place = all[kCGImagePropertyGPSDictionary] as? [CFString: Any], let latitude = place[kCGImagePropertyGPSLatitude] as? Double, let longitude = place[kCGImagePropertyGPSLongitude] as? Double {
            let south = place[kCGImagePropertyGPSLatitudeRef] as? String == "S", west = place[kCGImagePropertyGPSLongitudeRef] as? String == "W"
            head.coordinate = Coordinate(latitude: south ? -latitude : latitude, longitude: west ? -longitude : longitude)
        }
        // Without the picture itself this gives only the thumbnail the camera put beside it.
        let options = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320,
                       kCGImageSourceCreateThumbnailFromImageIfAbsent: false] as [CFString: Any]
        head.thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap { trimmed($0, to: head) }
        return head
    }

    /// Cameras pad the thumbnail of a wide photo to 4 by 3 with black bars.
    private static func trimmed(_ image: CGImage, to head: Head) -> CGImage? {
        guard head.width > 0, head.height > 0 else { return image }
        let ratio = Double(head.width) / Double(head.height), width = Double(image.width), height = Double(image.height)
        let size = width / height > ratio ? CGSize(width: (height * ratio).rounded(), height: height) : CGSize(width: width, height: (width / ratio).rounded())
        guard abs(size.width - width) > 1 || abs(size.height - height) > 1 else { return image }
        return image.cropping(to: CGRect(x: ((width - size.width) / 2).rounded(), y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height))
    }

    private static func date(_ text: String, in zone: TimeZone) -> Date? {
        let numbers = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 6, numbers[0] > 1900 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4], second: numbers[5]))
    }

    private static func zone(_ text: String) -> TimeZone? {
        guard let match = text.firstMatch(of: #/^([+-])(\d\d):(\d\d)/#), let hours = Int(match.2), let minutes = Int(match.3) else { return nil }
        return TimeZone(secondsFromGMT: (hours * 60 + minutes) * (match.1 == "-" ? -60 : 60))
    }

    private static func render(_ source: CGImageSource, side: Int) -> CGImage? {
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        if side > 0 {
            options[kCGImageSourceThumbnailMaxPixelSize] = side
            // An embedded copy that is large enough saves developing the RAW; a small one is no use.
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let ready = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), max(ready.width, ready.height) >= min(side, 1000) { return ready }
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Files ImageIO finds its own way through

    /// Decoding blocks its thread, and so does waiting for a card.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private static func decoding<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.addOperation { continuation.resume(returning: work()) } }
    }

    /// Lets ImageIO ask for the parts it needs. `start` has been read already.
    private func throughImageIO<T: Sendable>(start: Data, _ work: @escaping @Sendable (CGImageSource?) -> T) async throws -> T {
        let ranges = Ranges(file: file, start: start) { try await bytes($0, $1) }
        let result = await withTaskCancellationHandler {
            await Self.decoding { work(ranges.provider().flatMap { CGImageSourceCreateWithDataProvider($0, nil) }) }
        } onCancel: { ranges.stop() }
        try Task.checkCancellation()
        if let error = ranges.error { throw error }
        return result
    }

    /// Answers ImageIO's reads, which cannot wait for anything but the thread they are on.
    private final class Ranges: @unchecked Sendable {
        private let size: Int64, start: Data
        private let fetch: @Sendable (Int64, Int) async throws -> Data
        private let lock = NSLock()
        private var problem: (any Error)?
        private var window: (offset: Int64, data: Data)

        var error: (any Error)? { lock.withLock { problem } }
        func stop() { lock.withLock { problem = CancellationError() } }

        init(file: CardFile, start: Data, fetch: @escaping @Sendable (Int64, Int) async throws -> Data) {
            (size, self.start, self.fetch) = (file.size, start, fetch)
            window = (0, start)
        }

        func provider() -> CGDataProvider? {
            var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil, getBytesAtPosition: { info, buffer, position, count in
                Unmanaged<Ranges>.fromOpaque(info!).takeUnretainedValue().read(into: buffer, at: Int64(position), count)
            }, releaseInfo: { Unmanaged<Ranges>.fromOpaque($0!).release() })
            return CGDataProvider(directInfo: Unmanaged.passRetained(self).toOpaque(), size: off_t(size), callbacks: &callbacks)
        }

        private func read(into buffer: UnsafeMutableRawPointer, at position: Int64, _ count: Int) -> Int {
            let count = Int(min(Int64(count), size - position))
            guard count > 0, error == nil else { return 0 }
            let kept = lock.withLock { window }
            var part = kept
            if position < kept.offset || position + Int64(count) > kept.offset + Int64(kept.data.count) {
                // ImageIO asks in small steps. A little ahead saves most of the trips to the card.
                let wanted = Int(min(Int64(max(count, 64 << 10)), size - position))
                let done = DispatchSemaphore(value: 0), answer = Answer(), fetch = fetch
                Task.detached(priority: .userInitiated) {
                    do { answer.data = try await fetch(position, wanted) } catch { answer.error = error }
                    done.signal()
                }
                done.wait()
                guard let data = answer.data else { lock.withLock { problem = problem ?? answer.error }; return 0 }
                part = (position, data)
                lock.withLock { window = part }
            }
            let from = Int(position - part.offset)
            part.data.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress! + from, byteCount: count) }
            return count
        }

        private final class Answer: @unchecked Sendable { var data: Data?; var error: (any Error)? }
    }

    // MARK: Videos

    /// QuickTime and MP4 keep their length in a table that may lie at the very end. Its place is found
    /// by stepping over the parts before it.
    private func movie() async throws -> Head {
        var head = Head(), offset: Int64 = 0
        while offset + 16 <= file.size {
            let start = try await bytes(offset, 16)
            func number(_ at: Int, _ count: Int, in data: Data) -> UInt64 { data[data.startIndex + at..<data.startIndex + at + count].reduce(0) { $0 << 8 | UInt64($1) } }
            var length = number(0, 4, in: start)
            if length == 1 { length = number(8, 8, in: start) }
            if start[4..<8].elementsEqual("moov".utf8) {
                let table = try await bytes(offset, Int(min(Int64(256), file.size - offset)))
                guard let at = table.firstRange(of: Data("mvhd".utf8))?.upperBound, at + 32 <= table.endIndex else { return head }
                let isLong = table[at] == 1
                let made = number(at + 4, isLong ? 8 : 4, in: table), scale = number(at + (isLong ? 20 : 12), 4, in: table), units = number(at + (isLong ? 24 : 16), isLong ? 8 : 4, in: table)
                if scale > 0 { head.duration = Double(units) / Double(scale) }
                if made > 0 { head.stamp = "\(made)" }
                return head
            }
            guard length >= 8, length < UInt64(file.size) else { return head }
            offset += Int64(length)
        }
        return head
    }
}

private extension Data {
    /// A slice counted from zero again.
    var asData: Data { Data(self) }
}
