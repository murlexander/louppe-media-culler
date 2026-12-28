import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class PhotosOriginalVideoTests: XCTestCase {
    func testMetadataTimeoutDoesNotDisablePlayablePhotosOriginal() async throws {
        let fixture = try PhotosVideoFixture(scanVideo: { _ in
            VideoScanInfo(duration: nil, dimensions: nil, codec: nil, frameRate: nil,
                          isPlayable: false, extractionSucceeded: false)
        })
        defer { fixture.remove() }
        let item = try XCTUnwrap(fixture.batch().reviewItems?.first)
        let lease = try await fixture.session.original(for: item)
        XCTAssertTrue(lease.item.videoIsPlayable, "Unknown scan result must allow the normal player preparation")
        let actual = AVURLAsset(url: lease.item.primaryURL)
        let playable = try await actual.load(.isPlayable)
        XCTAssertTrue(playable, "Disposable original is playable despite the injected scan timeout")
        await lease.close()
        await fixture.session.stopAndDrainOriginalRequests()
    }

    func testMultipleDrainWaitersIncludingCancelledRetirementResumeAfterWorkerExit() async throws {
        let gate = PhotosVideoScanGate()
        let fixture = try PhotosVideoFixture(scanVideo: gate.scan)
        defer { gate.release(); fixture.remove() }
        let item = try XCTUnwrap(fixture.batch().reviewItems?.first)
        let original = Task { try await fixture.session.original(for: item) }
        await gate.waitForStart()
        let premature = expectation(description: "Drain must retain staging through native worker exit")
        premature.isInverted = true
        let retirements = (0..<3).map { _ in
            Task {
                await fixture.session.stopAndDrainOriginalRequests()
                if !gate.firstExited { premature.fulfill() }
            }
        }
        retirements[0].cancel()
        await fixture.provider.waitForStop()
        await fulfillment(of: [premature], timeout: 0.2)
        gate.release()
        for retirement in retirements { await retirement.value }
        do { let lease = try await original.value; await lease.close(); XCTFail("Retired original must not publish") }
        catch is CancellationError {} catch PhotosRepresentationError.retired {}
        await fixture.session.stopAndDrainOriginalRequests()
        XCTAssertTrue(gate.firstSourceSurvivedUntilExit)
        let requests = await fixture.session.inFlightRequestCountForTesting
        XCTAssertEqual(requests, 0)
    }

    func testBatchRetirementWaitsForOriginalScanBeforeRemovingStaging() async throws {
        let gate = PhotosVideoScanGate()
        let fixture = try PhotosVideoFixture(scanVideo: gate.scan)
        defer { gate.release(); fixture.remove() }
        let batch = try fixture.batch()
        let item = try XCTUnwrap(batch.reviewItems?.first)
        let service = PhotosLibraryService(cacheRoot: fixture.root,
            decisionsStore: PhotosReviewDecisions(directory: fixture.root.appendingPathComponent("Decisions")),
            operationJournalDirectory: fixture.root.appendingPathComponent("Operations"))
        let original = Task { try await fixture.session.original(for: item) }
        await gate.waitForStart()
        let prematureRemoval = expectation(description: "Retirement must wait for the held original worker")
        prematureRemoval.isInverted = true
        let removal = Task {
            await service.remove(batch)
            if !gate.firstExited { prematureRemoval.fulfill() }
        }
        await fixture.provider.waitForStop()
        await fulfillment(of: [prematureRemoval], timeout: 0.5)
        if let source = gate.firstSourceURL {
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path),
                "Responsive Stop must not let batch cleanup remove a worker's source")
        } else { XCTFail("The worker must have acquired an original") }
        gate.release()
        do { let lease = try await original.value; await lease.close(); XCTFail("Retired original must not publish") }
        catch is CancellationError {} catch PhotosRepresentationError.retired {}
        await removal.value
        XCTAssertTrue(gate.firstSourceSurvivedUntilExit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.path))
    }
    func testCancellationDrainsScanBeforeReleasingOriginalLaneAndLeavesActorResponsive() async throws {
        let gate = PhotosVideoScanGate()
        let fixture = try PhotosVideoFixture(scanVideo: gate.scan)
        defer { gate.release(); fixture.remove() }
        let item = try XCTUnwrap(fixture.batch().reviewItems?.first)
        let first = Task { try await fixture.session.original(for: item) }
        await gate.waitForStart()
        let second = Task { try await fixture.session.original(for: item) }
        let deadline = ContinuousClock.now + .seconds(5)
        while await fixture.session.inFlightRequestCountForTesting < 2 {
            guard ContinuousClock.now < deadline else { gate.release(); first.cancel(); second.cancel(); throw CocoaError(.coderInvalidValue) }
            await Task.yield()
        }
        // These actor calls must complete while the native metadata worker is
        // still held. Cancellation must not release its lane or delete its file.
        await fixture.session.setOriginalNetwork(true)
        first.cancel()
        let requested = await fixture.provider.originalRequests
        XCTAssertEqual(requested, 1)
        XCTAssertEqual(gate.calls, 1)
        XCTAssertTrue(gate.offMain)
        XCTAssertFalse(gate.firstExited, "Consent update completed while the worker is still held")
        gate.release()
        do { _ = try await first.value; XCTFail("Cancelled metadata must not publish a lease") }
        catch is CancellationError {}
        let lease = try await second.value
        XCTAssertEqual(lease.item.videoDimensions, CGSize(width: 180, height: 320))
        await lease.close()
        await fixture.session.stop()
        let charged = await fixture.session.originalBytes
        XCTAssertEqual(charged, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.appendingPathComponent("Originals").path), [])
    }

    func testStopReturnsWhileScanDrainsAndPreventsLateLeasePublication() async throws {
        let gate = PhotosVideoScanGate()
        let fixture = try PhotosVideoFixture(scanVideo: gate.scan)
        defer { gate.release(); fixture.remove() }
        let item = try XCTUnwrap(fixture.batch().reviewItems?.first)
        let task = Task { try await fixture.session.original(for: item) }
        await gate.waitForStart()
        await fixture.session.stop()
        XCTAssertFalse(gate.firstExited, "Stop must return without waiting for the scan bridge")
        XCTAssertEqual(gate.calls, 1)
        gate.release()
        do { _ = try await task.value; XCTFail("Closed review must not publish metadata or an original") }
        catch is CancellationError {} catch PhotosRepresentationError.retired {}
        let charged = await fixture.session.originalBytes
        XCTAssertEqual(charged, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.appendingPathComponent("Originals").path), [])
    }

}

