import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Quitting and closing never lose a rating, and never wait for a copy that is only optional.
@MainActor
final class SessionQuitTests: SessionDurabilityTestCase {
    func testTerminationPreparationBlocksLateRatingMutations() async throws {
        let fixture = try makeFixture(named: "TerminationBarrier")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.backup
            )
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)

        store.beginTerminationPreparation()
        store.rate(.yes, at: 0)
        XCTAssertEqual(
            store.items.first?.rating,
            .undecided,
            "the final-save window must reject ratings arriving after its snapshot boundary"
        )

        store.cancelTerminationPreparation()
        store.rate(.yes, at: 0)
        XCTAssertEqual(store.items.first?.rating, .yes)
        _ = await store.saveSessionForTermination()
    }

    func testFinalSaveConsumesDeferredCheckpointWithoutStartingAThirdWrite() async throws {
        let fixture = try makeFixture(named: "SaveCoalescing")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = GatedSessionPersistence()
        let store = SessionStore(
            persistence: persistence,
            saveTrailingDelay: 5,
            saveMaximumDelay: 0.05
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)

        // The scan's first snapshot is deliberately held in flight. The
        // maximum-age timer must coalesce the rating behind it.
        store.rate(.yes, at: 0)
        try await waitForDeferredSave(in: store)

        let checkpointAwaited = expectation(description: "Quit is awaiting the active checkpoint")
        store.onAwaitingPersistenceCheckpointForTesting = { checkpointAwaited.fulfill() }
        store.beginTerminationPreparation()
        let finalSave = Task { @MainActor in
            await store.saveSessionForTermination()
        }

        // Quit must await the active checkpoint instead of launching another
        // full snapshot alongside it. Once that older checkpoint completes,
        // the deferred rating is captured exactly once.
        await fulfillment(of: [checkpointAwaited], timeout: 5)
        let callsBeforeActiveCheckpointCompletes =
            await persistence.saveCallCount()
        XCTAssertEqual(callsBeforeActiveCheckpointCompletes, 1)
        await persistence.releaseNextSave()
        try await waitForSaveCalls(2, in: persistence)

        await persistence.releaseAllSaves()
        let result = await finalSave.value
        XCTAssertEqual(result, .savedToSidecar)

        // Completion observers run separately from the awaiting Quit task.
        // Wait on the store's exact bookkeeping instead of guessing how many
        // scheduler turns they need.
        let reachedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(
            reachedIdle,
            "the explicit final save must leave persistence bookkeeping idle"
        )
        let saveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(
            saveCallCount,
            2,
            "the explicit final snapshot must consume the already-satisfied deferred save"
        )
    }

    func testCleanTerminationAwaitsOptionalInitialCheckpointWithoutDuplicatingIt() async throws {
        let fixture = try makeFixture(named: "CleanActiveTermination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = GatedSessionPersistence()
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)

        let checkpointAwaited = expectation(description: "Quit is awaiting the active checkpoint")
        store.onAwaitingPersistenceCheckpointForTesting = { checkpointAwaited.fulfill() }
        store.beginTerminationPreparation()
        let completion = CompletionProbe()
        let termination = Task { @MainActor in
            let result = await store.saveSessionForTermination()
            await completion.markFinished()
            return result
        }
        await fulfillment(of: [checkpointAwaited], timeout: 5)
        let callsWhileCheckpointIsActive = await persistence.saveCallCount()
        let finishedBeforeCheckpoint = await completion.isFinished()
        XCTAssertFalse(
            finishedBeforeCheckpoint,
            "Quit must await an already-active durability checkpoint"
        )
        XCTAssertEqual(callsWhileCheckpointIsActive, 1)

        await persistence.releaseAllSaves()
        let result = await termination.value
        XCTAssertEqual(result, .savedToSidecar)
        let reachedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(reachedIdle)
        let finalSaveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(finalSaveCallCount, 1)
    }

    func testFailedOptionalInitialCheckpointDoesNotBlockCleanQuit() async throws {
        let fixture = try makeFixture(named: "CleanFailedActiveTermination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let failure = SessionPersistence.SaveResult.failed(
            SessionPersistence.SaveFailure(
                sidecar: .volumeUnavailable,
                backup: .outOfSpace
            )
        )
        let persistence = GatedSessionPersistence(results: [failure])
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)

        let checkpointAwaited = expectation(description: "Quit is awaiting the active checkpoint")
        store.onAwaitingPersistenceCheckpointForTesting = { checkpointAwaited.fulfill() }
        store.beginTerminationPreparation()
        let termination = Task { @MainActor in
            await store.saveSessionForTermination()
        }
        await fulfillment(of: [checkpointAwaited], timeout: 5)
        let callsBeforeRelease = await persistence.saveCallCount()
        XCTAssertEqual(callsBeforeRelease, 1)

        await persistence.releaseAllSaves()
        let result = await termination.value
        XCTAssertNil(
            result,
            "failure of optional maintenance must not produce a Quit blocker"
        )
        let finalSaveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(finalSaveCallCount, 1)
        XCTAssertTrue(
            store.persistenceWarning?.contains(
                "No new ratings are waiting to be saved"
            ) == true
        )
    }

    func testTerminationRetriesAGenuinelyUnsavedSnapshotOnce() async throws {
        let fixture = try makeFixture(named: "RequiredTerminationRetry")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let failure = SessionPersistence.SaveResult.failed(
            SessionPersistence.SaveFailure(
                sidecar: .volumeUnavailable,
                backup: .outOfSpace
            )
        )
        let persistence = GatedSessionPersistence(
            results: [failure, .savedToSidecar]
        )
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)
        await persistence.releaseAllSaves()
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)

        store.rate(.yes, at: 0)
        store.beginTerminationPreparation()
        let result = await store.saveSessionForTermination()
        let saveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(result, .savedToSidecar)
        XCTAssertEqual(saveCallCount, 2)
    }

    func testTerminationDoesNotRepeatAnInvalidSnapshotCheck() async throws {
        let fixture = try makeFixture(named: "InvalidTerminationSnapshot")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = GatedSessionPersistence(
            results: [.rejectedInvalidSnapshot]
        )
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)
        await persistence.releaseAllSaves()
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)

        store.beginTerminationPreparation()
        let result = await store.saveSessionForTermination()
        let saveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(result, .rejectedInvalidSnapshot)
        XCTAssertEqual(saveCallCount, 1)
    }

    func testDirtyDisconnectedSessionQuitsAfterSavingToLocalBackup() async throws {
        let fixture = try makeFixture(named: "DisconnectedStoreTermination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = SessionPersistence(backupDirectory: fixture.backup)
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        _ = try await waitForSidecar(in: fixture.photos) {
            $0.entries.first?.rating == Rating.undecided.rawValue
        }
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)

        let disconnectedFolder = fixture.root.appendingPathComponent(
            "Disconnected Photos",
            isDirectory: true
        )
        try FileManager.default.moveItem(
            at: fixture.photos,
            to: disconnectedFolder
        )
        store.rate(.no, at: 0)
        store.beginTerminationPreparation()

        let result = await store.saveSessionForTermination()

        XCTAssertEqual(
            result,
            .savedToBackup(sidecarFailure: .volumeUnavailable)
        )
        XCTAssertTrue(result?.canDiscardInMemoryState == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photos.path))
        let disconnectedSidecar = try readSession(
            at: disconnectedFolder.appendingPathComponent(
                SessionConstants.sidecarName
            )
        )
        XCTAssertEqual(
            disconnectedSidecar.entries.first?.rating,
            Rating.undecided.rawValue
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
        let offlineSaveObserverFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(offlineSaveObserverFinished)

        // Backup-only success keeps Retry available for repairing the card's
        // sidecar later, but it is already durable and must never block Quit.
        XCTAssertTrue(store.canRetryPersistence)
        store.cancelTerminationPreparation()
        store.beginTerminationPreparation()
        let cleanOfflineQuit = await store.saveSessionForTermination()
        XCTAssertNil(cleanOfflineQuit)
        XCTAssertTrue(store.canRetryPersistence)
    }

    func testBackupOnlyCloseRemainsOptionalOnTheWelcomeScreen() async throws {
        let fixture = try makeFixture(named: "BackupOnlyClose")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let persistence = GatedSessionPersistence(
            results: [
                .savedToSidecar,
                .savedToBackup(sidecarFailure: .volumeUnavailable),
            ]
        )
        let store = SessionStore(
            persistence: persistence,
            saveTrailingDelay: 10,
            saveMaximumDelay: 20
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)
        await persistence.releaseAllSaves()
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)

        store.rate(.yes, at: 0)
        store.closeSession()
        for _ in 0..<240 {
            if case .welcome = store.phase, !store.isSessionTransitioning {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .welcome = store.phase else {
            return XCTFail("a backup-only save should safely close the folder")
        }
        XCTAssertTrue(store.canRetryPersistence)
        let closeSaveCallCount = await persistence.saveCallCount()
        XCTAssertEqual(closeSaveCallCount, 2)

        store.beginTerminationPreparation()
        let quitResult = await store.saveSessionForTermination()
        let finalSaveCallCount = await persistence.saveCallCount()
        XCTAssertNil(quitResult)
        XCTAssertEqual(finalSaveCallCount, 2)
        XCTAssertTrue(store.canRetryPersistence)
    }

    func testNewRatingClearsOptionalSafeWarningAndOlderRepairCannotRestoreIt() async throws {
        let fixture = try makeFixture(named: "OptionalRepairBecomesDirty")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let repairFailure = SessionPersistence.SaveResult.failed(
            SessionPersistence.SaveFailure(
                sidecar: .volumeUnavailable,
                backup: .outOfSpace
            )
        )
        let persistence = GatedSessionPersistence(
            results: [
                .savedToBackup(sidecarFailure: .volumeUnavailable),
                repairFailure,
                .savedToSidecar,
            ]
        )
        let store = SessionStore(persistence: persistence)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        try await waitForSaveCalls(1, in: persistence)
        await persistence.releaseNextSave()
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)
        XCTAssertTrue(
            store.persistenceWarning?.contains("ratings are safe") == true
        )

        store.retryPersistence()
        try await waitForSaveCalls(2, in: persistence)
        store.rate(.yes, at: 0)
        XCTAssertNil(
            store.persistenceWarning,
            "a safe message for an older generation must disappear immediately"
        )

        await persistence.releaseNextSave()
        let repairFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(repairFinished)
        XCTAssertNil(
            store.persistenceWarning,
            "an older optional repair must not label a newer unsaved rating safe"
        )

        await persistence.releaseAllSaves()
        store.beginTerminationPreparation()
        let finalResult = await store.saveSessionForTermination()
        XCTAssertEqual(finalResult, .savedToSidecar)
        XCTAssertNil(store.persistenceWarning)
    }

    func testOversizedDirtySessionKeepsRetryAndRefusesCloseAndQuit() async throws {
        let fixture = try makeFixture(named: "OversizedDirtySession")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let seedStore = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.backup),
            saveTrailingDelay: 10, saveMaximumDelay: 20
        )
        seedStore.openFolder(fixture.photos)
        try await waitForReadySession(seedStore)
        _ = try await waitForSidecar(in: fixture.photos) {
            $0.entries.first?.rating == Rating.undecided.rawValue
        }
        let initialIdle = await seedStore.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialIdle)
        let sidecar = SessionPersistence.sidecarURL(for: fixture.photos)
        let initialSidecar = try Data(contentsOf: sidecar)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backup, includingPropertiesForKeys: nil).first)
        let initialBackup = try Data(contentsOf: backup)
        seedStore.closeSession()
        for _ in 0..<200 {
            if case .welcome = seedStore.phase { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .welcome = seedStore.phase else { return XCTFail("seed session did not close") }
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.backup,
                maximumSnapshotBytesForTesting: initialSidecar.count
            ),
            saveTrailingDelay: 10, saveMaximumDelay: 20
        )
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        let openedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(openedIdle)
        let baselineSidecar = try Data(contentsOf: sidecar)
        let baselineBackup = try Data(contentsOf: backup)
        XCTAssertEqual(baselineSidecar.count, initialSidecar.count)
        XCTAssertEqual(baselineBackup.count, initialBackup.count)
        store.rate(.yes, at: 0)
        store.closeSession()
        for _ in 0..<200 {
            if !store.isSessionTransitioning { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.isSessionTransitioning)
        guard case .ready = store.phase else { return XCTFail("oversized save discarded dirty ratings on Close") }
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertTrue(store.canRetryPersistence)
        XCTAssertTrue(store.persistenceWarning?.contains("too large") == true)
        XCTAssertNotEqual(store.sessionSaveStatus, "Saved")
        XCTAssertEqual(try Data(contentsOf: sidecar), baselineSidecar)
        XCTAssertEqual(try Data(contentsOf: backup), baselineBackup)

        store.retryPersistence()
        let retriedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(retriedIdle)
        XCTAssertTrue(store.canRetryPersistence)
        store.beginTerminationPreparation()
        let quitResult = await store.saveSessionForTermination()
        XCTAssertEqual(quitResult, .failed(.init(sidecar: .snapshotTooLarge, backup: .snapshotTooLarge)))
        XCTAssertEqual(quitResult?.canDiscardInMemoryState, false)
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertEqual(try Data(contentsOf: sidecar), baselineSidecar)
        XCTAssertEqual(try Data(contentsOf: backup), baselineBackup)
        store.cancelTerminationPreparation()
    }

    func testUnsyncedVisibleSidecarCannotMakeDirtySessionSafeForQuit() async throws {
        let fixture = try makeFixture(named: "QuitAfterDirectoryFlushFailure")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let failures = PersistenceFailureSwitch()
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
        let store = SessionStore(persistence: persistence, saveTrailingDelay: 10, saveMaximumDelay: 20)
        store.openFolder(fixture.photos)
        try await waitForReadySession(store)
        _ = try await waitForSidecar(in: fixture.photos) { $0.entries.first?.rating == Rating.undecided.rawValue }
        let initialIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialIdle)
        failures.setEnabled(true)
        store.rate(.yes, at: 0)
        store.beginTerminationPreparation()
        let quitResult = await store.saveSessionForTermination()
        XCTAssertEqual(quitResult, .failed(.init(sidecar: .other, backup: .outOfSpace)))
        XCTAssertEqual(quitResult?.canDiscardInMemoryState, false)
        guard case .ready = store.phase else { return XCTFail("failed save discarded the session") }
        XCTAssertEqual(store.items.first?.rating, .yes)
        let failedIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(failedIdle)
        XCTAssertTrue(store.canRetryPersistence)
        XCTAssertNotEqual(store.sessionSaveStatus, "Saved")
        XCTAssertNotNil(store.persistenceWarning)

        store.cancelTerminationPreparation()
        failures.setEnabled(false)
        store.beginTerminationPreparation()
        let retriedQuitResult = await store.saveSessionForTermination()
        XCTAssertEqual(retriedQuitResult, .savedToSidecar)
        XCTAssertEqual(retriedQuitResult?.canDiscardInMemoryState, true)
        XCTAssertEqual(try readSidecar(in: fixture.photos)?.entries.first?.rating, Rating.yes.rawValue)
        // The final-save caller receives the worker result before the separate
        // UI completion observer necessarily retires its active-save count.
        let finalIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(finalIdle)
        XCTAssertEqual(store.sessionSaveStatus, "Saved")
    }
}

private actor CompletionProbe {
    private var finished = false

    func markFinished() {
        finished = true
    }

    func isFinished() -> Bool {
        finished
    }
}
