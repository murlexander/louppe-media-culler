import Foundation
import XCTest
@testable import Louppe

@MainActor
final class SessionPerformanceIntegrationTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "SessionPerformanceIntegration.\(UUID())"
        let value = UserDefaults(suiteName: name)!
        value.set(false, forKey: CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
        value.set(false, forKey: CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
        addTeardownBlock { value.removePersistentDomain(forName: name) }
        return value
    }

    private func item(_ name: String, bytes: Int64 = 1, kind: MediaKind = .photo) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: name, url: URL(fileURLWithPath: "/private/tmp/\(name)"),
            captureDate: Date(timeIntervalSince1970: 100), cameraModel: nil, lensModel: nil,
            mediaKind: kind, fileSize: bytes, rating: .undecided))
    }

    private func wait(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let satisfied = await condition()
        XCTAssertTrue(satisfied)
    }

    func testSortOnlyRetainsStructuralGenerationPendingProofsAndSelection() {
        let store = SessionStore(reviewDefaults: defaults())
        store.items = [item("Z.JPG"), item("A.JPG"), item("B.JPG")]
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        store.setSelection([0, 2])
        store.toggleRating(at: 0)
        let generation = store.structuralIndexGenerationForTesting
        let pending = store.pendingContentFileIDsForTesting
        let selected = Set(store.selectedIndices.map { store.items[$0].id })
        for key in [PhotoSort.Key.camera, .decision, .starRating, .colorLabel, .captureDate] {
            store.sort = PhotoSort(key: key, ascending: false)
            XCTAssertEqual(store.structuralIndexGenerationForTesting, generation)
            XCTAssertEqual(store.pendingContentFileIDsForTesting, pending)
            XCTAssertEqual(Set(store.selectedIndices.map { store.items[$0].id }), selected)
        }
        // Same-count replacement invalidates the canonical order and ID maps.
        store.items = [item("D.JPG"), item("C.JPG"), item("B.JPG")]
        store.sort = PhotoSort(key: .decision, ascending: true)
        XCTAssertGreaterThan(store.structuralIndexGenerationForTesting, generation)
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].id }, ["B.JPG", "C.JPG", "D.JPG"])
        store.beginTerminationPreparation()
    }

    func testLatestSensitivityAndModeWinWhileCompletedMembershipRemains() async throws {
        let gate = MembershipGate()
        let store = SessionStore(reviewDefaults: defaults(), duplicateBurstGrouping: { _, mode, distance, interval in
            await gate.groups(mode: mode, distance: distance, interval: interval)
        })
        store.items = [item("A.JPG"), item("B.JPG"), item("C.JPG")]
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        store.groupedReview.enter(.likelySimilarPhotos)
        try await wait { await gate.count == 1 }
        await gate.release(0, ids: ["A.JPG", "B.JPG"])
        try await wait { !store.groupedReview.isAnalyzing }
        XCTAssertEqual(store.visibleIndices, [0, 1])
        store.groupedReview.setVisualDistance(3)
        try await wait { await gate.count == 2 }
        XCTAssertEqual(store.visibleIndices, [0, 1], "Pending sensitivity keeps completed membership")
        store.groupedReview.setVisualDistance(16)
        try await wait { await gate.count == 3 }
        await gate.release(2, ids: ["B.JPG", "C.JPG"])
        try await wait { !store.groupedReview.isAnalyzing }
        await gate.release(1, ids: ["A.JPG", "C.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReview.visualDistance, 16)
        XCTAssertEqual(store.visibleIndices, [1, 2])
        store.groupedReview.enter(.exactDuplicates)
        try await wait { await gate.count == 4 }
        XCTAssertEqual(store.groupedReview.mode, .likelySimilarPhotos)
        XCTAssertEqual(store.visibleIndices, [1, 2])
        store.groupedReview.enter(.captureBursts)
        try await wait { await gate.count == 5 }
        await gate.release(4, ids: ["A.JPG", "C.JPG"])
        try await wait { !store.groupedReview.isAnalyzing }
        await gate.release(3, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReview.mode, .captureBursts)
        XCTAssertEqual(store.visibleIndices, [0, 2])
        store.beginTerminationPreparation()
    }

    func testCancelNavigationAndReplacementRejectPendingMembership() async throws {
        let gate = MembershipGate()
        let store = SessionStore(reviewDefaults: defaults(), duplicateBurstGrouping: { _, mode, distance, interval in
            await gate.groups(mode: mode, distance: distance, interval: interval)
        })
        store.items = [item("A.JPG"), item("B.JPG"), item("C.JPG")]
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        store.groupedReview.enter(.exactDuplicates)
        try await wait { await gate.count == 1 }
        store.setIndex(2)
        await gate.release(0, ids: ["A.JPG", "B.JPG"])
        try await wait { !store.groupedReview.isAnalyzing }
        XCTAssertEqual(store.groupedReview.mode, .off)
        XCTAssertEqual(store.currentIndex, 2)
        store.groupedReview.enter(.likelySimilarPhotos)
        try await wait { await gate.count == 2 }
        store.groupedReview.exit()
        await gate.release(1, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReview.mode, .off)
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        store.groupedReview.enter(.captureBursts)
        try await wait { await gate.count == 3 }
        store.items = [item("A.JPG", bytes: 2)]
        store.rebuildDerivedDataForTesting()
        await gate.release(2, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReview.mode, .off)
        XCTAssertEqual(store.visibleIndices, [0])
        XCTAssertFalse(store.groupedReview.isAnalyzing)
        store.beginTerminationPreparation()
    }
}

private actor MembershipGate {
    private struct Request {
        let mode: DuplicateBurstAnalysis.ReviewMode
        let continuation: CheckedContinuation<[DuplicateBurstAnalysis.Group], Never>
    }
    private var requests: [Request] = []
    var count: Int { requests.count }
    func groups(mode: DuplicateBurstAnalysis.ReviewMode, distance: Int, interval: TimeInterval) async -> [DuplicateBurstAnalysis.Group] {
        await withCheckedContinuation { requests.append(Request(mode: mode, continuation: $0)) }
    }
    func release(_ index: Int, ids: [String]) {
        let request = requests[index]
        request.continuation.resume(returning: [.init(id: "test-\(index)", mode: request.mode, itemIDs: ids)])
    }
}
