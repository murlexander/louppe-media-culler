import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Ratings follow photos and folders that were renamed or moved, and never reach a replacement.
@MainActor
final class MovedPhotoSessionTests: SessionDurabilityTestCase {
    func testSamePathReplacementOpensAndPreservesSavedRatingsInRecovery() async throws {
        let fixture = try makeFixture(named: "ReplacementConflict")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1),
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: source
                    )
                )
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let savedResult = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(savedResult, .savedToSidecar)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let savedSidecar = try Data(contentsOf: sidecar)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let savedBackup = try Data(contentsOf: backupFile)

        try FileManager.default.moveItem(
            at: source,
            to: fixture.root.appendingPathComponent("Original.png")
        )
        let replacementFixture = URL(
            fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_32x32.png"
        )
        try Data(contentsOf: replacementFixture).write(to: source)

        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup)
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        XCTAssertNil(store.scanError)
        XCTAssertFalse(store.canOpenIdentityConflictAsNewSession)
        XCTAssertEqual(store.items.first?.rating, .undecided)
        XCTAssertEqual(store.pendingSessionRecoveryEntries.first?.entry.rating, "yes")

        let saveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(saveFinished)
        XCTAssertNil(store.persistenceWarning)
        let replaced = try XCTUnwrap(readSidecar(in: fixture.photos))
        XCTAssertEqual(replaced.entries.count, 1)
        XCTAssertEqual(replaced.entries.first?.rating, Rating.undecided.rawValue)
        XCTAssertEqual(replaced.recoveryEntries?.first?.entry.rating, "yes")
        XCTAssertEqual(replaced.recoveryEntries?.first?.entry.fileIdentity, saved.entries.first?.fileIdentity)
        XCTAssertFalse(savedSidecar.isEmpty)
        XCTAssertFalse(savedBackup.isEmpty)
    }

    func testMissingPhysicalFileRatingSurvivesAutosaveAndReturns() async throws {
        let fixture = try makeFixture(named: "MissingFileRetention")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let a = fixture.photos.appendingPathComponent("A.png")
        let b = fixture.photos.appendingPathComponent("B.png")
        try Data(contentsOf: a).write(to: b)
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.undecided.rawValue,
                    ratedAt: nil,
                    fileIdentity: try FileOperationJournal.captureIdentity(at: a)
                ),
                SessionEntry(
                    filename: "B.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1),
                    fileIdentity: try FileOperationJournal.captureIdentity(at: b)
                ),
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let initialSave = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let temporarilyAway = fixture.root.appendingPathComponent("B-away.png")
        try FileManager.default.moveItem(at: b, to: temporarilyAway)

        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store, expectedItems: 1)
        _ = await store.saveSessionForTermination()
        let retained = try await waitForSidecar(in: fixture.photos) { session in
            session.entries.contains {
                $0.filename == "B.png"
                    && $0.rating == Rating.yes.rawValue
                    && $0.fileIdentity != nil
            }
        }
        XCTAssertEqual(retained.entries.count, 2)

        try FileManager.default.moveItem(at: temporarilyAway, to: b)
        store.rescan()
        try await waitForReadySession(
            store,
            expectedItems: 2,
            requiresTransitionToFinish: true
        )
        XCTAssertEqual(
            store.items.first(where: { $0.id == "B.png" })?.rating,
            .yes,
            "the exact returning physical file must recover its retained decision"
        )
        _ = await store.saveSessionForTermination()
    }

    func testVerifiedPhysicalRenameCarriesRatingToNewFileID() async throws {
        let fixture = try makeFixture(named: "PhysicalRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let original = fixture.photos.appendingPathComponent("A.png")
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1),
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: original
                    )
                ),
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let initialSave = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let renamed = fixture.photos.appendingPathComponent("Renamed.png")
        try FileManager.default.moveItem(at: original, to: renamed)

        let storePersistence = SessionPersistence(
            backupDirectory: fixture.backup
        )
        let store = SessionStore(persistence: storePersistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        XCTAssertNil(store.scanError)
        XCTAssertEqual(store.items.first?.id, "Renamed.png")
        XCTAssertEqual(store.items.first?.rating, .yes)
        _ = await store.saveSessionForTermination()

        let migrated = try await waitForSidecar(in: fixture.photos) { session in
            session.entries.count == 1
                && session.entries.first?.filename == "Renamed.png"
                && session.entries.first?.rating == Rating.yes.rawValue
        }
        XCTAssertFalse(migrated.entries.contains { $0.filename == "A.png" })
    }

    func testVerifiedFolderRenameKeepsRatingsAndUpdatesSourcePath() async throws {
        let fixture = try makeFixture(named: "FolderRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1),
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: source
                    )
                ),
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let initialSave = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let renamedFolder = fixture.root.appendingPathComponent(
            "Renamed Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: renamedFolder
        )

        let storePersistence = SessionPersistence(
            backupDirectory: fixture.backup
        )
        let store = SessionStore(persistence: storePersistence)
        store.openFolder(renamedFolder)
        try await waitForReadySession(store)
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertNil(store.scanError)
        _ = await store.saveSessionForTermination()

        let migrated = try await waitForSidecar(in: renamedFolder) {
            $0.sourcePath == renamedFolder.path
                && $0.entries.first?.rating == Rating.yes.rawValue
        }
        XCTAssertEqual(migrated.entries.count, 1)
    }

    func testRelocatedSidecarWithoutPhysicalMatchOpensAndRetainsOldDecisions() async throws {
        let fixture = try makeFixture(named: "UnverifiedRelocation")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: nil,
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: source
                    )
                ),
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let initialSave = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let originalSidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let unrelated = fixture.root.appendingPathComponent(
            "Unrelated",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: unrelated,
            withIntermediateDirectories: true
        )
        try Data(contentsOf: source).write(
            to: unrelated.appendingPathComponent("B.png")
        )
        let copiedSidecar = unrelated.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let preservedData = try Data(contentsOf: originalSidecar)
        try preservedData.write(to: copiedSidecar)

        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup)
        )
        store.openFolder(unrelated)
        try await waitForReadySession(store)
        XCTAssertNil(store.scanError)
        XCTAssertEqual(store.items.first?.id, "B.png")
        XCTAssertEqual(store.items.first?.rating, .undecided)
        XCTAssertEqual(store.pendingSessionRecoveryEntries.first?.entry.filename, "A.png")
        let saveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(saveFinished)

        let replaced = try XCTUnwrap(readSidecar(in: unrelated))
        XCTAssertEqual(replaced.sourcePath, unrelated.path)
        XCTAssertEqual(replaced.entries.map(\.filename), ["B.png"])
        XCTAssertEqual(replaced.recoveryEntries?.first?.entry.rating, "yes")
    }

    func testRenamedOriginalLetsSamePathReplacementStartUndecided() async throws {
        let fixture = try makeFixture(named: "RenameAndReplacement")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let original = fixture.photos.appendingPathComponent("A.png")
        let saved = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 1),
            entries: [
                SessionEntry(
                    filename: "A.png",
                    pairedFilename: nil,
                    rating: Rating.yes.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1),
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: original
                    )
                ),
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let initialSave = await persistence.save(
            saved,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let renamed = fixture.photos.appendingPathComponent("Original-Renamed.png")
        try FileManager.default.moveItem(at: original, to: renamed)
        try Data(
            contentsOf: URL(
                fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_32x32.png"
            )
        ).write(to: original)

        let storePersistence = SessionPersistence(
            backupDirectory: fixture.backup
        )
        let store = SessionStore(persistence: storePersistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store, expectedItems: 2)
        XCTAssertNil(store.scanError)
        XCTAssertEqual(
            store.items.first(where: { $0.id == "Original-Renamed.png" })?.rating,
            .yes
        )
        XCTAssertEqual(
            store.items.first(where: { $0.id == "A.png" })?.rating,
            .undecided
        )
        _ = await store.saveSessionForTermination()
        let migrated = try await waitForSidecar(in: fixture.photos) { session in
            session.entries.count == 2
                && session.entries.contains {
                    $0.filename == "Original-Renamed.png"
                        && $0.rating == Rating.yes.rawValue
                }
                && session.entries.contains {
                    $0.filename == "A.png"
                        && $0.rating == Rating.undecided.rawValue
                }
        }
        XCTAssertEqual(migrated.entries.count, 2)
    }

    /// While iCloud Drive uploads a new Desktop or Documents folder it writes
    /// the creation date back 80 ns off. That is still the opened folder.
    func testSaveContinuesAfterICloudRoundsFolderCreationDate() async throws {
        let fixture = try makeFixture(named: "ICloudCreationDate")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let opened = try SessionPersistence.SourceFolderIdentity.capture(at: fixture.photos)
        let read = await persistence.read(for: fixture.photos, folderIdentity: opened)
        let access = try XCTUnwrap(read.access)
        var session = currentSession(
            folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"),
            rating: .yes
        )
        let first = await persistence.save(
            session, for: fixture.photos, sequence: 1, access: access
        )
        XCTAssertEqual(first, .savedToSidecar)

        try shiftCreationDate(of: fixture.photos, byNanoseconds: -80)
        let rounded = try SessionPersistence.SourceFolderIdentity.capture(at: fixture.photos)
        XCTAssertNotEqual(rounded.birthTime, opened.birthTime)
        XCTAssertEqual(rounded, opened)
        XCTAssertEqual(rounded.hashValue, opened.hashValue)
        session.entries[0].rating = Rating.no.rawValue
        let second = await persistence.save(
            session, for: fixture.photos, sequence: 2, access: access
        )
        XCTAssertEqual(second, .savedToSidecar)
        let reread = await persistence.read(for: fixture.photos)
        XCTAssertEqual(reread.session?.entries.first?.rating, Rating.no.rawValue)

        // A creation date further away is another folder on a reused inode.
        try shiftCreationDate(of: fixture.photos, byNanoseconds: 1_000_000)
        let replaced = await persistence.save(
            session, for: fixture.photos, sequence: 3, access: access
        )
        XCTAssertEqual(replaced, .sourceFolderChanged)
    }

    /// The backup's name holds the folder's exact creation date, so iCloud's
    /// rounding changes it. Ratings that only reached the backup must come back.
    func testBackupIsFoundAfterICloudRoundsFolderCreationDate() async throws {
        let fixture = try makeFixture(named: "ICloudBackupName")
        let setMode = { (mode: Int) in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.photos.path)
        }
        defer {
            try? setMode(0o755)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        func session(_ rating: Rating) -> SessionFile {
            currentSession(folder: fixture.photos, file: fixture.photos.appendingPathComponent("A.png"), rating: rating)
        }
        func reopened(_ backup: URL) async -> SessionPersistence.ReadResult {
            await SessionPersistence(backupDirectory: backup).read(for: fixture.photos)
        }
        func backups() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: fixture.backup.path).sorted()
        }
        let onlyBackup = SessionPersistence.SaveResult.savedToBackup(sidecarFailure: .permissionDenied)
        try setMode(0o555)

        let lockHeld = DispatchSemaphore(value: 0), releaseLock = DispatchSemaphore(value: 0)
        defer { releaseLock.signal() }
        let beforeRounding = SessionPersistence(backupDirectory: fixture.backup, afterSaveLockAcquiredForTesting: {
            lockHeld.signal()
            _ = releaseLock.wait(timeout: .now() + 20)
        })
        let openedBefore = await beforeRounding.read(for: fixture.photos)
        let accessBefore = try XCTUnwrap(openedBefore.access)
        try shiftCreationDate(of: fixture.photos, byNanoseconds: -80)

        // Two copies of Louppe that opened the folder before and after the
        // rounding still exclude each other, even before any backup exists.
        let yes = session(.yes), photos = fixture.photos
        let saving = Task { await beforeRounding.save(yes, for: photos, sequence: 1, access: accessBefore) }
        let held = await waitForSemaphore(lockHeld)
        XCTAssertEqual(held, .success)
        let contended = await SessionPersistence(backupDirectory: fixture.backup)
            .save(session(.no), for: fixture.photos, sequence: 1)
        XCTAssertEqual(contended, .failed(.init(sidecar: .busy, backup: .busy)))
        releaseLock.signal()
        let first = await saving.value
        XCTAssertEqual(first, onlyBackup)
        let originalName = try XCTUnwrap(backups().first)

        // Found under the earlier name, and the next save stays in that file.
        let found = await reopened(fixture.backup)
        XCTAssertEqual(found.session?.entries.first?.rating, Rating.yes.rawValue)
        let second = await SessionPersistence(backupDirectory: fixture.backup)
            .save(session(.no), for: fixture.photos, sequence: 1)
        XCTAssertEqual(second, onlyBackup)
        XCTAssertEqual(try backups(), [originalName])

        // Versions without this lookup started a new backup at generation 1.
        // The current date's name wins, even if the other file is newer.
        let separate = fixture.root.appendingPathComponent("Separate")
        let third = await SessionPersistence(backupDirectory: separate)
            .save(session(.yes), for: fixture.photos, sequence: 1)
        XCTAssertEqual(third, onlyBackup)
        let newName = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: separate.path).first)
        XCTAssertNotEqual(newName, originalName)
        let current = fixture.backup.appendingPathComponent(newName)
        try FileManager.default.moveItem(at: separate.appendingPathComponent(newName), to: current)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: current.path)
        let both = await reopened(fixture.backup)
        XCTAssertEqual(both.session?.entries.first?.rating, Rating.yes.rawValue)
        XCTAssertEqual(try backups(), [originalName, newName].sorted())

        // A date further away is another folder on a reused inode.
        try shiftCreationDate(of: fixture.photos, byNanoseconds: 1_000_000)
        let other = await reopened(fixture.backup)
        XCTAssertNil(other.session)
        XCTAssertEqual(other.access?.backupRevision, .absent)
    }

    func testFolderPathSwapCannotTouchNewFolderOrOriginalBackup() async throws {
        let fixture = try makeFixture(named: "FolderPathSwap")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        let folderIdentity = try SessionPersistence.SourceFolderIdentity
            .capture(at: fixture.photos)
        let read = await persistence.read(
            for: fixture.photos,
            folderIdentity: folderIdentity
        )
        let access = try XCTUnwrap(read.access)
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let first = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: access
        )
        XCTAssertEqual(first, .savedToSidecar)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backupFile)

        let originalFolder = fixture.root.appendingPathComponent(
            "Original Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(at: fixture.photos, to: originalFolder)
        try FileManager.default.createDirectory(
            at: fixture.photos,
            withIntermediateDirectories: true
        )
        let replacementSidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let sentinel = Data("new card session".utf8)
        try sentinel.write(to: replacementSidecar)
        session.entries[0].rating = Rating.no.rawValue

        let swapped = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(swapped, .sourceFolderChanged)
        XCTAssertEqual(try Data(contentsOf: replacementSidecar), sentinel)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)
    }

    func testFolderReplacementAfterSaveLockCannotTouchEitherLineage() async throws {
        let fixture = try makeFixture(named: "FolderSwapAfterLock")
        let lockAcquired = DispatchSemaphore(value: 0)
        let releaseSave = DispatchSemaphore(value: 0)
        defer {
            releaseSave.signal()
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let initial = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let initialResult = await initial.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialResult, .savedToSidecar)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backupFile)

        let guarded = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSaveLockAcquiredForTesting: {
                lockAcquired.signal()
                _ = releaseSave.wait(timeout: .now() + 10)
            }
        )
        let read = await guarded.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        session.entries[0].rating = Rating.no.rawValue
        let saving = Task {
            await guarded.save(
                session,
                for: fixture.photos,
                sequence: 1,
                access: access
            )
        }
        let acquired = await waitForSemaphore(lockAcquired)
        XCTAssertEqual(acquired, .success)

        let originalFolder = fixture.root.appendingPathComponent(
            "Original Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(at: fixture.photos, to: originalFolder)
        let originalSidecar = try Data(
            contentsOf: originalFolder.appendingPathComponent(
                SessionConstants.sidecarName
            )
        )
        try FileManager.default.createDirectory(
            at: fixture.photos,
            withIntermediateDirectories: true
        )
        let replacementSidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let sentinel = Data("replacement session".utf8)
        try sentinel.write(to: replacementSidecar)

        releaseSave.signal()
        let saveResult = await saving.value
        XCTAssertEqual(saveResult, .sourceFolderChanged)
        XCTAssertEqual(try Data(contentsOf: replacementSidecar), sentinel)
        XCTAssertEqual(
            try Data(
                contentsOf: originalFolder.appendingPathComponent(
                    SessionConstants.sidecarName
                )
            ),
            originalSidecar
        )
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)
    }

    private func shiftCreationDate(of url: URL, byNanoseconds delta: Int) throws {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        var time = info.st_birthtimespec
        time.tv_nsec += delta
        if time.tv_nsec < 0 { time.tv_nsec += 1_000_000_000; time.tv_sec -= 1 }
        if time.tv_nsec >= 1_000_000_000 { time.tv_nsec -= 1_000_000_000; time.tv_sec += 1 }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        XCTAssertEqual(
            setattrlist(url.path, &attributes, &time, MemoryLayout<timespec>.size, 0), 0
        )
    }
}
