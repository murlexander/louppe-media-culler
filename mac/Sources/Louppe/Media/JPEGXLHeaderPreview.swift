import AppKit
import Compression
import ImageIO

/// The small JPEG preview a camera leaves in Exif, read from a JPEG XL file's
/// header without touching its image data. Cameras pad it to 4:3 with black
/// bars, so it is cropped to the photo's own shape and turned like the photo.
/// Nil whenever the header doesn't settle that shape or orientation. Also for
/// a JPEG on a camera, whose header has it in the same place.
enum JPEGXLHeaderPreview {
    /// Exif from a camera stays below 64 KB; anything past this is not read.
    private static let exifByteLimit = 256 * 1024
    private static let pixelLimit = 1024

    static func image(url: URL) -> NSImage? {
        let isJPEG = Self.isJPEG(url)
        guard let url = try? CameraFolder.readable(url, isJPEG ? .details : .whole).url else { return nil }
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard var header = isJPEG ? jpegHeader(file: file) : Self.header(file: file), let exif = Exif(box: header.exif) else { return nil }
        // A JPEG has no other orientation.
        if isJPEG { header.photo.orientation = exif.orientation }
        // Decoders ignore Exif's orientation and size, so a difference
        // means an edit left the old Exif and preview behind. An edit that
        // keeps both, such as a flip, goes unnoticed: its old preview
        // shows until the photo is decoded.
        guard exif.orientation == header.photo.orientation,
              exif.width == header.photo.width, exif.height == header.photo.height
        else { return nil }
        return image(jpeg: exif.thumbnail, photo: header.photo)
    }

    /// The size as stored, before `orientation` (Exif numbering) is applied.
    struct Photo: Equatable {
        var width: Int
        var height: Int
        var orientation: Int
    }

