import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Ratings survive a drive that disappears, comes back changed or fails halfway through a save.
@MainActor
final class OfflineDriveSessionTests: SessionDurabilityTestCase {
    func testNonDirectoryAncestorIsAReplacementNotAnOfflineVolume() async throws {
        let fixture = try makeFixture(named: "NonDirectoryAncestor")

        let mount = fixture.root.appendingPathComponent("Card", isDirectory: true)
        let photos = mount.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(
            at: photos,
            withIntermediateDirectories: true
        )
        let source = photos.appendingPathComponent("A.png")
        try FileManager.default.moveItem(
            at: fixture.photos.appendingPathComponent("A.png"),
            to: source
        )
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        var session = currentSession(
            folder: photos,
            file: source,
            rating: .yes
        )
        let initialResult = await persistence.save(
            session,
            for: photos,
            sequence: 1
        )
        XCTAssertEqual(initialResult, .savedToSidecar)
        let read = await persistence.read(for: photos)
        let access = try XCTUnwrap(read.access)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backupFile)

        let disconnectedMount = fixture.root.appendingPathComponent(
            "Card Away",
            isDirectory: true
        )
        try FileManager.default.moveItem(at: mount, to: disconnectedMount)
        let sentinel = Data("not a mounted card".utf8)
        try sentinel.write(to: mount)
        session.entries[0].rating = Rating.no.rawValue

