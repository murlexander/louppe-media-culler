import Foundation

/// Where a photo keeps its details and its preview, so that a camera on a cable sends those parts only.
/// A RAW of 87 MB has a preview of 5 MB, which takes a tenth of a second instead of three.
enum CameraFileLayout {
    enum Need: Int, Comparable {
        /// Everything ImageIO reads for dates, exposure and size.
        case details
        /// The picture Gallery and Grid show.
        case preview
        case whole
        static func < (a: Need, b: Need) -> Bool { a.rawValue < b.rawValue }
    }

    /// Formats whose results were compared with those of the whole file, one camera or more each.
    static let tiffFormats: Set<String> = ["nef", "arw", "dng", "rw2", "orf", "ori"]

    /// Reads the needed parts through `read`. False when only the whole file will do.
    static func load(_ need: Need, format: String, size: Int64, read: @escaping (Range<Int64>) throws -> Data) throws -> Bool {
        guard need != .whole else { return false }
        let file = Reader(size: size, read: read)
        switch format {
        case "raf": return try raf(need, file)
        case "jpg", "jpeg": return try need == .details && jpegHeader(at: 0, file) != nil
        case "cr3": return try cr3(need, file)
        case "heic", "heif", "hif": return try need == .details && heif(file)
        case let format where tiffFormats.contains(format): return try tiff(need, file)
        default: return false
        }
    }

    // MARK: Formats

    /// Fujifilm names its parts in a table: the preview (a JPEG with the Exif), then the sensor's details.
    private static func raf(_ need: Need, _ file: Reader) throws -> Bool {
        guard try file.bytes(0..<16)?.starts(with: Array("FUJIFILMCCD-RAW".utf8)) == true,
              let jpeg = try file.integer(at: 84, 4, little: false), let length = try file.integer(at: 88, 4, little: false),
              let header = try file.integer(at: 92, 4, little: false), let headerLength = try file.integer(at: 96, 4, little: false),
              let raw = try file.integer(at: 100, 4, little: false),
              length > 0, try jpegHeader(at: jpeg, file) != nil, try file.bytes(header..<header + headerLength) != nil,
              try file.bytes(raw..<min(raw + 65_536, file.size)) != nil else { return false }
        return try need == .details || file.bytes(jpeg..<jpeg + length) != nil
    }

