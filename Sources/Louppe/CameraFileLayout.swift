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
        case "heic", "heif", "hif": return try need == .details && boxesBeforeMedia(file) != nil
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
