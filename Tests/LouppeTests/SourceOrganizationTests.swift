import Foundation
import XCTest
@testable import Louppe

final class SourceOrganizationTests: XCTestCase {
    func testReproduceNoXMPOrganizationBlockedByHiddenSameStemMedia() throws {
        let fixture = try makeFixture(named: "NoXMPHiddenSibling")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("IMG_1.NEF", under: fixture.photos)
        let hidden = try mediaFile("IMG_1.JPG", under: fixture.photos)
        try (hidden as NSURL).setResourceValue(true, forKey: .isHiddenKey)
        var scanned = try FolderScanner.scan(fixture.photos) { _ in }
        XCTAssertEqual(scanned.map(\.id), ["IMG_1.NEF"], "The real scanner must exclude the hidden owner")
        let index = try XCTUnwrap(scanned.firstIndex { $0.id == "IMG_1.NEF" })
        XCTAssertEqual(scanned[index].primaryURL.resolvingSymlinksInPath(), raw.resolvingSymlinksInPath())
        scanned[index].rating = .yes
        let result = try SourceOrganizationPlanner.makePlan(sourceFolder: fixture.photos,
            selectedItems: [scanned[index]], familyContextItems: scanned,
            configuration: configuration(levels: [.decision]), knownOriginFolderPathBytesByFileID: [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photos.appendingPathComponent("IMG_1.xmp").path))
        XCTAssertTrue(result.collisions.isEmpty, "Organize without XMP should not be blocked by hidden same-stem media")
        let moved = SourceOrganizationWorker.organize(result, journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(moved.failedItems, 0)
        XCTAssertEqual(moved.movedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: hidden), Data("IMG_1.JPG".utf8))
        XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent("Organized/Yes/IMG_1.NEF")), Data("IMG_1.NEF".utf8))
    }

    func testReproduceNoXMPOrganizationBlockedByNestedStemMedia() throws {
        let fixture = try makeFixture(named: "NoXMPNestedStem")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("IMG.NEF", under: fixture.photos)
        let jpeg = try mediaFile("IMG.NEF.jpg", under: fixture.photos)
        let selected = [makeItem(id: "IMG.NEF", url: raw, rating: .yes),
                        makeItem(id: "IMG.NEF.jpg", url: jpeg, rating: .yes)]
        let result = try plan(fixture: fixture, selected: selected, levels: [.decision])
        XCTAssertTrue(result.collisions.isEmpty, "Moving unchanged media names without XMP cannot create ambiguous XMP names")
        let moved = SourceOrganizationWorker.organize(result, journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(moved.failedItems, 0)
        XCTAssertEqual(moved.movedFiles, 2)
        for name in ["IMG.NEF", "IMG.NEF.jpg"] {
            XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent("Organized/Yes/\(name)")), Data(name.utf8))
        }
    }

    func testOrganizationMovesSharedQualifiedPacketWithAllUnchangedOwnersAndUndo() throws {
        let fixture = try makeFixture(named: "SharedQualifiedPacket")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let names = ["IMG.NEF", "IMG.NEF.jpg", "IMG.NEF.xmp", "IMG.xmp"]
        for name in names { _ = try mediaFile(name, under: fixture.photos) }
        let items = ["IMG.NEF", "IMG.NEF.jpg"].map {
            makeItem(id: $0, url: fixture.photos.appendingPathComponent($0), rating: .yes)
        }
        let target = try directory("Organized/Yes", under: fixture.photos)
        let unrelated = try mediaFile("UNRELATED.xmp", under: target)
        let prepared = try plan(fixture: fixture, selected: items, levels: [.decision])
        XCTAssertTrue(prepared.canExecute, prepared.collisions.map(\.message).joined(separator: " | "))
        guard prepared.canExecute else { return }
        XCTAssertEqual(prepared.sidecarFileCount, 2)
        XCTAssertEqual(prepared.workerPlan.items.count, 1, "Every owner and its packet must roll back together")
        XCTAssertEqual(prepared.mappings.count, 4, "The shared packet must be scheduled only once")
        let moved = SourceOrganizationWorker.organize(prepared, journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(moved.failedItems, 0, moved.failureMessage ?? "")
        XCTAssertFalse(moved.requiresRecovery)
        XCTAssertEqual(moved.movedFiles, 4)
        for name in names {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photos.appendingPathComponent(name).path))
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(name)), Data(name.utf8))
        }
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("UNRELATED.xmp".utf8))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: target.path)), Set(names + ["UNRELATED.xmp"]))
        let undo = SourceOrganizationWorker.undo(try XCTUnwrap(moved.undoRecord), currentItems: [],
            journalDirectory: fixture.journals) { _, _ in }
        XCTAssertEqual(undo.failedItems, 0, undo.failureMessage ?? "")
        XCTAssertFalse(undo.requiresRecovery)
        XCTAssertEqual(undo.movedFiles, 4)
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent(name)), Data(name.utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(name).path))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["UNRELATED.xmp"])
    }

    func testSharedQualifiedPacketRefusesSeparatedRenamedOrUnreviewedOwners() throws {
        for variant in ["rawOnly", "jpegOnly", "splitTargets", "hidden", "rename", "organizeRename", "occupiedTarget"] {
            let fixture = try makeFixture(named: "SharedQualified-\(variant)")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let raw = try mediaFile("IMG.NEF", under: fixture.photos)
            let jpeg = try mediaFile("IMG.NEF.jpg", under: fixture.photos)
            let packet = try mediaFile("IMG.NEF.xmp", under: fixture.photos)
            let rawItem = makeItem(id: "IMG.NEF", url: raw, rating: .yes)
            let jpegItem = makeItem(id: "IMG.NEF.jpg", url: jpeg,
                rating: variant == "splitTargets" ? .no : .yes)
            var context = [rawItem, jpegItem]
            var selected = context
            var config = configuration(levels: [.decision])
            switch variant {
            case "rawOnly": selected = [rawItem]
            case "jpegOnly": selected = [jpegItem]
            case "hidden":
                try (jpeg as NSURL).setResourceValue(true, forKey: .isHiddenKey)
                context = [rawItem]
                selected = context
            case "rename": config = FileRenamingPlanner.sourceConfiguration(customBaseName: "New")
            case "organizeRename": config.fileNaming = .customBaseName("New")
            case "occupiedTarget":
                let target = try directory("Organized/Yes", under: fixture.photos)
                try Data("foreign packet".utf8).write(to: target.appendingPathComponent("IMG.NEF.xmp"))
            default: break
            }
            let prepared = try SourceOrganizationPlanner.makePlan(sourceFolder: fixture.photos,
                selectedItems: selected, familyContextItems: context, configuration: config,
                knownOriginFolderPathBytesByFileID: [:])
            XCTAssertFalse(prepared.canExecute, variant)
            XCTAssertFalse(prepared.collisions.isEmpty, variant)
            for url in [raw, jpeg, packet] {
                XCTAssertEqual(try Data(contentsOf: url), Data(url.lastPathComponent.utf8), variant)
            }
            if variant == "occupiedTarget" {
                XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent("Organized/Yes/IMG.NEF.xmp")), Data("foreign packet".utf8))
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.photos.appendingPathComponent("Organized").path), variant)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journals.path), variant)
        }
    }

    func testRenamePreservingOriginalNamesLeavesSharedQualifiedPacketUntouched() throws {
        let fixture = try makeFixture(named: "SharedQualifiedUnchangedRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let names = ["IMG.NEF", "IMG.NEF.jpg", "IMG.NEF.xmp"]
        for name in names { _ = try mediaFile(name, under: fixture.photos) }
        let items = names.prefix(2).map {
            makeItem(id: $0, url: fixture.photos.appendingPathComponent($0))
        }
        let prepared = try SourceOrganizationPlanner.makePlan(sourceFolder: fixture.photos,
            selectedItems: items, familyContextItems: items,
            configuration: FileRenamingPlanner.sourceConfiguration(metadata: .init(parts: [
                .init(kind: .originalName, isEnabled: true)
            ])), knownOriginFolderPathBytesByFileID: [:])
        XCTAssertTrue(prepared.collisions.isEmpty, prepared.collisions.map(\.message).joined(separator: " | "))
        XCTAssertEqual(prepared.movingFileCount, 0)
        XCTAssertFalse(prepared.canExecute, "An unchanged Rename has no work to execute")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent(name)), Data(name.utf8))
        }
    }

    func testSharedQualifiedTransferExceptionDoesNotPermitPublication() throws {
        let fixture = try makeFixture(named: "SharedQualifiedPublication")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("IMG.NEF", under: fixture.photos)
        let jpeg = try mediaFile("IMG.NEF.jpg", under: fixture.photos)
        let packet = try mediaFile("IMG.NEF.xmp", under: fixture.photos)
        let members = try [raw, jpeg].map {
            try XMPStemFamilyMember(mediaURL: $0,
                metadata: .init(decision: .yes, stars: .five, colorLabel: .red, profile: .universal))
        }
        let targets = try Dictionary(uniqueKeysWithValues: [raw, jpeg].map {
            (try XMPExactFileSystemPath(url: $0), try XMPExactFileSystemPath(url: $0))
        })
        let families = try XMPSidecarResolver.resolve(members: members, transferTargets: targets)
        let nested = try XCTUnwrap(families.first { $0.members.first?.mediaPath.url == jpeg })
        XCTAssertEqual(nested.disposition, .filenameCollision)
        XCTAssertEqual(try Data(contentsOf: packet), Data("IMG.NEF.xmp".utf8))
    }

    func testPlannerAndWorkerCannotAdoptPacketAppearingAfterPlan() throws {
        for rename in [false, true] {
            for packetName in ["IMG.xmp", "IMG.NEF.xmp"] {
                let fixture = try makeFixture(named: "LateSharedXMP")
                defer { try? FileManager.default.removeItem(at: fixture.root) }
                let raw = try mediaFile("IMG.NEF", under: fixture.photos)
                let hiddenName = packetName == "IMG.xmp" ? "IMG.JPG" : "IMG.NEF.jpg"
                let hidden = try mediaFile(hiddenName, under: fixture.photos)
                try (hidden as NSURL).setResourceValue(true, forKey: .isHiddenKey)
                let scanned = try FolderScanner.scan(fixture.photos) { _ in }
                XCTAssertEqual(scanned.map(\.id), ["IMG.NEF"])
                let prepared = try SourceOrganizationPlanner.makePlan(sourceFolder: fixture.photos,
                    selectedItems: scanned, familyContextItems: scanned,
                    configuration: rename
                        ? FileRenamingPlanner.sourceConfiguration(customBaseName: "New")
                        : configuration(levels: [.decision]), knownOriginFolderPathBytesByFileID: [:])
                XCTAssertTrue(prepared.canExecute, prepared.collisions.map(\.message).joined(separator: " | "))
                XCTAssertEqual(prepared.sidecarFileCount, 0)
                XCTAssertTrue(prepared.workerPlan.items.flatMap(\.files).allSatisfy { $0.role == .media })
                let packet = fixture.photos.appendingPathComponent(packetName)
                let packetBytes = Data("new shared editor packet".utf8)
                try packetBytes.write(to: packet)
                let packetIdentity = try FileOperationJournal.captureIdentity(at: packet)
                let hiddenIdentity = try FileOperationJournal.captureIdentity(at: hidden)

                let moved = SourceOrganizationWorker.organize(prepared, journalDirectory: fixture.journals) { _, _ in }
                XCTAssertEqual(moved.failedItems, 0, moved.failureMessage ?? "")
                XCTAssertFalse(moved.requiresRecovery)
                XCTAssertEqual(moved.movedFiles, 1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
                let target = try XCTUnwrap(prepared.mappings.first { $0.isMedia }?.destination)
                XCTAssertEqual(try Data(contentsOf: target), Data("IMG.NEF".utf8))
                XCTAssertEqual(try Data(contentsOf: packet), packetBytes)
                XCTAssertEqual(try FileOperationJournal.captureIdentity(at: packet), packetIdentity)
                XCTAssertEqual(try Data(contentsOf: hidden), Data(hiddenName.utf8))
                XCTAssertEqual(try FileOperationJournal.captureIdentity(at: hidden), hiddenIdentity)
                let sourceNames = try FileManager.default.contentsOfDirectory(atPath: fixture.photos.path)
                XCTAssertEqual(Set(sourceNames), Set([hiddenName, packetName, rename ? "New.NEF" : "Organized"]))
                if !rename {
                    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path), ["IMG.NEF"])
                }
                XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
            }
        }
    }

    func testOrganizationTransfersOnlyPacketsWhoseOwnersMove() throws {
        for packetName in ["IMG.xmp", "IMG.NEF.xmp"] {
            let fixture = try makeFixture(named: "NestedStemWithXMP")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let raw = try mediaFile("IMG.NEF", under: fixture.photos)
            let jpeg = try mediaFile("IMG.NEF.jpg", under: fixture.photos)
            // The nested JPEG cannot own IMG.xmp, but shares IMG.NEF.xmp.
            try (jpeg as NSURL).setResourceValue(true, forKey: .isHiddenKey)
            let packet = fixture.photos.appendingPathComponent(packetName)
            let bytes = Data("editor metadata".utf8)
            try bytes.write(to: packet)
            let selected = makeItem(id: "IMG.NEF", url: raw, rating: .yes)
            let prepared = try plan(fixture: fixture, selected: [selected], levels: [.decision])
            if packetName == "IMG.NEF.xmp" {
                XCTAssertFalse(prepared.canExecute)
                XCTAssertTrue(prepared.collisions.contains {
                    $0.message == L10n.text("This media family has ambiguous XMP filenames.")
                })
            } else {
                XCTAssertTrue(prepared.canExecute)
                XCTAssertEqual(prepared.sidecarFileCount, 1)
                let result = SourceOrganizationWorker.organize(prepared, journalDirectory: fixture.journals) { _, _ in }
                XCTAssertEqual(result.failedItems, 0)
                XCTAssertEqual(result.movedFiles, 2)
                XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent("Organized/Yes/IMG.xmp")), bytes)
            }
            XCTAssertEqual(try Data(contentsOf: jpeg), Data("IMG.NEF.jpg".utf8))
        }
    }

    func testHiddenSameStemOwnerStillBlocksSharedCanonicalTransfer() throws {
        let fixture = try makeFixture(named: "HiddenXMPSharedOwner")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("IMG.NEF", under: fixture.photos)
        let hidden = try mediaFile("IMG.JPG", under: fixture.photos)
        try (hidden as NSURL).setResourceValue(true, forKey: .isHiddenKey)
        let packet = fixture.photos.appendingPathComponent("IMG.xmp")
        let bytes = Data("shared metadata".utf8)
        try bytes.write(to: packet)
        let scanned = try FolderScanner.scan(fixture.photos) { _ in }
        XCTAssertEqual(scanned.map(\.id), ["IMG.NEF"])
        XCTAssertEqual(scanned.first?.primaryURL.resolvingSymlinksInPath(), raw.resolvingSymlinksInPath())
        let prepared = try SourceOrganizationPlanner.makePlan(sourceFolder: fixture.photos,
            selectedItems: scanned, familyContextItems: scanned,
            configuration: configuration(levels: [.decision]), knownOriginFolderPathBytesByFileID: [:])
        XCTAssertFalse(prepared.canExecute)
        XCTAssertTrue(prepared.collisions.contains {
            $0.message == L10n.text("This media family has ambiguous XMP filenames.")
        })
        XCTAssertEqual(try Data(contentsOf: packet), bytes)
        XCTAssertEqual(try Data(contentsOf: hidden), Data("IMG.JPG".utf8))
    }

    func testOrganizationRefusesReplacedRootBeforeCreatingDescendants() throws {
        for redirectsAncestor in [false, true] {
            let base = try makeFixture(named: "RootBindingSwap")
            defer { try? FileManager.default.removeItem(at: base.root) }
            let parent = try directory("Parent", under: base.root)
            let photos = try directory("Photos", under: parent)
            let fixture = Fixture(root: base.root, photos: photos, journals: base.journals)
            let source = try mediaFile("A.JPG", under: photos)
            let item = makeItem(id: "A.JPG", url: source, rating: .yes)
            let original = try FileOperationJournal.captureIdentity(at: source)
            let prepared = try plan(fixture: fixture, selected: [item], levels: [.decision])
            let held = base.root.appendingPathComponent("Held")
            let outside = try directory("Outside", under: base.root)
            let outsidePhotos = try directory("Photos", under: outside)
            let result = SourceOrganizationWorker.organize(
                prepared, journalDirectory: fixture.journals,
                beforeOpeningDestinationRoot: {
                    if redirectsAncestor {
                        try FileManager.default.moveItem(at: parent, to: held)
                        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
                    } else {
                        try FileManager.default.moveItem(at: photos, to: held)
                        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
                    }
                }, progress: { _, _ in }
            )
            let unconfirmed = redirectsAncestor ? outsidePhotos : photos
            let heldSource = redirectsAncestor
                ? held.appendingPathComponent("Photos/A.JPG") : held.appendingPathComponent("A.JPG")
            XCTAssertEqual(result.movedFiles, 0)
            XCTAssertEqual(result.failedItems, 1)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: unconfirmed.path), [],
                "No directories may be created under an unconfirmed root")
            XCTAssertEqual(try FileOperationJournal.captureIdentity(at: heldSource), original)
            XCTAssertEqual(try Data(contentsOf: heldSource), Data("A.JPG".utf8))
        }
    }

    func testOrganizationRootBindingAllowsUUIDOwnedDeviceRemapping() throws {
        let fixture = try makeFixture(named: "RootBindingRemount")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let item = makeItem(id: "A.JPG", url: source, rating: .yes)
        let prepared = try plan(fixture: fixture, selected: [item], levels: [.decision])
        guard prepared.sourceFolderIdentity.volumeUUIDString != nil else {
            throw XCTSkip("UUID-owned volume required for device remapping")
        }
        let remapped = SourceOrganizationPlan(
            sourceFolder: prepared.sourceFolder,
            sourceFolderIdentity: prepared.sourceFolderIdentity.remappingSourceSystemNumberForTesting(to: prepared.sourceFolderIdentity.systemNumber &+ 1),
            storageSafety: prepared.storageSafety,
            configuration: prepared.configuration,
            sourceItems: prepared.sourceItems,
            workerPlan: prepared.workerPlan,
            destinationDirectories: prepared.destinationDirectories,
            mappings: prepared.mappings,
            destinationItemIDBySourceItemID: prepared.destinationItemIDBySourceItemID,
            originFolderPathBytesByFileID: prepared.originFolderPathBytesByFileID,
            previewGroups: prepared.previewGroups,
            collisions: prepared.collisions,
            itemCount: prepared.itemCount,
            mediaFileCount: prepared.mediaFileCount,
            movingItemCount: prepared.movingItemCount,
            movingFileCount: prepared.movingFileCount,
            alreadyOrganizedItemCount: prepared.alreadyOrganizedItemCount,
            sidecarFileCount: prepared.sidecarFileCount,
            excludedACRCompanionCount: prepared.excludedACRCompanionCount,
            autoNumberedFileCount: prepared.autoNumberedFileCount
        )
        let result = SourceOrganizationWorker.organize(remapped, journalDirectory: fixture.journals,
            progress: { _, _ in })
        XCTAssertEqual(result.movedFiles, 1)
        XCTAssertEqual(result.failedItems, 0)
        XCTAssertEqual(try Data(contentsOf: fixture.photos.appendingPathComponent("Organized/Yes/A.JPG")),
            Data("A.JPG".utf8))
    }

    func testOrganizationRefusesIntermediateSymlinkAfterPreparingDirectories() throws {
        for existingDirectories in [false, true] {
            let fixture = try makeFixture(named: "PreparedIntermediateSwap")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let source = try mediaFile("A.JPG", under: fixture.photos)
            let item = makeItem(id: "A.JPG", url: source, rating: .yes)
            let organized = fixture.photos.appendingPathComponent("Organized")
            let held = fixture.photos.appendingPathComponent("HeldOrganized")
            let outside = try directory("Outside", under: fixture.root)
            _ = try directory("Yes", under: outside)
            if existingDirectories { _ = try directory("Organized/Yes", under: fixture.photos) }
            let original = try FileOperationJournal.captureIdentity(at: source)
            let prepared = try plan(fixture: fixture, selected: [item], levels: [.decision])
            XCTAssertTrue(prepared.canExecute)
            let result = SourceOrganizationWorker.organize(
                prepared, journalDirectory: fixture.journals,
                afterPreparingDestinationDirectories: {
                    try FileManager.default.moveItem(at: organized, to: held)
                    try FileManager.default.createSymbolicLink(at: organized, withDestinationURL: outside)
                }, progress: { _, _ in }
            )
            XCTAssertEqual(result.movedFiles, 0)
            XCTAssertEqual(result.failedItems, 1)
            XCTAssertEqual(try FileOperationJournal.captureIdentity(at: source), original)
            XCTAssertEqual(try Data(contentsOf: source), Data("A.JPG".utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.appendingPathComponent("Yes").path), [])
            XCTAssertNil(result.undoRecord)
        }
    }

    func testOrganizationRefusesIntermediateReplacementAfterOpeningMoveDirectories() throws {
        let fixture = try makeFixture(named: "BoundIntermediateSwap")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let item = makeItem(id: "A.JPG", url: source, rating: .yes)
        let prepared = try plan(fixture: fixture, selected: [item], levels: [.decision])
        let organized = fixture.photos.appendingPathComponent("Organized")
        let outside = try directory("Outside", under: fixture.root)
        let escaped = outside.appendingPathComponent("Organized")
        let result = ExportWorker.move(
            [item], to: fixture.photos, preparedPlan: prepared.workerPlan,
            journalDirectory: fixture.journals, journalKind: .organizeSource,
            prepareDestinationDirectories: {
                _ = try self.directory("Organized/Yes", under: fixture.photos)
            }, sourceFolderIdentity: prepared.sourceFolderIdentity,
            afterMoveDirectoriesOpened: {
                try! FileManager.default.moveItem(at: organized, to: escaped)
                try! FileManager.default.createSymbolicLink(at: organized, withDestinationURL: escaped)
            }, progress: { _, _ in }
        )
        XCTAssertEqual(result.movedFiles, 0)
        XCTAssertEqual(try Data(contentsOf: source), Data("A.JPG".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: escaped.appendingPathComponent("Yes").path), [])
    }

    func testPartialUndoDoesNotClaimAllNamesOrFoldersWereRestored() {
        for outcome in [
            SourceOrganizationOutcome(movedFiles: 1, failedItems: 1, message: nil, wasUndo: true),
            SourceOrganizationOutcome(movedFiles: 0, failedItems: 0, message: "Volume unavailable", wasUndo: true),
        ] {
            XCTAssertFalse(outcome.succeeded)
            XCTAssertEqual(outcome.title(for: .rename), "Restore finished with problems")
            XCTAssertEqual(outcome.title(for: .organization), "Restore finished with problems")
        }
        let restored = SourceOrganizationOutcome(
            movedFiles: 1, failedItems: 0, message: nil, wasUndo: true
        )
        XCTAssertEqual(restored.title(for: .rename), "Previous filenames restored")
        XCTAssertEqual(restored.title(for: .organization), "Previous folders restored")
        XCTAssertEqual(restored.fileCountDescription(for: .rename), "1 file restored")
    }

    func testMetadataRenameUsesPreferredDateAndPreservesExtensions() throws {
        let fixture = try makeFixture(named: "MetadataRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let firstURL = try mediaFile("DSC_9002.NEF", under: fixture.photos)
        let secondURL = try mediaFile("DSC_9001.JPG", under: fixture.photos)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let firstDate = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026,
            month: 9,
            day: 4,
            hour: 14,
            minute: 32,
            second: 17
        )))
        let secondDate = firstDate.addingTimeInterval(-1)
        let items = [
            makeItem(
                id: "DSC_9002.NEF",
                url: firstURL,
                captureDate: firstDate,
                cameraModel: "Sony ILCE/7RM5"
            ),
            makeItem(
                id: "DSC_9001.JPG",
                url: secondURL,
                captureDate: secondDate,
                cameraModel: "Sony ILCE/7RM5"
            ),
        ]
        var naming = FileRenamingConfiguration.initial
        naming.parts[naming.parts.firstIndex(where: {
            $0.kind == .camera
        })!].isEnabled = true

        let result = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: items,
            familyContextItems: items,
            configuration: FileRenamingPlanner.sourceConfiguration(
                metadata: naming
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )

        XCTAssertEqual(result.changeKind, .rename)
        XCTAssertTrue(
            result.canExecute,
            result.collisions.map(\.message).joined(separator: " | ")
        )
        let names = result.mappings.filter(\.isMedia).map {
            $0.destination.lastPathComponent
        }
        XCTAssertEqual(names, [
            "\(FileRenamingPlanner.safeGeneratedPart(AppDateFormat.day(firstDate)))_14-32-17_Sony-ILCE-7RM5_002.NEF",
            "\(FileRenamingPlanner.safeGeneratedPart(AppDateFormat.day(secondDate)))_14-32-16_Sony-ILCE-7RM5_001.JPG",
        ])
        XCTAssertTrue(result.mappings.allSatisfy {
            $0.source.deletingLastPathComponent()
                == $0.destination.deletingLastPathComponent()
        })
    }

    func testRenameMovesPairAndXMPThenUndoRestoresEveryName() throws {
        let fixture = try makeFixture(named: "RenamePair")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("A.NEF", under: fixture.photos)
        let jpeg = try mediaFile("A.JPG", under: fixture.photos)
        let xmp = fixture.photos.appendingPathComponent("A.xmp")
        try Data("xmp metadata".utf8).write(to: xmp)
        let item = makePair(
            id: "A.NEF",
            raw: raw,
            jpeg: jpeg,
            rating: .yes
        )
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "Wedding-0001"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )

        XCTAssertTrue(
            plan.canExecute,
            plan.collisions.map(\.message).joined(separator: " | ")
        )
        XCTAssertEqual(plan.sidecarFileCount, 1)
        XCTAssertEqual(
            Set(plan.mappings.map { $0.destination.lastPathComponent }),
            ["Wedding-0001.NEF", "Wedding-0001.JPG", "Wedding-0001.xmp"]
        )

        let result = SourceOrganizationWorker.organize(
            plan,
            journalDirectory: fixture.journals
        ) { _, _ in }
        XCTAssertEqual(result.movedFiles, 3, result.failureMessage ?? "")
        XCTAssertEqual(result.failedItems, 0)
        XCTAssertNotNil(result.undoRecord)
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:
            fixture.photos.appendingPathComponent("Wedding-0001.NEF").path
        ))

        let undo = SourceOrganizationWorker.undo(
            try XCTUnwrap(result.undoRecord),
            currentItems: [],
            journalDirectory: fixture.journals
        ) { _, _ in }
        XCTAssertEqual(undo.movedFiles, 3)
        XCTAssertEqual(try Data(contentsOf: raw), Data("A.NEF".utf8))
        XCTAssertEqual(try Data(contentsOf: jpeg), Data("A.JPG".utf8))
        XCTAssertEqual(try Data(contentsOf: xmp), Data("xmp metadata".utf8))
    }

    func testRenameUndoNeverAdoptsReplacementAtCompletedDestination() throws {
        try assertUndoRejectsChangedDestination(replaceFile: true)
    }

    func testRenameUndoNeverAdoptsRewrittenCompletedFile() throws {
        try assertUndoRejectsChangedDestination(replaceFile: false)
    }

    private func assertUndoRejectsChangedDestination(replaceFile: Bool) throws {
        let fixture = try makeFixture(named: "UndoIdentity")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let item = makeItem(id: "A.JPG", url: source)
        let target = fixture.photos.appendingPathComponent("Renamed.JPG")
        let preserved = fixture.root.appendingPathComponent("preserved-original.JPG")
        let foreignContents = Data("externally changed contents".utf8)
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "Renamed"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertTrue(plan.canExecute)
        let injection = CompletedDestinationChange()
        let result = SourceOrganizationWorker.organize(
            plan, journalDirectory: fixture.journals
        ) { done, total in
            // The move/checkpoint has completed, but the reverse plan has not
            // yet captured its identities. Model another app changing that path.
            guard done == total else { return }
            injection.run {
                if replaceFile {
                    try FileManager.default.moveItem(at: target, to: preserved)
                }
                try foreignContents.write(to: target)
            }
        }
        if let error = injection.error { throw error }
        XCTAssertTrue(injection.injected)
        XCTAssertEqual(result.movedFiles, 1)
        let undo = SourceOrganizationWorker.undo(
            try XCTUnwrap(result.undoRecord), currentItems: [],
            journalDirectory: fixture.journals
        ) { _, _ in }
        XCTAssertEqual(undo.movedFiles, 0)
        XCTAssertNotNil(undo.failureMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: target), foreignContents)
        if replaceFile {
            XCTAssertEqual(try Data(contentsOf: preserved), Data("A.JPG".utf8))
        }
    }

    func testMetadataRenameKeepsSeparateCrossFolderPairAtomic() throws {
        let fixture = try makeFixture(named: "SeparatePairRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rawFolder = try directory("RAW", under: fixture.photos)
        let jpegFolder = try directory("JPEG", under: fixture.photos)
        let raw = try mediaFile("A.NEF", under: rawFolder)
        let jpeg = try mediaFile("A.JPG", under: jpegFolder)
        let rawXMP = rawFolder.appendingPathComponent("A.xmp")
        let jpegXMP = jpegFolder.appendingPathComponent("A.xmp")
        try Data("raw edits".utf8).write(to: rawXMP)
        try Data("jpeg edits".utf8).write(to: jpegXMP)
        let shotDate = Date(timeIntervalSince1970: 1_800_000_000)
        let rawItem = makeItem(
            id: "RAW/A.NEF",
            url: raw,
            captureDate: shotDate,
            cameraModel: "RAW Camera"
        )
        let jpegItem = makeItem(
            id: "JPEG/A.JPG",
            url: jpeg,
            captureDate: shotDate.addingTimeInterval(300),
            cameraModel: "Different cached JPEG camera"
        )
        let pair = SourceOrganizationPairedFiles(
            rawFileID: rawItem.primaryFile.id,
            jpegFileID: jpegItem.primaryFile.id
        )

        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [rawItem, jpegItem],
            familyContextItems: [rawItem, jpegItem],
            configuration: FileRenamingPlanner.sourceConfiguration(
                metadata: .initial
            ),
            knownOriginFolderPathBytesByFileID: [:],
            pairedFiles: [pair]
        )

        XCTAssertTrue(
            plan.canExecute,
            plan.collisions.map(\.message).joined(separator: " | ")
        )
        XCTAssertEqual(plan.workerPlan.items.count, 1)
        XCTAssertEqual(
            Set(plan.workerPlan.items[0].movedItemIDs),
            [rawItem.id, jpegItem.id]
        )
        XCTAssertEqual(plan.sidecarFileCount, 2)
        let destinationStems = Set(plan.mappings.filter(\.isMedia).map {
            ($0.destination.lastPathComponent as NSString)
                .deletingPathExtension
        })
        XCTAssertEqual(destinationStems.count, 1)
        XCTAssertTrue(destinationStems.first?.hasSuffix("_001") == true)
    }

    func testRenameBlocksNewFalsePairAndLightroomACRCompanion() throws {
        let fixture = try makeFixture(named: "RenameCollisions")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("A.NEF", under: fixture.photos)
        let jpeg = try mediaFile("B.JPG", under: fixture.photos)
        let rawItem = makeItem(id: "A.NEF", url: raw)
        let jpegItem = makeItem(id: "B.JPG", url: jpeg)

        let falsePair = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [rawItem],
            familyContextItems: [rawItem, jpegItem],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "B"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertFalse(falsePair.canExecute)
        XCTAssertTrue(falsePair.collisions.contains {
            $0.message.contains("RAW + JPEG pair")
        })

        try Data("Lightroom edits".utf8).write(
            to: fixture.photos.appendingPathComponent("A.acr")
        )
        let acr = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [rawItem],
            familyContextItems: [rawItem, jpegItem],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "C"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertFalse(acr.canExecute)
        XCTAssertTrue(acr.collisions.contains {
            $0.message.contains(".acr companion")
        })
    }

    func testRenameBlocksNewFalsePairAcrossSubfolders() throws {
        let fixture = try makeFixture(named: "CrossFolderFalsePair")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let rawFolder = try directory("RAW", under: fixture.photos)
        let jpegFolder = try directory("JPEG", under: fixture.photos)
        let raw = try mediaFile("A.NEF", under: rawFolder)
        let jpeg = try mediaFile("B.JPG", under: jpegFolder)
        let rawItem = makeItem(id: "RAW/A.NEF", url: raw)
        let jpegItem = makeItem(id: "JPEG/B.JPG", url: jpeg)

        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [rawItem],
            familyContextItems: [rawItem, jpegItem],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "B"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )

        XCTAssertFalse(plan.canExecute)
        XCTAssertTrue(plan.collisions.contains {
            $0.message.contains("RAW + JPEG pair")
        })
    }

    func testRenameBlocksMakingAnExistingPairAmbiguous() throws {
        let fixture = try makeFixture(named: "AmbiguousExistingPair")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let originals = try directory("Originals", under: fixture.photos)
        let others = try directory("Others", under: fixture.photos)
        let pairedRAW = try mediaFile("A.NEF", under: originals)
        let pairedJPEG = try mediaFile("A.JPG", under: originals)
        let extraRAW = try mediaFile("B.CR3", under: others)
        let rawItem = makeItem(id: "Originals/A.NEF", url: pairedRAW)
        let jpegItem = makeItem(id: "Originals/A.JPG", url: pairedJPEG)
        let extraItem = makeItem(id: "Others/B.CR3", url: extraRAW)
        let knownPair = SourceOrganizationPairedFiles(
            rawFileID: rawItem.primaryFile.id,
            jpegFileID: jpegItem.primaryFile.id
        )

        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [extraItem],
            familyContextItems: [rawItem, jpegItem, extraItem],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "A"
            ),
            knownOriginFolderPathBytesByFileID: [:],
            pairedFiles: [knownPair]
        )

        XCTAssertFalse(plan.canExecute)
        XCTAssertTrue(plan.collisions.contains {
            $0.message.contains("existing RAW + JPEG pair ambiguous")
        })
    }

    func testRenameRejectsHiddenCustomAndGeneratedNames() throws {
        XCTAssertNotNil(
            FileRenamingPlanner.validationMessage(
                forCustomBaseName: ".hidden"
            )
        )

        let fixture = try makeFixture(named: "HiddenGeneratedRename")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let item = makeItem(
            id: "A.JPG",
            url: source,
            cameraModel: ".hidden-camera"
        )
        let metadata = FileRenamingConfiguration(parts: [
            FileRenamingPart(kind: .camera, isEnabled: true),
        ])

        XCTAssertThrowsError(try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: FileRenamingPlanner.sourceConfiguration(
                metadata: metadata
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("hidden"))
        }
    }

    func testVideoRenameMovesRecognizedXMPAndBlocksACR() throws {
        let fixture = try makeFixture(named: "VideoRenameSidecars")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let movie = try mediaFile("clip.MOV", under: fixture.photos)
        let canonicalXMP = fixture.photos.appendingPathComponent("clip.xmp")
        let qualifiedXMP = fixture.photos.appendingPathComponent("clip.MOV.xmp")
        try Data("canonical".utf8).write(to: canonicalXMP)
        try Data("qualified".utf8).write(to: qualifiedXMP)
        let item = makeItem(id: "clip.MOV", url: movie, mediaKind: .video)

        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "ceremony"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertTrue(
            plan.canExecute,
            plan.collisions.map(\.message).joined(separator: " | ")
        )
        XCTAssertEqual(
            Set(plan.mappings.map { $0.destination.lastPathComponent }),
            ["ceremony.MOV", "ceremony.xmp", "ceremony.MOV.xmp"]
        )

        try Data("heavy edits".utf8).write(
            to: fixture.photos.appendingPathComponent("clip.acr")
        )
        let blocked = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "ceremony"
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertFalse(blocked.canExecute)
        XCTAssertTrue(blocked.collisions.contains {
            $0.message.contains(".acr companion")
        })
    }

    func testMetadataRenameWithoutSequenceNumbersDuplicateGeneratedStem() throws {
        let fixture = try makeFixture(named: "DuplicateMetadataStem")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("A.NEF", under: fixture.photos)
        let jpeg = try mediaFile("B.JPG", under: fixture.photos)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let items = [
            makeItem(id: "A.NEF", url: raw, captureDate: date),
            makeItem(id: "B.JPG", url: jpeg, captureDate: date),
        ]
        var naming = FileRenamingConfiguration.initial
        naming.parts[naming.parts.firstIndex(where: {
            $0.kind == .sequence
        })!].isEnabled = false

        let result = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: items,
            familyContextItems: items,
            configuration: FileRenamingPlanner.sourceConfiguration(
                metadata: naming
            ),
            knownOriginFolderPathBytesByFileID: [:]
        )
        // A shared stem would form a false RAW + JPEG pair; each file gets
        // its own conflict number instead of blocking the rename.
        XCTAssertTrue(
            result.canExecute,
            result.collisions.map(\.message).joined(separator: " | ")
        )
        let stems = result.mappings.filter(\.isMedia).map {
            ($0.destination.lastPathComponent as NSString)
                .deletingPathExtension
        }
        XCTAssertEqual(Set(stems.map { $0.suffix(4) }), ["_001", "_002"])
        XCTAssertEqual(Set(stems.map { $0.dropLast(4) }).count, 1)
    }

    func testDateTakenOnlyPresetEnablesNoOtherFolderLevel() {
        let preset = SourceOrganizationConfiguration.dateTakenOnly

        XCTAssertEqual(
            preset.enabledLevels.map(\.kind),
            [.dateTaken]
        )
        XCTAssertEqual(preset.dateGranularity, .day)
        XCTAssertEqual(preset.containerName, "Organized")
    }

    func testExFATSafetySelectsScopedFoundationRenameFallback() {
        let exFAT = SourceOrganizationStorageSafety(
            fileSystemName: "exfat"
        )
        let apfs = SourceOrganizationStorageSafety(
            fileSystemName: "apfs"
        )

        XCTAssertEqual(exFAT.noOverwriteRenameStrategy, .foundation)
        XCTAssertEqual(apfs.noOverwriteRenameStrategy, .exclusivePOSIX)
        XCTAssertEqual(exFAT.directorySyncPolicy, .allowUnsupported)
        XCTAssertEqual(apfs.directorySyncPolicy, .required)
    }

    func testCancelledPlanStopsBeforeFilesystemPlanning() throws {
        let fixture = try makeFixture(named: "Cancelled")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        XCTAssertThrowsError(
            try SourceOrganizationPlanner.makePlan(
                sourceFolder: fixture.photos,
                selectedItems: [],
                familyContextItems: [],
                configuration: configuration(levels: [.decision]),
                knownOriginFolderPathBytesByFileID: [:],
                isCancelled: { true }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    @MainActor
    func testSessionStoreRescanKeepsOrganizationUndoAndRestoresLayout() async throws {
        let fixture = try makeFixture(named: "SessionRoundTrip")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceDirectory = try directory("Trips", under: fixture.photos)
        let source = sourceDirectory.appendingPathComponent("A.png")
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
        try png.write(to: source)
        let backup = fixture.root.appendingPathComponent(
            "Backup",
            isDirectory: true
        )
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: backup),
            saveTrailingDelay: 0.01,
            saveMaximumDelay: 0.02,
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 1 }
            return false
        }
        store.rate(.yes, at: 0)
        let snapshot = try XCTUnwrap(
            store.sourceOrganizationPlanningSnapshot(scope: .all)
        )
        let organizedPlan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder,
            selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: configuration(levels: [.decision]),
            knownOriginFolderPathBytesByFileID:
                snapshot.knownOriginFolderPathBytesByFileID
        )
        let destination = fixture.photos.appendingPathComponent(
            "Organized/Yes/A.png"
        )

        store.startSourceOrganization(organizedPlan)
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: destination.path)
            }
            return false
        }
        XCTAssertTrue(store.canUndo)
        XCTAssertEqual(
            store.items.first?.primaryURL.resolvingSymlinksInPath().path,
            destination.resolvingSymlinksInPath().path
        )
        let repeatedSnapshot = try XCTUnwrap(
            store.sourceOrganizationPlanningSnapshot(scope: .all)
        )
        let repeatedPlan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: repeatedSnapshot.sourceFolder,
            selectedItems: repeatedSnapshot.selectedItems,
            familyContextItems: repeatedSnapshot.familyContextItems,
            configuration: configuration(levels: [.decision]),
            knownOriginFolderPathBytesByFileID:
                repeatedSnapshot.knownOriginFolderPathBytesByFileID
        )
        XCTAssertTrue(
            repeatedPlan.collisions.isEmpty,
            repeatedPlan.collisions.map(\.message).joined(separator: " | ")
        )
        XCTAssertEqual(repeatedPlan.alreadyOrganizedItemCount, 1)

        store.undo()
        XCTAssertFalse(store.isOrganizePresented, "The restore reports in the progress panel")
        XCTAssertEqual(store.progressFlow?.kind, .organize)
        XCTAssertEqual(store.progressFlow?.origin, .undo)
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: source.path)
            }
            return false
        }
        XCTAssertEqual(
            store.items.first?.primaryURL.resolvingSymlinksInPath().path,
            source.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(try Data(contentsOf: source), png)
    }

    @MainActor
    func testSessionStoreRenameKeepsMetadataAndUndoRestoresName() async throws {
        let fixture = try makeFixture(named: "RenameSessionRoundTrip")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = fixture.photos.appendingPathComponent("Original.png")
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
        try png.write(to: source)
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.root.appendingPathComponent("Backup")
            ),
            saveTrailingDelay: 0.01,
            saveMaximumDelay: 0.02,
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 1 }
            return false
        }
        store.rate(.yes, at: 0)
        store.setStarRating(.four)
        store.setColorLabel(.purple)
        let originalID = try XCTUnwrap(store.currentItem?.id)
        store.presentSingleFileRenaming(itemID: originalID)
        let snapshot = try XCTUnwrap(
            store.sourceFileRenamingPlanningSnapshot(scope: .selected)
        )
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder,
            selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "Renamed"
            ),
            knownOriginFolderPathBytesByFileID:
                snapshot.knownOriginFolderPathBytesByFileID
        )
        XCTAssertTrue(
            plan.canExecute,
            plan.collisions.map(\.message).joined(separator: " | ")
        )
        let destination = fixture.photos.appendingPathComponent("Renamed.png")

        store.startSourceRename(plan)
        XCTAssertTrue(store.isRenamingSource, store.organizationError ?? "")
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: destination.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.displayName, "Renamed.png")
        XCTAssertEqual(store.currentItem?.rating, .yes)
        XCTAssertEqual(store.currentItem?.starRatingState, .stars(.four))
        XCTAssertEqual(store.currentItem?.colorLabelState, .label(.purple))
        XCTAssertTrue(store.canUndo)

        store.undo()
        XCTAssertFalse(store.isRenamePresented, "The restore reports in the progress panel")
        XCTAssertEqual(store.progressFlow?.kind, .rename)
        XCTAssertEqual(store.progressFlow?.origin, .undo)
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: source.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.displayName, "Original.png")
        XCTAssertEqual(store.currentItem?.rating, .yes)
        XCTAssertEqual(try Data(contentsOf: source), png)
    }

    /// The predicted post-rename ID must use the scanner's `%3B` spelling, or
    /// a rename to a `;` name loses the current photo and its undo mapping.
    @MainActor
    func testRenameToSemicolonNameKeepsCurrentPhotoAndUndo() async throws {
        let fixture = try makeFixture(named: "RenameSemicolon")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
        try png.write(to: fixture.photos.appendingPathComponent("A.png"))
        let source = fixture.photos.appendingPathComponent("Original.png")
        try png.write(to: source)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: fixture.root.appendingPathComponent("Backup")),
            saveTrailingDelay: 0.01,
            saveMaximumDelay: 0.02,
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 2 }
            return false
        }
        let index = try XCTUnwrap(store.items.firstIndex { $0.displayName == "Original.png" })
        store.setIndex(index)
        store.rate(.yes, at: index)
        let originalID = try XCTUnwrap(store.currentItem?.id)
        store.presentSingleFileRenaming(itemID: originalID)
        let snapshot = try XCTUnwrap(store.sourceFileRenamingPlanningSnapshot(scope: .selected))
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder,
            selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: FileRenamingPlanner.sourceConfiguration(customBaseName: "Re;named"),
            knownOriginFolderPathBytesByFileID: snapshot.knownOriginFolderPathBytesByFileID
        )
        XCTAssertTrue(plan.canExecute, plan.collisions.map(\.message).joined(separator: " | "))
        XCTAssertEqual(plan.destinationItemIDBySourceItemID[originalID], "Re%3Bnamed.png")
        let destination = fixture.photos.appendingPathComponent("Re;named.png")

        store.startSourceRename(plan)
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: destination.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.id, "Re%3Bnamed.png")
        XCTAssertEqual(store.currentItem?.rating, .yes)
        let idle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)
        XCTAssertEqual(store.sessionSaveStatus, L10n.text("Saved"))

        store.undo()
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: source.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.displayName, "Original.png")
        XCTAssertEqual(store.currentItem?.rating, .yes)
    }

    /// Release review 4 November 2026: Undo of a decision followed at once by
    /// Undo of a rename must not let the restore's rescan reload the older
    /// saved decision before the decision Undo is saved.
    @MainActor
    func testDoubleUndoAfterRenameKeepsUnsavedDecisionUndo() async throws {
        let fixture = try makeFixture(named: "RenameDoubleUndoSave")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = fixture.photos.appendingPathComponent("Original.png")
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
        try png.write(to: source)
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.root.appendingPathComponent("Backup")
            ),
            saveTrailingDelay: 0.4,
            saveMaximumDelay: 0.8,
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 1 }
            return false
        }
        let originalID = try XCTUnwrap(store.currentItem?.id)
        store.presentSingleFileRenaming(itemID: originalID)
        let snapshot = try XCTUnwrap(
            store.sourceFileRenamingPlanningSnapshot(scope: .selected)
        )
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder,
            selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: FileRenamingPlanner.sourceConfiguration(
                customBaseName: "Renamed"
            ),
            knownOriginFolderPathBytesByFileID:
                snapshot.knownOriginFolderPathBytesByFileID
        )
        let destination = fixture.photos.appendingPathComponent("Renamed.png")
        store.startSourceRename(plan)
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: destination.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.rating, .undecided)

        // Yes reaches the sidecar before the two Undos.
        store.rate(.yes, at: 0)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(store.currentItem?.rating, .yes)

        store.undo()
        XCTAssertEqual(store.currentItem?.rating, .undecided)
        store.undo()
        try await waitUntil {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: source.path)
            }
            return false
        }
        XCTAssertEqual(store.currentItem?.displayName, "Original.png")
        XCTAssertEqual(store.currentItem?.rating, .undecided,
                       "the restore must not reload the older saved Yes")
        XCTAssertEqual(try Data(contentsOf: source), png)
    }

    @MainActor
    func testSelectedMetadataRenameExpandsSeparateRAWJPEGPair() async throws {
        let fixture = try makeFixture(named: "RenameScopePairExpansion")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try mediaFile("A.NEF", under: fixture.photos)
        _ = try mediaFile("A.JPG", under: fixture.photos)
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.root.appendingPathComponent("Backup")
            ),
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 2 }
            return false
        }

        store.presentMetadataFileRenaming()
        let snapshot = try XCTUnwrap(
            store.sourceFileRenamingPlanningSnapshot(scope: .selected)
        )
        XCTAssertEqual(snapshot.selectedItems.count, 2)
        XCTAssertEqual(snapshot.pairedFiles.count, 1)
        XCTAssertEqual(
            Set(snapshot.selectedItems.flatMap(\.individualFiles).map {
                $0.url.pathExtension.lowercased()
            }),
            ["nef", "jpg"]
        )
    }

    @MainActor
    func testInlineRenameTargetsDisplayedFamilyDespiteOtherSelectionAndSheetMode() async throws {
        let fixture = try makeFixture(named: "InlineRenameTarget")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        for name in ["A.NEF", "A.JPG", "B.JPG"] {
            _ = try mediaFile(name, under: fixture.photos)
        }
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: fixture.root.appendingPathComponent("Backup")
            ),
            operationJournalDirectory: fixture.journals
        )
        store.openFolder(fixture.photos)
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 3 }
            return false
        }
        let rawIndex = try XCTUnwrap(store.items.firstIndex { $0.displayName == "A.NEF" })
        let otherIndex = try XCTUnwrap(store.items.firstIndex { $0.displayName == "B.JPG" })
        let displayedID = store.items[rawIndex].id
        store.setIndex(rawIndex)
        // Rubber-band selection may leave currentIndex outside the selection.
        store.setSelection([otherIndex])
        store.presentSingleFileRenaming(itemID: store.items[otherIndex].id)
        store.isRenamePresented = false
        let snapshot = try XCTUnwrap(
            store.sourceFileRenamingPlanningSnapshot(itemID: displayedID)
        )
        XCTAssertEqual(Set(snapshot.selectedItems.map(\.displayName)), ["A.NEF", "A.JPG"])
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder,
            selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: FileRenamingPlanner.sourceConfiguration(customBaseName: "Renamed"),
            knownOriginFolderPathBytesByFileID: snapshot.knownOriginFolderPathBytesByFileID,
            pairedFiles: snapshot.pairedFiles
        )
        XCTAssertTrue(plan.canExecute, plan.collisions.map(\.message).joined(separator: " | "))
        XCTAssertEqual(Set(plan.mappings.map { $0.source.lastPathComponent }), ["A.NEF", "A.JPG"])
        XCTAssertNil(store.sourceFileRenamingPlanningSnapshot(itemID: "missing"))
    }

    func testPriorityOrderControlsNestedFolderOrder() throws {
        let fixture = try makeFixture(named: "Priority")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceDirectory = try directory("Trips", under: fixture.photos)
        let source = try mediaFile("A.JPG", under: sourceDirectory)
        let date = try XCTUnwrap(
            Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2026, month: 8, day: 17)
            )
        )
        let item = makeItem(
            id: "Trips/A.JPG",
            url: source,
            captureDate: date,
            rating: .yes
        )

        let decisionThenDate = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.decision, .dateTaken]
        )
        let dateThenDecision = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.dateTaken, .decision]
        )
        let dateFolder = SourceOrganizationPlanner.dateFolderLabel(
            date,
            granularity: .day
        )

        XCTAssertEqual(
            decisionThenDate.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent(
                "Organized/Yes/\(dateFolder)/A.JPG"
            ).path
        )
        XCTAssertEqual(
            dateThenDecision.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent(
                "Organized/\(dateFolder)/Yes/A.JPG"
            ).path
        )
    }

    func testExistingFolderCanBeFlattenedOrPreservedAtTwoDepths() throws {
        let fixture = try makeFixture(named: "ExistingFolder")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let trip = try directory("Trips/Italy", under: fixture.photos)
        let source = try mediaFile("A.JPG", under: trip)
        let item = makeItem(
            id: "Trips/Italy/A.JPG",
            url: source,
            rating: .yes
        )

        let flattened = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.decision]
        )
        let topLevel = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.existingFolder, .decision],
            existingDepth: .topLevel
        )
        let fullPath = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.existingFolder, .decision],
            existingDepth: .fullPath
        )

        XCTAssertEqual(
            flattened.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent("Organized/Yes/A.JPG").path
        )
        XCTAssertEqual(
            topLevel.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent(
                "Organized/Trips/Yes/A.JPG"
            ).path
        )
        XCTAssertEqual(
            fullPath.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent(
                "Organized/Trips/Italy/Yes/A.JPG"
            ).path
        )
    }

    func testRememberedOriginPreventsRepeatedOrganizationFromNesting() throws {
        let fixture = try makeFixture(named: "RememberedOrigin")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let currentDirectory = try directory(
            "Organized/Yes/2026/",
            under: fixture.photos
        )
        let source = try mediaFile("A.JPG", under: currentDirectory)
        let item = makeItem(
            id: "Organized/Yes/2026/A.JPG",
            url: source,
            rating: .yes
        )
        let configuration = configuration(
            levels: [.dateTaken, .decision, .existingFolder],
            dateGranularity: .year,
            existingDepth: .fullPath
        )
        let result = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [item],
            familyContextItems: [item],
            configuration: configuration,
            knownOriginFolderPathBytesByFileID: [
                item.primaryFile.id: Data("Trips/Italy".utf8),
            ]
        )

        XCTAssertEqual(
            result.mappings.first?.destination.path,
            fixture.photos.appendingPathComponent(
                "Organized/Unknown Date/Yes/Trips/Italy/A.JPG"
            ).path
        )
        XCTAssertFalse(
            result.mappings.first?.destination.path.contains(
                "Organized/Yes/2026/Organized"
            ) ?? true
        )
    }

    func testCollisionsBlockWholePlanWithoutAddingSuffixes() throws {
        let fixture = try makeFixture(named: "Collision")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let firstDirectory = try directory("First", under: fixture.photos)
        let secondDirectory = try directory("Second", under: fixture.photos)
        let first = try mediaFile("A.JPG", under: firstDirectory)
        let second = try mediaFile("A.JPG", under: secondDirectory)
        let items = [
            makeItem(id: "First/A.JPG", url: first, rating: .yes),
            makeItem(id: "Second/A.JPG", url: second, rating: .yes),
        ]

        let result = try plan(
            fixture: fixture,
            selected: items,
            levels: [.decision]
        )

        XCTAssertFalse(result.canExecute)
        XCTAssertEqual(result.collisions.count, 1)
        XCTAssertEqual(result.collisions.first?.sources.count, 2)
        XCTAssertFalse(
            result.mappings.contains {
                $0.destination.lastPathComponent.contains(" 2")
            }
        )
    }

    func testExistingDestinationBlocksButExactCurrentPathIsAlreadyOrganized() throws {
        let fixture = try makeFixture(named: "ExistingDestination")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceDirectory = try directory("Trips", under: fixture.photos)
        let source = try mediaFile("A.JPG", under: sourceDirectory)
        let destinationDirectory = try directory(
            "Organized/Yes",
            under: fixture.photos
        )
        _ = try mediaFile("A.JPG", under: destinationDirectory)
        let sourceItem = makeItem(
            id: "Trips/A.JPG",
            url: source,
            rating: .yes
        )

        let blocked = try plan(
            fixture: fixture,
            selected: [sourceItem],
            levels: [.decision]
        )
        XCTAssertFalse(blocked.canExecute)
        XCTAssertEqual(blocked.collisions.count, 1)

        try FileManager.default.removeItem(at: source)
        let current = makeItem(
            id: "Organized/Yes/A.JPG",
            url: destinationDirectory.appendingPathComponent("A.JPG"),
            rating: .yes
        )
        let already = try plan(
            fixture: fixture,
            selected: [current],
            levels: [.decision],
            origins: [current.primaryFile.id: Data("Trips".utf8)]
        )
        XCTAssertTrue(already.collisions.isEmpty)
        XCTAssertEqual(already.alreadyOrganizedItemCount, 1)
        XCTAssertEqual(already.movingFileCount, 0)
        XCTAssertFalse(already.canExecute)
    }

    func testWorkerMovesPairAndXMPThenUndoRestoresOriginals() throws {
        let fixture = try makeFixture(named: "MoveAndUndo")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceDirectory = try directory("Trips", under: fixture.photos)
        let raw = try mediaFile("A.NEF", under: sourceDirectory)
        let jpeg = try mediaFile("A.JPG", under: sourceDirectory)
        let xmp = sourceDirectory.appendingPathComponent("A.xmp")
        let acr = sourceDirectory.appendingPathComponent("A.acr")
        try Data("xmp metadata".utf8).write(to: xmp)
        try Data("heavy edits".utf8).write(to: acr)
        let item = makePair(
            id: "Trips/A.NEF",
            raw: raw,
            jpeg: jpeg,
            rating: .yes
        )
        let organizedPlan = try plan(
            fixture: fixture,
            selected: [item],
            levels: [.decision]
        )

        XCTAssertEqual(organizedPlan.sidecarFileCount, 1)
        XCTAssertEqual(organizedPlan.excludedACRCompanionCount, 1)
        let result = SourceOrganizationWorker.organize(
            organizedPlan,
            journalDirectory: fixture.journals
        ) { _, _ in }
        let destination = fixture.photos.appendingPathComponent(
            "Organized/Yes",
            isDirectory: true
        )

        XCTAssertEqual(result.movedFiles, 3)
        XCTAssertEqual(result.failedItems, 0)
        XCTAssertNotNil(result.undoRecord)
        XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: jpeg.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: xmp.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("A.NEF").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("A.JPG").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("A.xmp").path
        ))
        XCTAssertEqual(try Data(contentsOf: acr), Data("heavy edits".utf8))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: sourceDirectory.path),
            "legacy folders are deliberately retained even when empty"
        )

        let undo = SourceOrganizationWorker.undo(
            try XCTUnwrap(result.undoRecord),
            currentItems: [],
            journalDirectory: fixture.journals
        ) { _, _ in }
        XCTAssertEqual(undo.movedFiles, 3)
        XCTAssertEqual(undo.failedItems, 0)
        XCTAssertEqual(try Data(contentsOf: raw), Data("A.NEF".utf8))
        XCTAssertEqual(try Data(contentsOf: jpeg), Data("A.JPG".utf8))
        XCTAssertEqual(try Data(contentsOf: xmp), Data("xmp metadata".utf8))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.path),
            "undo restores files but does not delete the folders Louppe made"
        )
        XCTAssertFalse(
            FileOperationJournal.hasPendingOperations(
                directory: fixture.journals
            )
        )
    }

    func testExFATCompatibilityProbeProvesNoOverwriteMoveAndCleansUp() throws {
        let fixture = try makeFixture(named: "ExFATProbe")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        try SourceOrganizationWorker
            .verifyExFATMoveCompatibilityForTesting(in: fixture.photos)

        let leftovers = try FileManager.default.contentsOfDirectory(
            at: fixture.photos,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix(".louppe-move-probe-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testSharedXMPSidecarBlocksPartialFamilyScope() throws {
        let fixture = try makeFixture(named: "PartialXMPFamily")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceDirectory = try directory("Trips", under: fixture.photos)
        let raw = try mediaFile("A.NEF", under: sourceDirectory)
        let jpeg = try mediaFile("A.JPG", under: sourceDirectory)
        try Data("shared xmp".utf8).write(
            to: sourceDirectory.appendingPathComponent("A.xmp")
        )
        let rawItem = makeItem(id: "Trips/A.NEF", url: raw, rating: .yes)
        let jpegItem = makeItem(id: "Trips/A.JPG", url: jpeg, rating: .yes)

        let result = try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: [rawItem],
            familyContextItems: [rawItem, jpegItem],
            configuration: configuration(levels: [.decision]),
            knownOriginFolderPathBytesByFileID: [:]
        )

        XCTAssertFalse(result.canExecute)
        XCTAssertTrue(result.collisions.contains {
            $0.message.contains("shared XMP sidecar")
        })
    }

    func testSchemaSixOriginBytesAreRestoredOnlyBySchemaSix() throws {
        let fixture = try makeFixture(named: "SchemaOrigin")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let item = makeItem(id: "A.JPG", url: source)
        let identity = try XCTUnwrap(item.primaryFile.scannedIdentity)
        let entry = SessionEntry(
            filename: item.primaryFile.id,
            pairedFilename: nil,
            rating: Rating.undecided.rawValue,
            ratedAt: nil,
            fileIdentity: identity,
            organizationOriginFolderPathBytes: Data("Trips/Italy".utf8)
        )
        let current = SessionFile(
            version: 6,
            sourcePath: fixture.photos.path,
            scannedAt: Date(),
            entries: [entry],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let older = SessionFile(
            version: 5,
            sourcePath: fixture.photos.path,
            scannedAt: Date(),
            entries: [entry],
            fileIDEncoding: .percentEncodedFileSystemPath
        )

        XCTAssertEqual(
            SessionRatingIndex(session: current).value(for: item.primaryFile)?
                .organizationOriginFolderPathBytes,
            Data("Trips/Italy".utf8)
        )
        XCTAssertNil(
            SessionRatingIndex(session: older).value(for: item.primaryFile)?
                .organizationOriginFolderPathBytes
        )
    }

    func testInterruptedOrganizationJournalUsesMoveRecoveryRules() throws {
        let fixture = try makeFixture(named: "Recovery")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try mediaFile("A.JPG", under: fixture.photos)
        let destinationDirectory = try directory(
            "Organized/Yes",
            under: fixture.photos
        )
        let destination = destinationDirectory.appendingPathComponent("A.JPG")
        let writer = try FileOperationJournal.start(
            kind: .organizeSource,
            seeds: [
                .init(
                    itemID: "A.JPG",
                    source: source,
                    destination: destination,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: source
                    )
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(from: source, to: destination)
        let identity = try FileOperationJournal.captureIdentity(at: destination)
        try writer.mark(
            .completed,
            fileAt: 0,
            identityAt: destination,
            expectedIdentity: identity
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
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.preservedMoves, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data("A.JPG".utf8))
    }

    func testInterruptedRenameRollsBackIncompletePhotoFamily() throws {
        let fixture = try makeFixture(named: "RenameRecovery")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("A.NEF", under: fixture.photos)
        let jpeg = try mediaFile("A.JPG", under: fixture.photos)
        let renamedRAW = fixture.photos.appendingPathComponent("New.NEF")
        let renamedJPEG = fixture.photos.appendingPathComponent("New.JPG")
        let writer = try FileOperationJournal.start(
            kind: .renameSource,
            seeds: [
                .init(
                    itemID: "family:A",
                    source: raw,
                    destination: renamedRAW,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: raw
                    )
                ),
                .init(
                    itemID: "family:A",
                    source: jpeg,
                    destination: renamedJPEG,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: jpeg
                    )
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(from: raw, to: renamedRAW)
        let movedIdentity = try FileOperationJournal.captureIdentity(
            at: renamedRAW
        )
        try writer.mark(
            .completed,
            fileAt: 0,
            identityAt: renamedRAW,
            expectedIdentity: movedIdentity
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.restoredFiles, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: jpeg.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedRAW.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedJPEG.path))
    }

    func testCompletedRenameJournalKindsPreserveForwardState() throws {
        for kind in [
            FileOperationJournal.Kind.renameSource,
            .restoreRename,
        ] {
            let fixture = try makeFixture(named: "Completed-\(kind.rawValue)")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let source = try mediaFile("Before.JPG", under: fixture.photos)
            let destination = fixture.photos.appendingPathComponent("After.JPG")
            let writer = try FileOperationJournal.start(
                kind: kind,
                seeds: [
                    .init(
                        itemID: "photo",
                        source: source,
                        destination: destination,
                        expectedIdentity: try FileOperationJournal
                            .captureIdentity(at: source)
                    ),
                ],
                directory: fixture.journals
            )
            try writer.mark(.started, fileAt: 0)
            try DurableFileIO.atomicExclusiveRename(
                from: source,
                to: destination
            )
            try writer.mark(
                .completed,
                fileAt: 0,
                identityAt: destination,
                expectedIdentity: try FileOperationJournal.captureIdentity(
                    at: destination
                )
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
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: destination.path
            ))
        }
    }

    func testInterruptedRestoreRenameRollsBackIncompleteFamily() throws {
        let fixture = try makeFixture(named: "RestoreRenameRecovery")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let raw = try mediaFile("New.NEF", under: fixture.photos)
        let jpeg = try mediaFile("New.JPG", under: fixture.photos)
        let restoredRAW = fixture.photos.appendingPathComponent("Old.NEF")
        let restoredJPEG = fixture.photos.appendingPathComponent("Old.JPG")
        let writer = try FileOperationJournal.start(
            kind: .restoreRename,
            seeds: [
                .init(
                    itemID: "family",
                    source: raw,
                    destination: restoredRAW,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: raw
                    )
                ),
                .init(
                    itemID: "family",
                    source: jpeg,
                    destination: restoredJPEG,
                    expectedIdentity: try FileOperationJournal.captureIdentity(
                        at: jpeg
                    )
                ),
            ],
            directory: fixture.journals
        )
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(from: raw, to: restoredRAW)
        try writer.mark(
            .completed,
            fileAt: 0,
            identityAt: restoredRAW,
            expectedIdentity: try FileOperationJournal.captureIdentity(
                at: restoredRAW
            )
        )
        XCTAssertTrue(FileOperationJournal.finalize(
            writer,
            operationIsConsistent: false
        ))

        let report = FileOperationJournal.recoverPendingOperations(
            directory: fixture.journals
        )
        XCTAssertEqual(report.unresolvedOperations, 0)
        XCTAssertEqual(report.restoredFiles, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: jpeg.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredRAW.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredJPEG.path))
    }

    private struct Fixture {
        let root: URL
        let photos: URL
        let journals: URL
    }

    private func makeFixture(named name: String) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Louppe-SourceOrganization-\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let journals = root.appendingPathComponent("Journals", isDirectory: true)
        try FileManager.default.createDirectory(
            at: photos,
            withIntermediateDirectories: true
        )
        return Fixture(root: root, photos: photos, journals: journals)
    }

    private func directory(_ path: String, under root: URL) throws -> URL {
        let result = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(
            at: result,
            withIntermediateDirectories: true
        )
        return result
    }

    private func mediaFile(_ name: String, under directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func makeItem(
        id: String,
        url: URL,
        captureDate: Date? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        mediaKind: MediaKind = .photo,
        rating: Rating = .undecided
    ) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: url,
            pairedURL: nil,
            captureDate: captureDate,
            cameraModel: cameraModel,
            lensModel: lensModel,
            mediaKind: mediaKind,
            fileSize: 5,
            rating: rating
        )
    }

    private func makePair(
        id: String,
        raw: URL,
        jpeg: URL,
        rating: Rating
    ) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: raw,
            pairedURL: jpeg,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: 5,
            pairedFileSize: 5,
            rating: rating
        )
    }

    private func configuration(
        levels: [SourceOrganizationLevelKind],
        dateGranularity: SourceOrganizationDateGranularity = .day,
        existingDepth: SourceOrganizationExistingFolderDepth = .topLevel
    ) -> SourceOrganizationConfiguration {
        SourceOrganizationConfiguration(
            levels: levels.map {
                SourceOrganizationLevel(kind: $0, isEnabled: true)
            },
            dateGranularity: dateGranularity,
            existingFolderDepth: existingDepth,
            containerName: "Organized"
        )
    }

    private func plan(
        fixture: Fixture,
        selected: [PhotoItem],
        levels: [SourceOrganizationLevelKind],
        dateGranularity: SourceOrganizationDateGranularity = .day,
        existingDepth: SourceOrganizationExistingFolderDepth = .topLevel,
        origins: [String: Data] = [:]
    ) throws -> SourceOrganizationPlan {
        try SourceOrganizationPlanner.makePlan(
            sourceFolder: fixture.photos,
            selectedItems: selected,
            familyContextItems: selected,
            configuration: configuration(
                levels: levels,
                dateGranularity: dateGranularity,
                existingDepth: existingDepth
            ),
            knownOriginFolderPathBytesByFileID: origins
        )
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(8),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting for source organization")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Progress callbacks are Sendable; synchronize the fault's one-shot state.
private final class CompletedDestinationChange: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var injected = false
    private(set) var error: Error?

    func run(_ change: () throws -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !injected else { return }
        injected = true
        do { try change() } catch { self.error = error }
    }
}
