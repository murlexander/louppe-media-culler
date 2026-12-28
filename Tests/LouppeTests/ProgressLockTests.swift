import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
#if !APP_STORE
import Sparkle
#endif
@testable import Louppe

/// A running job's progress flow locks its window. These tests drive real
/// AppKit key and mouse events into an offscreen RootView window. Most lock
/// with the flow alone (no file operation), so they prove the lock itself,
/// not the older file-operation gates. Each checks that input returns once
/// the flow ends.
@MainActor
final class ProgressLockTests: XCTestCase {
    private let waitMessage = L10n.text("Wait for Louppe to finish its current operation, then try again.")

    // MARK: Flow identity

    /// The Info pencil runs without a panel or a lock.
    func testPencilFlowsDoNotLock() throws {
        let store = SessionStore()
        store.beginProgressFlow(.cleanUp, origin: .pencil)
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        XCTAssertNil(store.progressPanelState)
        store.endProgressFlow()
    }

    // MARK: Keys

    func testLockSwallowsReviewKeysAndFormerlySafeShortcutsThenReturnsThem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try lockableStore(fixture)
        let window = try await mountRoot(store)
        defer { unmount(window) }

        // F (Yes), Q (Browser), T (Folders), W (Info), X (clipping),
        // P (focus peaking), G (Grid), then Tab+Space and Escape.
        let letters: [(code: UInt16, characters: String)] =
            [(3, "f"), (12, "q"), (17, "t"), (13, "w"), (7, "x"), (35, "p"), (5, "g")]
        let tabSpace: [(code: UInt16, characters: String)] = [(48, "\t"), (49, " "), (48, "\t"), (49, " ")]
        store.toggleSelection(of: 1)
        XCTAssertFalse(store.selectedIndices.isEmpty)

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        XCTAssertFalse(store.isFileOperationRunning)
        try await settle(window)
        let locked = snapshot(store)
        for key in letters + tabSpace + [(53, "\u{1B}")] {
            sendKey(key.code, key.characters, in: window)
        }
        try await settle(window)
        XCTAssertEqual(snapshot(store), locked, "No key reached the locked window")

