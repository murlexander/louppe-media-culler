import AppKit
import Combine
import XCTest
@testable import Louppe

/// Counts how often the menus are built,
/// and checks that views never keep an old photo, selection or mark.
@MainActor
final class SessionMenusTests: XCTestCase {
    /// A step, a selection and a mark tell only the views that read them.
    func testNoViewKeepsAnOldPhotoSelectionOrMark() async throws {
        for scope in [CleanUpScope.filtered, .selected] {
            let fixture = try SelectionInteractionFixture()
            defer { fixture.remove() }
            let store = try fixture.readyStore(count: 6)
            store.cleanUpScope = scope
            let views = FollowedValues(store)
            defer { views.close() }
            try await views.assertCurrent(after: "opening")
            let changes: [(String, () -> Void)] = [
                ("a step", { store.goNext() }),
                ("a mark", { store.rate(.yes) }),
                ("a second mark", { store.rate(.no, at: 0) }),
                ("a step back", { store.setIndex(0) }),
                ("the mark taken off", { store.rate(.no) }),
                ("undo", { store.undo() }),
                ("Command-click", { store.toggleSelection(of: 3) }),
                ("a selection", { store.setSelection([1, 2, 4]) }),
                ("a batch mark", { store.rate(.yes) }),
                ("another selection of the same size", { store.setSelection([0, 3, 5]) }),
                ("batch stars", { store.setStarRating(.four) }),
                ("a batch color", { store.setColorLabel(.green) }),
                ("undo of the color", { store.undo() }),
                ("a filter", { store.filter.excludedDecisionStates = [.undecided] }),
                ("a mark that hides its photo", { store.setSelection([]); store.rate(.undecided) }),
                ("a filter that hides everything", { store.filter.excludedDecisionStates = [.yes, .no, .undecided, .mixed] }),
                ("no filter", { store.resetFilter() }),
                ("undo of the hidden mark", { store.undo() }),
                ("no selection", { store.setSelection([]) }),
                ("Clear All Decisions", { store.clearAllRatings() }),
                ("undo of the clearing", { store.undo() }),
                ("Clear Stars and Labels", { store.clearStarsAndLabels() }),
                ("undo of the stars", { store.undo() }),
                ("undo of everything", { while store.canUndo { store.undo() } }),
            ]
            for (name, change) in changes {
                change()
                try await views.assertCurrent(after: "\(name), \(scope)")
            }
            XCTAssertEqual(store.ratedCount, 0)
        }
    }
}
