import Foundation
import XCTest
@testable import Louppe

final class DuplicateBurstAnalysisTests: XCTestCase {
    @MainActor
    func testNavigationDuringBurstRequestDoesNotStealCurrentPhoto() async throws {
        let store = SessionStore(reviewDefaults: temporaryDefaults())
        let date = Date(timeIntervalSince1970: 100)
        store.items = [item(id: "A.JPG", captureDate: date), item(id: "B.JPG", captureDate: date),
                       item(id: "C.JPG", captureDate: date.addingTimeInterval(100))]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.enterGroupedReview(.captureBursts)
        store.setIndex(2)
        try await waitForAnalysis(store)
        XCTAssertEqual(store.currentIndex, 2)
        XCTAssertEqual(store.groupedReviewMode, .off)
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        // A later explicit request reuses the ready metadata.
        store.enterGroupedReview(.captureBursts)
        XCTAssertEqual(store.groupedReviewMode, .captureBursts)
        XCTAssertEqual(store.visibleIndices, [0, 1])
    }

    @MainActor
    func testLatestSensitivityAndModeWinWhileCompletedMembershipRemains() async throws {
        let gate = MembershipGate()
        let store = groupedStore(gate)
        store.enterGroupedReview(.likelySimilarPhotos)
        try await waitUntil { await gate.count == 1 }
        await gate.release(0, ids: ["A.JPG", "B.JPG"])
        try await waitUntil { !store.isDuplicateBurstAnalysisRunning }
        XCTAssertEqual(store.visibleIndices, [0, 1])
        store.setVisualSimilarityDistance(3)
        try await waitUntil { await gate.count == 2 }
        XCTAssertEqual(store.visibleIndices, [0, 1], "Pending sensitivity keeps completed membership")
        store.setVisualSimilarityDistance(16)
        try await waitUntil { await gate.count == 3 }
        await gate.release(2, ids: ["B.JPG", "C.JPG"])
        try await waitUntil { !store.isDuplicateBurstAnalysisRunning }
        await gate.release(1, ids: ["A.JPG", "C.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.visualSimilarityDistance, 16)
        XCTAssertEqual(store.visibleIndices, [1, 2])
        store.enterGroupedReview(.exactDuplicates)
        try await waitUntil { await gate.count == 4 }
        XCTAssertEqual(store.groupedReviewMode, .likelySimilarPhotos)
        XCTAssertEqual(store.visibleIndices, [1, 2])
        store.enterGroupedReview(.captureBursts)
        try await waitUntil { await gate.count == 5 }
        await gate.release(4, ids: ["A.JPG", "C.JPG"])
        try await waitUntil { !store.isDuplicateBurstAnalysisRunning }
        await gate.release(3, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReviewMode, .captureBursts)
        XCTAssertEqual(store.visibleIndices, [0, 2])
        store.beginTerminationPreparation()
    }

    @MainActor
    func testCancelNavigationAndReplacementRejectPendingMembership() async throws {
        let gate = MembershipGate()
        let store = groupedStore(gate)
        store.enterGroupedReview(.exactDuplicates)
        try await waitUntil { await gate.count == 1 }
        store.setIndex(2)
        await gate.release(0, ids: ["A.JPG", "B.JPG"])
        try await waitUntil { !store.isDuplicateBurstAnalysisRunning }
        XCTAssertEqual(store.groupedReviewMode, .off)
        XCTAssertEqual(store.currentIndex, 2)
        store.enterGroupedReview(.likelySimilarPhotos)
        try await waitUntil { await gate.count == 2 }
        store.exitGroupedReview()
        await gate.release(1, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReviewMode, .off)
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        store.enterGroupedReview(.captureBursts)
        try await waitUntil { await gate.count == 3 }
        store.items = [item(id: "A.JPG", captureDate: Date(timeIntervalSince1970: 100), fileSize: 2)]
        store.rebuildDerivedDataForTesting()
        await gate.release(2, ids: ["A.JPG", "B.JPG"])
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(store.groupedReviewMode, .off)
        XCTAssertEqual(store.visibleIndices, [0])
        XCTAssertFalse(store.isDuplicateBurstAnalysisRunning)
        store.beginTerminationPreparation()
    }

    @MainActor
    private func groupedStore(_ gate: MembershipGate) -> SessionStore {
        let defaults = temporaryDefaults()
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
        let store = SessionStore(reviewDefaults: defaults, duplicateBurstGrouping: { _, mode, distance, interval in
            await gate.groups(mode: mode, distance: distance, interval: interval)
        })
        store.items = ["A.JPG", "B.JPG", "C.JPG"].map { item(id: $0, captureDate: Date(timeIntervalSince1970: 100)) }
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        return store
    }

    @MainActor
    private func waitForAnalysis(_ store: SessionStore) async throws {
        let deadline = Date().addingTimeInterval(5)
        while store.isDuplicateBurstAnalysisRunning, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.duplicateBurstAnalysisState, .ready)
    }

    func testExactDuplicateFilesMergeRAWJPEGProjectionIntoOneReviewGroup() throws {
        let directory = try temporaryFolder("DuplicateTests")

        let rawA = directory.appendingPathComponent("A.RAW")
        let rawB = directory.appendingPathComponent("B.RAW")
        let jpegA = directory.appendingPathComponent("A.JPG")
        let jpegB = directory.appendingPathComponent("B.JPG")
        try Data("same raw bytes".utf8).write(to: rawA)
        try Data("same raw bytes".utf8).write(to: rawB)
        try Data("same jpeg bytes".utf8).write(to: jpegA)
        try Data("same jpeg bytes".utf8).write(to: jpegB)

        let result = try DuplicateBurstAnalysis.analyze([
            input(
                id: "A.RAW",
                exactFiles: [rawA, jpegA].map {
                    DuplicateBurstAnalysis.ExactFile(
                        reviewItemID: "A.RAW",
                        url: $0,
                        fileSize: Int64((try? Data(contentsOf: $0).count) ?? 0)
                    )
                }
            ),
            input(
                id: "B.RAW",
                exactFiles: [rawB, jpegB].map {
                    DuplicateBurstAnalysis.ExactFile(
                        reviewItemID: "B.RAW",
                        url: $0,
                        fileSize: Int64((try? Data(contentsOf: $0).count) ?? 0)
                    )
                }
            ),
        ])

        let groups = result.groups(
            for: .exactDuplicates,
            visualDistance: 8,
            burstInterval: 2
        )
        XCTAssertEqual(groups.map(\.itemIDs), [["A.RAW", "B.RAW"]])
    }

    func testVisualSensitivityOnlyGroupsNearbyPerceptualHashes() {
        let result = DuplicateBurstAnalysis.Result(
            exactDuplicateItemSets: [],
            visualFingerprints: [
                .init(itemID: "A", hash: 0x1111_0000_0000_0000),
                .init(itemID: "B", hash: 0x1111_0000_0000_0003),
                .init(itemID: "C", hash: 0x2222_0000_0000_0000),
            ],
            burstCandidates: [],
            analyzedExactFileCount: 0,
            analyzedVisualPhotoCount: 3
        )

        XCTAssertTrue(result.groups(
            for: .likelySimilarPhotos,
            visualDistance: 1,
            burstInterval: 2
        ).isEmpty)
        XCTAssertEqual(
            result.groups(
                for: .likelySimilarPhotos,
                visualDistance: 2,
                burstInterval: 2
            ).map(\.itemIDs),
            [["A", "B"]]
        )
    }

    func testBurstGroupsUseConsecutiveCaptureTimeGap() {
        let start = Date(timeIntervalSince1970: 1_000)
        let result = DuplicateBurstAnalysis.Result(
            exactDuplicateItemSets: [],
            visualFingerprints: [],
            burstCandidates: [
                .init(itemID: "A", captureDate: start),
                .init(itemID: "B", captureDate: start.addingTimeInterval(1.8)),
                .init(itemID: "C", captureDate: start.addingTimeInterval(5)),
                .init(itemID: "D", captureDate: start.addingTimeInterval(6.9)),
            ],
            analyzedExactFileCount: 0,
            analyzedVisualPhotoCount: 0
        )

        XCTAssertEqual(
            result.groups(
                for: .captureBursts,
                visualDistance: 8,
                burstInterval: 2
            ).map(\.itemIDs),
            [["A", "B"], ["C", "D"]]
        )
        XCTAssertTrue(result.groups(
            for: .captureBursts,
            visualDistance: 8,
            burstInterval: 1
        ).isEmpty)
    }

    func testPreparedIndexKeepsOnlyFilteredGroupMembersAndRestoresNoDuplicates() {
        let items = [
            item(id: "A.JPG"),
            item(id: "B.JPG"),
            item(id: "C.PNG"),
        ]
        var index = PreparedSessionIndex()
        index.rebuildItems(items, sort: PhotoSort())
        var filter = PhotoFilter()
        filter.excludedTypes = ["PNG"]
        index.applyFilter(filter, to: items, sort: PhotoSort(), isGroupingEnabled: true)
        index.applyGroupedReview([
            .init(
                id: "exact-A",
                mode: .exactDuplicates,
                itemIDs: ["A.JPG", "C.PNG"]
            ),
            .init(
                id: "exact-overlap",
                mode: .exactDuplicates,
                itemIDs: ["A.JPG", "B.JPG"]
            ),
        ], to: items)

        XCTAssertEqual(index.visibleIndices, [0, 1])
        XCTAssertEqual(index.visibleGroups.count, 1)
        XCTAssertEqual(index.visibleGroups.first?.title, "Exact duplicates · 2 items · matching file fingerprints")
    }

    func testMissingDatesAndNonPhotosAreExcludedAndImportedDatesStayInferred() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let inputs = [
            burstInput(id: "camera-a", date: start, source: .exifOriginal),
            burstInput(id: "camera-b", date: start.addingTimeInterval(0.25), source: .exifOriginal),
            burstInput(id: "import-date", date: start.addingTimeInterval(0.5), source: .fileCreation),
            burstInput(id: "missing", date: nil),
            burstInput(id: "movie", date: start, mediaKind: .video),
        ]
        let result = try DuplicateBurstAnalysis.analyze(inputs, mode: .captureBursts)
        let groups = result.groups(for: .captureBursts, visualDistance: 8, burstInterval: 2)
        XCTAssertEqual(result.burstCandidates.count, 3)
        XCTAssertEqual(groups.map(\.itemIDs), [["camera-a", "camera-b", "import-date"]],
                       "metadata gaps do not partition cameras or identify shutter presses")
        XCTAssertEqual(groups.first?.captureDateNote, "inferred dates")
    }

