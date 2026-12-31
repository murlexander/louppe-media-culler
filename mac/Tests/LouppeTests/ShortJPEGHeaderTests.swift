import CoreVideo
import CryptoKit
import ImageIO
import XCTest
@testable import Louppe

/// The scan reads a JPEG without its XMP and IPTC blocks only when that cannot change a field.
final class ShortJPEGHeaderTests: XCTestCase {
    private static let exifDate = "2026:06:28 22:19:40"
    private var folder: URL!
    private var pixels = Data()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShortJPEGHeader-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// Every field the scan keeps, from both reads. Returns whether the short read was used.
    @discardableResult
    private func assertSameFields(_ url: URL, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        let full = MetadataExtractor.scanInfo(for: url, properties: try XCTUnwrap(MetadataExtractor.fullProperties(of: url), message))
        XCTAssertEqual(String(describing: MetadataExtractor.scanInfo(for: url)), String(describing: full), message, file: file, line: line)
        return ShortJPEGHeader.properties(of: url) != nil
    }

    // MARK: Built blocks

    func testMatchingDatesUseTheShortReadAndConflictsTheFullOne() throws {
        let equalIPTC = iptc([(55, "20260628"), (60, "221940+0200"), (62, "20260628"), (63, "221940+0200")])
        let equalXMP = xmp(#"photoshop:DateCreated="2026-06-28T22:19:40Z""#)
        let accepted: [(String, [Data])] = [
            ("equal dates", [equalIPTC, equalXMP]),
            ("no IPTC date", [iptc([(80, "Someone")])]),
            ("equal fraction", [equalIPTC, xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65+02:00""#)]),
            ("no field in XMP", [xmp("")]), ("camera", [xmp(Self.cameraPacket)]),
            ("equal element", [equalIPTC, xmp("", body: "<exif:DateTimeOriginal>2026-06-28T22:19:40</exif:DateTimeOriginal>")]),
        ]
        for (name, blocks) in accepted {
            XCTAssertTrue(try assertSameFields(jpeg(name, blocks: blocks), name), "\(name) needs no full read")
        }
        let rejected: [(String, [Data])] = [
            ("neither block", []),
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

    /// Without IPTC, a name is enough, so ImageIO's choice between Exif and XMP never matters.
    /// Only the attributes that ImageIO writes itself may repeat Exif's very value.
    func testWithoutIPTCAnyFieldInXMPUsesTheFullRead() throws {
        let otherPhotoshopData = segment(0xed, Data("Photoshop 3.0\0".utf8) + Data("8BIM".utf8) + Data([0x04, 0x0b, 0, 0, 0, 0, 0, 2, 0x41, 0x42]))
        for (name, value) in [
            ("photoshop:DateCreated", "2026-06-28T22:19:40"), ("exif:DateTimeOriginal", "2026-06-28T22:19:40"), ("xmp:CreateDate", "2026-06-28T22:19:40"),
            ("exif:SubSecTimeOriginal", "65"), ("exifEX:OffsetTimeOriginal", "+02:00"), ("tiff:Make", "FUJIFILM"), ("tiff:Model", "X-T50"),
            ("exifEX:LensModel", "XF23mmF2 R WR"), ("aux:Lens", "XF23mmF2 R WR"), ("exif:FNumber", "28/10"), ("exif:ApertureValue", "297/100"),
            ("exif:ExposureTime", "1/250"), ("exif:ShutterSpeedValue", "797/100"), ("exif:ISOSpeedRatings", "320"),
            ("exifEX:PhotographicSensitivity", "320"), ("exif:GPSLatitude", "12,15.0N"), ("photoshop:Latitude", "12.25"), ("xmp:longitude", "34.5"),
            ("photoshop:DateCreated", "2026-06-28T22:19:41"), ("photoshop:DateCreated", "2026-06-28"), ("xmp:CreateDate", "2001-02-03T04:05:06"), ("aux:Lens", "XF23mmF2 R"),
        ] {
            let repeats = [("photoshop:DateCreated", "2026-06-28T22:19:40"), ("xmp:CreateDate", "2026-06-28T22:19:40"), ("aux:Lens", "XF23mmF2 R WR")].contains { $0 == (name, value) }
            for (form, block) in [("attribute", xmp("\(name)=\"\(value)\"")), ("element", xmp("", body: "<\(name)>\(value)</\(name)>"))] {
                let isShort = repeats && form == "attribute"
                XCTAssertEqual(try assertSameFields(jpeg("named", blocks: [block]), "\(name) \(form)"), isShort, "\(name) \(form)")
                XCTAssertEqual(try assertSameFields(jpeg("named", blocks: [otherPhotoshopData, block]), "\(name) \(form), Photoshop"), isShort, "\(name) \(form), Photoshop")
            }
        }
        for (key, attribute) in [(kCGImagePropertyExifDateTimeOriginal, #"photoshop:DateCreated="2026-06-28T22:19:40""#), (kCGImagePropertyExifLensModel, #"aux:Lens="XF23mmF2 R WR""#)] {
            XCTAssertFalse(try assertSameFields(jpeg("only in XMP", without: key, blocks: [xmp(attribute)]), attribute), "only in XMP: \(attribute)")
        }
        XCTAssertTrue(try assertSameFields(jpeg("rating", blocks: [otherPhotoshopData, xmp(Self.cameraPacket)]), "Photoshop data without IPTC"))
    }

    /// The Exif box of a JPEG XL is read as a JPEG's, in either byte order.
    func testAJPEGXLsBoxesGiveTheSameFields() throws {
        let square = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ModernImages/square.jxl"))
        func box(_ kind: String, _ content: Data) -> Data {
            Data([24, 16, 8, 0].map { UInt8((content.count + 8) >> $0 & 0xff) }) + Data(kind.utf8) + content
        }
        /// The signature and type boxes, then `boxes`, then the picture.
        func jxl(_ name: String, _ boxes: [Data]) throws -> URL {
            let url = folder.appendingPathComponent("\(name).jxl")
            try (square.prefix(32) + boxes.reduce(Data(), +) + square.dropFirst(32)).write(to: url)
            return url
        }
        for littleEndian in [true, false] {
            let whole = Exif(littleEndian: littleEndian, make: "FUJIFILM", model: "X-T50", lens: "XF23mmF2 R WR", subsecond: "65", offset: "+02:00", film: 0x600, latitude: 12.5)
            let exif = box("Exif", Data(count: 4) + whole.tiff), rating = box("xml ", Data(Self.cameraPacket.utf8))
            for (name, boxes, isShort) in [
                ("Exif", [exif], true), ("rating", [exif, rating], true), ("rating first", [rating, exif], true),
                ("the same date", [exif, box("xml ", Data(packet(#"photoshop:DateCreated="2026-06-28T22:19:40""#).utf8))], true),
                ("another date", [exif, box("xml ", Data(packet(#"photoshop:DateCreated="2001-02-03T04:05:06" exif:DateTimeOriginal="2001-02-03T04:05:06""#).utf8))], false),
                ("only XMP", [box("xml ", Data(packet(#"photoshop:DateCreated="2001-02-03T04:05:06" tiff:Model="X-T50""#).utf8))], false),
                ("two Exif", [exif, exif], false),
                ("no lens", [box("Exif", Data(count: 4) + Exif(littleEndian: littleEndian, make: "FUJIFILM", model: "X-T50").tiff)], false),
            ] {
                XCTAssertEqual(try assertSameFields(jxl(name, boxes), "\(name), little endian \(littleEndian)"), isShort, name)
            }
            let cut = try jxl("cut", [exif])
            try Data(contentsOf: cut).dropLast().write(to: cut)
            XCTAssertNil(ShortJPEGHeader.properties(of: cut))
        }
    }

    /// For a value with another count than one, ImageIO takes XMP's.
    func testAValueThatIsNotSingleUsesTheFullRead() throws {
        let block = iptc([(55, "20260628"), (60, "221940+0200")])
        let fields = xmp(#"exifEX:PhotographicSensitivity="999" exif:FNumber="9/1" exif:ExposureTime="1/9""#)
        for count in [0, 2] {
            for (name, exif, value) in [("ISO", Exif(make: "Canon", model: "R6", isoCount: count), \MetadataExtractor.ScanInfo.iso),
                                        ("aperture", Exif(make: "Canon", model: "R6", apertureCount: count), \.aperture),
                                        ("shutter", Exif(make: "Canon", model: "R6", shutterCount: count), \.shutterSpeed)] {
                let url = try file("\(count) \(name)", blocks: [segment(0xe1, Data("Exif\0\0".utf8) + exif.tiff), block, fields])
                XCTAssertFalse(try assertSameFields(url, name), "\(count) values for \(name)")
                let plain = try file("plain", blocks: [segment(0xe1, Data("Exif\0\0".utf8) + Exif(make: "Canon", model: "R6").tiff)])
                XCTAssertNotEqual(MetadataExtractor.scanInfo(for: url)[keyPath: value], MetadataExtractor.scanInfo(for: plain)[keyPath: value], name)
            }
        }
    }

    /// ImageIO reads the first Exif block, whose count can leave a value to XMP.
    func testASecondExifBlockUsesTheFullRead() throws {
        let blocks = [Exif(make: "Canon", model: "R6", isoCount: 2), Exif(make: "Canon", model: "R6")].map { segment(0xe1, Data("Exif\0\0".utf8) + $0.tiff) }
        let url = try file("two", blocks: blocks + [iptc([(80, "Someone")]), xmp(#"exifEX:PhotographicSensitivity="999""#)])
        XCTAssertFalse(try assertSameFields(url, "second Exif"))
        XCTAssertEqual(MetadataExtractor.scanInfo(for: url).iso, 999)
    }

    /// ImageIO reads some other signatures as XMP, and the last XMP in the file wins.
    func testAnAPP1ThatIsNeitherExifNorXMPUsesTheFullRead() throws {
        let position = Data(packet(#"exif:GPSLatitude="50,30.0S" exif:GPSLongitude="60,6.0E""#).utf8), rating = xmp(Self.cameraPacket)
        for signature in ["http://ns.adobe.com/xap/1.0/ ", "http://ns.adobe.com/xap/1.1/\0", "http://ns.adobe.com/xap/1.0/", "QVCI\0", ""] {
            let other = segment(0xe1, Data(signature.utf8) + position)
            for (order, blocks) in [("first", [other, rating]), ("last", [rating, other])] {
                XCTAssertFalse(try assertSameFields(jpeg("signature", blocks: blocks), "\(signature) \(order)"), "\(signature) \(order)")
            }
        }
        for parts in [1, 3] {
            let blocks = extendedXMP(String(decoding: position, as: UTF8.self), parts: parts)
            XCTAssertFalse(try assertSameFields(jpeg("extended", blocks: blocks), "extended in \(parts)"), "extended in \(parts)")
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

    /// ImageIO drops an IPTC day or time that it can't use, and the scan then sees midnight or no date.
    func testAnIPTCDateThatImageIOCannotReadUsesTheFullRead() throws {
        let day = Data("20260628".utf8), time = Data("221940".utf8)
        let datasets: [(String, [(UInt8, Data)])] = [
            ("zone that isn't text", [(55, day), (60, time + [0xff, 0x30])]), ("zone with an accent", [(55, day), (60, time + Data("+é0".utf8))]),
            ("second time", [(55, day), (55, day), (60, time), (60, time + [0xff])]), ("longer day", [(55, day + Data("99".utf8)), (60, time)]),
            ("day with another byte", [(55, day + [0xff]), (60, time)]),
        ]
        for (name, values) in datasets {
            let url = try jpeg(name, blocks: [iptc(values, digest: .wrong)])
            XCTAssertNotEqual(MetadataExtractor.scanInfo(for: url).captureDate, MetadataExtractor.scanInfo(for: try jpeg("plain", blocks: [])).captureDate, name)
            XCTAssertFalse(try assertSameFields(url, name), name)
        }
        let digital = try jpeg("digital", blocks: [iptc([(55, day), (60, time), (62, day), (63, time + [0xff])], digest: .wrong)])
        XCTAssertFalse(try assertSameFields(digital, "digital zone that isn't text"))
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
        let conflicts = #"tiff:Make="FUJI XMP" tiff:Model="XMP" exifEX:LensModel="XMP" aux:Lens="XMP" exif:FNumber="9/1" exif:ExposureTime="1/9""#
        let iso = "<exif:ISOSpeedRatings><rdf:Seq><rdf:li>999</rdf:li></rdf:Seq></exif:ISOSpeedRatings>"
        var xmps: [(String, [Data])] = [
            ("none", []), ("camera", [xmp(Self.cameraPacket)]), ("same moment", [xmp(#"photoshop:DateCreated="2026-06-28T22:19:40""#)]),
            ("fraction and zone", [xmp(#"photoshop:DateCreated="2026-06-28T22:19:40.65+02:00""#)]),
            ("other zone", [xmp(#"photoshop:DateCreated="2026-06-28T22:19:40-05:00""#)]),
            ("original", [xmp("", body: "<exif:DateTimeOriginal>2026-06-28T22:19:40.65+09:00</exif:DateTimeOriginal>")]),
            ("fields", [xmp(conflicts, body: iso)]),
            ("time tags", [xmp(#"exif:SubsecTimeOriginal="77" exif:SubSecTimeOriginal="77" exif:OffsetTimeOriginal="+09:00" exifEX:OffsetTimeOriginal="+09:00""#)])]
        // One property at a time, as an attribute and as an element, with nothing else to give it away.
        for (name, value) in [
            ("exif:DateTimeOriginal", "2002-02-03T04:05:06.77+09:00"), ("exif:DateTimeOriginal", "2026-06-28T22:19:40.77"),
            ("photoshop:DateCreated", "2002-02-03T04:05:06.77+09:00"), ("photoshop:DateCreated", "2026-06-28T22:19:40&#46;77"),
            ("photoshop:DateCreated", "&#50;026-06-28T22:19:40.77"), ("photoshop:DateCreated", " 2026-06-28T22:19:40.77"),
            ("photoshop:DateCreated", "2026-06-28"), ("exif:DateTimeDigitized", "2002-02-03T04:05:06.77+09:00"),
            ("xmp:CreateDate", "2002-02-03T04:05:06.77+09:00"), ("xmp:ModifyDate", "2030-02-03T04:05:06.77+09:00"),
            ("tiff:DateTime", "2030-02-03T04:05:06.77+09:00"), ("exif:SubsecTimeOriginal", "77"), ("exif:OffsetTimeOriginal", "+09:00"),
            ("exif:FNumber", "9/1"), ("exif:ApertureValue", "9/1"), ("exif:ExposureTime", "1/9"), ("exif:ShutterSpeedValue", "9/1"),
            ("exifEX:PhotographicSensitivity", "999"), ("exifEX:RecommendedExposureIndex", "999"), ("exifEX:LensModel", "XMP"),
            ("aux:Lens", "XMP"), ("exifEX:LensMake", "XMP"), ("tiff:Make", "FUJI XMP"), ("tiff:Model", "XMP"),
            ("exif:NativeDigest", "36864,40960;AAAA"), ("tiff:NativeDigest", "256,257;AAAA"),
        ] {
            xmps.append(("\(name)=\(value)", [xmp("\(name)=\"\(value)\"")]))
            xmps.append(("<\(name)>\(value)", [xmp("", body: "<\(name)>\(value)</\(name)>")]))
        }
        let everything = conflicts + #" exif:DateTimeOriginal="2002-02-03T04:05:06.77" exif:SubsecTimeOriginal="77" exif:OffsetTimeOriginal="+09:00" exif:GPSLatitude="50,30.0S" exif:GPSLongitude="60,6.0E""#
        let whole = packet(everything, body: iso)
        let renamed = [("tiff", "a"), ("exif", "b"), ("photoshop", "c")].reduce(whole) {
            $0.replacingOccurrences(of: "\($1.0):", with: "\($1.1):").replacingOccurrences(of: "xmlns:\($1.0)=", with: "xmlns:\($1.1)=")
        }
        // Names that the bytes don't show: the parser puts them together.
        let entity = "<!DOCTYPE x [<!ENTITY m \"<tiff:&#77;ake>FUJI XMP</tiff:&#77;ake><exif:&#71;PSLatitude>50,30.0S</exif:&#71;PSLatitude><exif:&#71;PSLongitude>60,6.0E</exif:&#71;PSLongitude>\">]>"
        xmps += [
            ("everything", [xmp(whole)]), ("other prefixes", [xmp(renamed)]), ("cut", [xmp(String(whole.dropLast(60)))]),
            ("second packet", [xmp(packet("")), xmp(whole)]), ("padded with zeros", [xmp(Data(whole.utf8) + Data(count: 200))]),
            ("zero in a name", [xmp(whole.replacingOccurrences(of: "tiff:Make", with: "tiff:M\0ake").replacingOccurrences(of: "GPS", with: "GP\0S"))]),
            ("zeros before a field", [xmp("", body: "<dc:creator>Someone\0\0\0</dc:creator><tiff:Make>FUJI XMP</tiff:Make>")]),
            ("UTF-16", [xmp("<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\(whole)<?xpacket end=\"w\"?>".data(using: .utf16LittleEndian)!)]),
            ("entity", [xmp(entity + packet("", body: "&m;"))]), ("not XML", [xmp(Data("tiff:Make".utf8))]),
            ("nested date", [xmp("", body: "<photoshop:DateCreated rdf:parseType=\"Resource\"><rdf:value>2026-06-28T22:19:40.77</rdf:value></photoshop:DateCreated>")]),
            ("CDATA date", [xmp("", body: "<photoshop:DateCreated><![CDATA[2026-06-28T22:19:40.77]]></photoshop:DateCreated>")]),
        ] + [1, 3].map { ("extended in \($0)", extendedXMP(whole, parts: $0)) }
        let dates = [(UInt8(55), "20260628"), (60, "221940+0200")]
        let iptcs: [(String, Data?)] = [("none", nil)] + [Digest.none, .right, .wrong].flatMap { digest in [
            ("zone, digest \(digest)", iptc(dates, digest: digest)), ("other zone, digest \(digest)", iptc([(55, "20260628"), (60, "221940+0900")], digest: digest)),
            ("no zone, digest \(digest)", iptc([(55, "20260628"), (60, "221940")], digest: digest)), ("no date, digest \(digest)", iptc([(80, "Someone")], digest: digest))]
        }
        let fewIPTCs = iptcs.filter { ["none", "zone, digest none", "no date, digest wrong"].contains($0.0) }
        var short: [String: Int] = [:], number = 0
        for (header, make) in headers {
            let bare = try Data(contentsOf: make("bare", []))
            for (index, (xmpName, xmpBlocks)) in xmps.enumerated() { for (iptcName, iptcBlock) in index < 8 ? iptcs : fewIPTCs {
                number += 1
                let name = "\(header), XMP \(xmpName), IPTC \(iptcName)"
                let url = folder.appendingPathComponent("case \(number).jpg")
                try insert([iptcBlock].compactMap { $0 } + xmpBlocks, afterExifOf: bare).write(to: url)
                if try assertSameFields(url, name) { short[iptcBlock == nil ? "XMP" : "IPTC", default: 0] += 1 }
                try FileManager.default.removeItem(at: url)
            } }
        }
        XCTAssertGreaterThan(short["XMP"] ?? 0, 30)
        XCTAssertGreaterThan(short["IPTC"] ?? 0, 1_500)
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
            ("no XMP", nil), ("camera", xmp(Self.cameraPacket)), ("no position", xmp(#"photoshop:DateCreated="2026-06-28T22:19:40""#)),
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
        // ImageIO adds XMP's position to Exif's with or without the IPTC block.
        // XMP that has one stays in the header, and a file without IPTC needs the full read.
        func position(_ properties: [CFString: Any]?) -> NSDictionary? {
            properties?[kCGImagePropertyGPSDictionary] as? NSDictionary
        }
        for (header, gps, edits) in headers { for (xmpName, xmpBlock) in xmps { for dated in [true, false] {
            for digest in [Digest.none, .right, .wrong] { for xmpFirst in [false, true] where !xmpFirst || xmpBlock != nil {
                let block = iptc(dated ? [(55, "20260628"), (60, "221940+0200")] : [(80, "Someone")], digest: digest)
                let blocks = [block] + [xmpBlock].compactMap { $0 }
                let url = try jpeg("case", gps: gps, blocks: xmpFirst ? blocks.reversed() : blocks)
                try overwriteGPS(edits, in: url)
                if !dated, digest == .none, !xmpFirst {
                    let url = try jpeg("alone", gps: gps, blocks: [xmpBlock].compactMap { $0 }), name = "GPS \(header), XMP \(xmpName), no IPTC"
                    try overwriteGPS(edits, in: url)
                    XCTAssertEqual(try assertSameFields(url, name), ["camera", "no position"].contains(xmpName), name)
                }
                let name = "GPS \(header), XMP \(xmpName)\(xmpFirst ? " first" : ""), IPTC \(dated ? "dated" : "no date"), digest \(digest)"
                XCTAssertTrue(try assertSameFields(url, name), name)
                XCTAssertEqual(position(ShortJPEGHeader.properties(of: url)), position(MetadataExtractor.fullProperties(of: url)), name)
            } }
        } } }
    }

    func testBrokenHeadersFallBack() throws {
        let whole = try Data(contentsOf: jpeg("whole", blocks: [iptc([(55, "20260628"), (60, "221940+0200")])]))
        let block = try XCTUnwrap(whole.range(of: Data([0xff, 0xed])))
        var longBlock = whole
        longBlock.replaceSubrange(block.upperBound..<(block.upperBound + 2), with: [0xff, 0xff])
        for (name, data) in [("cut", whole.prefix(block.upperBound + 10)), ("long", longBlock), ("empty", Data()), ("text", Data("not a photo".utf8))] {
            let url = folder.appendingPathComponent("\(name).jpg")
            try data.write(to: url)
            XCTAssertNil(ShortJPEGHeader.properties(of: url), name)
            let info = MetadataExtractor.scanInfo(for: url)
            XCTAssertEqual(info.extractionSucceeded, MetadataExtractor.fullProperties(of: url) != nil, name)
        }
    }

    // MARK: Other cameras and apps

    /// Headers as other makers and apps lay them out: byte order, value types,
    /// gaps, maker notes, XMP inside Exif, and the packets in `Fixtures/XMP`.
    func testOtherMakersHeadersGiveTheSameFields() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/XMP")
        let withDate = "<?xpacket begin='\u{feff}' id='W5M0MpCehiHzreSzNTczkc9d'?>"
            + packet(#"xmp:Rating="3" xmp:CreatorTool="Camera Ver.01.00" xmp:CreateDate="2026-06-28T22:19:40.65""#)
            + String(repeating: " ", count: 2_000) + "<?xpacket end='w'?>"
        var xmps: [(String, [Data])] = [
            ("none", []), ("rating", [xmp(#"xmp:Rating="0""#)]), ("ISO", [xmp("", body: "<exif:ISOSpeedRatings><rdf:Seq><rdf:li>999</rdf:li></rdf:Seq></exif:ISOSpeedRatings>")]),
            ("padded artist", [xmp("", body: "<dc:creator><rdf:Seq><rdf:li>Someone\(String(repeating: "\0", count: 240))</rdf:li></rdf:Seq></dc:creator>")]),
            ("camera", [xmp(Self.cameraPacket)]), ("camera with a date", [xmp(withDate)]),
            ("phone", [xmp(#"photoshop:DateCreated="2026-06-28T22:19:40" xmp:CreateDate="2026-06-28T22:19:40" xmp:CreatorTool="27.2""#)]),
            ("drone", [xmp(##"xmlns:drone-dji="http://www.dji.com/drone-dji/1.0/" drone-dji:GpsLatitude="50.5" drone-dji:GpsLongitude="60.1" drone-dji:AbsoluteAltitude="+12""##)]),
            ("gain map", [xmp(##"xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0" hdrgm:HDRCapacityMax="3""##)]),
            ("editor", [xmp(#"aux:SerialNumber="1" aux:LensInfo="230/10 230/10 20/10 20/10" aux:Lens="XF23mmF2 R WR" aux:LensID="99" xmp:ModifyDate="2030-02-03T04:05:06+09:00" xmp:MetadataDate="2030-02-03T04:05:06+09:00" xmp:CreateDate="2026-06-28T22:19:40.65" photoshop:DateCreated="2026-06-28T22:19:40.65""#)]),
        ]
        for name in ["adobe-bridge", "capture-one", "darktable", "lightroom-classic", "malformed", "universal-unknown"] {
            xmps.append((name, [xmp(try Data(contentsOf: fixtures.appendingPathComponent("\(name).xmp")))]))
        }
        let position = packet(#"exif:GPSLatitude="50,30.0S" exif:GPSLongitude="60,6.0E" tiff:Make="FUJI XMP""#)
        let headers: [(String, Exif)] = [
            ("Canon", Exif(make: "Canon", model: "Canon EOS R6m2", lens: "RF24-105mm F4 L IS USM", subsecond: "07", offset: "+02:00")),
            ("Nikon", Exif(make: "NIKON CORPORATION", model: "NIKON Z 6_2 ", lens: "NIKKOR Z 24-70mm f/4 S", subsecond: "65", offset: "+02:00")),
            ("Nikon, old", Exif(littleEndian: false, make: "NIKON CORPORATION", model: "NIKON D70", subsecond: "60")),
            ("Sony", Exif(make: "SONY", model: "ILCE-7M4", lens: "FE 35mm F1.8", subsecond: "653", offset: "+02:00")),
            ("ISO as a long", Exif(make: "Panasonic", model: "DC-S5M2", isoType: 4)),
            ("Olympus", Exif(make: "OLYMPUS CORPORATION    ", model: "E-M1MarkIII     ", lens: "OLYMPUS M.12-40mm F2.8")),
            ("Fujifilm", Exif(make: "FUJIFILM", model: "X-T4", lens: "XF23mmF2 R WR", subsecond: "65", offset: "+02:00", film: 0x600)),
            ("Fujifilm, mono", Exif(littleEndian: false, make: "FUJIFILM", model: "X100V", subsecond: "65", offset: "+02:00", film: 0, saturation: 0x501)),
            ("Fujifilm, no maker note", Exif(make: "FUJIFILM", model: "X-T4")),
            ("maker note, no make", Exif(model: "X-T4", film: 0x600)),
            ("iPhone", Exif(littleEndian: false, make: "Apple", model: "iPhone 17 Pro", lens: "iPhone 17 Pro back triple camera 6.765mm f/1.78", subsecond: "650", offset: "+02:00", latitude: 12.25)),
            ("no make", Exif(model: "X-T4", lens: "Lens", subsecond: "65", offset: "+02:00")),
            ("two ISO values", Exif(make: "Canon", model: "Canon EOS 5D", isoCount: 2)),
            ("XMP inside Exif", Exif(make: "Canon", model: "Canon EOS R6m2", innerXMP: position)),
            ("XMP inside Exif, no make", Exif(model: "Canon EOS R6m2", innerXMP: position)),
            ("scanner", Exif(littleEndian: false, make: "EPSON", model: "Perfection V600", exposure: false)),
            ("editor without a camera", Exif(littleEndian: false, exposure: false)),
        ]
        var used = Set<String>()
        for (header, exif) in headers + [("no Exif", Exif())] {
            for (xmpName, xmpBlocks) in xmps { for exported in [false, true] { for exifFirst in [true, false] {
                let app1 = header == "no Exif" ? [] : [segment(0xe1, Data("Exif\0\0".utf8) + exif.tiff)]
                let blocks = (exifFirst ? app1 + xmpBlocks : xmpBlocks + app1) + (exported ? [iptc([(55, "20260628"), (60, "221940+0200")], digest: .right)] : [])
                let name = "\(header), XMP \(xmpName)\(exported ? ", IPTC" : "")\(exifFirst ? "" : ", Exif last")"
                if try assertSameFields(file(name, blocks: blocks), name) { used.insert(name) }
            } } }
        }
        for header in ["Canon", "Nikon", "Nikon, old", "Sony", "Olympus", "Fujifilm", "Fujifilm, mono", "iPhone"] {
            XCTAssertTrue(used.contains("\(header), XMP camera"), header)
            XCTAssertTrue(used.contains("\(header), XMP padded artist"), header)
            XCTAssertTrue(used.contains("\(header), XMP rating, IPTC"), header)
        }
        XCTAssertEqual(MetadataExtractor.scanInfo(for: folder.appendingPathComponent("Fujifilm, XMP rating.jpg")).filmSimulation, .classicChrome)
        XCTAssertEqual(MetadataExtractor.scanInfo(for: folder.appendingPathComponent("Fujifilm, mono, XMP rating.jpg")).filmSimulation, .acrosRed)
        XCTAssertFalse(used.contains { $0.hasPrefix("scanner") || $0.hasPrefix("no Exif") || $0.hasPrefix("editor") })
    }

    /// A second picture with its own Exif and XMP, behind an MPF index, and ImageIO's HDR gain map.
    func testFilesWithMorePicturesGiveTheSameFields() throws {
        let blocks = [xmp(#"xmp:Rating="3""#)]
        let first = try Data(contentsOf: jpeg("first", blocks: blocks))
        let second = try Data(contentsOf: jpeg("second", without: kCGImagePropertyExifLensModel, date: "2001:02:03 04:05:06",
                                               gps: [kCGImagePropertyGPSLatitude: 1, kCGImagePropertyGPSLongitude: 2], blocks: [xmp(#"tiff:Make="SECOND""#)]))
        func long(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(value >> $0 & 0xff) }) }
        // MPF: version, two pictures, and 16 bytes for each. Offsets count from the "MM" after "MPF\0".
        func index(_ firstSize: Int, _ offset: Int) -> Data {
            var body = Data("MPF\0MM\0*".utf8)
            body += long(8)
            body += Data([0, 3])
            for value in [0xb000_0007, 4, 0x3031_3030, 0xb001_0004, 1, 2, 0xb002_0007, 32, 50, 0] { body += long(value) }
            for value in [0x2003_0000, firstSize, 0, 0, 0, second.count, offset, 0] { body += long(value) }
            return segment(0xe2, body)
        }
        for (name, extra) in [("MPF", blocks), ("MPF and IPTC", blocks + [iptc([(80, "Someone")])]),
                              ("MPF, Google", [xmp(##"xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/""##,
                                                   body: #"<Container:Directory><rdf:Seq><rdf:li Item:Semantic="GainMap" Item:Length="\#(second.count)"/></rdf:Seq></Container:Directory>"#)])] {
            let head = insert(extra + [index(0, 0)], afterExifOf: first), size = head.count
            let start = try XCTUnwrap(head.range(of: Data("MPF\0MM".utf8))).lowerBound + 4
            let url = folder.appendingPathComponent("\(name).jpg")
            try (insert(extra + [index(size, size - start)], afterExifOf: first) + second).write(to: url)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertNotNil(CGImageSourceCopyPropertiesAtIndex(source, 0, nil), name)
            XCTAssertTrue(try assertSameFields(url, name), name)
            XCTAssertEqual(MetadataExtractor.scanInfo(for: url).lensModel, "XF23mmF2 R WR", name)
        }
        let map = NSMutableDictionary()
        map[kCGImageAuxiliaryDataInfoData] = Data(repeating: 128, count: 64)
        map[kCGImageAuxiliaryDataInfoDataDescription] = [kCGImagePropertyWidth: 8, kCGImagePropertyHeight: 8, kCGImagePropertyBytesPerRow: 8,
                                                         kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8] as [CFString: Any]
        let url = folder.appendingPathComponent("gain map.jpg")
        try write(to: url, gainMap: map)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertNotNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap))
        try assertSameFields(url, "gain map")
    }

    /// Every length a copy can have reached: the short read answers only once the
    /// header is whole, and then as the finished file does.
    func testAFileCutShortOrStillBeingWritten() throws {
        for (name, blocks) in [("XMP", [xmp(#"photoshop:DateCreated="2026-06-28T22:19:40" aux:Lens="XF23mmF2 R WR""#)]), ("IPTC", [iptc([(80, "Someone")]), xmp("")])] {
            let whole = try Data(contentsOf: jpeg("whole \(name)", blocks: blocks)), finished = ShortJPEGHeader.properties(of: folder.appendingPathComponent("whole \(name).jpg"))
            let answer = String(describing: MetadataExtractor.scanInfo(for: folder.appendingPathComponent("whole \(name).jpg")))
            XCTAssertNotNil(finished)
            let scan = try XCTUnwrap(whole.range(of: Data([0xff, 0xda]), options: .backwards)).lowerBound
            var answered = 0
            for length in Array(stride(from: 0, to: scan - 24, by: 7)) + Array((scan - 24)...whole.count) {
                let url = folder.appendingPathComponent("\(name) \(length).jpg")
                try whole.prefix(length).write(to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                guard let props = ShortJPEGHeader.properties(of: url) else { continue }
                answered += 1
                XCTAssertGreaterThan(length, scan, name)
                XCTAssertEqual(String(describing: MetadataExtractor.scanInfo(for: url, properties: props)), answer, "\(name), \(length) bytes")
                try assertSameFields(url, "\(name), \(length) bytes")
            }
            XCTAssertGreaterThan(answered, 5, name)

            // The same while another thread appends.
            let growing = folder.appendingPathComponent("growing \(name).jpg")
            FileManager.default.createFile(atPath: growing.path, contents: nil)
            let handle = try FileHandle(forWritingTo: growing), done = expectation(description: "written")
            DispatchQueue.global().async {
                for start in stride(from: 0, to: whole.count, by: 16) {
                    try? handle.write(contentsOf: whole[start..<min(start + 16, whole.count)])
                    usleep(100)
                }
                try? handle.close()
                done.fulfill()
            }
            var reads = 0
            while try growing.resourceValues(forKeys: [.fileSizeKey]).fileSize != whole.count {
                reads += 1
                if let props = ShortJPEGHeader.properties(of: growing) {
                    XCTAssertEqual(String(describing: MetadataExtractor.scanInfo(for: growing, properties: props)), answer, name)
                }
                var fresh = growing
                fresh.removeAllCachedResourceValues()
            }
            wait(for: [done], timeout: 10)
            XCTAssertGreaterThan(reads, 1)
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
            ["-IPTC:all="], ["-IPTC:all=", "-XMP-exif:DateTimeOriginal=2002:02:03 04:05:06", "-XMP-tiff:Make=XM", "-XMP-exif:FNumber=9"],
            ["-IPTC:all=", "-EXIF:Make=", "-EXIF:LensModel=", "-XMP-tiff:Make=XM", "-XMP-exifEX:LensModel=XL"],
            ["-IPTC:all=", "-EXIF:SubSecTimeOriginal=", "-XMP-exif:SubSecTimeOriginal=77", "-EXIF:OffsetTimeOriginal=", "-XMP-exif:OffsetTimeOriginal=+09:00"],
            ["-IPTC:all=", "-XMP-exif:GPSLatitude=50.5", "-XMP-exif:GPSLongitude=-60.1"],
        ].enumerated() {
            let url = folder.appendingPathComponent("exiftool\(index).jpg")
            try run(exiftool, ["-q", "-o", url.path] + arguments + [source.path])
            try assertSameFields(url, "exiftool \(arguments)")
        }
    }

    // MARK: Random headers

    /// The same headers on every run: value counts, APP1 signatures, IPTC bytes and XMP names
    /// that no maker would combine.
    func testRandomHeadersGiveTheSameFields() throws {
        var random = Seeded(state: 20_261_224), short: [Bool: Int] = [:]
        func pick<T>(_ values: [T]) -> T { values.randomElement(using: &random)! }
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        // Mostly what agrees with Exif, or the short read would never get to answer.
        let same = "2026-06-28T22:19:40", other = "2001-02-03T04:05:06"
        let fields = [("exif:DateTimeOriginal", same), ("photoshop:DateCreated", same), ("xmp:CreateDate", other), ("exif:DateTimeOriginal", other), ("photoshop:DateCreated", same + ".65+02:00"),
                      ("exif:SubSecTimeOriginal", "77"), ("exifEX:OffsetTimeOriginal", "+09:00"), ("tiff:Make", "XMP"), ("tiff:Model", "XMP"), ("exifEX:LensModel", "XMP"), ("aux:Lens", "XMP"),
                      ("exif:FNumber", "9/1"), ("exif:ExposureTime", "1/9"), ("exifEX:PhotographicSensitivity", "999"), ("exif:GPSLatitude", "50,30.0S"), ("exif:GPSLongitude", "60,6.0E")]
        let harmless = [("xmp:Rating", "3"), ("xmp:Label", "Red"), ("dc:format", "image/jpeg"), ("xmp:CreatorTool", "App"), ("aux:SerialNumber", "1")]
        let signatures = ["http://ns.adobe.com/xap/1.0/ ", "http://ns.adobe.com/xap/1.1/\0", "http://ns.adobe.com/xap/1.0/", "http://ns.adobe.com/xap/1.0/\0\0", "Exif\0x", "QVCI\0", ""]
        func properties(harmless harmlessShare: Int) -> String {
            var attributes = "", body = "", used = Set<String>()
            for _ in 0..<pick([1, 2, 3, 4]) {
                let (name, value) = pick(chance(harmlessShare) ? harmless : fields)
                guard used.insert(name).inserted else { continue }
                if chance(50) { attributes += " \(name)\(pick(["=", " = ", "\n="]))\"\(value)\"" } else { body += "<\(name)>\(value)</\(name)>" }
            }
            let whole = packet(attributes, body: body)
            return chance(20) ? whole.replacingOccurrences(of: "exif:", with: "q:").replacingOccurrences(of: "xmlns:exif=", with: "xmlns:q=") : whole
        }
        func oneValue() -> Int { chance(90) ? 1 : pick([0, 2, 3]) }
        func exif() -> Data {
            Data("Exif\0\0".utf8) + Exif(
                littleEndian: chance(50), make: chance(85) ? "Canon" : nil, model: chance(95) ? "R6" : nil, lens: chance(85) ? "Lens" : nil,
                subsecond: chance(85) ? pick(["65", "07", " "]) : nil, offset: chance(85) ? "+02:00" : nil, isoType: pick([3, 3, 4]), isoCount: oneValue(),
                apertureCount: oneValue(), shutterCount: oneValue(), latitude: chance(30) ? 12.25 : nil).tiff
        }
        let zones: [Data] = ["", "+0200", "-0500", "Z", "+é0"].map { Data($0.utf8) } + [Data([0xff, 0x30]), Data([0x2b, 0, 0x80])]
        let otherDays: [Data] = ["20010203", "2026062899", ""].map { Data($0.utf8) } + [Data("20260628".utf8) + [0xff]]
        let otherTimes: [Data] = ["040506", "2219", ""].map { Data($0.utf8) }
        func iptcDates() -> [(UInt8, Data)] {
            var datasets: [(UInt8, Data)] = []
            if chance(20) { datasets.append((80, Data("Someone".utf8))) }
            for (day, time) in [(55, 60), (62, 63), (55, 60)] as [(UInt8, UInt8)] where chance(30) {
                datasets.append((day, chance(92) ? Data("20260628".utf8) : pick(otherDays)))
                if chance(95) { datasets.append((time, chance(95) ? Data("221940".utf8) + pick(chance(60) ? [zones[0], zones[1]] : zones) : pick(otherTimes))) }
            }
            return datasets
        }
        for number in 0..<2_500 {
            let isExport = chance(60), share = isExport ? 30 : 85
            var blocks = [segment(0xe1, exif())]
            if isExport { blocks.append(iptc(iptcDates(), digest: pick([.none, .right, .wrong]))) }
            if chance(80) { blocks.append(xmp(Data(properties(harmless: share).utf8))) }
            if chance(8) { blocks.append(xmp(Data(properties(harmless: share).utf8))) }
            if chance(12) { blocks.append(segment(0xe1, Data(pick(signatures).utf8) + Data(properties(harmless: share).utf8))) }
            if chance(4) { blocks.append(segment(0xe1, exif())) }
            if chance(4) { blocks += extendedXMP(properties(harmless: share), parts: pick([1, 2])) }
            if chance(40) { blocks.shuffle(using: &random) }
            let url = try file("random \(number)", blocks: blocks)
            if try assertSameFields(url, "random header \(number)") { short[isExport, default: 0] += 1 }
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertGreaterThan(short[true] ?? 0, 100)
        XCTAssertGreaterThan(short[false] ?? 0, 100)
    }

    /// SplitMix64.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = (state ^ state >> 30) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ mixed >> 27) &* 0x94d0_49bb_1331_11eb
            return mixed ^ mixed >> 31
        }
    }

    // MARK: Helpers

    /// What a Fujifilm X-T50 writes into its own JPEGs.
    private static let cameraPacket = """
        <?xpacket begin='\u{feff}' id='W5M0MpCehiHzreSzNTczkc9d'?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>0</xmp:Rating></rdf:Description></rdf:RDF></x:xmpmeta>
        \(String(repeating: " ", count: 2_000))
        <?xpacket end='w'?>
        """

    /// The pixels of a small JPEG behind a JFIF header and `blocks`.
    private func file(_ name: String, blocks: [Data]) throws -> URL {
        if pixels.isEmpty {
            let whole = try Data(contentsOf: jpeg("pixels", blocks: []))
            var start = 2
            while (0xe0...0xef).contains(whole[start + 1]) { start += 2 + Int(whole[start + 2]) << 8 + Int(whole[start + 3]) }
            pixels = Data(whole[start...])
        }
        let url = folder.appendingPathComponent("\(name).jpg")
        let jfif = segment(0xe0, Data("JFIF\0".utf8) + Data([1, 1, 0, 0, 72, 0, 72, 0, 0]))
        try ([Data([0xff, 0xd8]), jfif] + blocks + [pixels]).reduce(Data(), +).write(to: url)
        return url
    }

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
        try insert(blocks, afterExifOf: data).write(to: url)
        return url
    }

    /// Without ImageIO's own IPTC and XMP copies of the fields: only `blocks` may carry them.
    private func insert(_ blocks: [Data], afterExifOf data: Data) -> Data {
        var result = Data(data.prefix(2)), position = 2, inserted = false
        while (0xe0...0xef).contains(data[position + 1]) {
            let end = position + 2 + Int(data[position + 2]) << 8 + Int(data[position + 3])
            let isExif = data[position..<end].dropFirst(4).starts(with: Data("Exif\0".utf8))
            if isExif || data[position + 1] != 0xe1 && data[position + 1] != 0xed { result += data[position..<end] }
            if isExif { result += blocks.reduce(Data(), +); inserted = true }
            position = end
        }
        XCTAssertTrue(inserted)
        return result + data[position...]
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

    /// A JPEG with the same Exif tells what ImageIO makes of it. The built RAWs hold no photo, so ImageIO can't open them.
    func testARAWGivesTheFieldsOfItsOwnExif() throws {
        let expected = { (exif: Exif) in
            let url = try self.file("same", blocks: [self.segment(0xe1, Data("Exif\0\0".utf8) + exif.tiff)])
            return String(describing: MetadataExtractor.scanInfo(for: url, properties: try XCTUnwrap(MetadataExtractor.fullProperties(of: url))))
        }
        func short(_ name: String, _ data: Data) throws -> String? {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return ShortRAWRead.properties(of: url).map { String(describing: MetadataExtractor.scanInfo(for: url, properties: $0)) }
        }
        let rating = packet(#"xmp:Rating="0""#), otherDate = packet(#"xmp:CreateDate="2001-02-03T04:05:06""#)
        let cameras: [(String, Exif)] = [
            ("arw", Exif(make: "SONY", model: "ILCE-7M4", lens: "FE 35mm F1.8", subsecond: "653", innerXMP: rating)),
            ("cr2", Exif(make: "Canon", model: "Canon EOS 5D Mark II", subsecond: "30", latitude: 12.25, innerXMP: rating)),
            ("dng", Exif(littleEndian: false, make: "Apple", model: "iPhone 16 Pro", lens: "iPhone 16 Pro back camera 6.765mm f/1.78", latitude: 12.25)),
            ("cr3", Exif(make: "Canon", model: "Canon EOS R6m2", lens: "RF24-105mm F4 L IS USM", subsecond: "07", latitude: 12.25)),
        ]
        for (format, exif) in cameras {
            let data = format == "cr3" ? cr3(exif, xmp: rating) : exif.tiff
            XCTAssertEqual(try short("photo.\(format)", data), try expected(exif), format)
            XCTAssertNil(try short("cut.\(format)", data.dropLast(format == "cr3" ? 1 : 200)), "\(format), cut short")
            var edited = exif
            edited.innerXMP = otherDate
            XCTAssertNil(try short("edited.\(format)", format == "cr3" ? cr3(exif, xmp: otherDate) : edited.tiff), "\(format), another date in XMP")
        }
        XCTAssertNil(try short("other.dng", Exif(make: "Hasselblad", model: "L2D-20c").tiff), "a maker whose files weren't compared")
    }

    /// Canon's boxes: three lists of tags, the XMP and the photo.
    private func cr3(_ exif: Exif, xmp: String) -> Data {
        func box(_ name: String, _ body: Data) -> Data { withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Data($0) } + Data(name.utf8) + body }
        let details: [UInt8] = [0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0, 0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48]
        let packet: [UInt8] = [0xbe, 0x7a, 0xcf, 0xcb, 0x97, 0xa9, 0x42, 0xe8, 0x9c, 0x71, 0x99, 0x94, 0x91, 0xe3, 0xaf, 0xac]
        let lists = zip(["CMT1", "CMT2", "CMT4"], exif.lists).reduce(into: Data()) { $0 += box($1.0, $1.1) }
        return box("ftyp", Data("crx \0\0\0\u{1}crx isom".utf8)) + box("moov", box("uuid", Data(details) + lists))
            + box("uuid", Data(packet) + Data(xmp.utf8)) + box("mdat", Data(count: 64))
    }

    private func write(to url: URL, without missing: CFString? = nil, digitized: String? = nil, extra: [CFString: Any] = [:],
                       gainMap: NSDictionary? = nil) throws {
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
        if let gainMap { CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// The TIFF part of an Exif block, built by hand for what ImageIO never writes.
    private struct Exif {
        var littleEndian = true
        var make: String?, model: String?, lens: String?, subsecond: String?, offset: String?
        var isoType = 3, isoCount = 1, apertureCount = 1, shutterCount = 1, exposure = true
        var film: Int?, saturation: Int?, latitude: Int?, innerXMP: String?

        init(littleEndian: Bool = true, make: String? = nil, model: String? = nil, lens: String? = nil, subsecond: String? = nil, offset: String? = nil,
             isoType: Int = 3, isoCount: Int = 1, apertureCount: Int = 1, shutterCount: Int = 1, exposure: Bool = true, film: Int? = nil, saturation: Int? = nil, latitude: Double? = nil, innerXMP: String? = nil) {
            self.littleEndian = littleEndian
            (self.make, self.model, self.lens, self.subsecond, self.offset) = (make, model, lens, subsecond, offset)
            (self.isoType, self.isoCount, self.exposure) = (isoType, isoCount, exposure)
            (self.apertureCount, self.shutterCount) = (apertureCount, shutterCount)
            (self.film, self.saturation, self.latitude, self.innerXMP) = (film, saturation, latitude.map { Int($0 * 100) }, innerXMP)
        }

        private func number(_ value: Int, _ size: Int) -> Data {
            let bytes = (0..<size).map { UInt8(value >> ($0 * 8) & 0xff) }
            return Data(littleEndian ? bytes : bytes.reversed())
        }

        private func numbers(_ values: [Int]) -> Data { values.reduce(into: Data()) { $0 += number($1, 4) } }

        private typealias Entry = (tag: Int, type: Int, count: Int, value: Data)

        private func text(_ tag: Int, _ value: String?) -> [Entry] {
            value.map { [(tag, 2, $0.utf8.count + 1, Data($0.utf8) + [0])] } ?? []
        }

        /// The directory, then the values too long for it.
        private func directory(_ entries: [Entry], at start: Int) -> Data {
            var table = number(entries.count, 2), values = Data()
            for entry in entries.sorted(by: { $0.tag < $1.tag }) {
                table += number(entry.tag, 2)
                table += number(entry.type, 2)
                table += number(entry.count, 4)
                if entry.value.count <= 4 { table += entry.value + Data(count: 4 - entry.value.count); continue }
                table += number(start + 6 + entries.count * 12 + values.count, 4)
                values += entry.value + Data(count: entry.value.count % 2)
            }
            return table + number(0, 4) + values
        }

        private var entries: (main: [Entry], exif: [Entry], gps: [Entry]) {
            var exif: [Entry] = text(0x9003, "2026:06:28 22:19:40")
            for (tag, value) in [(0x9291, subsecond), (0x9011, offset), (0xa434, lens)] { exif += text(tag, value) }
            if exposure {
                var iso = Data()
                for index in 0..<max(isoCount, 1) { iso += number(320 << index, isoType == 3 ? 2 : 4) }
                exif.append((0x829a, 5, shutterCount, numbers([1, 250] + (shutterCount > 1 ? [1, 500, 1, 60] : []))))
                exif.append((0x829d, 5, apertureCount, numbers([28, 10] + (apertureCount > 1 ? [56, 10, 80, 10] : []))))
                exif.append((0x8827, isoType, isoCount, iso))
            }
            if film != nil || saturation != nil {
                // Fuji's own directory is little-endian and counts from its signature.
                func little(_ value: Int, _ size: Int) -> Data { Data((0..<size).map { UInt8(value >> ($0 * 8) & 0xff) }) }
                let tags: [(Int, Int)] = [(0x1003, saturation), (0x1401, film)].compactMap { tag, value in value.map { (tag, $0) } }
                var note = Data("FUJIFILM".utf8)
                note += little(12, 4)
                note += little(tags.count, 2)
                for (tag, value) in tags { for (part, size) in [(tag, 2), (3, 2), (1, 4), (value, 4)] { note += little(part, size) } }
                note += little(0, 4)
                exif.append((0x927c, 7, note.count, note))
            }
            var main = text(0x010f, make) + text(0x0110, model)
            if let innerXMP { main.append((0x02bc, 1, innerXMP.utf8.count, Data(innerXMP.utf8))) }
            var gps: [Entry] = []
            if let latitude {
                let angle = numbers([latitude, 100, 0, 1, 0, 1])
                gps = [(1, 2, 2, Data([0x4e, 0])), (2, 5, 3, angle), (3, 2, 2, Data([0x45, 0])), (4, 5, 3, angle)]
            }
            return (main, exif, gps)
        }

        /// The main, Exif and position lists, each a TIFF of its own.
        var lists: [Data] { [entries.main, entries.exif, entries.gps].map { start + directory($0, at: 8) } }

        private var start: Data { Data((littleEndian ? "II" : "MM").utf8) + number(42, 2) + number(8, 4) }

        var tiff: Data {
            let (main, exif, gps) = entries
            func layout(_ exifStart: Int, _ gpsStart: Int) -> Data {
                var entries = main
                entries.append((0x8769, 4, 1, number(exifStart, 4)))
                if !gps.isEmpty { entries.append((0x8825, 4, 1, number(gpsStart, 4))) }
                return directory(entries, at: 8)
            }
            let exifStart = 8 + layout(0, 0).count, exifData = directory(exif, at: exifStart), gpsStart = exifStart + exifData.count
            var tiff = start
            tiff += layout(exifStart, gpsStart)
            tiff += exifData
            if !gps.isEmpty { tiff += directory(gps, at: gpsStart) }
            return tiff
        }
    }

    private func segment(_ marker: UInt8, _ body: Data) -> Data {
        Data([0xff, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xff)]) + body
    }

    private enum Digest { case none, right, wrong }

    /// Photoshop's APP13 with one IPTC resource, and its digest resource if asked.
    private func iptc(_ datasets: [(UInt8, String)], digest: Digest = .none) -> Data {
        iptc(datasets.map { ($0.0, Data($0.1.utf8)) }, digest: digest)
    }

    private func iptc(_ datasets: [(UInt8, Data)], digest: Digest) -> Data {
        var records = datasets.reduce(into: Data()) { data, entry in
            data += Data([0x1c, 0x02, entry.0, 0, UInt8(entry.1.count)]) + entry.1
        }
        let size = records.count
        var hash = Data(Insecure.MD5.hash(data: records))
        if digest == .wrong { hash[0] ^= 0xff }
        let digestResource = digest == .none ? Data() : Data("8BIM".utf8) + Data([0x04, 0x25, 0, 0, 0, 0, 0, 16]) + hash
        if size % 2 == 1 { records.append(0) }
        return segment(0xed, Data("Photoshop 3.0\0".utf8) + Data("8BIM".utf8)
            + Data([0x04, 0x04, 0, 0, 0, 0, UInt8(size >> 8), UInt8(size & 0xff)]) + records + digestResource)
    }

    /// A whole packet, or the attributes and body of one.
    private func xmp(_ attributes: String, body: String = "") -> Data {
        xmp(Data((attributes.hasPrefix("<") ? attributes : packet(attributes, body: body)).utf8))
    }

    private func xmp(_ packet: Data) -> Data { segment(0xe1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + packet) }

    private func packet(_ attributes: String, body: String = "") -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" \
        xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:exifEX="http://cipa.jp/exif/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" \(attributes)>\(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    /// A main packet that names the extension, then the extension in `parts` segments.
    private func extendedXMP(_ extended: String, parts: Int) -> [Data] {
        let body = Data(extended.utf8), guid = Insecure.MD5.hash(data: body).map { String(format: "%02X", $0) }.joined()
        let size = (body.count + parts - 1) / parts
        func long(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(value >> $0 & 0xff) }) }
        let main = xmp("xmlns:xmpNote=\"http://ns.adobe.com/xmp/note/\" xmpNote:HasExtendedXMP=\"\(guid)\"")
        return [main] + (0..<parts).map { part in
            var content = Data("http://ns.adobe.com/xmp/extension/\0\(guid)".utf8)
            content += long(body.count)
            content += long(part * size)
            content += body.dropFirst(part * size).prefix(size)
            return segment(0xe1, content)
        }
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
