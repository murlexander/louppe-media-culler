import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import Louppe

@MainActor
final class SessionDurabilityTests: SessionDurabilityTestCase {
    func testContinuousRatingsReachMaximumAgeCheckpoint() async throws {
        let fixture = try makeFixture(named: "MaximumDirtyAge")

        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.backup
            ),
            // Keep the trailing save far outside the test window so only the
            // fixed maximum-age checkpoint can make this assertion pass.
            saveTrailingDelay: 5,
            saveMaximumDelay: 0.15
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        _ = try await waitForSidecar(in: fixture.photos) {
            $0.entries.first?.rating == Rating.undecided.rawValue
        }

        // Every mutation lands well inside the five-second trailing debounce.
        // Alternate decisions so every iteration is a real state change.
        var checkpointReachedDuringContinuousInput = false
        for iteration in 0..<30 {
            store.rate(iteration.isMultiple(of: 2) ? .yes : .no, at: 0)
            try await Task.sleep(nanoseconds: 25_000_000)
            do {
                if let session = try readSidecar(in: fixture.photos),
                   session.entries.first?.rating != Rating.undecided.rawValue {
                    checkpointReachedDuringContinuousInput = true
                }
            } catch {
                // The sidecar is atomically replaced. A retry on the next
                // iteration keeps the timing assertion independent of a
                // transient read racing that replacement.
            }
        }

