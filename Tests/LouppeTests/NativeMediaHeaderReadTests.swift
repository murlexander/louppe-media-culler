import Darwin
import XCTest
@testable import Louppe

/// Fault injection for the AVFoundation header-read bridge: readers that
/// return late or never, run on real detached tasks and waiting threads.
final class NativeMediaHeaderReadTests: XCTestCase {
    /// Opens once; a waiter that arrives after `open()` continues at once.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock {
                    if isOpen { return true }
                    waiters.append(continuation)
                    return false
                }
                if ready { continuation.resume() }
            }
        }

        func open() {
            let pending = lock.withLock {
                isOpen = true
                defer { waiters.removeAll() }
                return waiters
            }
            for waiter in pending { waiter.resume() }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    /// Stands in for an AVURLAsset. Its deinit can block until released,
    /// like AVURLAsset's deallocation waiting for a blocked file open.
    private final class Resource: Sendable {
        let deallocation: DispatchSemaphore?
        init(deallocation: DispatchSemaphore?) { self.deallocation = deallocation }
        // Bounded so a regression fails its assertions instead of hanging.
        deinit { _ = deallocation?.wait(timeout: .now() + 10) }
    }

    /// Runs the synchronous bridge off the test's thread, as scan workers do.
    private static func read(
        timeout: TimeInterval = NativeMediaHeaderRead.timeout,
        grace: TimeInterval = NativeMediaHeaderRead.cancellationGrace,
        ledger: NativeMediaHeaderRead.Ledger,
        blockingDeallocation: DispatchSemaphore? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        cancel: @escaping @Sendable () -> Void = {},
        load: @escaping @Sendable () async -> String
    ) async -> String {
        await Task.detached {
            NativeMediaHeaderRead.run(
                timeout: timeout, cancellationGrace: grace, ledger: ledger,
                unavailable: "unavailable", isCancelled: isCancelled,
                open: { Resource(deallocation: blockingDeallocation) },
                cancel: { _ in cancel() }, load: { _ in await load() })
        }.value
    }

    /// A read that never ran is no verdict on the format; a file that failed
    /// to load is. Neither result is cached as a successful extraction.
    func testUnreadMediaStaysPlayableAndUnreadableMediaDoesNot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("louppe-header-verdict-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("broken.mov")
        let sound = directory.appendingPathComponent("broken.wav")
        try Data("not media".utf8).write(to: movie)
        try Data("not media".utf8).write(to: sound)

        let skippedVideo = VideoMetadataExtractor.scanInfo(for: movie, isCancelled: { true })
        XCTAssertTrue(skippedVideo.isPlayable)
        XCTAssertFalse(skippedVideo.extractionSucceeded)
        let skippedAudio = AudioMetadataExtractor.scanInfo(for: sound, isCancelled: { true })
        XCTAssertTrue(skippedAudio.isPlayable)
        XCTAssertFalse(skippedAudio.extractionSucceeded)

        let brokenVideo = VideoMetadataExtractor.scanInfo(for: movie)
        XCTAssertFalse(brokenVideo.isPlayable)
        XCTAssertFalse(brokenVideo.extractionSucceeded)
        let brokenAudio = AudioMetadataExtractor.scanInfo(for: sound)
        XCTAssertFalse(brokenAudio.isPlayable)
        XCTAssertFalse(brokenAudio.extractionSucceeded)
    }

    func testPromptReadReturnsItsResult() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 1)
        let value = await Self.read(ledger: ledger) { "header" }
        XCTAssertEqual(value, "header")
        XCTAssertEqual(ledger.abandonedCount, 0)
    }

    /// Export, similarity analysis or another app can keep every core busy
    /// while a folder opens. Finished reads must not then count as abandoned.
    func testBusyProcessorsNeverTurnFinishedReadsIntoAbandonedOnes() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 4)
        let stop = FolderScanner.CancelFlag()
        let burners = DispatchGroup()
        for index in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
            DispatchQueue(label: "burner.\(index)", qos: .userInitiated).async(group: burners) {
                var value = 1.0
                while !stop.isSet { for step in 0..<50_000 { value += sin(Double(step)) } }
                withExtendedLifetime(value) {}
            }
        }
        var unread = 0
        for _ in 0..<12 where await Self.read(ledger: ledger, load: { "header" }) != "header" { unread += 1 }
        XCTAssertEqual(ledger.abandonedCount, 0)
        XCTAssertEqual(unread, 0)
        stop.set()
        await withCheckedContinuation { done in burners.notify(queue: .global()) { done.resume() } }
    }

    func testTimeoutCancelsAndJoinsReadAndDropsItsLateResult() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 1)
        let gate = Gate()
        let cancels = Counter()
        let value = await Self.read(timeout: 0.2, ledger: ledger, cancel: {
            cancels.increment()
            gate.open()
        }, load: {
            await gate.wait()
            return "late header"
        })
        XCTAssertEqual(value, "unavailable")
        XCTAssertEqual(cancels.count, 1)
        XCTAssertEqual(ledger.abandonedCount, 0, "A read that honors cancelLoading is joined, not abandoned")
    }

    func testStuckReadsAreBoundedAndLeaveTheCountWhenTheyFinish() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 2)
        let gate = Gate()
        let started = Counter()
        let stuck: @Sendable () async -> String = {
            started.increment()
            await gate.wait()
            return "late header"
        }
        for _ in 0..<2 {
            let value = await Self.read(timeout: 0.1, grace: 0.05, ledger: ledger, load: stuck)
            XCTAssertEqual(value, "unavailable")
        }
        XCTAssertEqual(ledger.abandonedCount, 2)
        XCTAssertEqual(started.count, 2)

        let clock = ContinuousClock()
        let start = clock.now
        let refused = await Self.read(ledger: ledger, load: stuck)
        XCTAssertEqual(refused, "unavailable")
        XCTAssertEqual(started.count, 2, "A full ledger must not start another native read")
        XCTAssertLessThan(clock.now - start, .seconds(1), "A full ledger reports unavailable without waiting")

        gate.open()
        await Self.awaitDrained(ledger)
        XCTAssertEqual(ledger.abandonedCount, 0)
        let recovered = await Self.read(ledger: ledger) { "header" }
        XCTAssertEqual(recovered, "header", "Reads resume once abandoned reads finish")
    }

    func testReleaseBlockedInDeallocationIsAbandonedThenDrains() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 2)
        let deallocation = DispatchSemaphore(value: 0)
        let clock = ContinuousClock()
        let start = clock.now
        // The load honors cancellation, but releasing the resource blocks,
        // as AVURLAsset does while its queue is stuck in open(2).
        let gate = Gate()
        let value = await Self.read(timeout: 0.1, grace: 0.1, ledger: ledger,
                                    blockingDeallocation: deallocation, cancel: { gate.open() }) {
            await gate.wait()
            return "late header"
        }
        XCTAssertEqual(value, "unavailable")
        XCTAssertLessThan(clock.now - start, .seconds(2), "The worker never waits for the blocked release")
        XCTAssertEqual(ledger.abandonedCount, 1, "A read counts until its resource is actually released")
        deallocation.signal()
        await Self.awaitDrained(ledger)
        XCTAssertEqual(ledger.abandonedCount, 0)
    }

    func testStalledCancelLoadingIsAbandonedWithoutPinningTheWorker() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 2)
        let cancelStall = DispatchSemaphore(value: 0)
        let gate = Gate()
        let clock = ContinuousClock()
        let start = clock.now
        let value = await Self.read(timeout: 0.1, grace: 0.1, ledger: ledger, cancel: {
            _ = cancelStall.wait(timeout: .now() + 10)
            gate.open()
        }, load: {
            await gate.wait()
            return "late header"
        })
        XCTAssertEqual(value, "unavailable")
        XCTAssertLessThan(clock.now - start, .seconds(2), "cancelLoading() runs off the scan worker")
        XCTAssertEqual(ledger.abandonedCount, 1)
        cancelStall.signal()
        await Self.awaitDrained(ledger)
        XCTAssertEqual(ledger.abandonedCount, 0)
    }

    func testFinishedReadWithBlockedReleaseCountsAgainstTheLimit() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 1)
        let deallocation = DispatchSemaphore(value: 0)
        let clock = ContinuousClock()
        let start = clock.now
        let value = await Self.read(grace: 0.1, ledger: ledger, blockingDeallocation: deallocation) { "header" }
        XCTAssertEqual(value, "header", "The result is not late; only its release is")
        XCTAssertLessThan(clock.now - start, .seconds(2), "A slow release delays the result by the grace at most")
        XCTAssertEqual(ledger.abandonedCount, 1)
        let started = Counter()
        let refused = await Self.read(ledger: ledger) { started.increment(); return "header" }
        XCTAssertEqual(refused, "unavailable", "Blocked releases can't pile up past the limit")
        XCTAssertEqual(started.count, 0)
        deallocation.signal()
        await Self.awaitDrained(ledger)
        XCTAssertEqual(ledger.abandonedCount, 0)
    }

    func testReadCancelledAsItFinishesDropsItsResult() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 1)
        let cancelled = FolderScanner.CancelFlag()
        let value = await Self.read(ledger: ledger, isCancelled: { cancelled.isSet }) {
            cancelled.set()
            return "header"
        }
        XCTAssertEqual(value, "unavailable")
        XCTAssertEqual(ledger.abandonedCount, 0)
    }

    func testCancelledScanStopsWaitingLongBeforeTheTimeout() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 4)
        let gate = Gate()
        let started = Gate()
        let cancelled = FolderScanner.CancelFlag()
        let clock = ContinuousClock()
        let reader = Task {
            await Self.read(ledger: ledger, isCancelled: { cancelled.isSet }, load: {
                started.open()
                await gate.wait()
                return "late header"
            })
        }
        await started.wait()
        let start = clock.now
        cancelled.set()
        let value = await reader.value
        let elapsed = clock.now - start
        XCTAssertEqual(value, "unavailable")
        XCTAssertLessThan(elapsed, .seconds(3), "Close and Rescan wait at most the grace period, not 15 s")
        XCTAssertEqual(ledger.abandonedCount, 1)
        gate.open()
        await Self.awaitDrained(ledger)
    }

    func testCancelledScanSkipsTheReadEntirely() async {
        let ledger = NativeMediaHeaderRead.Ledger(limit: 1)
        let started = Counter()
        let value = await Self.read(ledger: ledger, isCancelled: { true }) {
            started.increment()
            return "header"
        }
        XCTAssertEqual(value, "unavailable")
        XCTAssertEqual(started.count, 0)
    }

    /// A FIFO makes AVFoundation's own read block until a writer appears,
    /// a real native read that never returns by itself.
    func testCancelledVideoScanReturnsPromptlyFromARealBlockedRead() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeHeaderRead-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fifo = folder.appendingPathComponent("stuck.mov")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)

        let cancelled = FolderScanner.CancelFlag()
        let clock = ContinuousClock()
        let returned = FolderScanner.CancelFlag()
        let reader = Task.detached {
            defer { returned.set() }
            return VideoMetadataExtractor.scanInfo(for: fifo, isCancelled: { cancelled.isSet })
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(returned.isSet, "AVFoundation must still be blocked on the FIFO")
        let start = clock.now
        cancelled.set()
        let info = await reader.value
        XCTAssertFalse(info.extractionSucceeded)
        XCTAssertLessThan(clock.now - start, .seconds(3))
        XCTAssertEqual(NativeMediaHeaderRead.Ledger.shared.abandonedCount, 1,
                       "The asset stays counted while AVFoundation's open is blocked")

        // Release AVFoundation's blocked open with writers that close at once
        // (end of file), so an abandoned read drains before the next test. A
        // nonblocking writer opens only while a reader waits, hence the retries.
        for _ in 0..<100 where NativeMediaHeaderRead.Ledger.shared.abandonedCount > 0 {
            let writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(NativeMediaHeaderRead.Ledger.shared.abandonedCount, 0)
    }

    /// Fails instead of hanging when a regression never releases.
    private static func awaitDrained(_ ledger: NativeMediaHeaderRead.Ledger,
                                     file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while ledger.abandonedCount > 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(ledger.abandonedCount, 0, "Abandoned reads never drained", file: file, line: line)
    }
}
