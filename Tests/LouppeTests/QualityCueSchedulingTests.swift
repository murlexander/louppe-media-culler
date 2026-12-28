import Foundation
import XCTest
@testable import Louppe

/// Tests admission and interruption with controlled rest boundaries. These
/// assertions concern scheduler work; they do not claim a CPU/GPU usage cap.
@MainActor
final class QualityCueSchedulingTests: XCTestCase {
    func testUserPausePersistsUntilExplicitResume() async throws {
        let measurements = CueSchedulingMeasurements()
        let rest = CueSchedulingRestGate()
        let store = makeStore(count: 8, measurements: measurements, rest: { await rest.sleep($0) })
        registerCleanup(store: store, rest: rest)
        store.startQualityCueAnalysis()
        try await waitUntil { await rest.snapshot.waiting == 1 }
        let beforePause = await measurements.started

        store.pauseQualityCueAnalysis(userInitiated: true)
        var preferences = store.qualityCuePreferences
        preferences.highlightPercentageThreshold += 1
        store.updateQualityCuePreferences(preferences)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        store.prioritizeQualityCues(for: store.items[7])
        store.currentIndex = 6
        store.startQualityCueAnalysis()
        try await waitUntil { await rest.snapshot.waiting == 0 }
        await allowScheduledTasksToRun()
        let paused = await measurements.started
        XCTAssertEqual(paused, beforePause)
        XCTAssertTrue(store.isQualityCueAnalysisPaused)
        XCTAssertEqual(store.qualityCueEvidence.count, 2, "Copy suspension preserves reusable evidence")

        store.resumeQualityCueAnalysis()
        try await waitUntil { await rest.snapshot.requests == 2 }
        let resumed = await measurements.started
        XCTAssertFalse(store.isQualityCueAnalysisPaused)
        XCTAssertEqual(resumed.count, 4)
        XCTAssertEqual(Set(resumed).count, 4, "Resume must reuse evidence rather than remeasure covered photos")
        XCTAssertEqual(Set(resumed.dropFirst(2)), Set([store.items[6].id, store.items[7].id]))
    }

    func testPauseFlushesAcceptedCueMatchesWithoutRetargetingSelection() async throws {
        let measurements = CueSchedulingMeasurements(highlights: 30)
        let rest = CueSchedulingRestGate()
        let store = makeStore(count: 8, measurements: measurements, rest: { await rest.sleep($0) })
        registerCleanup(store: store, rest: rest)
        // A metadata match keeps an explicit selection alive before histogram
        // evidence exists. The active highlight rule will add the second item.
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        XCTAssertEqual(store.visibleIndices, [0])
        store.setSelection([0])
        let current = store.currentIndex
        let selected = store.selectedIndices
        store.startQualityCueAnalysis()
        try await waitUntil { await rest.snapshot.waiting == 1 }
        XCTAssertEqual(store.qualityCueEvidence.count, 2)
        XCTAssertNotNil(store.qualityEvidence(for: store.items[1]))
        XCTAssertEqual(store.visibleIndices, [0, 1],
                       "Accepted matches must become visible before adaptive rest can suspend publication")
        XCTAssertEqual(store.currentIndex, current)
        XCTAssertEqual(store.selectedIndices, selected)

        // No elapsed-time threshold is asserted: the rest gate gives a stable
        // boundary after acceptance and before any following batch. Pause must
        // preserve the already-flushed projection and its explicit selection.
        store.pauseQualityCueAnalysis(userInitiated: true)
        XCTAssertEqual(store.visibleIndices, [0, 1])
        XCTAssertEqual(store.currentIndex, current)
        XCTAssertEqual(store.selectedIndices, selected)
        try await waitUntil { await rest.snapshot.waiting == 0 }
        let starts = await measurements.started
        XCTAssertEqual(starts.count, 2)
    }

    private func makeStore(
        count: Int,
        measurements: CueSchedulingMeasurements,
        rest: @escaping @Sendable (Duration) async -> Void,
        pathExtensions: [String]? = nil
    ) -> SessionStore {
        let name = "QualityCueSchedulingTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        CameraQualityWarningPreferences().save(to: defaults)
        let store = SessionStore(reviewDefaults: defaults,
            qualityCueMeasurement: { await measurements.measure($0) },
            qualityCueResources: { .init(lowPower: false, thermal: .nominal) },
            qualityCueRest: rest)
        store.items = (0..<count).map { index in
            let id = String(format: "SCHEDULING_%04d.", index) + (pathExtensions?[index] ?? "JPG")
            return PhotoItem(primaryFile: PhotoFile(
                id: id, url: URL(fileURLWithPath: "/private/tmp/louppe-cue-scheduling-synthetic/\(id)"),
                captureDate: Date(timeIntervalSince1970: Double(index)),
                cameraModel: nil, lensModel: nil,
                iso: index == 0 ? 12_800 : 100, fileSize: 1))
        }
        store.showMetadataPanel = false
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        addTeardownBlock {
            await MainActor.run {
                UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            }
        }
        return store
    }

    private func registerCleanup(store: SessionStore, rest: CueSchedulingRestGate? = nil) {
        addTeardownBlock {
            await MainActor.run { store.beginTerminationPreparation() }
            await rest?.close()
        }
    }

    private func allowScheduledTasksToRun() async {
        for _ in 0..<12 { await Task.yield() }
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !(await predicate()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let satisfied = await predicate()
        XCTAssertTrue(satisfied, "Scheduler did not reach the controlled milestone")
        if !satisfied { throw CueSchedulingTimeout.expired }
    }
}

private enum CueSchedulingTimeout: Error { case expired }

private actor CueSchedulingMeasurements {
    private(set) var started: [String] = []
    private let highlights: Int
    init(highlights: Int = 0) { self.highlights = highlights }
    func measure(_ item: PhotoItem) -> QualityCueEvidence {
        started.append(item.id)
        return QualityCueEvidence(item: item,
            analysis: HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: 0, highlightCount: highlights, width: 10, height: 10),
            source: .renderedPreview)
    }
}

/// A suspended injected sleeper must honor task cancellation, including the
/// race where cancellation arrives just before continuation registration.
private actor CueSchedulingRestGate {
    struct Snapshot: Sendable {
        let requests: Int
        let waiting: Int
        let cancellations: Int
        let manualReleases: Int
        let durations: [Duration]
    }
    private var order: [UUID] = []
    private var durations: [Duration] = []
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var cancelledBeforeRegistration = Set<UUID>()
    private var finished = Set<UUID>()
    private var cancellations = 0
    private var manualReleases = 0
    private var closed = false

    var snapshot: Snapshot {
        .init(requests: order.count, waiting: waiters.count, cancellations: cancellations,
              manualReleases: manualReleases, durations: durations)
    }

    func sleep(_ duration: Duration) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                order.append(id)
                durations.append(duration)
                if Task.isCancelled || cancelledBeforeRegistration.remove(id) != nil {
                    cancellations += 1
                    finished.insert(id)
                    continuation.resume()
                } else if closed {
                    finished.insert(id)
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard !finished.contains(id) else { return }
        if let waiter = waiters.removeValue(forKey: id) {
            cancellations += 1
            finished.insert(id)
            waiter.resume()
        } else {
            cancelledBeforeRegistration.insert(id)
        }
    }

    func close() {
        closed = true
        let remaining = waiters
        waiters.removeAll()
        for (id, waiter) in remaining {
            finished.insert(id)
            waiter.resume()
        }
    }
}
