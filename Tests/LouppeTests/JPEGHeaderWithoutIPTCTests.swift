import CryptoKit
import ImageIO
import XCTest
@testable import Louppe

/// The scan reads a JPEG without its IPTC block only when that cannot change a field.
final class JPEGHeaderWithoutIPTCTests: XCTestCase {
    private static let exifDate = "2026:06:28 22:19:40"
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("JPEGHeaderWithoutIPTC-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// Every field the scan keeps, from both reads. Returns whether the short read was used.
    @discardableResult
    private func assertSameFields(_ url: URL, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        let full = MetadataExtractor.scanInfo(for: url, properties: try XCTUnwrap(MetadataExtractor.fullProperties(of: url), message))
        XCTAssertEqual(String(describing: MetadataExtractor.scanInfo(for: url)), String(describing: full), message, file: file, line: line)
        return JPEGHeaderWithoutIPTC.properties(of: url) != nil
    }

    // MARK: Built blocks

    func testMatchingDatesUseTheShortReadAndConflictsTheFullOne() throws {
        let equalIPTC = iptc([(55, "20260628"), (60, "221940+0200"), (62, "20260628"), (63, "221940+0200")])
        let equalXMP = xmp(#"photoshop:DateCreated="2026-06-28T22:19:40Z""#)
        let accepted: [(String, [Data])] = [
            ("equal dates", [equalIPTC, equalXMP]),
            ("no IPTC date", [iptc([(80, "Someone")])]),
            ("equal fraction", [equalIPTC, xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65+02:00""#)]),
            ("equal element", [equalIPTC, xmp("", body: "<exif:DateTimeOriginal>2026-06-28T22:19:40</exif:DateTimeOriginal>")]),
        ]
        for (name, blocks) in accepted {
            XCTAssertTrue(try assertSameFields(jpeg(name, blocks: blocks), name), "\(name) needs no full read")
        }
        let rejected: [(String, [Data])] = [
            ("no IPTC block", [equalXMP]),
            ("other IPTC date", [iptc([(55, "20030303"), (60, "030303+0900")])]),
            ("IPTC day without a time", [iptc([(55, "20260628")])]),
            ("other digital date", [iptc([(55, "20260628"), (60, "221940+0200"), (62, "20040404"), (63, "040404+0900")])]),
            ("other XMP date", [equalIPTC, xmp(#"photoshop:DateCreated="2001-02-03T04:05:06+09:00""#)]),
            ("XMP day only", [equalIPTC, xmp(#"photoshop:DateCreated="2026-06-28""#)]),
            ("other XMP original", [equalIPTC, xmp("", body: "<exif:DateTimeOriginal>2002-02-03T04:05:06</exif:DateTimeOriginal>")]),
            ("other fraction", [equalIPTC, xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.651""#)]),
            ("two IPTC blocks", [equalIPTC, equalIPTC]),
        ]
        for (name, blocks) in rejected {
            XCTAssertFalse(try assertSameFields(jpeg(name, blocks: blocks), name), "\(name) needs the full read")
        }
    }

    func testAMissingFieldUsesTheFullRead() throws {
        let blocks = [iptc([(55, "20260628"), (60, "221940+0200")]),
                      xmp(#"photoshop:DateCreated="2026-06-28T22:19:40" tiff:Model="From XMP" exifEX:LensModel="From XMP" exif:FNumber="9/1" exif:ExposureTime="1/9""#)]
        for key in [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifLensModel, kCGImagePropertyExifFNumber,
                    kCGImagePropertyExifExposureTime, kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyTIFFModel] {
            let used = try assertSameFields(jpeg("without \(key)", without: key, blocks: blocks), "without \(key)")
            XCTAssertFalse(used && key == kCGImagePropertyExifDateTimeOriginal, "\(key)")
        }
        // Without an Exif fraction, whether ImageIO takes XMP's depends on the block.
        let fraction = [blocks[0], xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65""#)]
        XCTAssertFalse(try assertSameFields(
            jpeg("no fraction", without: kCGImagePropertyExifSubsecTimeOriginal, blocks: fraction), "no Exif fraction"))
    }

    /// With a digest that doesn't match, ImageIO fills Exif's gaps from XMP only without the IPTC block.
    func testXMPNeverStandsInForExif() throws {
        let dates = [(UInt8(55), "20260628"), (60, "221940+0200")]
        let blankFraction = try jpeg("blank fraction", blank: [0x9291], blocks: [
            iptc(dates, digest: .wrong), xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65""#)])
        XCTAssertFalse(try assertSameFields(blankFraction, "blank Exif fraction, fraction in XMP"))
        XCTAssertEqual(MetadataExtractor.scanInfo(for: blankFraction).captureDateEvidence?.subsecondDigits, nil)
        let malformedDate = try jpeg("malformed date", malformed: [0x9003], digitized: "2026:06:28 22:19:39", blocks: [
            iptc([(80, "Someone")], digest: .wrong), xmp("", body: "<exif:DateTimeOriginal>2026-06-28T22:19:40</exif:DateTimeOriginal>")])
        XCTAssertFalse(try assertSameFields(malformedDate, "malformed Exif date, date in XMP"))
        XCTAssertEqual(MetadataExtractor.scanInfo(for: malformedDate).captureDateEvidence?.source, .exifDigitized)
    }

    func testAnImpossibleExifDateUsesTheFullRead() throws {
        for date in ["0000:00:00 00:00:00", "2026:13:41 25:61:61"] {
            let url = try jpeg("impossible date", date: date, blocks: [
                iptc([(80, "Someone")], digest: .wrong), xmp(#"xmp:CreateDate="2001-02-03T04:05:06" exif:DateTimeDigitized="2001-02-03T04:05:06""#)])
            XCTAssertFalse(try assertSameFields(url, date), date)
        }
    }

    /// Every gap in Exif with every XMP and IPTC block that could fill it.
    func testNoCombinationOfBlocksChangesAField() throws {
        let keys: [(String, CFString)] = [
            ("fraction", kCGImagePropertyExifSubsecTimeOriginal), ("offset", kCGImagePropertyExifOffsetTimeOriginal),
            ("lens", kCGImagePropertyExifLensModel), ("aperture", kCGImagePropertyExifFNumber),
            ("shutter", kCGImagePropertyExifExposureTime), ("ISO", kCGImagePropertyExifISOSpeedRatings),
            ("camera", kCGImagePropertyTIFFModel), ("make", kCGImagePropertyTIFFMake), ("date", kCGImagePropertyExifDateTimeOriginal)]
        var headers: [(String, (String, [Data]) throws -> URL)] = [("complete", { try self.jpeg($0, blocks: $1) })]
        for (name, key) in keys { headers.append(("no \(name)", { try self.jpeg($0, without: key, blocks: $1) })) }
        for (name, tag) in [("fraction", UInt16(0x9291)), ("offset", 0x9011), ("lens", 0xa434), ("camera", 0x0110), ("date", 0x9003)] {
            headers.append(("blank \(name)", { try self.jpeg($0, blank: [tag], blocks: $1) }))
            headers.append(("malformed \(name)", { try self.jpeg($0, malformed: [tag], digitized: "2026:06:28 22:19:39", blocks: $1) }))
        }
        for date in ["0000:00:00 00:00:00", "2026:13:41 25:61:61"] {
            headers.append(("date \(date)", { try self.jpeg($0, date: date, digitized: "2026:06:28 22:19:39", blocks: $1) }))
        }
        let xmps: [(String, Data?)] = [
            ("no XMP", nil), ("same moment", xmp(#"photoshop:DateCreated="2026-06-28T22:19:40""#)),
            ("fraction and zone", xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65+02:00""#)),
            ("other zone", xmp(#"photoshop:DateCreated="2026-06-28T22:19:40-05:00""#)),
            ("original", xmp("", body: "<exif:DateTimeOriginal>2026-06-28T22:19:40.65+09:00</exif:DateTimeOriginal>")),
            ("fields", xmp(#"tiff:Make="FUJI XMP" tiff:Model="XMP" exifEX:LensModel="XMP" aux:Lens="XMP" exif:FNumber="9/1" exif:ExposureTime="1/9""#,
                           body: "<exif:ISOSpeedRatings><rdf:Seq><rdf:li>999</rdf:li></rdf:Seq></exif:ISOSpeedRatings>")),
            ("time tags", xmp(#"exif:SubsecTimeOriginal="77" exif:SubSecTimeOriginal="77" exif:OffsetTimeOriginal="+09:00" exifEX:OffsetTimeOriginal="+09:00""#))]
        let iptcs: [(String, [(UInt8, String)])] = [
            ("zone", [(55, "20260628"), (60, "221940+0200")]), ("other zone", [(55, "20260628"), (60, "221940+0900")]),
            ("no zone", [(55, "20260628"), (60, "221940")]), ("no date", [(80, "Someone")])]
        var short = 0
        for (header, make) in headers { for (xmpName, xmpBlock) in xmps { for (iptcName, datasets) in iptcs {
            for digest in [Digest.none, .right, .wrong] {
                let name = "\(header), XMP \(xmpName), IPTC \(iptcName), digest \(digest)"
                if try assertSameFields(make("case", [iptc(datasets, digest: digest)] + [xmpBlock].compactMap { $0 }), name) { short += 1 }
            }
        } } }
        XCTAssertGreaterThan(short, 100)
    }

    /// Every way Exif can hold a position, whole or not, with every position XMP can add.
    func testNoCombinationOfBlocksChangesTheLocation() throws {
        let whole: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 12.25, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 34.5, kCGImagePropertyGPSLongitudeRef: "W"]
        func gps(without missing: CFString..., adding extra: [CFString: Any] = [:]) -> [CFString: Any] {
            whole.filter { !missing.contains($0.key) }.merging(extra) { $1 }
        }
        let latitude = kCGImagePropertyGPSLatitude, latitudeRef = kCGImagePropertyGPSLatitudeRef
        let longitude = kCGImagePropertyGPSLongitude, longitudeRef = kCGImagePropertyGPSLongitudeRef
        typealias Edit = (tag: UInt16, bytes: [UInt8])
        let headers: [(String, [CFString: Any], [Edit])] = [
            ("no GPS", [:], []), ("whole", whole, []),
            ("status A", gps(adding: [kCGImagePropertyGPSStatus: "A"]), []),
            ("void", gps(adding: [kCGImagePropertyGPSStatus: "V"]), []),
            ("no longitude", gps(without: longitude, longitudeRef), []), ("no latitude", gps(without: latitude, latitudeRef), []),
            ("no longitude value", gps(without: longitude), []),
            ("no references", gps(without: latitudeRef, longitudeRef), []),
            ("no latitude reference", gps(without: latitudeRef), []), ("no longitude reference", gps(without: longitudeRef), []),
            ("references only", gps(without: latitude, longitude), []),
            ("altitude only", [kCGImagePropertyGPSAltitude: 20, kCGImagePropertyGPSAltitudeRef: 0], []),
            ("zero", gps(adding: [latitude: 0, longitude: 0]), []),
            ("blank reference", whole, [(1, [0x20])]), ("unknown reference", whole, [(3, [0x3f])]),
            ("no denominator", whole, [(2, [0, 0, 0, 12, 0, 0, 0, 0])]),
            ("out of range", whole, [(2, [0, 0, 0, 99, 0, 0, 0, 1])]),
            ("one-letter status", gps(adding: [kCGImagePropertyGPSStatus: "A"]), [(9, [0x20])]),
        ]
        let equal = #"exif:GPSLatitude="12,15.0000N" exif:GPSLongitude="34,30.0000W""#
        let other = #"exif:GPSLatitude="50,30.0000S" exif:GPSLongitude="60,6.0000E""#
        let xmps: [(String, Data?)] = [
            ("no XMP", nil), ("no position", xmp(#"photoshop:DateCreated="2026-06-28T22:19:40""#)),
            ("equal", xmp(equal)), ("other", xmp(other)), ("seconds", xmp(#"exif:GPSLatitude="50,30,15S" exif:GPSLongitude="60,6,15E""#)),
            ("latitude", xmp(#"exif:GPSLatitude="50,30.0000S""#)), ("longitude", xmp(#"exif:GPSLongitude="60,6.0000E""#)),
            ("elements", xmp("", body: "<exif:GPSLatitude>50,30.0000S</exif:GPSLatitude><exif:GPSLongitude>60,6.0000E</exif:GPSLongitude>")),
            ("equal, void", xmp(equal + #" exif:GPSStatus="V""#)), ("other, void", xmp(other + #" exif:GPSStatus="V""#)),
            ("void only", xmp(#"exif:GPSStatus="V""#)),
            ("references", xmp(#"exif:GPSLatitudeRef="S" exif:GPSLongitudeRef="E""#)),
            ("place shown", xmp(#"xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/""#, body: """
                <Iptc4xmpExt:LocationShown><rdf:Bag><rdf:li rdf:parseType="Resource"><exif:GPSLatitude>50,30.0000S</exif:GPSLatitude>\
                <exif:GPSLongitude>60,6.0000E</exif:GPSLongitude></rdf:li></rdf:Bag></Iptc4xmpExt:LocationShown>
                """)),
        ]
        // ImageIO adds XMP's position to Exif's with or without the IPTC block,
        // so the short read needs no rule for it and always applies here.
        func position(_ properties: [CFString: Any]?) -> NSDictionary? {
            properties?[kCGImagePropertyGPSDictionary] as? NSDictionary
        }
        for (header, gps, edits) in headers { for (xmpName, xmpBlock) in xmps { for dated in [true, false] {
            for digest in [Digest.none, .right, .wrong] { for xmpFirst in [false, true] where !xmpFirst || xmpBlock != nil {
                let block = iptc(dated ? [(55, "20260628"), (60, "221940+0200")] : [(80, "Someone")], digest: digest)
                let blocks = [block] + [xmpBlock].compactMap { $0 }
                let url = try jpeg("case", gps: gps, blocks: xmpFirst ? blocks.reversed() : blocks)
                try overwriteGPS(edits, in: url)
                let name = "GPS \(header), XMP \(xmpName)\(xmpFirst ? " first" : ""), IPTC \(dated ? "dated" : "no date"), digest \(digest)"
                XCTAssertTrue(try assertSameFields(url, name), name)
                XCTAssertEqual(position(JPEGHeaderWithoutIPTC.properties(of: url)), position(MetadataExtractor.fullProperties(of: url)), name)
            } }
        } } }
    }

    func testAnExportWithoutALensNameNeedsNoFullRead() throws {
        let block = iptc([(55, "20260628"), (60, "221940+0200")])
        XCTAssertTrue(try assertSameFields(jpeg("no lens", without: kCGImagePropertyExifLensModel, blocks: [block]), "no lens"))
        XCTAssertFalse(try assertSameFields(jpeg("XMP lens", without: kCGImagePropertyExifLensModel, blocks: [
            block, xmp(#"aux:Lens="From XMP""#)]), "lens in XMP"))
    }

    func testBrokenHeadersFallBack() throws {
        let whole = try Data(contentsOf: jpeg("whole", blocks: [iptc([(55, "20260628"), (60, "221940+0200")])]))
        let block = try XCTUnwrap(whole.range(of: Data([0xff, 0xed])))
        var longBlock = whole
        longBlock.replaceSubrange(block.upperBound..<(block.upperBound + 2), with: [0xff, 0xff])
        for (name, data) in [("cut", whole.prefix(block.upperBound + 10)), ("long", longBlock), ("empty", Data()), ("text", Data("not a photo".utf8))] {
            let url = folder.appendingPathComponent("\(name).jpg")
            try data.write(to: url)
            XCTAssertNil(JPEGHeaderWithoutIPTC.properties(of: url), name)
            let info = MetadataExtractor.scanInfo(for: url)
            XCTAssertEqual(info.extractionSucceeded, MetadataExtractor.fullProperties(of: url) != nil, name)
        }
    }

    // MARK: Other writers

    func testOtherWritersGiveTheSameFields() throws {
        let source = try jpeg("source", blocks: [iptc([(55, "20260628"), (60, "221940+0200")]), xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65+02:00""#)])
        let sips = folder.appendingPathComponent("sips.jpg")
        try run("/usr/bin/sips", ["-s", "format", "jpeg", source.path, "--out", sips.path])
        try assertSameFields(sips, "sips")
        // ImageIO writes its own IPTC, XMP and Exif from dictionaries that disagree.
        for (name, day) in [("agree", "20260628"), ("disagree", "20030303")] {
            let url = folder.appendingPathComponent("imageio-\(name).jpg")
            try write(to: url, extra: [kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCDateCreated: day, kCGImagePropertyIPTCTimeCreated: "221940+0200",
                kCGImagePropertyIPTCByline: ["Someone"]]])
            try assertSameFields(url, "ImageIO \(name)")
        }
        guard let exiftool = ["/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool"].first(where: FileManager.default.isExecutableFile)
        else { return }
        for (index, arguments) in [
            ["-IPTC:DateCreated=2026:06:28", "-IPTC:TimeCreated=22:19:40+02:00", "-Photoshop:IPTCDigest=new"],
            ["-IPTC:DateCreated=2026:06:28", "-IPTC:TimeCreated=22:19:40+02:00", "-Photoshop:IPTCDigest=00112233445566778899aabbccddeeff"],
            ["-IPTC:DateCreated=2003:03:03", "-IPTC:TimeCreated=03:03:03+09:00", "-Photoshop:IPTCDigest=00112233445566778899aabbccddeeff"],
            ["-IPTC:By-line=X", "-XMP-exif:DateTimeOriginal=2002:02:03 04:05:06", "-XMP-tiff:Model=XM", "-XMP-exif:ISO=999"],
            ["-IPTC:By-line=X", "-EXIF:OffsetTimeOriginal=", "-EXIF:SubSecTimeOriginal="],
        ].enumerated() {
            let url = folder.appendingPathComponent("exiftool\(index).jpg")
            try run(exiftool, ["-q", "-o", url.path] + arguments + [source.path])
            try assertSameFields(url, "exiftool \(arguments)")
        }
    }

    // MARK: Helpers

    /// A small JPEG with camera fields, and `blocks` right after its Exif.
    /// `blank` and `malformed` overwrite the text of those Exif tags in place.
    private func jpeg(_ name: String, without missing: CFString? = nil, blank: [UInt16] = [], malformed: [UInt16] = [],
                      date: String = exifDate, digitized: String? = nil, gps: [CFString: Any] = [:], blocks: [Data]) throws -> URL {
        let url = folder.appendingPathComponent("\(name).jpg")
        try write(to: url, without: missing, digitized: digitized, extra: gps.isEmpty ? [:] : [kCGImagePropertyGPSDictionary: gps])
        var data = try Data(contentsOf: url)
        if date != Self.exifDate { data.replaceSubrange(try XCTUnwrap(data.range(of: Data(Self.exifDate.utf8))), with: Data(date.utf8)) }
        for tag in blank { try overwrite(tag, in: &data, with: 0x20) }
        for tag in malformed { try overwrite(tag, in: &data, with: 0x3f) }
        var result = Data(data.prefix(2)), position = 2, inserted = false
        while (0xe0...0xef).contains(data[position + 1]) {
            let end = position + 2 + Int(data[position + 2]) << 8 + Int(data[position + 3])
            let isExif = data[position..<end].dropFirst(4).starts(with: Data("Exif\0".utf8))
            // ImageIO writes IPTC and XMP copies of these dates; only `blocks` may carry them.
            if isExif || data[position + 1] != 0xe1 && data[position + 1] != 0xed { result += data[position..<end] }
            if isExif { result += blocks.reduce(Data(), +); inserted = true }
            position = end
        }
        XCTAssertTrue(inserted)
        try (result + data[position...]).write(to: url)
        return url
    }

    /// ImageIO writes big-endian Exif: tag, type 2, count, then the text or its offset from the TIFF header.
    private func overwrite(_ tag: UInt16, in data: inout Data, with byte: UInt8) throws {
        let tiff = try XCTUnwrap(data.range(of: Data("Exif\0\0".utf8))).upperBound
        XCTAssertEqual(data[tiff], 0x4d)
        let entry = try XCTUnwrap(data.range(of: Data([UInt8(tag >> 8), UInt8(tag & 0xff), 0, 2]), in: tiff..<data.endIndex)).upperBound
        func long(_ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        let count = long(entry), start = count <= 4 ? entry + 4 : tiff + long(entry + 4)
        data.replaceSubrange(start..<(start + count - 1), with: [UInt8](repeating: byte, count: count - 1))
    }

    /// Replaces the first bytes of a value in the GPS directory.
    private func overwriteGPS(_ edits: [(tag: UInt16, bytes: [UInt8])], in url: URL) throws {
        guard !edits.isEmpty else { return }
        var data = try Data(contentsOf: url)
        let tiff = try XCTUnwrap(data.range(of: Data("Exif\0\0".utf8))).upperBound
        XCTAssertEqual(data[tiff], 0x4d)
        func number(_ at: Int, _ size: Int) -> Int { data[at..<(at + size)].reduce(0) { $0 << 8 | Int($1) } }
        func entry(_ tag: UInt16, _ directory: Int) throws -> Int {
            try XCTUnwrap((0..<number(directory, 2)).map { directory + 2 + $0 * 12 }.first { number($0, 2) == Int(tag) })
        }
        let directory = tiff + number(try entry(0x8825, tiff + number(tiff + 4, 4)) + 8, 4)
        for (tag, bytes) in edits {
            let entry = try entry(tag, directory)
            let start = number(entry + 2, 2) == 2 ? entry + 8 : tiff + number(entry + 8, 4)
            data.replaceSubrange(start..<(start + bytes.count), with: bytes)
        }
        try data.write(to: url)
    }

    private func write(to url: URL, without missing: CFString? = nil, digitized: String? = nil, extra: [CFString: Any] = [:]) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        var exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: Self.exifDate, kCGImagePropertyExifSubsecTimeOriginal: "65",
            kCGImagePropertyExifOffsetTimeOriginal: "+02:00", kCGImagePropertyExifLensModel: "XF23mmF2 R WR",
            kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.004,
            kCGImagePropertyExifISOSpeedRatings: [320]]
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T50"]
        exif[kCGImagePropertyExifDateTimeDigitized] = digitized
        if let missing { exif[missing] = nil; tiff[missing] = nil }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let base: [CFString: Any] = [kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff]
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   base.merging(extra) { $1 } as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func segment(_ marker: UInt8, _ body: Data) -> Data {
        Data([0xff, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xff)]) + body
    }

    private enum Digest { case none, right, wrong }

    /// Photoshop's APP13 with one IPTC resource, and its digest resource if asked.
    private func iptc(_ datasets: [(UInt8, String)], digest: Digest = .none) -> Data {
        var records = datasets.reduce(into: Data()) { data, entry in
            data += Data([0x1c, 0x02, entry.0, 0, UInt8(entry.1.utf8.count)]) + Data(entry.1.utf8)
        }
        let size = records.count
        var hash = Data(Insecure.MD5.hash(data: records))
        if digest == .wrong { hash[0] ^= 0xff }
        let digestResource = digest == .none ? Data() : Data("8BIM".utf8) + Data([0x04, 0x25, 0, 0, 0, 0, 0, 16]) + hash
        if size % 2 == 1 { records.append(0) }
        return segment(0xed, Data("Photoshop 3.0\0".utf8) + Data("8BIM".utf8)
            + Data([0x04, 0x04, 0, 0, 0, 0, UInt8(size >> 8), UInt8(size & 0xff)]) + records + digestResource)
    }

    private func xmp(_ attributes: String, body: String = "") -> Data {
        segment(0xe1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
            <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" \
            xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" \
            xmlns:exifEX="http://cipa.jp/exif/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" \(attributes)>\(body)</rdf:Description></rdf:RDF></x:xmpmeta>
            """.utf8))
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(arguments)")
    }
}
