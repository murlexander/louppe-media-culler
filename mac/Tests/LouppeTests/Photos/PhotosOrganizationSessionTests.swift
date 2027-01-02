import Combine
import Foundation
import Photos
import XCTest
@testable import Louppe

@MainActor
final class PhotosOrganizationSessionTests: XCTestCase {
    func testCurrentFallbackHoldsSharedGateThroughCancellationAndVerification() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient(held: true)
        let store = makeStore(fixture, client)
        try await open(store)
        store.currentIndex = 12
        store.presentPhotosOrganization()
        try await choosing(store)
        XCTAssertEqual(store.photosOrganizationModel.selectionLabel, L10n.text("Current item"))
        XCTAssertEqual(store.photosOrganizationModel.scopeCounts[.selected], 1)
        store.confirmPhotosOrganization(draft(.selected))
        try await wait { await client.hasStarted }
        XCTAssertEqual(store.activeFileOperation, .photosOrganization)
        XCTAssertTrue(store.isPreventingIdleSystemSleep)
        XCTAssertFalse(store.canRate)
        XCTAssertFalse(store.canExport)
        // PhotoKit work runs on the progress panel; the review sheet closed.
        XCTAssertFalse(store.isPhotosOrganizationPresented)
        XCTAssertEqual(store.progressFlow?.kind, .addToAlbum)
        XCTAssertTrue(store.isProgressFlowLocking)
        store.cancelPhotosOrganization()
        XCTAssertTrue(store.isPhotosOrganizationCancelling, "The panel's ✕ shows Cancelling…")
        // The closing sheet's dismissal callback keeps the running job.
        store.dismissPhotosOrganization()
        XCTAssertEqual(store.activeFileOperation, .photosOrganization,
                       "Cancellation must not release the gate before a submitted update settles")
        let requestedIDs = await client.identifiers()
        XCTAssertEqual(requestedIDs, ["asset-12"])
        await client.release()
        try await finished(store)
        XCTAssertNil(store.activeFileOperation)
        XCTAssertFalse(store.isPreventingIdleSystemSleep)
        guard case .finished(let report) = store.photosOrganizationModel.phase else { return XCTFail() }
        XCTAssertEqual(report.disposition, .cancelled)
        XCTAssertEqual(report.unprocessed, 1)
        XCTAssertNil(store.progressFlow)
        XCTAssertTrue(store.isPhotosOrganizationResultPending, "The report waits for a sheet-free window")
        XCTAssertTrue(store.isProgressFlowLocking, "and the window stays locked until it opens")
        store.presentPendingPhotosOrganizationResult()
        XCTAssertTrue(store.isPhotosOrganizationPresented, "The album sheet reopens on its report")
        XCTAssertTrue(store.isProgressFlowLocking, "The lock holds until the report attaches")
        store.followUpSheetDidAttach()
        XCTAssertFalse(store.isPhotosOrganizationResultPending)
        XCTAssertFalse(store.isProgressFlowLocking)
        store.dismissPhotosOrganization()
        XCTAssertFalse(store.isSessionCommandPresentationActive)
    }

    func testSnapshotSelectionAndDecisionsSurviveAdditiveOrganization() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        let store = makeStore(fixture, client)
        try await open(store)
        store.currentIndex = 3
        store.setStarRating(.four, at: 3)
        store.toggleSelection(of: 2)
        store.toggleSelection(of: 7)
        let originalOrder = store.items.map(\.id)
        let originalSelection = store.selectedIndices
        store.presentPhotosOrganization()
        try await choosing(store)
        // A direct model mutation cannot substitute the reviewed snapshot's IDs.
        store.clearSelection()
        store.toggleSelection(of: 9)
        store.confirmPhotosOrganization(draft(.selected))
        try await finished(store)
        let requestedIDs = await client.identifiers()
        XCTAssertEqual(requestedIDs, ["asset-2", "asset-3", "asset-7"])
        XCTAssertEqual(store.items.map(\.id), originalOrder)
        XCTAssertEqual(store.currentIndex, 3)
        XCTAssertEqual(store.items[3].primaryFile.starRating, .four)
        let decisions = try await fixture.decisions.load(assetIDs: ["asset-3"])
        XCTAssertEqual(decisions["asset-3"]?.stars, .four, "Decision checkpoint precedes PhotoKit changes")
        XCTAssertEqual(originalSelection, [2, 3, 7])
        XCTAssertEqual(store.selectedIndices, [3, 9], "Album addition must not rewrite local selection")
        store.dismissPhotosOrganization()
        store.undo()
        XCTAssertNil(store.items[3].primaryFile.starRating, "Existing review Undo remains usable")
        _ = await store.saveSessionForTermination()
    }

    func testAllScopeIsExactAndDoesNotRequestOriginals() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        let store = makeStore(fixture, client)
        try await open(store)
        store.presentPhotosOrganization()
        try await choosing(store)
        store.confirmPhotosOrganization(draft(.all))
        try await finished(store)
        let ids = await client.identifiers()
        XCTAssertEqual(ids, (0..<2_003).map { "asset-\($0)" })
        let requests = await fixture.provider.requests
        XCTAssertTrue(requests.originals.isEmpty)
        XCTAssertTrue(requests.filenames.isEmpty)
        guard case .finished(let report) = store.photosOrganizationModel.phase else { return XCTFail() }
        XCTAssertEqual(report.disposition, .completed)
        XCTAssertEqual(report.verified, 2_003)
    }

    func testFilteredScopeRetainsItsExactSnapshotWhenLiveFilterChanges() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        let store = makeStore(fixture, client)
        try await open(store)
        store.rate(.yes, at: 5)
        store.rate(.yes, at: 10)
        store.filter.excludedDecisionStates = [.no, .undecided, .mixed]
        XCTAssertEqual(Set(store.visibleIndices), [5, 10])
        store.presentPhotosOrganization()
        try await choosing(store)
        XCTAssertEqual(store.photosOrganizationModel.scopeCounts[.filtered], 2)
        store.filter = PhotoFilter()
        store.confirmPhotosOrganization(draft(.filtered))
        try await finished(store)
        let ids = await client.identifiers()
        XCTAssertEqual(Set(ids), ["asset-5", "asset-10"])
        XCTAssertEqual(store.visibleIndices.count, 2_003)
        store.dismissPhotosOrganization()
        _ = await store.saveSessionForTermination()
    }

    func testReplacedReviewCannotExecuteOldConfirmedScope() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        let store = makeStore(fixture, client)
        try await open(store)
        let old = store.sourceFolder
        store.presentPhotosOrganization()
        try await choosing(store)
        store.openPhotosSelection()
        try await wait { store.sourceFolder != old && !store.isFileOperationRunning }
        // Opening the other selection retires the review with its session;
        // a late confirmation of its scope does nothing.
        XCTAssertFalse(store.isPhotosOrganizationPresented)
        store.confirmPhotosOrganization(draft(.selected))
        if case .working = store.photosOrganizationModel.phase { XCTFail("The old scope never runs") }
        let started = await client.hasStarted
        XCTAssertFalse(started)
        XCTAssertNil(store.activeFileOperation)
    }

    func testFailedDecisionSaveBlocksAlbumMutationAndPreservesUnpublishedDecision() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        let store = makeStore(fixture, client)
        try await open(store)
        _ = await store.saveSessionForTermination()
        let json = fixture.root.appendingPathComponent("Decisions/decisions.json")
        let good = try Data(contentsOf: json)
        let damaged = Data("invalid decision checkpoint".utf8)
        try damaged.write(to: json)
        store.rate(.yes, at: 5)
        store.presentPhotosOrganization()
        try await choosing(store)
        store.confirmPhotosOrganization(draft(.selected))
        try await finished(store)
        let started = await client.hasStarted
        XCTAssertFalse(started)
        XCTAssertEqual(store.items[5].rating, .yes)
        XCTAssertNotNil(store.persistenceWarning)
        XCTAssertEqual(try Data(contentsOf: json), damaged)
        guard case .finished(let report) = store.photosOrganizationModel.phase else { return XCTFail() }
        XCTAssertEqual(report.disposition, .failed)
        try good.write(to: json)
        store.retryPersistence()
        try await wait { store.persistenceWarning == nil }
    }

    func testRevokedHierarchyIsVisibleAndCanReloadWithoutMutation() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let client = SessionAlbumClient()
        await client.setHierarchyDenied(true)
        let store = makeStore(fixture, client)
        try await open(store)
        store.presentPhotosOrganization()
        try await choosing(store)
        XCTAssertNotNil(store.photosOrganizationModel.hierarchyError)
        XCTAssertFalse(store.photosOrganizationModel.canCreateTopLevelAlbum)
        let started = await client.hasStarted
        XCTAssertFalse(started)
        await client.setHierarchyDenied(false)
        store.reloadPhotosOrganization()
        try await choosing(store)
        XCTAssertNil(store.photosOrganizationModel.hierarchyError)
        XCTAssertEqual(store.photosOrganizationModel.hierarchy.map(\.id), ["destination"])
        store.dismissPhotosOrganization()
        XCTAssertNil(store.activeFileOperation)
    }

    func testCompletionRequiresVerifiedDestinationPlacementAndMembershipNotAcknowledgement() {
        var result = PhotosOrganizationResult()
        result.requestedCount = 2
        result.acknowledgedAddedAssetIdentifiers = ["one", "two"]
        result.verifiedAssetIdentifiers = ["one", "two"]
        result.destinationVerified = true
        result.placementVerified = false
        result.createdAlbumIdentifier = "candidate"
        var report = PhotosOrganizationPresentation.report(result, destinationPath: "Photos Library › Test")
        XCTAssertEqual(report.disposition, .partial)
        XCTAssertNotNil(report.message)
        result.placementVerified = true
        report = PhotosOrganizationPresentation.report(result, destinationPath: nil)
        XCTAssertEqual(report.disposition, .completed)
        result.completion = .stopped
        result.issue = .changeFailed("Callback failed despite observable membership")
        report = PhotosOrganizationPresentation.report(result, destinationPath: nil)
        XCTAssertEqual(report.disposition, .partial)
        XCTAssertTrue(report.message?.contains("Callback failed") == true)
        result.verifiedAssetIdentifiers = ["one"]
        result.unverifiedAssetIdentifiers = ["two"]
        result.uncertainAssetIdentifiers = ["two"]
        report = PhotosOrganizationPresentation.report(result, destinationPath: nil)
        XCTAssertEqual(report.verified, 1)
        XCTAssertEqual(report.uncertain, 1)
        XCTAssertNotNil(report.message)
    }

    func testDeletingTakesExactlyTheConfirmedNoItemsAndLeavesAUsableReview() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        await fixture.deletion.set(locked: ["asset-8"], bursts: ["asset-9": ["unseen-shot"]])
        let store = fixture.store()
        try await open(store)
        store.setStarRating(.two, at: 5)
        for index in [5, 7, 8, 9] { store.rate(.no, at: index) }
        store.rate(.yes, at: 6)
        store.currentIndex = 7
        store.cleanUpScope = .all
        try await confirm(store, .trashNo)
        let plan = try XCTUnwrap(store.photosDeletionPlan)
        XCTAssertEqual(plan.assetIDs, ["asset-5", "asset-7"])
        XCTAssertEqual([plan.lockedCount, plan.burstCount], [1, 1], "A shared item and a burst shot stay and are counted")
        try await perform(store, .trashNo)
        var requests = await fixture.deletion.requests
        XCTAssertEqual(requests, [["asset-5", "asset-7"]], "One request, so macOS asks once, and never a Yes")
        XCTAssertNil(store.cleanUpError)
        XCTAssertEqual(store.items.count, 2_001)
        XCTAssertEqual(store.items[store.currentIndex].primaryFile.photosMedia?.assetID, "asset-8")
        XCTAssertEqual(store.decisionCounterMismatchesForTesting, [])
        let decisions = try await fixture.decisions.load(assetIDs: ["asset-5", "asset-6"])
        XCTAssertEqual(decisions["asset-5"]?.rating, .no, "A recovered item gets its marks back")
        XCTAssertEqual(decisions["asset-5"]?.stars, .two)
        XCTAssertEqual(decisions["asset-6"]?.rating, .yes)

        // The steps left are about items that are still here.
        for _ in 0..<3 { store.undo() }
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(store.items.allSatisfy { $0.rating == .undecided })

        // A second deletion, and a Rescan that no longer uses the list pinned before the first.
        store.setSelection([0, 1])
        try await confirm(store, .selection)
        try await perform(store, .selection)
        requests = await fixture.deletion.requests
        XCTAssertEqual(requests.last, ["asset-0", "asset-1"])
        let snapshot = store.photosBatch?.snapshot.id
        store.rescan()
        try await wait { store.photosBatch?.snapshot.id != snapshot && !store.isFileOperationRunning }
        _ = await store.saveSessionForTermination()
    }

    func testAChangeAfterTheConfirmationDeletesNothing() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await open(store)
        store.cleanUpScope = .all
        for index in 0..<3 { store.rate(.no, at: index) }
        try await confirm(store, .trashNo)
        store.rate(.yes, at: 1)
        try await perform(store, .trashNo)
        XCTAssertNotNil(store.cleanUpError)
        store.dismissCleanUpError()
        // The library changes: a named item turns into the cover of a burst.
        try await confirm(store, .trashNo)
        await fixture.deletion.set(bursts: ["asset-0": ["new-shot"]])
        try await perform(store, .trashNo)
        XCTAssertNotNil(store.cleanUpError)
        let requests = await fixture.deletion.requests
        XCTAssertEqual(requests, [])
        XCTAssertEqual(store.items.count, 2_003)
        _ = await store.saveSessionForTermination()
    }

    func testDeclinedPartialAndUncheckedDeletionsKeepWhatPhotosKept() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await open(store)
        store.setSelection([2, 3, 4])
        await fixture.deletion.answer(PHPhotosError(.userCancelled))
        try await confirm(store, .selection)
        try await perform(store, .selection)
        XCTAssertNil(store.cleanUpError, "No to macOS's question is no error")
        XCTAssertEqual(store.items.count, 2_003)
        XCTAssertEqual(store.selectedIndices, [2, 3, 4])

        await fixture.deletion.answer(CocoaError(.fileWriteUnknown), keeping: ["asset-3"])
        try await confirm(store, .selection)
        try await perform(store, .selection)
        XCTAssertNotNil(store.cleanUpError)
        XCTAssertEqual(store.items.count, 2_001)
        XCTAssertEqual(store.items[2].primaryFile.photosMedia?.assetID, "asset-3")
        store.dismissCleanUpError()

        await fixture.deletion.answer(losingAccess: true)
        store.setSelection([2])
        store.photosDeletionPlan = PhotosDeletionPlan(mode: .selection, candidates: [.init(assetID: "asset-3", rating: .undecided)],
                                                      deletability: ["asset-3": .init(isFree: true)])
        try await perform(store, .selection)
        XCTAssertNotNil(store.cleanUpError)
        XCTAssertEqual(store.items.count, 2_001, "Without access a missing answer is not a deleted item")
        _ = await store.saveSessionForTermination()
    }

    func testABurstGoesOnlyAsAWhole() {
        let candidates = ["cover", "shot", "other", "lone"].map { PhotosDeletionPlan.Candidate(assetID: $0, rating: .no) }
        let says: [String: PhotosDeletability] = ["cover": .init(isFree: true, brings: ["shot"]), "shot": .init(isFree: true, brings: ["cover"]),
                                                  "other": .init(isFree: true, brings: ["kept"]), "lone": .init(isFree: true)]
        let whole = PhotosDeletionPlan(mode: .trashNo, candidates: candidates, deletability: says)
        XCTAssertEqual(whole.assetIDs, ["cover", "shot", "lone"])
        XCTAssertEqual(whole.burstCount, 1)
        for left in ["cover", "shot"] {
            let part = PhotosDeletionPlan(mode: .trashNo, candidates: candidates.filter { $0.assetID != left }, deletability: says)
            XCTAssertEqual(part.assetIDs, ["lone"], "Without \(left) the rest of its burst stays")
            XCTAssertEqual(part.burstCount, 2)
        }
    }

    private func confirm(_ store: SessionStore, _ mode: CleanUpMode) async throws {
        store.requestCleanUp(mode)
        XCTAssertEqual(store.activeFileOperation, .photosDeletion)
        try await wait { !store.isFileOperationRunning }
        XCTAssertEqual(store.pendingCleanUp, mode)
    }
    private func perform(_ store: SessionStore, _ mode: CleanUpMode) async throws {
        store.performCleanUp(mode)
        XCTAssertFalse(store.canRate)
        XCTAssertTrue(store.isProgressFlowLocking)
        try await wait { !store.isFileOperationRunning }
    }

    private func makeStore(_ fixture: LazyPhotosFixture, _ client: SessionAlbumClient) -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: fixture.root.appendingPathComponent("Backups")),
            photosDecisions: fixture.decisions, photosLibrary: fixture.library, photosOrganization: client, photosDeletion: fixture.deletion,
            operationJournalDirectory: fixture.journals, reviewDefaults: fixture.defaults)
    }
    private func draft(_ scope: SourceOrganizationScope) -> PhotosOrganizationDraft {
        .init(scope: scope, destination: .existingAlbum(localIdentifier: "destination"))
    }
    private func open(_ store: SessionStore) async throws {
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await wait { store.items.count == 2_003 && !store.isFileOperationRunning }
    }
    private func choosing(_ store: SessionStore) async throws {
        try await wait { if case .choosing = store.photosOrganizationModel.phase { return true }; return false }
    }
    private func finished(_ store: SessionStore) async throws {
        try await wait {
            if case .finished = store.photosOrganizationModel.phase { return !store.isFileOperationRunning }
            return false
        }
    }
    private func wait(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !(await predicate()) {
            guard Date() < deadline else { throw SessionAlbumError.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private enum SessionAlbumError: Error { case timeout }

@MainActor final class AttachLog { var values: [Bool] = [] }
private actor SessionAlbumClient: PhotosLibraryOrganizationClient {
    private var continuation: CheckedContinuation<Void, Never>?
    private var requested: [String] = []
    private var denied = false
    private let held: Bool
    /// The album's location can't be verified: a partial report, which
    /// keeps its sheet.
    private let unverifiedPlacement: Bool
    private(set) var hasStarted = false
    init(held: Bool = false, unverifiedPlacement: Bool = false) {
        self.held = held
        self.unverifiedPlacement = unverifiedPlacement
    }
    func setHierarchyDenied(_ value: Bool) { denied = value }
    func hierarchy() throws -> [PhotosOrganizationCollection] {
        if denied { throw PhotosOrganizationIssue.permissionDenied }
        return [.init(id: "destination", title: "Test Album", parentIdentifier: nil,
            kind: .album, canAddAssets: true, canCreateAlbum: false)]
    }
    func execute(_ plan: PhotosOrganizationPlan, cancellation: CancelFlag,
                 progress: @escaping @Sendable (PhotosOrganizationProgress) -> Void) async -> PhotosOrganizationResult {
        requested = plan.assetIdentifiers
        hasStarted = true
        if held {
            await withCheckedContinuation { continuation = $0 }
        }
        var result = PhotosOrganizationResult()
        result.requestedCount = requested.count
        result.destinationIdentifier = "destination"
        if cancellation.isSet {
            result.completion = .cancelled
            result.unprocessedAssetIdentifiers = requested
        } else {
            result.verifiedAssetIdentifiers = requested
            result.destinationVerified = true
            result.placementVerified = !unverifiedPlacement
        }
        return result
    }
    func identifiers() -> [String] { requested }
    func release() { continuation?.resume(); continuation = nil }
}

final class PhotosOrganizationChoicesTests: XCTestCase, @unchecked Sendable {
    func testExactHierarchyAndDuplicateTitlesStayDisambiguatedWithCachedLookup() async throws {
        let nodes: [PhotosOrganizationCollection] = [
            .init(id: "a", title: "Archive", parentIdentifier: nil, kind: .folder, canAddAssets: false, canCreateAlbum: true),
            .init(id: "b", title: "Archive", parentIdentifier: nil, kind: .folder, canAddAssets: false, canCreateAlbum: true),
            .init(id: "one", title: "Shoot", parentIdentifier: "a", kind: .album, canAddAssets: true, canCreateAlbum: false),
            .init(id: "two", title: "Shoot", parentIdentifier: "b", kind: .album, canAddAssets: true, canCreateAlbum: false),
            .init(id: "readonly", title: "Read only", parentIdentifier: "a", kind: .album, canAddAssets: false, canCreateAlbum: false)]
        let choices = try await Task.detached { try PhotosOrganizationChoices.prepare(nodes) }.value
        XCTAssertEqual(choices.albums.map(\.id), ["one", "two"])
        XCTAssertEqual(choices.folders.map(\.id), ["a", "b"])
        XCTAssertNotEqual(choices.albumsByID["one"]?.label, choices.albumsByID["two"]?.label)
        XCTAssertTrue(choices.albumsByID["one"]?.label.contains("one") == true)
        XCTAssertNil(choices.albumsByID["readonly"])
        XCTAssertEqual(PhotosOrganizationPresentation.destinationPath(.existingAlbum(localIdentifier: "two"), choices: choices),
                       choices.albumsByID["two"]?.label)
        XCTAssertNil(PhotosOrganizationPresentation.destinationPath(.existingAlbum(localIdentifier: "missing"), choices: choices))
    }

    func testMalformedAncestryAndDisplayBudgetAreRejectedWithoutPartialChoices() throws {
        let invalid: [[PhotosOrganizationCollection]] = [
            [.init(id: "a", title: "A", parentIdentifier: "missing", kind: .album, canAddAssets: true, canCreateAlbum: false)],
            [.init(id: "a", title: "A", parentIdentifier: "a", kind: .folder, canAddAssets: false, canCreateAlbum: true)],
            [.init(id: "a", title: "A", parentIdentifier: nil, kind: .album, canAddAssets: true, canCreateAlbum: false),
             .init(id: "a", title: "B", parentIdentifier: nil, kind: .album, canAddAssets: true, canCreateAlbum: false)]]
        for nodes in invalid { XCTAssertThrowsError(try PhotosOrganizationChoices.prepare(nodes)) }
        XCTAssertThrowsError(try PhotosOrganizationChoices.prepare([
            .init(id: "a", title: String(repeating: "X", count: 100), parentIdentifier: nil,
                  kind: .album, canAddAssets: true, canCreateAlbum: false)], maximumPathBytes: 20))
    }
}
