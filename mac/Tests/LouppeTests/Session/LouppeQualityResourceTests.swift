import Combine
import Foundation
import XCTest
@testable import Louppe

/// Resource contracts with deterministic gated workers, independent of decoder timing.
@MainActor
final class LouppeQualityResourceTests: XCTestCase {
    func testSameIDReplacementRejectsRetiredEvidenceBeforeRestart() async throws {
        let probe = QualityResourceProbe()
        let store = makeStore(probe: probe, count: 4)
        store.qualityCues.start()
        try await waitUntil { await probe.snapshot.started.count == 2 }
        let previous = store.items
        store.items = previous.map { item in
            PhotoItem(primaryFile: PhotoFile(
                id: item.id, url: item.primaryURL, captureDate: item.captureDate,
                cameraModel: nil, lensModel: nil, shutterSpeed: 0.001,
                iso: 100, fileSize: item.fileSize + 1
            ))
        }
        store.rebuildDerivedDataForTesting()
        await probe.releaseAll(allowFuture: true)
        try await waitUntil { await probe.snapshot.active == 0 }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(store.qualityCues.evidenceByID.isEmpty)
        XCTAssertEqual(store.qualityCues.coverageCountsForTesting.measured, 0)
        store.qualityCues.start()
        try await waitUntil { store.qualityCues.evidenceByID.count == 4 }
        for index in store.items.indices {
            XCTAssertNotEqual(store.items[index].contentRevision, previous[index].contentRevision)
            XCTAssertEqual(store.qualityCues.evidence(for: store.items[index])?.revision,
                           store.items[index].contentRevision)
            XCTAssertNil(store.qualityCues.evidence(for: previous[index]))
        }
    }

    private func makeStore(probe: QualityResourceProbe, count: Int, histogram: Bool = true) -> SessionStore {
        let name = "LouppeQualityResourceTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        CameraQualityWarningPreferences(isHighlightClippingEnabled: histogram, isShadowClippingEnabled: histogram).save(to: defaults)
        let store = SessionStore(reviewDefaults: defaults, qualityCueMeasurement: { item in
            await probe.measure(item)
        })
        store.items = (0..<count).map { index in
            let id = String(format: "RESOURCE_%04d.JPG", index)
            return PhotoItem(primaryFile: PhotoFile(
                id: id, url: URL(fileURLWithPath: "/private/tmp/louppe-quality-resource-synthetic/\(id)"),
                captureDate: Date(timeIntervalSince1970: Double(index)),
                cameraModel: nil, lensModel: nil, shutterSpeed: 0.001,
                iso: index.isMultiple(of: 2) ? 12_800 : 100, fileSize: 1
            ))
        }
        store.showMetadataPanel = false
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        addTeardownBlock {
            await MainActor.run { store.beginTerminationPreparation() }
            await probe.releaseAll(allowFuture: true)
            await MainActor.run { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        }
        return store
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await predicate()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let ready = await predicate()
        XCTAssertTrue(ready, "Resource contract did not reach its next bounded milestone")
        if !ready { throw QualityResourceTimeout.expired }
    }
}

private enum QualityResourceTimeout: Error { case expired }

/// The gate intentionally does not pretend a cancelled native operation has
/// already exited. Tests control that boundary explicitly, without real I/O.
private actor QualityResourceProbe {
    struct Snapshot: Sendable {
        let started: [String]
        let active: Int
        let peak: Int
    }
    private var started: [String] = []
    private var active = 0
    private var peak = 0
    private var allowFuture = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var snapshot: Snapshot { .init(started: started, active: active, peak: peak) }

    func measure(_ item: PhotoItem) async -> QualityCueEvidence {
        started.append(item.id)
        active += 1
        peak = max(peak, active)
        if !allowFuture { await withCheckedContinuation { waiters.append($0) } }
        active -= 1
        return QualityCueEvidence(item: item,
            analysis: HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: 20, highlightCount: 30, width: 10, height: 10),
            source: .renderedPreview)
    }

    func releaseAll(allowFuture: Bool) {
        self.allowFuture = allowFuture
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
