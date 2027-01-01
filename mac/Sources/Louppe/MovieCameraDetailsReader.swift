import Foundation

/// Reads what a camera wrote about a movie's first frame: a few small reads in
/// the header, and at most the first sample of a metadata track. Each length and
/// offset in the file is checked before use; damaged data gives nil.
///
/// Formats as ExifTool documents them: Fujifilm `MVTG`, Nikon `NCTG`, Panasonic
/// `PANA`, Canon `CNMN`, GoPro `GPMF` and `gpmd`, Apple and Android `mdta` keys,
/// Sony `NonRealTimeMeta` and `rtmd`, DJI `djmd`, AVCHD `MDPM`.
enum MovieCameraDetailsReader {
    private typealias Read = (Range<UInt64>) -> [UInt8]
    private static let window: UInt64 = 8_192
    private static let largestPart: UInt64 = 65_536
    private static let mostBytes = 1_048_576

    /// A few small reads near the movie's header. Nil when the file holds none of it;
    /// throws when it couldn't be read, so the two are never mistaken for each other.
    static func read(from url: URL, isCancelled: @escaping () -> Bool = { false }) throws -> MovieCameraDetails? {
        guard let file = CameraFolder.Bytes(url, isCancelled: isCancelled), let end = file.count else { throw CocoaError(.fileReadUnknown) }
        var hasFailed = false
        var total = 0, start: UInt64 = 0
        var held: [UInt8] = []
        // Headers lie close together, so one read serves several of them.
        func bytes(_ range: Range<UInt64>) -> [UInt8] {
            let range = range.clamped(to: 0..<end)
            guard !range.isEmpty, UInt64(range.count) <= largestPart else { return [] }
            if range.lowerBound < start || range.upperBound > start + UInt64(held.count) {
                let wanted = range.lowerBound..<min(end, max(range.upperBound, range.lowerBound + window))
                total += wanted.count
                guard total <= mostBytes, !isCancelled() else { return [] }
                held = file.read(wanted).map { [UInt8]($0) } ?? []
                if held.count < wanted.count { hasFailed = true }
                start = wanted.lowerBound
            }
            let first = Int(range.lowerBound - start)
            guard held.count >= first + range.count else { return [] }
            return Array(held[first..<(first + range.count)])
        }
        var details = MovieCameraDetails()
        if isTransportStream(bytes(0..<min(end, 200))) {
            avchd(bytes(0..<min(end, 32_768)), &details)
        } else if let movie = find("moov", 0..<end, bytes) {
            if !header(movie, &details, bytes) {
                if bytes(4..<12) == Array("ftypXAVC".utf8) { sonyText(0..<end, &details, bytes) }
                tracks(movie, &details, bytes)
            }
        }
        if isCancelled() { throw CancellationError() }
        if hasFailed { throw CocoaError(.fileReadUnknown) }
        return details == MovieCameraDetails() ? nil : details
    }

    // MARK: - Boxes

    private static func find(_ type: String, _ range: Range<UInt64>, _ bytes: Read) -> Range<UInt64>? {
        MovieUserDataLocation.find(type, in: range, bytes: bytes)
    }

    private static func find(path: [String], _ range: Range<UInt64>, _ bytes: Read) -> Range<UInt64>? {
        var range = range
        for type in path {
            guard let next = find(type, range, bytes) else { return nil }
            range = next
        }
        return range
    }

    /// The start of a box's contents, up to the size one part may have.
    private static func part(_ range: Range<UInt64>, from offset: UInt64 = 0, _ bytes: Read) -> [UInt8] {
        guard UInt64(range.count) > offset else { return [] }
        let first = range.lowerBound + offset
        return bytes(first..<min(range.upperBound, first + largestPart))
    }

    private static func integer(_ bytes: [UInt8], _ offset: Int, _ size: Int, little: Bool) -> Int? {
        guard offset >= 0, size <= 4, offset <= bytes.count - size else { return nil }
        let part = bytes[offset..<(offset + size)]
        return little ? part.reversed().reduce(0) { $0 << 8 | Int($1) } : part.reduce(0) { $0 << 8 | Int($1) }
    }

