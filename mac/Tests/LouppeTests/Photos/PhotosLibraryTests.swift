import Combine
import Foundation
import XCTest
import AppKit
import SwiftUI
@testable import Louppe

final class PhotosFilenameTests: XCTestCase {
    func testFilenameCannotEscapeItsBatchOrHideFromTheScanner() {
        XCTAssertEqual(PhotosLibraryService.safeFilename("../../IMG.JPG", type: "public.jpeg"), "IMG.JPG")
        XCTAssertEqual(PhotosLibraryService.safeFilename(".hidden.JPG", type: "public.jpeg"), "Photo.jpeg")
        XCTAssertEqual(PhotosLibraryService.safeFilename("wrong.app", type: "public.jpeg"), "Photo.jpeg")
        XCTAssertFalse(PhotosLibraryService.safeFilename("nul\0.jpg", type: "public.jpeg").contains("\0"))
    }
}

@MainActor
final class PhotosLibraryTests: XCTestCase {
    func testReviewKeepsPhotosOrderAndRestoresDecisionsByAssetAfterRescan() async throws {
        let fixture = try Fixture(total: 105)
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        XCTAssertEqual(store.photosBrowser.snapshot?.count, 105)
        XCTAssertFalse(store.photosDownloadsFromICloud, "Downloads require an explicit choice.")
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { if case .ready = store.phase { return true }; return false }
        assertCleanUpAvailabilityMatchesFresh(store)
        XCTAssertEqual(store.items.count, 105)
        XCTAssertEqual(store.visibleIndices.count, 105)
        XCTAssertTrue(store.items.allSatisfy { $0.primaryFile.subfolder == nil })
        XCTAssertEqual(store.currentItem?.captureDateEvidence?.source, .photosLibrary)
        XCTAssertFalse(store.sort.ascending, "The chosen Photos order also owns the initial review order.")
        XCTAssertFalse(MetadataExtractor.fields(for: try XCTUnwrap(store.currentItem))
            .contains { $0.id == "Captured" && $0.value.contains("estimated") })
        XCTAssertEqual(store.recentFolders, [], "Private Photos cache folders must never enter recents.")
        store.rate(.yes, at: 0)
        store.setStarRating(.five, at: 0)
        store.setColorLabel(.purple, at: 0)
        let firstPath = try XCTUnwrap(store.items.first?.primaryURL.path)
        let assetID = try XCTUnwrap(store.photosBatch?.assetIDsByPath[firstPath])
        let saved = await store.saveSessionForTermination()
        XCTAssertTrue(saved?.canDiscardInMemoryState != false)
        let checkpoint = try await fixture.decisions.load()
        XCTAssertEqual(checkpoint[assetID]?.rating, .yes)
        XCTAssertEqual(checkpoint[assetID]?.stars, .five)
        XCTAssertEqual(checkpoint[assetID]?.color, .purple)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.sourceFolder).appendingPathComponent(SessionConstants.sidecarName).path))
        assertCleanUpAvailabilityMatchesFresh(store)
        store.viewMode = .grid
        // Every temporary pathname changes; decisions come back by Photos ID.
        let firstFolder = store.sourceFolder
        store.rescan()
        try await waitUntil(timeout: .seconds(10)) {
            guard case .ready = store.phase else { return false }
            return store.sourceFolder != firstFolder && store.items.count == 105 && !store.isFileOperationRunning
        }
        assertCleanUpAvailabilityMatchesFresh(store)
        XCTAssertEqual(store.viewMode, .grid, "Rescan must preserve the review layout.")
        let matching = try XCTUnwrap(store.items.first { item in
            store.photosBatch?.assetIDsByPath[item.primaryURL.path] == assetID
        })
        XCTAssertEqual(matching.rating, .yes)
        XCTAssertEqual(matching.primaryFile.starRating, .five)
        XCTAssertEqual(matching.primaryFile.colorLabel, .purple)
        store.rate(.undecided, at: try XCTUnwrap(store.items.firstIndex { $0.id == matching.id }))
        _ = await store.saveSessionForTermination()
        let cleared = try await fixture.decisions.load()
        XCTAssertEqual(cleared[assetID]?.rating, .undecided)
    }

    func testPhotosBlocksCacheMutationsAndSwitchesBackToOrdinaryFolder() async throws {
        let fixture = try Fixture(total: 2)
        defer { fixture.remove() }
        let store = fixture.store()
        store.openFolder(fixture.ordinaryFolder)
        try await waitUntil(timeout: .seconds(10)) { if case .ready = store.phase { return true }; return false }
        store.rate(.yes, at: 0)
        assertCleanUpAvailabilityMatchesFresh(store)
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) {
            guard case .ready = store.phase else { return false }
            return store.photosBatch != nil && store.items.count == 2
                && !store.isSessionTransitioning && !store.photosBrowser.isOpening
        }
        assertCleanUpAvailabilityMatchesFresh(store)
        XCTAssertTrue(store.canRate)
        XCTAssertTrue(store.canExport)
        XCTAssertFalse(store.canCleanUp)
        XCTAssertFalse(store.canOrganizeSource)
        XCTAssertFalse(store.canRenameSource)
        XCTAssertFalse(store.exportWillStart(mode: .move))
        XCTAssertFalse(store.exportWillStart(mode: .metadataXMP))
        store.requestCleanUp(.selection)
        store.performCleanUp(.selection)
        store.presentMetadataFileRenaming()
        XCTAssertNil(store.pendingCleanUp)
        XCTAssertFalse(store.isRenamePresented)
        XCTAssertTrue(store.items.allSatisfy { FileManager.default.fileExists(atPath: $0.primaryURL.path) })
        store.rate(.no, at: 0)
        assertCleanUpAvailabilityMatchesFresh(store)
        store.openFolder(fixture.ordinaryFolder)
        try await waitUntil(timeout: .seconds(10)) { store.photosBatch == nil && store.items.count == 1 && !store.isFileOperationRunning }
        assertCleanUpAvailabilityMatchesFresh(store)
        XCTAssertEqual(store.items.first?.rating, .yes)
        XCTAssertTrue(store.canCleanUp)
        XCTAssertTrue(store.canRenameSource)
        let decisions = try await fixture.decisions.load()
        XCTAssertTrue(decisions.values.contains { $0.rating == .no })
        store.closeSession()
        try await waitUntil(timeout: .seconds(10)) { store.sourceFolder == nil && store.items.isEmpty }
        assertCleanUpAvailabilityMatchesFresh(store)
        store.beginTerminationPreparation()
    }

    func testCancellationAndDownloadFailureKeepExistingSession() async throws {
        let fixture = try Fixture(total: 2)
        defer { fixture.remove() }
        let store = fixture.store()
        store.openFolder(fixture.ordinaryFolder)
        try await waitUntil(timeout: .seconds(10)) { if case .ready = store.phase { return true }; return false }
        store.rate(.yes, at: 0)
        let original = store.sourceFolder
        await store.photosBrowser.load()
        await fixture.library.setMode(.slow)
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { store.photosBrowser.isOpening }
        store.cancelPhotosOpening()
        try await waitUntil(timeout: .seconds(10)) { !store.photosBrowser.isOpening }
        XCTAssertEqual(store.sourceFolder, original)
        XCTAssertNil(store.photosBatch)
        XCTAssertEqual(store.items.first?.rating, .yes)
        await fixture.library.setMode(.failure)
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { !store.photosBrowser.isOpening }
        XCTAssertNotNil(store.photosBrowser.error)
        XCTAssertEqual(store.sourceFolder, original)
        XCTAssertTrue(store.canRate)
        XCTAssertFalse(store.isFileOperationRunning)
    }

    func testRescanDownloadRetryKeepsThePinnedSelection() async throws {
        let fixture = try Fixture(total: 102)
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { store.items.count == 102 && !store.isFileOperationRunning }
        let activeSnapshot = try XCTUnwrap(store.photosBatch?.snapshot)
        let activeFolder = store.sourceFolder
        // An abandoned chooser selection must not take over the retry.
        store.photosBrowser.query.newestFirst = false
        await store.photosBrowser.load()
        await fixture.library.setMode(.cloud)
        store.rescan()
        try await waitUntil(timeout: .seconds(10)) { !store.photosBrowser.isOpening }
        XCTAssertNotNil(store.photosBrowser.failure)
        XCTAssertEqual(store.sourceFolder, activeFolder, "Failure retains the current review.")
        XCTAssertEqual(store.photosBrowser.snapshot?.id, activeSnapshot.id)
        XCTAssertEqual(store.photosBrowser.query, activeSnapshot.query)
        await fixture.library.setMode(.normal)
        store.allowPhotosDownloads()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { store.sourceFolder != activeFolder && store.items.count == 102 && !store.isFileOperationRunning }
        XCTAssertEqual(store.photosBatch?.snapshot.id, activeSnapshot.id)
        let networkChoices = await fixture.library.networkChoices
        XCTAssertEqual(networkChoices, [false, false, true])
    }

    func testFailedDecisionSaveBlocksSwitchAndRetriesWithoutDiscardingRatings() async throws {
        let fixture = try Fixture(total: 2)
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { if case .ready = store.phase { return true }; return false }
        _ = await store.saveSessionForTermination()
        let json = fixture.decisionsDirectory.appendingPathComponent("decisions.json")
        let goodBytes = try Data(contentsOf: json)
        try Data("damaged checkpoint".utf8).write(to: json)
        store.rate(.no, at: 0)
        let original = store.sourceFolder
        store.openFolder(fixture.ordinaryFolder)
        try await waitUntil(timeout: .seconds(10)) { !store.isSessionTransitioning }
        XCTAssertEqual(store.sourceFolder, original)
        XCTAssertNotNil(store.persistenceWarning)
        XCTAssertEqual(store.items.first?.rating, .no)
        XCTAssertEqual(try Data(contentsOf: json), Data("damaged checkpoint".utf8))
        try goodBytes.write(to: json)
        store.retryPersistence()
        try await waitUntil(timeout: .seconds(10)) { store.persistenceWarning == nil }
        let decisions = try await fixture.decisions.load()
        XCTAssertTrue(decisions.values.contains { $0.rating == .no })
    }

    func testDecisionsMergeAcrossStoreInstancesAndRejectCorruptData() async throws {
        let fixture = try Fixture(total: 1)
        defer { fixture.remove() }
        let a = PhotosReviewDecisions(directory: fixture.decisionsDirectory)
        let b = PhotosReviewDecisions(directory: fixture.decisionsDirectory)
        let yes = PhotosReviewDecision(.init(fileID: "ignored", rating: .yes, ratedAt: Date()))
        async let saveA = a.save(["asset-a": yes])
        async let saveB = b.save(["asset-b": yes])
        _ = try await (saveA, saveB)
        let combined = try await a.load()
        XCTAssertEqual(combined.count, 2)
        let json = fixture.decisionsDirectory.appendingPathComponent("decisions.json")
        let bad = Data("{\"version\":99,\"assets\":{}}".utf8)
        try bad.write(to: json)
        do { try await b.save(["asset-c": yes]); XCTFail("Unknown schema must remain untouched") } catch {}
        XCTAssertEqual(try Data(contentsOf: json), bad)
    }

    func testLateOlderCheckpointCannotReplaceNewerDecisions() async throws {
        let fixture = try Fixture(total: 1)
        defer { fixture.remove() }
        let writer = UUID()
        let yes = PhotosReviewDecision(.init(fileID: "ignored", rating: .yes, ratedAt: Date()))
        let no = PhotosReviewDecision(.init(fileID: "ignored", rating: .no, ratedAt: Date()))
        let newer = try await fixture.decisions.save(["asset": yes], writerID: writer, sequence: 2)
        let stale = try await fixture.decisions.save(["asset": no], writerID: writer, sequence: 1)
        XCTAssertTrue(newer)
        XCTAssertFalse(stale)
        let saved = try await fixture.decisions.load(assetIDs: ["asset"])
        XCTAssertEqual(saved["asset"]?.rating, .yes)
    }

    func testClearStarsAndLabelsSavesLocalReviewMetadataAndKeepsOtherAssets() async throws {
        let fixture = try Fixture(total: 105)
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) {
            guard case .ready = store.phase else { return false }
            return store.items.count == 105 && !store.isFileOperationRunning
        }
        let outside = "asset-outside"
        let blue = PhotosReviewDecision(.init(fileID: outside, rating: .undecided, ratedAt: nil,
                                              colorLabel: .blue, colorChangedAt: Date()))
        _ = try await fixture.decisions.save([outside: blue])
        store.rate(.yes, at: 0)
        store.setStarRating(.four, at: 0)
        store.setColorLabel(.red, at: 1)
        let first = try XCTUnwrap(store.photosBatch?.assetIDsByPath[store.items[0].primaryURL.path])
        let second = try XCTUnwrap(store.photosBatch?.assetIDsByPath[store.items[1].primaryURL.path])
        XCTAssertTrue(store.canClearArchiveStarsAndLabels)
        store.requestClearStarsAndLabels()
        _ = await store.saveSessionForTermination()
        let saved = try await fixture.decisions.load()
        XCTAssertEqual(saved[first]?.rating, .yes, "decisions stay")
        XCTAssertNil(saved[first]?.stars)
        XCTAssertNil(saved[second]?.color)
        XCTAssertEqual(saved[outside]?.color, .blue, "assets outside the loaded selection survive the merge")
    }

    /// A Yes restored from the Photos decision store when a batch reopens is
    /// not the photographer's mark.
    func testRestoredPhotosDecisionRecordsNoUsageMark() async throws {
        let fixture = try Fixture(total: 5)
        defer { fixture.remove() }
        let first = fixture.store()
        await first.photosBrowser.load()
        first.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) { if case .ready = first.phase { return true }; return false }
        first.rate(.yes, at: 0)
        _ = await first.saveSessionForTermination()

        let reopened = fixture.store()
        reopened.usageCounts.prepareForLaunch { false }
        await reopened.photosBrowser.load()
        reopened.openPhotosSelection()
        try await waitUntil(timeout: .seconds(10)) {
            guard case .ready = reopened.phase else { return false }
            return reopened.items.count == 5 && !reopened.isFileOperationRunning
        }
        XCTAssertEqual(reopened.items.filter { $0.rating == .yes }.count, 1)
        XCTAssertNil(reopened.usageCounts.state.firstMark)
        XCTAssertNotNil(reopened.usageCounts.state.firstPhotos)
    }

    private struct Fixture {
        let root: URL
        let ordinaryFolder: URL
        let decisionsDirectory: URL
        let decisions: PhotosReviewDecisions
        let library: FakePhotosLibrary
        let defaults: UserDefaults
        init(total: Int) throws {
            root = URL(fileURLWithPath: "/private/tmp/LouppePhotos-\(UUID().uuidString)")
            ordinaryFolder = root.appendingPathComponent("Ordinary")
            decisionsDirectory = root.appendingPathComponent("Decisions")
            decisions = PhotosReviewDecisions(directory: decisionsDirectory)
            let image = repositoryRoot
                .appendingPathComponent("Tests/Fixtures/ModernImages/square.webp")
            library = FakePhotosLibrary(root: root, image: image, total: total, decisions: decisions)
            defaults = temporaryDefaults()
            try FileManager.default.createDirectory(at: ordinaryFolder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: image, to: ordinaryFolder.appendingPathComponent("Photo.webp"))
        }
        @MainActor func store() -> SessionStore {
            SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                photosDecisions: decisions, photosLibrary: library,
                saveTrailingDelay: 60, saveMaximumDelay: 60,
                operationJournalDirectory: root.appendingPathComponent("Operations"), reviewDefaults: defaults)
        }
        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private actor FakePhotosLibrary: PhotosLibraryClient {
    enum Mode { case normal, slow, failure, cloud }
    var networkChoices: [Bool] = []
    private let root: URL
    private let image: URL
    private let total: Int
    private let decisions: PhotosReviewDecisions
    private var mode = Mode.normal
    init(root: URL, image: URL, total: Int, decisions: PhotosReviewDecisions) {
        self.root = root; self.image = image; self.total = total; self.decisions = decisions
    }
    func setMode(_ mode: Mode) { self.mode = mode }
    func authorize() {}
    func albums() -> [PhotosLibraryAlbum] { [] }
    func select(_ query: PhotosLibraryQuery) -> PhotosLibrarySnapshot {
        PhotosLibrarySnapshot(id: UUID(), count: total, title: "Fixture Photos", query: query)
    }
    func prepareSelection(snapshot: PhotosLibrarySnapshot, allowNetwork: Bool,
                          recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        networkChoices.append(allowNetwork)
        if mode == .cloud { throw PhotosLibraryError.iCloudDownloadRequired }
        if mode == .slow { try await Task.sleep(for: .seconds(30)) }
        if mode == .failure { throw CocoaError(.fileReadNoSuchFile) }
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var ids: [String: String] = [:]
        var dates: [String: Date] = [:]
        var items: [PhotoItem] = []
        let saved = try await decisions.load()
        for index in 0..<total {
            let url = folder.appendingPathComponent("\(index).webp")
            try FileManager.default.copyItem(at: image, to: url)
            ids[url.path] = "asset-\(index)"
            let date = Date(timeIntervalSince1970: Double(index))
            dates[url.path] = date
            let id = "photos:asset-\(index)"
            let file = PhotoFile(
                id: id, url: url, captureDate: date,
                captureDateEvidence: CaptureDateEvidence(date: date, source: .photosLibrary),
                cameraModel: nil, lensModel: nil, fileSize: 1)
            if let decision = saved["asset-\(index)"] { file.restoreMetadata(decision.metadata(fileID: id)) }
            items.append(PhotoItem(primaryFile: file))
        }
        return PhotosReviewBatch(folder: folder, snapshot: snapshot, assetIDsByPath: ids,
                                 decisions: saved, captureDatesByPath: dates, reviewItems: items)
    }
    func remove(_ batch: PhotosReviewBatch) { try? FileManager.default.removeItem(at: batch.folder) }
}
