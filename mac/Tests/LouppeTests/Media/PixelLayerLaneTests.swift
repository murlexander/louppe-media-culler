import AppKit
import XCTest
@testable import Louppe

@MainActor
final class PixelLayerLaneTests: XCTestCase {
    /// Turning focus peaking off: every waiter is answered once, and a render
    /// that was already running leaves nothing behind.
    func testRemovingAllLayersAnswersRunningAndQueuedWaiters() async throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 11, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let image = try XCTUnwrap(bitmap.cgImage)
        let probe = RenderProbe()
        defer { probe.gate.signal() }
        let lane = PixelLayerLane(name: "layer-cancellation", width: 1)
        @Sendable func layer(_ key: String) async -> NSImage? {
            await lane.layer(forKey: key, source: image) { source in
                probe.begin()
                _ = probe.gate.wait(timeout: .now() + 8)
                return source
            }
        }
        let running = Task { await layer("running") }
        try await waitUntil { probe.renders == 1 }
        let queued = Task { await layer("queued") }
        let leaving = Task { await layer("queued") }
        try await waitUntil { lane.waiterCountForTesting(key: "queued") == 2 }
        leaving.cancel()
        let left = await leaving.value
        XCTAssertNil(left)
        XCTAssertEqual(lane.waiterCountForTesting(key: "queued"), 1, "The other waiter keeps the request")

        lane.removeAll()
        running.cancel()
        queued.cancel()
        let answers = [await running.value, await queued.value]
        XCTAssertTrue(answers.allSatisfy { $0 == nil })
        probe.gate.signal()
        await lane.waitForWorkForTesting()
        XCTAssertEqual(probe.renders, 1, "The queued render must not start")
        XCTAssertNil(lane.cached("running"))
    }
}

private final class RenderProbe: @unchecked Sendable {
    let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    var renders: Int { lock.withLock { count } }
    func begin() { lock.withLock { count += 1 } }
}
