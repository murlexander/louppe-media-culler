import AppKit
import Photos
import SwiftUI
import XCTest
@testable import Louppe

final class PhotosImageRequestTests: XCTestCase, @unchecked Sendable {
    func testNetworkRequiredCallbackErrorIsCloudWithoutACloudFlagOrNetworkConsent() async throws {
        let error = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.networkAccessRequired.rawValue)
        XCTAssertEqual(error.code, 3164)
        let request = PhotosImageRequest(cancel: { _ in })
        do {
            _ = try await request.read { reply in
                reply(nil, [PHImageErrorKey: error])
                return 16
            }
            XCTFail("Local-only PhotoKit network-required failure must offer explicit review consent")
        } catch PhotosRepresentationError.cloud {}
        XCTAssertFalse(ApplePhotosMediaProvider.options(network: false).isNetworkAccessAllowed)
    }

    func testOtherPhotoKitCallbackErrorsKeepTheirActionableFailure() async throws {
        let expected = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.accessUserDenied.rawValue)
        let request = PhotosImageRequest(cancel: { _ in })
        do {
            _ = try await request.read { reply in
                reply(nil, [PHImageErrorKey: expected])
                return 15
            }
            XCTFail("Permission failure must remain visible")
        } catch {
            XCTAssertEqual((error as NSError).domain, expected.domain)
            XCTAssertEqual((error as NSError).code, expected.code)
        }
    }

    func testDegradedCallbackIsNeverAcceptedAsOriginalOrCompletedPreview() async throws {
        let pixel = try MockPhotosMedia.image(pixels: 32)
        let request = PhotosImageRequest(cancel: { _ in })
        do {
            _ = try await request.read { reply in
                reply(pixel.image, [PHImageResultIsDegradedKey: true])
                reply(nil, [PHImageResultIsInCloudKey: true])
                reply(pixel.image, nil) // late callback must not overwrite failure
                return 17
            }
            XCTFail("Cloud-only final result must remain unavailable")
        } catch PhotosRepresentationError.cloud {}
    }

    func testCancellationBeforeRequestIDAndNoCancelCallback() async throws {
        let probe = ImageCancelProbe()
        let request = PhotosImageRequest(cancel: probe.cancel)
        let task = Task {
            try await request.read { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return 99
            }
        }
        do { _ = try await task.value; XCTFail("Must cancel without a PhotoKit callback") }
        catch is CancellationError {}
        XCTAssertEqual(probe.ids, [99])
    }

    func testExplicitUnadjustedAndNetworkOptions() {
        let options = ApplePhotosMediaProvider.options(network: false)
        XCTAssertEqual(options.version, .unadjusted)
        XCTAssertEqual(options.resizeMode, .exact)
        XCTAssertEqual(options.deliveryMode, .highQualityFormat)
        XCTAssertFalse(options.isSynchronous)
        XCTAssertFalse(options.isNetworkAccessAllowed)
        XCTAssertTrue(ApplePhotosMediaProvider.options(network: true).isNetworkAccessAllowed)
    }
}