        store.endProgressFlow()
        try await settle(window)
        // Escape works again: it drops the selection.
        sendKey(53, "\u{1B}", in: window)
        XCTAssertTrue(store.selectedIndices.isEmpty, "Escape returns after the job")
        for key in letters {
            let before = snapshot(store)
            sendKey(key.code, key.characters, in: window)
            try await settle(window)
            XCTAssertNotEqual(snapshot(store), before, "\(key.characters) returns after the job")
        }
    }

    // MARK: Clicks

    func testLockBlocksClicksOnTheGridAndTheInspectorThenReturnsThem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 6)
        store.announce = { _ in }
        store.showMetadataPanel = true
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let frameView = try XCTUnwrap(window.contentView?.superview)
        let views = SelectionInteractionFixture.descendants(frameView)
        // A grid tile's AppKit click surface, away from the current tile.
        let surface = try XCTUnwrap(views.compactMap { $0 as? GridImmediateClickSurface.ClickView }
            .filter { $0.bounds.height > 100 }.last)
        let tilePoint = surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        // The .inspector column's own hosting view; its first row ends with
        // the 36-point decision button inside the panel's 12-point padding.
        let inspector = try XCTUnwrap(views.first { String(describing: type(of: $0)).contains("InspectorStyleContext") })
        let column = inspector.convert(inspector.bounds, to: nil)
        XCTAssertGreaterThan(column.width, 200, "Info shows in the inspector column")
        let decisionPoint = CGPoint(x: column.maxX - 12 - 18, y: column.maxY - 12 - 18)
        XCTAssertEqual(store.currentIndex, 0)

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        let rating = store.items[0].rating
        try SelectionInteractionFixture.click(decisionPoint, window: window)
        try SelectionInteractionFixture.click(tilePoint, window: window)
        try await settle(window)
        XCTAssertEqual(store.items[0].rating, rating, "Inspector click reached nothing")
        XCTAssertEqual(store.currentIndex, 0, "Grid click reached nothing")

        // The same two clicks act once the job ends, so they did aim at
        // live controls.
        store.endProgressFlow()
        try await settle(window)
        try SelectionInteractionFixture.click(decisionPoint, window: window)
        try await settle(window)
        XCTAssertNotEqual(store.items[0].rating, rating, "Inspector returns after the job")
        try SelectionInteractionFixture.click(tilePoint, window: window)
        try await settle(window)
        XCTAssertNotEqual(store.currentIndex, 0, "Grid returns after the job")
    }

    /// Grid cells made while the window is locked (a job that changes the
    /// items rebuilds them) take clicks again once it ends.
    func testGridCellsMadeUnderTheLockReturnWithIt() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 6)
        store.announce = { _ in }
        store.beginProgressFlow(.cleanUp, origin: .sheet)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        func tilePoint() throws -> CGPoint {
            let views = SelectionInteractionFixture.descendants(try XCTUnwrap(window.contentView))
            let surface = try XCTUnwrap(views.compactMap { $0 as? GridImmediateClickSurface.ClickView }
                .filter { $0.bounds.height > 100 }.dropFirst().first)
            return surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        }
        try SelectionInteractionFixture.click(try tilePoint(), window: window)
        try await settle(window)
        XCTAssertEqual(store.currentIndex, 0)

        store.endProgressFlow()
        try await settle(window)
        try SelectionInteractionFixture.click(try tilePoint(), window: window)
        try await settle(window)
        XCTAssertNotEqual(store.currentIndex, 0, "Cells made under the lock take clicks after it")
    }

    func testLockDisablesToolbarFilterAndSortThenReturnsThem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let toolbar = try XCTUnwrap(window.toolbar)
        let labels = [L10n.text("Filter Media"), L10n.text("Sort Media")]
        func control(_ label: String) throws -> NSObject {
            let views = toolbar.items.compactMap(\.view)
            return try XCTUnwrap(views.lazy.flatMap(SelectionInteractionFixture.elements)
                .first { SelectionInteractionFixture.label($0) == label }, "Missing toolbar control \(label)")
        }
        func isEnabled(_ label: String) throws -> Bool? {
            try control(label).value(forKey: "isAccessibilityEnabled") as? Bool
        }
        for label in labels { XCTAssertEqual(try isEnabled(label), true) }

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        for label in labels {
            XCTAssertEqual(try isEnabled(label), false, label)
            let frame = window.convertFromScreen(try XCTUnwrap(
                try control(label).value(forKey: "accessibilityFrame") as? NSValue).rectValue)
            try SelectionInteractionFixture.click(CGPoint(x: frame.midX, y: frame.midY), window: window)
        }
        try await settle(window)
        XCTAssertFalse(store.isFilterPresented)
        XCTAssertFalse(store.isSortPresented)

        store.endProgressFlow()
        try await settle(window)
        for label in labels { XCTAssertEqual(try isEnabled(label), true, label) }
    }

    // MARK: Commands, folder opening and the window

    func testLockGatesMenusPaletteFolderOpeningAndDropsThenReturnsThem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let folder = fixture.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opening = FolderOpening()
        opening.store = store
        let source = store.sourceFolder

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        // Every session menu command reads this gate (`actionableStore`), as
        // do Open Folder (⌘O) and Open Apple Photos.
        XCTAssertTrue(store.isSessionCommandPresentationActive)
        sendKey(40, "k", modifiers: .command, in: window)
        store.presentActionPalette()
        try await settle(window)
        XCTAssertFalse(store.isActionPalettePresented, "⌘K and the palette stay shut")
        XCTAssertEqual(opening.open([folder]), waitMessage, "⌘O's folder is refused")
        // A Finder drop is refused with the reason before its provider
        // loads, so it never opens its folder once the lock ends.
        var loads = 0
        let provider = NSItemProvider()
        provider.registerItem(forTypeIdentifier: UTType.fileURL.identifier) { completion, _, _ in
            loads += 1
            completion?(folder as NSURL, nil)
        }
        XCTAssertTrue(opening.openDroppedFolder([provider]))
        XCTAssertEqual(opening.error, waitMessage)

        store.endProgressFlow()
        try await settle(window)
        XCTAssertEqual(loads, 0, "Refused before the provider loads")
        XCTAssertEqual(store.sourceFolder, source)
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        sendKey(40, "k", modifiers: .command, in: window)
        XCTAssertTrue(store.isActionPalettePresented, "⌘K returns after the job")
        store.dismissActionPalette()
        try await settle(window)
    }

    // MARK: The panel host

    // MARK: Review fixes: native monitors, result panels, drops, Settings

    /// The zoom pill's double-click and Grid's rubber band run from local
    /// mouse monitors, so these events go through `NSApp.sendEvent`.
    func testLockStopsTheZoomDoubleClickAndTheRubberBandThenReturnsThem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.announce = { _ in }
        store.viewMode = .gallery
        store.zoomMode = .actual
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let pill = try XCTUnwrap(SelectionInteractionFixture.descendants(try XCTUnwrap(window.contentView))
            .first { String(reflecting: type(of: $0)).contains("ZoomFitDoubleClickSurface") })
        let pillPoint = pill.convert(CGPoint(x: pill.bounds.midX, y: pill.bounds.midY), to: nil)

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendClick(at: pillPoint, clickCount: 2, in: window)
        try await settle(window)
        XCTAssertEqual(store.zoomMode, .actual, "The double-click reached nothing")
        store.endProgressFlow()
        try await settle(window)
        sendClick(at: pillPoint, clickCount: 2, in: window)
        try await settle(window)
        XCTAssertEqual(store.zoomMode, .fit, "The double-click returns after the job")

        // Grid: a rubber band from the gap between two tiles.
        store.viewMode = .grid
        try await settle(window)
        let tiles = SelectionInteractionFixture.descendants(try XCTUnwrap(window.contentView))
            .compactMap { $0 as? GridImmediateClickSurface.ClickView }
            .filter { $0.bounds.height > 100 }
            .map { $0.convert($0.bounds, to: nil) }
            .sorted { ($0.maxY, -$0.minX) > ($1.maxY, -$1.minX) }
        let first = try XCTUnwrap(tiles.first), second = try XCTUnwrap(tiles.dropFirst().first)
        let start = CGPoint(x: (first.maxX + second.minX) / 2, y: first.maxY - 4)
        let middle = CGPoint(x: second.midX, y: second.midY)
        let end = CGPoint(x: second.maxX - 4, y: second.minY + 4)
        store.clearSelection()

        // A drag that starts under the lock selects nothing.
        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendMouse(.leftMouseDown, at: start, in: window)
        sendMouse(.leftMouseDragged, at: middle, in: window)
        sendMouse(.leftMouseUp, at: middle, in: window)
        try await settle(window)
        XCTAssertTrue(store.selectedIndices.isEmpty, "No rubber band under the lock")
        store.endProgressFlow()
        try await settle(window)

        // A drag in progress when a job starts stops where it was.
        sendMouse(.leftMouseDown, at: start, in: window)
        sendMouse(.leftMouseDragged, at: middle, in: window)
        let selected = store.selectedIndices
        XCTAssertFalse(selected.isEmpty, "The rubber band works after the job")
        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendMouse(.leftMouseDragged, at: end, in: window)
        sendMouse(.leftMouseUp, at: end, in: window)
        XCTAssertEqual(store.selectedIndices, selected, "The lock ends the drag")
        store.endProgressFlow()
    }

    func testAResultPanelAlreadyShowingIsLockedWithTheWindow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.presentSourceFileOperationNoticeForTesting(kind: .rename,
            outcome: .init(movedFiles: 3, failedItems: 0, message: nil, wasUndo: false))
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let host = try XCTUnwrap(window.contentView)
        try await settle(window)
        XCTAssertNotNil(store.statusNotice)
        let close = L10n.text("Close")

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        try SelectionInteractionFixture.clickControl(close, in: host, window: window)
        try await settle(window)
        XCTAssertNotNil(store.statusNotice, "The panel's Close is locked")
        store.endProgressFlow()
        try await settle(window)
        try SelectionInteractionFixture.clickControl(close, in: host, window: window)
        try await settle(window)
        XCTAssertNil(store.statusNotice, "Close returns after the job")
    }

    func testSessionSettingsAndUpdatesWaitForTheJob() async throws {
        let store = SessionStore()
        #if APP_STORE
        let settings = LouppeSettingsView(store: store)
        #else
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        let settings = LouppeSettingsView(store: store, updates: CheckForUpdatesViewModel(updater: controller.updater))
        #endif
        let host = NSHostingView(rootView: settings.environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 620, height: 600))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        // The quality-cue thresholds and the burst interval: the text fields
        // on General. (The toggles draw in SwiftUI and share their sections'
        // `.disabled`.)
        func fields() -> [NSTextField] {
            SelectionInteractionFixture.descendants(host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        }
        XCTAssertGreaterThanOrEqual(fields().count, 5)
        XCTAssertTrue(fields().allSatisfy(\.isEnabled))
        // Settings already open when a job starts.
        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(fields().allSatisfy { !$0.isEnabled }, "Session settings wait for the job")
        store.endProgressFlow()
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(fields().allSatisfy(\.isEnabled))
    }

    // MARK: Accessibility and the mount deadline

    // MARK: Real input: ⌘W, text editing, scrolling

    /// The close button is disabled while locked. ⌘W is File > Close,
    /// which sends `performClose:` to the key window.
    /// Offscreen, AppKit has no key window to route the menu's key
    /// equivalent to, so the test sends that action to the window itself.
    func testLockDisablesTheCloseButtonAndCloseWindow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let close = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let button = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertTrue(button.isEnabled)

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        XCTAssertFalse(button.isEnabled, "The close button is disabled")
        XCTAssertTrue(NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: window, from: close))
        try await settle(window)
        XCTAssertTrue(window.isVisible, "Close Window is refused while locked")
        store.endProgressFlow()
        try await settle(window)
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: window, from: close))
        try await settle(window)
        XCTAssertFalse(window.isVisible, "Close Window works after the job")
    }

    // MARK: Helpers

    /// Gallery with a folder tree, so every formerly safe shortcut applies.
    private func lockableStore(_ fixture: SelectionInteractionFixture) throws -> SessionStore {
        let store = try fixture.readyStore(count: 4)
        store.announce = { _ in }
        store.viewMode = .gallery
        store.archiveFolderIndex = ArchiveFolderIndex(root: fixture.root,
            directories: [.init(id: "Child", parentID: "", name: "Child")], items: store.items)
        store.rebuildDerivedDataForTesting()
        return store
    }

    private func snapshot(_ store: SessionStore) -> [String] {
        ["\(store.items.map(\.rating))", "\(store.currentIndex)", "\(store.selectedIndices.sorted())",
         "\(store.viewMode)", "\(store.showBrowser)", "\(store.archiveLeadingPane)",
         "\(store.showMetadataPanel)", "\(store.showClippingWarnings)", "\(store.showFocusPeaking)",
         "\(store.isFilterPresented)", "\(store.isSortPresented)", "\(store.isActionPalettePresented)"]
    }

    private func mountRoot(_ store: SessionStore, size: CGSize = CGSize(width: 1100, height: 720)) async throws -> NSWindow {
        try await OffscreenRoot.mount(store, size: size)
    }

    private func unmount(_ window: NSWindow) { OffscreenRoot.unmount(window) }

    private func settle(_ window: NSWindow) async throws { try await OffscreenRoot.settle(window) }

    private func sendMouse(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1, in window: NSWindow) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1)!
        NSApp.sendEvent(event)
    }

    /// Down then up through the app, as a real click (or double-click) arrives.
    private func sendClick(at point: CGPoint, clickCount: Int, in window: NSWindow) {
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                    timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                    clickCount: clickCount, pressure: 0)!
        NSApp.postEvent(up, atStart: true)
        sendMouse(.leftMouseDown, at: point, clickCount: clickCount, in: window)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(queued)
        }
    }

    private func sendKey(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [],
                         in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters,
                                     isARepeat: false, keyCode: code)!
        NSApp.sendEvent(event)
    }
}

