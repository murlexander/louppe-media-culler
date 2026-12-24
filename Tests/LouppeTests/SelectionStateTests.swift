import XCTest
@testable import Louppe

@MainActor
final class SelectionStateTests: XCTestCase {
    func testSelectionSummaryFollowsSelectionFilteringAndItemReplacement() {
        let store = readyStore()
        XCTAssertNil(store.multiSelectionSummary)
        store.selectAllVisible()
        XCTAssertEqual(store.multiSelectionSummary?.count, 4)
        XCTAssertEqual(store.multiSelectionSummary?.totalBytes, 4)

        // Warm the summary, then replace metadata at the same numeric index.
        store.items[0] = PhotoItem(
            id: "Replacement.JPG",
            primaryURL: URL(fileURLWithPath: "/tmp/Replacement.JPG"),
            pairedURL: nil,
            captureDate: nil,
            cameraModel: "New camera",
            lensModel: nil,
            fileSize: 100
        )
        XCTAssertEqual(store.multiSelectionSummary?.totalBytes, 103)
        XCTAssertEqual(store.multiSelectionSummary?.cameras, ["New camera", "Unknown"])

        store.filter.excludedTypes = ["PNG"]
        XCTAssertEqual(store.multiSelectionSummary?.count, 2)
        XCTAssertEqual(store.multiSelectionSummary?.totalBytes, 101)
        store.clearSelection()
        XCTAssertNil(store.multiSelectionSummary)
        store.setSelection([1, 3])
        XCTAssertEqual(store.multiSelectionSummary?.totalBytes, 2)
        store.items = []
        XCTAssertNil(store.multiSelectionSummary)
    }

