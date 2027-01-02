import Darwin
import Foundation
import XCTest
@testable import Louppe

final class ExportWorkerSafetyTests: XCTestCase {
    func testMoveRefusesParentReplacementAfterOpeningDirectories() throws {
        for replaceSource in [false, true] {
            let root = try makeTemporaryDirectory(named: "MoveParentReplacement")
            defer { try? FileManager.default.removeItem(at: root) }
            let sourceFolder = try makeDirectory(named: "Source", in: root)
            let destination = try makeDirectory(named: "Destination", in: root)
            let unapproved = try makeDirectory(named: "Unapproved", in: root)
            let originalParent = replaceSource ? sourceFolder : destination
            let movedParent = root.appendingPathComponent("OriginalParent")
            let source = sourceFolder.appendingPathComponent("PHOTO.JPG")
            let bytes = Data("original photo".utf8)
            try bytes.write(to: source)
            let item = makeItem(id: "PHOTO.JPG", primaryURL: source)
            let plan = try ExportWorker.makePlan(
                for: [item], in: destination, mode: .move
            )
            let result = ExportWorker.move(
                [item], to: destination,
                preparedPlan: plan,
                journalDirectory: root.appendingPathComponent("Journals"),
                testHooks: .init(afterMoveDirectoriesOpened: {
                    try! FileManager.default.moveItem(
                        at: originalParent, to: movedParent
                    )
                    try! FileManager.default.createSymbolicLink(
                        at: originalParent, withDestinationURL: unapproved
                    )
                }),
                progress: { _, _ in }
            )
            XCTAssertEqual(result.movedFiles, 0)
            let retainedSource = replaceSource
                ? movedParent.appendingPathComponent("PHOTO.JPG") : source
            XCTAssertEqual(try Data(contentsOf: retainedSource), bytes)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: unapproved.path),
                []
            )
        }
    }

    func testChangedDestinationBeforeCopyLeavesNoRecoveryBlockAndRetryWorks() throws {
        for useSymlink in [false, true] {
            let root = try makeTemporaryDirectory(named: "DestinationReplacement")
            defer { try? FileManager.default.removeItem(at: root) }
            let sourceFolder = try makeDirectory(named: "Source", in: root)
            let destination = try makeDirectory(named: "Destination", in: root)
            let unapproved = try makeDirectory(named: "Unapproved", in: root)
            let moved = root.appendingPathComponent("OriginalDestination")
            let journals = root.appendingPathComponent("Journals")
            let source = sourceFolder.appendingPathComponent("PHOTO.JPG")
            let bytes = Data("original photo".utf8)
            try bytes.write(to: source)
            let item = makeItem(id: "PHOTO.JPG", primaryURL: source)
            let validated = try ExportDestinationValidator.validateBound(
                sourceFolder: sourceFolder, destination: destination, items: [item], mode: .copy)
            let plan = try ExportWorker.makePlan(for: [item], in: validated.url,
                destinationBinding: validated.binding)
            try FileManager.default.moveItem(at: destination, to: moved)
            if useSymlink {
                try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: unapproved)
            } else {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            }
            // Also exercise the async gap between picker validation and planning.
            XCTAssertThrowsError(try ExportWorker.makePlan(for: [item], in: validated.url,
                destinationBinding: validated.binding))
            let result = ExportWorker.copy([item], to: validated.url, preparedPlan: plan,
                journalDirectory: journals, progress: { _, _ in })
            XCTAssertEqual(result.copiedFiles, 0)
            XCTAssertFalse(result.requiresRecovery)
            XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: unapproved.path), [])
            XCTAssertEqual(try Data(contentsOf: source), bytes)

            let retryDestination = try ExportDestinationValidator.validateBound(
                sourceFolder: sourceFolder, destination: destination, items: [item], mode: .copy)
            let retry = ExportWorker.copy([item], to: retryDestination.url,
                destinationBinding: retryDestination.binding, journalDirectory: journals, progress: { _, _ in })
            XCTAssertEqual(retry.copiedFiles, 1)
            XCTAssertFalse(retry.requiresRecovery)
        }
    }

    func testDescriptorCopyCannotBeRedirectedAfterCreatingTemporary() throws {
        let root = try makeTemporaryDirectory(named: "DescriptorCopyRace")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = try makeDirectory(named: "Destination", in: root)
        let unapproved = try makeDirectory(named: "Unapproved", in: root)
        let moved = root.appendingPathComponent("OriginalDestination")
        let source = root.appendingPathComponent("PHOTO.JPG")
        let bytes = Data("original photo".utf8)
        try bytes.write(to: source)
        let directory = try DurableFileIO.BoundDirectory(.init(url: destination))
        XCTAssertThrowsError(try directory.copy(from: source,
            to: destination.appendingPathComponent("partial"),
            expectedSourceIdentity: FileOperationJournal.captureIdentity(at: source), afterDestinationOpened: {
                try! FileManager.default.moveItem(at: destination, to: moved)
                try! FileManager.default.createSymbolicLink(at: destination, withDestinationURL: unapproved)
            }))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: unapproved.path), [])
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("partial")), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testDestinationChangeAfterStagingCanBeAcknowledgedWithoutTouchingPhotos() throws {
        let root = try makeTemporaryDirectory(named: "ChangedDestinationRecovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = try makeDirectory(named: "Destination", in: root)
        let replacement = try makeDirectory(named: "Replacement", in: root)
        let moved = root.appendingPathComponent("MovedDestination")
        let journals = root.appendingPathComponent("Journals")
        let source = root.appendingPathComponent("PHOTO.JPG")
        let bytes = Data("original photo".utf8)
        try bytes.write(to: source)
        let item = makeItem(id: "PHOTO.JPG", primaryURL: source)
        let result = ExportWorker.copy([item], to: destination, journalDirectory: journals,
            testHooks: .init(afterStagedFile: { _ in
                try! FileManager.default.moveItem(at: destination, to: moved)
                try! FileManager.default.createSymbolicLink(at: destination, withDestinationURL: replacement)
            }), progress: { _, _ in })
        XCTAssertTrue(result.requiresRecovery)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: replacement.path), [])
        let retained = try FileManager.default.contentsOfDirectory(at: moved, includingPropertiesForKeys: nil)
        XCTAssertEqual(retained.count, 1)
        let report = FileOperationJournal.keepFilesAsTheyAreAndForgetPendingOperations(directory: journals)
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(retained.first)), bytes)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let retry = ExportWorker.copy([item], to: replacement, journalDirectory: journals, progress: { _, _ in })
        XCTAssertEqual(retry.copiedFiles, 1)
        XCTAssertFalse(retry.requiresRecovery)
    }

    func testCopyReportsProgressByTransferredBytes() throws {
        let root = try makeTemporaryDirectory(named: "CopyByteProgress")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let small = sourceFolder.appendingPathComponent("SMALL.JPG")
        let large = sourceFolder.appendingPathComponent("LARGE.MP4")
        try Data(repeating: 0x01, count: 2).write(to: small)
        try Data(repeating: 0x02, count: 8).write(to: large)
        let recorder = ByteProgressRecorder()

        let result = ExportWorker.copy(
            [
                makeItem(id: "SMALL.JPG", primaryURL: small),
                makeItem(id: "LARGE.MP4", primaryURL: large),
            ],
            to: destination,
            journalDirectory: journals,
            progress: { _, _ in },
            byteProgress: recorder.record
        )

        XCTAssertEqual(result.copiedFiles, 2)
        XCTAssertEqual(
            recorder.values,
            [
                .init(completed: 2, total: 10),
                .init(completed: 10, total: 10),
            ],
            "The visible export progress must be weighted by data size, not item count."
        )
    }

    func testCopyCarriesConfirmedCancellationReason() throws {
        let root = try makeTemporaryDirectory(named: "CopyCancellationReason")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let first = sourceFolder.appendingPathComponent("FIRST.JPG")
        let second = sourceFolder.appendingPathComponent("SECOND.JPG")
        try Data(repeating: 0x01, count: 32).write(to: first)
        try Data(repeating: 0x02, count: 32).write(to: second)
        let cancellation = ExportWorker.CancelFlag()

        let result = ExportWorker.copy(
            [
                makeItem(id: "FIRST.JPG", primaryURL: first),
                makeItem(id: "SECOND.JPG", primaryURL: second),
            ],
            to: destination,
            journalDirectory: journals,
            isCancelled: { cancellation.isSet },
            cancellationReason: { cancellation.reason },
            testHooks: .init(fileCopier: { from, to in
                try FileManager().copyItem(at: from, to: to)
                XCTAssertTrue(cancellation.request(.userConfirmed))
            }),
            progress: { _, _ in }
        )

        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.cancellationReason, .userConfirmed)
        XCTAssertEqual(result.copiedFiles, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination
            .appendingPathComponent("FIRST.JPG").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination
            .appendingPathComponent("SECOND.JPG").path))
    }

    func testCopyRetriesOnceAfterTransientSourceIOFailure() throws {
        let root = try makeTemporaryDirectory(named: "CopyTransientRetry")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let source = sourceFolder.appendingPathComponent("SOURCE.JPG")
        let contents = Data("copy resumes after a remount-sized interruption".utf8)
        try contents.write(to: source)
        let item = makeItem(id: "SOURCE.JPG", primaryURL: source)
        let copier = FailFirstFileCopier()

        let result = ExportWorker.copy(
            [item],
            to: destination,
            journalDirectory: journals,
            testHooks: .init(fileCopier: copier.copy)
        ) { _, _ in }

        XCTAssertEqual(copier.attempts, 2)
        XCTAssertEqual(result.copiedFiles, 1)
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertNil(result.failureMessage)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("SOURCE.JPG")),
            contents
        )
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testCopyRecordsAndRemovesItsOwnPartialFile() throws {
        let root = try makeTemporaryDirectory(named: "CopyPartialNoRetry")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let source = sourceFolder.appendingPathComponent("SOURCE.JPG")
        try Data("complete source".utf8).write(to: source)
        let item = makeItem(id: "SOURCE.JPG", primaryURL: source)
        let copier = PartialFailingFileCopier()

        let result = ExportWorker.copy(
            [item],
            to: destination,
            journalDirectory: journals,
            testHooks: .init(fileCopier: copier.copy)
        ) { _, _ in }

        XCTAssertEqual(copier.attempts, 1)
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertFalse(result.journalFailure)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertNotNil(result.failureMessage)
        XCTAssertEqual(try Data(contentsOf: source), Data("complete source".utf8))
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(
                at: destination,
                includingPropertiesForKeys: nil
            ).isEmpty
        )
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testCopyCompletesAfterVerifiedSourceDriveBecomesUnavailable() throws {
        let root = try makeTemporaryDirectory(named: "CopySourceDisconnect")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let source = sourceFolder.appendingPathComponent("SOURCE.JPG")
        let disconnectedSource = root.appendingPathComponent("OFFLINE-SOURCE.JPG")
        let contents = Data("verified copy survives source disconnect".utf8)
        try contents.write(to: source)
        let item = makeItem(id: "SOURCE.JPG", primaryURL: source)
        var disconnectError: Error?

        let result = ExportWorker.copy(
            [item],
            to: destination,
            journalDirectory: journals,
            testHooks: .init(afterStagedFile: { _ in
                do {
                    try FileManager.default.moveItem(
                        at: source,
                        to: disconnectedSource
                    )
                } catch {
                    disconnectError = error
                }
            })
        ) { _, _ in }
        if let disconnectError { throw disconnectError }

        XCTAssertEqual(result.copiedFiles, 1)
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertFalse(result.journalFailure)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("SOURCE.JPG")),
            contents
        )
        XCTAssertEqual(try Data(contentsOf: disconnectedSource), contents)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testCopyRejectsSamePathReplacementCapturedAfterScan() throws {
        let root = try makeTemporaryDirectory(named: "ScanReplacement")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        let source = sourceFolder.appendingPathComponent("SOURCE.JPG")
        try Data("original".utf8).write(to: source)
        let item = makeItem(id: "SOURCE.JPG", primaryURL: source)

        try FileManager.default.removeItem(at: source)
        let replacement = Data("same path, different physical file".utf8)
        try replacement.write(to: source, options: .withoutOverwriting)

        let result = ExportWorker.copy(
            [item],
            to: destination,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertTrue(result.journalFailure)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(try Data(contentsOf: source), replacement)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("SOURCE.JPG").path
            )
        )
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testCopyRollbackPreservesRacingReplacementsAndStopsBatch() throws {
        let fixture = try makeRollbackFixture(named: "CopyRollbackRace")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let race = ExportRollbackRace(fixture: fixture)

        let result = DurableFileIO.observingSyncsForTesting({ _ in race.injectOncePublished() }) {
            ExportWorker.copy(
                fixture.items,
                to: fixture.destination,
                journalDirectory: fixture.journals
            ) { _, _ in }
        }
        if let failure = race.failureDescription { XCTFail(failure) }

        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 2, "later work must stop after ambiguity")
        XCTAssertEqual(result.inconsistentPhotos, 1)
        XCTAssertTrue(result.requiresRecovery)
        XCTAssertEqual(try Data(contentsOf: fixture.firstSource), fixture.firstData)
        XCTAssertEqual(
            try Data(contentsOf: fixture.firstDestination),
            fixture.destinationReplacement
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.preservedFirstDestination),
            fixture.firstData,
            "the displaced operation-owned copy must be preserved"
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.secondSource),
            fixture.sourceReplacement
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.preservedSecondSource),
            fixture.secondData
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.laterSource.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.laterDestination.path)
        )
        XCTAssertTrue(
            FileOperationJournal.hasPendingOperations(directory: fixture.journals),
            "uncertain ownership must retain recovery evidence"
        )
    }

    func testCopyRollbackRechecksSourceAfterByteComparison() throws {
        let root = try makeTemporaryDirectory(named: "CopyComparisonRace")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("SOURCE.JPG")
        let artifact = root.appendingPathComponent("COPY.JPG")
        let quarantine = root.appendingPathComponent("QUARANTINE.JPG")
        let preservedSource = root.appendingPathComponent("PRESERVED.JPG")
        let original = Data("irreplaceable original".utf8)
        let replacement = Data("late source replacement".utf8)
        try original.write(to: source)
        try original.write(to: artifact)
        let sourceIdentity = try FileOperationJournal.captureIdentity(at: source)
        let artifactIdentity = try FileOperationJournal.captureIdentity(at: artifact)
        var injectionError: Error?

        let removed = ExportWorker.removeVerifiedCopy(
            source: source,
            artifact: artifact,
            quarantine: quarantine,
            sourceIdentity: sourceIdentity,
            artifactIdentity: artifactIdentity
        ) {
            do {
                try FileManager.default.moveItem(
                    at: source,
                    to: preservedSource
                )
                try replacement.write(
                    to: source,
                    options: .withoutOverwriting
                )
            } catch {
                injectionError = error
            }
        }
        if let injectionError { throw injectionError }

        XCTAssertFalse(removed)
        XCTAssertEqual(try Data(contentsOf: source), replacement)
        XCTAssertEqual(try Data(contentsOf: preservedSource), original)
        XCTAssertEqual(
            try Data(contentsOf: artifact),
            original,
            "the duplicate must remain when the original changes during comparison"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path))
    }

    func testMoveRollbackPreservesRacingReplacementsStopsAndRecovers() throws {
        let fixture = try makeRollbackFixture(named: "MoveRollbackRace")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let race = ExportRollbackRace(fixture: fixture)

        let result = DurableFileIO.observingSyncsForTesting({ _ in race.injectOncePublished() }) {
            ExportWorker.move(
                fixture.items,
                to: fixture.destination,
                journalDirectory: fixture.journals
            ) { _, _ in }
        }
        if let failure = race.failureDescription { XCTFail(failure) }

        XCTAssertTrue(result.movedItemIDs.isEmpty)
        XCTAssertEqual(result.movedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 2, "later work must stop after ambiguity")
        XCTAssertEqual(result.inconsistentPhotos, 1)
        XCTAssertTrue(result.requiresRecovery)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.firstSource.path))
        XCTAssertEqual(
            try Data(contentsOf: fixture.firstDestination),
            fixture.destinationReplacement
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.preservedFirstDestination),
            fixture.firstData
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.secondSource),
            fixture.sourceReplacement
        )
        XCTAssertEqual(
            try Data(contentsOf: fixture.preservedSecondSource),
            fixture.secondData
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.laterSource.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.laterDestination.path)
        )
        XCTAssertTrue(FileOperationJournal.hasPendingOperations(directory: fixture.journals))

        // Remove only the two injected blockers, then put the exact planned
        // inodes back where recovery can verify them.
        try FileManager.default.removeItem(at: fixture.firstDestination)
        try FileManager.default.moveItem(
            at: fixture.preservedFirstDestination,
            to: fixture.firstDestination
        )
        try FileManager.default.removeItem(at: fixture.secondSource)
        try FileManager.default.moveItem(
            at: fixture.preservedSecondSource,
            to: fixture.secondSource
        )
        let recovery = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )

        XCTAssertEqual(recovery.unresolvedOperations, 0)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertEqual(try Data(contentsOf: fixture.firstSource), fixture.firstData)
        XCTAssertEqual(try Data(contentsOf: fixture.secondSource), fixture.secondData)
        XCTAssertEqual(try Data(contentsOf: fixture.laterSource), fixture.laterData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.firstDestination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.laterDestination.path))
    }

    func testSuccessfulMoveRollbackRefreshesLiveScanIdentity() throws {
        let root = try makeTemporaryDirectory(named: "MoveRollbackRefresh")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let first = sourceFolder.appendingPathComponent("PAIR.NEF")
        let second = sourceFolder.appendingPathComponent("PAIR.JPG")
        let displacedSecond = root.appendingPathComponent("PAIR.external.JPG")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let item = makeItem(
            id: "PAIR.NEF",
            primaryURL: first,
            pairedURL: second
        )
        let displacer = SingleFileDisplacer(from: second, to: displacedSecond)

        let result = DurableFileIO.observingSyncsForTesting({ displacer.injectAsPairStarts($0) }) {
            ExportWorker.move(
                [item],
                to: destination,
                journalDirectory: root.appendingPathComponent("Journals")
            ) { _, _ in }
        }
        if let failure = displacer.failureDescription { XCTFail(failure) }

        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertFalse(result.requiresRecovery)
        let refreshed = try XCTUnwrap(item.individualFiles[0].scannedIdentity)
        let current = try FileOperationJournal.captureIdentity(at: first)
        XCTAssertTrue(
            FileOperationJournal.identitiesMatch(
                expected: refreshed,
                actual: current,
                includeStatusChange: true
            ),
            "a later operation must accept the verified rolled-back original without a rescan"
        )
    }

    func testValidatedSymlinkDestinationCannotBeRetargetedAfterPreflight() throws {
        let root = try makeTemporaryDirectory(named: "DestinationSymlink")
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceFolder = try makeDirectory(named: "Source", in: root)
        let destinationA = try makeDirectory(named: "Destination-A", in: root)
        let destinationB = try makeDirectory(named: "Destination-B", in: root)
        let alias = root.appendingPathComponent("Selected-Destination")
        try FileManager.default.createSymbolicLink(
            at: alias,
            withDestinationURL: destinationA
        )
        let source = sourceFolder.appendingPathComponent("PHOTO.JPG")
        let contents = Data("photo bytes".utf8)
        try contents.write(to: source)
        // Capacity APIs report zero in some XCTest sandboxes; zero keeps this
        // test focused on the canonical destination contract.
        let item = makeItem(
            id: "PHOTO.JPG",
            primaryURL: source,
            fileSize: 0
        )

        let validated = try ExportDestinationValidator.validateBound(
            sourceFolder: sourceFolder,
            destination: alias,
            items: [item],
            mode: .copy
        ).url
        let resolvedDestinationA = try FileOperationJournal
            .resolvingSymlinksExactly(destinationA)
        XCTAssertTrue(
            FileOperationJournal.exactPathsEqual(
                validated,
                resolvedDestinationA
            )
        )

        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(
            at: alias,
            withDestinationURL: destinationB
        )
        let result = ExportWorker.copy(
            [item],
            to: validated,
            journalDirectory: root.appendingPathComponent("Journals")
        ) { _, _ in }

        XCTAssertEqual(result.copiedFiles, 1)
        XCTAssertEqual(
            try Data(contentsOf: destinationA.appendingPathComponent("PHOTO.JPG")),
            contents
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destinationB.appendingPathComponent("PHOTO.JPG").path
            )
        )
    }

    func testValidatorAndCopyPreserveExactUnicodeDestinationFolder() throws {
        try assertExactUnicodeDestinations(mode: .copy)
    }

    func testValidatorAndMovePreserveExactUnicodeDestinationFolder() throws {
        try assertExactUnicodeDestinations(mode: .move)
    }

    private func assertExactUnicodeDestinations(mode: ExportMode) throws {
        let spellings: [(label: String, name: String)] = [
            ("Composed", "café destination"),
            ("Decomposed", "cafe\u{301} destination"),
        ]
        for spelling in spellings {
            let modeLabel = mode == .copy ? "Copy" : "Move"
            let root = try makeTemporaryDirectory(
                named: "Exact\(modeLabel)\(spelling.label)"
            )
            defer { try? FileManager.default.removeItem(at: root) }
            let resolvedRoot = try FileOperationJournal
                .resolvingSymlinksExactly(root)
            let sourceFolder = try makeDirectory(
                named: "Source",
                in: resolvedRoot
            )
            let destination = try FileOperationJournal
                .appendingPathComponentExactly(spelling.name, to: resolvedRoot)
            try createExactDirectory(at: destination)
            let source = sourceFolder.appendingPathComponent("PHOTO.JPG")
            let contents = Data("exact destination bytes".utf8)
            try contents.write(to: source)
            let item = makeItem(
                id: "PHOTO.JPG",
                primaryURL: source,
                fileSize: 0
            )

            let validated = try ExportDestinationValidator.validateBound(
                sourceFolder: sourceFolder,
                destination: destination,
                items: [item],
                mode: mode
            ).url
            XCTAssertEqual(
                FileOperationJournal.exactPathBytes(for: validated),
                FileOperationJournal.exactPathBytes(for: destination),
                "validation changed the \(spelling.label.lowercased()) filesystem spelling"
            )

            let journals = resolvedRoot.appendingPathComponent("Journals")
            switch mode {
            case .copy:
                let result = ExportWorker.copy(
                    [item],
                    to: validated,
                    journalDirectory: journals
                ) { _, _ in }
                XCTAssertEqual(result.copiedFiles, 1)
                XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
            case .move:
                let result = ExportWorker.move(
                    [item],
                    to: validated,
                    journalDirectory: journals
                ) { _, _ in }
                XCTAssertEqual(result.movedFiles, 1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            case .metadataXMP:
                XCTFail("Destination spelling coverage applies only to Copy and Move")
            }

            let exported = try FileOperationJournal
                .appendingPathComponentExactly("PHOTO.JPG", to: destination)
            XCTAssertEqual(try Data(contentsOf: exported), contents)
        }
    }

    func testCollidingPairGetsOneSuffixForBothFiles() throws {
        let root = try makeTemporaryDirectory(named: "PairCollision")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let raw = source.appendingPathComponent("PAIR.NEF")
        let jpeg = source.appendingPathComponent("PAIR.JPG")
        try Data("new raw".utf8).write(to: raw)
        try Data("new jpeg".utf8).write(to: jpeg)
        try Data("existing raw".utf8).write(to: destination.appendingPathComponent("PAIR.NEF"))

        let result = ExportWorker.copy([makeItem(id: "PAIR.NEF", primaryURL: raw, pairedURL: jpeg)], to: destination,
                                       journalDirectory: root.appendingPathComponent("Journals")) { _, _ in }

        XCTAssertEqual(result.copiedFiles, 2)
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: destination.path)),
                       ["PAIR.NEF", "PAIR (1).NEF", "PAIR (1).JPG"])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("PAIR.NEF")), Data("existing raw".utf8))
        for (original, bytes) in [(raw, Data("new raw".utf8)), (jpeg, Data("new jpeg".utf8))] {
            let copy = destination.appendingPathComponent("PAIR (1).\(original.pathExtension)")
            XCTAssertEqual(try Data(contentsOf: copy), bytes)
            XCTAssertEqual(try Data(contentsOf: original), bytes)
        }
    }

    func testMoveReportsExactlyThePhotosThatLeft() throws {
        let root = try makeTemporaryDirectory(named: "MoveReport")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let files = ["PAIR.NEF", "PAIR.JPG", "SINGLE.JPG"].map(source.appendingPathComponent)
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let items = [makeItem(id: "PAIR.NEF", primaryURL: files[0], pairedURL: files[1]),
                     makeItem(id: "SINGLE.JPG", primaryURL: files[2])]

        let result = ExportWorker.move(items, to: destination,
                                       journalDirectory: root.appendingPathComponent("Journals")) { _, _ in }

        XCTAssertEqual(result.movedItemIDs, ["PAIR.NEF", "SINGLE.JPG"])
        XCTAssertEqual(result.movedFiles, 3)
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path), [])
        for file in files {
            let name = file.lastPathComponent
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data(name.utf8))
        }
    }

    func testMoveIntoTheSameFolderIsRefused() throws {
        let root = try makeTemporaryDirectory(named: "MoveInPlace")
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = try makeDirectory(named: "Photos", in: root)
        let single = photos.appendingPathComponent("SINGLE.JPG")
        try Data("single".utf8).write(to: single)

        let result = ExportWorker.move([makeItem(id: "SINGLE.JPG", primaryURL: single)], to: photos,
                                       journalDirectory: root.appendingPathComponent("Journals")) { _, _ in }

        XCTAssertTrue(result.movedItemIDs.isEmpty)
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["SINGLE.JPG"])
    }

    private func makeRollbackFixture(named name: String) throws -> RollbackFixture {
        let root = try makeTemporaryDirectory(named: name)
        let source = try makeDirectory(named: "Source", in: root)
        let destination = try makeDirectory(named: "Destination", in: root)
        let firstSource = source.appendingPathComponent("PAIR.NEF")
        let secondSource = source.appendingPathComponent("PAIR.JPG")
        let laterSource = source.appendingPathComponent("LATER.JPG")
        let firstData = Data("first planned original".utf8)
        let secondData = Data("second planned original".utf8)
        let laterData = Data("later planned original".utf8)
        try firstData.write(to: firstSource)
        try secondData.write(to: secondSource)
        try laterData.write(to: laterSource)
        let pair = makeItem(
            id: "PAIR.NEF",
            primaryURL: firstSource,
            pairedURL: secondSource
        )
        let later = makeItem(id: "LATER.JPG", primaryURL: laterSource)
        return RollbackFixture(
            root: root,
            destination: destination,
            journals: root.appendingPathComponent("Journals", isDirectory: true),
            items: [pair, later],
            firstSource: firstSource,
            secondSource: secondSource,
            laterSource: laterSource,
            firstDestination: destination.appendingPathComponent("PAIR.NEF"),
            laterDestination: destination.appendingPathComponent("LATER.JPG"),
            preservedFirstDestination: root.appendingPathComponent("Preserved-PAIR.NEF"),
            preservedSecondSource: root.appendingPathComponent("Preserved-PAIR.JPG"),
            firstData: firstData,
            secondData: secondData,
            laterData: laterData,
            destinationReplacement: Data("racing destination replacement".utf8),
            sourceReplacement: Data("racing source replacement".utf8)
        )
    }

    private func createExactDirectory(at url: URL) throws {
        var failure: Int32 = 0
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                failure = EINVAL
                return Int32(-1)
            }
            let result = Darwin.mkdir(path, mode_t(0o700))
            if result != 0 { failure = errno }
            return result
        }
        guard result == 0 else {
            throw POSIXError(
                POSIXErrorCode(rawValue: failure) ?? .EIO
            )
        }
    }

    private func makeTemporaryDirectory(named name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LouppeExportWorkerTests-\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        return root
    }

    private func makeDirectory(named name: String, in root: URL) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    private func makeItem(
        id: String,
        primaryURL: URL,
        pairedURL: URL? = nil,
        fileSize: Int64 = 1
    ) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: primaryURL,
            pairedURL: pairedURL,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: fileSize,
            pairedFileSize: pairedURL == nil ? 0 : 1
        )
    }
}