    /// The preview alone. Nil when the table doesn't point at a JPEG.
    static func rafPreview(in url: URL) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let table = try? file.read(upToCount: 92), table.count == 92, table.starts(with: Array("FUJIFILMCCD-RAW".utf8)) else { return nil }
        func number(_ start: Int) -> Int { table[start..<start + 4].reduce(0) { $0 << 8 | Int($1) } }
        guard (try? file.seek(toOffset: UInt64(number(84)))) != nil, let jpeg = try? file.read(upToCount: number(88)),
              jpeg.count == number(88) else { return nil }
        return jpeg
    }

    /// The end of a JPEG's header: the pixels start there.
    private static func jpegHeader(at start: Int64, _ file: Reader) throws -> Int64? {
        guard try file.bytes(start..<start + 2)?.elementsEqual([0xff, 0xd8]) == true else { return nil }
        var position = start + 2
        for _ in 0..<512 {
            guard let marker = try file.bytes(position..<position + 4), marker[0] == 0xff else { return nil }
            if marker[1] == 0xff { position += 1; continue }
            let length = Int64(marker[2]) << 8 | Int64(marker[3])
            guard length >= 2, try file.bytes(position..<position + 2 + length) != nil else { return nil }
            position += 2 + length
            if marker[1] == 0xda { return position }
        }
        return nil
    }

    /// Canon's CR3 is a movie-like file: details first, then a full-size JPEG as the first track.
    private static func cr3(_ need: Need, _ file: Reader) throws -> Bool {
        guard let boxes = try boxesBeforeMedia(file), let movie = boxes.first(where: { $0.type == "moov" }) else { return false }
        let tracks = try children(of: movie.body, file).filter { $0.type == "trak" }.map { try sample(of: $0.body, file) }
        // The first track is the preview. A small one repeats the details, and ImageIO reads it.
        guard tracks.count >= 2, let preview = tracks[0] else { return false }
        for case let track? in tracks {
            let length = track.upperBound - track.lowerBound
            guard try file.bytes(track.lowerBound..<track.lowerBound + (length <= 512 << 10 ? length : 64 << 10)) != nil else { return false }
        }
        return try need == .details || file.bytes(preview) != nil
    }

    /// Where a CR3 keeps its lists of tags, by Canon's names for them, and its XMP. Nil for a file
    /// that is cut short or has parts a single photo doesn't, such as a burst in one file.
    static func canonDetails(size: Int64, read: @escaping (Range<Int64>) throws -> Data) throws -> (lists: [String: Range<Int64>], xmp: Range<Int64>)? {
        let file = Reader(size: size, read: read)
        func name(_ box: Box) throws -> [UInt8]? { try box.body.count < 16 ? nil : file.bytes(box.body.prefix(16)) }
        var movie: Range<Int64>?, xmp: Range<Int64>?, isWhole = false, position: Int64 = 0
        search: while let box = try box(at: position, end: size, file) {
            switch box.type {
            case "ftyp" where position == 0:
                guard try file.bytes(box.body.lowerBound..<box.body.lowerBound + 4)?.elementsEqual("crx ".utf8) == true else { return nil }
            case "moov" where movie == nil: movie = box.body
            case "uuid":
                switch try name(box) {
                case [0xbe, 0x7a, 0xcf, 0xcb, 0x97, 0xa9, 0x42, 0xe8, 0x9c, 0x71, 0x99, 0x94, 0x91, 0xe3, 0xaf, 0xac] where xmp == nil:
                    xmp = box.body.lowerBound + 16..<box.body.upperBound
                // The small preview.
                case [0xea, 0xf4, 0x2b, 0x5e, 0x1c, 0x98, 0x4b, 0x88, 0xb9, 0xfb, 0xb7, 0xdc, 0x40, 0x6e, 0x4d, 0x16]: break
                default: return nil
                }
            case "free": break
            case "mdat":
                isWhole = true
                break search
            default: return nil
            }
            position = box.body.upperBound
        }
        guard isWhole, let movie, let xmp, let details = try box(at: movie.lowerBound, end: movie.upperBound, file), details.type == "uuid",
              try name(details) == [0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0, 0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48] else { return nil }
        let lists = try children(of: details.body.lowerBound + 16..<details.body.upperBound, file)
        guard Set(lists.map(\.type)).count == lists.count else { return nil }
        return (Dictionary(uniqueKeysWithValues: lists.map { ($0.type, $0.body) }), xmp)
    }

    /// Where a track's only picture is.
    private static func sample(of track: Range<Int64>, _ file: Reader) throws -> Range<Int64>? {
        guard let table = try ["mdia", "minf", "stbl"].reduce(Optional(track), { body, name in
            try body.flatMap { try children(of: $0, file).first { $0.type == name }?.body }
        }) else { return nil }
        let entries = try children(of: table, file)
        guard let sizes = entries.first(where: { $0.type == "stsz" })?.body, let offsets = entries.first(where: { $0.type == "co64" })?.body,
              let fixed = try file.integer(at: sizes.lowerBound + 4, 4, little: false),
              let length = try fixed != 0 ? fixed : file.integer(at: sizes.lowerBound + 12, 4, little: false),
              let offset = try file.integer(at: offsets.lowerBound + 8, 8, little: false),
              length > 0, offset <= file.size - length else { return nil }
        return offset..<offset + length
    }

    /// HEIF lists its pictures before their pixels, and usually keeps the Exif and XMP among the pixels.
    private static func heif(_ file: Reader) throws -> Bool {
        guard let meta = try boxesBeforeMedia(file)?.first(where: { $0.type == "meta" })?.body else { return false }
        // This box starts with a version.
        let boxes = try children(of: meta.lowerBound + 4..<meta.upperBound, file)
        guard let items = boxes.first(where: { $0.type == "iinf" })?.body, let places = boxes.first(where: { $0.type == "iloc" })?.body,
              let itemsVersion = try file.integer(at: items.lowerBound, 1, little: false) else { return false }
        var facts: Set<Int64> = []
        for entry in try children(of: items.lowerBound + (itemsVersion == 0 ? 6 : 8)..<items.upperBound, file) where entry.type == "infe" {
            guard let version = try file.integer(at: entry.body.lowerBound, 1, little: false), version >= 2 else { return false }
            let width: Int64 = version == 2 ? 2 : 4, start = entry.body.lowerBound + 4
            guard let id = try file.integer(at: start, width, little: false), let kind = try file.bytes(start + width + 2..<start + width + 6) else { return false }
            if ["Exif", "mime"].contains(String(decoding: kind, as: UTF8.self)) { facts.insert(id) }
        }
        var position = places.lowerBound
        func next(_ width: Int64) throws -> Int64? {
            defer { position += width }
            return try width == 0 ? 0 : file.integer(at: position, width, little: false)
        }
        guard let version = try next(1), try next(3) != nil, let sizes = try next(2), let count = try next(version < 2 ? 2 : 4), count < 100_000 else { return false }
        for _ in 0..<count {
            guard let id = try next(version < 2 ? 2 : 4), let method = try version == 0 ? 0 : next(2), try next(2) != nil,
                  let base = try next(sizes >> 4 & 15), let parts = try next(2) else { return false }
            for _ in 0..<parts {
                guard try version == 0 || next(sizes & 15) != nil, let offset = try next(sizes >> 12 & 15), let length = try next(sizes >> 8 & 15) else { return false }
                guard facts.contains(id), method & 15 == 0 else { continue }
                guard length > 0, length <= 4 << 20, base + offset <= file.size - length,
                      try file.bytes(base + offset..<base + offset + length) != nil else { return false }
            }
        }
        return true
    }

    private struct Box { let type: String, body: Range<Int64> }

    /// Reads all boxes up to the pixels, whole.
    private static func boxesBeforeMedia(_ file: Reader) throws -> [Box]? {
        var boxes: [Box] = [], position: Int64 = 0
        while position + 8 <= file.size, boxes.count < 64 {
            guard let box = try box(at: position, end: file.size, file) else { return nil }
            if box.type == "mdat" { return boxes }
            guard try file.bytes(box.body) != nil else { return nil }
            boxes.append(box)
            position = box.body.upperBound
        }
        return nil
    }

    private static func children(of body: Range<Int64>, _ file: Reader) throws -> [Box] {
        var boxes: [Box] = [], position = body.lowerBound
        while position + 8 <= body.upperBound, let box = try box(at: position, end: body.upperBound, file) {
            boxes.append(box)
            position = box.body.upperBound
        }
        return boxes
    }

    private static func box(at position: Int64, end: Int64, _ file: Reader) throws -> Box? {
        guard var length = try file.integer(at: position, 4, little: false), let name = try file.bytes(position + 4..<position + 8) else { return nil }
        var header: Int64 = 8
        if length == 1 {
            guard let long = try file.integer(at: position + 8, 8, little: false) else { return nil }
            length = long
            header = 16
        } else if length == 0 { length = end - position }
        guard length >= header, length <= end - position else { return nil }
        return Box(type: String(decoding: name, as: UTF8.self), body: position + header..<position + length)
    }

    /// Most other RAW formats are TIFF files: lists of tags that point to values, previews and more lists.
    private static func tiff(_ need: Need, _ file: Reader) throws -> Bool {
        guard let order = try file.bytes(0..<4), order[0] == order[1], order[0] == 0x49 || order[0] == 0x4d else { return false }
        let little = order[0] == 0x49
        // Makers put more between the lists than the tags tell of. The first part of the file holds most of it.
        _ = try file.bytes(0..<min(file.size, 256 << 10))
        guard let first = try file.integer(at: 4, 4, little: little) else { return false }
        var lists = [first], seen: Set<Int64> = [], previews: [Range<Int64>] = []
        while let list = lists.popLast(), seen.count < 64 {
            guard list > 0, seen.insert(list).inserted else { continue }
            guard let count = try file.integer(at: list, 2, little: little), count > 0, count < 2_000,
                  try file.bytes(list..<list + 2 + count * 12 + 4) != nil else { return false }
            var values: [Int64: [Int64]] = [:]
            for index in 0..<count {
                let entry = list + 2 + index * 12
                guard let tag = try file.integer(at: entry, 2, little: little), let type = try file.integer(at: entry + 2, 2, little: little),
                      let number = try file.integer(at: entry + 4, 4, little: little) else { return false }
                let width: Int64 = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4][type] ?? 1
                let length = number * width
                guard let place = try length <= 4 ? entry + 8 : file.integer(at: entry + 8, 4, little: little), place + length <= file.size else { continue }
                // Panasonic keeps its preview in a tag of its own.
                if tag == 0x2e, length > 4 { previews.append(place..<place + length); continue }
                guard length <= 4 << 20, try file.bytes(place..<place + length) != nil else { continue }
                if [3, 4, 13].contains(type), number <= 16 {
                    values[tag] = try (0..<number).compactMap { try file.integer(at: place + $0 * width, width, little: little) }
                }
            }
            lists += (values[0x14a] ?? []) + (values[0x8769] ?? []) + (values[0x8825] ?? [])
            if let next = try file.integer(at: list + 2 + count * 12, 4, little: little) { lists.append(next) }
            if let offset = values[0x201]?.first, let length = values[0x202]?.first, length > 0 { previews.append(offset..<offset + length) }
            // A small picture without compression, which Nikon and others keep for the camera's own screen.
            if values[0x103]?.first == 1, let kind = values[0x106]?.first, kind <= 2 || kind == 6,
               let offsets = values[0x111], let lengths = values[0x117], offsets.count == lengths.count, lengths.reduce(0, +) <= 2 << 20 {
                previews += zip(offsets, lengths).filter { $0.1 > 0 }.map { $0..<$0 + $1 }
            }
            // A picture stored as one JPEG, unless it is the sensor's own.
            if values[0xfe]?.first != 0, let compression = values[0x103]?.first, [6, 7].contains(compression),
               let offsets = values[0x111], let lengths = values[0x117], offsets.count == 1, lengths.count == 1, lengths[0] > 0 {
                previews.append(offsets[0]..<offsets[0] + lengths[0])
            }
        }
        guard need == .preview else { return true }
        for preview in previews where preview.upperBound <= file.size {
            guard try file.bytes(preview) != nil else { return false }
        }
        return !previews.isEmpty
    }

    /// The JPEGs a Nikon RAW keeps for viewing, smallest first, and what they don't say themselves: how the photo
    /// is turned and its shape. Nil unless the camera recorded sRGB, because they name no color space either.
    static func nikonPreviews(size: Int64, read: @escaping (Range<Int64>) throws -> Data) throws -> (turn: UInt8, shape: Double, jpegs: [Range<Int64>])? {
        let file = Reader(size: size, read: read)
        func isLittle(at start: Int64) throws -> Bool? { try file.bytes(start..<start + 4).flatMap { [[0x49, 0x49, 42, 0]: true, [0x4d, 0x4d, 0, 42]: false][$0] } }
        /// How many values each tag of a list has, and the first one, or the place of several.
        func tags(at list: Int64, little: Bool) throws -> [Int64: (count: Int64, value: Int64)]? {
            guard let count = try file.integer(at: list, 2, little: little), let bytes = try file.bytes(list + 2..<list + 2 + count * 12) else { return nil }
            func number(_ start: Int, _ width: Int) -> Int64 {
                (0..<width).reduce(0) { $0 << 8 | Int64(bytes[start + (little ? width - 1 - $1 : $1)]) }
            }
            return Dictionary(stride(from: 0, to: bytes.count, by: 12).map { entry in
                (number(entry, 2), (number(entry + 4, 4), number(entry + 8, number(entry + 2, 2) == 3 ? 2 : 4)))
            }, uniquingKeysWith: { first, _ in first })
        }
        guard let little = try isLittle(at: 0), let first = try file.integer(at: 4, 4, little: little), let main = try tags(at: first, little: little),
              let turn = main[0x112]?.value, 1...8 ~= turn, let lists = main[0x14a], 1...16 ~= lists.count,
              let exif = try main[0x8769].flatMap({ try tags(at: $0.value, little: little) }), let notes = exif[0x927c]?.value,
              try file.bytes(notes..<notes + 6)?.elementsEqual("Nikon\0".utf8) == true, let notesLittle = try isLittle(at: notes + 10),
              let start = try file.integer(at: notes + 14, 4, little: notesLittle),
              try tags(at: notes + 10 + start, little: notesLittle)?[0x1e]?.value == 1 else { return nil }
        var shape: Double?, jpegs: [Range<Int64>] = []
        for index in 0..<lists.count {
            guard let list = try lists.count == 1 ? lists.value : file.integer(at: lists.value + index * 4, 4, little: little),
                  let picture = try tags(at: list, little: little) else { return nil }
            if let offset = picture[0x201]?.value, let length = picture[0x202]?.value {
                guard offset + length <= size else { return nil }
                jpegs.append(offset..<offset + length)
            } else if picture[0xfe]?.value == 0, let width = picture[0x100]?.value, let height = picture[0x101]?.value, height > 0 {
                shape = Double(width) / Double(height)
            }
        }
        return shape.map { (UInt8(turn), $0, jpegs.sorted { $0.count < $1.count }) }
    }

    private struct Reader {
        let size: Int64
        let read: (Range<Int64>) throws -> Data

        /// Nil outside the file.
        func bytes(_ range: Range<Int64>) throws -> [UInt8]? {
            guard range.lowerBound >= 0, range.upperBound <= size else { return nil }
            let data = try read(range)
            return Int64(data.count) == range.upperBound - range.lowerBound ? [UInt8](data) : nil
        }

        func integer(at offset: Int64, _ count: Int64, little: Bool) throws -> Int64? {
            guard let bytes = try bytes(offset..<offset + count) else { return nil }
            let value = (little ? bytes.reversed() : bytes).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return Int64(exactly: value)
        }
    }
}