    /// The one-pass summary against the separate passes it replaced.
    func testSelectionSummaryMatchesSeparatePasses() {
        let cameras: [String?] = ["X-T5", " X-T5\n", "Z 8", "z 9", "", "  ", nil]
        let films: [FujiFilmSimulation?] = [.provia, .velvia, .astia, nil]
        let kinds: [MediaKind] = [.photo, .photo, .video, .audio, .text]
        func labels(_ values: [String?]) -> [String] {
            let trimmed = values.map { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            return Set(trimmed.filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                + (trimmed.contains("") ? [L10n.text("Unknown")] : [])
        }
        for round in 0..<200 {
            let items = (0..<Int.random(in: 0...30)).map { index in
                PhotoItem(
                    id: "\(index)", primaryURL: URL(fileURLWithPath: "/tmp/\(index).\(["JPG", "RAF", "mov"].randomElement()!)"),
                    pairedURL: Bool.random() ? URL(fileURLWithPath: "/tmp/\(index)b.JPG") : nil,
                    captureDate: Bool.random() ? Date(timeIntervalSince1970: Double.random(in: 0...1e9)) : nil,
                    cameraModel: cameras.randomElement()!, lensModel: cameras.randomElement()!,
                    filmSimulation: films.randomElement()!, mediaKind: kinds.randomElement()!,
                    fileSize: round.isMultiple(of: 9) ? Int64.max / 3 : Int64.random(in: 0...1_000), pairedFileSize: 5)
            }
            let summary = PhotoSelectionSummary(items: items)
            XCTAssertEqual(summary.count, items.count)
            XCTAssertEqual(summary.fileCount, items.reduce(0) { $0 + $1.allURLs.count })
            XCTAssertEqual([summary.photoCount, summary.videoCount, summary.audioCount, summary.textCount],
                           [MediaKind.photo, .video, .audio, .text].map { kind in items.count { $0.mediaKind == kind } })
            XCTAssertEqual(summary.cameras, labels(items.map(\.cameraModel)))
            XCTAssertEqual(summary.lenses, labels(items.map(\.lensModel)))
            XCTAssertEqual(Set(summary.filmSimulations), Set(items.compactMap { $0.filmSimulation?.label }))
            let days = items.compactMap(\.captureDay)
            XCTAssertEqual(summary.captureDayRange?.lowerBound, days.min())
            XCTAssertEqual(summary.captureDayRange?.upperBound, days.max())
            XCTAssertEqual(summary.unknownDateCount, items.count - days.count)
            XCTAssertEqual(summary.totalBytes, items.reduce(Int64(0)) {
                let (sum, overflowed) = $0.addingReportingOverflow($1.totalFileSize)
                return overflowed ? .max : sum
            })
            XCTAssertEqual(Set(summary.fileTypes), Set(items.map(\.fileTypeLabel)))
        }
    }

    func testSelectionMetadataReadsStayLiveForUniformMixedAndEmptySelections() {
        let store = readyStore()
        store.selectAllVisible()
        store.setStarRating(.four)
        store.setColorLabel(.purple)
        store.toggleRating(at: 0)
        XCTAssertEqual(store.effectiveDecisionState, .yes)
        XCTAssertEqual(store.effectiveStarRatingState, .stars(.four))
        XCTAssertEqual(store.effectiveColorLabelState, .label(.purple))

        store.clearSelection()
        store.setIndex(2)
        store.setStarRating(.one)
        store.setColorLabel(.red)
        store.toggleRating(at: 2)
        store.selectAllVisible()
        XCTAssertEqual(store.effectiveDecisionState, .mixed)
        XCTAssertEqual(store.effectiveStarRatingState, .mixed)
        XCTAssertEqual(store.effectiveColorLabelState, .mixed)

        store.filter.excludedTypes = ["JPEG", "PNG"]
        XCTAssertEqual(store.effectiveDecisionState, .undecided)
        XCTAssertEqual(store.effectiveStarRatingState, .unrated)
        XCTAssertEqual(store.effectiveColorLabelState, .none)
    }

    func testLargeSelectionSummaryAndMetadataReadCost() {
        let store = SessionStore()
        store.items = (0..<20_000).map { makeItem("\($0).JPG") }
        store.sort = PhotoSort(key: .name, ascending: true)
        store.phase = .ready
        store.selectAllVisible()

        let start = Date.timeIntervalSinceReferenceDate
        let legacyItems = store.selectedIndices.sorted().map { store.items[$0] }
        let expected = PhotoSelectionSummary(items: legacyItems)
        let cold = Date.timeIntervalSinceReferenceDate - start
        XCTAssertEqual(store.multiSelectionSummary, expected)
        let warmStart = Date.timeIntervalSinceReferenceDate
        for _ in 0..<100 {
            XCTAssertEqual(store.multiSelectionSummary, expected)
        }
        let warm = (Date.timeIntervalSinceReferenceDate - warmStart) / 100
        print("20k selection summary: previous path \(cold)s, cached read \(warm)s")
        XCTAssertEqual(store.effectiveDecisionState, .undecided)
        XCTAssertEqual(store.effectiveStarRatingState, .unrated)
        XCTAssertEqual(store.effectiveColorLabelState, .none)
    }

    func testFileOperationPreventsIdleSystemSleepUntilCompletion() {
        let store = readyStore()
        XCTAssertFalse(store.isPreventingIdleSystemSleep)

        XCTAssertTrue(store.exportWillStart(mode: .copy))
        XCTAssertTrue(store.isPreventingIdleSystemSleep)

        store.finishExport(
            mode: .copy,
            movedIDs: [],
            requiresRecovery: false
        )
        XCTAssertFalse(store.isPreventingIdleSystemSleep)
    }

    func testDisjointSelectionFilteringKeepsDisplayedPhotoInsideDecisionTargets() throws {
        for ascending in [true, false] {
            let suite = "Louppe-FilteredSelection-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
            let store = SessionStore(reviewDefaults: defaults)
            store.items = [
                makeItem("A.PNG"), makeItem("B.JPG"),
                makeItem("C.JPG"), makeItem("D.JPG"),
            ]
            store.sort = PhotoSort(key: .name, ascending: ascending)
            store.phase = .ready
            store.setIndex(0)
            store.setSelection([0, 2, 3])

            store.filter.excludedTypes = ["PNG"]

            XCTAssertEqual(store.selectedIndices, [2, 3])
            XCTAssertEqual(store.currentIndex, ascending ? 2 : 3)
            XCTAssertTrue(store.effectiveSelection.contains(store.currentIndex))
            store.rate(.yes)
            store.setStarRating(.four)
            store.setColorLabel(.purple)
            XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .yes, .yes])
            XCTAssertEqual(store.items.map(\.starRatingState), [.unrated, .unrated, .stars(.four), .stars(.four)])
            XCTAssertEqual(store.items.map(\.colorLabelState), [.none, .none, .label(.purple), .label(.purple)])
            XCTAssertEqual(store.currentIndex, ascending ? 2 : 3)
            XCTAssertEqual(store.selectedIndices, [2, 3])
        }
    }