@MainActor
final class PhotosLazyReviewTests: XCTestCase {
    func testThousandItemsMountWithoutImagesOrOriginalsThenPersistAcrossOverlapAndReopen() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        store.photosBrowser.batchSize = 1_000
        let start = ProcessInfo.processInfo.systemUptime
        store.openPhotosBatch(page: 0)
        try await waitUntil(timeout: .seconds(8)) { store.items.count == 1_000 && !store.isFileOperationRunning }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Photos lazy 1000 mount seconds: \(elapsed)")
        XCTAssertEqual(store.visibleIndices.count, 1_000)
        let requests = await fixture.provider.requests
        XCTAssertTrue(requests.images.isEmpty)
        XCTAssertTrue(requests.originals.isEmpty)
        XCTAssertTrue(store.items.allSatisfy { !FileManager.default.fileExists(atPath: $0.primaryURL.path) })
        XCTAssertTrue(store.canCleanUp)
        XCTAssertTrue(store.canExport)
        XCTAssertFalse(MetadataExtractor.fields(for: store.items[0]).contains { $0.id == "File size" })
        let id = store.items[0].id
        store.rate(.yes, at: 0)
        store.setStarRating(.five, at: 0)
        store.setColorLabel(.purple, at: 0)
        let saved = await store.saveSessionForTermination()
        XCTAssertTrue(saved?.canDiscardInMemoryState != false)
        store.viewMode = .grid
        store.photosBrowser.batchSize = 500
        store.openPhotosBatch(page: 0)
        try await waitUntil(timeout: .seconds(8)) { store.items.count == 500 && !store.isFileOperationRunning }
        XCTAssertEqual(store.viewMode, .grid)
        let overlap = try XCTUnwrap(store.items.first { $0.id == id })
        XCTAssertEqual(overlap.rating, .yes)
        XCTAssertEqual(overlap.primaryFile.starRating, .five)
        XCTAssertEqual(overlap.primaryFile.colorLabel, .purple)
        let reopened = fixture.store()
        await reopened.photosBrowser.load()
        reopened.openPhotosBatch(page: 0)
        try await waitUntil(timeout: .seconds(8)) { !reopened.items.isEmpty && !reopened.isFileOperationRunning }
        XCTAssertEqual(reopened.items.first { $0.id == id }?.rating, .yes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.sourceFolder).appendingPathComponent(SessionConstants.sidecarName).path))
    }

    func testLocalCloudAndOfflineMediaFollowTheOnePermission() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 1_000)
        let session = try XCTUnwrap(batch.mediaSession)
        let items = try XCTUnwrap(batch.reviewItems)
        _ = try await session.image(assetID: "asset-0", pixels: 384)
        do { _ = try await session.image(assetID: "asset-1", pixels: 384); XCTFail("Cloud needs consent") }
        catch PhotosRepresentationError.cloud {}
        do { _ = try await session.original(for: items[1]); XCTFail("Cloud needs consent") }
        catch PhotosLibraryError.iCloudDownloadRequired {}
        await session.setNetwork(true)
        _ = try await session.image(assetID: "asset-1", pixels: 384)
        await fixture.provider.setOffline(true)
        // A previously loaded representation is available without network.
        _ = try await session.image(assetID: "asset-1", pixels: 384)
        do { _ = try await session.image(assetID: "asset-3", pixels: 384); XCTFail("Offline miss") }
        catch PhotosRepresentationError.cloud {}
        await fixture.provider.setOffline(false)
        let lease = try await session.original(for: items[1])
        XCTAssertEqual(try Data(contentsOf: lease.item.primaryURL), MockPhotosMedia.originalBytes("asset-1"))
        await lease.close()
        let bytes = await session.originalBytes
        XCTAssertEqual(bytes, 0)
        let requests = await fixture.provider.requests
        XCTAssertEqual(requests.originals, ["asset-1", "asset-1"])
        XCTAssertEqual(requests.originalNetwork, [false, true])
        await session.stop()
    }

    func testRequestConcurrencyCachePreheatAndCancellationAreBounded() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.selection()
        XCTAssertEqual(batch.reviewItems?.count, 2_003)
        let session = try XCTUnwrap(batch.mediaSession)
        await session.setNetwork(true)
        await withTaskGroup(of: Void.self) { group in
            for index in 1_913..<2_003 {
                group.addTask { _ = try? await session.image(assetID: "asset-\(index)", pixels: 2_048) }
            }
        }
        let requests = await fixture.provider.requests
        XCTAssertLessThanOrEqual(requests.maximumConcurrentImages, 4)
        XCTAssertLessThan(requests.images.count, 90, "Pending queue must reject excess admission")
        let cacheBytes = await session.cachedBytes
        XCTAssertLessThanOrEqual(cacheBytes, PhotosMediaSession.memoryLimit)
        XCTAssertGreaterThan(cacheBytes, 0)
        await session.preheat(assetIDs: (0..<1_000).map { "asset-\($0)" })
        let preheat = await fixture.provider.requests.preheat
        XCTAssertEqual(preheat.count, 8)
        let task = Task { try await session.image(assetID: "slow", pixels: 384) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled view must not receive late pixels") }
        catch is CancellationError {}
        let active = Task { try await session.image(assetID: "slow", pixels: 384) }
        try await Task.sleep(for: .milliseconds(20))
        await session.stop()
        do { _ = try await active.value; XCTFail("Closed batch must retire work") }
        catch is CancellationError {} catch PhotosRepresentationError.retired {}
        do { _ = try await session.image(assetID: "asset-0", pixels: 384); XCTFail("No requests after close") }
        catch PhotosRepresentationError.retired {}
        let originals = await fixture.provider.requests.originals
        XCTAssertTrue(originals.isEmpty)
    }

    func testSparseCopyExportsExactOriginalsWithCollisionAndReleasesDisk() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 1_000)
        let session = try XCTUnwrap(batch.mediaSession)
        let items = try XCTUnwrap(batch.reviewItems)
        await session.setNetwork(true)
        // The review PNG is intentionally different from the original payload.
        _ = try await session.image(assetID: "asset-0", pixels: 384)
        let existing = fixture.destination.appendingPathComponent("Photo.raw")
        try Data("existing file".utf8).write(to: existing)
        let binding = try DurableFileIO.DirectoryBinding(url: fixture.destination)
        let result = await PhotosCopyWorker.copy([items[0], items[1], items[2]], sourceFolder: batch.folder,
            destination: fixture.destination, binding: binding, journalDirectory: fixture.journals,
            cancelFlag: ExportWorker.CancelFlag(), progress: { _, _ in })
        XCTAssertEqual(result.copiedFiles, 3, result.failureMessage ?? "")
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertFalse(result.requiresRecovery)
        let exported = try FileManager.default.contentsOfDirectory(at: fixture.destination, includingPropertiesForKeys: nil)
        let bytes = try exported.map { try Data(contentsOf: $0) }
        for id in ["asset-0", "asset-1", "asset-2"] { XCTAssertTrue(bytes.contains(MockPhotosMedia.originalBytes(id))) }
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing file".utf8))
        let requests = await fixture.provider.requests
        XCTAssertEqual(requests.originals, ["asset-0", "asset-1", "asset-2"])
        XCTAssertEqual(requests.maximumConcurrentOriginals, 1)
        let stagedBytes = await session.originalBytes
        XCTAssertEqual(stagedBytes, 0)
        let originals = batch.folder.appendingPathComponent("Originals")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: originals.path), [])
    }

    func testOriginalBudgetAndCancellationLeaveNoPartialFiles() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 1_000)
        let session = try XCTUnwrap(batch.mediaSession)
        let item = try XCTUnwrap(batch.reviewItems?.first)
        await fixture.provider.setOversize(true)
        do { _ = try await session.original(for: item); XCTFail("Streaming budget must propagate") }
        catch PhotosLibraryError.batchTooLarge {}
        await fixture.provider.setOversize(false)
        await fixture.provider.setSlowOriginals(true)
        let task = Task { try await session.original(for: item) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do { _ = try await task.value; XCTFail("Original cancel must propagate") }
        catch is CancellationError {}
        let bytes = await session.originalBytes
        XCTAssertEqual(bytes, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: batch.folder.appendingPathComponent("Originals").path), [])
    }

    func testMovingOnWhileZoomedCancelsTheDownloadAndKeepsNoFile() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        await fixture.provider.setSlowOriginals(true)
        let store = fixture.store()
        await store.photosBrowser.load()
        store.openPhotosSelection()
        try await waitUntil(timeout: .seconds(8)) { store.items.count == 2_003 && !store.isFileOperationRunning }
        store.viewMode = .gallery
        store.setIndex(0)
        let size = CGSize(width: 480, height: 420)
        let window = SelectionInteractionFixture.mount(
            NSHostingView(rootView: CurrentPhoto(store: store).frame(width: size.width, height: size.height)), size: size)
        defer { window.close() }
        store.zoomToActual(at: .center)
        try await waitUntil(timeout: .seconds(8)) { await fixture.provider.requests.originals == ["asset-0"] }
        // A held arrow key passes photos without asking for their files.
        for index in [2, 4, 6, 8] { store.setIndex(index); try await Task.sleep(for: .milliseconds(5)) }
        try await waitUntil(timeout: .seconds(8)) { await fixture.provider.requests.originals.last == "asset-8" }
        let requests = await fixture.provider.requests
        XCTAssertEqual(requests.maximumConcurrentOriginals, 1)
        XCTAssertLessThan(requests.originals.count, 5)

        store.zoomToFit()
        let batch = try XCTUnwrap(store.photosBatch), session = try XCTUnwrap(batch.mediaSession)
        try await waitUntil(timeout: .seconds(8)) { await session.inFlightRequestCountForTesting == 0 }
        let originals = batch.folder.appendingPathComponent("Originals")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: originals.path)) ?? []
        XCTAssertEqual(left, [], "A cancelled download leaves no file")
        await session.stop()
    }

    func testSwitchCancelsSparseOriginalAndSavesOutgoingDecisions() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        await store.photosBrowser.load()
        store.photosBrowser.batchSize = 1_000
        store.openPhotosBatch(page: 0)
        try await waitUntil(timeout: .seconds(8)) { store.items.count == 1_000 && !store.isFileOperationRunning }
        let batch = try XCTUnwrap(store.photosBatch)
        let item = try XCTUnwrap(batch.reviewItems?.first)
        let session = try XCTUnwrap(batch.mediaSession)
        await fixture.provider.setSlowOriginals(true)
        let original = Task { try await session.original(for: item) }
        try await Task.sleep(for: .milliseconds(30))
        store.rate(.yes, at: 0)
        let ratedID = try XCTUnwrap(store.photosBatch?.assetIDsByPath[store.items[0].primaryURL.path])
        store.openPhotosBatch(page: 1, continuing: true)
        try await waitUntil(timeout: .seconds(8)) { store.photosBatch?.range.page == 1 && store.items.count == 1_000 && !store.isFileOperationRunning }
        do { _ = try await original.value; XCTFail("Outgoing sparse request must be cancelled") }
        catch is CancellationError {} catch PhotosRepresentationError.retired {}
        let saved = try await fixture.decisions.load()
        XCTAssertEqual(saved[ratedID]?.rating, .yes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: batch.folder.path))
        let requests = await fixture.provider.requests
        XCTAssertEqual(requests.originals.count, 1)
    }

    func testCancelledCopyDuringCloudDownloadPreservesCompletedFiles() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        let batch = try await fixture.batch(size: 1_000)
        let session = try XCTUnwrap(batch.mediaSession)
        await session.setNetwork(true)
        await fixture.provider.setSlowOriginalAsset("asset-1")
        let flag = ExportWorker.CancelFlag()
        let task = Task {
            await PhotosCopyWorker.copy(try XCTUnwrap(batch.reviewItems), sourceFolder: batch.folder,
                destination: fixture.destination, binding: try DurableFileIO.DirectoryBinding(url: fixture.destination),
                journalDirectory: fixture.journals, cancelFlag: flag, progress: { _, _ in })
        }
        for _ in 0..<100 {
            if await fixture.provider.requests.originals.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = flag.request(.userConfirmed); task.cancel()
        let result = try await task.value
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.cancellationReason, .userConfirmed)
        XCTAssertEqual(result.copiedFiles, 1)
        let completed = fixture.destination.appendingPathComponent("Photo.raw")
        XCTAssertEqual(try Data(contentsOf: completed), MockPhotosMedia.originalBytes("asset-0"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path), ["Photo.raw"])
    }
}

