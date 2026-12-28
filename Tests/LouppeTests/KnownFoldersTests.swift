import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import Louppe

extension ArchiveMetadataCacheStorageTests {
    func testWarmUseKeepsSnapshotAheadOfNewerFolders() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let items = try fixture.prepare(FolderScanner.discoverInventory(fixture.source), reads: ArchiveMetadataReads())
        let url = try fixture.index().cacheURL
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)], ofItemAtPath: url.path)
        let index = try fixture.index()
        let bytes = try Data(contentsOf: url)
        for value in 0..<ArchiveMetadataIndex.maximumFolderSnapshots {
            let sibling = fixture.cache.appendingPathComponent(ArchiveMetadataFixture.snapshotName(value))
            try Data("disposable observation".utf8).write(to: sibling)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: sibling.path)
        }
        XCTAssertTrue(SessionOpeningMetadataCommit(index: index, items: items).run(isCancelled: { false }))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(index.maintenanceRunsForTesting, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.cache.path).count, 257,
                       "unchanged warm use must run no maintenance")
        let other = fixture.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try ArchiveMetadataFixture.jpeg(camera: "New").write(to: other.appendingPathComponent("B.JPG"))
        _ = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(other),
            metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) },
            metadataIndex: ArchiveMetadataIndex(folder: other, cacheDirectory: fixture.cache))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "use date protects it during another folder's maintenance")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.cache.path).count, 256)
        print("KNOWN warm unchanged maintenance runs=\(index.maintenanceRunsForTesting)")
    }
}

extension ArchiveMetadataIndexTests {
    func testLegacyLocalizedContextMigratesOnce() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        let old = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
            interpretationContext: ArchiveMetadataIndex.legacyLocalizedContext))
        _ = try FolderScanner.prepareMetadata(in: inventory,
            metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) }, metadataIndex: old)
        let bytes = try Data(contentsOf: old.cacheURL)
        let index = try fixture.index()
        XCTAssertTrue(index.isMigratingForTesting)
        XCTAssertNotNil(index.metadata(for: inventory.items[0].primaryFile))
        let reads = ArchiveMetadataReads()
        let items = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { reads.read($0) },
                                                     metadataIndex: index, commitsMetadataIndex: false)
        XCTAssertTrue(SessionOpeningMetadataCommit(index: index, items: items).run(isCancelled: { false }))
        XCTAssertEqual(reads.total, 0)
        XCTAssertNotEqual(try Data(contentsOf: old.cacheURL), bytes)
        let rewritten = try fixture.index()
        XCTAssertFalse(rewritten.isMigratingForTesting)
        XCTAssertNotNil(rewritten.metadata(for: inventory.items[0].primaryFile))
        XCTAssertFalse(SessionOpeningMetadataCommit(index: rewritten, items: items).run(isCancelled: { false }))
        XCTAssertEqual(rewritten.maintenanceRunsForTesting, 0)
        let legacy = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
            interpretationContext: ArchiveMetadataIndex.legacyLocalizedContext))
        XCTAssertNil(legacy.metadata(for: inventory.items[0].primaryFile), "rewritten cache no longer uses localized context")
    }

    func testContextMigrationKeepsSchemaZoneAndOSBuildStrict() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        let contexts = [ArchiveMetadataIndex.currentContext, ArchiveMetadataIndex.legacyLocalizedContext]
        for context in contexts {
            let parts = context.components(separatedBy: "|")
            for offset in parts.indices {
                var foreign = parts
                foreign[offset] += "-foreign"
                let writer = try XCTUnwrap(ArchiveMetadataIndex(folder: fixture.source, cacheDirectory: fixture.cache,
                    interpretationContext: foreign.joined(separator: "|")))
                _ = try FolderScanner.prepareMetadata(in: inventory,
                    metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) }, metadataIndex: writer)
                XCTAssertNil(try fixture.index().metadata(for: inventory.items[0].primaryFile))
            }
        }
    }
}

extension InstantOpeningTests {
}

#if LOUPPE_TEST_SEAMS
extension LouppeSpeedOpeningSessionViewTests {
    private func knownDocuments(in view: NSView) -> [ReviewCollectionDocument] {
        (view as? ReviewCollectionDocument).map { [$0] } ?? view.subviews.flatMap { knownDocuments(in: $0) }
    }
}
#endif
