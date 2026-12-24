import AVFoundation
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Coordinates come from the one header read that already happens, survive the
/// metadata cache, and drive an ordinary filter.
@MainActor
final class PhotoPlacesTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        root = try MapMedia.directory()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - Reading

    func testScanReadsLocationsFromEveryKindOfMedia() async throws {
        try MapMedia.photo(root, "A.JPG", at: (12.25, -34.5))
        try MapMedia.photo(root, "B.HEIC", type: .heic, at: (-12.25, 34.5))
        try MapMedia.photo(root, "C.DNG", type: .tiff, at: (1.5, 2.5))
        try MapMedia.photo(root, "D.JPG", at: nil)
        try MapMedia.photo(root, "E.JPG", at: (10, 20), status: "V")
        try MapMedia.photo(root, "F.JPG", at: (0, 0))
        _ = try await MapMedia.movie(root, "G.MOV", iso6709: "+01.2500-002.7500+012.000/")
        _ = try await MapMedia.movie(root, "H.MOV", iso6709: nil)
        let folder = root!
        let items = try await Task.detached { try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(folder)) }.value
        let locations = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0.location) })
        func expect(_ name: String, _ latitude: Double, _ longitude: Double, line: UInt = #line) throws {
            let location = try XCTUnwrap(XCTUnwrap(locations[name]), name, line: line)
            XCTAssertEqual(location.latitude, latitude, accuracy: 1e-5, name, line: line)
            XCTAssertEqual(location.longitude, longitude, accuracy: 1e-5, name, line: line)
        }
        try expect("A.JPG", 12.25, -34.5)
        try expect("B.HEIC", -12.25, 34.5)
        try expect("C.DNG", 1.5, 2.5)
        try expect("G.MOV", 1.25, -2.75)
        for name in ["D.JPG", "E.JPG", "F.JPG", "H.MOV"] {
            XCTAssertNil(try XCTUnwrap(locations[name], name), "\(name) has no usable position")
        }
        XCTAssertEqual(items.first { $0.displayName == "G.MOV" }?.videoIsPlayable, true, "The tag never changes the rest of the read")
    }

    /// AVFoundation leaves these two out of MP4 and 3GP files.
    func testVideosFromPhonesKeepTheirUserDataLocation() async throws {
        func big(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        func box(_ type: [UInt8], _ body: [UInt8]) -> [UInt8] { big(body.count + 8, 4) + type + body }
        func xyz(_ text: String) -> [UInt8] { box([0xA9] + Array("xyz".utf8), big(text.utf8.count, 2) + [0x15, 0xC7] + Array(text.utf8)) }
        func loci(_ name: [UInt8], _ latitude: Double, _ longitude: Double) -> [UInt8] {
            func fixed(_ value: Double) -> [UInt8] { big(Int((value * 65_536).rounded()), 4) }
            let role: UInt8 = 0
            return box(Array("loci".utf8), [0, 0, 0, 0, 0x15, 0xC7] + name + [role] + fixed(longitude) + fixed(latitude) + fixed(12) + Array("earth".utf8) + [0, 0])
        }
        let other = box(Array("titl".utf8), [0, 0, 0, 0, 0x15, 0xC7] + Array("A walk".utf8) + [0])
        // UTF-16 names start with a byte order mark and end with two zeros.
        let wide: [UInt8] = [0xFE, 0xFF, 0x00, 0x41, 0x01, 0x00, 0x00, 0x00]
        let files: [(String, AVFileType, [UInt8], (Double, Double)?)] = [
            ("A.MP4", .mp4, xyz("+12.2500-034.5000/"), (12.25, -34.5)),
            ("B.MP4", .mp4, other + loci(Array("Home".utf8) + [0], -12.25, 34.5), (-12.25, 34.5)),
            ("C.3GP", .mobile3GPP, loci([0], 1.5, -2.5), (1.5, -2.5)),
            ("D.3GP", .mobile3GPP, loci(wide, 1.5, 2.5), (1.5, 2.5)),
            ("E.M4V", .m4v, xyz("+01.5000+002.5000/"), (1.5, 2.5)),
            ("F.MP4", .mp4, loci([0], 0, 0), nil),
            ("G.MP4", .mp4, xyz("somewhere"), nil),
            // Lengths that reach past their box, or go nowhere.
            ("H.MP4", .mp4, big(900, 4) + Array("loci".utf8) + [0, 0], nil),
            ("I.MP4", .mp4, big(0, 4) + Array("free".utf8) + [1, 2, 3], nil),
        ]
        for (name, type, tags, _) in files {
            let url = try await MapMedia.movie(root, name, type: type, iso6709: nil)
            try MapMedia.appendUserData(box(Array("udta".utf8), tags), to: url)
        }
        let folder = root!
        let items = try await Task.detached { try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(folder)) }.value
        XCTAssertEqual(items.count, files.count)
        for (name, _, _, place) in files {
            let item = try XCTUnwrap(items.first { $0.displayName == name }, name)
            // AVFoundation refuses the two damaged headers altogether.
            XCTAssertEqual(item.videoIsPlayable, !["H.MP4", "I.MP4"].contains(name), name)
            XCTAssertEqual(item.location == nil, place == nil, name)
            guard let place, let location = item.location else { continue }
            XCTAssertEqual(location.latitude, place.0, accuracy: 1e-4, name)
            XCTAssertEqual(location.longitude, place.1, accuracy: 1e-4, name)
        }
    }

    func testVideoLocationTagForms() {
        func value(_ text: String) -> [Double]? { PhotoGPSCoordinate(iso6709: text).map { [$0.latitude, $0.longitude] } }
        XCTAssertEqual(value("+12.3456-098.7654+010.5/"), [12.3456, -98.7654])
        XCTAssertEqual(value("-01.5+002.25/"), [-1.5, 2.25])
        XCTAssertEqual(value("+01.5+002.25"), [1.5, 2.25], "3GPP leaves out the slash")
        XCTAssertEqual(value("+1230.0-04515.0/"), [12.5, -45.25], "Degrees and minutes")
        XCTAssertEqual(value("+123000-0451500+5CRSWGS_84/"), [12.5, -45.25], "Degrees, minutes, seconds and a named datum")
        for text in ["", "/", "+12.5", "12.5+45.2/", "+95.0+010.0/", "+12.0+190.0/", "+00.0000+000.0000/", "+1275.0+04515.0/", "+12.x+45/", "north"] {
            XCTAssertNil(value(text), text)
        }
    }

    func testAPairUsesTheLoadedPartnersPosition() {
        let raw = MapMedia.item("A.DNG", at: nil).primaryFile
        let jpeg = MapMedia.item("A.JPG", at: (3, 4)).primaryFile
        XCTAssertEqual(PhotoItem(primaryFile: raw, pairedFile: jpeg).location, PhotoGPSCoordinate(latitude: 3, longitude: 4))
        XCTAssertNil(PhotoItem(primaryFile: raw).location)
    }

    // MARK: - Metadata cache

    func testCacheKeepsLocationsWithoutReadingAgain() throws {
        try MapMedia.photo(root, "A.JPG", at: (12.25, -34.5))
        try MapMedia.photo(root, "B.JPG", at: nil)
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for name in ["A.JPG", "B.JPG"] {
            try FileManager.default.moveItem(at: root.appendingPathComponent(name), to: source.appendingPathComponent(name))
        }
        let inventory = try FolderScanner.discoverInventory(source)
        let first = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) },
            metadataIndex: XCTUnwrap(ArchiveMetadataIndex(folder: source, cacheDirectory: cache)))
        XCTAssertNotNil(first[0].location)
        let reads = ArchiveMetadataReads()
        let second = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { reads.read($0) },
            metadataIndex: XCTUnwrap(ArchiveMetadataIndex(folder: source, cacheDirectory: cache)))
        XCTAssertEqual(reads.total, 0)
        XCTAssertEqual(second.map(\.location), first.map(\.location), "Exact values, not rounded ones")
    }

    func testAPairTakesItsJPEGsLocationOnlyWhenItIsAlreadyKnown() throws {
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try MapMedia.photo(source, "A.DNG", type: .tiff, at: nil)
        try MapMedia.photo(source, "A.JPG", at: (12.25, -34.5))
        try MapMedia.photo(source, "B.JPG", at: nil)
        let together = try FolderScanner.discoverInventory(source, pairingMode: .together)
        XCTAssertEqual(together.items.count, 2)
        func open(_ inventory: FolderScanner.Inventory) throws -> (items: [PhotoItem], reads: Int) {
            let reads = ArchiveMetadataReads()
            let items = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { reads.read($0) },
                metadataIndex: XCTUnwrap(ArchiveMetadataIndex(folder: source, cacheDirectory: cache)))
            return (items, reads.total)
        }
        // First opening: the JPEG stays closed, and the map says so.
        let first = try open(together)
        XCTAssertEqual(first.reads, 2)
        let unknown = MapPointSet(items: first.items, visibleIndices: Array(first.items.indices))
        XCTAssertEqual([unknown.points.count, unknown.withoutLocation, unknown.unreadPartners], [0, 2, 1])
        // Reviewed separately once, the JPEG is known. Together uses it unread.
        XCTAssertEqual(try open(FolderScanner.discoverInventory(source, pairingMode: .separate)).reads, 1)
        let later = try open(together)
        XCTAssertEqual(later.reads, 0)
        let known = MapPointSet(items: later.items, visibleIndices: Array(later.items.indices))
        XCTAssertEqual([known.points.count, known.withoutLocation, known.unreadPartners], [1, 1, 0])
        XCTAssertEqual(later.items.first { $0.pairedFile != nil }?.location?.latitude ?? 0, 12.25, accuracy: 1e-5)
    }

    // MARK: - Areas

    func testAreasCrossTheDateLineAndReachThePoles() {
        func has(_ area: GeoArea, _ latitude: Double, _ longitude: Double) -> Bool {
            area.contains(PhotoGPSCoordinate(latitude: latitude, longitude: longitude))
        }
        let plain = GeoArea(south: 10, north: 20, west: 30, east: 40)
        XCTAssertTrue(has(plain, 10, 30))
        XCTAssertFalse(has(plain, 15, 41))
        XCTAssertFalse(has(plain, 21, 35))
        let pacific = GeoArea(south: -20, north: 0, west: 170, east: -170)
        XCTAssertTrue(has(pacific, -10, 175))
        XCTAssertTrue(has(pacific, -10, -175))
        XCTAssertFalse(has(pacific, -10, 0))
        let whole = GeoArea(WorldRect(x: -0.1, y: 0, width: 1.4, height: 1))
        XCTAssertTrue(has(whole, 89.9, -180))
        XCTAssertTrue(has(whole, -90, 180))
        // A map rectangle keeps what was inside it, on either side of the line.
        for (latitude, longitude) in [(12.0, 34.0), (-17.7, 178.0), (-13.8, -172.0)] {
            let point = WorldPoint(PhotoGPSCoordinate(latitude: latitude, longitude: longitude))
            let area = GeoArea(WorldRect(x: point.x - 0.03, y: point.y - 0.03, width: 0.06, height: 0.06))
            XCTAssertTrue(has(area, latitude, longitude))
            XCTAssertFalse(has(area, latitude, longitude + (longitude > 0 ? -20 : 20)))
            XCTAssertEqual(area.worldRect.width, 0.06, accuracy: 1e-9)
        }
    }

    func testFittingChoosesTheShortWayRound() throws {
        let points = [(-17.7, 178.0), (-13.8, -172.0), (-21.1, -175.2)].map {
            WorldPoint(PhotoGPSCoordinate(latitude: $0.0, longitude: $0.1))
        }
        let rect = try XCTUnwrap(WorldRect.fitting(points))
        XCTAssertEqual(rect.width, 10.0 / 360, accuracy: 1e-9, "Fiji to Samoa, not round the world")
        XCTAssertTrue(points.allSatisfy(rect.insetBy(dx: -1e-9, dy: -1e-9).contains))
        XCTAssertNil(WorldRect.fitting([WorldPoint]()))
        XCTAssertEqual(try XCTUnwrap(WorldRect.fitting([points[0]])).width, 0, accuracy: 1e-12)
    }

    // MARK: - Filter

    func testPlaceFilterIsAnOrdinaryFacet() {
        let inside = MapMedia.item("in", at: (15, 35)), outside = MapMedia.item("out", at: (50, 50))
        let missing = MapMedia.item("none", at: nil)
        var filter = PhotoFilter()
        XCTAssertFalse(filter.isActive)
        filter.place = .area(GeoArea(south: 10, north: 20, west: 30, east: 40))
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual([inside, outside, missing].map(PreparedPhotoFilter(filter).matches), [true, false, false])
        filter.place = .withoutLocation
        XCTAssertEqual([inside, outside, missing].map(PreparedPhotoFilter(filter).matches), [false, false, true])
        filter.excludedDecisionStates = [.yes]
        missing.setRating(.yes, ratedAt: Date())
        XCTAssertFalse(PreparedPhotoFilter(filter).matches(missing), "Facets intersect")
    }
}
