import CryptoKit
import Foundation
import XCTest
@testable import Louppe

final class XMPPhase7Tests: XCTestCase {
    func testCancelledInspectionStopsBeforeResolvingRemainingDirectories() async throws {
        let root = try temporaryDirectory("CancelledInspection")
        let folders = try (0..<4).map { try directory("Folder-\($0)", in: root) }
        let items = try folders.map { folder in
            let media = folder.appendingPathComponent("PHOTO.NEF")
            try Data("media".utf8).write(to: media)
            try Data("packet".utf8).write(to: folder.appendingPathComponent("PHOTO.xmp"))
            return try item(media)
        }
        let task = Task.detached {
            var visited: [URL] = []
            do {
                _ = try XMPExportPlanner.inspectSources(selected: items, familyContextItems: items,
                    resolveDirectory: { members in
                        visited.append(try XCTUnwrap(members.first).mediaPath.parent.url)
                        let families = try XMPSidecarResolver.resolve(members: members)
                        XCTAssertEqual(families.count, 1)
                        withUnsafeCurrentTask { $0?.cancel() }
                        return families
                    })
                XCTFail("Cancelled inspection returned a result")
            } catch is CancellationError {
                // The first directory did real I/O; no later directory was admitted.
            } catch { XCTFail("Unexpected inspection error: \(error)") }
            return visited
        }
        let visited = await task.value
        XCTAssertEqual(visited.map(\.path), [folders[0].path])
        let inspection = try XMPExportPlanner.inspectSources(selected: items, familyContextItems: items)
        XCTAssertEqual(inspection.recognizedPacketCount, 4)
    }

