import CoreImage
import Foundation
import ImageIO

/// Reads pictures out of files in portions, so that a tile never costs a whole RAW.
struct PictureFile: Sendable {
    let file: CardFile
    let card: any Card
    /// Runs between two parts of a file, so that whoever matters more can use the card there.
    var between: @Sendable () async throws -> Void = {}

    /// Enough for the header of a RAF, everything the camera wrote about the shot, and its thumbnail.
    static let headSize = 96 << 10
    /// The same for a JPEG, whose size stands behind all that. In those of an X-T50 it does after 104 to 123 KB.
    static let jpegHeadSize = 160 << 10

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
            if !data.isEmpty { try await between() }
            try Task.checkCancellation()
            let wanted = min(Self.portion, count - data.count)
            let part = try await card.read(file, at: offset + Int64(data.count), count: wanted)
            guard part.count == wanted else { throw CardError.incomplete(file.name) }
            data.append(part)
        }
        return data
    }

    /// Whether this start of a file is that of a RAW which RawFile can look through.
    private func raw(_ start: Data) async throws -> RawFile? {
        file.kind == .raw ? try await RawFile(size: file.size, start: start) { try await bytes($0, $1) } : nil
    }

    func head() async throws -> Head {
        if file.kind == .video { return try await movie() }
        let isJPEG = ["jpg", "jpeg"].contains(file.type)
        var start = try await bytes(0, Int(min(Int64(isJPEG ? Self.jpegHeadSize : Self.headSize), file.size)))
        if let jpeg = Self.jpegInRAF(start) {
            guard jpeg.offset < start.count else { throw CardError.unreadable(file.name) }
            return Self.facts(start[Int(jpeg.offset)...].asData)
        }
        // Cut off here, a file still tells everything that was written at its start.
        if let raw = try await raw(start) { return Self.facts(start, raw) }
        var head = Self.facts(start)
        if head.width == 0, start.count < file.size, start.starts(with: [0xFF, 0xD8]) {
            // Of a JPEG that is cut off inside its header nothing can be read.
            start += try await bytes(Int64(start.count), Int(min(512 << 10, file.size)) - start.count)
            head = Self.facts(start)
        }
        if head.stamp == nil, start.count < file.size, !start.starts(with: [0xFF, 0xD8]) {
            // Some programs put the facts of a HEIF or TIFF behind the picture.
            start = try await bytes(0, Int(file.size))
            head = Self.facts(start)
        }
        return head
    }

    /// Whether the file can be read and starts as its type does.
    func beginsWell() async throws -> Bool {
        let start = try await bytes(0, Int(min(160, file.size)))
        return switch file.type {
        case "jpg", "jpeg": start.starts(with: [0xFF, 0xD8])
        case "hif", "heif", "heic": start.dropFirst(4).starts(with: "ftyp".utf8)
        default: true
        }
    }

    /// All that the card has to give for a picture. Without it the picture is made while the card serves others.
    struct Source: Sendable {
        let name: String, data: Data, side: Int
        /// For a JPEG that does not know its own, as inside a RAW.
        var orientation: Int?

        func picture() async throws -> CGImage {
            guard let image = await PictureFile.decoded(data, side: side, orientation: orientation) else { throw CardError.unreadable(name) }
            return image
        }
    }

    /// The picture at about the size asked for, upright. `side` 0 asks for all there is.
    func picture(side: Int) async throws -> CGImage { try await source(side: side).picture() }

    func source(side: Int) async throws -> Source {
        let start = try await bytes(0, Int(min(file.kind == .raw ? 4096 : 160, file.size)))
        if let jpeg = Self.jpegInRAF(start) { return Source(name: file.name, data: try await bytes(jpeg.offset, jpeg.count), side: side) }
        if let raw = try await raw(start) {
            guard let jpeg = side > 0 ? raw.jpegs.first(where: { $0.side >= side }) ?? raw.jpegs.last : raw.jpegs.last else { return try await small(side: side) }
            return Source(name: file.name, data: try await bytes(jpeg.offset, jpeg.count), side: side, orientation: raw.orientation)
        }
        return Source(name: file.name, data: try await bytes(0, Int(file.size)), side: side)
    }

    /// For a RAW without a JPEG that can be found: the small picture the camera gives out.
    private func small(side: Int) async throws -> Source {
        guard let data = try await card.thumbnail(of: file, side: side) else { throw CardError.unreadable(file.name) }
        return Source(name: file.name, data: data, side: side)
    }

    // MARK: Fujifilm RAF

    /// The header of a RAF says where its JPEG lies: four bytes for the offset at 84 and four for the length at 88.
    static func jpegInRAF(_ start: Data) -> (offset: Int64, count: Int)? {
        guard start.count >= 92, start.starts(with: Array("FUJIFILMCCD-RAW ".utf8)) else { return nil }
        func number(_ at: Int) -> Int64 { start[start.startIndex + at..<start.startIndex + at + 4].reduce(0) { $0 << 8 | Int64($1) } }
        return (number(84), Int(number(88)))
    }

    // MARK: ImageIO

    /// A RAW calls itself as small as its thumbnail, and not every one can be opened from its start
    /// alone, so its own tables are asked too.
    private static func facts(_ start: Data, _ raw: RawFile? = nil) -> Head {
        var head = Head()
        let source = CGImageSourceCreateWithData(start as CFData, nil)
        let all = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let turned = (raw?.orientation ?? all[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let width = raw?.jpegs.last?.width ?? all[kCGImagePropertyPixelWidth] as? Int ?? exif[kCGImagePropertyExifPixelXDimension] as? Int ?? 0
        let height = raw?.jpegs.last?.height ?? all[kCGImagePropertyPixelHeight] as? Int ?? exif[kCGImagePropertyExifPixelYDimension] as? Int ?? 0
        (head.width, head.height) = turned ? (height, width) : (width, height)
        let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if let taken = raw?.taken ?? exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff[kCGImagePropertyTIFFDateTime] as? String {
            let part = (raw?.part ?? exif[kCGImagePropertyExifSubsecTimeOriginal] as? String ?? "").filter(\.isNumber)
            head.zone = (raw?.zone ?? exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(zone)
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
        head.thumbnail = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }.flatMap { trimmed($0, to: head) }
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

    private static func render(_ source: CGImageSource, side: Int, isTurned: Bool) -> CGImage? {
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: isTurned, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailFromImageAlways: true]
        if side > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = side }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Decoding blocks its thread, so it gets threads of its own.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private static func decoded(_ data: Data, side: Int, orientation: Int? = nil) async -> CGImage? {
        await withCheckedContinuation { continuation in
            queue.addOperation {
                var image = CGImageSourceCreateWithData(data as CFData, nil).flatMap { render($0, side: side, isTurned: orientation == nil) }
                if let flat = image, let orientation, orientation > 1, let turn = CGImagePropertyOrientation(rawValue: UInt32(orientation)) {
                    let turned = CIImage(cgImage: flat).oriented(turn)
                    image = CIContext().createCGImage(turned, from: turned.extent)
                }
                continuation.resume(returning: image)
            }
        }
    }

    // MARK: Videos

    /// QuickTime and MP4 keep their length in a table that may lie at the very end. Its place is found
    /// by stepping over the parts before it.
    private func movie() async throws -> Head {
        var head = Head(), offset: Int64 = 0
        func number(_ at: Int, _ count: Int, in data: Data) -> UInt64 { data[data.startIndex + at..<data.startIndex + at + count].reduce(0) { $0 << 8 | UInt64($1) } }
        while offset + 16 <= file.size {
            let start = try await bytes(offset, 16)
            var length = number(0, 4, in: start)
            if length == 1 { length = number(8, 8, in: start) }
            if start[4..<8].elementsEqual("moov".utf8) {
                let table = try await bytes(offset, Int(min(Int64(256), file.size - offset)))
                guard let at = table.firstRange(of: Data("mvhd".utf8))?.upperBound, at + 32 <= table.endIndex else { return head }
                let isLong = table[at] == 1
                let made = number(at + 4, isLong ? 8 : 4, in: table), scale = number(at + (isLong ? 20 : 12), 4, in: table), units = number(at + (isLong ? 24 : 16), isLong ? 8 : 4, in: table)
                if scale > 0 { head.duration = Double(units) / Double(scale) }
                if made > 0 { head.stamp = "\(made)" }
                // The first track with a picture says how large it is, and whether the camera was held upright.
                let end = offset + min(file.size - offset, Int64(clamping: length))
                var part = offset + 8
                while part + 128 <= end {
                    let track = try await bytes(part, Int(min(128, end - part))), size = number(0, 4, in: track)
                    if track[4..<8].elementsEqual("trak".utf8), track[12..<16].elementsEqual("tkhd".utf8) {
                        let matrix = track[16] == 1 ? 68 : 56
                        let isTurned = number(matrix, 4, in: track) == 0 && number(matrix + 16, 4, in: track) == 0
                        let width = Int(number(matrix + 36, 2, in: track)), height = Int(number(matrix + 40, 2, in: track))
                        if width > 0, height > 0 { (head.width, head.height) = isTurned ? (height, width) : (width, height); break }
                    }
                    guard size >= 8 else { break }
                    part += Int64(size)
                }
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