    private static func big(_ bytes: [UInt8], _ offset: Int, _ size: Int) -> Int? {
        integer(bytes, offset, size, little: false)
    }

    private static func text(_ bytes: some Sequence<UInt8>) -> String? {
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return text.isEmpty || text.utf8.count > 128 || text.contains("\u{FFFD}") ? nil : text
    }

    /// Cameras show fast speeds as 1/n. Formats that keep only a decimal get the same n.
    private static func shutter(_ seconds: Double) -> Double? {
        guard let value = MediaNumeric.shutterSpeed(seconds) else { return nil }
        return value < 0.25 ? MediaNumeric.shutterSpeed(1 / (1 / value).rounded()) : value
    }

    /// A lens as its range: 23mm f/2, 18-105mm f/3.5-5.6.
    private static func lens(_ values: [Double]) -> String? {
        guard values.count == 4, MediaNumeric.focalLength(values[0]) != nil,
              MediaNumeric.focalLength(values[1]) != nil, values[0] <= values[1] else { return nil }
        func span(_ low: Double, _ high: Double) -> String {
            low == high ? String(format: "%g", low) : String(format: "%g-%g", low, high)
        }
        let focal = span(values[0], values[1]) + "mm"
        guard MediaNumeric.aperture(values[2]) != nil, MediaNumeric.aperture(values[3]) != nil else { return focal }
        return focal + " f/" + span(values[2], values[3])
    }

    // MARK: - Movie header

    /// True when the header alone holds everything the camera wrote.
    private static func header(_ movie: Range<UInt64>, _ details: inout MovieCameraDetails, _ bytes: Read) -> Bool {
        if let userData = find("udta", movie, bytes) {
            if let box = find("MVTG", userData, bytes) {
                // An Exif directory without the file header before it.
                exif(part(box, from: 16, bytes), little: true, directory: 0, &details)
                return true
            }
            if let box = find(path: ["NCDT", "NCTG"], userData, bytes) {
                nikon(part(box, bytes), &details)
                return true
            }
            if let box = find("PANA", userData, bytes) {
                // A JPEG with Exif, where the model puts it.
                for offset: UInt64 in [0x4068, 0x4080, 0x10, 0x20_0080] {
                    let start = part(box, from: offset, bytes)
                    guard start.starts(with: [0xFF, 0xD8, 0xFF, 0xE1]), start.dropFirst(6).starts(with: Array("Exif\0\0".utf8)) else { continue }
                    let data = Array(start.dropFirst(12))
                    if data.starts(with: [0x49, 0x49, 42, 0]) {
                        exif(data, little: true, directory: integer(data, 4, 4, little: true), &details)
                    } else if data.starts(with: [0x4D, 0x4D, 0, 42]) {
                        exif(data, little: false, directory: integer(data, 4, 4, little: false), &details)
                    }
                    break
                }
                return true
            }
            if let box = find("CNMN", userData, bytes) {
                details.cameraModel = text(part(box, bytes))
                return true
            }
            if let box = find("GPMF", userData, bytes) {
                goPro(part(box, bytes), &details)
                return false
            }
        }
        if let box = find("meta", movie, bytes) {
            let values = keys(box, bytes)
            details.cameraModel = values["com.apple.quicktime.model"] ?? values["com.android.model"]
        }
        return false
    }

