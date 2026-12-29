import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ReviewPreferencesTests: XCTestCase {
    func testLastDecisionStaysAtLastItemAndUndoRestoresIt() {
        let store = readyStore(decisions: [.yes, .no, .undecided])
        store.setIndex(2)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 2)
        store.undo()
        XCTAssertEqual(store.items[2].rating, .undecided)
        XCTAssertEqual(store.currentIndex, 2)
    }

    func testAdvancementOffPreservesMultiSelectionAndOneUndoRestoresBatch() {
        let defaults = makeDefaults()
        ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
        let store = readyStore(defaults: defaults)
        store.selectRange(to: 1)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.selectedIndices, [0, 1])
        XCTAssertEqual(store.items.map(\.rating), [.yes, .yes, .undecided])
        store.undo()
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
    }

    func testAdvancementOnRatesBatchAndCollapsesSelectionToTheItemAfterIt() {
        let store = readyStore()
        store.selectRange(to: 1)
        store.rate(.no)
        XCTAssertEqual(store.currentIndex, 2, "the first item after the batch in display order")
        XCTAssertTrue(store.selectedIndices.isEmpty)
        XCTAssertEqual(store.items.map(\.rating), [.no, .no, .undecided])
        store.undo()
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
    }

    func testUnmarkedFilterDoesNotSkipTheNextItemInEitherDirection() {
        for ascending in [true, false] {
            let store = readyStore()
            store.sort = PhotoSort(key: .name, ascending: ascending)
            store.filter.excludedDecisionStates = [.yes, .no]
            store.setIndex(ascending ? 0 : 2)
            store.rate(.yes)
            XCTAssertEqual(store.currentIndex, 1)
            XCTAssertEqual(store.visibleIndices.count, 2)
            store.rate(.no)
            XCTAssertEqual(store.currentIndex, ascending ? 2 : 0)
            store.rate(.yes)
            XCTAssertTrue(store.visibleIndices.isEmpty)
            let ratings = store.items.map(\.rating)
            store.rate(.no)
            XCTAssertEqual(store.items.map(\.rating), ratings, "empty review cannot rate hidden media")
        }
    }

    func testAdvancementOffFilterRemovalKeepsNearestItemInDisplayedOrder() {
        let defaults = makeDefaults()
        ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
        let store = readyStore(defaults: defaults)
        store.sort = PhotoSort(key: .name, ascending: false)
        store.filter.excludedDecisionStates = [.yes, .no]
        store.setIndex(2)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 1)
        XCTAssertEqual(store.effectiveSelection, [1])
        store.selectRange(to: 0)
        store.rate(.no)
        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertTrue(store.selectedIndices.isEmpty)
    }

    func testPointerAndAccessibleTileDecisionsNeverAdvanceAndStarsStayIndependent() {
        let store = readyStore()
        store.toggleRating(at: 0)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.items[0].rating, .yes)
        store.rate(.no, at: 0)
        XCTAssertEqual(store.currentIndex, 0)
        store.setStarRating(.five)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.items[0].rating, .no)
        XCTAssertEqual(store.items[0].starRatingState, .stars(.five))
    }

    func testPendingSearchIsAppliedBeforeReviewDecision() {
        let store = readyStore()
        store.filter.searchText = "C.JPG"
        store.rate(.yes)
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .yes])
        XCTAssertEqual(store.currentIndex, 2)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ReviewPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    private func readyStore(
        decisions: [Rating] = [.undecided, .undecided, .undecided],
        defaults: UserDefaults? = nil
    ) -> SessionStore {
        let store = SessionStore(reviewDefaults: defaults ?? makeDefaults())
        store.items = decisions.enumerated().map { index, rating in
            let name = "\(UnicodeScalar(65 + index)!).JPG"
            return PhotoItem(primaryFile: PhotoFile(
                id: name,
                url: URL(fileURLWithPath: "/tmp/\(name)"),
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                fileSize: 1,
                rating: rating
            ))
        }
        store.phase = .ready
        store.sort = PhotoSort(key: .name)
        store.rebuildDerivedDataForTesting()
        return store
    }

    private func key(_ character: String, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
        )!
    }
}
