import Foundation
import ImageIO

extension ShortJPEGHeader {
    /// What Exif itself says. Whether ImageIO fills a gap from XMP depends on the
    /// IPTC block and its digest, so a field counts only when it comes from here.
    struct ExifValues {
        private let main: Directory
        private let exif: Directory
        private var gps: Directory?

        /// `segment` is a whole APP1: marker, length, "Exif" and two zeros, then TIFF.
        init?(segment: Data) {
            self.init(tiff: segment.dropFirst(10))
        }

        init?(tiff: Data) {
            let bytes = Array(tiff)
            self.init { start, count in
                start >= 0 && count >= 0 && start + count <= bytes.count ? bytes[start..<(start + count)] : nil
            }
        }

        init?(bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) {
            guard let main = Directory(bytes: bytes), let exif = main.directory(0x8769) else { return nil }
            (self.main, self.exif) = (main, exif)
            if main[0x8825] != nil { gps = main.directory(0x8825) ?? main.empty }
        }

        /// The three lists where each is a TIFF file of its own.
        init(main: Directory, exif: Directory, gps: Directory?) {
            (self.main, self.exif, self.gps) = (main, exif, gps)
        }

        var date: String? { exif.text(0x9003) }
        var subsecond: String? { exif.text(0x9291) }
        var offset: String? { exif.text(0x9011) }
        var lens: String? { exif.text(0xa434) }
        var make: String? { main.text(0x010f) }
        var camera: String? { main.text(0x0110) }
        var values: [(CFString, Double?)] {
            [(kCGImagePropertyExifFNumber, exif.value(0x829d)),
             (kCGImagePropertyExifExposureTime, exif.value(0x829a)),
             (kCGImagePropertyExifISOSpeedRatings, exif.value(0x8827))]
        }

        var hasScanFields: Bool { date != nil && camera != nil && values.allSatisfy { $0.1 != nil } }

        func givesScanFields(of props: [CFString: Any]) -> Bool {
            let merged = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            func isOwn(_ field: Any?, _ own: String?) -> Bool {
                (field as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == own
            }
            return isOwn(merged[kCGImagePropertyExifDateTimeOriginal], date)
                && isOwn(merged[kCGImagePropertyExifSubsecTimeOriginal], subsecond)
                && isOwn(merged[kCGImagePropertyExifOffsetTimeOriginal], offset)
                && isOwn(merged[kCGImagePropertyExifLensModel], lens)
                && isOwn(tiff[kCGImagePropertyTIFFMake], make)
                && isOwn(tiff[kCGImagePropertyTIFFModel], camera)
                && values.allSatisfy { key, own in
                    guard let own, let field = (merged[key] as? [NSNumber])?.first ?? merged[key] as? NSNumber
                    else { return false }
                    return abs(field.doubleValue - own) <= own * 1e-6
                }
        }

        /// Spaces around the camera or lens name, which ImageIO keeps in a RAW's.
        var hasPaddedNames: Bool {
            main.text(0x0110, trimmed: false) != camera || exif.text(0xa434, trimmed: false) != lens
        }

        /// The scan's fields under ImageIO's names, for a file where only Exif holds them.
        /// Nil unless all are there and plain. Without `needsLens`, a camera that names no lens is fine.
        func properties(zone: Bool, makerNote: Bool, needsLens: Bool = true, isCR3: Bool = false) -> [CFString: Any]? {
            guard let make, let camera, let date, let position, !hasPaddedNames, main[0x83bb] == nil,
                  lens != nil || !needsLens && namesNoLens else { return nil }
            var fields: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: date]
            // ImageIO gives an empty name in a CR3 only.
            fields[kCGImagePropertyExifLensModel] = lens ?? (isCR3 && exif[0xa434] != nil ? "" : nil)
            fields[kCGImagePropertyExifSubsecTimeOriginal] = subsecond
            if zone { fields[kCGImagePropertyExifOffsetTimeOriginal] = offset }
            if makerNote, make.uppercased().hasPrefix("FUJI") {
                guard let note = exif.block(0x927c) else { return nil }
                fields[kCGImagePropertyExifMakerNote] = note
            }
            // ImageIO passes over an ISO of another type than Exif's.
            for (tag, type) in [(0x829d, 5), (0x829a, 5), (0x8827, 3)] {
                guard exif.type(tag) == type else { return nil }
            }
            for (key, value) in values {
                // Exif has no room for a higher ISO here and says 65535. Canon then puts it in the recommended index.
                if isCR3, value == 65_535 { fields[key] = exif.value(0x8832); continue }
                guard let value, value < 65_535 else { return nil }
                fields[key] = value
            }
            // A date no calendar has makes the scan look further.
            guard MetadataExtractor.captureDateEvidence(exif: fields, tiff: [:])?.source == .exifOriginal else { return nil }
            return [kCGImagePropertyExifDictionary: fields, kCGImagePropertyGPSDictionary: position,
                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: make, kCGImagePropertyTIFFModel: camera] as [CFString: Any]]
        }

        /// No lens tag, or one of zeros.
        private var namesNoLens: Bool {
            guard let entry = exif[0xa434] else { return true }
            guard exif.type(0xa434) == 2, let count = exif.count(0xa434),
                  let start = count <= 4 ? entry.lowerBound + 8 : exif.offset(0xa434) else { return false }
            return exif.bytes(start, count)?.allSatisfy { $0 == 0 } ?? false
        }

