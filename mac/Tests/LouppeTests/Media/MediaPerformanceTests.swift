import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

@MainActor
final class MediaPerformanceTests: XCTestCase {
    func testOneCancelledCoalescedWaiterPreservesLiveWaiterInBothLanes() async throws {
        for full in [false, true] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let gate = MediaDecodeGate()
            defer { gate.release.signal() }
            let pipeline = ImagePipeline(testingDiskCacheRoot: root, thumbnailConcurrency: 1, fullConcurrency: 1) { _, _ in
                let call = gate.begin()
                defer { gate.end() }
                gate.started.signal()
                _ = mediaWait(gate.release, seconds: 5)
                return mediaImage(width: call)
            }
            let photo = item("coalesced.JPG")
            let cancelled = Task { await self.load(photo, pipeline: pipeline, full: full) }
            try await waitUntil { gate.calls == 1 }
            let live = Task { await self.load(photo, pipeline: pipeline, full: full) }
            try await waitUntil { pipeline.decodeWaiterCountForTesting(for: photo, full: full) == 2 }
            cancelled.cancel()
            let cancelledResult = await cancelled.value
            XCTAssertNil(cancelledResult)
            XCTAssertEqual(pipeline.decodeWaiterCountForTesting(for: photo, full: full), 1)
            gate.release.signal()
            let result = await live.value
            XCTAssertNotNil(result)
            let cached = await load(photo, pipeline: pipeline, full: full)
            XCTAssertTrue(result === cached)
            XCTAssertEqual(gate.calls, 1)
            await pipeline.diskCache.waitForPendingWrites()
        }
    }

    func testAbandonedWorkerKeepsLaneUntilExitAndCannotConsumeSameKeyRerequest() async throws {
        for full in [false, true] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let gate = MediaDecodeGate()
            defer { gate.release.signal() }
            let pipeline = ImagePipeline(testingDiskCacheRoot: root, thumbnailConcurrency: 1, fullConcurrency: 1) { _, _ in
                let call = gate.begin()
                defer { gate.end() }
                if call == 1 {
                    gate.started.signal()
                    _ = mediaWait(gate.release, seconds: 5)
                }
                return mediaImage(width: call)
            }
            let photo = item("renewed.JPG")
            let old = Task { await self.load(photo, pipeline: pipeline, full: full) }
            try await waitUntil { gate.calls == 1 }
            old.cancel()
            let oldResult = await old.value
            XCTAssertNil(oldResult)
            let renewed = Task { await self.load(photo, pipeline: pipeline, full: full) }
            try await waitUntil { pipeline.decodeWaiterCountForTesting(for: photo, full: full) == 1 }
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(gate.calls, 1, "the executing block must retain its bounded lane")
            gate.release.signal()
            let result = await renewed.value
            // A thumbnail's decode goes on for whoever asks next; a Fit starts again.
            XCTAssertEqual(result?.size.width, full ? 2 : 1)
            let cached = await load(photo, pipeline: pipeline, full: full)
            XCTAssertEqual(cached?.size.width, full ? 2 : 1)
            XCTAssertEqual(gate.maximumConcurrent, 1)
            XCTAssertEqual(gate.calls, full ? 2 : 1)
            await pipeline.diskCache.waitForPendingWrites()
        }
    }

    private func load(_ item: PhotoItem, pipeline: ImagePipeline, full: Bool) async -> NSImage? {
        if full { return await pipeline.fullImage(for: item) }
        return await pipeline.thumbnail(for: item)
    }

    private func item(_ name: String, url: URL? = nil) -> PhotoItem {
        PhotoItem(id: name, primaryURL: url ?? URL(fileURLWithPath: "/private/tmp/\(UUID())/\(name)"),
                  pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
    }

    private func temporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/louppe-media-performance-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Media condition did not settle before deadline")
                throw NSError(domain: "MediaPerformanceTests", code: 1)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func hasFittedSurface(_ view: NSView) -> Bool {
        view is FittedImageDoubleClickView || view.subviews.contains { hasFittedSurface($0) }
    }
}

private final class MediaDecodeGate: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    private var active = 0
    private var maximum = 0
    var calls: Int { lock.withLock { count } }
    var maximumConcurrent: Int { lock.withLock { maximum } }
    func begin() -> Int {
        lock.withLock { count += 1; active += 1; maximum = max(maximum, active); return count }
    }
    func end() { lock.withLock { active -= 1 } }
}

private func mediaWait(_ semaphore: DispatchSemaphore, seconds: Double) -> DispatchTimeoutResult {
    semaphore.wait(timeout: .now() + seconds)
}

private func mediaImage(width: Int) -> CGImage? {
    guard let context = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: width))
    return context.makeImage()
}