    /// The `mdta` keys with a text, by name.
    private static func keys(_ meta: Range<UInt64>, _ bytes: Read) -> [String: String] {
        // QuickTime's box starts with its parts, MP4's with a version.
        let isPlain = bytes(meta.lowerBound..<min(meta.upperBound, meta.lowerBound + 8)).dropFirst(4).elementsEqual(Array("hdlr".utf8))
        let inside = min(meta.upperBound, meta.lowerBound + (isPlain ? 0 : 4))..<meta.upperBound
        guard let keyBox = find("keys", inside, bytes), let listBox = find("ilst", inside, bytes) else { return [:] }
        let keys = part(keyBox, bytes), list = part(listBox, bytes)
        var names: [String] = []
        var index = 8
        while names.count < 128, let length = big(keys, index, 4), length >= 8, length <= keys.count - index {
            names.append(String(decoding: keys[(index + 8)..<(index + length)], as: UTF8.self))
            index += length
        }
        var values: [String: String] = [:]
        index = 0
        for _ in 0..<128 {
            guard let length = big(list, index, 4), length >= 8, length <= list.count - index,
                  let key = big(list, index + 4, 4) else { break }
            // One `data` box whose kind 1 is UTF-8.
            if names.indices.contains(key - 1), let size = big(list, index + 8, 4), size > 16, size <= length - 8,
               big(list, index + 16, 4) == 1, values[names[key - 1]] == nil {
                values[names[key - 1]] = text(list[(index + 24)..<(index + 8 + size)])
            }
            index += length
        }
        return values
    }

    // MARK: - Tracks

    private static func tracks(_ movie: Range<UInt64>, _ details: inout MovieCameraDetails, _ bytes: Read) {
        var rest = movie
        for _ in 0..<16 {
            guard let track = find("trak", rest, bytes) else { return }
            rest = track.upperBound..<movie.upperBound
            if let meta = find("meta", track, bytes), let lens = keys(meta, bytes)["com.apple.quicktime.camera.lens_model"] {
                details.lensModel = lens
                // Such as “iPhone 12 Pro back camera 4.2mm f/1.6”.
                if let focal = lens.split(separator: " ").suffix(2).first, focal.hasSuffix("mm") {
                    details.focalLength = MediaNumeric.focalLength(Double(focal.dropLast(2)))
                }
                return
            }
            guard let table = find(path: ["mdia", "minf", "stbl"], track, bytes),
                  let kinds = find("stsd", table, bytes) else { continue }
            switch String(decoding: part(kinds, bytes).dropFirst(12).prefix(4), as: UTF8.self) {
            case "rtmd": return sony(firstSample(table, bytes), &details)
            case "gpmd": return goPro(firstSample(table, bytes), &details)
            case "djmd": return dji(firstSample(table, bytes), &details)
            default: continue
            }
        }
    }

    private static func firstSample(_ table: Range<UInt64>, _ bytes: Read) -> [UInt8] {
        guard let sizes = find("stsz", table, bytes) else { return [] }
        let head = bytes(sizes.lowerBound..<min(sizes.upperBound, sizes.lowerBound + 16))
        guard let shared = big(head, 4, 4), let size = shared > 0 ? shared : big(head, 12, 4) else { return [] }
        let offset: UInt64
        if let box = find("stco", table, bytes), let value = big(bytes(box.lowerBound..<min(box.upperBound, box.lowerBound + 12)), 8, 4) {
            offset = UInt64(value)
        } else if let box = find("co64", table, bytes) {
            let head = bytes(box.lowerBound..<min(box.upperBound, box.lowerBound + 16))
            guard head.count == 16 else { return [] }
            offset = MovieUserDataLocation.number(head[8..<16])
        } else { return [] }
        guard size > 0, offset < UInt64(Int64.max) else { return [] }
        return bytes(offset..<(offset + min(UInt64(size), largestPart)))
    }

    // MARK: - Fujifilm and Panasonic