        /// Whether the first list repeats what the Exif list says.
        var isRepeatedInMain: Bool { [0x829a, 0x829d, 0x8827, 0x9003, 0xa434].contains { main[$0] != nil } }

        /// The XMP inside Exif, empty when there is none.
        var xmp: Data? { main.block(0x02bc) }

        /// ImageIO's names and values for the position. Empty without a GPS block, nil for one that isn't plain.
        var position: [CFString: Any]? {
            guard let gps else { return [:] }
            func degrees(_ tag: Int) -> Double? {
                guard gps.type(tag) == 5, gps.count(tag) == 3, let start = gps.offset(tag) else { return nil }
                var parts: [Double] = []
                for index in 0..<3 {
                    guard let top = gps.number(at: start + index * 8, size: 4),
                          let bottom = gps.number(at: start + index * 8 + 4, size: 4), bottom > 0 else { return nil }
                    parts.append(Double(top) / Double(bottom))
                }
                return parts[0] + (parts[1] + parts[2] / 60) / 60
            }
            // The camera had no fix.
            if !gps.entries.isEmpty, (1...4).allSatisfy({ gps[$0] == nil }) { return [:] }
            guard let latitude = degrees(2), let north = gps.text(1), ["N", "S"].contains(north),
                  let longitude = degrees(4), let east = gps.text(3), ["E", "W"].contains(east) else { return nil }
            var found: [CFString: Any] = [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: north,
                                          kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: east]
            if gps[9] != nil {
                guard let status = gps.text(9) else { return nil }
                found[kCGImagePropertyGPSStatus] = status
            }
            return found
        }
    }

    /// One list of tags in a TIFF, whose offsets count from the TIFF's start.
    struct Directory {
        /// The bytes from an offset, as many as asked for, or nil.
        let bytes: (Int, Int) -> ArraySlice<UInt8>?
        private let isLittleEndian: Bool
        /// Where each tag's 12 bytes are.
        private(set) var entries: [Int: Range<Int>] = [:]

        /// The first list.
        init?(bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) {
            guard let order = bytes(0, 8)?.first, bytes(1, 1)?.first == order, order == 0x49 || order == 0x4d else { return nil }
            (self.bytes, isLittleEndian) = (bytes, order == 0x49)
            guard let start = number(at: 4, size: 4), let entries = entries(at: start) else { return nil }
            self.entries = entries
        }

        /// The list a tag of this one points to.
        func directory(_ tag: Int) -> Directory? {
            var other = self
            guard let start = offset(tag), let entries = entries(at: start) else { return nil }
            other.entries = entries
            return other
        }

        /// The list after the first one, which describes the thumbnail.
        var second: Directory? {
            var other = self
            guard let first = number(at: 4, size: 4), let count = number(at: first, size: 2),
                  let start = number(at: first + 2 + count * 12, size: 4), start > 0, let entries = entries(at: start) else { return nil }
            other.entries = entries
            return other
        }

        var empty: Directory {
            var other = self
            other.entries = [:]
            return other
        }

        subscript(_ tag: Int) -> Range<Int>? { entries[tag] }
        func type(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 2, size: 2) } }
        func count(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 4, size: 4) } }
        func offset(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 8, size: 4) } }

        func number(at offset: Int, size: Int) -> Int? {
            guard let part = bytes(offset, size) else { return nil }
            return (isLittleEndian ? Array(part.reversed()) : Array(part)).reduce(0) { $0 << 8 | Int($1) }
        }

        /// The 12-byte entries of one directory by tag.
        private func entries(at start: Int) -> [Int: Range<Int>]? {
            guard let count = number(at: start, size: 2), bytes(start, 2 + count * 12) != nil else { return nil }
            var found: [Int: Range<Int>] = [:]
            for index in 0..<count {
                let entry = start + 2 + index * 12
                guard let tag = number(at: entry, size: 2) else { return nil }
                guard found.updateValue(entry..<(entry + 12), forKey: tag) == nil else { return nil }
            }
            return found
        }

        /// The bytes of a block, empty when there is none.
        func block(_ tag: Int) -> Data? {
            guard entries[tag] != nil else { return Data() }
            guard let type = type(tag), [1, 2, 7].contains(type), let count = count(tag), (5...(1 << 20)).contains(count),
                  let start = offset(tag) else { return nil }
            return bytes(start, count).map { Data($0) }
        }

        /// Nil when blank.
        func text(_ tag: Int, trimmed: Bool = true) -> String? {
            guard let entry = entries[tag], type(tag) == 2, let count = count(tag),
                  let start = count <= 4 ? entry.lowerBound + 8 : offset(tag),
                  let part = bytes(start, count), let text = String(bytes: part.prefix { $0 != 0 }, encoding: .utf8)
            else { return nil }
            let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? nil : trimmed ? plain : text
        }

        /// One positive short, long or rational. For any other count ImageIO prefers XMP's value.
        func value(_ tag: Int) -> Double? {
            guard let entry = entries[tag], let type = type(tag), count(tag) == 1 else { return nil }
            var value: Double?
            switch type {
            case 3: value = number(at: entry.lowerBound + 8, size: 2).map(Double.init)
            case 4: value = offset(tag).map(Double.init)
            case 5:
                guard let start = offset(tag), let top = number(at: start, size: 4),
                      let bottom = number(at: start + 4, size: 4), bottom > 0
                else { return nil }
                value = Double(top) / Double(bottom)
            default: break
            }
            return value.flatMap { $0 > 0 ? $0 : nil }
        }
    }
}
