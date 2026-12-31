import AppKit
import Combine
import XCTest
@testable import Louppe

/// `AppSceneTests` reads the real menus; this counts how often they are built,
/// and checks that views never keep an old photo, selection or mark.
@MainActor
final class SessionMenusTests: XCTestCase {
    func testTheMenusAreBuiltAgainOnlyForAChangeTheyShow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12), menus = SessionMenus(store: store)
        var published = 0
        let counting = menus.objectWillChange.sink { published += 1 }
        defer { counting.cancel() }
        func updates(_ change: () -> Void) async throws -> Int {
            // What the change before this one left to do.
            try await Task.sleep(for: .milliseconds(50))
            published = 0
            change()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(menus.state, SessionMenuState(store))
            return published
        }
        store.viewMode = .gallery
        store.setIndex(0)

        var count = try await updates { store.goNext() }
        XCTAssertEqual(count, 0, "A step")
        count = try await updates { store.rate(.yes) }
        XCTAssertEqual(count, 1, "A decision: Undo and Clear All Decisions")
        count = try await updates { store.viewMode = .grid }
        XCTAssertEqual(count, 1, "Another view")
        count = try await updates {
            store.viewMode = .gallery
            store.viewMode = .grid
        }
        XCTAssertEqual(count, 0, "There and back at once")
        count = try await updates { store.goNext() }
        XCTAssertEqual(count, 0, "A step in Grid")

        // The menu bar opens: built once more after any change, a step too.
        let menuBar = NSApplication.shared.mainMenu
        defer { NSApp.mainMenu = menuBar }
        NSApp.mainMenu = NSMenu()
        func open(_ menu: NSMenu?) { NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu) }
        count = try await updates { open(NSMenu()) }
        XCTAssertEqual(count, 0, "Another menu")
        count = try await updates { open(NSApp.mainMenu) }
        XCTAssertEqual(count, 1, "After a step")
        count = try await updates { open(NSApp.mainMenu) }
        XCTAssertEqual(count, 0, "Nothing has changed since")
    }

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