        let result = await persistence.save(
            session,
            for: photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(result, .sourceFolderChanged)
        XCTAssertEqual(try Data(contentsOf: mount), sentinel)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)
        XCTAssertEqual(
            try readSession(
                at: disconnectedMount
                    .appendingPathComponent("DCIM", isDirectory: true)
                    .appendingPathComponent(SessionConstants.sidecarName)
            ).entries.first?.rating,
            Rating.yes.rawValue
        )
    }

    func testReplacedMissingAncestorIsNotAnOfflineVolume() async throws {
        let fixture = try makeFixture(named: "SymlinkAncestor")

        let mount = fixture.root.appendingPathComponent(
            "Card",
            isDirectory: true
        )
        let photos = mount.appendingPathComponent("DCIM", isDirectory: true)
        try FileManager.default.createDirectory(
            at: photos,
            withIntermediateDirectories: true
        )
        let source = photos.appendingPathComponent("A.png")
        try FileManager.default.moveItem(
            at: fixture.photos.appendingPathComponent("A.png"),
            to: source
        )
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        var session = currentSession(
            folder: photos,
            file: source,
            rating: .yes
        )
        let initialResult = await persistence.save(
            session,
            for: photos,
            sequence: 1
        )
        XCTAssertEqual(initialResult, .savedToSidecar)
        let read = await persistence.read(for: photos)
        let access = try XCTUnwrap(read.access)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backupFile)
        let disconnectedMount = fixture.root.appendingPathComponent(
            "Card Away",
            isDirectory: true
        )
        try FileManager.default.moveItem(at: mount, to: disconnectedMount)
        try FileManager.default.createDirectory(
            at: mount,
            withIntermediateDirectories: false
        )
        session.entries[0].rating = Rating.no.rawValue

        let directoryReplacement = await persistence.save(
            session,
            for: photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(directoryReplacement, .sourceFolderChanged)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)

        try FileManager.default.removeItem(at: mount)
        let missingTarget = fixture.root.appendingPathComponent(
            "Missing Card",
            isDirectory: true
        )
        try FileManager.default.createSymbolicLink(
            at: mount,
            withDestinationURL: missingTarget
        )

        let result = await persistence.save(
            session,
            for: photos,
            sequence: 3,
            access: access
        )

        XCTAssertEqual(result, .sourceFolderChanged)
        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)
        XCTAssertEqual(
            try readSession(
                at: disconnectedMount
                    .appendingPathComponent("DCIM", isDirectory: true)
                    .appendingPathComponent(SessionConstants.sidecarName)
            ).entries.first?.rating,
            Rating.yes.rawValue
        )
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: mount.path
            ),
            missingTarget.path
        )
    }

    func testUUIDOwnedFolderStillMatchesAfterDeviceNumberChanges() throws {
        let fixture = try makeFixture(named: "RemountedDeviceNumber")
        let identity = try SessionPersistence.SourceFolderIdentity.capture(
            at: fixture.photos
        )
        guard identity.volumeUUIDString != nil else {
            throw XCTSkip(
                "the test volume has no UUID, so st_dev is its required fallback"
            )
        }
        let replacement = identity.systemNumber == UInt64.max
            ? identity.systemNumber - 1
            : identity.systemNumber + 1
        let remounted = identity.remappingSourceSystemNumberForTesting(
            to: replacement
        )

        XCTAssertNotEqual(remounted.systemNumber, identity.systemNumber)
        XCTAssertEqual(remounted, identity)
        XCTAssertTrue(
            remounted.matches(folder: fixture.photos),
            "a UUID-owned card must retain its folder identity across st_dev reassignment"
        )
    }

    func testChangedDeviceWithMissingFolderCannotAdvanceOfflineBackup() async throws {
        let fixture = try makeFixture(named: "DifferentCardMissingFolder")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let baselineResult = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(baselineResult, .savedToSidecar)
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        guard access.folderIdentity.volumeUUIDString != nil else {
            throw XCTSkip(
                "the test volume has no UUID, so st_dev is its required fallback"
            )
        }
        let replacementDevice = access.folderIdentity.systemNumber
            == UInt64.max
            ? access.folderIdentity.systemNumber - 1
            : access.folderIdentity.systemNumber + 1
        let remappedIdentity = access.folderIdentity
            .remappingSourceSystemNumberForTesting(to: replacementDevice)
        let remappedAccess = SessionPersistence.AccessContext(
            id: access.id,
            folderIdentity: remappedIdentity,
            sidecarRevision: access.sidecarRevision,
            backupRevision: access.backupRevision,
            initialSnapshotGeneration: access.initialSnapshotGeneration
        )
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backup)
        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Original Card",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: disconnectedFolder
        )
        session.entries[0].rating = Rating.no.rawValue

        let result = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: remappedAccess
        )

        XCTAssertEqual(result, .sourceFolderChanged)
        XCTAssertEqual(
            try Data(contentsOf: backup),
            originalBackup,
            "an ambiguous missing path must not advance the original card's backup"
        )
    }

    func testDisconnectedFolderSavesLatestRatingsToIdentityBackup() async throws {
        let fixture = try makeFixture(named: "DisconnectedFolderBackup")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let initialSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let sidecarName = SessionConstants.sidecarName
        let originalSidecar = try Data(
            contentsOf: fixture.photos.appendingPathComponent(sidecarName)
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)

        // Model an ejected card: the exact opened path is absent, while the
        // identity-keyed Application Support backup remains available.
        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Disconnected Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: disconnectedFolder
        )
        session.entries[0].rating = Rating.no.rawValue

        let offlineSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(
            offlineSave,
            .savedToBackup(sidecarFailure: .volumeUnavailable)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.photos.path),
            "an offline backup save must not recreate the disconnected path"
        )
        XCTAssertEqual(
            try Data(
                contentsOf: disconnectedFolder.appendingPathComponent(
                    sidecarName
                )
            ),
            originalSidecar,
            "an offline backup save must not alter the card's sidecar"
        )
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        XCTAssertEqual(
            try readSession(at: backup).entries.first?.rating,
            Rating.no.rawValue
        )
        XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 2)

        try FileManager.default.moveItem(
            at: disconnectedFolder,
            to: fixture.photos
        )
        let reopened = await SessionPersistence(
            backupDirectory: fixture.backup
        ).read(for: fixture.photos)
        XCTAssertEqual(reopened.origin, .backup)
        XCTAssertEqual(
            reopened.session?.entries.first?.rating,
            Rating.no.rawValue
        )
    }

    func testReconnectWithExternalSidecarEditAbortsOfflineBackupCommit() async throws {
        let fixture = try makeFixture(named: "ReconnectDuringOfflineSave")
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let baseline = SessionPersistence(backupDirectory: fixture.backup)
        let baselineResult = await baseline.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(baselineResult, .savedToSidecar)

        let reader = SessionPersistence(backupDirectory: fixture.backup)
        let read = await reader.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backup)
        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Disconnected Photos",
            isDirectory: true
        )
        let originalFolder = fixture.photos
        let sidecar = originalFolder.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let externalEdit = Data("external sidecar edit".utf8)
        let reconnectOnce = OneShotFlag()
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            beforeBackupValidationForTesting: {
                guard reconnectOnce.take() else { return }
                try FileManager.default.moveItem(
                    at: disconnectedFolder,
                    to: originalFolder
                )
                try externalEdit.write(to: sidecar, options: .atomic)
            }
        )
        // Use the access captured before disconnecting so this save is bound
        // to the exact original directory identity.
        try FileManager.default.moveItem(
            at: originalFolder,
            to: disconnectedFolder
        )
        session.entries[0].rating = Rating.no.rawValue

        let result = await persistence.save(
            session,
            for: originalFolder,
            sequence: 1,
            access: access
        )

        XCTAssertEqual(result, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: sidecar), externalEdit)
        XCTAssertEqual(
            try Data(contentsOf: backup),
            originalBackup,
            "reconnecting with an external edit must leave the backup lineage untouched"
        )
    }

    func testOfflineBackupAdoptsACommittedRenameAfterTrailingError() async throws {
        let fixture = try makeFixture(named: "OfflineBackupRenameCommit")
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let baseline = SessionPersistence(backupDirectory: fixture.backup)
        let baselineResult = await baseline.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(baselineResult, .savedToSidecar)

        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterBackupReplaceForTesting: {
                throw CocoaError(.fileWriteUnknown)
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Disconnected Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: disconnectedFolder
        )

        session.entries[0].rating = Rating.no.rawValue
        let firstOfflineSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: access
        )
        XCTAssertEqual(
            firstOfflineSave,
            .savedToBackup(sidecarFailure: .volumeUnavailable)
        )

        // A second save on the same access proves the first committed backup
        // advanced the in-memory CAS revision instead of making Retry collide
        // with Louppe's own already-renamed bytes.
        session.entries[0].rating = Rating.undecided.rawValue
        let secondOfflineSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(
            secondOfflineSave,
            .savedToBackup(sidecarFailure: .volumeUnavailable)
        )
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let savedBackup = try readSession(at: backup)
        XCTAssertEqual(savedBackup.snapshotGeneration, 3)
        XCTAssertEqual(
            savedBackup.entries.first?.rating,
            Rating.undecided.rawValue
        )
        XCTAssertEqual(
            try readSession(
                at: disconnectedFolder.appendingPathComponent(
                    SessionConstants.sidecarName
                )
            ).entries.first?.rating,
            Rating.yes.rawValue
        )
    }

    func testReconnectedSidecarAdoptsTheExactBackupOwnedCommit() async throws {
        try await assertReconnectedSidecarIsAdopted(after: .disconnectDuringReplace)
        try await assertReconnectedSidecarIsAdopted(after: .disconnectAfterFolderCheck)
        try await assertReconnectedSidecarIsAdopted(after: .unreadableSidecar)
    }

    private enum SidecarInterruption { case disconnectDuringReplace, disconnectAfterFolderCheck, unreadableSidecar }

    private func assertReconnectedSidecarIsAdopted(after interruption: SidecarInterruption) async throws {
        let fixture = try makeFixture(named: "ReconnectAfterSidecarRename")
        let source = fixture.photos.appendingPathComponent("A.png")
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let baseline = SessionPersistence(backupDirectory: fixture.backup)
        let baselineResult = await baseline.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(baselineResult, .savedToSidecar)

        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Disconnected Photos",
            isDirectory: true
        )
        let originalFolder = fixture.photos
        let sidecarPath = SessionPersistence.sidecarURL(for: originalFolder).path
        let disconnectOnce = OneShotFlag()
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if disconnectOnce.take() {
                    switch interruption {
                    case .disconnectDuringReplace:
                        try FileManager.default.moveItem(
                            at: originalFolder,
                            to: disconnectedFolder
                        )
                    case .disconnectAfterFolderCheck: break
                    case .unreadableSidecar:
                        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sidecarPath)
                    }
                    throw CocoaError(.fileWriteUnknown)
                }
            },
            afterFailedSaveFolderCheckForTesting: {
                if interruption == .disconnectAfterFolderCheck {
                    try FileManager.default.moveItem(at: originalFolder, to: disconnectedFolder)
                }
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)

        session.entries[0].rating = Rating.no.rawValue
        let interruptedSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: access
        )
        if interruption == .unreadableSidecar {
            XCTAssertEqual(interruptedSave, .sidecarChanged)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecarPath)
        } else {
            XCTAssertEqual(
                interruptedSave,
                .savedToBackup(sidecarFailure: .volumeUnavailable)
            )
            try FileManager.default.moveItem(
                at: disconnectedFolder,
                to: fixture.photos
            )
        }

        session.entries[0].rating = Rating.undecided.rawValue
        let repairedSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(repairedSave, .savedToSidecar)
        let sidecar = try XCTUnwrap(readSidecar(in: fixture.photos))
        XCTAssertEqual(sidecar.snapshotGeneration, 3)
        XCTAssertEqual(
            sidecar.entries.first?.rating,
            Rating.undecided.rawValue
        )
    }

    func testReconnectAdoptsOnlyItsOwnSidecarWhenTheBackupIsUnreadable() async throws {
        let fixture = try makeFixture(named: "ReconnectWithUnreadableBackup")
        let folder = fixture.photos
        let disconnected = fixture.root.appendingPathComponent("Disconnected", isDirectory: true)
        var session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        let baseline = await SessionPersistence(backupDirectory: fixture.backup)
            .save(session, for: folder, sequence: 1)
        XCTAssertEqual(baseline, .savedToSidecar)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: backup.path)
        let disconnectOnce = OneShotFlag()
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if disconnectOnce.take() {
                    try FileManager.default.moveItem(at: folder, to: disconnected)
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: ENODEV)
                }
            }
        )
        let read = await persistence.read(for: folder)
        let access = try XCTUnwrap(read.access)
        session.entries[0].rating = Rating.no.rawValue
        let failed = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(failed, .failed(.init(sidecar: .volumeUnavailable, backup: .other)))
        try FileManager.default.moveItem(at: disconnected, to: folder)

        // The same session with one more byte is another writer's file.
        let sidecar = SessionPersistence.sidecarURL(for: folder)
        let ownBytes = try Data(contentsOf: sidecar)
        let otherBytes = ownBytes + Data("\n".utf8)
        try otherBytes.write(to: sidecar, options: .atomic)
        let conflict = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(conflict, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: sidecar), otherBytes)

        try ownBytes.write(to: sidecar, options: .atomic)
        session.entries[0].rating = Rating.undecided.rawValue
        let retried = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(retried, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: folder)?.snapshotGeneration, 3)
        XCTAssertEqual(try readSidecar(in: folder)?.entries.first?.rating, Rating.undecided.rawValue)
    }

    func testSavesThatFailEverywhereDoNotRaiseTheGeneration() async throws {
        let fixture = try makeFixture(named: "FailedGeneration")
        let folder = fixture.photos
        let sidecar = SessionPersistence.sidecarURL(for: folder)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: sidecar.path)
        }
        let failures = PersistenceFailureSwitch()
        failures.setEnabled(true)
        let refusals = PersistenceFailureSwitch()
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if refusals.isEnabled {
                    try FileManager.default.removeItem(at: sidecar)
                    throw DurableFileIO.IOError.system(operation: "rename", path: "sidecar", code: EACCES)
                }
            },
            beforeBackupValidationForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "write", path: "backup", code: ENOSPC)
                }
            }
        )
        let read = await persistence.read(for: folder)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        func failThreeTimes(sequence: UInt64) async {
            for _ in 1...3 {
                let failed = await persistence.save(session, for: folder, sequence: sequence, access: access)
                XCTAssertEqual(failed, .failed(.init(sidecar: .permissionDenied, backup: .outOfSpace)))
            }
        }

        // The first save never gets as far as the rename.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await failThreeTimes(sequence: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        // Then the rename is refused, which leaves no sidecar either.
        refusals.setEnabled(true)
        await failThreeTimes(sequence: 1)
        refusals.setEnabled(false)
        let first = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(first, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: folder)?.snapshotGeneration, 1)

        // A locked sidecar fails at the rename itself.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: sidecar.path)
        await failThreeTimes(sequence: 2)
        failures.setEnabled(false)
        let second = await persistence.save(session, for: folder, sequence: 2, access: access)
        XCTAssertEqual(second, .savedToBackup(sidecarFailure: .permissionDenied))
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 2)
    }

    func testSidecarWhoseFolderCannotBeFlushedCountsOnlyAsABackupSave() async throws {
        let fixture = try makeFixture(named: "UnflushableFolder")
        let folder = fixture.photos
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
            },
            beforeDirectorySyncRetryForTesting: { _ in
                // The sidecar stays readable, but the folder can't be opened to flush it.
                try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
            }
        )
        let read = await persistence.read(for: folder)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        let result = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(result, .savedToBackup(sidecarFailure: .permissionDenied))
    }

    func testOfflineSaveKeepsABackupThatAnotherProcessAdvanced() async throws {
        let fixture = try makeFixture(named: "OfflineBackupAdvanced")
        let folder = fixture.photos
        var session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let baseline = await persistence.save(session, for: folder, sequence: 1)
        XCTAssertEqual(baseline, .savedToSidecar)
        let other = SessionPersistence(backupDirectory: fixture.backup)
        let read = await persistence.read(for: folder)
        let otherRead = await other.read(for: folder)
        let access = try XCTUnwrap(read.access)
        let otherAccess = try XCTUnwrap(otherRead.access)
        try FileManager.default.moveItem(at: folder,
            to: fixture.root.appendingPathComponent("Disconnected", isDirectory: true))

        session.entries[0].rating = Rating.no.rawValue
        let advanced = await other.save(session, for: folder, sequence: 2, access: otherAccess)
        XCTAssertEqual(advanced, .savedToBackup(sidecarFailure: .volumeUnavailable))
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        let advancedBackup = try Data(contentsOf: backup)

        session.entries[0].rating = Rating.undecided.rawValue
        let result = await persistence.save(session, for: folder, sequence: 2, access: access)
        XCTAssertEqual(result, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: backup), advancedBackup)
    }

    func testExternalRollbackToOlderBackupIsNotAdoptedAsOwnCommit() async throws {
        let fixture = try makeFixture(named: "ExternalBackupRollback")
        let source = fixture.photos.appendingPathComponent("A.png")
        let baseline = SessionPersistence(backupDirectory: fixture.backup)
        let initialSession = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let initialResult = await baseline.save(
            initialSession,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialResult, .savedToSidecar)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let olderBackupBytes = try Data(contentsOf: backup)

        var newerSidecar = try readSession(at: sidecar)
        newerSidecar.entries[0].rating = Rating.no.rawValue
        newerSidecar.snapshotGeneration = 2
        try writeSession(newerSidecar, to: sidecar)
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let read = await persistence.read(for: fixture.photos)
        XCTAssertEqual(read.origin, .sidecar)
        let access = try XCTUnwrap(read.access)

        // This is an external rollback, not a revision Louppe marked as a
        // possible post-rename commit for this access. Exact equality with the
        // older backup must therefore remain a conflict.
        try olderBackupBytes.write(to: sidecar, options: .atomic)
        var proposed = newerSidecar
        proposed.entries[0].rating = Rating.undecided.rawValue
        let result = await persistence.save(
            proposed,
            for: fixture.photos,
            sequence: 1,
            access: access
        )
        XCTAssertEqual(result, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: sidecar), olderBackupBytes)
        XCTAssertEqual(try Data(contentsOf: backup), olderBackupBytes)
    }

    func testOfflineBackupRenameWithFailedFlushRemainsRetryable() async throws {
        let fixture = try makeFixture(named: "OfflineBackupFlushFailure")
        let failures = PersistenceFailureSwitch()
        failures.setEnabled(true)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterBackupReplaceForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "backup", code: ENOSPC)
                }
            },
            beforeDirectorySyncRetryForTesting: { _ in
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "backup", code: ENOSPC)
                }
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .no)
        let disconnected = fixture.root.appendingPathComponent("Disconnected", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.photos, to: disconnected)
        let failed = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(failed, .failed(.init(sidecar: .volumeUnavailable, backup: .outOfSpace)))
        XCTAssertFalse(failed.canDiscardInMemoryState)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 1)

        failures.setEnabled(false)
        let retried = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(retried, .savedToBackup(sidecarFailure: .volumeUnavailable))
        XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photos.path))
    }

    func testFailedBackupAfterSidecarDisconnectStillAdoptsOwnCommitOnReconnect() async throws {
        let fixture = try makeFixture(named: "BothFailAfterDisconnect")
        let disconnected = fixture.root.appendingPathComponent("Disconnected", isDirectory: true)
        let folder = fixture.photos
        let disconnectOnce = OneShotFlag()
        let failures = PersistenceFailureSwitch()
        failures.setEnabled(true)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if disconnectOnce.take() {
                    try FileManager.default.moveItem(at: folder, to: disconnected)
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: ENODEV)
                }
            },
            beforeBackupValidationForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "write", path: "backup", code: ENOSPC)
                }
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        let failed = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(failed, .failed(.init(sidecar: .volumeUnavailable, backup: .outOfSpace)))
        try FileManager.default.moveItem(at: disconnected, to: fixture.photos)
        failures.setEnabled(false)
        let retried = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(retried, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.snapshotGeneration, 2)
    }

    func testOnlineBackupFallbackRejectsSidecarChangedBeforeReplacement() async throws {
        try await assertOnlineBackupFallback(change: .sidecar)
    }

    func testOnlineBackupFallbackRejectsSourceFolderChangedBeforeReplacement() async throws {
        try await assertOnlineBackupFallback(change: .replacementFolder)
    }

    func testOnlineBackupFallbackAllowsSourceDisconnectBeforeReplacement() async throws {
        try await assertOnlineBackupFallback(change: .disconnect)
    }

    func testDirectorySyncRetryRevalidatesSourceFolderBeforeTouchingReplacement() async throws {
        let fixture = try makeFixture(named: "SyncRetryFolderReplacement")
        let folder = fixture.photos
        let retired = fixture.root.appendingPathComponent("Retired", isDirectory: true)
        let replacementBytes = Data("replacement folder owns this file".utf8)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
            },
            beforeDirectorySyncRetryForTesting: { snapshot in
                try FileManager.default.moveItem(at: folder, to: retired)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try replacementBytes.write(to: snapshot)
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(result, .sourceFolderChanged)
        XCTAssertFalse(result.canDiscardInMemoryState)
        XCTAssertEqual(try Data(contentsOf: SessionPersistence.sidecarURL(for: folder)), replacementBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.backup.path))
    }

    func testOfflineBackupSyncRetryRejectsExternalDestinationEdit() async throws {
        let fixture = try makeFixture(named: "SyncRetryBackupEdit")
        let externalBytes = Data("external backup writer".utf8)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterBackupReplaceForTesting: {
                throw DurableFileIO.IOError.system(operation: "fsync", path: "backup", code: EIO)
            },
            beforeDirectorySyncRetryForTesting: { snapshot in
                try externalBytes.write(to: snapshot)
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        try FileManager.default.moveItem(at: fixture.photos,
            to: fixture.root.appendingPathComponent("Disconnected", isDirectory: true))
        let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(result, .sidecarChanged)
        XCTAssertFalse(result.canDiscardInMemoryState)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: backup), externalBytes)
    }

    func testRetryReconnectingDuringBackupValidationAdoptsOnlyItsMarkedSidecar() async throws {
        let fixture = try makeFixture(named: "ReconnectDuringFailedSaveRetry")
        let folder = fixture.photos
        let disconnected = fixture.root.appendingPathComponent("Disconnected", isDirectory: true)
        let disconnectOnce = OneShotFlag()
        let reconnectOnce = OneShotFlag()
        let failures = PersistenceFailureSwitch()
        failures.setEnabled(true)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if disconnectOnce.take() {
                    try FileManager.default.moveItem(at: folder, to: disconnected)
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: ENODEV)
                }
            },
            beforeBackupValidationForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "write", path: "backup", code: ENOSPC)
                }
                if reconnectOnce.take() {
                    try FileManager.default.moveItem(at: disconnected, to: folder)
                }
            }
        )
        let read = await persistence.read(for: folder)
        let access = try XCTUnwrap(read.access)
        var session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        let failed = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(failed, .failed(.init(sidecar: .volumeUnavailable, backup: .outOfSpace)))

        failures.setEnabled(false)
        session.entries[0].rating = Rating.no.rawValue
        let backupSave = await persistence.save(session, for: folder, sequence: 1, access: access)
        XCTAssertEqual(backupSave, .savedToBackup(sidecarFailure: .volumeUnavailable))
        XCTAssertEqual(try readSidecar(in: folder)?.snapshotGeneration, 1)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 2)
        XCTAssertEqual(try readSession(at: backup).entries.first?.rating, Rating.no.rawValue)

        let repaired = await persistence.save(session, for: folder, sequence: 2, access: access)
        XCTAssertEqual(repaired, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: folder)?.snapshotGeneration, 3)
        XCTAssertEqual(try readSidecar(in: folder)?.entries.first?.rating, Rating.no.rawValue)
    }

    private enum OnlineBackupChange { case sidecar, replacementFolder, disconnect }

    private func assertOnlineBackupFallback(change: OnlineBackupChange) async throws {
        let fixture = try makeFixture(named: "OnlineBackupValidation")
        let folder = fixture.photos
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        var session = currentSession(folder: folder,
            file: folder.appendingPathComponent("A.png"), rating: .yes)
        let baseline = await SessionPersistence(backupDirectory: fixture.backup)
            .save(session, for: folder, sequence: 1)
        XCTAssertEqual(baseline, .savedToSidecar)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        let originalBackup = try Data(contentsOf: backup)
        let sidecar = folder.appendingPathComponent(SessionConstants.sidecarName)
        let originalSidecar = try Data(contentsOf: sidecar)
        let externalBytes = Data("external sidecar edit".utf8)
        let retired = fixture.root.appendingPathComponent("Retired")
        let validationReached = OneShotFlag()
        let persistence = SessionPersistence(backupDirectory: fixture.backup,
            beforeBackupValidationForTesting: {
                guard validationReached.take() else { return }
                // Restore permissions only after the real sidecar write fails.
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
                if change != .sidecar {
                    try FileManager.default.moveItem(at: folder, to: retired)
                }
                if change == .replacementFolder {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                if change != .disconnect {
                    try externalBytes.write(to: sidecar, options: .atomic)
                }
            })
        let read = await persistence.read(for: folder)
        let access = try XCTUnwrap(read.access)
        session.entries[0].rating = Rating.no.rawValue
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)

        let result = await persistence.save(session, for: folder, sequence: 1, access: access)

        XCTAssertFalse(validationReached.take(), "The backup validation hook must have run")
        if change == .disconnect {
            XCTAssertEqual(result, .savedToBackup(sidecarFailure: .permissionDenied))
            XCTAssertTrue(result.canDiscardInMemoryState)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            XCTAssertEqual(try readSession(at: backup).entries.first?.rating, Rating.no.rawValue)
            XCTAssertEqual(try readSession(at: backup).snapshotGeneration, 2)
            XCTAssertEqual(try Data(contentsOf: retired.appendingPathComponent(SessionConstants.sidecarName)), originalSidecar)
            return
        }
        XCTAssertEqual(result, change == .replacementFolder ? .sourceFolderChanged : .sidecarChanged)
        XCTAssertFalse(result.canDiscardInMemoryState)
        XCTAssertEqual(try Data(contentsOf: backup), originalBackup)
        XCTAssertEqual(try Data(contentsOf: sidecar), externalBytes)
        if change == .replacementFolder {
            XCTAssertEqual(try Data(contentsOf: retired.appendingPathComponent(SessionConstants.sidecarName)), originalSidecar)
        }
    }
}

private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isAvailable = true

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isAvailable else { return false }
        isAvailable = false
        return true
    }
}
