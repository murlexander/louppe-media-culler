import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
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

    func testFlowGenerationsGuardStaleEndsAndPencilFlowsDoNotLock() throws {
        let store = SessionStore()
        let first = store.beginProgressFlow(.cleanUp, origin: .sheet)
        let second = store.beginProgressFlow(.cleanUp, origin: .undo)
        XCTAssertGreaterThan(second.generation, first.generation)
        store.endProgressFlow(first)
        XCTAssertEqual(store.progressFlow, second, "A stale job can't end a newer one")
        XCTAssertTrue(store.isProgressFlowLocking)
        store.endProgressFlow(second)
        XCTAssertNil(store.progressFlow)
        XCTAssertFalse(store.isProgressFlowLocking)

        // The Info pencil runs without a panel or a lock.
        let pencil = store.beginProgressFlow(.cleanUp, origin: .pencil)
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        XCTAssertNil(store.progressPanelState)
        store.endProgressFlow(pencil)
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

        store.endProgressFlow(kind: .cleanUp)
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
        store.endProgressFlow(kind: .cleanUp)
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

        store.endProgressFlow(kind: .cleanUp)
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

        store.endProgressFlow(kind: .cleanUp)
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
        let provider = NSItemProvider(item: folder as NSURL, typeIdentifier: UTType.fileURL.identifier)
        XCTAssertTrue(opening.openDroppedFolder([provider]))
        for _ in 0..<200 where opening.error != waitMessage { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(opening.error, waitMessage, "A Finder drop is refused with the reason")
        XCTAssertEqual(store.sourceFolder, source)

        store.endProgressFlow(kind: .cleanUp)
        try await settle(window)
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        sendKey(40, "k", modifiers: .command, in: window)
        XCTAssertTrue(store.isActionPalettePresented, "⌘K returns after the job")
        store.dismissActionPalette()
        try await settle(window)
    }

    func testLockDisablesTheCloseButtonAndCloseWindow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertTrue(close.isEnabled)

        store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        XCTAssertFalse(close.isEnabled)
        // ⌘W (File > Close) sends performClose:, which a disabled close
        // button refuses.
        window.performClose(nil)
        XCTAssertTrue(window.isVisible, "Close Window is refused while locked")

        store.endProgressFlow(kind: .cleanUp)
        try await settle(window)
        XCTAssertTrue(close.isEnabled)
    }

    // MARK: The panel host

    func testPanelWaitsForTheDelayAndAFreeWindowThenLatchesAndAnnouncesOnce() async throws {
        let store = SessionStore()
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        store.progressPanelMountDelay = .milliseconds(200)
        let sheet = WindowSheetState()
        sheet.setSheetFreeForTesting(true)
        let size = CGSize(width: 600, height: 400)
        let host = NSHostingView(rootView: ProgressPanelLayer(store: store, sheetState: sheet)
            .frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        let moving = CleanUpProgress(action: .movingToTrash, done: 0, total: 8)
        let restoring = CleanUpProgress(action: .restoring, done: 0, total: 2)
        func shows(_ title: String) -> Bool {
            host.layoutSubtreeIfNeeded()
            return SelectionInteractionFixture.elements(host).contains {
                SelectionInteractionFixture.label($0) == title
                    || ($0.responds(to: NSSelectorFromString("accessibilityValue"))
                        && $0.value(forKey: "accessibilityValue") as? String == title)
            }
        }
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        }

        // A job that ends before the delay never shows, takes focus or speaks.
        store.presentCleanUpProgressForTesting(moving)
        try await Task.sleep(for: .milliseconds(60))
        store.presentCleanUpProgressForTesting(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(shows(moving.title))
        XCTAssertEqual(spoken, [])

        // A sheet still on the window holds the panel back past the delay.
        sheet.setSheetFreeForTesting(false)
        store.presentCleanUpProgressForTesting(moving)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(shows(moving.title))
        XCTAssertEqual(spoken, [])
        sheet.setSheetFreeForTesting(true)
        try await waitFor { shows(moving.title) }
        XCTAssertTrue(shows(moving.title))
        XCTAssertEqual(spoken, [moving.title])

        // Count ticks aren't announced, and a sheet that opens later (such
        // as "Stop copying?") leaves the latched panel in place.
        store.presentCleanUpProgressForTesting(CleanUpProgress(action: .movingToTrash, done: 5, total: 8))
        sheet.setSheetFreeForTesting(false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(shows(moving.title))
        XCTAssertEqual(spoken, [moving.title])
        store.presentCleanUpProgressForTesting(nil)
        try await waitFor { !shows(moving.title) }
        XCTAssertFalse(shows(moving.title))
        sheet.setSheetFreeForTesting(true)

        // Its undo is a new job: it shows and speaks once more.
        store.presentCleanUpProgressForTesting(restoring)
        try await waitFor { shows(restoring.title) }
        XCTAssertTrue(shows(restoring.title))
        XCTAssertEqual(spoken, [moving.title, restoring.title])
        store.presentCleanUpProgressForTesting(nil)
    }

    func testCleanUpLocksTheWindowUnderItsPanel() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.progressPanelMountDelay = .zero
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let host = try XCTUnwrap(window.contentView)
        let progress = CleanUpProgress(action: .movingToTrash, done: 3, total: 8)
        store.presentCleanUpProgressForTesting(progress)
        try await settle(window)
        XCTAssertTrue(store.isProgressFlowLocking)
        XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
            SelectionInteractionFixture.label($0) == progress.title
        })
        XCTAssertFalse(try XCTUnwrap(window.standardWindowButton(.closeButton)).isEnabled)
        store.presentCleanUpProgressForTesting(nil)
        try await settle(window)
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertTrue(try XCTUnwrap(window.standardWindowButton(.closeButton)).isEnabled)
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

    /// RootView in a real window with its toolbar, key and offscreen.
    private func mountRoot(_ store: SessionStore, size: CGSize = CGSize(width: 1100, height: 720)) async throws -> NSWindow {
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

    private func unmount(_ window: NSWindow) {
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: nil)
        window.contentViewController = nil
        window.close()
    }

    private func settle(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        window.contentView?.layoutSubtreeIfNeeded()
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
    /// AppKit places an offscreen window's sheet on the main display; keep it invisible.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        sheetWindow.alphaValue = 0
        sheetWindow.ignoresMouseEvents = true
        super.beginSheet(sheetWindow, completionHandler: handler)
    }
}
