import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Sessions saved by older versions open, and nothing replaces them before the user agrees.
@MainActor
final class OldSessionTests: SessionDurabilityTestCase {
    func testSchemaFourPairedEntryCannotReplaceValidSidecar() async throws {
        let fixture = try makeFixture(named: "InvalidPairedWriteContract")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let identity = try FileOperationJournal.captureIdentity(
            at: fixture.photos.appendingPathComponent("A.png")
        )
        let valid = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil,
                    fileIdentity: identity
                )
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let validResult = await persistence.save(
            valid,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(validResult, .savedToSidecar)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let lastKnownGood = try Data(contentsOf: sidecar)

        var invalid = valid
        invalid.scannedAt = Date(timeIntervalSince1970: 2)
        invalid.entries[0].pairedFilename = "A.JPG"
        let invalidResult = await persistence.save(
            invalid,
            for: fixture.photos,
            sequence: 2
        )
        XCTAssertEqual(invalidResult, .rejectedInvalidSnapshot)
        XCTAssertEqual(try Data(contentsOf: sidecar), lastKnownGood)
    }

    func testLegacySidecarMigratesAutomaticallyWhenEveryFilenameIsPresent() async throws {
        let fixture = try makeFixture(named: "LegacyConfirmation")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let legacy = SessionFile(
            version: 2,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil
                )
            ]
        )
        try writeSession(legacy, to: sidecar)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup)
        )

        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        let migrated = try await waitForSidecar(in: fixture.photos) {
            $0.version == SessionConstants.currentSchemaVersion
                && $0.snapshotGeneration == 1
                && $0.entries.first?.fileIdentity != nil
        }
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertFalse(store.isLegacySessionMigrationConfirmationPresented)
        XCTAssertTrue(store.canExport)
        XCTAssertTrue(store.canCleanUp)
        XCTAssertEqual(migrated.entries.first?.rating, Rating.yes.rawValue)
    }

    func testLegacyDifferentPathOffersOpenAnywayAndMigratesExactMatches() async throws {
        let fixtureRoot = URL(
            fileURLWithPath:
                "/private/tmp/Louppe-LegacyDifferentPath-\(UUID().uuidString)",
            isDirectory: true
        )
        let fixture = Fixture(
            root: fixtureRoot,
            photos: fixtureRoot.appendingPathComponent(
                "Photos",
                isDirectory: true
            ),
            backup: fixtureRoot.appendingPathComponent(
                "Backup",
                isDirectory: true
            )
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.createDirectory(
            at: fixture.photos,
            withIntermediateDirectories: true
        )
        let nestedFolder = fixture.photos.appendingPathComponent(
            "textures",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: nestedFolder,
            withIntermediateDirectories: true
        )
        try Data(
            contentsOf: URL(
                fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png"
            )
        ).write(
            to: nestedFolder.appendingPathComponent("A.png")
        )
        let openedFolder = fixture.photos
        let scanned = try FolderScanner.scan(openedFolder) { _ in }
        XCTAssertEqual(
            scanned.first?.individualFiles.first?.legacyPersistenceID,
            "textures/A.png"
        )
        let sidecar = openedFolder.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let legacy = SessionFile(
            version: 2,
            sourcePath: fixture.root
                .appendingPathComponent("Previous Photos")
                .path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "textures/A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil
                )
            ]
        )
        try writeSession(legacy, to: sidecar)
        let originalSidecar = try Data(contentsOf: sidecar)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup)
        )

        store.openFolder(openedFolder)
        try await waitForScanError(
            containing: "saved ratings from a different location",
            in: store
        )
        XCTAssertTrue(store.canOpenMismatchedSessionAnyway)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalSidecar)

        store.openMismatchedSessionAnyway()
        do {
            try await waitForReadySession(store)
        } catch {
            XCTFail(
                "Open Anyway did not reach one-item ready state; phase=\(store.phase), "
                    + "items=\(store.items.count), error=\(store.scanError ?? "none"), "
                    + "legacyConfirmation=\(store.isLegacySessionMigrationConfirmationPresented)"
            )
            return
        }
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertFalse(store.canOpenMismatchedSessionAnyway)

        let migrated = try await waitForSidecar(in: openedFolder) {
            $0.version == SessionConstants.currentSchemaVersion
                && $0.sourcePath == openedFolder.standardizedFileURL.path
                && $0.entries.first?.fileIdentity != nil
        }
        XCTAssertEqual(migrated.entries.first?.rating, Rating.yes.rawValue)
    }

    func testLegacyOpenAnywayAuthorizationRejectsChangedSidecar() async throws {
        let fixture = try makeFixture(named: "LegacyAuthorizationRevision")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        var legacy = SessionFile(
            version: 2,
            sourcePath: fixture.root.appendingPathComponent("Old").path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil
                )
            ]
        )
        try writeSession(legacy, to: sidecar)
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let folderIdentity = try SessionPersistence.SourceFolderIdentity
            .capture(at: fixture.photos)
        let firstRead = await persistence.read(
            for: fixture.photos,
            folderIdentity: folderIdentity
        )
        let authorization = try XCTUnwrap(
            firstRead.legacySidecarRelocationAuthorization
        )

        legacy.scannedAt = Date(timeIntervalSince1970: 2)
        try writeSession(legacy, to: sidecar)
        let secondRead = await persistence.read(
            for: fixture.photos,
            folderIdentity: folderIdentity,
            legacySidecarRelocationAuthorization: authorization
        )

        XCTAssertNil(secondRead.session)
        XCTAssertNotNil(secondRead.blockingMessage)
        XCTAssertNotEqual(
            secondRead.legacySidecarRelocationAuthorization,
            authorization
        )
    }

    func testLegacyPathBackupCanBeReviewedAndClosedWithoutMigration() async throws {
        let fixture = try makeFixture(named: "LegacyPathBackup")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.createDirectory(
            at: fixture.backup,
            withIntermediateDirectories: true
        )
        let oldBackup = legacyPathBackupURL(
            for: fixture.photos,
            in: fixture.backup
        )
        let legacy = SessionFile(
            version: 3,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.no.rawValue,
                    ratedAt: nil
                )
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        try writeSession(legacy, to: oldBackup)
        let originalBackup = try Data(contentsOf: oldBackup)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup)
        )

        store.openFolder(fixture.photos)
        try await waitForLegacyMigrationConfirmation(in: store)
        XCTAssertEqual(store.items.first?.rating, .no)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertEqual(try Data(contentsOf: oldBackup), originalBackup)

        store.closeLegacySessionWithoutMigrating()
        guard case .welcome = store.phase else {
            return XCTFail("Close Folder must leave the legacy review session")
        }
        XCTAssertNil(store.sourceFolder)
        XCTAssertNil(store.persistenceWarning)
        XCTAssertFalse(store.canRetryPersistence)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertEqual(
            try Data(contentsOf: oldBackup),
            originalBackup,
            "cancelling legacy recovery must preserve its only saved copy"
        )
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).count,
            1,
            "cancelling must not create a new identity-keyed backup"
        )
    }

    func testUnmatchedLegacyEntryCanBeForgottenAfterExplicitConfirmation() async throws {
        let fixture = try makeFixture(named: "LegacyMissing")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let a = fixture.photos.appendingPathComponent("A.png")
        let b = fixture.photos.appendingPathComponent("B.png")
        try Data(contentsOf: a).write(to: b)
        let legacy = SessionFile(
            version: 2,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil
                ),
                SessionEntry(
                    filename: "B.png",
                    pairedFilename: nil,
                    rating: Rating.no.rawValue,
                    ratedAt: nil
                ),
            ]
        )
        let legacySave = await persistence.save(
            legacy,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(legacySave, .savedToSidecar)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let originalSidecar = try Data(contentsOf: sidecar)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backupFile)
        try FileManager.default.moveItem(
            at: b,
            to: fixture.root.appendingPathComponent("B-away.png")
        )

        let storePersistence = SessionPersistence(
            backupDirectory: fixture.backup
        )
        let store = SessionStore(persistence: storePersistence)
        store.openFolder(fixture.photos)
        try await waitForLegacyMigrationConfirmation(in: store)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertEqual(store.legacySessionMigrationMissingFileCount, 1)
        XCTAssertTrue(store.isSessionCommandPresentationActive)
        XCTAssertFalse(store.canExport)
        XCTAssertFalse(store.canCleanUp)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalSidecar)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)

        let terminationSave = await store.saveSessionForTermination()
        XCTAssertNil(terminationSave)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalSidecar)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)

        store.closeLegacySessionWithoutMigrating()
        guard case .welcome = store.phase else {
            return XCTFail("Close Folder must leave the legacy review session")
        }
        XCTAssertEqual(store.legacySessionMigrationMissingFileCount, 0)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalSidecar)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)

        let migrationStore = SessionStore(persistence: storePersistence)
        migrationStore.openFolder(fixture.photos)
        try await waitForLegacyMigrationConfirmation(in: migrationStore)
        XCTAssertEqual(migrationStore.legacySessionMigrationMissingFileCount, 1)
        migrationStore.confirmLegacySessionMigration()

        let migrated = try await waitForSidecar(in: fixture.photos) {
            $0.version == SessionConstants.currentSchemaVersion
                && $0.entries.count == 1
                && $0.entries.first?.fileIdentity != nil
        }
        XCTAssertFalse(
            migrationStore.isLegacySessionMigrationConfirmationPresented
        )
        XCTAssertEqual(migrationStore.legacySessionMigrationMissingFileCount, 0)
        XCTAssertEqual(migrated.entries.first?.filename, "A.png")
        XCTAssertEqual(migrated.entries.first?.rating, Rating.yes.rawValue)
        XCTAssertFalse(migrated.entries.contains { $0.filename == "B.png" })
    }

    func testLegacySidecarKeepsNamesThatDifferOnlyInUnicodeSpelling() async throws {
        let fixture = try makeFixture(named: "UnicodeSpelling")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let entries = zip(["caf\u{00E9}.NEF", "cafe\u{0301}.NEF"], [Rating.yes, .no]).map {
            SessionEntry(filename: $0, pairedFilename: nil, rating: $1.rawValue, ratedAt: nil)
        }
        _ = await persistence.save(
            SessionFile(version: 2, sourcePath: fixture.photos.path, scannedAt: Date(), entries: entries),
            for: fixture.photos, sequence: 1)

        let loaded = await persistence.read(for: fixture.photos)
        // Swift calls the two names equal, so compare their bytes.
        func bytes(_ entries: [SessionEntry]) -> Set<Data> {
            Set(entries.map { Data("\($0.filename)=\($0.rating)".utf8) })
        }
        XCTAssertEqual(bytes(try XCTUnwrap(loaded.session).entries), bytes(entries))
    }

    private func waitForScanError(
        containing text: String,
        in store: SessionStore
    ) async throws {
        for _ in 0..<240 {
            if case .welcome = store.phase,
               store.scanError?.contains(text) == true {
                return
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw WaitError.timedOut
    }

    private func waitForLegacyMigrationConfirmation(
        in store: SessionStore
    ) async throws {
        for _ in 0..<240 {
            if case .ready = store.phase,
               store.isLegacySessionMigrationConfirmationPresented {
                return
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw WaitError.timedOut
    }

    private func legacyPathBackupURL(
        for folder: URL,
        in backupDirectory: URL
    ) -> URL {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in folder.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return backupDirectory.appendingPathComponent(
            String(format: "%016llx.json", hash)
        )
    }
}