    func testAlreadyCancelledInspectionDoesNoDirectoryIO() async throws {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try XMPExportPlanner.inspectSources(selected: [], familyContextItems: [],
                    resolveDirectory: { _ in
                        XCTFail("Cancelled inspection entered a directory")
                        return []
                    })
                XCTFail("Cancelled inspection returned a result")
            } catch is CancellationError {} catch { XCTFail("Unexpected inspection error: \(error)") }
        }
        await task.value
    }

    func testPublicationFlagCancellationStopsBeforeSecondDirectory() async throws {
        let root = try temporaryDirectory("PublicationFlagCancellation")
        let folders = try (0..<4).map { try directory("Folder-\($0)", in: root) }
        let items = try folders.map { folder in
            let media = folder.appendingPathComponent("PHOTO.NEF")
            try Data("media".utf8).write(to: media)
            return try item(media)
        }
        let input = try XMPPublicationInput(items: items, profile: .universal,
            visibleDecisionKeywords: false)
        let flag = CancelFlag()
        let visits = DirectoryVisits()
        let plan = await XMPPublicationPlanner.preflight(input,
            isCancelled: { flag.isSet }, progress: { _, _ in },
            resolveDirectory: { members in
                visits.append(try XCTUnwrap(members.first).mediaPath.parent.url)
                let families = try XMPSidecarResolver.resolve(members: members)
                flag.set()
                return families
            })
        XCTAssertNil(plan)
        XCTAssertEqual(visits.urls.map(\.path), [folders[0].path])
    }

    func testResolverPollsPublicationFlagWithinDirectoryBatches() throws {
        let root = try temporaryDirectory("ResolverFlagCancellation")
        let media = root.appendingPathComponent("PHOTO.NEF")
        try Data("media".utf8).write(to: media)
        let input = try XMPPublicationInput(items: [try item(media)], profile: .universal,
            visibleDecisionKeywords: false)
        let entries = try (0..<512).map {
            try XMPExactFileSystemPath(url: root.appendingPathComponent("PHOTO-\($0).xmp"))
        }
        let flag = CancelFlag()
        var checks = 0
        XCTAssertThrowsError(try XMPSidecarResolver.resolve(members: input.members,
            directoryEntries: entries, caseSensitiveNames: true, isCancelled: {
                checks += 1
                if checks == 5 { flag.set() }
                return flag.isSet
            })) { error in XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(checks, 5)
    }

    func testTaskCancelledPublicationPreflightDoesNoDirectoryIO() async throws {
        let root = try temporaryDirectory("PublicationTaskCancellation")
        let media = root.appendingPathComponent("PHOTO.NEF")
        try Data("media".utf8).write(to: media)
        let input = try XMPPublicationInput(items: [try item(media)], profile: .universal,
            visibleDecisionKeywords: false)
        let visits = DirectoryVisits()
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await XMPPublicationPlanner.preflight(input,
                isCancelled: { false }, progress: { _, _ in }, resolveDirectory: { members in
                    visits.append(try XCTUnwrap(members.first).mediaPath.parent.url)
                    return []
                })
        }
        let plan = await task.value
        XCTAssertNil(plan)
        XCTAssertTrue(visits.urls.isEmpty)
    }

    private final class DirectoryVisits: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [URL] = []
        var urls: [URL] { lock.withLock { storage } }
        func append(_ url: URL) { lock.withLock { storage.append(url) } }
    }

    func testCanonicalPacketCannotClaimAnotherMediasApplicationPacket() async throws {
        let root = try temporaryDirectory("OwnershipOverlap")
        let raw = root.appendingPathComponent("IMG.NEF")
        let jpeg = root.appendingPathComponent("IMG.NEF.jpg")
        let sidecar = root.appendingPathComponent("IMG.NEF.xmp")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let original = try packet(decision: .yes, stars: .one, color: .green)
        try original.write(to: sidecar)
        let rawItem = try item(raw, decision: .yes, stars: .two)
        let jpegItem = try item(jpeg, decision: .no, stars: .five)
        let input = try XMPPublicationInput(items: [jpegItem],
            familyContextItems: [rawItem, jpegItem], profile: .universal,
            visibleDecisionKeywords: false)
        let families = try XMPSidecarResolver.resolve(members: input.members)
        let rawFamily = try XCTUnwrap(families.first { $0.members.contains { $0.mediaPath.url == raw } })
        let jpegFamily = try XCTUnwrap(families.first { $0.members.contains { $0.mediaPath.url == jpeg } })
        XCTAssertEqual(rawFamily.disposition, .publish)
        XCTAssertEqual(rawFamily.extensionQualifiedSidecars.map(\.url), [sidecar])
        XCTAssertEqual(jpegFamily.disposition, .filenameCollision)
        let resolvedPlan = await XMPPublicationPlanner.preflight(input,
            isCancelled: { false }, progress: { _, _ in })
        let plan = try XCTUnwrap(resolvedPlan)
        XCTAssertEqual(plan.count(.destinationCollision), 1)
        let result = await XMPPublicationWorker.publish(plan, cancelFlag: .init(), progress: { _, _ in })
        XCTAssertEqual(result.completed, 0)
        XCTAssertEqual(try Data(contentsOf: sidecar), original)
    }

    func testJPEGOnlyMoveKeepsRAWApplicationPacketAndOriginal() async throws {
        let root = try temporaryDirectory("OwnershipOverlapMove")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let raw = source.appendingPathComponent("IMG.NEF")
        let jpeg = source.appendingPathComponent("IMG.NEF.jpg")
        let sidecar = source.appendingPathComponent("IMG.NEF.xmp")
        let rawBytes = Data("raw".utf8)
        try rawBytes.write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let original = try packet(decision: .yes, stars: .one, color: .green)
        try original.write(to: sidecar)
        let jpegItem = try item(jpeg, decision: .no, stars: .five)
        // Even a context that omits the RAW must not claim its application packet.
        let xmp = try await prepared([jpegItem], context: [jpegItem])
        XCTAssertEqual(xmp.families.first?.category, .destinationCollision)
        let result = ExportWorker.move([jpegItem], to: destination, xmpPlan: xmp,
            journalDirectory: root.appendingPathComponent("Journals")) { _, _ in }
        XCTAssertEqual(result.movedItemIDs, [jpegItem.id])
        XCTAssertEqual(try Data(contentsOf: raw), rawBytes)
        XCTAssertEqual(try Data(contentsOf: sidecar), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("IMG.NEF.xmp").path))
    }

    func testConditionalDefaultStopsAfterManualChoiceAndResetsWithNewSheetState() {
        var choice = ExportXMPInclusionChoice()
        choice.applyRecognizedPacketCount(0)
        XCTAssertFalse(choice.isIncluded)
        choice.applyRecognizedPacketCount(2)
        XCTAssertTrue(choice.isIncluded)

        choice.setManually(false)
        choice.applyRecognizedPacketCount(4)
        XCTAssertFalse(choice.isIncluded)
        XCTAssertTrue(choice.wasManuallySet)

        var newSheet = ExportXMPInclusionChoice()
        newSheet.applyRecognizedPacketCount(1)
        XCTAssertTrue(newSheet.isIncluded)
        XCTAssertFalse(newSheet.wasManuallySet)
    }

    func testRecognizedSidecarDefaultProbeUsesResolverMatchesOnly() throws {
        let root = try temporaryDirectory("DefaultProbe")
        let media = root.appendingPathComponent("IMG_0001.NEF")
        try Data("raw".utf8).write(to: media)
        let selected = try item(media)
        try Data("unrelated".utf8).write(
            to: root.appendingPathComponent("IMG_0001-not-associated.xmp")
        )
        try Data("unrelated heavy edits".utf8).write(
            to: root.appendingPathComponent("IMG_0001-not-associated.acr")
        )

        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selected],
                familyContextItems: [selected]
            ).recognizedPacketCount,
            0
        )
        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selected],
                familyContextItems: [selected]
            ),
            XMPExportSourceInspection(
                recognizedPacketCount: 0,
                excludedACRCompanionCount: 0
            )
        )

        try packet(decision: .yes, stars: .two, color: .green).write(
            to: root.appendingPathComponent("IMG_0001.XMP")
        )
        try Data("darktable history".utf8).write(
            to: root.appendingPathComponent("IMG_0001.NEF.xmp")
        )
        try Data("Lightroom heavy edits".utf8).write(
            to: root.appendingPathComponent("IMG_0001.ACR")
        )
        try Data("qualified Lightroom heavy edits".utf8).write(
            to: root.appendingPathComponent("IMG_0001.NEF.acr")
        )
        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selected],
                familyContextItems: [selected]
            ).recognizedPacketCount,
            2
        )
        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selected],
                familyContextItems: [selected]
            ),
            XMPExportSourceInspection(
                recognizedPacketCount: 2,
                excludedACRCompanionCount: 2
            )
        )
    }

    func testSourceInspectionIgnoresUnselectedQualifiedSiblingPackets() throws {
        let root = try temporaryDirectory("SelectedProbe")
        let raw = root.appendingPathComponent("PAIR.NEF")
        let jpeg = root.appendingPathComponent("PAIR.JPG")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let selectedRAW = try item(raw)
        let unselectedJPEG = try item(jpeg)
        try Data("unselected history".utf8).write(
            to: root.appendingPathComponent("PAIR.JPG.xmp")
        )
        try Data("unselected heavy edits".utf8).write(
            to: root.appendingPathComponent("PAIR.JPG.acr")
        )

        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selectedRAW],
                familyContextItems: [selectedRAW, unselectedJPEG]
            ),
            XMPExportSourceInspection(
                recognizedPacketCount: 0,
                excludedACRCompanionCount: 0
            )
        )

        try packet(decision: .undecided, stars: nil, color: nil).write(
            to: root.appendingPathComponent("PAIR.xmp")
        )
        try Data("shared heavy edits".utf8).write(
            to: root.appendingPathComponent("PAIR.acr")
        )
        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selectedRAW],
                familyContextItems: [selectedRAW, unselectedJPEG]
            ),
            XMPExportSourceInspection(
                recognizedPacketCount: 1,
                excludedACRCompanionCount: 1
            )
        )
    }

    func testSourceInspectionCountsExistingCanonicalPacketForConflictedFamily() throws {
        let root = try temporaryDirectory("ConflictedDefaultProbe")
        let raw = root.appendingPathComponent("PAIR.NEF")
        let jpeg = root.appendingPathComponent("PAIR.JPG")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let selectedRAW = try item(raw, decision: .yes, stars: .five)
        let conflictingJPEG = try item(jpeg, decision: .no, stars: .one)

        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selectedRAW],
                familyContextItems: [selectedRAW, conflictingJPEG]
            ).recognizedPacketCount,
            0
        )

        try packet(decision: .yes, stars: .five, color: nil).write(
            to: root.appendingPathComponent("PAIR.xmp")
        )
        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [selectedRAW],
                familyContextItems: [selectedRAW, conflictingJPEG]
            ).recognizedPacketCount,
            1
        )
    }

    func testCopyWithXMPMergesDestinationAndNeverChangesSourcePackets() async throws {
        let root = try temporaryDirectory("Copy")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("COPY.NEF")
        let sidecar = source.appendingPathComponent("COPY.xmp")
        let application = source.appendingPathComponent("COPY.NEF.xmp")
        try Data("raw bytes".utf8).write(to: media)
        let sourcePacket = try fixture("universal-unknown.xmp")
        try sourcePacket.write(to: sidecar)
        let applicationPacket = Data("application-private history".utf8)
        try applicationPacket.write(to: application)
        let selected = try item(
            media,
            decision: .yes,
            stars: .five,
            color: .red
        )
        let xmp = try await XMPExportPlanner.prepare(
            selected: [selected],
            familyContextItems: [selected],
            profile: .bridge,
            visibleDecisionKeywords: true,
            allowExternalLabelReplacement: true
        )

        let result = ExportWorker.copy(
            [selected],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertTrue(result.isSuccessful)
        XCTAssertEqual(try Data(contentsOf: sidecar), sourcePacket)
        XCTAssertEqual(try Data(contentsOf: application), applicationPacket)
        let destinationPacket = try Data(
            contentsOf: destination.appendingPathComponent("COPY.xmp")
        )
        try XMPFieldMapping.verify(
            packet: destinationPacket,
            metadata: XMPPublicationMetadata(
                decision: .yes,
                stars: .five,
                colorLabel: .red,
                profile: .bridge
            )
        )
        XCTAssertEqual(
            try XMPFieldMapping.readProperty(
                namespace: "https://example.invalid/xmp/foreign/1.0/",
                path: "Untouched",
                packet: destinationPacket
            ),
            "Unknown namespace sentinel"
        )
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("COPY.NEF.xmp")),
            applicationPacket
        )
        XCTAssertEqual(result.xmpSummary?.mediaFiles, 1)
        XCTAssertEqual(result.xmpSummary?.updated, 1)
        XCTAssertEqual(result.xmpSummary?.copiedUnchanged, 1)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testGroupedSameStemCopyFailureReportsEverySelectedItem() async throws {
        let root = try temporaryDirectory("GroupedFailureCount")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let rawURL = source.appendingPathComponent("PAIR.NEF")
        let jpegURL = source.appendingPathComponent("PAIR.JPG")
        try Data("raw".utf8).write(to: rawURL)
        try Data("jpeg".utf8).write(to: jpegURL)
        let raw = try item(rawURL, decision: .yes, stars: .three)
        let jpeg = try item(jpegURL, decision: .yes, stars: .three)
        let xmp = try await prepared([raw, jpeg], context: [raw, jpeg])

        let result = ExportWorker.copy(
            [raw, jpeg],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals,
            fileCopier: { _, _ in
                throw CocoaError(.fileWriteNoPermission)
            }
        ) { _, _ in }

        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 2)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testConflictedFamilyExportsMediaAndReportsSkippedXMP() async throws {
        let root = try temporaryDirectory("ConflictPreflight")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let rawURL = source.appendingPathComponent("PAIR.NEF")
        let jpegURL = source.appendingPathComponent("PAIR.JPG")
        let sidecar = source.appendingPathComponent("PAIR.xmp")
        let applicationSidecar = source.appendingPathComponent(
            "PAIR.NEF.xmp"
        )
        try Data("raw".utf8).write(to: rawURL)
        try Data("jpeg".utf8).write(to: jpegURL)
        let originalPacket = try packet(
            decision: .yes,
            stars: .five,
            color: .red
        )
        try originalPacket.write(to: sidecar)
        let applicationPacket = Data("private processing history".utf8)
        try applicationPacket.write(to: applicationSidecar)
        let raw = try item(rawURL, decision: .yes, stars: .five)
        let jpeg = try item(jpegURL, decision: .no, stars: .one)

        let xmp = try await XMPExportPlanner.prepare(
            selected: [raw],
            familyContextItems: [raw, jpeg],
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
        XCTAssertEqual(xmp.count(.sameStemMetadataConflict), 1)
        XCTAssertEqual(xmp.existingRecognizedPacketCount, 2)
        XCTAssertEqual(xmp.applicationPacketCount, 1)

        let result = ExportWorker.copy(
            [raw],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertEqual(result.xmpSummary?.mediaFiles, 1)
        XCTAssertEqual(result.xmpSummary?.conflicts, 1)
        XCTAssertEqual(result.xmpSummary?.copiedUnchanged, 1)
        XCTAssertEqual(try Data(contentsOf: sidecar), originalPacket)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("PAIR.NEF").path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("PAIR.xmp").path
            )
        )
        XCTAssertEqual(
            try Data(
                contentsOf: destination.appendingPathComponent(
                    "PAIR.NEF.xmp"
                )
            ),
            applicationPacket
        )
    }

    func testVideoSidecarsDoNotEnableOrJoinFirstReleaseXMPExport() async throws {
        let root = try temporaryDirectory("VideoSidecar")
        let movieURL = root.appendingPathComponent("CLIP.MOV")
        try Data("movie".utf8).write(to: movieURL)
        try Data("video sidecar".utf8).write(
            to: root.appendingPathComponent("CLIP.xmp")
        )
        let movie = PhotoItem(primaryFile: PhotoFile(
            id: movieURL.lastPathComponent,
            url: movieURL,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            mediaKind: .video,
            fileSize: 5,
            scannedIdentity: try FileOperationJournal.captureIdentity(
                at: movieURL
            ),
            rating: .yes
        ))

        XCTAssertEqual(
            try XMPExportPlanner.inspectSources(
                selected: [movie],
                familyContextItems: [movie]
            ).recognizedPacketCount,
            0
        )
        let prepared = try await XMPExportPlanner.prepare(
            selected: [movie],
            familyContextItems: [movie],
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
        XCTAssertEqual(prepared.count(.unsupportedMedia), 1)
        XCTAssertEqual(prepared.existingRecognizedPacketCount, 0)
        XCTAssertEqual(prepared.applicationPacketCount, 0)
    }

    func testMoveWithoutXMPLeavesSourceSidecarUntouched() throws {
        let root = try temporaryDirectory("MoveOff")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("OFF.NEF")
        let sidecar = source.appendingPathComponent("OFF.xmp")
        try Data("raw".utf8).write(to: media)
        let originalPacket = try packet(
            decision: .no,
            stars: .one,
            color: .purple
        )
        try originalPacket.write(to: sidecar)
        let selected = try item(media)

        let result = ExportWorker.move(
            [selected],
            to: destination,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.movedItemIDs, [selected.id])
        XCTAssertEqual(try Data(contentsOf: sidecar), originalPacket)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("OFF.NEF").path
            )
        )
    }

    func testMoveWithXMPTransfersFullySelectedCanonicalPacket() async throws {
        let root = try temporaryDirectory("MoveOn")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("MOVE.NEF")
        let sidecar = source.appendingPathComponent("MOVE.xmp")
        try Data("raw".utf8).write(to: media)
        try packet(decision: .no, stars: .one, color: .yellow).write(to: sidecar)
        let selected = try item(
            media,
            decision: .yes,
            stars: .four,
            color: .blue
        )
        let xmp = try await prepared([selected], context: [selected])

        let result = ExportWorker.move(
            [selected],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.movedItemIDs, [selected.id])
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        try XMPFieldMapping.verify(
            packet: Data(contentsOf: destination.appendingPathComponent("MOVE.xmp")),
            metadata: XMPPublicationMetadata(
                decision: .yes,
                stars: .four,
                colorLabel: .blue,
                profile: .universal
            )
        )
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    func testMovingOneSameStemMemberCopiesSharedPacketAndKeepsSource() async throws {
        let root = try temporaryDirectory("SharedMove")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let raw = source.appendingPathComponent("PAIR.NEF")
        let jpeg = source.appendingPathComponent("PAIR.JPG")
        let sidecar = source.appendingPathComponent("PAIR.xmp")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let originalPacket = try packet(
            decision: .yes,
            stars: .three,
            color: .green
        )
        try originalPacket.write(to: sidecar)
        let selectedRAW = try item(
            raw,
            decision: .yes,
            stars: .five,
            color: .red
        )
        let remainingJPEG = try item(
            jpeg,
            decision: .yes,
            stars: .five,
            color: .red
        )
        let xmp = try await prepared(
            [selectedRAW],
            context: [selectedRAW, remainingJPEG]
        )

        let result = ExportWorker.move(
            [selectedRAW],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.movedItemIDs, [selectedRAW.id])
        XCTAssertEqual(try Data(contentsOf: sidecar), originalPacket)
        XCTAssertTrue(FileManager.default.fileExists(atPath: jpeg.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("PAIR.xmp").path
            )
        )
    }

    func testXMPDestinationCollisionSuffixesWholeFamilyWithoutOverwrite() async throws {
        let root = try temporaryDirectory("Collision")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("COLLIDE.NEF")
        try Data("raw".utf8).write(to: media)
        let existingDestination = Data("foreign destination".utf8)
        try existingDestination.write(
            to: destination.appendingPathComponent("COLLIDE.xmp")
        )
        let selected = try item(media, stars: .two, color: .yellow)
        let xmp = try await prepared([selected], context: [selected])

        let result = ExportWorker.copy(
            [selected],
            to: destination,
            xmpPlan: xmp,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertTrue(result.isSuccessful)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("COLLIDE.xmp")),
            existingDestination
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("COLLIDE (1).NEF").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("COLLIDE (1).xmp").path
            )
        )
    }

    func testPreparedPacketRecoveryAtStartedStagedAndCompletedCheckpoints() throws {
        for checkpoint in ["started", "staged", "completed"] {
            let root = try temporaryDirectory("Recovery-\(checkpoint)")
            let source = root.appendingPathComponent("ANCHOR.NEF")
            let destination = root.appendingPathComponent("ANCHOR.xmp")
            let journals = root.appendingPathComponent("Journals")
            try Data("anchor".utf8).write(to: source)
            let packet = Data("final prepared packet".utf8)
            let writer = try FileOperationJournal.start(
                kind: .exportCopy,
                seeds: [.init(
                    itemID: "family",
                    source: source,
                    destination: destination,
                    expectedIdentity: try FileOperationJournal.captureIdentity(at: source),
                    role: .preparedXMP,
                    preparedContentDigest: Data(SHA256.hash(data: packet))
                )],
                directory: journals
            )
            XCTAssertEqual(writer.plan.version, 4)
            let temporary = try XCTUnwrap(writer.temporaryURL(at: 0))
            try writer.mark(.started, fileAt: 0)
            try packet.write(to: temporary, options: .withoutOverwriting)
            let stagedIdentity = try FileOperationJournal.captureIdentity(at: temporary)
            if checkpoint != "started" {
                try writer.mark(
                    .staged,
                    fileAt: 0,
                    identityAt: temporary,
                    expectedIdentity: stagedIdentity,
                    includeStatusChange: false
                )
            }
            if checkpoint == "completed" {
                try DurableFileIO.atomicExclusiveRename(
                    from: temporary,
                    to: destination
                )
                let completedIdentity = try FileOperationJournal.captureIdentity(
                    at: destination
                )
                try writer.mark(
                    .completed,
                    fileAt: 0,
                    identityAt: destination,
                    expectedIdentity: completedIdentity,
                    includeStatusChange: false
                )
            }
            XCTAssertTrue(FileOperationJournal.finalize(
                writer,
                operationIsConsistent: false
            ))

            let report = FileOperationJournal.recoverPendingOperations(
                directory: journals
            )
            XCTAssertEqual(report.unresolvedOperations, 0, checkpoint)
            XCTAssertEqual(try Data(contentsOf: destination), packet, checkpoint)
            XCTAssertFalse(
                FileOperationJournal.hasPendingOperations(directory: journals),
                checkpoint
            )
        }
    }

    func testRetiredPacketRecoveryRollsBackIncompleteFamilyAndCommitsCompleteFamily() throws {
        for retirementCompleted in [false, true] {
            let label = retirementCompleted ? "complete" : "staged"
            let root = try temporaryDirectory("Retirement-\(label)")
            let sourceMedia = root.appendingPathComponent("MOVE.NEF")
            let sourceXMP = root.appendingPathComponent("MOVE.xmp")
            let destinationMedia = root.appendingPathComponent("DONE.NEF")
            let holdingXMP = root.appendingPathComponent(".retired-xmp")
            let journals = root.appendingPathComponent("Journals")
            try Data("media".utf8).write(to: sourceMedia)
            let xmpBytes = Data("source packet preserved at destination".utf8)
            try xmpBytes.write(to: sourceXMP)
            let writer = try FileOperationJournal.start(
                kind: .exportMove,
                seeds: [
                    .init(
                        itemID: "family",
                        source: sourceMedia,
                        destination: destinationMedia,
                        expectedIdentity: try FileOperationJournal.captureIdentity(
                            at: sourceMedia
                        )
                    ),
                    .init(
                        itemID: "family",
                        source: sourceXMP,
                        destination: holdingXMP,
                        expectedIdentity: try FileOperationJournal.captureIdentity(
                            at: sourceXMP
                        ),
                        role: .retiredXMPSource,
                        expectedSourceDigest: Data(SHA256.hash(data: xmpBytes))
                    ),
                ],
                directory: journals
            )

            try moveThroughCompletedCheckpoint(
                writer: writer,
                index: 0,
                source: sourceMedia,
                destination: destinationMedia
            )

            try writer.mark(.started, fileAt: 1)
            let xmpTemporary = try XCTUnwrap(writer.temporaryURL(at: 1))
            try DurableFileIO.atomicExclusiveRename(
                from: sourceXMP,
                to: xmpTemporary
            )
            let stagedIdentity = try FileOperationJournal.captureIdentity(
                at: xmpTemporary
            )
            try writer.mark(
                .staged,
                fileAt: 1,
                identityAt: xmpTemporary,
                expectedIdentity: stagedIdentity
            )
            if retirementCompleted {
                try DurableFileIO.atomicExclusiveRename(
                    from: xmpTemporary,
                    to: holdingXMP
                )
                let completedIdentity = try FileOperationJournal.captureIdentity(
                    at: holdingXMP
                )
                try writer.mark(
                    .completed,
                    fileAt: 1,
                    identityAt: holdingXMP,
                    expectedIdentity: completedIdentity
                )
            }
            XCTAssertTrue(FileOperationJournal.finalize(
                writer,
                operationIsConsistent: false
            ))

            let report = FileOperationJournal.recoverPendingOperations(
                directory: journals
            )
            XCTAssertEqual(report.unresolvedOperations, 0, label)
            if retirementCompleted {
                XCTAssertTrue(FileManager.default.fileExists(atPath: destinationMedia.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: sourceMedia.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: sourceXMP.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: holdingXMP.path))
            } else {
                XCTAssertTrue(FileManager.default.fileExists(atPath: sourceMedia.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: destinationMedia.path))
                XCTAssertEqual(try Data(contentsOf: sourceXMP), xmpBytes)
                XCTAssertFalse(FileManager.default.fileExists(atPath: xmpTemporary.path))
            }
        }
    }

    func testIncompleteMoveRollsBackCompletedPreparedPacketBeforeRetirement() throws {
        let root = try temporaryDirectory("PreparedMoveRollback")
        let sourceMedia = root.appendingPathComponent("SOURCE.NEF")
        let sourceXMP = root.appendingPathComponent("SOURCE.xmp")
        let destinationMedia = root.appendingPathComponent("DEST.NEF")
        let destinationXMP = root.appendingPathComponent("DEST.xmp")
        let holdingXMP = root.appendingPathComponent(".retired-xmp")
        let journals = root.appendingPathComponent("Journals")
        try Data("media".utf8).write(to: sourceMedia)
        let originalPacket = Data("original packet".utf8)
        let finalPacket = Data("merged destination packet".utf8)
        try originalPacket.write(to: sourceXMP)
        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: [
                .init(
                    itemID: "family",
                    source: sourceMedia,
                    destination: destinationMedia,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: sourceMedia
                    )
                ),
                .init(
                    itemID: "family",
                    source: sourceXMP,
                    destination: destinationXMP,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: sourceXMP
                    ),
                    role: .preparedXMP,
                    expectedSourceDigest: Data(SHA256.hash(data: originalPacket)),
                    preparedContentDigest: Data(SHA256.hash(data: finalPacket))
                ),
                .init(
                    itemID: "family",
                    source: sourceXMP,
                    destination: holdingXMP,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: sourceXMP
                    ),
                    role: .retiredXMPSource,
                    expectedSourceDigest: Data(SHA256.hash(data: originalPacket))
                ),
            ],
            directory: journals
        )
        try moveThroughCompletedCheckpoint(
            writer: writer,
            index: 0,
            source: sourceMedia,
            destination: destinationMedia
        )
        let preparedTemporary = try XCTUnwrap(writer.temporaryURL(at: 1))
        try writer.mark(.started, fileAt: 1)
        try finalPacket.write(to: preparedTemporary, options: .withoutOverwriting)
        let stagedIdentity = try FileOperationJournal.captureIdentity(
            at: preparedTemporary
        )
        try writer.mark(
            .staged,
            fileAt: 1,
            identityAt: preparedTemporary,
            expectedIdentity: stagedIdentity,
            includeStatusChange: false
        )
        try DurableFileIO.atomicExclusiveRename(
            from: preparedTemporary,
            to: destinationXMP
        )
        let completedIdentity = try FileOperationJournal.captureIdentity(
            at: destinationXMP
        )
        try writer.mark(
            .completed,
            fileAt: 1,
            identityAt: destinationXMP,
            expectedIdentity: completedIdentity,
            includeStatusChange: false
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceMedia.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationMedia.path))
        XCTAssertEqual(try Data(contentsOf: sourceXMP), originalPacket)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationXMP.path))
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: journals))
    }

    private func prepared(
        _ selected: [PhotoItem],
        context: [PhotoItem]
    ) async throws -> XMPExportPreparedPlan {
        try await XMPExportPlanner.prepare(
            selected: selected,
            familyContextItems: context,
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
    }

    private func moveThroughCompletedCheckpoint(
        writer: FileOperationJournal.Writer,
        index: Int,
        source: URL,
        destination: URL
    ) throws {
        try writer.mark(.started, fileAt: index)
        let temporary = try XCTUnwrap(writer.temporaryURL(at: index))
        try DurableFileIO.atomicExclusiveRename(from: source, to: temporary)
        let stagedIdentity = try FileOperationJournal.captureIdentity(at: temporary)
        try writer.mark(
            .staged,
            fileAt: index,
            identityAt: temporary,
            expectedIdentity: stagedIdentity
        )
        try DurableFileIO.atomicExclusiveRename(
            from: temporary,
            to: destination
        )
        let completedIdentity = try FileOperationJournal.captureIdentity(
            at: destination
        )
        try writer.mark(
            .completed,
            fileAt: index,
            identityAt: destination,
            expectedIdentity: completedIdentity
        )
    }

    private func item(
        _ url: URL,
        decision: Rating = .yes,
        stars: StarRating? = nil,
        color: PhotoColorLabel? = nil
    ) throws -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: url.lastPathComponent,
            url: url,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: Int64((try? Data(contentsOf: url).count) ?? 0),
            scannedIdentity: try FileOperationJournal.captureIdentity(at: url),
            rating: decision,
            starRating: stars,
            colorLabel: color
        ))
    }

    private func packet(
        decision: Rating,
        stars: StarRating?,
        color: PhotoColorLabel?
    ) throws -> Data {
        try XMPFieldMapping.merge(
            packet: nil,
            metadata: XMPPublicationMetadata(
                decision: decision,
                stars: stars,
                colorLabel: color,
                profile: .universal
            )
        )
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "louppe-xmp-phase7-\(name)-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: false
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func directory(_ name: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: false
        )
        return url
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: repositoryRoot.appendingPathComponent("Tests/Fixtures/XMP/\(name)"))
    }

    /// The resolver indexes the whole listing once instead of rescanning it
    /// per family. Every family must still adopt exactly its own packet and
    /// never a same-directory neighbour's.
    func testEveryFamilyInOneDirectoryResolvesItsOwnExistingPacket() throws {
        let root = try temporaryDirectory("ResolverIndex")
        var members: [XMPStemFamilyMember] = []
        let familyCount = 24
        for index in 0..<familyCount {
            let stem = String(format: "IMG_%04d", index)
            let media = root.appendingPathComponent("\(stem).NEF")
            try Data("raw \(index)".utf8).write(to: media)
            try Data("packet \(index)".utf8).write(
                to: root.appendingPathComponent("\(stem).xmp")
            )
            members.append(try XMPStemFamilyMember(
                mediaURL: media,
                metadata: metadata()
            ))
        }
        // One neighbour also carries an application-private packet and a
        // heavy-edit companion, so the index's partitioning is exercised.
        try Data("darktable history".utf8).write(
            to: root.appendingPathComponent("IMG_0000.NEF.xmp")
        )
        try Data("heavy edits".utf8).write(
            to: root.appendingPathComponent("IMG_0000.acr")
        )

        let families = try XMPSidecarResolver.resolve(members: members)

        XCTAssertEqual(families.count, familyCount)
        for family in families {
            let stem = (family.members[0].mediaPath.url.lastPathComponent
                as NSString).deletingPathExtension
            XCTAssertEqual(family.disposition, .publish)
            XCTAssertEqual(
                family.canonicalSidecar?.url.lastPathComponent,
                "\(stem).xmp"
            )
            let expectedQualified = stem == "IMG_0000"
                ? ["IMG_0000.NEF.xmp"]
                : []
            XCTAssertEqual(
                family.extensionQualifiedSidecars.map(\.url.lastPathComponent),
                expectedQualified
            )
            XCTAssertEqual(
                family.excludedACRCompanions.map(\.url.lastPathComponent),
                stem == "IMG_0000" ? ["IMG_0000.acr"] : []
            )
        }
    }

    /// The media of this item reached the destination with durable completed
    /// checkpoints, so its ids must be reported even when the old source
    /// packet could not be retired. Withholding them would leave the session
    /// holding photos whose files are gone from the source folder.
    func testMoveReportsMovedPhotosWhenOnlySidecarRetirementFails() async throws {
        let root = try temporaryDirectory("RetirementFailure")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("RETIRE.NEF")
        let sidecar = source.appendingPathComponent("RETIRE.xmp")
        try Data("raw".utf8).write(to: media)
        try packet(decision: .no, stars: .one, color: .yellow).write(to: sidecar)
        let selected = try item(media, stars: .four, color: .blue)
        let plan = try await XMPExportPlanner.prepare(
            selected: [selected],
            familyContextItems: [selected],
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: source.path
            )
        }

        // The retirement rename and its quarantine both live beside the old
        // source packet, and the final progress callback lands after every
        // file has a completed checkpoint but before the cleanup runs.
        let result = ExportWorker.move(
            [selected],
            to: destination,
            xmpPlan: plan,
            journalDirectory: journals
        ) { done, total in
            guard done == total else { return }
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o500],
                ofItemAtPath: source.path
            )
        }

        XCTAssertEqual(result.movedItemIDs, [selected.id])
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertTrue(result.requiresRecovery)
        XCTAssertEqual(result.inconsistentPhotos, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("RETIRE.NEF").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("RETIRE.xmp").path
        ))
    }

    /// A pair matched across subfolders belongs to one sidecar family per
    /// directory, and one collision suffix cannot name a shared packet for
    /// two of them. Preflight must exclude both packets explicitly so the
    /// confirmed plan is exactly the plan the worker receives.
    func testPairSplitAcrossSubfoldersIsSkippedDuringPreflight() async throws {
        let root = try temporaryDirectory("SplitFamily")
        let rawFolder = try directory("RAW", in: root)
        let jpegFolder = try directory("JPEG", in: root)
        let destination = try directory("Destination", in: root)
        let raw = rawFolder.appendingPathComponent("SPLIT.NEF")
        let jpeg = jpegFolder.appendingPathComponent("SPLIT.JPG")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let paired = PhotoItem(
            primaryFile: try file(raw, stars: .three, color: .green),
            pairedFile: try file(jpeg, stars: .three, color: .green)
        )
        let xmp = try await XMPExportPlanner.prepare(
            selected: [paired],
            familyContextItems: [paired],
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
        XCTAssertEqual(xmp.families.count, 2)
        XCTAssertEqual(xmp.count(.crossFolderPair), 2)
        XCTAssertEqual(xmp.issueFamilies.count, 2)
        XCTAssertTrue(xmp.familyByMediaPath.isEmpty)

        let plan = try ExportWorker.makePlan(
            for: [paired],
            in: destination,
            xmpPlan: xmp,
            mode: .copy
        )

        XCTAssertEqual(plan.unplannedSidecarFamilyCount, 0)
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertEqual(
            plan.items[0].files.map(\.role),
            [.media, .media]
        )
    }

    /// Confirmation freezes destination names as well as XMP bytes. If a
    /// different process claims one of those names before Start, the worker
    /// must fail safely instead of silently executing a newly suffixed plan.
    func testPreparedCopyPlanIsThePlanExecutedAfterConfirmation() async throws {
        let root = try temporaryDirectory("ImmutableDestinationPlan")
        let source = try directory("Source", in: root)
        let destination = try directory("Destination", in: root)
        let journals = root.appendingPathComponent("Journals")
        let media = source.appendingPathComponent("FROZEN.NEF")
        try Data("original media".utf8).write(to: media)
        let selected = try item(media, stars: .four, color: .blue)
        let xmp = try await XMPExportPlanner.prepare(
            selected: [selected],
            familyContextItems: [selected],
            profile: .universal,
            visibleDecisionKeywords: false,
            allowExternalLabelReplacement: false
        )
        let preparedPlan = try ExportWorker.makePlan(
            for: [selected],
            in: destination,
            xmpPlan: xmp,
            mode: .copy
        )
        let mediaTarget = try XCTUnwrap(
            preparedPlan.items[0].files.first(where: { $0.role == .media })
        ).target
        let lateContents = Data("late external file".utf8)
        try lateContents.write(to: mediaTarget)

        let result = ExportWorker.copy(
            [selected],
            to: destination,
            xmpPlan: xmp,
            preparedPlan: preparedPlan,
            journalDirectory: journals
        ) { _, _ in }

        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(try Data(contentsOf: mediaTarget), lateContents)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: destination,
                includingPropertiesForKeys: nil
            ).map(\.lastPathComponent).sorted(),
            [mediaTarget.lastPathComponent]
        )
        XCTAssertEqual(try Data(contentsOf: media), Data("original media".utf8))
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(directory: journals)
        )
    }

    /// A completed Move must leave the live session even when a later journal
    /// cleanup still needs attention. Recovery can remain nonmodal for review,
    /// so waiting for its rescan would leave a missing original on screen.
    @MainActor
    func testCompletedMoveLeavesSessionBeforeRecoveryFinishes() throws {
        let root = try temporaryDirectory("MoveRecoverySession")
        let journals = try directory("Journals", in: root)
        let firstURL = root.appendingPathComponent("FIRST.NEF")
        let secondURL = root.appendingPathComponent("SECOND.NEF")
        try Data("first".utf8).write(to: firstURL)
        try Data("second".utf8).write(to: secondURL)
        let first = try item(firstURL)
        let second = try item(secondURL)
        let store = SessionStore(
            operationJournalDirectory: journals,
            automaticallyRecoversInterruptedOperations: false
        )
        store.items = [first, second]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()

        XCTAssertTrue(store.exportWillStart(mode: .move))
        store.finishExport(
            mode: .move,
            movedIDs: [first.id],
            requiresRecovery: true,
            interruptionMessage: "Old XMP cleanup is still pending"
        )

        XCTAssertEqual(store.items.map(\.id), [second.id])
        XCTAssertEqual(store.currentItem?.id, second.id)
    }

    /// SessionStore's mutation boundary already rejects duplicate rows. The
    /// sheet that presents them must not trap before it can.
    @MainActor
    func testConflictResolverToleratesDuplicateConflictIdentifiers() async throws {
        let root = try temporaryDirectory("DuplicateRows")
        let raw = root.appendingPathComponent("DUP.NEF")
        let jpeg = root.appendingPathComponent("DUP.JPG")
        try Data("raw".utf8).write(to: raw)
        try Data("jpeg".utf8).write(to: jpeg)
        let rawItem = PhotoItem(
            primaryFile: try file(raw, decision: .yes, stars: .five, color: .green)
        )
        let jpegItem = PhotoItem(
            primaryFile: try file(jpeg, decision: .no, stars: .two, color: .red)
        )
        let input = try XMPPublicationInput(
            items: [rawItem],
            familyContextItems: [rawItem, jpegItem],
            sessionGeneration: 1,
            profile: .captureOne,
            visibleDecisionKeywords: true
        )
        let preflight = await XMPPublicationPlanner.preflight(
            input,
            isCancelled: { false },
            progress: { _, _ in }
        )
        let conflict = try XCTUnwrap(
            try XCTUnwrap(preflight).resolvableSameStemConflicts.first
        )

        var applied: [XMPConflictResolutionRequest] = []
        let view = XMPConflictResolverView(
            conflicts: [conflict, conflict],
            onCancel: {},
            onApply: { applied = $0 }
        )

        XCTAssertEqual(view.conflicts.count, 2)
        XCTAssertTrue(applied.isEmpty)
    }

    // MARK: - Helpers

    private func metadata() -> XMPPublicationMetadata {
        XMPPublicationMetadata(
            decision: .yes,
            stars: .three,
            colorLabel: .green,
            profile: .universal
        )
    }

    private func file(
        _ url: URL,
        decision: Rating = .yes,
        stars: StarRating? = nil,
        color: PhotoColorLabel? = nil
    ) throws -> PhotoFile {
        PhotoFile(
            id: url.lastPathComponent,
            url: url,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: Int64((try? Data(contentsOf: url).count) ?? 0),
            scannedIdentity: try FileOperationJournal.captureIdentity(at: url),
            rating: decision,
            starRating: stars,
            colorLabel: color
        )
    }

    @MainActor
    func testFailureIsNotAnEmptyInspectionAndPreservesAutomaticInclusion() {
        let state = ExportXMPInspectionState()
        state.complete(.success(.init(recognizedPacketCount: 2, excludedACRCompanionCount: 1)))
        XCTAssertTrue(state.inclusionChoice.isIncluded)
        state.begin()
        state.complete(.failure(CocoaError(.fileReadNoPermission)))
        XCTAssertEqual(state.status, .failed)
        XCTAssertNil(state.inspection, "Failure must never become a successful zero-sidecar result")
        XCTAssertTrue(state.inclusionChoice.isIncluded)
        XCTAssertFalse(state.inclusionChoice.wasManuallySet)
        state.begin()
        state.complete(.success(.init(recognizedPacketCount: 0, excludedACRCompanionCount: 0)))
        XCTAssertEqual(state.inspection?.recognizedPacketCount, 0)
        XCTAssertFalse(state.inclusionChoice.isIncluded, "Only a successful empty check changes the default")
    }

    @MainActor
    func testFailureAndRetryPreserveManualChoice() {
        for included in [false, true] {
            let state = ExportXMPInspectionState()
            state.inclusionChoice.setManually(included)
            state.begin()
            state.complete(.failure(CocoaError(.fileReadNoPermission)))
            XCTAssertEqual(state.inclusionChoice.isIncluded, included)
            state.begin()
            state.complete(.success(.init(recognizedPacketCount: included ? 0 : 3, excludedACRCompanionCount: 0)))
            XCTAssertEqual(state.inclusionChoice.isIncluded, included)
        }
    }

    @MainActor
    func testCancellationDoesNotShowFailureOrChangeInclusion() {
        let state = ExportXMPInspectionState()
        state.complete(.success(.init(recognizedPacketCount: 1, excludedACRCompanionCount: 0)))
        state.begin()
        state.complete(.failure(CancellationError()))
        XCTAssertEqual(state.status, .idle)
        XCTAssertNil(state.inspection)
        XCTAssertTrue(state.inclusionChoice.isIncluded)
    }

    @MainActor
    func testTryAgainRunsTheInjectedInspectorAgain() async throws {
        let counter = InspectorCounter()
        let state = ExportXMPInspectionState { _, _ in
            if counter.next() == 1 { throw CocoaError(.fileReadNoPermission) }
            return .init(recognizedPacketCount: 0, excludedACRCompanionCount: 0)
        }
        state.inspect(selected: [], familyContextItems: [])
        try await wait { state.status == .failed }
        XCTAssertNil(state.inspection)
        XCTAssertEqual(counter.calls, 1)
        // This is the action passed directly to the failure row's Try Again button.
        state.retry()
        try await wait { state.inspection != nil }
        XCTAssertEqual(counter.calls, 2)
        XCTAssertEqual(state.inspection?.recognizedPacketCount, 0)
        state.cancel()
    }

    @MainActor
    func testSupersededFailureCannotReplaceTheNewInspection() async throws {
        let counter = InspectorCounter()
        let release = DispatchSemaphore(value: 0)
        let state = ExportXMPInspectionState { _, _ in
            let call = counter.next()
            defer { counter.finish() }
            if call == 1 {
                release.wait()
                throw CocoaError(.fileReadNoPermission)
            }
            return .init(recognizedPacketCount: 2, excludedACRCompanionCount: 0)
        }
        defer { release.signal(); state.cancel() }
        state.inspect(selected: [], familyContextItems: [])
        try await wait { counter.calls == 1 }
        state.inspect(selected: [], familyContextItems: [])
        try await wait { state.inspection?.recognizedPacketCount == 2 }
        release.signal()
        try await wait { counter.finished == 2 }
        await Task.yield()
        XCTAssertEqual(state.inspection?.recognizedPacketCount, 2)
        XCTAssertTrue(state.inclusionChoice.isIncluded)
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    private final class InspectorCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var completed = 0
        var finished: Int { lock.withLock { completed } }
        func finish() { lock.withLock { completed += 1 } }
        var calls: Int { lock.withLock { count } }
        func next() -> Int { lock.withLock { count += 1; return count } }
    }
}

private extension ExportWorker.CopyResult {
    var isSuccessful: Bool {
        copiedFiles > 0
            && failedPhotos == 0
            && inconsistentPhotos == 0
            && !journalFailure
            && !requiresRecovery
    }
}
