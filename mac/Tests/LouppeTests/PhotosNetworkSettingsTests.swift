import Foundation
import XCTest
@testable import Louppe

@MainActor
final class PhotosNetworkSettingsTests: XCTestCase {
    func testQueuedImagesUseLatestConsentAtAdmission() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 10)
        let session = try XCTUnwrap(batch.mediaSession)
        await session.setNetwork(true)
        await fixture.provider.holdImageRequests()
        var tasks = [Task<PhotosReviewImage, Error>]()
        do {
            for index in [0, 2, 4, 6] {
                tasks.append(Task { try await session.image(assetID: "asset-\(index)", pixels: 384) })
            }
            try await wait { await fixture.provider.requests.images.count == 4 }
            tasks.append(Task { try await session.image(assetID: "asset-8", pixels: 384) })
            try await wait { await session.inFlightRequestCountForTesting == 5 }
            await session.setNetwork(false)
            await fixture.provider.releaseImageRequests()
            for task in tasks { _ = try await task.value }
            let requests = await fixture.provider.requests
            XCTAssertEqual(Array(requests.imageNetwork.prefix(4)), [true, true, true, true],
                "Already admitted requests keep their permission snapshot")
            XCTAssertEqual(requests.images.last, "asset-8")
            XCTAssertEqual(requests.imageNetwork.last, false,
                "A queued review request must observe revoked consent before starting")
        } catch {
            for task in tasks { task.cancel() }
            await fixture.provider.releaseImageRequests()
            await session.stop()
            throw error
        }
        await session.stop()
    }

    func testQueuedOriginalsUseLatestConsentAfterAwaitingFilename() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 10)
        let session = try XCTUnwrap(batch.mediaSession)
        let items = try XCTUnwrap(batch.reviewItems)
        await session.setNetwork(true)
        await fixture.provider.holdNextOriginalFilename()
        var tasks = [Task<PhotosOriginalLease, Error>]()
        do {
            tasks.append(Task { try await session.original(for: items[0]) })
            try await wait { await fixture.provider.originalFilenameIsHeld }
            tasks.append(Task { try await session.original(for: items[2]) })
            try await wait { await session.inFlightRequestCountForTesting == 2 }
            await session.setNetwork(false)
            await fixture.provider.releaseOriginalFilename()
            for task in tasks { let lease = try await task.value; await lease.close() }
            let requests = await fixture.provider.requests
            XCTAssertEqual(requests.originalNetwork, [false, false],
                "Both the filename wait and original-lane wait must observe revoked consent")
        } catch {
            for task in tasks { task.cancel() }
            await fixture.provider.releaseOriginalFilename()
            await session.stop()
            throw error
        }
        await session.stop()
    }

    func testFirstReviewDownloadsNothingWithoutAnAnswer() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        XCTAssertEqual(store.photosDownloadPermission, .notAsked)
        try await openSelection(store)
        let before = await fixture.provider.requests
        XCTAssertTrue(before.images.isEmpty)
        XCTAssertTrue(before.originals.isEmpty)
        try await assertCloudBlocked(XCTUnwrap(store.photosBatch?.mediaSession), item: store.items[1])
        XCTAssertEqual(fixture.store().photosDownloadPermission, .notAsked, "Opening a review isn't an answer")
    }

    func testChangingThePermissionKeepsTheReviewAndStartsNoOriginal() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await openSelection(store)
        let session = try XCTUnwrap(store.photosBatch?.mediaSession)
        let folder = store.sourceFolder
        let snapshotID = store.photosBatch?.snapshot.id
        store.rate(.yes, at: 1)
        store.setStarRating(.five, at: 1)
        store.setIndex(1)
        store.selectRange(to: 3)
        let currentIndex = store.currentIndex
        let selection = store.selectedIndices
        let generation = store.photosReviewGeneration

        store.allowPhotosDownloads()
        await store.waitForPhotosNetworkSettingsForTesting()
        XCTAssertNotEqual(store.photosReviewGeneration, generation, "Views load what was missing by this change")
        let originals = await fixture.provider.requests.originals
        XCTAssertTrue(originals.isEmpty, "The permission alone must not start a full-size download")
        _ = try await session.image(assetID: "asset-1", pixels: 384)
        let lease = try await session.original(for: store.items[1])
        XCTAssertEqual(try Data(contentsOf: lease.item.primaryURL), MockPhotosMedia.originalBytes("asset-1"))
        await lease.close()

        store.setPhotosDownloads(allowed: false)
        await store.waitForPhotosNetworkSettingsForTesting()
        // A fresh asset misses the representation cache after revocation.
        try await assertCloudBlocked(session, item: store.items[3])

        XCTAssertEqual(store.sourceFolder, folder)
        XCTAssertEqual(store.photosBatch?.snapshot.id, snapshotID)
        XCTAssertEqual(store.items.count, 2_003)
        XCTAssertEqual(store.items[1].rating, .yes)
        XCTAssertEqual(store.items[1].primaryFile.starRating, .five)
        XCTAssertEqual(store.currentIndex, currentIndex)
        XCTAssertEqual(store.selectedIndices, selection)
        let preparations = await fixture.library.selectionRequests
        XCTAssertEqual(preparations, 1, "Changing Settings must not reopen the source")
    }

    func testRememberedPermissionAppliesToFutureReviews() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        fixture.store().allowPhotosDownloads()
        let allowed = fixture.store()
        try await openSelection(allowed)
        _ = try await XCTUnwrap(allowed.photosBatch?.mediaSession).image(assetID: "asset-1", pixels: 384)

        allowed.setPhotosDownloads(allowed: false)
        let refused = fixture.store()
        XCTAssertEqual(refused.photosDownloadPermission, .off)
        try await openSelection(refused)
        try await assertCloudBlocked(XCTUnwrap(refused.photosBatch?.mediaSession), item: refused.items[1])
    }

    func testRapidTogglesWhilePreparingAndReplacingSessionsUseLatestConsent() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.allowPhotosDownloads()
        try await openSelection(store)
        let firstFolder = store.sourceFolder

        await fixture.library.holdNextSelection()
        store.openPhotosSelection()
        try await wait { await fixture.library.selectionIsHeld }
        // The held batch has already captured a yes. Settings now change
        // repeatedly while the outgoing session remains available.
        for _ in 0..<12 {
            store.setPhotosDownloads(allowed: false)
            store.allowPhotosDownloads()
        }
        store.setPhotosDownloads(allowed: false)
        XCTAssertEqual(store.sourceFolder, firstFolder)
        await fixture.library.releaseSelection()
        try await wait { ready(store) && store.sourceFolder != firstFolder }
        await store.waitForPhotosNetworkSettingsForTesting()
        try await assertCloudBlocked(XCTUnwrap(store.photosBatch?.mediaSession), item: store.items[1])

        // Queue another permission update and immediately replace the session.
        // Late updates bound to the outgoing actor cannot change the new one.
        let secondFolder = store.sourceFolder
        store.allowPhotosDownloads()
        store.setPhotosDownloads(allowed: false)
        store.openPhotosSelection()
        try await wait { ready(store) && store.sourceFolder != secondFolder }
        await store.waitForPhotosNetworkSettingsForTesting()
        try await assertCloudBlocked(XCTUnwrap(store.photosBatch?.mediaSession), item: store.items[1])
        let beforeLateTasks = store.photosReviewGeneration
        await Task.yield()
        XCTAssertEqual(store.photosReviewGeneration, beforeLateTasks,
                       "A retired session's completion must not refresh the current review")
        XCTAssertEqual(fixture.store().photosDownloadPermission, .off)
    }

    private func assertCloudBlocked(_ session: PhotosMediaSession, item: PhotoItem) async throws {
        do {
            _ = try await session.image(assetID: XCTUnwrap(item.primaryFile.photosMedia?.assetID), pixels: 384)
            XCTFail("iCloud pictures require the permission")
        } catch PhotosRepresentationError.cloud {}
        do {
            let lease = try await session.original(for: item)
            await lease.close()
            XCTFail("iCloud originals require the permission")
        } catch PhotosLibraryError.iCloudDownloadRequired {}
    }

    private func openSelection(_ store: SessionStore) async throws {
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await wait { ready(store) }
    }

    private func ready(_ store: SessionStore) -> Bool {
        if case .ready = store.phase {
            return store.items.count == 2_003 && !store.isFileOperationRunning && !store.photosBrowser.isOpening
        }
        return false
    }

    private func wait(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !(await predicate()) {
            guard Date() < deadline else { throw SettingsTestError.timedOut }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private enum SettingsTestError: Error { case timedOut }
}
