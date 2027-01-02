import Darwin
import Foundation
import ImageIO

/// The scan's read of a JPEG that carries XMP or an IPTC block (APP13), as many
/// cameras' files and most exports do. ImageIO parses both behind process-wide
/// locks, so parallel readers queue for them. Without IPTC, as from a camera, the
/// XMP names no field the scan keeps, and the fields come from Exif itself. With
/// IPTC, ImageIO gets the header without both blocks, and only when they cannot
/// have changed the answer: it takes a field from XMP when Exif lacks it, so every
/// such field is in Exif or nowhere, and every IPTC or XMP date names Exif's moment.
///
/// A RAF's embedded JPEG and a JPEG XL's box hold the camera's Exif too. ImageIO
/// would hand the RAF to the system's RAW engine and open the JPEG XL's picture.
enum ShortJPEGHeader {
    /// Nil means "read the whole file", never "no metadata". A photo still on a camera isn't whole.
    static func properties(of url: URL, isWhole: Bool = true) -> [CFString: Any]? {
        let format = url.pathExtension.lowercased(), isJPEG = ["jpg", "jpeg", "jpe"].contains(format)
        guard isJPEG || isWhole && ["raf", "jxl"].contains(format) else { return nil }
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        func read(_ start: Int, _ count: Int) -> Data? {
            var data = Data(count: count)
            return data.withUnsafeMutableBytes { pread(file, $0.baseAddress, count, off_t(start)) } == count ? data : nil
        }
        switch format {
        case "jxl":
            guard let boxes = JPEGXLHeaderPreview.metadata(file: file), let own = ExifValues(tiff: boxes.exif),
                  own.xmp?.isEmpty == true, Header.namesNoField(boxes.xmp, besides: own) else { return nil }
            // ImageIO has no maker note here.
            return own.properties(zone: true, makerNote: false)
        case "raf":
            // Reading ahead would fetch the photo.
            _ = fcntl(file, F_RDAHEAD, 0)
            var status = stat()
            guard let start = read(0, 108), start.starts(with: Data("FUJIFILMCCD-RAW".utf8)), fstat(file, &status) == 0 else { return nil }
            func number(_ offset: Int) -> Int { start[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) } }
            // The RAW data comes last, so a file cut short lacks some of it.
            let jpeg = number(84), raw = number(100)
            guard raw > jpeg, raw + number(104) <= Int(status.st_size),
                  let header = Header(isEmbedded: true, read: { read(jpeg + $0, $1) }), !header.hasIPTC,
                  let own = header.exif, own.xmp?.isEmpty == true, own.make?.uppercased().hasPrefix("FUJI") == true else { return nil }
            // ImageIO leaves the zone out.
            return own.properties(zone: false, makerNote: true, needsLens: false)
        default:
            guard let header = Header(read: read) else { return nil }
            if isWhole, !header.hasIPTC, let own = header.exif, own.xmp?.isEmpty == true,
               let fields = own.properties(zone: true, makerNote: true) { return fields }
            return properties(from: header)
        }
    }

    /// How a RAF's photo is turned, from its preview's Exif. ImageIO takes the thumbnail's turn, and a
    /// camera writes the same one for both. Nil when they differ or one is missing.
    static func turn(ofPreview jpeg: Data) -> Int? {
        let start = [UInt8](jpeg.prefix(65_537))
        guard start.count > 12, start[..<4].elementsEqual([0xff, 0xd8, 0xff, 0xe1]), start[6..<12].elementsEqual("Exif\0\0".utf8) else { return nil }
        let exif = start[12..<max(12, min(start.count, 4 + Int(start[4]) << 8 + Int(start[5])))]
        guard let photo = Directory(bytes: { at, count in
            at >= 0 && count >= 0 && at + count <= exif.count ? exif[(12 + at)..<(12 + at + count)] : nil
        }), let thumbnail = photo.second, photo.type(0x0112) == 3, thumbnail.type(0x0112) == 3,
              let turn = photo.value(0x0112), turn == thumbnail.value(0x0112), 1...8 ~= turn else { return nil }
        return Int(turn)
    }

    private static func properties(from header: Header) -> [CFString: Any]? {
        guard let own = header.exif, own.hasScanFields,
              !header.xmpAddsText(to: own), header.everyDateMatches(own),
              let source = CGImageSourceCreateWithData(
                header.shortened as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              own.givesScanFields(of: props),
              // A date no calendar has makes the scan look further, where XMP may fill in.
              MetadataExtractor.captureDateEvidence(
                exif: props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff: [:])?.source == .exifOriginal
        else { return nil }
        return props
    }

    private struct Header {
        private static let xmpSignature = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        /// Parts of every name a field of the scan has in XMP, in lower case.
        private static let scanNames = ["date", "time", "make", "model", "lens", "fnumber", "aperture", "exposure", "shutter",
                                        "iso", "sensitivity", "gps", "latitude", "longitude"].map { Data($0.utf8) }

        private(set) var shortened = Data([0xff, 0xd8])
        private var iptc = Data()
        private var xmp = Data()
        private(set) var exif: ExifValues?
        private(set) var hasIPTC = false

        /// `read` gives the bytes from an offset, or nil without all of them. Nil for anything
        /// unusual, and for a whole JPEG with nothing to leave out before the scan.
        init?(isEmbedded: Bool = false, read: (Int, Int) -> Data?) {
            var segments: [(marker: UInt8, range: Range<Int>)] = []
            var position = 2
            guard read(0, 2) == Data([0xff, 0xd8]) else { return nil }
            repeat {
                guard segments.count < 256, let bytes = read(position, 4).map(Array.init), bytes[0] == 0xff, (0xc0...0xfe).contains(bytes[1]), !(0xd0...0xd9).contains(bytes[1])
                else { return nil }
                let end = position + 2 + Int(bytes[2]) << 8 + Int(bytes[3])
                segments.append((bytes[1], position..<end))
                position = end
            } while segments.last?.marker != 0xda
            guard segments.count(where: { $0.marker == 0xed }) <= 1 else { return nil }
            guard let data = read(0, position) else { return nil }
            var xmpBlocks = Set<Int>()
            for (marker, range) in segments {
                let segment = data[range], body = segment.dropFirst(4)
                if marker == 0xed { iptc = segment }
                guard marker == 0xe1 else { continue }
                if body.starts(with: Array("Exif\0".utf8)) {
                    guard exif == nil, let values = ExifValues(segment: segment) else { return nil }
                    exif = values
                } else if body.starts(with: Self.xmpSignature) {
                    let packet = body.dropFirst(Self.xmpSignature.count)
                    // The checks below look for names in the bytes. UTF-16, where a zero
                    // follows "<", and a declared entity can both hide one from them,
                    // not from ImageIO. Zeros alone pad a camera's artist name.
                    guard packet.range(of: Data([0x3c, 0])) == nil, packet.range(of: Data("<!".utf8)) == nil else { return nil }
                    xmp.append(packet)
                    xmpBlocks.insert(range.lowerBound)
                } else if !body.allSatisfy({ $0 == 0 }) {
                    // An X-T2 adds one of zeros. ImageIO reads some others as XMP, and extended XMP can split a name between two.
                    return nil
                }
            }
            // Which of Exif and XMP wins is known only for the ImageIO versions the tests
            // ran on. Exports accept that; other files take it only when XMP has no say.
            hasIPTC = iptc.range(of: Data("8BIM".utf8) + [4, 4]) != nil
            if !hasIPTC {
                guard let exif, Self.namesNoField(xmp, besides: exif) else { return nil }
            }
            // ImageIO adds a position in XMP to Exif's the same way without the
            // IPTC block, so XMP that has one stays.
            if xmpMentions("GPS") { xmpBlocks = [] }
            guard isEmbedded || !iptc.isEmpty || !xmpBlocks.isEmpty else { return nil }
            for (marker, range) in segments where marker != 0xed && !xmpBlocks.contains(range.lowerBound) {
                shortened.append(data[range])
            }
            shortened.append(contentsOf: [0xff, 0xd9])
        }

        /// Whether the packet has no say in any field of the scan. ImageIO's own JPEGs repeat Exif's
        /// moment and lens in it; those very values change nothing, and another one stays and is refused.
        static func namesNoField(_ xmp: Data, besides exif: ExifValues) -> Bool {
            guard !xmp.isEmpty else { return true }
            var rest = xmp
            if let date = exif.date?.split(separator: " "), date.count == 2 {
                let moment = date[0].replacingOccurrences(of: ":", with: "-") + "T" + date[1]
                for name in ["photoshop:DateCreated", "xmp:CreateDate", "xmp:ModifyDate"] {
                    if let same = rest.range(of: Data(" \(name)=\"\(moment)\"".utf8)) { rest.removeSubrange(same) }
                }
            }
            if let lens = exif.lens, let same = rest.range(of: Data(" aux:Lens=\"\(lens)\"".utf8)) { rest.removeSubrange(same) }
            // The scan reads neither.
            for name in ["aux:LensInfo", "aux:LensSerialNumber"] {
                if let start = rest.range(of: Data(" \(name)=\"".utf8)), let end = rest[start.upperBound...].firstIndex(of: 0x22) {
                    rest.removeSubrange(start.lowerBound...end)
                }
            }
            let lowercased = Data(rest.map { $0 | 0x20 })
            return scanNames.allSatisfy { lowercased.range(of: $0) == nil }
        }

        private func xmpMentions(_ name: String) -> Bool { xmp.range(of: Data(name.utf8)) != nil }

        /// ImageIO may take a text that Exif lacks from XMP. `everyDateMatches` covers a date's fraction.
        func xmpAddsText(to exif: ExifValues) -> Bool {
            exif.lens == nil && xmpMentions("Lens") || exif.make == nil && xmpMentions("Make")
                || exif.subsecond == nil && xmpMentions("SubsecTimeOriginal")
                || exif.offset == nil && xmpMentions("OffsetTimeOriginal")
        }

        /// Exif's date is "2026:06:28 22:19:40".
        func everyDateMatches(_ exif: ExifValues) -> Bool {
            let parts = exif.date?.split(separator: " ") ?? []
            guard exif.date?.utf8.count == 19, parts.count == 2 else { return false }
            let day = Data(parts[0].replacingOccurrences(of: ":", with: "").utf8)
            let time = Data(parts[1].replacingOccurrences(of: ":", with: "").utf8)
            // Date Created 2:55 and 2:60, Digital Creation 2:62 and 2:63. ImageIO reads a time
            // it can't use, a missing one or one with other bytes than ASCII, as midnight.
            func count(_ dataset: UInt8, where matches: (Data) -> Bool) -> Int? {
                let found = Self.values(after: Data([0x1c, 0x02, dataset]), in: iptc).map { rest in
                    rest.dropFirst(2).prefix(rest.prefix(2).reduce(0) { $0 << 8 | Int($1) })
                }
                return found.allSatisfy(matches) ? found.count : nil
            }
            func isDay(_ value: Data) -> Bool { value == day }
            func isTime(_ value: Data) -> Bool { value.starts(with: time) && value.allSatisfy { $0 < 0x80 } }
            guard let days = count(55, where: isDay), count(60, where: isTime) == days,
                  let digitalDays = count(62, where: isDay), count(63, where: isTime) == digitalDays else { return false }

            let moment = Data((parts[0].replacingOccurrences(of: ":", with: "-") + "T" + parts[1]).utf8)
            let fraction = exif.subsecond.map { Data(".\($0)".utf8) }
            return ["DateCreated", "DateTimeOriginal"].allSatisfy { name in
                Self.values(after: Data(name.utf8), in: xmp).allSatisfy { rest in
                    // `name="value"`, `<name>value</name>`; a closing tag has no value.
                    let value = rest.drop { $0 == 0x3d || $0 == 0x22 || $0 == 0x27 || $0 == 0x3e }
                    if rest.first == 0x3e, value.first.map({ $0 == 0x3c || $0 <= 0x20 }) ?? true {
                        return Self.isClosingTag(name, before: rest.startIndex, in: xmp)
                    }
                    guard value.starts(with: moment) else { return false }
                    var tail = value.dropFirst(moment.count)
                    if let fraction, tail.starts(with: fraction) { tail = tail.dropFirst(fraction.count) }
                    // Its end or its zone. "&#46;" would be another fraction.
                    return tail.first.map(Array("\"'<Z+-".utf8).contains) ?? false
                }
            }
        }

        private static func values(after name: Data, in data: Data) -> [Data] {
            var found: [Data] = [], start = data.startIndex
            while let range = data.range(of: name, in: start..<data.endIndex) {
                found.append(data[range.upperBound...])
                start = range.upperBound
            }
            return found
        }

        private static func isClosingTag(_ name: String, before end: Data.Index, in xmp: Data) -> Bool {
            let tag = xmp[..<(end - name.utf8.count)].suffix(40)
            guard let open = tag.lastIndex(of: 0x3c) else { return false }
            return tag[(open + 1)...].first == 0x2f
        }
    }
}