    func testRangeSelectionDropsMembersHiddenByFilter() {
        let store = readyStore()
        store.setIndex(1)
        store.selectRange(to: 3)
        XCTAssertEqual(store.selectedIndices, [1, 2, 3])

        store.filter.excludedTypes = ["PNG"]

        XCTAssertEqual(store.visibleIndices, [0, 2])
        XCTAssertEqual(store.selectedIndices, [2])
        XCTAssertEqual(store.currentIndex, 2)
    }

    func testTogglingCurrentMovesAnchorToSurvivingSelection() {
        let store = readyStore()
        store.setIndex(1)

        store.toggleSelection(of: 3)
        XCTAssertEqual(store.selectedIndices, [1, 3])
        XCTAssertEqual(store.currentIndex, 1)

        store.toggleSelection(of: 1)
        XCTAssertEqual(store.selectedIndices, [3])
        XCTAssertEqual(store.currentIndex, 3)
    }

    func testBatchRatingAndUndoKeepSelectionAndIdentityRules() {
        let store = readyStore()
        store.selectRange(to: 2)

        store.rate(.yes)

        XCTAssertEqual(store.items.prefix(3).map(\.rating), [.yes, .yes, .yes])
        XCTAssertTrue(store.selectedIndices.isEmpty)
        XCTAssertEqual(store.currentIndex, 3, "the first item after the batch")

        store.undo()

        XCTAssertEqual(
            store.items.prefix(3).map(\.rating),
            [.undecided, .undecided, .undecided]
        )
        XCTAssertEqual(store.currentIndex, 0)
    }

    func testPlainGridSelectionLeavesRatingUntouchedAndClearsSelection() {
        let store = readyStore()
        store.toggleRating(at: 0)
        store.selectRange(to: 2)

        GridCellActions(store: store, index: 3).selectPhoto(modifiers: [])

        XCTAssertEqual(store.currentIndex, 3)
        XCTAssertTrue(store.selectedIndices.isEmpty)
        XCTAssertEqual(
            store.items.map(\.rating),
            [.yes, .undecided, .undecided, .undecided]
        )
    }

    func testGridRatingControlCyclesEveryStateWithoutAdvancing() {
        let store = readyStore()
        let actions = GridCellActions(store: store, index: 2)

        actions.cycleRating()
        XCTAssertEqual(store.items[2].rating, .yes)
        XCTAssertEqual(store.currentIndex, 2)

        actions.cycleRating()
        XCTAssertEqual(store.items[2].rating, .no)
        XCTAssertEqual(store.currentIndex, 2)

        actions.cycleRating()
        XCTAssertEqual(store.items[2].rating, .undecided)
        XCTAssertEqual(store.currentIndex, 2)
    }

    func testGridRatingControlCountsEveryRapidActivation() {
        let store = readyStore()
        let actions = GridCellActions(store: store, index: 2)

        actions.cycleRating()
        actions.cycleRating()

        XCTAssertEqual(store.items[2].rating, .no)
        XCTAssertEqual(store.currentIndex, 2)
    }

    func testGridRatingControlDoesNotMutateWhileRatingIsUnavailable() {
        let store = readyStore()
        let actions = GridCellActions(store: store, index: 2)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        defer {
            store.finishExport(
                mode: .copy,
                movedIDs: [],
                requiresRecovery: false
            )
        }

        XCTAssertFalse(store.canRate)
        actions.cycleRating()

        XCTAssertEqual(store.items[2].rating, .undecided)
        XCTAssertEqual(store.currentIndex, 0)
    }