/// Gallery's current Photos item, as it follows the review.
private struct CurrentPhoto: View {
    @ObservedObject var store: SessionStore
    var body: some View {
        if let item = store.currentItem, let reference = item.primaryFile.photosMedia {
            PhotosGalleryView(store: store, item: item, reference: reference)
        }
    }
}

private final class ImageCancelProbe: @unchecked Sendable {
    let lock = NSLock()
    private var values: [Int32] = []
    var ids: [Int32] { lock.withLock { values } }
    func cancel(_ id: Int32) { lock.withLock { values.append(id) } }
}

actor MockPhotosMedia: PhotosMediaProvider {
    struct Requests: Sendable {
        var images: [String] = []
        var originals: [String] = []
        var originalNetwork: [Bool] = []
        var imageNetwork: [Bool] = []
        var maximumConcurrentImages = 0
        var maximumConcurrentOriginals = 0
        var preheat: [String] = []
        var filenames: [String] = []
    }
    private(set) var requests = Requests()
    private var imageCount = 0
    private var originalCount = 0
    private var offline = false
    private var oversize = false
    private var slowOriginals = false
    private var slowOriginalAsset: String?
    private var resolvedOriginalFilename: String?
    private var holdImages = false
    private var heldImages: [CheckedContinuation<Void, Never>] = []
    private var holdFilename = false
    private var heldFilename: CheckedContinuation<Void, Never>?
    func holdImageRequests() { holdImages = true }
    func releaseImageRequests() {
        holdImages = false
        let continuations = heldImages
        heldImages.removeAll()
        for continuation in continuations { continuation.resume() }
    }
    func holdNextOriginalFilename() { holdFilename = true }
    var originalFilenameIsHeld: Bool { heldFilename != nil }
    func releaseOriginalFilename() { heldFilename?.resume(); heldFilename = nil }
    func setOffline(_ value: Bool) { offline = value }
    func setOversize(_ value: Bool) { oversize = value }
    func setSlowOriginals(_ value: Bool) { slowOriginals = value }
    func setSlowOriginalAsset(_ value: String) { slowOriginalAsset = value }
    func setOriginalFilename(_ value: String) { resolvedOriginalFilename = value }
    func originalFilename(assetID: String) async -> String? {
        requests.filenames.append(assetID)
        if holdFilename {
            holdFilename = false
            await withCheckedContinuation { heldFilename = $0 }
        }
        return resolvedOriginalFilename
    }
    func details(assetID: String) -> PhotosItemDetails? {
        PhotosItemDetails(filename: "IMG_4107.HEIC", pixels: CGSize(width: 4032, height: 3024))
    }
    nonisolated static func originalBytes(_ id: String) -> Data { Data("exact-original-resource:\(id):RAW-not-preview".utf8) }
    nonisolated static func image(pixels: Int) throws -> PhotosReviewImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
            bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.2, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let cg = try XCTUnwrap(context.makeImage())
        return PhotosReviewImage(image: NSImage(cgImage: cg, size: .zero), pixels: CGSize(width: pixels, height: pixels))
    }
    func image(assetID: String, pixels: Int, network: Bool,
               progress: @escaping @Sendable (Double) -> Void) async throws -> PhotosReviewImage {
        requests.images.append(assetID)
        requests.imageNetwork.append(network)
        imageCount += 1
        requests.maximumConcurrentImages = max(requests.maximumConcurrentImages, imageCount)
        defer { imageCount -= 1 }
        if holdImages { await withCheckedContinuation { heldImages.append($0) } }
        try await Task.sleep(for: assetID == "slow" ? .seconds(5) : .milliseconds(12))
        if (Int(assetID.split(separator: "-").last ?? "0") ?? 0) % 2 == 1, (!network || offline) {
            throw PhotosRepresentationError.cloud
        }
        progress(1)
        return try Self.image(pixels: pixels)
    }
    func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        requests.originals.append(assetID); requests.originalNetwork.append(network)
        originalCount += 1
        requests.maximumConcurrentOriginals = max(requests.maximumConcurrentOriginals, originalCount)
        defer { originalCount -= 1 }
        if (Int(assetID.split(separator: "-").last ?? "0") ?? 0) % 2 == 1, (!network || offline) {
            throw PhotosLibraryError.iCloudDownloadRequired
        }
        try Data("partial".utf8).write(to: destination)
        try await Task.sleep(for: (slowOriginals || slowOriginalAsset == assetID) ? .seconds(5) : .milliseconds(5))
        let bytes = Self.originalBytes(assetID)
        guard !oversize, Int64(bytes.count) <= maximumBytes else { throw PhotosLibraryError.batchTooLarge }
        try bytes.write(to: destination)
        progress(1)
        return Int64(bytes.count)
    }
    func preheat(assetIDs: [String]) { requests.preheat = assetIDs }
    func stop() { releaseImageRequests(); releaseOriginalFilename() }
}

