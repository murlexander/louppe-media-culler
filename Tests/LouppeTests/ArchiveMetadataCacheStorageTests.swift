import CryptoKit
import Foundation
import XCTest
@testable import Louppe

/// Compact v2 snapshots, v1 migration, pinned-folder protection and test-host
/// isolation. Disposable /private/tmp folders only; sparse files exercise byte
/// ceilings without allocating real storage.
final class ArchiveMetadataCacheStorageTests: XCTestCase {
    // MARK: Test-host isolation

    func testTestHostCachesUseDisposableRootsNotUserCaches() throws {
        XCTAssertTrue(RebuildableCacheLocation.isTestHost)
        let root = try XCTUnwrap(RebuildableCacheLocation.root).standardizedFileURL.path
        let userCaches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .standardizedFileURL.path
        XCTAssertFalse(root.hasPrefix(userCaches))
        XCTAssertTrue(root.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
        for url in [ArchiveMetadataIndex.defaultDirectory, ArchiveMetadataIndex.defaultLegacyDirectory,
                    ImagePipeline.sharedDiskCacheRoot, ImagePipeline.shared.diskCacheRootForTesting] {
            XCTAssertTrue(try XCTUnwrap(url).standardizedFileURL.path.hasPrefix(root + "/"))
        }

        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        // The ordinary scanner path creates its own default index.
        _ = try FolderScanner.scan(fixture.source) { _ in }
        let index = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source))
        XCTAssertTrue(index.cacheURL.standardizedFileURL.path.hasPrefix(root + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.cacheURL.path))
        XCTAssertNotNil(index.metadata(for: try XCTUnwrap(
            FolderScanner.discoverInventory(fixture.source).items.first).primaryFile))
        let userSnapshot = URL(fileURLWithPath: userCaches)
            .appendingPathComponent("com.alexandermarkin.louppe/archive-metadata-v2")
            .appendingPathComponent(index.cacheURL.lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: userSnapshot.path))
    }

    // MARK: Pinned protection

    // MARK: v1 migration

    func testV1SnapshotMigratesOnceWithoutRereadingThenIsRemoved() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG", "B.JPG"])
        defer { fixture.remove() }
        let legacy = fixture.root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let reads = ArchiveMetadataReads()
        _ = try fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: reads)
        XCTAssertEqual(reads.total, 2)
        let index = try fixture.index()
        let entries = try XCTUnwrap(index.storedEntriesForTesting())
        let legacyURL = legacy.appendingPathComponent(index.legacySnapshotNameForTesting)
        try SyntheticArchiveEntries.legacyJSON(entries, context: ArchiveMetadataIndex.currentContext).write(to: legacyURL)
        try FileManager.default.removeItem(at: index.cacheURL)

        func migratingIndex() throws -> ArchiveMetadataIndex {
            try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
                                               legacyCacheDirectory: legacy))
        }
        let migrating = try migratingIndex()
        XCTAssertTrue(migrating.isMigratingForTesting)
        let items = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(fixture.source),
            metadataReaderForTesting: { reads.read($0) }, metadataIndex: migrating)
        XCTAssertEqual(reads.total, 2, "v1 observations are reused, not reread")
        XCTAssertTrue(items.allSatisfy { $0.cameraModel == "Archive camera" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.cacheURL.path), "unchanged v1 still writes v2 once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(try migratingIndex().storedEntriesForTesting(), entries)
        XCTAssertFalse(try migratingIndex().isMigratingForTesting)
        let bytes = try Data(contentsOf: index.cacheURL)
        _ = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(fixture.source),
            metadataReaderForTesting: { reads.read($0) }, metadataIndex: migratingIndex())
        XCTAssertEqual(reads.total, 2)
        XCTAssertEqual(try Data(contentsOf: index.cacheURL), bytes, "warm v2 reopen skips encoding and I/O")
        try fixture.assertOriginalBytes()
    }

    func testV1MigrationRejectsForeignContextAndIgnoresLegacyWhenV2IsValid() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let legacy = fixture.root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let reads = ArchiveMetadataReads()
        _ = try fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: reads)
        let index = try fixture.index()
        let entries = try XCTUnwrap(index.storedEntriesForTesting())
        let legacyURL = legacy.appendingPathComponent(index.legacySnapshotNameForTesting)
        try SyntheticArchiveEntries.legacyJSON(entries, context: ArchiveMetadataIndex.currentContext).write(to: legacyURL)
        let withValidV2 = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
                                                             legacyCacheDirectory: legacy))
        XCTAssertFalse(withValidV2.isMigratingForTesting)

        try FileManager.default.removeItem(at: index.cacheURL)
        try SyntheticArchiveEntries.legacyJSON(entries, context: "1|Mars/Olympus|Version 1").write(to: legacyURL)
        let foreign = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
                                                         legacyCacheDirectory: legacy))
        XCTAssertFalse(foreign.isMigratingForTesting)
        _ = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(fixture.source),
            metadataReaderForTesting: { reads.read($0) }, metadataIndex: foreign)
        XCTAssertEqual(reads.total, 2, "a foreign-context v1 snapshot is not reused")
    }

    // MARK: v2 validation

    func testV2ContextMismatchRereadsAndRewritesForNewContext() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let reads = ArchiveMetadataReads()
        let first = try XCTUnwrap(fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: reads).first)
        XCTAssertNotNil(try fixture.index().metadata(for: first.primaryFile))
        let other = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
                                                       interpretationContext: "2|Pacific/Auckland|Version 99"))
        XCTAssertNil(other.metadata(for: first.primaryFile))
        _ = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(fixture.source),
            metadataReaderForTesting: { reads.read($0) }, metadataIndex: other)
        XCTAssertEqual(reads.total, 2)
        XCTAssertNil(try fixture.index().metadata(for: first.primaryFile), "current context no longer matches")
    }

    func testCorruptTruncatedUnsupportedAndOversizedV2NeverDecodeOrCrash() throws {
        let context = "ctx", folder = "/Volumes/Archive/Photos"
        let entries = SyntheticArchiveEntries.make(count: 300, root: folder)
        let data = try XCTUnwrap(ArchiveMetadataIndex.encode(entries, context: context, folderPath: folder))
        let decoded = try XCTUnwrap(ArchiveMetadataIndex.decode(data, context: context, folderPath: folder))
        XCTAssertEqual(decoded.count, entries.count)
        for entry in entries { XCTAssertEqual(decoded[entry.path], entry) }
        XCTAssertNil(ArchiveMetadataIndex.decode(data, context: "other", folderPath: folder))
        XCTAssertNil(ArchiveMetadataIndex.decode(data, context: context, folderPath: folder + "2"))
        for length in stride(from: 0, to: data.count, by: max(1, data.count / 997)) {
            XCTAssertNil(ArchiveMetadataIndex.decode(data.prefix(length), context: context, folderPath: folder))
        }
        var generator = SyntheticArchiveEntries.Generator(seed: 7)
        for _ in 0..<500 {
            var damaged = data
            let offset = Int(generator.next() % UInt64(damaged.count))
            damaged[offset] ^= UInt8(1 + generator.next() % 255)
            XCTAssertNil(ArchiveMetadataIndex.decode(damaged, context: context, folderPath: folder))
        }
        var unsupported = data
        unsupported[4] = 3
        XCTAssertNil(ArchiveMetadataIndex.decode(unsupported, context: context, folderPath: folder))
        var oversized = data
        oversized.append(Data(count: ArchiveMetadataIndex.maximumSnapshotBytes + 1 - data.count))
        XCTAssertNil(ArchiveMetadataIndex.decode(oversized, context: context, folderPath: folder))

        // Payloads with a valid digest but arbitrary contents still fail closed.
        let header = Data(data.prefix(5))
        for _ in 0..<2_000 {
            var payload = header
            let length = Int(generator.next() % 160)
            for _ in 0..<length { payload.append(UInt8(truncatingIfNeeded: generator.next())) }
            if generator.next() % 2 == 0 { payload.replaceSubrange(5..<5, with: data[5..<min(data.count - 32, 40)]) }
            payload.append(contentsOf: TestDigest.of(payload))
            _ = ArchiveMetadataIndex.decode(payload, context: context, folderPath: folder)
        }
        // A digest-valid header claiming more entries than the cap is rejected.
        XCTAssertNil(ArchiveMetadataIndex.decode(
            SyntheticArchiveEntries.forgedCount(ArchiveMetadataIndex.maximumEntries + 1, context: context, folder: folder),
            context: context, folderPath: folder))
    }

    /// An opening's post-Ready commit and background pin preparation can both
    /// write one folder's snapshot; the producer that read an older snapshot
    /// must not replace a newer one.
    func testOlderProducerNeverReplacesANewerSnapshot() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("LouppeStaleCommit-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let cache = root.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: folder.appendingPathComponent("A.JPG"))
        let reader: @Sendable (URL) throws -> MetadataExtractor.ScanInfo = { _ in .init(cameraModel: "Probe") }
        func scan(_ index: ArchiveMetadataIndex) throws -> [PhotoItem] {
            try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(folder),
                metadataReaderForTesting: reader, metadataIndex: index, commitsMetadataIndex: false)
        }
        let older = try XCTUnwrap(ArchiveMetadataIndex(folder: folder, cacheDirectory: cache))
        let olderItems = try scan(older)
        try Data("b".utf8).write(to: folder.appendingPathComponent("B.JPG"))
        let newer = try XCTUnwrap(ArchiveMetadataIndex(folder: folder, cacheDirectory: cache))
        XCTAssertTrue(newer.commit(try scan(newer)))
        XCTAssertFalse(older.commit(olderItems), "a superseded producer wrote over a newer snapshot")
        let stored = try XCTUnwrap(ArchiveMetadataIndex(folder: folder, cacheDirectory: cache)?.storedEntriesForTesting())
        XCTAssertEqual(stored.count, 2)
        // A producer that read the current snapshot may still replace it.
        try Data("c".utf8).write(to: folder.appendingPathComponent("C.JPG"))
        let current = try XCTUnwrap(ArchiveMetadataIndex(folder: folder, cacheDirectory: cache))
        XCTAssertTrue(current.commit(try scan(current)))
        XCTAssertEqual(try XCTUnwrap(ArchiveMetadataIndex(folder: folder, cacheDirectory: cache)?.storedEntriesForTesting()).count, 3)
    }

    func testDigestValidOversizedTablesAreRejectedBeforeAllocation() throws {
        let context = "test-context", folder = "/private/tmp/forged-tables"
        // At the bound: ten strings per possible entry still decode (empty).
        let atBound = SyntheticArchiveEntries.forgedStringTable(
            ArchiveMetadataIndex.maximumEntries * 10, context: context, folder: folder)
        XCTAssertNotNil(ArchiveMetadataIndex.decode(atBound, context: context, folderPath: folder))
        // One more than any valid snapshot can reference is refused.
        let beyond = SyntheticArchiveEntries.forgedStringTable(
            ArchiveMetadataIndex.maximumEntries * 10 + 1, context: context, folder: folder)
        XCTAssertNil(ArchiveMetadataIndex.decode(beyond, context: context, folderPath: folder))
    }

    func testCorruptOnDiskV2RebuildsWithoutSourceWrites() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let reads = ArchiveMetadataReads()
        _ = try fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: reads)
        let cache = try fixture.index().cacheURL
        var bytes = try Data(contentsOf: cache)
        bytes[bytes.count / 2] ^= 0x5A
        try bytes.write(to: cache)
        let items = try fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: reads)
        XCTAssertEqual(reads.total, 2)
        XCTAssertEqual(items.first?.cameraModel, "Archive camera")
        XCTAssertNotNil(try fixture.index().storedEntriesForTesting(), "the rebuilt snapshot is valid v2")
        try fixture.assertOriginalBytes()
    }

    // MARK: Capacity and size

    // MARK: Helpers

    static func bookmarks() -> SecurityScopedFolderBookmarks.Operations {
        .init(resolve: { data in
            guard let string = String(data: data, encoding: .utf8), let url = URL(string: string) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .init(url: url, isStale: false)
        }, create: { Data($0.absoluteString.utf8) },
        exists: { FileManager.default.fileExists(atPath: $0.path) },
        access: .init(start: { _ in true }, stop: { _ in }))
    }
}

