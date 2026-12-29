import Foundation
import XCTest
@testable import Louppe

@MainActor
final class HistogramResourceTests: XCTestCase {
    func testRunningCancelledCompletionCannotConsumeRenewedInfoWaiter() async throws {
        let queue = OperationQueue()
        let probe = HistogramWorkerProbe()
        let releaseOld = DispatchSemaphore(value: 0)
        let releaseOther = DispatchSemaphore(value: 0)
        defer { releaseOld.signal(); releaseOther.signal() }
        let pipeline = HistogramPipeline(decoder: { url in
            let name = url.lastPathComponent
            let call = probe.begin(name)
            defer { probe.end() }
            if name == "renewed.JPG", call == 1 { _ = releaseOld.wait(timeout: .now() + 5) }
            if name == "other.JPG" { _ = releaseOther.wait(timeout: .now() + 5) }
            return histogramResourceAnalysis(call)
        }, operationQueue: queue)
        let item = photo("renewed")
        let otherItem = photo("other")
        let old = Task { await pipeline.analysis(for: item, purpose: .info) }
        try await waitUntil { probe.calls("renewed.JPG") == 1 }
        let oldOperation = try XCTUnwrap(queue.operations.first)
        let other = Task { await pipeline.analysis(for: otherItem, purpose: .backgroundQuality) }
        try await waitUntil { probe.active == 2 }
        old.cancel()
        let cancelled = await old.value
        XCTAssertNil(cancelled)
        XCTAssertTrue(oldOperation.isCancelled)
        let renewed = Task { await pipeline.analysis(for: item) }
        try await waitUntil {
            queue.operations.contains { !$0.isExecuting && !$0.isCancelled && $0.queuePriority == .high }
        }
        XCTAssertEqual(probe.calls("renewed.JPG"), 1, "cancellation must not release a lane still inside its worker")
        releaseOld.signal()
        let result = await renewed.value
        XCTAssertEqual(result?.shadowCount, 2, "the cancelled operation must not steal renewed same-key waiters")
        releaseOther.signal()
        let otherResult = await other.value
        XCTAssertNotNil(otherResult)
        let cached = await pipeline.analysis(for: item, purpose: .backgroundQuality)
        XCTAssertEqual(cached?.shadowCount, 2)
        XCTAssertEqual(probe.calls("renewed.JPG"), 2)
        XCTAssertEqual(probe.maximumConcurrent, 2)
    }

    private func photo(_ stem: String) -> PhotoItem {
        photo(at: URL(fileURLWithPath: "/private/tmp/louppe-histogram-uncreated-\(UUID())/\(stem).JPG"))
    }

    private func photo(at url: URL) -> PhotoItem {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
                         captureDate: nil, cameraModel: nil, lensModel: nil,
                         primaryModificationDate: values?.contentModificationDate,
                         fileSize: Int64(values?.fileSize ?? 1))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        guard condition() else {
            XCTFail("Timed out waiting for the histogram worker state")
            throw NSError(domain: "HistogramResourceTests", code: 1)
        }
    }
}

private final class HistogramWorkerProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var running = 0
    private var maximum = 0
    var active: Int { lock.withLock { running } }
    var maximumConcurrent: Int { lock.withLock { maximum } }
    func calls(_ name: String) -> Int { lock.withLock { counts[name, default: 0] } }
    func begin(_ name: String) -> Int {
        lock.withLock {
            counts[name, default: 0] += 1
            running += 1
            maximum = max(maximum, running)
            return counts[name, default: 0]
        }
    }
    func end() { lock.withLock { running -= 1 } }
}

private func histogramResourceAnalysis(_ marker: Int) -> HistogramAnalysis {
    HistogramAnalysis(bins: Array(repeating: 0, count: 256), sampleCount: 100,
                      shadowCount: marker, highlightCount: 0, width: 10, height: 10)
}