private final class ByteProgressRecorder: @unchecked Sendable {
    struct Value: Equatable {
        let completed: Int64
        let total: Int64
    }

    private let lock = NSLock()
    private var storedValues: [Value] = []

    func record(completed: Int64, total: Int64) {
        lock.withLock {
            storedValues.append(.init(completed: completed, total: total))
        }
    }

    var values: [Value] {
        lock.withLock { storedValues }
    }
}

private final class FailFirstFileCopier: @unchecked Sendable {
    private let lock = NSLock()
    private var attemptCount = 0

    var attempts: Int {
        lock.withLock { attemptCount }
    }

    func copy(source: URL, destination: URL) throws {
        let attempt = lock.withLock { () -> Int in
            attemptCount += 1
            return attemptCount
        }
        if attempt == 1 {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(EIO),
                userInfo: [NSLocalizedDescriptionKey: "simulated removable-drive interruption"]
            )
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

private final class PartialFailingFileCopier: @unchecked Sendable {
    private let lock = NSLock()
    private var attemptCount = 0

    var attempts: Int {
        lock.withLock { attemptCount }
    }

    func copy(source _: URL, destination: URL) throws {
        lock.withLock { attemptCount += 1 }
        try Data("unverified partial bytes".utf8).write(
            to: destination,
            options: .withoutOverwriting
        )
        throw NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(EIO),
            userInfo: [NSLocalizedDescriptionKey: "simulated partial copy interruption"]
        )
    }
}

private struct RollbackFixture {
    let root: URL
    let destination: URL
    let journals: URL
    let items: [PhotoItem]
    let firstSource: URL
    let secondSource: URL
    let laterSource: URL
    let firstDestination: URL
    let laterDestination: URL
    let preservedFirstDestination: URL
    let preservedSecondSource: URL
    let firstData: Data
    let secondData: Data
    let laterData: Data
    let destinationReplacement: Data
    let sourceReplacement: Data
}

private final class ExportRollbackRace: @unchecked Sendable {
    private let lock = NSLock()
    private let fixture: RollbackFixture
    private var injected = false
    private var storedFailureDescription: String?