@MainActor
final class LazyPhotosFixture {
    let root: URL
    let destination: URL
    let journals: URL
    let decisions: PhotosReviewDecisions
    let library: LazyMockPhotosLibrary
    let provider = MockPhotosMedia()
    let deletion = MockPhotosDeletion()
    let defaults: UserDefaults
    private let suite = "Louppe.LazyPhotosTests.\(UUID())"
    init(inventory: any PhotosReviewInventory = GeneratedPhotosReviewInventory(count: 2_003)) throws {
        root = URL(fileURLWithPath: "/private/tmp/LouppeLazyPhotos-\(UUID())", isDirectory: true)
        destination = root.appendingPathComponent("Export")
        journals = root.appendingPathComponent("Journals")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        decisions = PhotosReviewDecisions(directory: root.appendingPathComponent("Decisions"))
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
        library = LazyMockPhotosLibrary(root: root, provider: provider, decisions: decisions, inventory: inventory)
    }
    func store() -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
            photosDecisions: decisions, photosLibrary: library, photosDeletion: deletion, operationJournalDirectory: journals, reviewDefaults: defaults)
    }
    func batch(size: Int) async throws -> PhotosReviewBatch {
        try await library.prepare(snapshot: library.select(PhotosLibraryQuery()), page: 0, size: size,
            allowNetwork: false, recorder: PhotosBatchProgressRecorder())
    }
    func selection() async throws -> PhotosReviewBatch {
        try await library.prepareSelection(snapshot: library.select(PhotosLibraryQuery()),
            allowNetwork: false, recorder: PhotosBatchProgressRecorder())
    }
    func remove() { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
}

