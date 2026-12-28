import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ForegroundWorkPipelineTests: XCTestCase {
    func testVisibleFullImagePromotesDeferredNeighbourAndCancellationPreservesForeground() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let coordinator = ForegroundWorkCoordinator(maximumDeferral: .seconds(10))
        let demand = coordinator.beginForegroundDemand()
        defer { demand.finish() }
        let worker = BrowsingWorkerProbe(stallsFirst: true)
        defer { worker.release.signal() }
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 1,
                                     foregroundWork: coordinator) { _, _ in
            browsingPixels(width: worker.work())
        }
        // The nearest neighbour waits for the visible photo's decode only.
        let visible = Task { await pipeline.fullImage(for: item("visible.JPG")) }
        defer { visible.cancel() }
        try await boundary { worker.calls == 1 }
        let photo = item("promoted.JPG")
        let neighbours = pipeline.prefetchFullImages(items: [photo])
        defer { neighbours.cancel() }
        try await boundary { pipeline.visibleAdmissionWaitingForTesting == 1 }
        XCTAssertEqual(worker.calls, 1)
        let foreground = Task { await pipeline.fullImage(for: photo) }
        defer { foreground.cancel() }
        try await boundary { pipeline.decodeWaiterCountForTesting(for: photo, full: true) == 2 }
        neighbours.cancel()
        await neighbours.value
        XCTAssertEqual(pipeline.decodeWaiterCountForTesting(for: photo, full: true), 1)
        XCTAssertEqual(pipeline.visibleAdmissionWaitingForTesting, 0)
        XCTAssertEqual(coordinator.waitingCountForTesting, 0)
        worker.release.signal()
        _ = await visible.value
        let pixels = await foreground.value
        XCTAssertEqual(pixels?.size.width, 2)
        XCTAssertEqual(worker.calls, 2, "foreground must promote the existing decode")
        XCTAssertNotNil(pipeline.cachedFullImage(for: photo))
    }

    private func item(_ name: String) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: name, url: URL(fileURLWithPath: "/private/tmp/louppe-browsing-synthetic/\(name)"),
                                        captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: nil))
    }

    private func temporaryFolder() throws -> URL {
        let folder = URL(fileURLWithPath: "/private/tmp/louppe-browsing-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func boundary(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), "worker/admission did not reach the expected boundary")
        if !condition() { throw BrowsingPipelineTestError.boundaryTimeout }
    }
}

private enum BrowsingPipelineTestError: Error { case boundaryTimeout }

private final class BrowsingWorkerProbe: @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    private let stallsFirst: Bool
    var calls: Int { lock.withLock { count } }
    init(stallsFirst: Bool = false) { self.stallsFirst = stallsFirst }
    func work() -> Int {
        let call = lock.withLock { count += 1; return count }
        if stallsFirst, call == 1 { _ = release.wait(timeout: .now() + 10) }
        return call
    }
}

private func browsingPixels(width: Int) -> CGImage? {
    let bytes = Data(repeating: 127, count: width * 4)
    guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
    return CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}