    private static func exif(_ data: [UInt8], little: Bool, directory: Int?, _ details: inout MovieCameraDetails) {
        let file = ExifTags(data: data, little: little, directory: directory)
        details.cameraModel = file.text(0x0110)
        let photo = ExifTags(data: data, little: little, directory: file.numbers(0x8769).first.map { Int($0) })
        details.shutterSpeed = MediaNumeric.shutterSpeed(photo.numbers(0x829A).first)
        details.aperture = MediaNumeric.aperture(photo.numbers(0x829D).first)
        // 65535 stands for any larger value.
        details.iso = MediaNumeric.iso(photo.numbers(0x8827).first { $0 < 65_535 })
        details.exposureCompensation = MediaNumeric.exposureCompensation(photo.numbers(0x9204).first)
        details.isWhiteBalanceAutomatic = photo.numbers(0xA403).first.map { $0 == 0 }
        let range = photo.numbers(0xA432)
        details.lensModel = photo.text(0xA434) ?? lens(range)
        // A prime's range is its focal length.
        details.focalLength = MediaNumeric.focalLength(photo.numbers(0x920A).first)
            ?? (range.count == 4 && range[0] == range[1] ? MediaNumeric.focalLength(range[0]) : nil)

        guard let note = photo.bytes(0x927C), note.starts(with: Array("FUJIFILM".utf8)) else { return }
        let noteData = Array(note)
        let fuji = ExifTags(data: noteData, little: true, directory: integer(noteData, 8, 4, little: true))
        // Automatic, and automatic with white or ambience priority.
        details.isWhiteBalanceAutomatic = fuji.numbers(0x1002).first.map { $0 <= 2 }
        switch fuji.numbers(0x3803).first {
        case 0x10: details.pictureProfile = "F-Log"
        case 0x20: details.pictureProfile = "HLG"
        case 0x30: details.pictureProfile = "F-Log2"
        default: break
        }
        let simulation = FujiFilmSimulationReader.makerNote(Data(note))
        details.filmSimulation = simulation == .notRecorded ? nil : simulation
    }

    /// One Exif directory. Its offsets count from the start of `data`.
    private struct ExifTags {
        let data: [UInt8]
        let little: Bool
        private var entries: [Int: Int] = [:]

        init(data: [UInt8], little: Bool, directory: Int?) {
            self.data = data
            self.little = little
            guard let start = directory, let count = number(start, 2), count <= 512 else { return }
            for index in 0..<count {
                let entry = start + 2 + index * 12
                guard entry <= data.count - 12, let tag = number(entry, 2) else { break }
                if entries[tag] == nil { entries[tag] = entry }
            }
        }

        private func number(_ offset: Int, _ size: Int) -> Int? {
            MovieCameraDetailsReader.integer(data, offset, size, little: little)
        }

        func bytes(_ tag: Int) -> ArraySlice<UInt8>? {
            guard let entry = entries[tag], let type = number(entry + 2, 2), let count = number(entry + 4, 4),
                  let unit = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8][type], count <= data.count else { return nil }
            let length = count * unit
            guard let start = length <= 4 ? entry + 8 : number(entry + 8, 4), start <= data.count - length else { return nil }
            return data[start..<(start + length)]
        }

        func text(_ tag: Int) -> String? { bytes(tag).flatMap { MovieCameraDetailsReader.text($0) } }