actor LazyMockPhotosLibrary: PhotosLibraryClient {
    let root: URL
    let provider: MockPhotosMedia
    let decisions: PhotosReviewDecisions
    let inventory: any PhotosReviewInventory
    private var holdSelection = false
    private var selectionContinuation: CheckedContinuation<Void, Never>?
    private var clampSelection = false
    private(set) var removedFolders: [URL] = []
    private(set) var selectionRequests = 0
    init(root: URL, provider: MockPhotosMedia, decisions: PhotosReviewDecisions, inventory: any PhotosReviewInventory) {
        self.root = root; self.provider = provider; self.decisions = decisions; self.inventory = inventory
    }
    func authorize() {}
    func albums() -> [PhotosLibraryAlbum] { [] }
    nonisolated func select(_ query: PhotosLibraryQuery) -> PhotosLibrarySnapshot {
        PhotosLibrarySnapshot(id: UUID(), count: inventory.count, title: "Mock Photos", query: query)
    }
    func prepare(snapshot: PhotosLibrarySnapshot, page: Int, size: Int, allowNetwork: Bool,
                 recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        let range = PhotosBatchRange(total: snapshot.count, page: page, size: size)
        return try await prepare(snapshot: snapshot, range: range, allowNetwork: allowNetwork, recorder: recorder)
    }
    func holdNextSelection() { holdSelection = true }
    func returnClampedSelection() { clampSelection = true }
    var selectionIsHeld: Bool { selectionContinuation != nil }
    func releaseSelection() { selectionContinuation?.resume(); selectionContinuation = nil }
    func prepareSelection(snapshot: PhotosLibrarySnapshot, allowNetwork: Bool,
                          recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        selectionRequests += 1
        let range = clampSelection ? PhotosBatchRange(total: snapshot.count, page: 0, size: 1_000)
            : PhotosBatchRange(entireSelection: snapshot.count)
        let batch = try await prepare(snapshot: snapshot, range: range,
                                      allowNetwork: allowNetwork, recorder: recorder)
        if holdSelection {
            holdSelection = false
            // Deliberately ignore cancellation after completing preparation.
            // SessionStore must retire this late result rather than adopt it.
            await withCheckedContinuation { selectionContinuation = $0 }
        }
        return batch
    }
    private func prepare(snapshot: PhotosLibrarySnapshot, range: PhotosBatchRange, allowNetwork: Bool,
                         recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = PhotosMediaSession(provider: provider, folder: folder, allowNetwork: allowNetwork)
        let membership = try PhotosReviewMembership.read(inventory: inventory,
                                                       range: range, recorder: recorder)
        return try PhotosReviewBatch.prepared(folder: folder, snapshot: snapshot, range: range,
            assets: membership.assets, decisions: try await decisions.load(), mediaSession: session)
    }
    func remove(_ batch: PhotosReviewBatch) async {
        await batch.mediaSession?.stop()
        try? FileManager.default.removeItem(at: batch.folder)
        removedFolders.append(batch.folder)
    }
}