/// The scan's read of a RAW from Canon, Nikon, Sony or, as a DNG, a few others. ImageIO
/// hands a RAW to the system's RAW engine, which reads much more than the scan keeps.
/// The same values stand in the file's own Exif, so this reads only the places that hold them.
enum ShortRAWRead {
    /// The makers whose files were compared with ImageIO's read, by format.
    private static let makes = ["nef": ["NIKON"], "arw": ["SONY"], "cr2": ["CANON"], "cr3": ["CANON"],
                                "dng": ["APPLE", "GOOGLE", "LEICA", "SAMSUNG", "SIGMA"]]
    /// Parts of the XMP names whose value could differ from Exif's, in lower case.
    /// A camera's packet holds a rating and picture settings and names none.
    private static let scanNames = ["date", "subsec", "offsettime", "make", "model", "lens", "fnumber", "aperture",
                                    "exposuretime", "shutter", "isospeed", "sensitivity", "gps", "latitude", "longitude"].map { Data($0.utf8) }

    /// Nil means "read the whole file", never "no metadata".
    static func properties(of url: URL) -> [CFString: Any]? {
        let format = url.pathExtension.lowercased()
        guard let makes = makes[format] else { return nil }
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        // The places lie apart; reading ahead would fetch the photo between them.
        _ = fcntl(file, F_RDAHEAD, 0)
        var parts: [(start: Int, bytes: [UInt8])] = []
        func bytes(_ start: Int, _ count: Int) -> ArraySlice<UInt8>? {
            guard start >= 0, (0...(1 << 20)).contains(count) else { return nil }
            for part in parts where start >= part.start && start + count <= part.start + part.bytes.count {
                return part.bytes[(start - part.start)..<(start - part.start + count)]
            }
            guard parts.count < 16 else { return nil }
            let first = start & ~4095
            var read = [UInt8](repeating: 0, count: max(16_384, start - first + count))
            let length = pread(file, &read, read.count, off_t(first))
            guard length >= start - first + count else { return nil }
            read.removeLast(read.count - length)
            parts.append((first, read))
            return read[(start - first)..<(start - first + count)]
        }
        return withoutActuallyEscaping(bytes) { bytes in
            guard let (own, xmp) = format == "cr3" ? canon(file, bytes) : ShortJPEGHeader.ExifValues(bytes: bytes).flatMap({ own in own.xmp.map { (own, $0) } }),
                  let make = own.make?.uppercased(), makes.contains(where: make.hasPrefix), format != "dng" || !own.isRepeatedInMain,
                  let date = own.date, xmp.range(of: Data([0x3c, 0])) == nil, xmp.range(of: Data("<!".utf8)) == nil
            else { return nil }
            // The camera repeats Exif's moment here, some without the fraction. The same one changes nothing; another one stays and is refused.
            let parts = date.split(separator: " ")
            guard parts.count == 2 else { return nil }
            let moment = parts[0].replacingOccurrences(of: ":", with: "-") + "T" + parts[1]
            var names = xmp
            for part in ["", "." + (own.subsecond ?? "")] {
                if let same = names.range(of: Data("<xmp:CreateDate>\(moment)\(part)</xmp:CreateDate>".utf8)) { names.removeSubrange(same) }
            }
            let lowercased = Data(names.map { $0 | 0x20 })
            guard scanNames.allSatisfy({ lowercased.range(of: $0) == nil }) else { return nil }
            // ImageIO leaves out the zone and the maker note.
            return own.properties(zone: false, makerNote: false, needsLens: false, isCR3: format == "cr3")
        }
    }

    /// A CR3 keeps each list of tags as a TIFF file of its own, and its XMP beside them.
    private static func canon(_ file: Int32, _ bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) -> (ShortJPEGHeader.ExifValues, xmp: Data)? {
        var status = stat()
        guard fstat(file, &status) == 0,
              let places = try? CameraFileLayout.canonDetails(size: status.st_size, read: { bytes(Int($0.lowerBound), $0.count).map { Data($0) } ?? Data() }),
              let xmp = bytes(Int(places.xmp.lowerBound), places.xmp.count) else { return nil }
        func list(_ name: String) -> ShortJPEGHeader.Directory? {
            guard let place = places.lists[name] else { return nil }
            return ShortJPEGHeader.Directory { start, count in
                start >= 0 && count >= 0 && start + count <= place.count ? bytes(Int(place.lowerBound) + start, count) : nil
            }
        }
        guard let main = list("CMT1"), let exif = list("CMT2"), let gps = list("CMT4") else { return nil }
        return (ShortJPEGHeader.ExifValues(main: main, exif: exif, gps: gps), Data(xmp))
    }
}
