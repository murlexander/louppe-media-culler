import XCTest
@testable import Louppe

@MainActor
final class SelectionStateTests: XCTestCase {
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

    func testSelectingToAnEdgeFollowsTheVisibleOrder() {
        let store = readyStore()
        store.items = ["D.JPG", "C.JPG", "B.JPG", "E.JPG"].map(makeItem)
        store.sort.ascending = false
        store.sort.ascending = true
        XCTAssertEqual(store.visibleIndices, [2, 1, 0, 3])
        store.setIndex(1)

        store.selectToEdge(forward: true)
        XCTAssertEqual(store.selectedIndices, [1, 0, 3])
        store.selectToEdge(forward: false)
        XCTAssertEqual(store.selectedIndices, [2, 1])

        store.setSelection([0, 99])
        XCTAssertEqual(store.selectedIndices, [0], "a drag can outlive the photo it started on")
        store.commitSelectionAnchor()
        XCTAssertEqual(store.currentIndex, 0)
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

    func testUndoFollowsThePhotoWhenTheOrderChanged() {
        let store = readyStore()
        store.toggleRating(at: 1)
        let rated = store.items[1]
        XCTAssertEqual(rated.rating, .yes)

        store.items = [store.items[3], store.items[2], store.items[0], rated]
        store.sort.ascending.toggle()
        store.undo()

        XCTAssertEqual(rated.rating, .undecided)
        XCTAssertEqual(store.currentItem?.id, rated.id)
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
