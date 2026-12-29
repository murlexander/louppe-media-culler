import AppKit
import XCTest
@testable import Louppe

@MainActor
final class MenuShortcutColumnsTests: XCTestCase {
    func testNativeHintsExistOnlyDuringTrackingAndNestedTrackingKeepsThemVisible() {
        let app = NSApplication.shared
        let previous = app.mainMenu
        defer { app.mainMenu = previous }
        let main = NSMenu(title: "Main")
        let file = NSMenu(title: "File")
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        fileItem.submenu = file
        main.addItem(fileItem)
        let nested = NSMenu(title: "Nested")
        let nestedItem = NSMenuItem(title: "Nested", action: nil, keyEquivalent: "")
        nestedItem.submenu = nested
        file.addItem(nestedItem)
        let target = MenuActionTarget()
        let clear = NSMenuItem(title: L10n.text("Clear All Decisions…"),
                               action: #selector(MenuActionTarget.performMenuAction(_:)), keyEquivalent: "")
        clear.target = target
        file.autoenablesItems = false
        file.addItem(clear)
        app.mainMenu = main
        let store = SessionStore(automaticallyRecoversInterruptedOperations: false)
        let columns = MenuShortcutColumns(store: store)
        columns.refresh()
        XCTAssertEqual(clear.keyEquivalent, "")
        for char in ["r", "R"] {
            XCTAssertFalse(file.performKeyEquivalent(with: event(char, code: 15)))
            XCTAssertFalse(file.performKeyEquivalent(with: event(char, code: 15, modifiers: .command)))
        }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: file)
        XCTAssertEqual(clear.keyEquivalent, "R")
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nested)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nested)
        XCTAssertEqual(clear.keyEquivalent, "R", "Closing a submenu must not clear a still-open parent")
        let late = NSMenuItem(title: L10n.text("Rescan Folder"), action: nil, keyEquivalent: "")
        file.addItem(late)
        XCTAssertEqual(late.keyEquivalent, "⌘R")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: file)
        XCTAssertEqual(clear.keyEquivalent, "")
        XCTAssertEqual(late.keyEquivalent, "")
        XCTAssertTrue(clear.allowsAutomaticKeyEquivalentLocalization)
        XCTAssertTrue(clear.allowsAutomaticKeyEquivalentMirroring)
        for char in ["r", "R"] {
            XCTAssertFalse(file.performKeyEquivalent(with: event(char, code: 15)))
            XCTAssertFalse(file.performKeyEquivalent(with: event(char, code: 15, modifiers: .command)))
        }
        XCTAssertEqual(target.count, 0)
        withExtendedLifetime(columns) {}
    }

    private func event(_ character: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
        )!
    }
}

@MainActor
private final class MenuActionTarget: NSObject {
    var count = 0
    @objc func performMenuAction(_ sender: NSMenuItem) { count += 1 }
}