    func testGridRubberBandDefersToRatingAndPlayableVideoControls() {
        let tileFrame = CGRect(x: 10, y: 20, width: 170, height: 190)
        let frames = [3: tileFrame]

        XCTAssertFalse(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 170, y: 30),
                tileFrames: frames,
                playableVideoIndices: []
            ),
            "the top-trailing rating target must own its drag"
        )
        XCTAssertFalse(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 135, y: 65),
                tileFrames: frames,
                playableVideoIndices: []
            ),
            "the inner edge of the inset decision target must retain control ownership"
        )
        XCTAssertEqual(
            GridRubberBandHitTest.origin(
                startingAt: CGPoint(x: 30, y: 175),
                tileFrames: frames,
                playableVideoIndices: [],
                draggableIndices: [3]
            ),
            .media(3),
            "a drag from the quality cue icons drags the photo beneath"
        )
        XCTAssertFalse(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 95, y: 105),
                tileFrames: frames,
                playableVideoIndices: [3]
            ),
            "a playable video's centered Play control must own its drag"
        )
        XCTAssertTrue(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 95, y: 105),
                tileFrames: frames,
                playableVideoIndices: []
            ),
            "the same center point remains selection canvas on a photo"
        )
        XCTAssertTrue(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 30, y: 90),
                tileFrames: frames,
                playableVideoIndices: [3]
            )
        )
        XCTAssertTrue(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 30, y: 195),
                tileFrames: frames,
                playableVideoIndices: [3]
            ),
            "the filename below the square media region remains selectable"
        )
        XCTAssertTrue(
            GridRubberBandHitTest.shouldTrackCanvasDrag(
                startingAt: CGPoint(x: 200, y: 30),
                tileFrames: frames,
                playableVideoIndices: [3]
            ),
            "gaps between tiles remain valid selection origins"
        )
    }

    func testGridPhotoClickSignalsFinalCurrentPhoto() {
        let store = readyStore()
        var currentWhenSignalled: Int?
        let actions = GridCellActions(
            store: store,
            index: 3,
            onPointerCurrentChange: {
                currentWhenSignalled = store.currentIndex
            }
        )

        actions.selectPhoto(modifiers: [])

        XCTAssertEqual(currentWhenSignalled, 3)
        XCTAssertEqual(store.currentIndex, 3)
    }

    func testGridRatingClickSignalsOnlyWhenItMovesCurrentPhoto() {
        let store = readyStore()
        var signalCount = 0
        var currentWhenSignalled: Int?
        let actions = GridCellActions(
            store: store,
            index: 2,
            onPointerCurrentChange: {
                signalCount += 1
                currentWhenSignalled = store.currentIndex
            }
        )

        actions.cycleRating()
        actions.cycleRating()

        XCTAssertEqual(signalCount, 1)
        XCTAssertEqual(currentWhenSignalled, 2)
        XCTAssertEqual(store.currentIndex, 2)
        XCTAssertEqual(store.items[2].rating, .no)
    }

    func testGridBatchRatingDoesNotSignalCurrentPhotoChange() {
        let store = readyStore()
        store.selectRange(to: 2)
        var signalCount = 0
        let actions = GridCellActions(
            store: store,
            index: 1,
            onPointerCurrentChange: {
                signalCount += 1
            }
        )

        actions.cycleRating()

        XCTAssertEqual(signalCount, 0)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.items.prefix(3).map(\.rating), [.yes, .yes, .yes])
    }

    func testGridRatingControlPreservesBatchSelectionBehavior() {
        let store = readyStore()
        store.selectRange(to: 2)

        GridCellActions(store: store, index: 1).cycleRating()

        XCTAssertEqual(store.items.prefix(3).map(\.rating), [.yes, .yes, .yes])
        XCTAssertEqual(store.selectedIndices, [0, 1, 2])
        XCTAssertEqual(store.currentIndex, 0)
    }

    func testZeroMatchFilterHasNoImplicitSelection() {
        let store = readyStore()
        store.filter.excludedTypes = ["JPEG", "PNG"]

        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertTrue(store.effectiveSelection.isEmpty)

        store.rate(.no)

        XCTAssertTrue(store.items.allSatisfy { $0.rating == .undecided })
    }

    private func readyStore() -> SessionStore {
        let store = SessionStore()
        store.items = [
            makeItem("A.JPG"),
            makeItem("B.PNG"),
            makeItem("C.JPG"),
            makeItem("D.PNG"),
        ]
        store.sort = PhotoSort(key: .name, ascending: true)
        store.phase = .ready
        return store
    }

    private func makeItem(_ id: String) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: URL(fileURLWithPath: "/tmp/\(id)"),
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: 1
        )
    }

}
