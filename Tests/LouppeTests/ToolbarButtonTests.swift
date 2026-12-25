#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Steps draw no toolbar button again. After each change, the toolbar must
/// still match the one a new window draws from scratch.
@MainActor
final class ToolbarButtonTests: XCTestCase {
    private var drawn: [String] = []

    override func setUp() async throws {
        ToolbarButtonLook.didDraw = { [unowned self] in drawn.append($0.title) }
    }

    override func tearDown() async throws { ToolbarButtonLook.didDraw = nil }

    func testStepsDrawNoButtonAgain() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try gallery(fixture), window = Window(store, fixture.defaults)
        defer { window.close() }
        try await window.settle()
        XCTAssertEqual(Set(drawn).count, 8, "The count follows every button: \(drawn)")

        drawn = []
        var sessions = 0
        SessionView.didEvaluateBody = { sessions += 1 }
        defer { SessionView.didEvaluateBody = nil }
        for _ in 0..<5 {
            store.goNext()
            try await window.settle()
        }
        XCTAssertEqual(store.currentIndex, 5)
        XCTAssertGreaterThanOrEqual(sessions, 5)
        XCTAssertEqual(drawn, [])
    }

    func testEachChangeReachesItsButtonAndTheOverflowMenu() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try gallery(fixture), window = Window(store, fixture.defaults)
        defer { window.close() }
        try await window.settle()
        var before = window.items()

        /// `titles` are the buttons as VoiceOver reads them after the change.
        func assert(_ name: String, draws titles: Set<String>, line: UInt = #line, _ change: () throws -> Void) async throws {
            drawn = []
            try change()
            try await window.settle()
            XCTAssertEqual(Set(drawn), titles, name, line: line)
            let after = window.items()
            XCTAssertNotEqual(after, before, "\(name) shows in the toolbar", line: line)
            let fresh = Window(store, fixture.defaults)
            defer { fresh.close() }
            try await fresh.settle()
            XCTAssertEqual(after, fresh.items(), "\(name) as a new window draws it", line: line)
            before = after
        }
        let folder = "Current folder: none", hint = ReviewShortcutPreferences.preferenceKey

        try await assert("filter on", draws: ["Filter Media"]) { store.filter.searchText = "PHOTO_00" }
        try await assert("filter off", draws: ["Filter Media"]) { store.filter = PhotoFilter() }
        try await assert("the usual sort", draws: ["Sort Media"]) { store.resetSort() }
        try await assert("another sort", draws: ["Sort Media"]) { store.sort = PhotoSort(key: .name, ascending: true) }
        try await assert("a decision", draws: ["Undo", "Clear All Decisions"]) { store.rate(.yes) }
        try await assert("one folder", draws: ["Clear All Decisions"]) {
            store.archiveScopeIndices = Array(store.items.indices)
            store.archiveScopeReviewCounts = (1, 0, 0)
            store.objectWillChange.send()
        }
        try await assert("Info closed", draws: ["Show Info"]) { store.showMetadataPanel = false }
        try await assert("Browser closed", draws: ["Show Browser"]) { store.showBrowser = false }
        try await assert("Browser open", draws: ["Hide Browser"]) { store.showBrowser = true }
        try await assert("shortcuts", draws: ["Show Info"]) {
            var shortcuts = ReviewShortcutPreferences()
            let old = try XCTUnwrap(shortcuts.assignments(for: .info).first)
            XCTAssertTrue(shortcuts.remove(old.id, for: .info))
            fixture.defaults.set(shortcuts.encoded, forKey: hint)
        }
        try await assert("a job locks the window", draws: [
            folder, "Filter Media", "Sort Media", "Undo", "Clear All Decisions", "Show Info", "Export", "Hide Browser",
        ]) { store.presentCleanUpProgressForTesting(.init(action: .movingToTrash, done: 1, total: 3)) }
        try await assert("the job ends", draws: [
            folder, "Filter Media", "Sort Media", "Undo", "Clear All Decisions", "Show Info", "Export", "Hide Browser",
        ]) { store.presentCleanUpProgressForTesting(nil) }
        try await assert("undone", draws: ["Undo", "Clear All Decisions"]) {
            store.archiveScopeIndices = nil
            store.undo()
        }
        try await assert("opening", draws: ["Current folder: \(fixture.root.path)", "Filter Media", "Sort Media", "Export"]) {
            store.presentOpeningSessionForTesting(
                OpeningSessionState(snapshot: .init(items: store.items), viewMode: .gallery, sourceAccess: nil), folder: fixture.root)
        }
        try await assert("ready", draws: ["Current folder: \(fixture.root.path)", "Filter Media", "Sort Media", "Export"]) {
            store.finishOpeningSessionForTesting()
        }

        // The accent is no part of a look: whatever draws with it follows it, here the filter's icon and Export.
        store.filter.searchText = "PHOTO_00"
        try await window.settle()
        before = window.items()
        let accent = LouppeAccentStore.shared.palette
        defer { LouppeAccentStore.shared.show(accent) }
        try await assert("accent", draws: ["Export"]) {
            LouppeAccentStore.shared.show(AccentPalette(choice: AccentRGB(0x1F8A8A)))
        }
    }

    /// Two changes in one turn that end where they began redraw nothing, so
    /// nothing may be left half changed.
    func testAChangeUndoneAtOnceLeavesTheToolbarAsItWas() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try gallery(fixture), window = Window(store, fixture.defaults)
        defer { window.close() }
        store.rate(.yes)
        try await window.settle()
        let before = window.items()
        let changes: [(String, () -> Void, () -> Void)] = [
            ("filter", { store.filter.searchText = "PHOTO_00" }, { store.filter = PhotoFilter() }),
            ("decision", { store.undo() }, { store.rate(.yes) }),
            ("job", { store.presentCleanUpProgressForTesting(.init(action: .movingToTrash, done: 1, total: 3)) },
             { store.presentCleanUpProgressForTesting(nil) }),
        ]
        for (name, change, back) in changes {
            change()
            back()
            try await window.settle()
            XCTAssertEqual(window.items(), before, name)
        }
        // The buttons' own clicks, first undone in the same turn.
        for title in ["Hide Info", "Hide Browser"] {
            try window.press(title)
            if title == "Hide Info" { store.showMetadataPanel = true } else { store.showBrowser = true }
            try await window.settle(at: before)
            XCTAssertEqual(window.items(), before, title)
            try window.press(title)
            // The Info panel closes again if it is opened while it still closes.
            for _ in 0..<4 { try await window.settle() }
            XCTAssertNotEqual(window.items(), before, "\(title) works after that")
            try window.press(title.replacingOccurrences(of: "Hide", with: "Show"))
            try await window.settle(at: before)
            XCTAssertEqual(window.items(), before, "\(title) and back")
        }
    }

    /// The items a narrow window moves into its overflow menu follow too.
    func testTheOverflowMenuFollowsInANarrowWindow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try gallery(fixture), window = Window(store, fixture.defaults, width: 480)
        defer { window.close() }
        try await window.settle()
        let toolbar = try XCTUnwrap(window.window.toolbar)
        XCTAssertLessThan(try XCTUnwrap(toolbar.visibleItems).count, toolbar.items.count)
        func undo() throws -> Item { try XCTUnwrap(window.items().first { $0.toolTip.hasPrefix("Undo") }, "\(window.items())") }
        XCTAssertFalse(try undo().isMenuEnabled)
        store.rate(.yes)
        try await window.settle()
        XCTAssertTrue(try undo().isMenuEnabled)
        store.undo()
        try await window.settle()
        XCTAssertFalse(try undo().isMenuEnabled)
        store.showMetadataPanel = false
        try await window.settle()
        XCTAssertTrue(window.items().contains { $0.elements.contains { $0.hasPrefix("Show Info") } }, "\(window.items())")
        store.showBrowser = false
        try await window.settle()
        XCTAssertTrue(window.items().contains { $0.menuTitle == "Show Browser" }, "\(window.items())")
    }

    // MARK: -

    private func gallery(_ fixture: SelectionInteractionFixture) throws -> SessionStore {
        let store = try fixture.readyStore(count: 12)
        store.viewMode = .gallery
        store.setIndex(0)
        return store
    }

    /// Everything a toolbar item shows, in the bar and in the overflow menu.
    struct Item: Equatable, CustomStringConvertible {
        let label: String, toolTip: String, menuTitle: String, isMenuEnabled: Bool, hasMenuImage: Bool
        let elements: [String]
        let image: Data?
        var description: String {
            "\n\(label)|\(toolTip)|\(menuTitle) \(isMenuEnabled) \(hasMenuImage)|\(elements)|image \(image?.count ?? 0) \(image?.hashValue ?? 0)"
        }
    }

    @MainActor
    private struct Window {
        let window: NSWindow

        init(_ store: SessionStore, _ defaults: UserDefaults, width: CGFloat = 1_200) {
            _ = NSApplication.shared
            let controller = NSHostingController(rootView: SessionView(store: store).localizedInterface()
                .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
            controller.sceneBridgingOptions = [.toolbars, .title]
            controller.sizingOptions = []
            window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 640),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(CGSize(width: width, height: 640))
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        }

        func close() { window.close() }

        func settle() async throws {
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(100))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
            }
        }

        /// Also waits for the Browser button's animation.
        func settle(at items: [Item]) async throws {
            for _ in 0..<7 {
                try await settle()
                if self.items() == items { return }
            }
        }

        func items() -> [Item] {
            (window.toolbar?.items ?? []).map { item in
                let elements = item.view.map(SelectionInteractionFixture.elements) ?? []
                func text(_ object: NSObject, _ name: String) -> String {
                    guard object.responds(to: NSSelectorFromString(name)) else { return "" }
                    switch object.value(forKey: name) {
                    case let text as String: return text
                    case let number as NSNumber: return number.stringValue
                    default: return ""
                    }
                }
                var image: Data?
                if let view = item.view, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    image = bitmap.tiffRepresentation
                }
                return Item(label: item.label, toolTip: item.toolTip ?? "", menuTitle: item.menuFormRepresentation?.title ?? "",
                            isMenuEnabled: item.menuFormRepresentation?.isEnabled ?? false,
                            hasMenuImage: item.menuFormRepresentation?.image != nil,
                            elements: elements.map { object in
                                ["accessibilityLabel", "accessibilityValue", "accessibilityHelp"].map { text(object, $0) }
                                    .joined(separator: "/") + " \(object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) && object.value(forKey: "isAccessibilityEnabled") as? Bool == true)"
                            }.filter { !$0.hasPrefix("//") },
                            image: image)
            }
        }

        func press(_ title: String) throws {
            for item in window.toolbar?.items ?? [] {
                guard let view = item.view,
                      let button = SelectionInteractionFixture.elements(view).first(where: { SelectionInteractionFixture.label($0) == title })
                else { continue }
                XCTAssertEqual((button as? NSAccessibilityProtocol)?.accessibilityPerformPress() ?? (button.perform(NSSelectorFromString("accessibilityPerformPress")) != nil), true, title)
                return
            }
            XCTFail("No \(title) in the toolbar")
        }
    }
}
#endif
