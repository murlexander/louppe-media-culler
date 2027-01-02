import Darwin
import Foundation
import XCTest
@testable import Louppe

final class FileOperationJournalTests: XCTestCase {
    func testRestoredMoveRecoveryAfterDestinationFolderWasRemoved() throws {
        let fixture = try makeFixture(named: "RemovedMoveDestination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let movedFolder = fixture.root.appendingPathComponent("Moved")
        try FileManager.default.createDirectory(at: movedFolder, withIntermediateDirectories: false)
        let destination = movedFolder.appendingPathComponent("PHOTO.JPG")
        let writer = try FileOperationJournal.start(kind: .exportMove,
            seeds: [.init(itemID: "photo", source: fixture.source, destination: destination)],
            directory: fixture.journals)
        try writer.mark(.started, fileAt: 0)
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try DurableFileIO.atomicExclusiveRename(from: fixture.source, to: temporary)
        try writer.mark(.staged, fileAt: 0, identityAt: temporary)
        try DurableFileIO.atomicExclusiveRename(from: temporary, to: fixture.source)
        try FileManager.default.removeItem(at: movedFolder)
        _ = FileOperationJournal.finalize(writer, operationIsConsistent: false)
        let result = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(result.unresolvedOperations, 0)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedFolder.path))
    }

    func testRestoredMoveRetryRequiresBothAffectedDirectoryFlushes() throws {
        for failRestoredParent in [true, false] {
            let fixture = try makeFixture(named: "RestoredMoveSyncRetry")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let fm = FileManager.default
            let sourceFolder = fixture.root.appendingPathComponent("Source")
            let movedFolder = fixture.root.appendingPathComponent("Moved")
            for folder in [sourceFolder, movedFolder] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let source = sourceFolder.appendingPathComponent("PHOTO.JPG")
            let destination = movedFolder.appendingPathComponent("PHOTO.JPG")
            let bytes = Data("irreplaceable original".utf8)
            try bytes.write(to: source)
            let original = try FileOperationJournal.captureIdentity(at: source)
            let writer = try FileOperationJournal.start(
                kind: .exportMove,
                seeds: [.init(itemID: "photo", source: source, destination: destination)],
                directory: fixture.journals
            )
            let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
            try writer.mark(.started, fileAt: 0)
            try DurableFileIO.renameWithoutOverwrite(from: source, to: temporary, strategy: .exclusivePOSIX)
            try writer.mark(.staged, fileAt: 0, identityAt: temporary)
            let planURL = writer.token.directory.appendingPathComponent("plan.json")
            let planBytes = try Data(contentsOf: planURL)
            XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))

            // Write + search permits the restore rename, but read-only open
            // for directory fsync must fail. Test both sides of that rename.
            let deniedFolder = failRestoredParent ? sourceFolder : movedFolder
            try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: deniedFolder.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedFolder.path) }
            XCTAssertThrowsError(try DurableFileIO.syncDirectory(deniedFolder, fullSync: true))
            let first = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(first.unresolvedOperations, 1)
            XCTAssertEqual(first.unresolvedFiles, 1)
            XCTAssertEqual(try Data(contentsOf: source), bytes, "the rename succeeded before its flush failed")
            XCTAssertEqual(try FileOperationJournal.captureIdentity(at: source).fileNumber, original.fileNumber)
            XCTAssertFalse(fm.fileExists(atPath: temporary.path))
            XCTAssertFalse(fm.fileExists(atPath: destination.path))

            let retry = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(retry.unresolvedOperations, 1, "unchanged Retry must not accept an unflushed rollback")
            XCTAssertEqual(retry.unresolvedFiles, 1)
            XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
            XCTAssertEqual(try? Data(contentsOf: planURL), planBytes)
            XCTAssertEqual(try Data(contentsOf: source), bytes)

            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedFolder.path)
            let resolved = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(resolved.restoredOperations, 1)
            XCTAssertEqual(resolved.unresolvedOperations, 0)
            XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
            try FileOperationJournal.requireIdentity(original, at: source)
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }

    func testUnstartedMoveRecoveryDoesNotRequireUncreatedDestinationDirectories() throws {
        let fixture = try makeFixture(named: "UnstartedMoveDirectories")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .organizeSource,
            seeds: [.init(itemID: "photo", source: fixture.source,
                destination: fixture.root.appendingPathComponent("NotCreated/Yes/PHOTO.JPG"))],
            directory: fixture.journals
        )
        XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))
        let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
    }

    @MainActor
    func testSessionStoreDoesNotInspectInjectedJournalUnlessExplicitlyEnabled() throws {
        let fixture = try makeFixture(named: "SessionStoreRecoveryIsolation")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let store = SessionStore(
            operationJournalDirectory: fixture.journals
        )

        XCTAssertFalse(store.isRecoveringInterruptedOperations)
        XCTAssertNil(store.operationRecoveryReport)
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(directory: fixture.journals),
            "constructing a test store must not reconcile user-like journal state"
        )
    }

    func testRecoveryKeepsCompletedCopyWhenSourceDriveIsUnavailable() throws {
        let fixture = try makeFixture(named: "CompletedCopyOfflineSource")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.copyItem(at: fixture.source, to: temporary)
        try writer.mark(.staged, fileAt: 0, identityAt: temporary)
        try FileManager.default.moveItem(at: temporary, to: fixture.destination)
        try writer.mark(.completed, fileAt: 0, identityAt: fixture.destination)
        try FileManager.default.removeItem(at: fixture.source)
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedCopies, 1)
        XCTAssertEqual(
            try Data(contentsOf: fixture.destination),
            Data("source".utf8)
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(directory: fixture.journals)
        )
    }

    func testRecoveryPublishesStagedCopyWhenSourceDriveIsUnavailable() throws {
        let fixture = try makeFixture(named: "StagedCopyOfflineSource")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.copyItem(at: fixture.source, to: temporary)
        try writer.mark(.staged, fileAt: 0, identityAt: temporary)
        try FileManager.default.removeItem(at: fixture.source)
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedCopies, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertEqual(
            try Data(contentsOf: fixture.destination),
            Data("source".utf8)
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(directory: fixture.journals)
        )
    }

    func testRecoveryPublishesCompleteCopyWhoseStagedCheckpointWasMissed() throws {
        let fixture = try makeFixture(named: "CompleteStartedCopy")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.copyItem(at: fixture.source, to: temporary)
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedCopies, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertEqual(
            try Data(contentsOf: fixture.destination),
            Data("source".utf8)
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testRecoveryRemovesIdentityRecordedPartialCopy() throws {
        let fixture = try makeFixture(named: "RecordedPartialCopy")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        try Data("partial".utf8).write(
            to: temporary,
            options: .withoutOverwriting
        )
        let partialIdentity = try FileOperationJournal.captureIdentity(
            at: temporary
        )
        try writer.mark(
            .started,
            fileAt: 0,
            identityAt: temporary,
            expectedIdentity: partialIdentity,
            includeStatusChange: false
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.removedPartialCopies, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    func testCopyCheckpointAcceptsMetadataOnlyStatusChange() throws {
        let fixture = try makeFixture(named: "CopyMetadataChange")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.copyItem(at: fixture.source, to: temporary)
        let beforeMetadata = try FileOperationJournal.captureIdentity(
            at: temporary
        )
        usleep(2_000)
        XCTAssertEqual(chmod(temporary.path, mode_t(0o600)), 0)
        let afterMetadata = try FileOperationJournal.captureIdentity(
            at: temporary
        )
        XCTAssertNotEqual(
            beforeMetadata.statusChangeTime,
            afterMetadata.statusChangeTime
        )
        XCTAssertTrue(FileOperationJournal.identitiesMatch(
            expected: beforeMetadata,
            actual: afterMetadata,
            includeStatusChange: false
        ))
        XCTAssertFalse(FileOperationJournal.identitiesMatch(
            expected: beforeMetadata,
            actual: afterMetadata,
            includeStatusChange: true
        ))

        try writer.mark(
            .staged,
            fileAt: 0,
            identityAt: temporary,
            expectedIdentity: beforeMetadata,
            includeStatusChange: false
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))
        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedCopies, 1)
    }

    func testSuccessfulFinalizeRetiresActiveJournalBeforeCleanup() throws {
        let fixture = try makeFixture(named: "SuccessfulRetirement")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )

        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: true
        ))
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
        let contents = try FileManager.default.contentsOfDirectory(
            at: fixture.journals,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(contents.contains {
            $0.pathExtension == "operation" || $0.pathExtension == "retired"
        })
    }

    func testRecoveryCleansStaleRetiredDirectoriesWithoutActivatingThem() throws {
        let fixture = try makeFixture(named: "StaleRetirement")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stale = fixture.journals.appendingPathComponent(
            "00000000-0000-0000-0000-000000000001-00000000-0000-0000-0000-000000000002.retired",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: stale,
            withIntermediateDirectories: true
        )
        try Data("incomplete cleanup".utf8).write(
            to: stale.appendingPathComponent("fragment")
        )

        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.discoveredOperations, 0)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testRecoveryRefusesSymlinkedPlanFile() throws {
        let fixture = try makeFixture(named: "SymlinkedPlan")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let plan = writer.token.directory.appendingPathComponent("plan.json")
        let externalPlan = fixture.root.appendingPathComponent("external-plan.json")
        try FileManager.default.moveItem(at: plan, to: externalPlan)
        try FileManager.default.createSymbolicLink(
            at: plan,
            withDestinationURL: externalPlan
        )

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 1)
        XCTAssertEqual(report.unresolvedFiles, 1)
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalPlan.path))

        let kept = FileOperationJournal
            .keepFilesAsTheyAreAndForgetPendingOperations(
                directory: fixture.journals
            )
        XCTAssertEqual(kept.unresolvedOperations, 0)
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: externalPlan.path),
            "forgetting Louppe's record must not follow or remove its symlink target"
        )
    }

    func testKeepQuarantinesCanonicalCorruptRecordWithoutDeletingContents() throws {
        let fixture = try makeFixture(named: "KeepCorruptRecord")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.createDirectory(
            at: fixture.journals,
            withIntermediateDirectories: true
        )
        let operationID = UUID().uuidString.lowercased()
        let operation = fixture.journals.appendingPathComponent(
            "\(operationID).operation",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: operation,
            withIntermediateDirectories: false
        )
        let unexpectedMedia = operation.appendingPathComponent("PHOTO.NEF")
        let contents = Data("must remain untouched".utf8)
        try contents.write(to: unexpectedMedia)

        XCTAssertTrue(FileOperationJournal.hasPendingOperations(
            directory: fixture.journals
        ))
        let kept = FileOperationJournal
            .keepFilesAsTheyAreAndForgetPendingOperations(
                directory: fixture.journals
            )

        XCTAssertEqual(kept.discoveredOperations, 1)
        XCTAssertEqual(kept.restoredOperations, 1)
        XCTAssertEqual(kept.unresolvedOperations, 0)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(
            directory: fixture.journals
        ))
        let forgotten = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(
                at: fixture.journals,
                includingPropertiesForKeys: nil
            ).first(where: { $0.pathExtension == "forgotten" })
        )
        XCTAssertEqual(
            try Data(contentsOf: forgotten.appendingPathComponent("PHOTO.NEF")),
            contents,
            "Keep must rename the record out of the active set without deleting any entry"
        )
    }

    func testNoncanonicalOperationNameIsNeverAdoptedOrDeleted() throws {
        let fixture = try makeFixture(named: "NoncanonicalOperation")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stray = fixture.journals.appendingPathComponent(
            "photos.operation",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: stray,
            withIntermediateDirectories: true
        )
        let payload = stray.appendingPathComponent("PHOTO.JPG")
        let contents = Data("not Louppe metadata".utf8)
        try contents.write(to: payload)

        XCTAssertFalse(FileOperationJournal.hasPendingOperations(
            directory: fixture.journals
        ))
        let kept = FileOperationJournal
            .keepFilesAsTheyAreAndForgetPendingOperations(
                directory: fixture.journals
            )
        XCTAssertEqual(kept.discoveredOperations, 0)
        XCTAssertEqual(try Data(contentsOf: payload), contents)
    }

    func testOperationLockRefusesLeafSymlink() throws {
        let fixture = try makeFixture(named: "SymlinkedLock")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.createDirectory(
            at: fixture.journals,
            withIntermediateDirectories: true
        )
        let lockTarget = fixture.root.appendingPathComponent("lock-target")
        let targetContents = Data("must not become a lock".utf8)
        try targetContents.write(to: lockTarget)
        try FileManager.default.createSymbolicLink(
            at: fixture.journals.appendingPathComponent(".operation.lock"),
            withDestinationURL: lockTarget
        )

        XCTAssertThrowsError(
            try FileOperationJournal.start(
                kind: .exportCopy,
                seeds: [
                    .init(
                        itemID: "SOURCE.JPG",
                        source: fixture.source,
                        destination: fixture.destination
                    ),
                ],
                directory: fixture.journals
            )
        )
        XCTAssertEqual(try Data(contentsOf: lockTarget), targetContents)
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testFinalizeRetainsActiveJournalWhenCommitMarkerCannotBeWritten() throws {
        let root = try temporaryFolder("JournalFinalizeTests")

        let source = root.appendingPathComponent("SOURCE.JPG")
        let destination = root.appendingPathComponent("COPY.JPG")
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        try Data("source".utf8).write(to: source)

        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: source,
                    destination: destination
                ),
            ],
            directory: journals
        )

        // A directory at the marker path deterministically makes the atomic
        // marker write fail without altering any photographed file.
        let commitMarker = writer.token.directory.appendingPathComponent(
            "committed",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: commitMarker,
            withIntermediateDirectories: false
        )

        XCTAssertFalse(
            FileOperationJournal.finalize(
                writer,
                operationIsConsistent: true
            ),
            "finalization must report that durable commit did not complete"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: writer.token.directory.path),
            "a failed commit marker must not erase the active journal"
        )
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(directory: journals),
            "the retained operation must remain visible to recovery"
        )

        // Once the injected obstruction is gone, normal recovery can safely
        // reconcile this no-mutation operation and retire its journal.
        try FileManager.default.removeItem(at: commitMarker)
        let report = FileOperationJournal.recoverPendingOperations(
            directory: journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(directory: journals)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testCheckpointRefusesReplacementThatRacesAfterWorkerValidation() throws {
        let fixture = try makeFixture(named: "CheckpointReplacement")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try Data("owned copy".utf8).write(to: temporary)
        let ownedIdentity = try FileOperationJournal.captureIdentity(
            at: temporary
        )

        try FileManager.default.removeItem(at: temporary)
        let replacement = Data("unrelated replacement".utf8)
        try replacement.write(to: temporary)

        XCTAssertThrowsError(
            try writer.mark(
                .staged,
                fileAt: 0,
                identityAt: temporary,
                expectedIdentity: ownedIdentity
            )
        )
        XCTAssertTrue(
            FileOperationJournal.finalize(
                writer,
                operationIsConsistent: false
            )
        )

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: temporary), replacement)
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testMutatingJournalRejectsSingleSourceWithAnotherHardLink() throws {
        let fixture = try makeFixture(named: "ExternalHardLink")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let alias = fixture.root.appendingPathComponent("ALIAS.JPG")
        try FileManager.default.linkItem(at: fixture.source, to: alias)

        XCTAssertThrowsError(
            try FileOperationJournal.start(
                kind: .moveToTrash,
                seeds: [
                    .init(
                        itemID: "SOURCE.JPG",
                        source: fixture.source,
                        destination: nil,
                        expectedIdentity:
                            FileOperationJournal.captureIdentity(
                                at: fixture.source
                            )
                    ),
                ],
                directory: fixture.journals
            )
        )
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: alias), Data("source".utf8))
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testVersionThreePlanRoundTripsExactComposedAndDecomposedPathsAndRecoversMoves() throws {
        let fixture = try makeFixture(named: "ExactUnicodeMove")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.removeItem(at: fixture.source)
        let firstFolder = fixture.root.appendingPathComponent(
            "First",
            isDirectory: true
        )
        let secondFolder = fixture.root.appendingPathComponent(
            "Second",
            isDirectory: true
        )
        let destinationFolder = fixture.root.appendingPathComponent(
            "Destination",
            isDirectory: true
        )
        for folder in [firstFolder, secondFolder, destinationFolder] {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true
            )
        }

        let composedName = Array("café.jpg".utf8)
        let decomposedName = Array("cafe\u{301}.jpg".utf8)
        let firstSource = try rawChildURL(
            in: firstFolder,
            nameBytes: composedName
        )
        let secondSource = try rawChildURL(
            in: secondFolder,
            nameBytes: decomposedName
        )
        let firstDestination = try rawChildURL(
            in: destinationFolder,
            nameBytes: composedName
        )
        let secondDestination = try rawChildURL(
            in: destinationFolder,
            nameBytes: decomposedName
        )
        try Data("composed".utf8).write(to: firstSource)
        try Data("decomposed".utf8).write(to: secondSource)

        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: [
                .init(
                    itemID: "composed",
                    source: firstSource,
                    destination: firstDestination
                ),
                .init(
                    itemID: "decomposed",
                    source: secondSource,
                    destination: secondDestination
                ),
            ],
            directory: fixture.journals
        )
        XCTAssertEqual(writer.plan.version, 3)
        let decoded = try decodePlan(
            at: writer.token.directory.appendingPathComponent("plan.json")
        )
        XCTAssertEqual(decoded.version, 3)
        XCTAssertEqual(
            decoded.files[0].sourcePathBytes,
            FileOperationJournal.exactPathBytes(for: firstSource)
        )
        XCTAssertEqual(
            decoded.files[1].sourcePathBytes,
            FileOperationJournal.exactPathBytes(for: secondSource)
        )
        XCTAssertNotEqual(
            decoded.files[0].sourcePathBytes,
            decoded.files[1].sourcePathBytes
        )
        XCTAssertEqual(
            decoded.files[0].destinationPathBytes,
            FileOperationJournal.exactPathBytes(for: firstDestination)
        )
        XCTAssertEqual(
            decoded.files[1].destinationPathBytes,
            FileOperationJournal.exactPathBytes(for: secondDestination)
        )

        for (index, source) in [firstSource, secondSource].enumerated() {
            try writer.mark(.started, fileAt: index)
            let temporary = try XCTUnwrap(writer.temporaryURL(at: index))
            try DurableFileIO.atomicExclusiveRename(
                from: source,
                to: temporary
            )
            let temporaryIdentity = try FileOperationJournal.captureIdentity(
                at: temporary
            )
            try writer.mark(
                .staged,
                fileAt: index,
                identityAt: temporary,
                expectedIdentity: temporaryIdentity
            )
        }
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.restoredFiles, 2)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(try Data(contentsOf: firstSource), Data("composed".utf8))
        XCTAssertEqual(
            try Data(contentsOf: secondSource),
            Data("decomposed".utf8)
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testStartedTrashRecoveryAcceptsCurrentLocationWithoutRestoring() throws {
        let fixture = try makeFixture(named: "StartedTrashCurrentLocation")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let unreportedTrashLocation = fixture.root.appendingPathComponent(
            "UNREPORTED-TRASH-LOCATION.JPG"
        )
        let originalContents = try Data(contentsOf: fixture.source)
        let writer = try FileOperationJournal.start(
            kind: .moveToTrash,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: nil
                ),
            ],
            directory: fixture.journals
        )

        // This is the production failure window behind the reported banner:
        // Trash moved the file after `.started`, but no destination checkpoint
        // became durable. Recovery must accept that intentional Clean Up result
        // without searching for or restoring the file.
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.moveItem(
            at: fixture.source,
            to: unreportedTrashLocation
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.restoredFiles, 0)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.source.path))
        XCTAssertEqual(
            try Data(contentsOf: unreportedTrashLocation),
            originalContents
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testInterruptedPairedTrashStaysForExplicitKeepDecision() throws {
        let fixture = try makeFixture(named: "InterruptedPairedTrash")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let jpeg = fixture.root.appendingPathComponent("PAIR.JPG")
        let raw = fixture.root.appendingPathComponent("SOURCE.RAW")
        let simulatedTrash = fixture.root.appendingPathComponent("TRASH.RAW")
        try FileManager.default.moveItem(at: fixture.source, to: jpeg)
        try Data("raw".utf8).write(to: raw)
        let writer = try FileOperationJournal.start(
            kind: .moveToTrash,
            seeds: [
                .init(itemID: "pair", source: raw, destination: nil),
                .init(itemID: "pair", source: jpeg, destination: nil),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(
            from: raw,
            to: simulatedTrash
        )
        let trashedIdentity = try FileOperationJournal.captureIdentity(
            at: simulatedTrash
        )
        try writer.mark(
            .completed,
            fileAt: 0,
            resolvedDestination: simulatedTrash,
            identityAt: simulatedTrash,
            expectedIdentity: trashedIdentity
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 1)
        XCTAssertEqual(report.unresolvedFiles, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertEqual(try Data(contentsOf: simulatedTrash), Data("raw".utf8))
        XCTAssertEqual(try Data(contentsOf: jpeg), Data("source".utf8))
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )

        let kept = FileOperationJournal
            .keepFilesAsTheyAreAndForgetPendingOperations(
                directory: fixture.journals
            )
        XCTAssertEqual(kept.unresolvedOperations, 0)
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
        XCTAssertEqual(try Data(contentsOf: simulatedTrash), Data("raw".utf8))
        XCTAssertEqual(try Data(contentsOf: jpeg), Data("source".utf8))
    }

    func testCompletedMoveRecoveryKeepsDestination() throws {
        let fixture = try makeFixture(named: "CompletedMoveForward")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(
            from: fixture.source,
            to: fixture.destination
        )
        let destinationIdentity = try FileOperationJournal.captureIdentity(
            at: fixture.destination
        )
        try writer.mark(
            .completed,
            fileAt: 0,
            identityAt: fixture.destination,
            expectedIdentity: destinationIdentity
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedMoves, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.source.path))
        XCTAssertEqual(
            try Data(contentsOf: fixture.destination),
            Data("source".utf8)
        )
    }

    func testCompletedPairedMoveRecoveryKeepsBothDestinations() throws {
        let fixture = try makeFixture(named: "CompletedPairedMoveForward")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rawSource = fixture.root.appendingPathComponent("SOURCE.RAW")
        let rawDestination = fixture.root.appendingPathComponent("COPY.RAW")
        try Data("raw".utf8).write(to: rawSource)
        let sources = [fixture.source, rawSource]
        let destinations = [fixture.destination, rawDestination]
        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: zip(sources, destinations).map { source, destination in
                .init(
                    itemID: "pair",
                    source: source,
                    destination: destination
                )
            },
            directory: fixture.journals
        )

        for index in sources.indices {
            try writer.mark(.started, fileAt: index)
            try DurableFileIO.atomicExclusiveRename(
                from: sources[index],
                to: destinations[index]
            )
            let destinationIdentity = try FileOperationJournal.captureIdentity(
                at: destinations[index]
            )
            try writer.mark(
                .completed,
                fileAt: index,
                identityAt: destinations[index],
                expectedIdentity: destinationIdentity
            )
        }
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedMoves, 2)
        XCTAssertEqual(report.restoredFiles, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rawSource.path))
        XCTAssertEqual(
            try Data(contentsOf: fixture.destination),
            Data("source".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: rawDestination),
            Data("raw".utf8)
        )
    }

    func testPartiallyCompletedPairedMoveRecoveryRestoresThePair() throws {
        let fixture = try makeFixture(named: "PartialPairedMoveRollback")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rawSource = fixture.root.appendingPathComponent("SOURCE.RAW")
        let rawDestination = fixture.root.appendingPathComponent("COPY.RAW")
        try Data("raw".utf8).write(to: rawSource)
        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: [
                .init(
                    itemID: "pair",
                    source: fixture.source,
                    destination: fixture.destination
                ),
                .init(
                    itemID: "pair",
                    source: rawSource,
                    destination: rawDestination
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(
            from: fixture.source,
            to: fixture.destination
        )
        let destinationIdentity = try FileOperationJournal.captureIdentity(
            at: fixture.destination
        )
        try writer.mark(
            .completed,
            fileAt: 0,
            identityAt: fixture.destination,
            expectedIdentity: destinationIdentity
        )
        try writer.mark(.started, fileAt: 1)
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedMoves, 0)
        XCTAssertEqual(report.restoredFiles, 1)
        XCTAssertEqual(
            try Data(contentsOf: fixture.source),
            Data("source".utf8)
        )
        XCTAssertEqual(try Data(contentsOf: rawSource), Data("raw".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.destination.path)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: rawDestination.path))
    }

    func testTrashUndoRecoverySyncsOnlyTheRestoredPhotoDirectory() throws {
        let fixture = try makeFixture(named: "ProtectedTrashUndo")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.removeItem(at: fixture.source)
        let sourceFolder = fixture.root.appendingPathComponent(
            "Source",
            isDirectory: true
        )
        let protectedTrashFolder = fixture.root.appendingPathComponent(
            "ProtectedTrash",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: sourceFolder,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: protectedTrashFolder,
            withIntermediateDirectories: true
        )
        let source = sourceFolder.appendingPathComponent("SOURCE.JPG")
        let trash = protectedTrashFolder.appendingPathComponent("SOURCE.JPG")
        let originalContents = Data("trashed original".utf8)
        try originalContents.write(to: trash)
        let writer = try FileOperationJournal.start(
            kind: .restoreFromTrash,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: source,
                    destination: trash,
                    identityURL: trash
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        // Rename needs write + search permission, but opening this directory
        // read-only for fsync does not. This models protected macOS Trash
        // directories and proves recovery syncs only the restored destination.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o300],
            ofItemAtPath: protectedTrashFolder.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: protectedTrashFolder.path
            )
        }
        XCTAssertThrowsError(
            try DurableFileIO.syncDirectory(
                protectedTrashFolder,
                fullSync: true
            ),
            "the fixture must reject the protected Trash-directory sync"
        )

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.restoredFiles, 1)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(try Data(contentsOf: source), originalContents)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.path))
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testResolvedTrashDestinationRoundTripsExactBytesAndRecoveryLeavesItThere() throws {
        let fixture = try makeFixture(named: "ExactTrashDestination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try FileManager.default.removeItem(at: fixture.source)
        let sourceFolder = fixture.root.appendingPathComponent(
            "Source",
            isDirectory: true
        )
        let trashFolder = fixture.root.appendingPathComponent(
            "Trash",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: sourceFolder,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: trashFolder,
            withIntermediateDirectories: true
        )
        let source = try rawChildURL(
            in: sourceFolder,
            nameBytes: Array("café.jpg".utf8)
        )
        let trash = try rawChildURL(
            in: trashFolder,
            nameBytes: Array("cafe\u{301}.jpg".utf8)
        )
        try Data("irreplaceable".utf8).write(to: source)
        let writer = try FileOperationJournal.start(
            kind: .moveToTrash,
            seeds: [
                .init(
                    itemID: "photo",
                    source: source,
                    destination: nil
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(from: source, to: trash)
        let trashIdentity = try FileOperationJournal.captureIdentity(at: trash)
        try writer.mark(
            .completed,
            fileAt: 0,
            resolvedDestination: trash,
            identityAt: trash,
            expectedIdentity: trashIdentity
        )

        let state = try decodeState(
            at: writer.token.directory
                .appendingPathComponent("steps", isDirectory: true)
                .appendingPathComponent("00000000.json")
        )
        XCTAssertEqual(
            state.resolvedDestinationPathBytes,
            FileOperationJournal.exactPathBytes(for: trash)
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.restoredFiles, 0)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(
            try Data(contentsOf: trash),
            Data("irreplaceable".utf8)
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testVersionTwoPlanWithoutRawPathFieldsRemainsReadable() throws {
        let fixture = try makeFixture(named: "LegacyVersionTwo")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try FileOperationJournal.start(
            kind: .exportCopy,
            seeds: [
                .init(
                    itemID: "SOURCE.JPG",
                    source: fixture.source,
                    destination: fixture.destination
                ),
            ],
            directory: fixture.journals
        )
        let legacyFiles = writer.plan.files.map {
            FileOperationJournal.PlannedFile(
                itemID: $0.itemID,
                sourcePath: $0.sourcePath,
                destinationPath: $0.destinationPath,
                temporaryPath: $0.temporaryPath,
                identity: $0.identity
            )
        }
        let legacyPlan = FileOperationJournal.Plan(
            version: 2,
            operationID: writer.plan.operationID,
            kind: writer.plan.kind,
            createdAt: writer.plan.createdAt,
            files: legacyFiles
        )
        try encodePlan(legacyPlan).write(
            to: writer.token.directory.appendingPathComponent("plan.json"),
            options: .atomic
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.source.path))
    }

    func testVersionThreeInvalidUTF8AndRelativeRawPathsFailClosed() throws {
        for (name, invalidBytes) in [
            ("InvalidUTF8", Data([0x2f, 0x74, 0x6d, 0x70, 0x2f, 0xff])),
            ("Relative", Data("relative/source.jpg".utf8)),
        ] {
            let fixture = try makeFixture(named: name)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let writer = try FileOperationJournal.start(
                kind: .exportCopy,
                seeds: [
                    .init(
                        itemID: "SOURCE.JPG",
                        source: fixture.source,
                        destination: fixture.destination
                    ),
                ],
                directory: fixture.journals
            )
            let original = writer.plan.files[0]
            let invalid = FileOperationJournal.PlannedFile(
                itemID: original.itemID,
                sourcePath: original.sourcePath,
                destinationPath: original.destinationPath,
                temporaryPath: original.temporaryPath,
                identity: original.identity,
                sourcePathBytes: invalidBytes,
                destinationPathBytes: original.destinationPathBytes,
                temporaryPathBytes: original.temporaryPathBytes
            )
            let invalidPlan = FileOperationJournal.Plan(
                version: 3,
                operationID: writer.plan.operationID,
                kind: writer.plan.kind,
                createdAt: writer.plan.createdAt,
                files: [invalid]
            )
            try encodePlan(invalidPlan).write(
                to: writer.token.directory.appendingPathComponent("plan.json"),
                options: .atomic
            )
            XCTAssertTrue(FileOperationJournal.finalize(
                writer,
                operationIsConsistent: false
            ))

            let report = FileOperationJournal.recoverPendingOperations(
                directory: fixture.journals
            )
            XCTAssertEqual(report.unresolvedOperations, 1)
            XCTAssertTrue(report.hasUnresolvedFiles)
            XCTAssertEqual(
                try Data(contentsOf: fixture.source),
                Data("source".utf8)
            )
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: fixture.destination.path
                )
            )
            XCTAssertTrue(
                FileOperationJournal.hasPendingOperations(
                    directory: fixture.journals
                )
            )
        }
    }

    func testInterruptedCopyBlocksNewWorkUntilRecoveryKeepsIt() throws {
        let fixture = try makeFixture(named: "InterruptedCopy")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try completedTransfer(.exportCopy, fixture)

        XCTAssertTrue(FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            .operationLockUnavailable, "a running operation keeps its lock")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.destination.path))

        leaveInterrupted(writer)
        XCTAssertThrowsError(try start(.exportCopy, from: fixture.source,
                                       to: fixture.root.appendingPathComponent("SECOND.JPG"), fixture)) {
            guard case FileOperationJournal.JournalError.recoveryRequired = $0 else {
                return XCTFail("expected recoveryRequired, got \($0)")
            }
        }
        let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.preservedCopies, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("source".utf8))
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertEqual(FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            .discoveredOperations, 0, "a second recovery has nothing to do")
    }

    func testUnreadableJournalFolderNeedsAttention() throws {
        let fixture = try makeFixture(named: "UnreadableJournals")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("not a directory".utf8).write(to: fixture.journals)
        XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertTrue(FileOperationJournal.recoverPendingOperations(directory: fixture.journals).hasUnresolvedFiles)
    }

    func testCompletedCopyRecoveryIgnoresAChangedOriginal() throws {
        for replacesFile in [true, false] {
            let fixture = try makeFixture(named: "CopyChangedOriginal")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let writer = try completedTransfer(.exportCopy, fixture)
            // As many bytes as before, so size alone can't tell them apart.
            let changed = Data("change".utf8)
            if replacesFile {
                try FileManager.default.removeItem(at: fixture.source)
                try changed.write(to: fixture.source)
            } else {
                let handle = try FileHandle(forWritingTo: fixture.source)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: changed)
                try handle.close()
            }
            leaveInterrupted(writer)

            let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(report.unresolvedFiles, 0)
            XCTAssertEqual(report.preservedCopies, 1)
            XCTAssertEqual(try Data(contentsOf: fixture.source), changed)
            XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("source".utf8))
            XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        }
    }

    func testRecoveryLeavesAReplacedCopyAlone() throws {
        let fixture = try makeFixture(named: "ReplacedCopy")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try completedTransfer(.exportCopy, fixture)
        let replacement = fixture.root.appendingPathComponent("REPLACEMENT.JPG")
        try Data("replacement".utf8).write(to: replacement)
        try FileManager.default.removeItem(at: fixture.destination)
        try FileManager.default.moveItem(at: replacement, to: fixture.destination)
        leaveInterrupted(writer)

        XCTAssertEqual(FileOperationJournal.recoverPendingOperations(directory: fixture.journals).unresolvedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("replacement".utf8))
        XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
    }

    /// Louppe died before its last rename, or after it had taken its file back, and
    /// another app has the final name.
    func testRecoveryGivesWayToAnotherAppsFile() throws {
        for kind in [FileOperationJournal.Kind.exportCopy, .exportMove] {
            for state in ["staged", "takenBack", "rolledBack", "originalChanged"] {
                let fixture = try makeFixture(named: "NameTaken")
                defer { try? FileManager.default.removeItem(at: fixture.root) }
                let writer = try start(kind, from: fixture.source, to: fixture.destination, fixture)
                let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
                try writer.mark(.started, fileAt: 0)
                if kind == .exportCopy {
                    try FileManager.default.copyItem(at: fixture.source, to: temporary)
                } else {
                    try FileManager.default.moveItem(at: fixture.source, to: temporary)
                }
                try writer.mark(.staged, fileAt: 0, identityAt: temporary)
                if state == "takenBack" || state == "rolledBack" {
                    if kind == .exportCopy { try FileManager.default.removeItem(at: fixture.source) }
                    try FileManager.default.moveItem(at: temporary, to: fixture.source)
                }
                if state == "rolledBack" { try writer.mark(.rolledBack, fileAt: 0) }
                if state == "originalChanged" { try Data("change".utf8).write(to: fixture.source) }
                try Data("another app".utf8).write(to: fixture.destination)
                leaveInterrupted(writer)

                let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
                // The only copy of the old original stays, and so does the journal.
                let keeps = state == "originalChanged"
                XCTAssertEqual(report.unresolvedFiles, keeps ? 1 : 0, "\(kind), \(state): \(report.details)")
                XCTAssertEqual(FileManager.default.fileExists(atPath: temporary.path), keeps, "\(kind), \(state)")
                XCTAssertEqual(try Data(contentsOf: fixture.source), Data((keeps ? "change" : "source").utf8))
                XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("another app".utf8))
                XCTAssertEqual(FileOperationJournal.hasPendingOperations(directory: fixture.journals), keeps)
            }
        }
    }

    func testRecoveryRestoresAMoveWhoseFinalCheckpointIsMissing() throws {
        for changesInode in [false, true] {
            let fixture = try makeFixture(named: "MoveWithoutCheckpoint")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let writer = try start(.exportMove, from: fixture.source, to: fixture.destination, fixture)
            let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
            try writer.mark(.started, fileAt: 0)
            if changesInode {
                // A move between volumes is a copy with a new inode.
                try FileManager.default.copyItem(at: fixture.source, to: temporary)
                XCTAssertNotEqual(try FileOperationJournal.captureIdentity(at: temporary).fileNumber,
                                  try FileOperationJournal.captureIdentity(at: fixture.source).fileNumber)
                try writer.mark(.staged, fileAt: 0, identityAt: temporary)
                try FileManager.default.removeItem(at: fixture.source)
            } else {
                try FileManager.default.moveItem(at: fixture.source, to: temporary)
                try writer.mark(.staged, fileAt: 0, identityAt: temporary)
            }
            try FileManager.default.moveItem(at: temporary, to: fixture.destination)
            leaveInterrupted(writer)

            XCTAssertEqual(FileOperationJournal.recoverPendingOperations(directory: fixture.journals).restoredFiles, 1)
            XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
            XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        }
    }

    func testRecoveryNeverTouchesAMovedOriginalWhoseOldPathWasReused() throws {
        let fixture = try makeFixture(named: "MoveReusedPath")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try completedTransfer(.exportMove, fixture)
        try Data("replacement".utf8).write(to: fixture.source)
        leaveInterrupted(writer)

        XCTAssertEqual(FileOperationJournal.recoverPendingOperations(directory: fixture.journals).unresolvedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("source".utf8))
        XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
    }

    func testRecoveryLeavesTrashAndAReusedOriginalPathAlone() throws {
        let fixture = try makeFixture(named: "TrashReusedPath")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let trash = fixture.root.appendingPathComponent("TRASHED.JPG")
        let writer = try start(.moveToTrash, from: fixture.source, to: nil, fixture)
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.moveItem(at: fixture.source, to: trash)
        try writer.mark(.completed, fileAt: 0, resolvedDestination: trash, identityAt: trash)
        try Data("replacement".utf8).write(to: fixture.source)
        leaveInterrupted(writer)

        let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(report.restoredFiles, 0)
        XCTAssertEqual(report.unresolvedFiles, 0)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: trash), Data("source".utf8))
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
    }

    /// The rollback itself succeeded. The process died before or after the
    /// `.rolledBack` checkpoint, and neither may leave a false problem.
    func testRecoveryAcceptsAFinishedRollback() throws {
        for kind in [FileOperationJournal.Kind.exportMove, .moveToTrash] {
            for hasCheckpoint in [true, false] {
                let fixture = try makeFixture(named: "FinishedRollback")
                defer { try? FileManager.default.removeItem(at: fixture.root) }
                let trash = fixture.root.appendingPathComponent("TRASHED.JPG")
                let writer = try start(kind, from: fixture.source,
                                       to: kind == .exportMove ? fixture.destination : nil, fixture)
                let moved = try kind == .exportMove ? XCTUnwrap(writer.temporaryURL(at: 0)) : trash
                try writer.mark(.started, fileAt: 0)
                try FileManager.default.moveItem(at: fixture.source, to: moved)
                if kind == .exportMove {
                    try writer.mark(.staged, fileAt: 0, identityAt: moved)
                } else {
                    try writer.mark(.completed, fileAt: 0, resolvedDestination: moved, identityAt: moved)
                }
                try FileManager.default.moveItem(at: moved, to: fixture.source)
                if hasCheckpoint { try writer.mark(.rolledBack, fileAt: 0) }
                leaveInterrupted(writer)

                let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
                XCTAssertEqual(report.restoredOperations, 1, "\(kind), checkpoint \(hasCheckpoint)")
                XCTAssertEqual(report.unresolvedFiles, 0, "\(kind), checkpoint \(hasCheckpoint)")
                XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
                XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
                XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
            }
        }
    }

    func testRecoveryAcceptsAFinishedTrashUndoWithoutItsCheckpoint() throws {
        let fixture = try makeFixture(named: "FinishedTrashUndo")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let trash = fixture.root.appendingPathComponent("TRASHED.JPG")
        try FileManager.default.moveItem(at: fixture.source, to: trash)
        let writer = try FileOperationJournal.start(
            kind: .restoreFromTrash,
            seeds: [.init(itemID: "SOURCE.JPG", source: fixture.source, destination: trash, identityURL: trash)],
            directory: fixture.journals)
        try writer.mark(.started, fileAt: 0)
        try FileManager.default.moveItem(at: trash, to: fixture.source)
        leaveInterrupted(writer)

        let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.path))
    }

    func testOnlyAnExactCommitMarkerRetiresAJournal() throws {
        for isTampered in [false, true] {
            let fixture = try makeFixture(named: "CommitMarker")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let writer = try completedTransfer(.exportCopy, fixture)
            try writer.markCommitted()
            if isTampered {
                try Data("tampered".utf8).write(to: writer.token.directory.appendingPathComponent("committed"),
                                                options: .atomic)
            }
            leaveInterrupted(writer)

            let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(report.committedOperations, isTampered ? 0 : 1)
            XCTAssertEqual(report.hasUnresolvedFiles, isTampered)
            XCTAssertEqual(FileOperationJournal.hasPendingOperations(directory: fixture.journals), isTampered)
            XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
            XCTAssertEqual(try Data(contentsOf: fixture.destination), Data("source".utf8))
        }
    }

    /// The first journal format had fewer identity keys and a plain-text marker.
    func testCommittedVersionOneJournalsAreRetired() throws {
        let fixture = try makeFixture(named: "VersionOneCommit")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // That version standardized its paths, so /private/tmp aliases must go.
        let root = fixture.root.resolvingSymlinksInPath().standardizedFileURL
        let source = root.appendingPathComponent("SOURCE.JPG")
        let destination = root.appendingPathComponent("COPY.JPG")
        let writer = try completedTransfer(.exportCopy, (root, source, destination, fixture.journals))
        let encoded = try encodePlan(.init(version: 1, operationID: writer.plan.operationID, kind: writer.plan.kind,
                                           createdAt: writer.plan.createdAt, files: writer.plan.files))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var files = try XCTUnwrap(object["files"] as? [[String: Any]])
        var identity = try XCTUnwrap(files[0]["identity"] as? [String: Any])
        for key in ["logicalSize", "modificationTime", "statusChangeTime", "birthTime"] { identity[key] = nil }
        files[0]["identity"] = identity
        object["files"] = files
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
            .write(to: writer.token.directory.appendingPathComponent("plan.json"), options: .atomic)
        let marker = Data("committed\n".utf8)
        try marker.write(to: writer.token.directory.appendingPathComponent("committed"), options: .atomic)
        leaveInterrupted(writer)

        var report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.committedOperations, 1)
        XCTAssertFalse(report.hasUnresolvedFiles)
        XCTAssertEqual(try Data(contentsOf: source), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: destination), Data("source".utf8))
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))

        // An operation that had no files left the same record.
        let id = UUID().uuidString.lowercased()
        let empty = fixture.journals.appendingPathComponent("\(id).operation", isDirectory: true)
        try FileManager.default.createDirectory(at: empty.appendingPathComponent("steps", isDirectory: true),
                                                withIntermediateDirectories: true)
        try encodePlan(.init(version: 1, operationID: id, kind: .exportCopy,
                             createdAt: Date(timeIntervalSince1970: 1), files: []))
            .write(to: empty.appendingPathComponent("plan.json"), options: .atomic)
        try marker.write(to: empty.appendingPathComponent("committed"), options: .atomic)
        report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.committedOperations, 1)
        XCTAssertFalse(report.hasUnresolvedFiles)
    }

    func testJournalRejectsOwnedPathsThatReachAnOriginal() throws {
        let fixture = try makeFixture(named: "OwnedPathCollision")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let hardLink = fixture.root.appendingPathComponent("HARD-LINK.JPG")
        try FileManager.default.linkItem(at: fixture.source, to: hardLink)
        let alias = fixture.root.appendingPathComponent("ALIAS", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.root)
        let second = fixture.root.appendingPathComponent("SECOND.JPG")
        try Data("second".utf8).write(to: second)
        let plans: [(String, [FileOperationJournal.Seed])] = [
            ("a hard link to the source", [.init(itemID: "a", source: fixture.source, destination: hardLink)]),
            ("the source through a symbolic link", [.init(itemID: "a", source: fixture.source,
                destination: alias.appendingPathComponent("SOURCE.JPG"))]),
            ("another file's source", [
                .init(itemID: "a", source: fixture.source, destination: fixture.destination),
                .init(itemID: "b", source: second, destination: fixture.source),
            ]),
            ("its own source", [.init(itemID: "a", source: fixture.source, destination: fixture.source)]),
            ("journal storage", [.init(itemID: "a", source: fixture.source,
                destination: fixture.journals.appendingPathComponent("OWNED.JPG"))]),
        ]
        for (path, seeds) in plans {
            XCTAssertThrowsError(try FileOperationJournal.start(kind: .exportCopy, seeds: seeds,
                                                                directory: fixture.journals), path) {
                guard case FileOperationJournal.JournalError.unsafePlan = $0 else {
                    return XCTFail("\(path): expected unsafePlan, got \($0)")
                }
            }
        }
    }

    func testHardLinkedOriginalsCanBeCopiedButNeverMoved() throws {
        let fixture = try makeFixture(named: "HardLinkedPair")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let fm = FileManager.default
        let partner = fixture.root.appendingPathComponent("PARTNER.JPG")
        try fm.linkItem(at: fixture.source, to: partner)
        func exist(_ urls: URL...) -> Bool { urls.allSatisfy { fm.fileExists(atPath: $0.path) } }

        leaveInterrupted(try FileOperationJournal.start(kind: .exportCopy, seeds: [
            .init(itemID: "a", source: fixture.source, destination: fixture.destination),
            .init(itemID: "b", source: partner, destination: fixture.root.appendingPathComponent("PARTNER-COPY.JPG")),
        ], directory: fixture.journals))
        let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        XCTAssertEqual(report.restoredOperations, 1)
        XCTAssertFalse(report.hasUnresolvedFiles)
        XCTAssertTrue(exist(fixture.source, partner))

        func pair(_ primary: URL, _ paired: URL) -> PhotoItem {
            PhotoItem(id: primary.lastPathComponent, primaryURL: primary, pairedURL: paired, captureDate: nil,
                      cameraModel: nil, lensModel: nil, fileSize: 1, pairedFileSize: 1)
        }
        let linked = pair(fixture.source, partner)
        let copies = fixture.root.appendingPathComponent("Copies", isDirectory: true)
        let moves = fixture.root.appendingPathComponent("Moves", isDirectory: true)
        for folder in [copies, moves] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }

        let copied = ExportWorker.copy([linked], to: copies, journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(copied.copiedFiles, 2)
        XCTAssertEqual(copied.failedPhotos, 0)
        XCTAssertFalse(copied.journalFailure)
        XCTAssertTrue(exist(copies.appendingPathComponent("SOURCE.JPG"), copies.appendingPathComponent("PARTNER.JPG")))

        let moved = ExportWorker.move([linked], to: moves, journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(moved.movedFiles, 0)
        XCTAssertEqual(moved.failedPhotos, 1)
        XCTAssertTrue(moved.journalFailure)
        XCTAssertFalse(moved.requiresRecovery)
        XCTAssertTrue(exist(fixture.source, partner))

        let trashed = CleanUpWorker.moveToTrash([CleanUpPhotoSnapshot(index: 0, item: linked)],
                                                journalDirectory: fixture.journals) { _, _ in }
        XCTAssertTrue(trashed.succeeded.isEmpty)
        XCTAssertEqual(trashed.failedPhotos, 1)
        XCTAssertTrue(trashed.journalFailure)
        XCTAssertFalse(trashed.requiresRecovery)
        XCTAssertTrue(exist(fixture.source, partner))

        let originals = ["RESTORE-A.JPG", "RESTORE-B.JPG"].map(fixture.root.appendingPathComponent)
        let inTrash = ["TRASH-A.JPG", "TRASH-B.JPG"].map(fixture.root.appendingPathComponent)
        try Data("trashed".utf8).write(to: inTrash[0])
        try fm.linkItem(at: inTrash[0], to: inTrash[1])
        let restored = CleanUpWorker.restore([TrashedPhotoSnapshot(
            index: 0, item: pair(originals[0], originals[1]),
            files: zip(originals, inTrash).map { TrashedFile(original: $0, trash: $1) }
        )], journalDirectory: fixture.journals) { _, _ in }
        XCTAssertTrue(restored.restored.isEmpty)
        XCTAssertEqual(restored.lostPhotos, 1)
        XCTAssertTrue(restored.journalFailure)
        XCTAssertFalse(restored.requiresRecovery)
        XCTAssertTrue(exist(inTrash[0], inTrash[1]))
        XCTAssertFalse(exist(originals[0]) || exist(originals[1]))
    }

    func testPlanThatOwnsItsOriginalNeverRemovesIt() throws {
        let fixture = try makeFixture(named: "PlanOwnsOriginal")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let writer = try start(.exportCopy, from: fixture.source, to: fixture.destination, fixture)
        try writer.mark(.completed, fileAt: 0, identityAt: fixture.source)
        let file = writer.plan.files[0]
        let temporary = fixture.source.deletingLastPathComponent()
            .appendingPathComponent(".louppe-\(writer.plan.operationID)-0.partial").standardizedFileURL.path
        try encodePlan(.init(version: writer.plan.version, operationID: writer.plan.operationID,
                             kind: writer.plan.kind, createdAt: writer.plan.createdAt, files: [
            .init(itemID: file.itemID, sourcePath: file.sourcePath, destinationPath: file.sourcePath,
                  temporaryPath: temporary, identity: file.identity),
        ])).write(to: writer.token.directory.appendingPathComponent("plan.json"), options: .atomic)
        leaveInterrupted(writer)

        XCTAssertTrue(FileOperationJournal.recoverPendingOperations(directory: fixture.journals).hasUnresolvedFiles)
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data("source".utf8))
        XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
    }

    private typealias Fixture = (root: URL, source: URL, destination: URL, journals: URL)

    private func start(_ kind: FileOperationJournal.Kind, from source: URL, to destination: URL?,
                       _ fixture: Fixture) throws -> FileOperationJournal.Writer {
        try FileOperationJournal.start(kind: kind, seeds: [
            .init(itemID: "SOURCE.JPG", source: source, destination: destination),
        ], directory: fixture.journals)
    }

    /// A one-file Copy or Move with every checkpoint up to `.completed`.
    private func completedTransfer(_ kind: FileOperationJournal.Kind,
                                   _ fixture: Fixture) throws -> FileOperationJournal.Writer {
        let writer = try start(kind, from: fixture.source, to: fixture.destination, fixture)
        let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
        try writer.mark(.started, fileAt: 0)
        if kind == .exportCopy {
            try FileManager.default.copyItem(at: fixture.source, to: temporary)
        } else {
            try FileManager.default.moveItem(at: fixture.source, to: temporary)
        }
        try writer.mark(.staged, fileAt: 0, identityAt: temporary)
        try FileManager.default.moveItem(at: temporary, to: fixture.destination)
        try writer.mark(.completed, fileAt: 0, identityAt: fixture.destination)
        return writer
    }

    /// What a dead process leaves: the journal stays, its lock is gone.
    private func leaveInterrupted(_ writer: FileOperationJournal.Writer) {
        XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))
    }

    private func rawChildURL(
        in directory: URL,
        nameBytes: [UInt8]
    ) throws -> URL {
        var bytes = try XCTUnwrap(
            FileOperationJournal.exactPathBytes(for: directory)
        )
        bytes.append(UInt8(ascii: "/"))
        bytes.append(contentsOf: nameBytes)
        var terminated = bytes
        terminated.append(0)
        return terminated.withUnsafeBytes { rawBuffer in
            URL(
                fileURLWithFileSystemRepresentation: rawBuffer.baseAddress!
                    .assumingMemoryBound(to: CChar.self),
                isDirectory: false,
                relativeTo: nil
            )
        }
    }

    private func decodePlan(
        at url: URL
    ) throws -> FileOperationJournal.Plan {
        try journalDecoder.decode(
            FileOperationJournal.Plan.self,
            from: Data(contentsOf: url)
        )
    }

    private func decodeState(
        at url: URL
    ) throws -> FileOperationJournal.StateRecord {
        try journalDecoder.decode(
            FileOperationJournal.StateRecord.self,
            from: Data(contentsOf: url)
        )
    }

    private func encodePlan(
        _ plan: FileOperationJournal.Plan
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(plan)
    }

    private var journalDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func makeFixture(
        named name: String
    ) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LouppeJournalTests-\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        let source = root.appendingPathComponent("SOURCE.JPG")
        let destination = root.appendingPathComponent("COPY.JPG")
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        try Data("source".utf8).write(to: source)
        return (root, source, destination, journals)
    }
}