    static func isJPEG(_ url: URL) -> Bool { ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) }

    /// The size and the Exif of a JPEG, which come before its pixels.
    private static func jpegHeader(file: Int32) -> (photo: Photo, exif: Data)? {
        guard read(file, at: 0, count: 2) == Data([0xff, 0xd8]) else { return nil }
        var offset = 2, photo: Photo?, exif: Data?
        for _ in 0..<64 {
            guard let start = read(file, at: offset, count: 10), start.count == 10, start[0] == 0xff else { return nil }
            let length = integer(start[2..<4])
            guard length >= 2 else { return nil }
            switch start[1] {
            case 0xe1 where exif == nil && start[4..<10] == Data("Exif\0\0".utf8):
                // As in a JPEG XL box, with no distance to the TIFF header.
                exif = read(file, at: offset + 10, count: length - 8).map { Data(count: 4) + $0 }
            case 0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf:
                photo = Photo(width: integer(start[7..<9]), height: integer(start[5..<7]), orientation: 1)
            case 0xda: return nil
            default: break
            }
            if let photo, let exif { return (photo, exif) }
            offset += 2 + length
        }
        return nil
    }

    // MARK: Boxes

    private static func header(file: Int32) -> (photo: Photo, exif: Data)? {
        var offset = 0, photo: Photo?, exif: Data?
        for index in 0..<32 {
            guard let start = read(file, at: offset, count: 64), start.count >= 12 else { return nil }
            var size = integer(start.prefix(4)), body = 8
            if size == 1 {
                guard start.count >= 16, start[8] == 0 else { return nil }
                size = integer(start[8..<16])
                body = 16
            } else if size == 0 {
                size = .max - offset
            }
            guard size >= body else { return nil }
            let kind = String(decoding: start[4..<8], as: UTF8.self)
            let content = start.dropFirst(body).prefix(size - body)
            switch kind {
            case "JXL ": break
            case _ where index == 0: return nil
            case "jxlc" where photo == nil: photo = codestreamPhoto(content)
            // A part of the codestream, after its four-byte number.
            case "jxlp" where photo == nil: photo = codestreamPhoto(content.dropFirst(4))
            case "Exif": exif = read(file, at: offset + body, count: min(size - body, exifByteLimit))
            case "brob" where content.prefix(4) == Data("Exif".utf8):
                exif = read(file, at: offset + body + 4, count: min(size - body - 4, exifByteLimit)).flatMap(decompressed)
            default: break
            }
            if let photo, let exif { return (photo, exif) }
            let (next, overflow) = offset.addingReportingOverflow(size)
            guard !overflow else { return nil }
            offset = next
        }
        return nil
    }

    /// The TIFF part of the Exif box, and the XMP box, empty without one. Nil for a
    /// file that isn't whole, for a box that comes twice, and for XMP that can hide a name.
    static func metadata(file: Int32) -> (exif: Data, xmp: Data)? {
        var status = stat()
        guard fstat(file, &status) == 0 else { return nil }
        let end = Int(status.st_size)
        var offset = 0, exif: Data?, xmp: Data?
        while offset < end {
            guard let start = read(file, at: offset, count: 16), start.count >= 12 else { return nil }
            var size = integer(start.prefix(4)), body = 8, kind = start[4..<8]
            if size == 1 {
                guard start.count == 16, start[8] == 0 else { return nil }
                size = integer(start[8..<16])
                body = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= body, size <= end - offset, offset > 0 || kind == Data("JXL ".utf8) else { return nil }
            let isPacked = kind == Data("brob".utf8)
            if isPacked {
                guard body == 8, size > 12 else { return nil }
                kind = start[8..<12]
                body = 12
            }
            let isExif = kind == Data("Exif".utf8)
            if isExif || kind == Data("xml ".utf8) {
                guard (isExif ? exif : xmp) == nil, size - body <= exifByteLimit,
                      let stored = read(file, at: offset + body, count: size - body), stored.count == size - body,
                      let content = isPacked ? decompressed(stored) : stored, content.count < exifByteLimit else { return nil }
                if isExif { exif = content } else { xmp = content }
            }
            offset += size
        }
        // Four zeros: the TIFF header follows at once. In UTF-16 a zero follows "<",
        // and a declared entity can stand for a name.
        guard let exif, exif.starts(with: [0, 0, 0, 0]),
              xmp?.range(of: Data([0x3c, 0])) == nil, xmp?.range(of: Data("<!".utf8)) == nil else { return nil }
        return (exif.dropFirst(4), xmp ?? Data())
    }

    private static func read(_ file: Int32, at offset: Int, count: Int) -> Data? {
        guard count > 0 else { return nil }
        var data = Data(count: count)
        let got = data.withUnsafeMutableBytes { pread(file, $0.baseAddress, count, off_t(offset)) }
        return got > 0 ? data.prefix(got) : nil
    }

    private static func decompressed(_ data: Data) -> Data? {
        var output = Data(count: exifByteLimit)
        let count = output.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, exifByteLimit,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_BROTLI)
            }
        }
        return count > 0 ? output.prefix(count) : nil
    }

    private static func integer(_ bytes: some Sequence<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    // MARK: Codestream

    /// The first fields of a codestream (ISO/IEC 18181-1): signature, size, then
    /// the orientation. Bits come lowest first.
    static func codestreamPhoto(_ bytes: Data) -> Photo? {
        let bytes = [UInt8](bytes)
        guard bytes.starts(with: [0xff, 0x0a]) else { return nil }
        var position = 16
        func bits(_ count: Int) -> Int? {
            guard position + count <= bytes.count * 8 else { return nil }
            defer { position += count }
            return (0..<count).reduce(0) { value, bit in
                value | Int(bytes[(position + bit) / 8] >> ((position + bit) % 8) & 1) << bit
            }
        }
        guard let isSmall = bits(1) else { return nil }
        func length() -> Int? {
            if isSmall == 1 { return bits(5).map { ($0 + 1) * 8 } }
            return bits(2).flatMap { bits([9, 13, 18, 30][$0]) }.map { $0 + 1 }
        }
        guard let height = length(), let ratio = bits(3) else { return nil }
        let ratios = [(1, 1), (12, 10), (4, 3), (3, 2), (16, 9), (5, 4), (2, 1)]
        guard let width = ratio == 0 ? length() : height * ratios[ratio - 1].0 / ratios[ratio - 1].1,
              let isDefault = bits(1) else { return nil }
        var orientation = 1
        if isDefault == 0 {
            guard let hasExtraFields = bits(1) else { return nil }
            if hasExtraFields == 1 {
                guard let value = bits(3) else { return nil }
                orientation = value + 1
            }
        }
        return Photo(width: width, height: height, orientation: orientation)
    }

    // MARK: Exif

    private struct Exif {
        let width, height, orientation: Int
        let thumbnail: Data

        /// `box` starts with the four-byte distance to the TIFF header.
        init?(box: Data) {
            let bytes = [UInt8](box)
            guard bytes.count > 12 else { return nil }
            let base = 4 + integer(bytes[0..<4])
            guard base + 8 <= bytes.count, bytes[base] == bytes[base + 1],
                  bytes[base] == 0x49 || bytes[base] == 0x4d else { return nil }
            let isLittleEndian = bytes[base] == 0x49
            func number(at offset: Int, size: Int) -> Int? {
                let start = base + offset
                guard start + size <= bytes.count else { return nil }
                let part = bytes[start..<(start + size)]
                return isLittleEndian ? integer(part.reversed()) : integer(part)
            }
            /// The short and long values of the directory at `start`, and where the next one is.
            func directory(at start: Int) -> (values: [Int: Int], next: Int)? {
                guard let count = number(at: start, size: 2), let next = number(at: start + 2 + count * 12, size: 4)
                else { return nil }
                var values: [Int: Int] = [:]
                for entry in stride(from: start + 2, to: start + 2 + count * 12, by: 12) {
                    guard let tag = number(at: entry, size: 2), let type = number(at: entry + 2, size: 2) else { return nil }
                    if type == 3 || type == 4 { values[tag] = number(at: entry + 8, size: type == 3 ? 2 : 4) }
                }
                return (values, next)
            }
            guard let first = number(at: 4, size: 4), let main = directory(at: first),
                  let exif = main.values[0x8769].flatMap(directory(at:))?.values,
                  let preview = directory(at: main.next)?.values,
                  let width = exif[0xa002], let height = exif[0xa003],
                  // The preview has no profile of its own, so only sRGB is certain.
                  exif[0xa001] == 1, preview[0x0103] == 6,
                  let start = preview[0x0201], let length = preview[0x0202],
                  length > 0, base + start + length <= bytes.count else { return nil }
            self.width = width
            self.height = height
            orientation = main.values[0x0112] ?? 1
            thumbnail = Data(bytes[(base + start)..<(base + start + length)])
        }
    }

    // MARK: Pixels

    static func image(jpeg: Data, photo: Photo) -> NSImage? {
        guard photo.width > 0, photo.height > 0,
              let source = CGImageSourceCreateWithData(jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...pixelLimit).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...pixelLimit).contains(height),
              let stored = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.noneSkipLast.rawValue
        var pixels = [UInt32](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: sRGB, bitmapInfo: info) else { return false }
            context.draw(stored, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // The photo fitted into the preview, and the whole pixels inside it.
        let scale = min(Double(width) / Double(photo.width), Double(height) / Double(photo.height))
        let fitted = CGRect(x: 0, y: 0, width: width, height: height)
            .insetBy(dx: (Double(width) - Double(photo.width) * scale) / 2,
                     dy: (Double(height) - Double(photo.height) * scale) / 2)
        let left = Int(fitted.minX.rounded(.up)), right = Int(fitted.maxX.rounded(.down))
        let top = Int(fitted.minY.rounded(.up)), bottom = Int(fitted.maxY.rounded(.down))
        guard left < right, top < bottom else { return nil }
        // Around it only black may be: a picture there means another shape.
        // JPEG smears color a pixel or two past the edge.
        let nearPhoto = fitted.insetBy(dx: -2, dy: -2)
        for y in 0..<height {
            for x in 0..<width where !nearPhoto.contains(CGPoint(x: x, y: y)) {
                let pixel = pixels[y * width + x]
                let luma = (pixel & 0xff) * 3 + (pixel >> 8 & 0xff) * 6 + (pixel >> 16 & 0xff)
                guard luma < 480 else { return nil }
            }
        }

        let turns = photo.orientation >= 5
        let flipsX = [2, 3, 7, 8].contains(photo.orientation), flipsY = [3, 4, 6, 7].contains(photo.orientation)
        let columns = turns ? bottom - top : right - left, rows = turns ? right - left : bottom - top
        var output: [UInt32] = []
        output.reserveCapacity(columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                let (u, v) = turns ? (y, x) : (x, y)
                output.append(pixels[(flipsY ? bottom - 1 - v : top + v) * width + (flipsX ? right - 1 - u : left + u)])
            }
        }
        guard let provider = CGDataProvider(data: output.withUnsafeBytes { Data($0) } as CFData),
              let image = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: columns * 4, space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: info),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        // The photo's exact shape, so nothing moves when the sharp one arrives.
        return NSImage(cgImage: image, size: turns ? CGSize(width: fitted.height, height: fitted.width) : fitted.size)
    }
}