        /// Up to four numbers; a fraction without a denominator isn't one.
        func numbers(_ tag: Int) -> [Double] {
            guard let value = bytes(tag), let entry = entries[tag], let type = number(entry + 2, 2) else { return [] }
            let isSigned = type >= 9, size = type == 3 ? 2 : 4
            func one(_ offset: Int) -> Double? {
                number(offset, size).map { isSigned ? Double(Int32(truncatingIfNeeded: $0)) : Double($0) }
            }
            switch type {
            case 3, 4, 9: return stride(from: value.startIndex, to: value.endIndex, by: size).prefix(4).compactMap(one)
            case 5, 10: return stride(from: value.startIndex, to: value.endIndex, by: 8).prefix(4).compactMap {
                guard let top = one($0), let bottom = one($0 + 4), bottom != 0 else { return nil }
                return top / bottom
            }
            default: return []
            }
        }
    }

    // MARK: - Nikon

    /// Records of a tag, an Exif type, a count and the value.
    private static func nikon(_ data: [UInt8], _ details: inout MovieCameraDetails) {
        var index = 0
        while let tag = big(data, index, 4), let type = big(data, index + 4, 2), let count = big(data, index + 6, 2),
              let unit = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8][type], count * unit <= data.count - index - 8 {
            let value = index + 8
            index = value + count * unit
            let words = text(data[value..<index])
            func fraction(_ place: Int) -> Double? {
                guard type == 5 || type == 10, place < count, let top = big(data, value + place * 8, 4),
                      let bottom = big(data, value + place * 8 + 4, 4), bottom != 0 else { return nil }
                return type == 5 ? Double(top) / Double(bottom) : Double(Int32(truncatingIfNeeded: top)) / Double(Int32(truncatingIfNeeded: bottom))
            }
            switch tag {
            case 0x2: details.cameraModel = words
            case 0x110_829A: details.shutterSpeed = MediaNumeric.shutterSpeed(fraction(0))
            case 0x110_829D: details.aperture = MediaNumeric.aperture(fraction(0))
            case 0x110_9204: details.exposureCompensation = MediaNumeric.exposureCompensation(fraction(0))
            case 0x110_920A: details.focalLength = MediaNumeric.focalLength(fraction(0))
            case 0x110_A434: details.lensModel = words ?? details.lensModel
            case 0x110_A432, 0x200_0084:
                details.lensModel = details.lensModel ?? lens((0..<4).compactMap(fraction))
            case 0x200_0005: details.isWhiteBalanceAutomatic = words.map { $0.hasPrefix("AUTO") }
            case 0x200_0025 where count > 0 && data[value] > 0:
                // Twelfths of a stop.
                details.iso = MediaNumeric.iso((100 * pow(2, Double(data[value]) / 12 - 5)).rounded())
            default: break
            }
        }
    }

    // MARK: - GoPro

    /// Blocks of a name, a type, a size, a count and padded values. Type 0 holds blocks.
    private static func goPro(_ data: [UInt8], _ details: inout MovieCameraDetails) {
        var index = 0
        while let size = big(data, index + 5, 1), let count = big(data, index + 6, 2) {
            let name = String(decoding: data[index..<(index + 4)], as: UTF8.self), type = data[index + 4]
            let value = index + 8
            index = value
            if type == 0 { continue }
            guard size * count <= data.count - value else { return }
            index += (size * count + 3) / 4 * 4
            let words = type == UInt8(ascii: "c") ? text(data[value..<(value + size * count)]) : nil
            switch name {
            case "MINF": details.cameraModel = words
            case "PTEV": details.exposureCompensation = MediaNumeric.exposureCompensation(words.flatMap(Double.init))
            case "PTWB":
                // A fixed one reads 5500K; NATIVE leaves it to the editor.
                if words == "AUTO" { details.isWhiteBalanceAutomatic = true }
                if words?.hasSuffix("K") == true { details.isWhiteBalanceAutomatic = false }
            case "PTCL" where words == "FLAT": details.pictureProfile = "Flat"
            case "SHUT" where type == UInt8(ascii: "f") && details.shutterSpeed == nil:
                details.shutterSpeed = big(data, value, 4).flatMap { shutter(Double(Float(bitPattern: UInt32($0)))) }
            case "ISOE" where (size == 2 || size == 4) && count > 0 && details.iso == nil:
                details.iso = MediaNumeric.iso(big(data, value, size).map(Double.init))
            default: break
            }
        }
    }

    // MARK: - Sony

    private static func sonyText(_ file: Range<UInt64>, _ details: inout MovieCameraDetails, _ bytes: Read) {
        guard let meta = find("meta", file, bytes), meta.count > 4,
              let box = find("xml ", (meta.lowerBound + 4)..<meta.upperBound, bytes) else { return }
        let xml = String(decoding: part(box, from: 4, bytes), as: UTF8.self)
        func value(_ name: String, after mark: String) -> String? {
            guard let tag = xml.range(of: mark, options: .literal),
                  let close = xml.range(of: ">", options: .literal, range: tag.upperBound..<xml.endIndex),
                  let start = xml.range(of: " \(name)=\"", options: .literal, range: tag.upperBound..<close.lowerBound),
                  let end = xml.range(of: "\"", options: .literal, range: start.upperBound..<close.lowerBound) else { return nil }
            return text(xml[start.upperBound..<end.lowerBound].utf8)
        }
        details.cameraModel = value("modelName", after: "<Device")
        details.lensModel = value("modelName", after: "<Lens")
        // Ordinary video has no profile to name.
        switch value("value", after: "name=\"CaptureGammaEquation\"")?.lowercased() {
        case let curve? where curve.hasPrefix("s-log2"): details.pictureProfile = "S-Log2"
        case let curve? where curve.hasPrefix("s-log3"): details.pictureProfile = "S-Log3"
        case let curve? where curve.hasSuffix("hlg"): details.pictureProfile = "HLG"
        default: break
        }
    }

    /// Tags with a length, some inside plain containers.
    private static func sony(_ data: [UInt8], _ details: inout MovieCameraDetails) {
        guard var index = big(data, 0, 2) else { return }
        while let tag = big(data, index, 2), tag != 0, let size = big(data, index + 2, 2) {
            if tag == 0x060E { index += 16; continue } // A 16-byte label.
            index += 4
            if tag == 0x8300 { continue }
            guard size <= data.count - index else { return }
            switch (tag, size) {
            case (0x8000, 2):
                guard let raw = big(data, index, 2), (1..<65_535).contains(raw) else { break }
                details.aperture = MediaNumeric.aperture((pow(2, 8 - Double(raw) / 8_192) * 10).rounded() / 10)
            case (0x8109, 8):
                guard let top = big(data, index, 4), let bottom = big(data, index + 4, 4), bottom != 0 else { break }
                details.shutterSpeed = MediaNumeric.shutterSpeed(Double(top) / Double(bottom))
            case (0x810B, 2):
                details.iso = MediaNumeric.iso(big(data, index, 2).flatMap { $0 < 65_535 ? Double($0) : nil })
            case (0xE303, 1):
                // 255 may mean automatic or a preset; the rest are chosen by hand.
                if [1, 2, 4, 5, 6].contains(data[index]) { details.isWhiteBalanceAutomatic = false }
            default: break
            }
            index += size
        }
    }

    // MARK: - DJI

    /// Protocol Buffers whose field numbers differ per model. Only the two that
    /// real files confirmed are read: Mavic 3 and Air 3S.
    private static func dji(_ data: [UInt8], _ details: inout MovieCameraDetails) {
        func number(_ part: inout ArraySlice<UInt8>) -> UInt64? {
            var result: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard let byte = part.popFirst() else { return nil }
                result |= UInt64(byte & 0x7F) << UInt64(shift)
                if byte < 0x80 { return result }
            }
            return nil
        }
        func field(_ path: Int...) -> ArraySlice<UInt8>? {
            var part = data[...]
            search: for wanted in path {
                while let key = number(&part) {
                    let length: Int
                    switch key & 7 {
                    case 0:
                        guard number(&part) != nil else { return nil }
                        continue
                    case 1: length = 8
                    case 2:
                        guard let size = number(&part), size <= UInt64(part.count) else { return nil }
                        length = Int(size)
                    case 5: length = 4
                    default: return nil
                    }
                    guard length <= part.count else { return nil }
                    if key >> 3 == UInt64(wanted) {
                        part = part.prefix(length)
                        continue search
                    }
                    part = part.dropFirst(length)
                }
                return nil
            }
            return part
        }
        func fraction(_ part: ArraySlice<UInt8>?) -> Double? {
            guard var part, let top = number(&part), let bottom = number(&part), bottom > 0 else { return nil }
            return Double(top) / Double(bottom)
        }
        let layout = field(1, 1, 1).flatMap { text($0) }
        guard layout == "dvtm_wm260.proto" || layout == "dvtm_Air3s.proto" else { return }
        // Photos keep the maker apart: DJI FC9113, Hasselblad L2D-20c.
        if let name = field(2, 2, 1, 4).flatMap({ text($0) }) {
            details.cameraModel = ["DJI ", "Hasselblad "].first(where: name.hasPrefix).map { String(name.dropFirst($0.count)) } ?? name
        }
        details.shutterSpeed = MediaNumeric.shutterSpeed(fraction(field(3, 2, 10, 1)))
        details.aperture = MediaNumeric.aperture(fraction(field(3, 2, 11, 1)))
        if layout == "dvtm_wm260.proto", let value = field(3, 2, 9, 1), value.count == 4 {
            details.iso = MediaNumeric.iso(Double(Float(bitPattern: value.reversed().reduce(0) { $0 << 8 | UInt32($1) })))
        }
    }

    // MARK: - AVCHD

    private static func isTransportStream(_ start: [UInt8]) -> Bool {
        start.count == 200 && start[4] == 0x47 && start[196] == 0x47
    }

    /// The first picture's own note in the video stream: five-byte records after `MDPM`.
    private static func avchd(_ data: [UInt8], _ details: inout MovieCameraDetails) {
        var stream: [UInt8] = []
        var video: Int?
        for start in stride(from: 4, through: data.count - 188, by: 192) {
            guard data[start] == 0x47, let header = big(data, start + 1, 2), data[start + 3] & 0x10 != 0 else { continue }
            let hasExtra = data[start + 3] & 0x20 != 0
            let first = start + 4 + (hasExtra ? 1 + Int(data[start + 4]) : 0)
            guard first < start + 188 else { continue }
            let payload = data[first..<(start + 188)], streamID = header & 0x1FFF
            if video == nil, header & 0x4000 != 0, payload.starts(with: [0, 0, 1]), payload.count > 3, payload[first + 3] & 0xF0 == 0xE0 { video = streamID }
            if streamID == video { stream += payload }
        }
        let mark: [UInt8] = [0x17, 0xEE, 0x8C, 0x60, 0xF8, 0x4D, 0x11, 0xD9, 0x8C, 0xD6, 0x08, 0, 0x20, 0x0C, 0x9A, 0x66] + Array("MDPM".utf8)
        guard let found = stream.firstRange(of: mark) else { return }
        // H.264 puts a 3 after two zeros, then counts zeros anew. 255 records fit in the part kept.
        var note: [UInt8] = [], zeros = 0
        for byte in stream[found.upperBound...].prefix(2_048) {
            if byte == 3, zeros == 2 { zeros = 0; continue }
            zeros = byte == 0 ? zeros + 1 : 0
            note.append(byte)
        }
        guard let records = note.first else { return }
        var index = 1, last = -1, isSony = false
        var model: [UInt8] = []
        for _ in 0..<records {
            guard index <= note.count - 5, Int(note[index]) > last else { break }
            last = Int(note[index])
            let value = Array(note[(index + 1)..<(index + 5)])
            index += 5
            func fraction() -> Double? {
                guard let top = big(value, 0, 2), let bottom = big(value, 2, 2), bottom != 0 else { return nil }
                return Double(top) / Double(bottom)
            }
            switch last {
            case 0x70:
                let balance = value[2] >> 5
                if balance != 7 { details.isWhiteBalanceAutomatic = balance == 0 }
            case 0x7F:
                let ticks = Int(value[3] & 0x7F) << 8 | Int(value[2])
                if ticks != 0x7FFF { details.shutterSpeed = shutter(Double(ticks) / 28_125) }
            case 0xA0: details.shutterSpeed = MediaNumeric.shutterSpeed(fraction()) ?? details.shutterSpeed
            case 0xA1: details.aperture = MediaNumeric.aperture(fraction())
            case 0xA4:
                guard let top = big(value, 0, 2), let bottom = big(value, 2, 2), bottom != 0 else { break }
                details.exposureCompensation = MediaNumeric.exposureCompensation(
                    Double(Int16(truncatingIfNeeded: top)) / Double(Int16(truncatingIfNeeded: bottom)))
            case 0xE0: isSony = value[0] == 0x01 && value[1] == 0x08
            case 0xE4...0xE6 where isSony: model += value
            default: break
            }
        }
        details.cameraModel = text(model)
    }
}