    private func burstInput(
        id: String,
        date: Date?,
        source: CaptureDateEvidence.Source = .unspecified,
        mediaKind: MediaKind = .photo
    ) -> DuplicateBurstAnalysis.Input {
        .init(id: id, mediaKind: mediaKind, captureDate: date,
              captureDateEvidence: date.map { CaptureDateEvidence(date: $0, source: source) },
              exactFiles: [], visualFiles: [])
    }

    private func input(
        id: String,
        exactFiles: [DuplicateBurstAnalysis.ExactFile]
    ) -> DuplicateBurstAnalysis.Input {
        DuplicateBurstAnalysis.Input(
            id: id,
            mediaKind: .photo,
            captureDate: nil,
            exactFiles: exactFiles,
            visualFiles: []
        )
    }

    private func item(id: String, captureDate: Date? = nil, fileSize: Int64 = 1) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: URL(fileURLWithPath: "/tmp/\(id)"),
            pairedURL: nil,
            captureDate: captureDate,
            cameraModel: nil,
            lensModel: nil,
            fileSize: fileSize
        )
    }

    @MainActor
    func testCancellableMembershipMatchesCompletedGroupsForEveryModeAndSensitivity() throws {
        let result = fixture(count: 128)
        for mode in DuplicateBurstAnalysis.ReviewMode.allCases {
            for distance in [0, 3, 8, 16, 64] {
                for interval in [0.5, 2, 10] {
                    XCTAssertEqual(
                        try result.groupsCancellable(for: mode, visualDistance: distance,
                                                     burstInterval: interval),
                        result.groups(for: mode, visualDistance: distance, burstInterval: interval)
                    )
                }
            }
        }
    }

    @MainActor
    func testMembershipCancellationInterruptsEachModeBeforePublishingPartialGroups() throws {
        let result = fixture(count: 4_000)
        enum Stop: Error { case requested }
        for mode in [DuplicateBurstAnalysis.ReviewMode.exactDuplicates, .likelySimilarPhotos, .captureBursts] {
            var checkpoints = 0
            XCTAssertThrowsError(try result.groups(for: mode, visualDistance: 8, burstInterval: 2,
                                                   checkingCancellation: {
                checkpoints += 1
                if checkpoints == 40 { throw Stop.requested }
            })) { error in
                guard case Stop.requested = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(checkpoints, 40, "Cancellation must interrupt \(mode), not finish its result.")
        }
    }

    private func fixture(count: Int) -> DuplicateBurstAnalysis.Result {
        let ids = (0..<count).map { String(format: "%06d", $0) }
        return .init(
            exactDuplicateItemSets: stride(from: 0, to: count, by: 2).map { [ids[$0 + 1], ids[$0], ids[$0]] },
            visualFingerprints: ids.enumerated().reversed().map {
                .init(itemID: $0.element, hash: UInt64($0.offset / 2))
            },
            burstCandidates: ids.enumerated().reversed().map {
                .init(itemID: $0.element,
                      captureDate: Date(timeIntervalSince1970: Double($0.offset / 2) * 4))
            },
            analyzedExactFileCount: count, analyzedVisualPhotoCount: count
        )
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