enum TestDigest {
    static func of(_ data: Data) -> [UInt8] { Array(SHA256.hash(data: data)) }
}

/// Realistic archive-like entries: one volume, sorted camera folders, a few
/// cameras/lenses, repeating exposure values and EXIF capture dates.
enum SyntheticArchiveEntries {
    struct Generator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    static func make(count: Int, root: String) -> [ArchiveMetadataIndex.Entry] {
        var generator = Generator(seed: 42)
        let cameras = ["X-T50", "NIKON Z 6_2", "X100VI", "ILCE-7M4"]
        let lenses = ["XF16-50mmF2.8-4.8 R LM WR", "NIKKOR Z 24-70mm f/4 S", "XF23mmF2 R WR", "FE 35mm F1.8"]
        let films = ["Classic Chrome", "Provia/Standard", "Acros"]
        let apertures = [1.4, 2.0, 2.8, 4.0, 5.6, 8.0, 11.0]
        let shutters = [1.0 / 4000, 1.0 / 1000, 1.0 / 250, 1.0 / 125, 1.0 / 60, 1.0 / 30]
        let isos = [125.0, 200, 400, 800, 1600, 3200, 6400]
        let extensions = ["RAF", "NEF", "jxl", "JPG"]
        var entries: [ArchiveMetadataIndex.Entry] = []
        entries.reserveCapacity(count)
        var inode: UInt64 = 3_000_000
        for index in 0..<count {
            let roll = generator.next()
            inode &+= 1 + roll % 3
            let reference = 600_000_000 + Double(index * 7)
            let unix = Int64(reference) + 978_307_200
            var time = time_t(unix)
            var parts = tm()
            gmtime_r(&time, &parts)
            let raw = String(format: "%04d:%02d:%02d %02d:%02d:%02d", parts.tm_year + 1900, parts.tm_mon + 1,
                             parts.tm_mday, parts.tm_hour, parts.tm_min, parts.tm_sec)
            let folder = String(format: "%04d/%02d%%20shoot%%20%04d", parts.tm_year + 1900, parts.tm_mon + 1, index / 400)
            let path = "\(root)/\(folder)/DSCF\(String(format: "%06d", index)).\(extensions[index % 4])"
            let copied = 1_700_000_000 + Int64(index / 10)
            let identity = FileOperationJournal.FileIdentity(volumeRootPath: "/Volumes/WORK_FAST_A",
                volumeUUIDString: "E639F2A1-9378-30D5-9F66-48893D73FC6C", systemNumber: 16_777_239,
                fileNumber: inode, logicalSize: 20_000_000 + Int64(roll % 40_000_000),
                modificationTime: .init(seconds: unix, nanoseconds: 0),
                statusChangeTime: .init(seconds: copied, nanoseconds: 0),
                birthTime: .init(seconds: copied, nanoseconds: 0))
            let usesFileDate = index % 10 == 9
            let capture = ArchiveMetadataIndex.Capture(
                date: Date(timeIntervalSinceReferenceDate: usesFileDate ? reference : reference + 0.125),
                source: usesFileDate ? "fileCreation" : "exifOriginal",
                rawDateTime: usesFileDate ? nil : raw, subsecondDigits: usesFileDate ? nil : "125",
                utcOffset: usesFileDate ? nil : "+01:00", assumedTimeZoneIdentifier: nil)
            let camera = index % 4
            let metadata = ArchiveMetadataIndex.Metadata(capture: capture,
                camera: usesFileDate ? nil : cameras[camera], lens: usesFileDate ? nil : lenses[camera],
                film: camera == 0 || camera == 2 ? films[Int(roll % 3)] : nil,
                aperture: usesFileDate ? nil : apertures[Int(roll % 7)],
                shutter: usesFileDate ? nil : shutters[Int((roll >> 8) % 6)],
                iso: usesFileDate ? nil : isos[Int((roll >> 16) % 7)],
                duration: nil, width: nil, height: nil, videoCodec: nil, frameRate: nil,
                videoPlayable: false, audioCodec: nil, audioPlayable: false)
            entries.append(.init(path: path, identity: identity, metadata: metadata))
        }
        return entries
    }