        XCTAssertTrue(
            checkpointReachedDuringContinuousInput,
            "continuous culling must not postpone persistence indefinitely"
        )
        _ = await store.saveSessionForTermination()
    }

    func testSameFolderOpenPersistsPendingRatingBeforeRescan() async throws {
        let fixture = try makeFixture(named: "SameFolderOpen")

        // Long delays make this specifically exercise the folder-transition
        // barrier rather than the normal scheduled save.
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.backup
            ),
            saveTrailingDelay: 10,
            saveMaximumDelay: 20
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        _ = try await waitForSidecar(in: fixture.photos) {
            $0.entries.first?.rating == Rating.undecided.rawValue
        }

        store.rate(.yes, at: 0)
        try Data(
            contentsOf: fixture.photos.appendingPathComponent("A.png")
        ).write(to: fixture.photos.appendingPathComponent("B.png"))
        store.openFolder(fixture.photos)

        try await waitForReadySession(
            store,
            expectedItems: 2,
            requiresTransitionToFinish: true
        )
        XCTAssertEqual(
            store.items.first(where: { $0.id == "A.png" })?.rating,
            .yes,
            "reopening the current folder must not reload an older sidecar"
        )
        _ = try await waitForSidecar(in: fixture.photos) { session in
            session.entries.contains {
                $0.filename == "A.png"
                    && $0.rating == Rating.yes.rawValue
            }
        }
        _ = await store.saveSessionForTermination()
    }

    func testDeferredCheckpointAutomaticallyFlushesLatestSnapshot() async throws {
        let fixture = try makeFixture(named: "AutomaticSaveCoalescing")

        let persistence = GatedSessionPersistence()
        let store = SessionStore(
            persistence: persistence,
            saveTrailingDelay: 5,
            saveMaximumDelay: 0.05
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)

        store.rate(.yes, at: 0)
        try await waitForDeferredSave(in: store)
        await persistence.releaseNextSave()

        try await waitForSaveCalls(2, in: persistence)
        let deferredRating = await persistence.capturedRating(forCall: 1)
        XCTAssertEqual(
            deferredRating,
            Rating.yes.rawValue,
            "finishing slow storage must automatically capture the newest live rating"
        )

        await persistence.releaseAllSaves()
        let reachedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(
            reachedIdle,
            "the automatically coalesced save must finish within the test timeout"
        )
        let finalSaveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(
            finalSaveCallCount,
            2,
            "one deferred marker must coalesce to exactly one fresh snapshot"
        )
    }

    func testFailedSameFolderRescanDoesNotKeepAStaleRetryButton() async throws {
        let fixture = try makeFixture(named: "FailedRescanRetry")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = GatedSessionPersistence(
            results: [
                .savedToBackup(sidecarFailure: .volumeUnavailable),
            ]
        )
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)
        await persistence.releaseAllSaves()
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)
        XCTAssertTrue(store.canRetryPersistence)

        let unavailableFolder = fixture.root.appendingPathComponent(
            "Unavailable Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: unavailableFolder
        )
        store.rescan()
        for _ in 0..<240 {
            if case .welcome = store.phase, !store.isSessionTransitioning {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        guard case .welcome = store.phase else {
            return XCTFail("the unavailable same-folder rescan should fail")
        }
        XCTAssertNil(store.persistenceWarning)
        XCTAssertFalse(store.canRetryPersistence)
    }

    func testOversizedSnapshotPreservesSavedCopiesAndSameSequenceRetry() async throws {
        let fixture = try makeFixture(named: "OversizedSnapshot")
        let seed = SessionPersistence(backupDirectory: fixture.backup)
        var session = currentSession(
            folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"),
            rating: .yes
        )
        let initialResult = await seed.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(initialResult, .savedToSidecar)
        let sidecar = SessionPersistence.sidecarURL(for: fixture.photos)
        let initialSidecar = try Data(contentsOf: sidecar)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        let initialBackup = try Data(contentsOf: backup)
        let limit = initialSidecar.count + 32
        let lockReached = DispatchSemaphore(value: 0)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            maximumSnapshotBytesForTesting: limit,
            beforeSaveLockForTesting: { lockReached.signal() }
        )
        let loaded = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(loaded.access)
        var oversized = session
        oversized.entries[0].filename = String(repeating: "A", count: limit) + ".png"
        let rejected = await persistence.save(
            oversized, for: fixture.photos, sequence: 2, access: access
        )
        XCTAssertEqual(rejected, .failed(.init(sidecar: .snapshotTooLarge, backup: .snapshotTooLarge)))
        XCTAssertFalse(rejected.canDiscardInMemoryState)
        XCTAssertEqual(lockReached.wait(timeout: .now()), .timedOut,
            "an oversized snapshot must be rejected before starting file I/O")
        XCTAssertEqual(try Data(contentsOf: sidecar), initialSidecar)
        XCTAssertEqual(try Data(contentsOf: backup), initialBackup)
        let readable = await persistence.read(for: fixture.photos)
        XCTAssertEqual(readable.session?.entries.first?.rating, Rating.yes.rawValue)
        XCTAssertNil(readable.blockingMessage)

        // Rejection must consume neither this save sequence nor generation.
        session.entries[0].rating = Rating.no.rawValue
        let retry = await persistence.save(
            session, for: fixture.photos, sequence: 2, access: access
        )
        XCTAssertEqual(retry, .savedToSidecar)
        let retriedSnapshot = try readSession(at: sidecar)
        XCTAssertEqual(retriedSnapshot.snapshotGeneration, 2)
        XCTAssertEqual(retriedSnapshot.entries.first?.rating, Rating.no.rawValue)
    }

    func testSnapshotAtExactByteLimitIsWritableAndReadable() async throws {
        let fixture = try makeFixture(named: "ExactSnapshotByteLimit")
        let session = currentSession(
            folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"),
            rating: .yes
        )
        var expected = session
        expected.snapshotGeneration = 1
        let limit = try SessionPersistence.encodeSnapshot(expected).count
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            maximumSnapshotBytesForTesting: limit
        )
        let saved = await persistence.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        let sidecar = SessionPersistence.sidecarURL(for: fixture.photos)
        XCTAssertEqual(try Data(contentsOf: sidecar).count, limit)
        let loaded = await persistence.read(for: fixture.photos)
        XCTAssertEqual(loaded.session?.snapshotGeneration, 1)
        XCTAssertNil(loaded.blockingMessage)

        let tighterReader = SessionPersistence(
            backupDirectory: fixture.backup,
            maximumSnapshotBytesForTesting: limit - 1
        )
        let rejected = await tighterReader.read(for: fixture.photos)
        XCTAssertNil(rejected.session, "the same byte limit must apply to reads")
        XCTAssertNotNil(rejected.blockingMessage)
    }

    func testInvalidCurrentSnapshotCannotReplaceValidSidecar() async throws {
        let fixture = try makeFixture(named: "InvalidWriteContract")

        let persistence = SessionPersistence(backupDirectory: fixture.backup)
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
                    fileIdentity: try FileOperationJournal.captureIdentity(
                        at: fixture.photos.appendingPathComponent("A.png")
                    )
                )
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let validSaveResult = await persistence.save(
            valid,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(
            validSaveResult,
            .savedToSidecar
        )

        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let lastKnownGood = try Data(contentsOf: sidecar)
        let backupFiles = try FileManager.default.contentsOfDirectory(
            at: fixture.backup,
            includingPropertiesForKeys: nil
        )
        let backupFile = try XCTUnwrap(backupFiles.first)
        XCTAssertEqual(backupFiles.count, 1)
        let lastKnownGoodBackup = try Data(contentsOf: backupFile)
        var invalid = valid
        invalid.scannedAt = Date(timeIntervalSince1970: 2)
        invalid.entries[0].rating = Rating.no.rawValue
        invalid.fileIDEncoding = nil

        let invalidSaveResult = await persistence.save(
            invalid,
            for: fixture.photos,
            sequence: 2
        )
        XCTAssertEqual(
            invalidSaveResult,
            .rejectedInvalidSnapshot
        )
        XCTAssertEqual(
            try Data(contentsOf: sidecar),
            lastKnownGood,
            "a rejected snapshot must not touch the existing sidecar"
        )
        XCTAssertEqual(
            try Data(contentsOf: backupFile),
            lastKnownGoodBackup,
            "a rejected snapshot must not touch the last-known-good backup"
        )

        let loaded = await persistence.read(for: fixture.photos)
        XCTAssertEqual(loaded.session?.entries.first?.rating, Rating.yes.rawValue)
        XCTAssertNil(loaded.blockingMessage)
    }

    func testSidecarCASProtectsExternalCreationAndEdit() async throws {
        let fixture = try makeFixture(named: "SidecarCAS")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let source = fixture.photos.appendingPathComponent("A.png")
        let folderIdentity = try SessionPersistence.SourceFolderIdentity
            .capture(at: fixture.photos)
        var read = await persistence.read(
            for: fixture.photos,
            folderIdentity: folderIdentity
        )
        var access = try XCTUnwrap(read.access)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let externalCreation = Data("external creation".utf8)
        try externalCreation.write(to: sidecar)
        let session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let creationConflict = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: access
        )
        XCTAssertEqual(creationConflict, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: sidecar), externalCreation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.backup.path))

        try FileManager.default.removeItem(at: sidecar)
        read = await persistence.read(
            for: fixture.photos,
            folderIdentity: folderIdentity
        )
        access = try XCTUnwrap(read.access)
        var second = session
        let firstOwnSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        XCTAssertEqual(firstOwnSave, .savedToSidecar)
        second.entries[0].rating = Rating.no.rawValue
        let secondOwnSave = await persistence.save(
            second,
            for: fixture.photos,
            sequence: 3,
            access: access
        )
        XCTAssertEqual(secondOwnSave, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.entries.first?.rating, Rating.no.rawValue)
        let backupFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let ownBackup = try Data(contentsOf: backupFile)

        let externalEdit = Data("external edit".utf8)
        try externalEdit.write(to: sidecar, options: .atomic)
        let editConflict = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 4,
            access: access
        )
        XCTAssertEqual(editConflict, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: sidecar), externalEdit)
        XCTAssertEqual(try Data(contentsOf: backupFile), ownBackup)
    }

    func testTwoPersistenceInstancesSerializeBackupOnlySaveLineage() async throws {
        let fixture = try makeFixture(named: "ContendedPersistenceLock")
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: fixture.photos.path
            )
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let source = fixture.photos.appendingPathComponent("A.png")
        let identity = try SessionPersistence.SourceFolderIdentity.capture(
            at: fixture.photos
        )
        let firstHasLock = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondReachedLockWait = DispatchSemaphore(value: 0)
        let first = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSaveLockAcquiredForTesting: {
                firstHasLock.signal()
                _ = releaseFirst.wait(timeout: .now() + 10)
            }
        )
        let second = SessionPersistence(
            backupDirectory: fixture.backup,
            beforeSaveLockForTesting: {
                secondReachedLockWait.signal()
            }
        )
        let firstRead = await first.read(
            for: fixture.photos,
            folderIdentity: identity
        )
        let firstAccess = try XCTUnwrap(firstRead.access)
        let secondRead = await second.read(
            for: fixture.photos,
            folderIdentity: identity
        )
        let secondAccess = try XCTUnwrap(secondRead.access)
        let firstSession = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let secondSession = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .no
        )

        // Force the authoritative folder write to fail so this also proves
        // that the identity-keyed fallback participates in the locked CAS.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: fixture.photos.path
        )
        let firstSave = Task {
            await first.save(
                firstSession,
                for: fixture.photos,
                sequence: 1,
                access: firstAccess
            )
        }
        let firstWait = await waitForSemaphore(firstHasLock)
        XCTAssertEqual(firstWait, .success)
        let secondSave = Task {
            await second.save(
                secondSession,
                for: fixture.photos,
                sequence: 1,
                access: secondAccess
            )
        }
        let secondWait = await waitForSemaphore(secondReachedLockWait)
        XCTAssertEqual(secondWait, .success)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: SessionPersistence.sidecarURL(
                    for: fixture.photos
                ).path
            )
        )
        releaseFirst.signal()

        let firstResult = await firstSave.value
        let secondResult = await secondSave.value
        guard case .savedToBackup = firstResult else {
            return XCTFail("first writer should own the backup lineage, got \(firstResult)")
        }
        XCTAssertEqual(secondResult, .sidecarChanged)
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        XCTAssertEqual(
            try readSession(at: backup).entries.first?.rating,
            Rating.yes.rawValue
        )
    }

    func testContendedPersistenceLockReturnsInsteadOfWaitingForever() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Louppe-BoundedPersistenceLock-\(UUID().uuidString)",
            isDirectory: true
        )
        let lock = root.appendingPathComponent("session.lock")
        let holderAcquired = DispatchSemaphore(value: 0)
        let releaseHolder = DispatchSemaphore(value: 0)
        defer {
            releaseHolder.signal()
            try? FileManager.default.removeItem(at: root)
        }

        let holder = Task.detached {
            try DurableFileIO.withExclusiveFileLock(at: lock) {
                holderAcquired.signal()
                _ = releaseHolder.wait(timeout: .now() + 10)
            }
        }
        let acquisition = await waitForSemaphore(holderAcquired)
        XCTAssertEqual(acquisition, .success)

        let startedAt = DispatchTime.now().uptimeNanoseconds
        do {
            try DurableFileIO.withExclusiveFileLock(
                at: lock,
                timeout: 0.15
            ) {}
            XCTFail("the second writer unexpectedly acquired the held lock")
        } catch DurableFileIO.IOError.system(
            let operation,
            _,
            let code
        ) {
            XCTAssertEqual(operation, "wait for persistence lock")
            XCTAssertEqual(code, EWOULDBLOCK)
        } catch {
            XCTFail("unexpected lock error: \(error)")
        }
        let elapsed = Double(
            DispatchTime.now().uptimeNanoseconds - startedAt
        ) / 1_000_000_000
        XCTAssertGreaterThanOrEqual(
            elapsed,
            0.10,
            "contention should use the bounded retry window"
        )
        XCTAssertLessThan(
            elapsed,
            1,
            "a second Louppe process must not leave saving or Quit deadlocked"
        )

        releaseHolder.signal()
        try await holder.value
        XCTAssertNoThrow(
            try DurableFileIO.withExclusiveFileLock(
                at: lock,
                timeout: 0.15
            ) {}
        )
    }

    func testPersistenceReportsContendedLockAsBusy() async throws {
        let fixture = try makeFixture(named: "BusyPersistenceResult")
        let holderAcquired = DispatchSemaphore(value: 0)
        let releaseHolder = DispatchSemaphore(value: 0)
        defer {
            releaseHolder.signal()
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let first = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSaveLockAcquiredForTesting: {
                holderAcquired.signal()
                _ = releaseHolder.wait(timeout: .now() + 10)
            }
        )
        let second = SessionPersistence(backupDirectory: fixture.backup)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(
            at: fixture.photos
        )
        let firstRead = await first.read(
            for: fixture.photos,
            folderIdentity: identity
        )
        let firstAccess = try XCTUnwrap(firstRead.access)
        let secondRead = await second.read(
            for: fixture.photos,
            folderIdentity: identity
        )
        let secondAccess = try XCTUnwrap(secondRead.access)
        let session = currentSession(
            folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"),
            rating: .yes
        )
        let holdingSave = Task {
            await first.save(
                session,
                for: fixture.photos,
                sequence: 1,
                access: firstAccess
            )
        }
        let acquisition = await waitForSemaphore(holderAcquired)
        XCTAssertEqual(acquisition, .success)

        let busyResult = await second.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: secondAccess
        )
        XCTAssertEqual(
            busyResult,
            .failed(SessionPersistence.SaveFailure(
                sidecar: .busy,
                backup: .busy
            ))
        )

        releaseHolder.signal()
        _ = await holdingSave.value
    }

    func testUnavailableBackupLineageCannotSupersedeContendedBackupSave() async throws {
        let fixture = try makeFixture(named: "UnavailableBackupContention")
        let newerHasLock = DispatchSemaphore(value: 0)
        let releaseNewer = DispatchSemaphore(value: 0)
        let staleReachedLockWait = DispatchSemaphore(value: 0)
        let staleHasLock = DispatchSemaphore(value: 0)
        let releaseStale = DispatchSemaphore(value: 0)
        defer {
            releaseNewer.signal()
            releaseStale.signal()
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: fixture.photos.path
            )
            if let backup = try? FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backup.path
                )
            }
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let source = fixture.photos.appendingPathComponent("A.png")
        let baseline = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let initial = SessionPersistence(backupDirectory: fixture.backup)
        let initialResult = await initial.save(
            baseline,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialResult, .savedToSidecar)
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )

        // The stale access can authenticate only the sidecar. Its unknown
        // fallback must not be treated as a wildcard after the lock is taken.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: backup.path
        )
        let stale = SessionPersistence(
            backupDirectory: fixture.backup,
            beforeSaveLockForTesting: {
                staleReachedLockWait.signal()
            },
            afterSaveLockAcquiredForTesting: {
                staleHasLock.signal()
                _ = releaseStale.wait(timeout: .now() + 10)
            }
        )
        let staleRead = await stale.read(for: fixture.photos)
        let staleAccess = try XCTUnwrap(staleRead.access)
        XCTAssertEqual(staleAccess.backupRevision, .unavailable)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: backup.path
        )
        let newer = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSaveLockAcquiredForTesting: {
                newerHasLock.signal()
                _ = releaseNewer.wait(timeout: .now() + 10)
            }
        )
        let newerRead = await newer.read(for: fixture.photos)
        let newerAccess = try XCTUnwrap(newerRead.access)
        guard case .content = newerAccess.backupRevision else {
            return XCTFail("newer writer should observe the readable backup")
        }
        var newerSession = baseline
        newerSession.entries[0].rating = Rating.no.rawValue
        var staleSession = baseline
        staleSession.entries[0].rating = Rating.undecided.rawValue

        // The newer writer must fall back to the backup while the stale writer
        // queues on the same physical-folder lock.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: fixture.photos.path
        )
        let newerSave = Task {
            await newer.save(
                newerSession,
                for: fixture.photos,
                sequence: 1,
                access: newerAccess
            )
        }
        let newerWait = await waitForSemaphore(newerHasLock)
        XCTAssertEqual(newerWait, .success)
        let staleSave = Task {
            await stale.save(
                staleSession,
                for: fixture.photos,
                sequence: 1,
                access: staleAccess
            )
        }
        let staleQueueWait = await waitForSemaphore(staleReachedLockWait)
        XCTAssertEqual(staleQueueWait, .success)
        releaseNewer.signal()
        let staleAcquisitionWait = await waitForSemaphore(staleHasLock)
        XCTAssertEqual(staleAcquisitionWait, .success)

        // Make the stale sidecar write viable only after the newer backup is
        // committed. A correct CAS rejects it before filesystem permissions
        // can influence the result.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: fixture.photos.path
        )
        releaseStale.signal()
        let newerResult = await newerSave.value
        let staleResult = await staleSave.value
        guard case .savedToBackup = newerResult else {
            return XCTFail("newer writer should save to backup, got \(newerResult)")
        }
        XCTAssertEqual(staleResult, .sidecarChanged)
        XCTAssertEqual(
            try readSidecar(in: fixture.photos)?.entries.first?.rating,
            Rating.yes.rawValue
        )
        XCTAssertEqual(
            try readSession(at: backup).entries.first?.rating,
            Rating.no.rawValue
        )
        let loaded = await SessionPersistence(
            backupDirectory: fixture.backup
        ).read(for: fixture.photos)
        XCTAssertEqual(loaded.origin, .backup)
        XCTAssertEqual(
            loaded.session?.entries.first?.rating,
            Rating.no.rawValue
        )
    }

    func testPersistenceKeepsExactComposedFolderURLForSidecar() async throws {
        let root = try temporaryFolder("ExactFolder")
        let folder = rawChildURL(
            in: root,
            nameBytes: Array("caf".utf8) + [0xC3, 0xA9],
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: false
        )
        let source = folder.appendingPathComponent("A.png")
        try Data(contentsOf: URL(
            fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png"
        )).write(to: source)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        let persistence = SessionPersistence(backupDirectory: backup)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(
            at: folder
        )
        let read = await persistence.read(
            for: folder,
            folderIdentity: identity
        )
        let access = try XCTUnwrap(read.access)

        let result = await persistence.save(
            currentSession(folder: folder, file: source, rating: .yes),
            for: folder,
            sequence: 1,
            access: access
        )

        XCTAssertEqual(result, .savedToSidecar)
        let sidecar = SessionPersistence.sidecarURL(for: folder)
        XCTAssertEqual(
            sidecar.path(percentEncoded: true),
            folder.path(percentEncoded: true)
                + SessionConstants.sidecarName
        )
        XCTAssertTrue(sidecar.path(percentEncoded: true).contains("caf%C3%A9"))
        XCTAssertFalse(sidecar.path(percentEncoded: true).contains("cafe%CC%81"))
        XCTAssertEqual(
            try readSession(at: sidecar).entries.first?.rating,
            Rating.yes.rawValue
        )
    }

    func testUnreadableBackupDoesNotBlockExactSidecarSaveOrGetReplaced() async throws {
        let fixture = try makeFixture(named: "UnreadableBackupLineage")
        let source = fixture.photos.appendingPathComponent("A.png")
        let initial = SessionPersistence(backupDirectory: fixture.backup)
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
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let originalBackup = try Data(contentsOf: backup)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: backup.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: backup.path
            )
        }

        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        XCTAssertEqual(read.origin, .sidecar)
        session.entries[0].rating = Rating.no.rawValue
        let result = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1,
            access: access
        )

        XCTAssertEqual(result, .savedToSidecar)
        XCTAssertEqual(
            try readSidecar(in: fixture.photos)?.entries.first?.rating,
            Rating.no.rawValue
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: backup.path
        )
        XCTAssertEqual(try Data(contentsOf: backup), originalBackup)
    }

    func testReadRejectsSidecarChangedAfterExactBytesWereDecoded() async throws {
        let fixture = try makeFixture(named: "ReadLineage")
        let source = fixture.photos.appendingPathComponent("A.png")
        let initialPersistence = SessionPersistence(
            backupDirectory: fixture.backup
        )
        let firstSession = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        let firstSave = await initialPersistence.save(
            firstSession,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(firstSave, .savedToSidecar)

        var replacementSession = firstSession
        replacementSession.scannedAt = firstSession.scannedAt
            .addingTimeInterval(1)
        replacementSession.entries[0].rating = Rating.no.rawValue
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let replacementData = try encoder.encode(replacementSession)
        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReadForTesting: {
                try! replacementData.write(to: sidecar, options: .atomic)
            }
        )
        let identity = try SessionPersistence.SourceFolderIdentity.capture(
            at: fixture.photos
        )

        let read = await persistence.read(
            for: fixture.photos,
            folderIdentity: identity
        )

        XCTAssertNil(read.session)
        XCTAssertNil(read.access)
        XCTAssertEqual(read.problems, [.sidecarChanged])
        XCTAssertNotNil(read.blockingMessage)
        XCTAssertEqual(try Data(contentsOf: sidecar), replacementData)
    }

    /// Identical bytes are decoded once; the folder rules still differ per place.
    func testBackupWithTheSidecarsBytesKeepsItsOwnFolderCheck() async throws {
        let fixture = try makeFixture(named: "SharedDecode")
        let source = fixture.photos.appendingPathComponent("A.png")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let current = currentSession(folder: fixture.photos, file: source, rating: .yes)
        let save = await persistence.save(current, for: fixture.photos, sequence: 1)
        XCTAssertEqual(save, .savedToSidecar)
        let sidecar = fixture.photos.appendingPathComponent(SessionConstants.sidecarName)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: sidecar), try Data(contentsOf: backup))
        let matching = await SessionPersistence(backupDirectory: fixture.backup).read(for: fixture.photos)
        XCTAssertEqual(matching.origin, .sidecar)
        XCTAssertEqual(matching.problems, [])

        // Open Anyway accepts this exact legacy sidecar, never its backup copy.
        var legacy = current
        legacy.version = 3
        legacy.sourcePath = "/Volumes/Elsewhere"
        for index in legacy.entries.indices { legacy.entries[index].fileIdentity = nil }
        try writeSession(legacy, to: sidecar)
        try writeSession(legacy, to: backup)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(at: fixture.photos)
        let refused = await persistence.read(for: fixture.photos, folderIdentity: identity)
        XCTAssertNil(refused.session)
        let authorization = try XCTUnwrap(refused.legacySidecarRelocationAuthorization)
        let accepted = await persistence.read(for: fixture.photos, folderIdentity: identity,
                                              legacySidecarRelocationAuthorization: authorization)
        XCTAssertEqual(accepted.origin, .sidecar)
        XCTAssertEqual(accepted.session?.entries.first?.rating, Rating.yes.rawValue)
        XCTAssertEqual(accepted.problems, [.differentSourceFolder(.backup)])

        // An invalid copy is a problem in both places.
        legacy.entries[0].rating = "maybe"
        try writeSession(legacy, to: sidecar)
        try writeSession(legacy, to: backup)
        let invalid = await persistence.read(for: fixture.photos, folderIdentity: identity)
        XCTAssertEqual(invalid.problems, [.invalidEntry(.sidecar), .invalidEntry(.backup)])
    }

    func testCancelledEarlyReadStopsBeforeDecoding() async throws {
        let fixture = try makeFixture(named: "CancelledEarlyRead")
        let source = fixture.photos.appendingPathComponent("A.png")
        try writeSession(currentSession(folder: fixture.photos, file: source, rating: .yes),
                         to: fixture.photos.appendingPathComponent(SessionConstants.sidecarName))
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let prepared = await persistence.prepareRead(for: fixture.photos)
        XCTAssertNotNil(prepared)
        let cancelled = await Task { [folder = fixture.photos] in
            withUnsafeCurrentTask { $0?.cancel() }
            return await persistence.prepareRead(for: folder)
        }.value
        XCTAssertNil(cancelled)
    }

    /// Another window or Mac can save between the early decode and the read.
    func testEarlyReadOfAReplacedSidecarIsNotReused() async throws {
        let fixture = try makeFixture(named: "StaleEarlyRead")
        let source = fixture.photos.appendingPathComponent("A.png")
        let sidecar = fixture.photos.appendingPathComponent(SessionConstants.sidecarName)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(at: fixture.photos)
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        try writeSession(currentSession(folder: fixture.photos, file: source, rating: .yes), to: sidecar)
        let early = await persistence.prepareRead(for: fixture.photos)
        let prepared = try XCTUnwrap(early)

        try writeSession(currentSession(folder: fixture.photos, file: source, rating: .no), to: sidecar)
        let result = await persistence.read(for: fixture.photos, folderIdentity: identity,
                                            legacySidecarRelocationAuthorization: nil, prepared: prepared)
        XCTAssertEqual(result.origin, .sidecar)
        XCTAssertEqual(result.session?.entries.first?.rating, Rating.no.rawValue)
        XCTAssertEqual(result.problems, [])
    }

    func testSnapshotGenerationOutranksWallClockAndLegacySnapshots() async throws {
        let fixture = try makeFixture(named: "SnapshotGenerationOrdering")
        let source = fixture.photos.appendingPathComponent("A.png")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        var initial = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        initial.scannedAt = Date(timeIntervalSince1970: 200)
        let initialSave = await persistence.save(
            initial,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)

        let sidecar = fixture.photos.appendingPathComponent(
            SessionConstants.sidecarName
        )
        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let first = try XCTUnwrap(readSidecar(in: fixture.photos))
        XCTAssertEqual(first.snapshotGeneration, 1)

        var newerGeneration = first
        newerGeneration.snapshotGeneration = 2
        newerGeneration.scannedAt = Date(timeIntervalSince1970: 100)
        newerGeneration.entries[0].rating = Rating.no.rawValue
        try writeSession(newerGeneration, to: backup)

        var loaded = await SessionPersistence(
            backupDirectory: fixture.backup
        ).read(for: fixture.photos)
        XCTAssertEqual(loaded.origin, .backup)
        XCTAssertEqual(loaded.session?.snapshotGeneration, 2)
        XCTAssertEqual(loaded.session?.entries[0].rating, Rating.no.rawValue)

        var futureDatedLegacy = newerGeneration
        futureDatedLegacy.snapshotGeneration = nil
        futureDatedLegacy.scannedAt = Date(timeIntervalSince1970: 10_000)
        try writeSession(futureDatedLegacy, to: backup)
        loaded = await SessionPersistence(
            backupDirectory: fixture.backup
        ).read(for: fixture.photos)
        XCTAssertEqual(
            loaded.origin,
            .sidecar,
            "a generated snapshot must outrank a future-dated pre-generation backup"
        )
        XCTAssertEqual(loaded.session?.entries[0].rating, Rating.yes.rawValue)

        var legacySidecar = first
        legacySidecar.snapshotGeneration = nil
        legacySidecar.scannedAt = Date(timeIntervalSince1970: 100)
        try writeSession(legacySidecar, to: sidecar)
        futureDatedLegacy.scannedAt = Date(timeIntervalSince1970: 200)
        try writeSession(futureDatedLegacy, to: backup)
        loaded = await SessionPersistence(
            backupDirectory: fixture.backup
        ).read(for: fixture.photos)
        XCTAssertEqual(
            loaded.origin,
            .backup,
            "two old snapshots must retain their backward-compatible timestamp ordering"
        )
    }

    func testSnapshotGenerationAdvancesAcrossBackupOnlyAndOrdinarySaves() async throws {
        let fixture = try makeFixture(named: "BackupGeneration")
        let source = fixture.photos.appendingPathComponent("A.png")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        var session = currentSession(
            folder: fixture.photos,
            file: source,
            rating: .yes
        )
        session.scannedAt = Date(timeIntervalSince1970: 300)
        let initialSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 1
        )
        XCTAssertEqual(initialSave, .savedToSidecar)
        let initialRead = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(initialRead.access)
        let originalPermissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(
                atPath: fixture.photos.path
            )[.posixPermissions] as? NSNumber
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: originalPermissions],
                ofItemAtPath: fixture.photos.path
            )
        }

        session.scannedAt = Date(timeIntervalSince1970: 200)
        session.entries[0].rating = Rating.no.rawValue
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o500)],
            ofItemAtPath: fixture.photos.path
        )
        let backupOnly = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 2,
            access: access
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: originalPermissions],
            ofItemAtPath: fixture.photos.path
        )
        guard case .savedToBackup = backupOnly else {
            return XCTFail(
                "a read-only sidecar must fall back to the writable backup, got \(backupOnly)"
            )
        }

        let backup = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: fixture.backup,
                includingPropertiesForKeys: nil
            ).first
        )
        let backupSession = try readSession(at: backup)
        XCTAssertEqual(backupSession.snapshotGeneration, 2)
        XCTAssertEqual(backupSession.entries[0].rating, Rating.no.rawValue)
        XCTAssertEqual(
            try XCTUnwrap(readSidecar(in: fixture.photos)).snapshotGeneration,
            1
        )

        session.scannedAt = Date(timeIntervalSince1970: 100)
        session.entries[0].rating = Rating.undecided.rawValue
        let finalSave = await persistence.save(
            session,
            for: fixture.photos,
            sequence: 3,
            access: access
        )
        XCTAssertEqual(finalSave, .savedToSidecar)
        let final = try XCTUnwrap(readSidecar(in: fixture.photos))
        XCTAssertEqual(final.snapshotGeneration, 3)
        XCTAssertEqual(
            final.entries[0].rating,
            Rating.undecided.rawValue
        )
    }

    func testCommittedSidecarRequiresDirectoryFlushOrDurableBackupBeforeSuccess() async throws {
        let fixture = try makeFixture(named: "SidecarFlushFailure")
        let failures = PersistenceFailureSwitch()
        failures.setEnabled(true)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
                }
            },
            beforeBackupValidationForTesting: {
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "write", path: "backup", code: ENOSPC)
                }
            },
            beforeDirectorySyncRetryForTesting: { _ in
                if failures.isEnabled {
                    throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
                }
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        let failed = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(failed, .failed(.init(sidecar: .other, backup: .outOfSpace)))
        XCTAssertFalse(failed.canDiscardInMemoryState)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.snapshotGeneration, 1)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.entries.first?.rating, Rating.yes.rawValue)

        // Visible bytes remain our CAS lineage, but must not supersede Retry.
        failures.setEnabled(false)
        let retried = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(retried, .savedToSidecar)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.snapshotGeneration, 2)
        let superseded = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(superseded, .superseded)
    }

    func testCommittedSidecarRecoversWithARealDirectoryFlushEvenWithoutBackup() async throws {
        let fixture = try makeFixture(named: "RetrySidecarDirectoryFlush")
        // A regular file cannot host a backup snapshot.
        try Data("not a directory".utf8).write(to: fixture.backup)
        let flushReached = DispatchSemaphore(value: 0)
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
            },
            beforeDirectorySyncRetryForTesting: { _ in flushReached.signal() }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        let flushAttempt = await waitForSemaphore(flushReached)
        XCTAssertEqual(flushAttempt, .success)
        XCTAssertEqual(result, .savedToSidecar)
        XCTAssertTrue(result.canDiscardInMemoryState)
    }

    func testFailedSidecarFlushUsesDurableBackupAndReportsBackupSuccess() async throws {
        let fixture = try makeFixture(named: "SidecarFlushBackupFallback")
        let persistence = SessionPersistence(
            backupDirectory: fixture.backup,
            afterSidecarReplaceForTesting: {
                throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
            },
            beforeDirectorySyncRetryForTesting: { _ in
                throw DurableFileIO.IOError.system(operation: "fsync", path: "sidecar", code: EIO)
            }
        )
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(result, .savedToBackup(sidecarFailure: .other))
        XCTAssertTrue(result.canDiscardInMemoryState)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try readSession(at: backup).entries.first?.rating, Rating.yes.rawValue)
    }

    func testReadOnlySourceReportsPermissionDeniedWithDurableBackup() async throws {
        let fixture = try makeFixture(named: "ReadOnlySourceReason")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.photos.path)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let session = currentSession(folder: fixture.photos,
            file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.photos.path)
        let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
        XCTAssertEqual(result, .savedToBackup(sidecarFailure: .permissionDenied))
        XCTAssertTrue(result.canDiscardInMemoryState)
    }

    func testDescriptorFailuresPreserveSpaceVolumeAndPermissionReasons() async throws {
        let cases: [(Int32, SessionPersistence.FailureReason)] = [
            (ENOSPC, .outOfSpace), (ENODEV, .volumeUnavailable),
            (EACCES, .permissionDenied), (EPERM, .permissionDenied),
            (EROFS, .permissionDenied), (ENOENT, .volumeUnavailable),
        ]
        for (code, expected) in cases {
            let fixture = try makeFixture(named: "DescriptorFailure-\(code)")
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.photos.path)
                try? FileManager.default.removeItem(at: fixture.root)
            }
            let persistence = SessionPersistence(
                backupDirectory: fixture.backup,
                beforeBackupValidationForTesting: {
                    throw DurableFileIO.IOError.system(operation: "write", path: "backup", code: code)
                }
            )
            let read = await persistence.read(for: fixture.photos)
            let access = try XCTUnwrap(read.access)
            let session = currentSession(folder: fixture.photos,
                file: fixture.photos.appendingPathComponent("A.png"), rating: .yes)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.photos.path)
            let result = await persistence.save(session, for: fixture.photos, sequence: 1, access: access)
            XCTAssertEqual(result, .failed(.init(sidecar: .permissionDenied, backup: expected)))
        }
    }

    func testLateSaveCannotReplaceANewerOneAndAnEmptySessionCan() async throws {
        let fixture = try makeFixture(named: "SaveOrder")
        let source = fixture.photos.appendingPathComponent("A.png")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        func save(_ session: SessionFile, _ sequence: UInt64) async -> SessionFile? {
            _ = await persistence.save(session, for: fixture.photos, sequence: sequence)
            return await persistence.read(for: fixture.photos).session
        }
        _ = await save(currentSession(folder: fixture.photos, file: source, rating: .yes), 2)
        let late = await save(currentSession(folder: fixture.photos, file: source, rating: .no), 1)
        XCTAssertEqual(late?.entries.first?.rating, Rating.yes.rawValue)

        var empty = currentSession(folder: fixture.photos, file: source, rating: .yes)
        empty.entries = []
        let emptied = await save(empty, 3)
        XCTAssertEqual(emptied?.entries.isEmpty, true, "old decisions must not come back")
    }

    func testCorruptSidecarRecoversFromTheBackupAndSaysSo() async throws {
        let fixture = try makeFixture(named: "CorruptSidecar")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        _ = await persistence.save(
            currentSession(folder: fixture.photos, file: fixture.photos.appendingPathComponent("A.png"), rating: .yes),
            for: fixture.photos, sequence: 1)
        try Data("not-json".utf8).write(to: SessionPersistence.sidecarURL(for: fixture.photos), options: .atomic)

        let loaded = await persistence.read(for: fixture.photos)
        XCTAssertEqual(loaded.origin, .backup)
        XCTAssertNotNil(loaded.recoveryMessage)
        XCTAssertEqual(loaded.session?.entries.first?.rating, Rating.yes.rawValue)
    }

    /// A valid backup is no reason to overrule a sidecar that Louppe can't trust.
    func testInvalidSidecarsStopOpeningDespiteAValidBackup() async throws {
        let fixture = try makeFixture(named: "InvalidSidecars")
        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        // Version 3 added the exact names and needs no file identity, so each
        // file below is wrong in one way only.
        func session(version: Int = 3, _ names: [String],
                     rating: String = Rating.yes.rawValue, folder: URL? = nil) -> SessionFile {
            SessionFile(version: version, sourcePath: (folder ?? fixture.photos).path,
                        scannedAt: Date(timeIntervalSince1970: 0),
                        entries: names.map { .init(filename: $0, pairedFilename: nil, rating: rating, ratedAt: nil) },
                        fileIDEncoding: version < 3 ? nil : .percentEncodedFileSystemPath)
        }
        _ = await persistence.save(session(["IMG.JPG"]), for: fixture.photos, sequence: 1)
        let valid = await persistence.read(for: fixture.photos)
        XCTAssertNil(valid.blockingMessage)
        var noEncoding = session(["IMG.JPG"])
        noEncoding.fileIDEncoding = nil
        var fileInTwoEntries = session(["A.NEF", "A.JPG"])
        fileInTwoEntries.entries[0].pairedFilename = "A.JPG"
        let invalid = [
            ("a newer format", session(version: 99, ["IMG.JPG"])),
            ("another folder", session(["IMG.JPG"], folder: fixture.root.appendingPathComponent("Other"))),
            ("no file-name encoding", noEncoding),
            ("an unencoded name", session(["caf\u{00E9}.NEF"])),
            ("a malformed escape", session(["bad%GG.NEF"])),
            ("one file in two entries", fileInTwoEntries),
        ]
        for (name, session) in invalid {
            try writeSession(session, to: SessionPersistence.sidecarURL(for: fixture.photos))
            let loaded = await persistence.read(for: fixture.photos)
            XCTAssertNotNil(loaded.blockingMessage, name)
        }

        try FileManager.default.removeItem(at: fixture.backup)
        try writeSession(session(["../OUTSIDE.JPG"], rating: "maybe"),
                         to: SessionPersistence.sidecarURL(for: fixture.photos))
        let loaded = await persistence.read(for: fixture.photos)
        XCTAssertNil(loaded.session)
        XCTAssertNotNil(loaded.blockingMessage)
    }

    /// Backup and lock names follow the folder's identity, never the app's language.
    func testBackupAndLockKeepExistingIdentityAndRecoverRatings() async throws {
        let fixture = try makeFixture(named: "BackupName")
        let photos = fixture.photos
        let backups = fixture.backup
        let file = photos.appendingPathComponent("A.JPG")
        try Data("original".utf8).write(to: file)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(at: photos)
        let volume = identity.volumeUUIDString.map { "uuid:\($0)" }
            ?? "legacy:\(identity.volumeRootPath):\(identity.systemNumber)"
        let input = "\(volume)|\(identity.fileNumber)|\(identity.birthTime.seconds)|\(identity.birthTime.nanoseconds)"
        let digest = SHA256.hash(data: Data(input.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let backup = backups.appendingPathComponent("folder-\(digest).json")
        let lock = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe/SessionLocks/folder-\(digest).lock")
        defer { try? FileManager.default.removeItem(at: lock) }
        let persistence = SessionPersistence(backupDirectory: backups)
        let session = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: photos.path,
            scannedAt: Date(),
            entries: [SessionEntry(
                filename: "A.JPG", pairedFilename: nil, rating: "yes", ratedAt: nil,
                fileIdentity: try FileOperationJournal.captureIdentity(at: file)
            )],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let saved = await persistence.save(session, for: photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path))
        try FileManager.default.removeItem(at: SessionPersistence.sidecarURL(for: photos))
        let recovered = await SessionPersistence(backupDirectory: backups).read(for: photos)
        XCTAssertEqual(recovered.session?.entries.first?.rating, "yes")
        XCTAssertEqual(recovered.session?.entries.first?.filename, "A.JPG")
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    private func rawChildURL(
        in parent: URL,
        nameBytes: [UInt8],
        isDirectory: Bool
    ) -> URL {
        var representation = parent.withUnsafeFileSystemRepresentation {
            pointer -> [UInt8] in
            guard let pointer else { return [] }
            var bytes: [UInt8] = []
            var cursor = pointer
            while cursor.pointee != 0 {
                bytes.append(UInt8(bitPattern: cursor.pointee))
                cursor = cursor.advanced(by: 1)
            }
            return bytes
        }
        if representation.last != 0x2F {
            representation.append(0x2F)
        }
        representation.append(contentsOf: nameBytes)
        var terminated = representation.map(Int8.init(bitPattern:))
        terminated.append(0)
        return terminated.withUnsafeBufferPointer { buffer in
            URL(
                fileURLWithFileSystemRepresentation: buffer.baseAddress!,
                isDirectory: isDirectory,
                relativeTo: nil
            )
        }
    }
}