/// RootView in a real window with its toolbar, key and offscreen.
@MainActor
enum OffscreenRoot {
    static func mount(_ store: SessionStore, size: CGSize = CGSize(width: 1100, height: 720)) async throws -> PinnedOffscreenWindow {
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: RootView(store: store)
            .environment(\.accessibilityEnabled, true))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let origin = CGPoint(x: -20_000, y: -20_000)
        let window = PinnedOffscreenWindow(contentRect: CGRect(origin: origin, size: size),
                                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(size)
        window.setFrameOrigin(origin)
        window.orderBack(nil)
        window.makeKey()
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: window)
        try await Task.sleep(for: .milliseconds(300))
        try await settle(window)
        return window
    }

    static func unmount(_ window: NSWindow) {
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: nil)
        window.contentViewController = nil
        window.close()
    }

    static func settle(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        window.contentView?.layoutSubtreeIfNeeded()
    }
}

/// A key-capable test window that AppKit never rescues onto a display, even
/// when RootView sizes a ready session's window to the screen. SwiftUI
/// sheets go through `beginSheet`, so they stay invisible too.
final class PinnedOffscreenWindow: NSWindow {
    private func offscreen(_ frame: NSRect) -> NSRect {
        var frame = frame
        frame.origin.x = min(-20_000, (NSScreen.screens.map(\.frame.minX).min() ?? 0) - frame.width - 1_000)
        frame.origin.y = min(-20_000, (NSScreen.screens.map(\.frame.minY).min() ?? 0) - frame.height - 1_000)
        return frame
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(offscreen(frameRect), display: flag) }
    override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(offscreen(frame).origin) }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { offscreen(frameRect) }
    /// For each sheet begun, whether the window had no sheet then.
    private(set) var sheetBeganOnFreeWindow: [Bool] = []

    /// AppKit places an offscreen window's sheet on the main display; keep it invisible.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetBeganOnFreeWindow.append(attachedSheet == nil)
        sheetWindow.alphaValue = 0
        sheetWindow.ignoresMouseEvents = true
        super.beginSheet(sheetWindow, completionHandler: handler)
    }
}