    /// The exact v1 writer layout: one JSON envelope with encoded entries.
    static func legacyJSON(_ entries: [ArchiveMetadataIndex.Entry], context: String) throws -> Data {
        let encoder = JSONEncoder()
        var data = Data("{\"schemaVersion\":1,\"context\":".utf8)
        data.append(try encoder.encode(context))
        data.append(Data(",\"entries\":[".utf8))
        for (offset, entry) in entries.enumerated() {
            if offset > 0 { data.append(44) }
            data.append(try encoder.encode(entry))
        }
        data.append(Data("]}".utf8))
        return data
    }

    /// Valid magic/version/digest with empty tables and a forged entry count.
    static func forgedCount(_ count: Int, context: String, folder: String) -> Data {
        var bytes: [UInt8] = [0x4C, 0x50, 0x4D, 0x49, 2]
        func varint(_ value: UInt64) {
            var value = value
            while value >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: value) | 0x80); value >>= 7 }
            bytes.append(UInt8(value))
        }
        // Context, folder binding (path-bound default) and writer folder path.
        for string in [context, folder, folder] { varint(UInt64(string.utf8.count)); bytes += Array(string.utf8) }
        varint(0); varint(0); varint(0)
        varint(UInt64(count))
        bytes += [UInt8](repeating: 0, count: 64)
        bytes += TestDigest.of(Data(bytes))
        return Data(bytes)
    }

    /// Digest-valid snapshot whose string table holds `count` empty strings
    /// and no entries: small on disk, large once decoded.
    static func forgedStringTable(_ count: Int, context: String, folder: String) -> Data {
        var bytes: [UInt8] = [0x4C, 0x50, 0x4D, 0x49, 2]
        func varint(_ value: UInt64) {
            var value = value
            while value >= 0x80 { bytes.append(UInt8(truncatingIfNeeded: value) | 0x80); value >>= 7 }
            bytes.append(UInt8(value))
        }
        for string in [context, folder, folder] { varint(UInt64(string.utf8.count)); bytes += Array(string.utf8) }
        varint(0)
        varint(UInt64(count))
        bytes += [UInt8](repeating: 0, count: count)
        varint(0); varint(0)
        bytes += TestDigest.of(Data(bytes))
        return Data(bytes)
    }
}