    init(fixture: RollbackFixture) {
        self.fixture = fixture
    }

    /// Strikes when the batch has its final names, before their flush and last check.
    func injectOncePublished() {
        lock.lock()
        defer { lock.unlock() }
        guard !injected, FileManager.default.fileExists(atPath: fixture.firstDestination.path) else { return }
        injected = true
        // A Move has already taken the second original to the destination.
        let second = FileManager.default.fileExists(atPath: fixture.secondSource.path)
            ? fixture.secondSource : fixture.destination.appendingPathComponent("PAIR.JPG")
        do {
            try FileManager.default.moveItem(
                at: fixture.firstDestination,
                to: fixture.preservedFirstDestination
            )
            try fixture.destinationReplacement.write(
                to: fixture.firstDestination,
                options: .withoutOverwriting
            )
            try FileManager.default.moveItem(
                at: second,
                to: fixture.preservedSecondSource
            )
            try fixture.sourceReplacement.write(
                to: fixture.secondSource,
                options: .withoutOverwriting
            )
        } catch {
            storedFailureDescription =
                "could not inject export rollback race: "
                + error.localizedDescription
        }
    }

    var failureDescription: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedFailureDescription
    }
}

private final class SingleFileDisplacer: @unchecked Sendable {
    private let lock = NSLock()
    private let source: URL
    private let destination: URL
    private var injected = false
    private var storedFailureDescription: String?

    init(from source: URL, to destination: URL) {
        self.source = source
        self.destination = destination
    }

    /// Strikes when both files are recorded as started and neither has moved yet.
    func injectAsPairStarts(_ event: DurableFileIO.SyncEventForTesting) {
        guard event.isDirectory, event.path.hasSuffix("/steps") else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !injected else { return }
        injected = true
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            storedFailureDescription =
                "could not inject pair failure: " + error.localizedDescription
        }
    }

    var failureDescription: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedFailureDescription
    }
}