@MainActor
struct PhotosVideoFixture {
    let root: URL
    let folder: URL
    let provider: FixturePhotosVideoProvider
    let session: PhotosMediaSession
    let defaults: UserDefaults
    init(name: String = "rotated",
         scanVideo: @escaping @Sendable (URL) -> VideoScanInfo = { VideoMetadataExtractor.scanInfo(for: $0) }) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PhotosVideo-\(UUID())")
        folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("louppe-photos-review-v1".utf8).write(to: folder.appendingPathComponent(".louppe-photos-batch"))
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        provider = FixturePhotosVideoProvider(source: repository.appendingPathComponent("Tests/Fixtures/PhotosPortrait/\(name).mov"))
        session = PhotosMediaSession(provider: provider, folder: folder, scanVideo: scanVideo)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "PhotosVideo.\(UUID())"))
    }
    func batch() throws -> PhotosReviewBatch {
        let date = Date(timeIntervalSince1970: 100)
        let decision = PhotosReviewDecision(.init(fileID: "video", rating: .yes, ratedAt: date,
            starRating: .four, starsChangedAt: date, colorLabel: .purple, colorChangedAt: date))
        return try PhotosReviewBatch.prepared(folder: folder,
            snapshot: .init(id: UUID(), count: 1, title: "Disposable Photos", query: .init()),
            range: .init(entireSelection: 1),
            assets: [.init(id: "video", filename: "Video 1", captureDate: date, mediaKind: .video, duration: 0.6)],
            decisions: ["video": decision], mediaSession: session)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

actor FixturePhotosVideoProvider: PhotosMediaProvider {
    nonisolated let source: URL
    private(set) var originalRequests = 0
    private var stopped = false
    private var stopWaiter: CheckedContinuation<Void, Never>?
    func waitForStop() async {
        guard !stopped else { return }
        await withCheckedContinuation { stopWaiter = $0 }
    }
    init(source: URL) { self.source = source }
    func image(assetID: String, pixels: Int, network: Bool,
               progress: @escaping @Sendable (Double) -> Void) throws -> PhotosReviewImage {
        throw PhotosRepresentationError.unavailable
    }
    func originalFilename(assetID: String) -> String? { "PORTRAIT.mov" }
    func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                  progress: @escaping @Sendable (Double) -> Void) throws -> Int64 {
        originalRequests += 1
        let bytes = Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard bytes <= maximumBytes else { throw PhotosLibraryError.batchTooLarge }
        try FileManager.default.copyItem(at: source, to: destination)
        return bytes
    }
    func preheat(assetIDs: [String]) {}
    func stop() {
        stopped = true
        stopWaiter?.resume()
        stopWaiter = nil
    }
}

/// Deterministic native-worker boundary: no sleep races or foreground input.
private final class PhotosVideoScanGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var count = 0
    private var ranOffMain = true
    private var firstFinished = false
    private var firstSource: URL?
    private var sourceSurvived = false
    var firstExited: Bool { lock.withLock { firstFinished } }
    var firstSourceURL: URL? { lock.withLock { firstSource } }
    var firstSourceSurvivedUntilExit: Bool { lock.withLock { sourceSurvived } }
    var calls: Int { lock.withLock { count } }
    var offMain: Bool { lock.withLock { ranOffMain } }
    func waitForStart() async {
        await withCheckedContinuation { value in
            lock.withLock {
                if started { value.resume() } else { continuation = value }
            }
        }
    }
    func scan(_ url: URL) -> VideoScanInfo {
        let (first, waiter) = lock.withLock {
            count += 1; ranOffMain = ranOffMain && !Thread.isMainThread
            if count == 1 { firstSource = url }
            started = true
            let waiter = continuation; continuation = nil
            return (count == 1, waiter)
        }
        waiter?.resume()
        if first {
            _ = semaphore.wait(timeout: .now() + 10)
            lock.withLock {
                sourceSurvived = FileManager.default.fileExists(atPath: url.path)
                firstFinished = true
            }
        }
        return VideoScanInfo(duration: 0.6, dimensions: CGSize(width: 180, height: 320),
            codec: "H.264", frameRate: 10, isPlayable: true)
    }
    func release() { semaphore.signal() }
}
