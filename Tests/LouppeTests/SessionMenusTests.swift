import AppKit
import Combine
import XCTest
@testable import Louppe

/// `AppSceneTests` reads the real menus; this counts how often they are built.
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
        count = try await updates {
            store.viewMode = .gallery
            menus.noteClick()
            store.viewMode = .grid
        }
        XCTAssertEqual(count, 1, "A click and back at once: the item it checked must follow")
        count = try await updates { store.goNext() }
        XCTAssertEqual(count, 0, "The click counts once")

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
}