/// Photos' side of a deletion, in memory. No test may reach a real library.
actor MockPhotosDeletion: PhotosDeletionLibrary {
    private(set) var gone: Set<String> = []
    private(set) var requests: [[String]] = []
    private var locked: Set<String> = []
    private var bursts: [String: Set<String>] = [:]
    private var kept: Set<String> = []
    private var failure: (any Error)?
    private var losesAccess = false

    func set(locked: Set<String> = [], bursts: [String: Set<String>] = [:]) { (self.locked, self.bursts) = (locked, bursts) }
    /// What the next requests do: throw, leave some items, or take away the access.
    func answer(_ failure: (any Error)? = nil, keeping kept: Set<String> = [], losingAccess: Bool = false) {
        (self.failure, self.kept, losesAccess) = (failure, kept, losingAccess)
    }
    func deletability(of ids: [String], cancellation: CancelFlag) throws -> [String: PhotosDeletability] {
        if losesAccess, !requests.isEmpty { throw PhotosDeletionError.permissionDenied }
        return Dictionary(uniqueKeysWithValues: ids.filter { !gone.contains($0) }.map {
            ($0, PhotosDeletability(isFree: !locked.contains($0), brings: bursts[$0] ?? []))
        })
    }
    func delete(_ plan: PhotosDeletionPlan) throws {
        let ids = plan.candidates.map(\.assetID).filter(plan.assetIDs.contains)
        requests.append(ids)
        if !kept.isEmpty || failure == nil { gone.formUnion(Set(ids).subtracting(kept)) }
        if let failure { throw failure }
    }
}

struct GeneratedPhotosReviewInventory: PhotosReviewInventory {
    let count: Int
    func reviewAsset(at index: Int) -> PhotosReviewAsset {
        PhotosReviewAsset(id: "asset-\(index)", filename: "Photo.raw",
                          captureDate: Date(timeIntervalSince1970: Double(count - index)))
    }
}
