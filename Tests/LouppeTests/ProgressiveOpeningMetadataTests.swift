import Foundation
import XCTest
@testable import Louppe

@MainActor
final class ProgressiveOpeningMetadataTests: XCTestCase {
    func testReplacementAndChangedPairMembershipUpdatesAreRejected() throws {
        let fixture = try ArchiveMetadataFixture(names: ["PAIR.RAF", "PAIR.JPG"])
        defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source, pairingMode: .together)
        let opening = OpeningSessionState(snapshot: .init(items: inventory.items), viewMode: .gallery, sourceAccess: nil)
        let prepared = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) })
        let pair = try XCTUnwrap(prepared.first)
        XCTAssertEqual(opening.applyMetadata([.init(item: PhotoItem(primaryFile: pair.primaryFile))]), 0)
        try ArchiveMetadataFixture.jpeg(camera: "Changed camera").write(to: fixture.source.appendingPathComponent("PAIR.RAF"), options: .atomic)
        let fresh = try FolderScanner.prepareMetadata(in: FolderScanner.discoverInventory(fixture.source, pairingMode: .together),
            metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) })
        XCTAssertEqual(opening.applyMetadata(fresh.map { .init(item: $0) }), 0)
        XCTAssertFalse(opening.items.contains { opening.metadataIsReady(for: $0.id) })
        XCTAssertNil(opening.currentItem?.cameraModel)
    }

    func testObservationCannotChangeRestoredDecisions() throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        inventory.items[0].primaryFile.rating = .yes
        let opening = OpeningSessionState(snapshot: .init(items: inventory.items), viewMode: .gallery, sourceAccess: nil)
        let prepared = try FolderScanner.prepareMetadata(in: inventory, metadataReaderForTesting: { MetadataExtractor.scanInfo(for: $0) })
        let ready = try XCTUnwrap(prepared.first)
        ready.primaryFile.rating = .no
        XCTAssertEqual(opening.applyMetadata([.init(item: ready)]), 0)
        XCTAssertEqual(opening.currentItem?.rating, .yes)
        XCTAssertFalse(opening.metadataIsReady(for: "A.JPG"))
    }

    func testWorkerSuppressesProgressiveDetailsWithoutPreviewAndNeverSavesFailedFinalScan() async throws {
        let fixture = try ArchiveMetadataFixture(names: ["A.JPG"])
        defer { fixture.remove() }
        let persistence = ProgressiveMetadataPersistence()
        let updates = ProgressiveMetadataUpdates()
        _ = try await SessionOpeningWorker.prepare(folder: fixture.source, pairingMode: .separate,
            persistence: persistence, recorder: SessionOpeningRecorder(), allowsPreview: false, preview: { _ in },
            metadataReady: { updates.append($0) }, hooks: .init(metadataReader: { MetadataExtractor.scanInfo(for: $0) }))
        XCTAssertTrue(updates.items.isEmpty)
        let index = try fixture.index()
        do {
            _ = try await SessionOpeningWorker.prepare(folder: fixture.source, pairingMode: .separate,
                persistence: persistence, recorder: SessionOpeningRecorder(), preview: { _ in },
                metadataReady: { updates.append($0) }, hooks: .init(willBeginStage: { stage in
                    if stage == .finalIdentityValidation {
                        try Data("late source replacement".utf8).write(to: fixture.source.appendingPathComponent("A.JPG"), options: .atomic)
                    }
                }, metadataReader: { MetadataExtractor.scanInfo(for: $0) }, metadataIndex: index))
            XCTFail("partial observations must never turn a failed opening into a prepared session")
        } catch { XCTAssertFalse(error is CancellationError) }
        XCTAssertEqual(updates.items.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.cacheURL.path))
        let saves = await persistence.saveCount
        XCTAssertEqual(saves, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.source.appendingPathComponent(".louppe_session.json").path))
    }
}

private final class ProgressiveMetadataUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [OpeningMetadataUpdate] = []
    var items: [OpeningMetadataUpdate] { lock.lock(); defer { lock.unlock() }; return values }
    func append(_ value: OpeningMetadataUpdate) { lock.lock(); values.append(value); lock.unlock() }
}

private actor ProgressiveMetadataPersistence: SessionPersistenceClient {
    private(set) var saveCount = 0
    func read(for folder: URL, folderIdentity: SessionPersistence.SourceFolderIdentity,
              legacySidecarRelocationAuthorization: SessionPersistence.LegacySidecarRelocationAuthorization?) async -> SessionPersistence.ReadResult {
        .init(session: nil, origin: nil, problems: [], access: .init(id: UUID(), folderIdentity: folderIdentity, sidecarRevision: .absent))
    }
    func save(_ session: SessionFile, for folder: URL, sequence: UInt64,
              access: SessionPersistence.AccessContext) async -> SessionPersistence.SaveResult {
        saveCount += 1
        return .savedToSidecar
    }
}
