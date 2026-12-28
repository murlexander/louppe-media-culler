import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class NativeSearchFieldTests: XCTestCase {
    /// SwiftUI can redraw once more with the text from before a keystroke. That
    /// used to empty the field and put the caret in front of the first letter.
    func testRedrawWithTheTextFromBeforeAKeystrokeKeepsTextAndCaret() throws {
        let fixture = Fixture(text: "")
        defer { fixture.dismantle() }
        let editor = try fixture.beginEditing()
        for letter in "airdrop" {
            let before = fixture.state.text
            editor.insertText(String(letter), replacementRange: editor.selectedRange())
            let typed = fixture.state.text
            fixture.state.text = before
            fixture.coordinator.update(fixture.field)
            fixture.state.text = typed
            fixture.coordinator.update(fixture.field)
            drainMainQueue()
        }
        XCTAssertEqual(editor.string, "airdrop")
        XCTAssertEqual(fixture.state.text, "airdrop")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 7, length: 0))
    }

    func testMarkedTextSurvivesExternalUpdatesAndOwnsPaletteCommandsUntilCommitted() throws {
        let fixture = Fixture(text: "")
        defer { fixture.dismantle() }
        let editor = try fixture.beginEditing()
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let composedText = editor.string
        let markedRange = editor.markedRange()
        let selection = editor.selectedRange()
        fixture.state.text = "external update"
        fixture.coordinator.update(fixture.field)
        drainMainQueue()
        XCTAssertEqual(editor.string, composedText)
        XCTAssertEqual(editor.markedRange(), markedRange)
        XCTAssertEqual(editor.selectedRange(), selection)

        for (selector, code, characters) in paletteCommands {
            XCTAssertFalse(fixture.coordinator.route(selector, editor: editor,
                                                      event: event(code, characters)))
        }
        XCTAssertTrue(fixture.state.commands.isEmpty)
        editor.unmarkText()
        editor.insertText("日本", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        XCTAssertEqual(fixture.state.text, "日本")
        XCTAssertTrue(fixture.coordinator.route(#selector(NSResponder.moveDown(_:)), editor: editor,
                                                event: event(125, "\u{F701}", [.numericPad, .function])))
        XCTAssertEqual(fixture.state.commands, ["move 1"])
    }

    func testACommandAfterAClickIsRouted() throws {
        let fixture = Fixture(text: "search")
        defer { fixture.dismantle() }
        let editor = try fixture.beginEditing()
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertTrue(fixture.coordinator.route(#selector(NSResponder.moveDown(_:)), editor: editor, event: click))
        XCTAssertEqual(fixture.state.commands, ["move 1"])
    }

    private var paletteCommands: [(Selector, UInt16, String)] {
        [(#selector(NSResponder.moveUp(_:)), 126, "\u{F700}"),
         (#selector(NSResponder.moveDown(_:)), 125, "\u{F701}"),
         (#selector(NSResponder.insertNewline(_:)), 36, "\r"),
         (#selector(NSResponder.cancelOperation(_:)), 53, "\u{1b}")]
    }

    private func event(_ code: UInt16, _ characters: String,
                       _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func drainMainQueue() {
        // Hosted CI can need longer than 30 ms to deliver queued focus work.
        RunLoop.main.run(until: Date().addingTimeInterval(CITimingBudget.scaled(0.03, onCI: 10)))
    }

    @MainActor
    private final class State {
        var text: String
        var focusRequested: Bool
        var commands: [String] = []
        init(text: String, focusRequested: Bool) {
            self.text = text
            self.focusRequested = focusRequested
        }
    }

    /// Offscreen windows exercise AppKit field editors without raising an app
    /// or taking keyboard focus from the person running the suite.
    @MainActor
    private final class TestWindow: NSWindow {
        var simulatesKeyWindow = false
        override var isKeyWindow: Bool { simulatesKeyWindow }
    }

    @MainActor
    private final class Fixture {
        let state: State
        let coordinator: NativeSearchField.Coordinator
        let field: NativeSearchField.SearchField
        let window: TestWindow

        init(text: String, focusRequested: Bool = false) {
            _ = NSApplication.shared
            let state = State(text: text, focusRequested: focusRequested)
            self.state = state
            let view = NativeSearchField(
                text: Binding(get: { state.text }, set: { state.text = $0 }),
                placeholder: "Find media", accessibilityLabel: "Search media",
                accessibilityIdentifier: "test.search",
                focusRequested: Binding(get: { state.focusRequested }, set: { state.focusRequested = $0 }),
                onMove: { state.commands.append("move \($0)") },
                onSubmit: { state.commands.append("submit") },
                onCancel: { state.commands.append("cancel") }
            )
            coordinator = view.makeCoordinator()
            field = coordinator.makeField()
            window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                                styleMask: [.titled], backing: .buffered, defer: false)
            field.frame = NSRect(x: 12, y: 24, width: 360, height: 28)
            window.contentView?.addSubview(field)
        }

        func beginEditing() throws -> NSTextView {
            XCTAssertTrue(window.makeFirstResponder(field))
            return try XCTUnwrap(field.currentEditor() as? NSTextView)
        }

        func dismantle() {
            coordinator.dismantle(field)
            field.removeFromSuperview()
            window.contentView = nil
        }
    }
}
