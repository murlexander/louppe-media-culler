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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        XCTAssertFalse(store.isFileOperationRunning)
        try await settle(window)
        let locked = snapshot(store)
        for key in letters + tabSpace + [(53, "\u{1B}")] {
            sendKey(key.code, key.characters, in: window)
        }
        try await settle(window)
        XCTAssertEqual(snapshot(store), locked, "No key reached the locked window")

        store.endProgressFlow(flow)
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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        let rating = store.items[0].rating
        try SelectionInteractionFixture.click(decisionPoint, window: window)
        try SelectionInteractionFixture.click(tilePoint, window: window)
        try await settle(window)
        XCTAssertEqual(store.items[0].rating, rating, "Inspector click reached nothing")
        XCTAssertEqual(store.currentIndex, 0, "Grid click reached nothing")

        // The same two clicks act once the job ends, so they did aim at
        // live controls.
        store.endProgressFlow(flow)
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
        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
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

        store.endProgressFlow(flow)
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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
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

        store.endProgressFlow(flow)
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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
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

        store.endProgressFlow(flow)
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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        XCTAssertFalse(close.isEnabled)
        // ⌘W (File > Close) sends performClose:, which a disabled close
        // button refuses.
        window.performClose(nil)
        XCTAssertTrue(window.isVisible, "Close Window is refused while locked")

        store.endProgressFlow(flow)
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
        let host = NSHostingView(rootView: ProgressPanelLayer(store: store, sheetState: sheet, isShowing: .constant(false))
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

    /// Each step is heard once per job, even when an album update returns to
    /// it for the next batch; count ticks are never heard.
    func testPhotosPanelsAnnounceEachStepOncePerJob() async throws {
        let store = SessionStore()
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        store.progressPanelMountDelay = .milliseconds(10)
        let sheet = WindowSheetState()
        sheet.setSheetFreeForTesting(true)
        let size = CGSize(width: 600, height: 400)
        let host = NSHostingView(rootView: ProgressPanelLayer(store: store, sheetState: sheet, isShowing: .constant(false))
            .frame(width: size.width, height: size.height))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        func step() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
        }
        let checking = PhotosOrganizationPresentation.progressMessage(.preparing)
        let updating = PhotosOrganizationPresentation.progressMessage(.committing)
        let verifying = PhotosOrganizationPresentation.progressMessage(.verifying)
        let model = store.photosOrganizationModel

        let album = store.beginProgressFlow(.addToAlbum, origin: .sheet)
        for (message, completed) in [(checking, 0), (updating, 0), (updating, 100), (verifying, 200),
                                     (updating, 200), (updating, 300), (verifying, 400)] {
            model.phase = .working(message: message, completed: completed, total: 400)
            try await step()
        }
        XCTAssertEqual(spoken, [checking, updating, verifying])
        store.endProgressFlow(album)
        try await step()

        spoken = []
        let opening = store.beginProgressFlow(.photosOpen, origin: .sheet)
        let saving = L10n.text("Saving decisions before opening Photos…")
        try await step()
        for completed in [1, 2, 3] {
            store.photosBrowser.progress = PhotosBatchProgress(completed: completed, total: 10, downloadFraction: 0)
            try await step()
        }
        let preparing = L10n.plural("Preparing %@ of %lld items…", 10, arguments: [L10n.number(1)])
        XCTAssertEqual(spoken, [saving, preparing], "The count headline is heard once, at its first value")
        store.endProgressFlow(opening)
        store.photosBrowser.progress = nil
        model.phase = .choosing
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

        var flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendClick(at: pillPoint, clickCount: 2, in: window)
        try await settle(window)
        XCTAssertEqual(store.zoomMode, .actual, "The double-click reached nothing")
        store.endProgressFlow(flow)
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
        flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendMouse(.leftMouseDown, at: start, in: window)
        sendMouse(.leftMouseDragged, at: middle, in: window)
        sendMouse(.leftMouseUp, at: middle, in: window)
        try await settle(window)
        XCTAssertTrue(store.selectedIndices.isEmpty, "No rubber band under the lock")
        store.endProgressFlow(flow)
        try await settle(window)

        // A drag in progress when a job starts stops where it was.
        sendMouse(.leftMouseDown, at: start, in: window)
        sendMouse(.leftMouseDragged, at: middle, in: window)
        let selected = store.selectedIndices
        XCTAssertFalse(selected.isEmpty, "The rubber band works after the job")
        flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        sendMouse(.leftMouseDragged, at: end, in: window)
        sendMouse(.leftMouseUp, at: end, in: window)
        XCTAssertEqual(store.selectedIndices, selected, "The lock ends the drag")
        store.endProgressFlow(flow)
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

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        try SelectionInteractionFixture.clickControl(close, in: host, window: window)
        try await settle(window)
        XCTAssertNotNil(store.statusNotice, "The panel's Close is locked")
        store.endProgressFlow(flow)
        try await settle(window)
        try SelectionInteractionFixture.clickControl(close, in: host, window: window)
        try await settle(window)
        XCTAssertNil(store.statusNotice, "Close returns after the job")
    }

    func testADropDuringTheLockNeverOpensItsFolderLater() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let folder = fixture.root.appendingPathComponent("Dropped", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opening = FolderOpening()
        opening.store = store
        let source = store.sourceFolder
        // The provider resolves only after the lock ends.
        var loads = 0
        let provider = NSItemProvider()
        provider.registerItem(forTypeIdentifier: UTType.fileURL.identifier) { completion, _, _ in
            loads += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { completion?(folder as NSURL, nil) }
        }

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        XCTAssertTrue(opening.openDroppedFolder([provider]))
        XCTAssertEqual(opening.error, waitMessage)
        store.endProgressFlow(flow)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(loads, 0, "Refused before the provider loads")
        XCTAssertEqual(store.sourceFolder, source)
        XCTAssertEqual(opening.error, waitMessage)
    }

    func testSessionSettingsAndUpdatesWaitForTheJob() async throws {
        let store = SessionStore()
        #if APP_STORE
        let settings = LouppeSettingsView(store: store)
        #else
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        let settings = LouppeSettingsView(store: store, updater: controller.updater)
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
        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(fields().allSatisfy { !$0.isEnabled }, "Session settings wait for the job")
        store.endProgressFlow(flow)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(fields().allSatisfy(\.isEnabled))
    }

    // MARK: Accessibility and the mount deadline

    /// Once the panel shows, VoiceOver reaches it and nothing under it; a
    /// job too short to show leaves the window's tree alone.
    func testVoiceOverReachesOnlyTheShowingPanel() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.showMetadataPanel = true
        store.progressPanelMountDelay = .milliseconds(200)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let host = try XCTUnwrap(window.contentView)
        let tile = L10n.text("Change decision for \(store.items[1].displayName)")
        let progress = CleanUpProgress(action: .movingToTrash, done: 1, total: 4)
        XCTAssertTrue(axLabels(host).contains(tile))

        store.presentCleanUpProgressForTesting(progress)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(axLabels(host).contains(tile), "Before the panel shows, the tree stays")
        }
        store.presentCleanUpProgressForTesting(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(axLabels(host).contains(tile), "A short job leaves the tree alone")

        store.presentCleanUpProgressForTesting(progress)
        for _ in 0..<50 where !axLabels(host).contains(progress.title) { try await Task.sleep(for: .milliseconds(20)) }
        let shown = axLabels(host)
        XCTAssertTrue(shown.contains(progress.title), "VoiceOver reaches the panel")
        XCTAssertFalse(shown.contains(tile), "The grid is hidden under the panel")
        XCTAssertFalse(shown.contains(L10n.text("Change decision")), "So is the inspector")
        store.presentCleanUpProgressForTesting(nil)
        for _ in 0..<50 where !axLabels(host).contains(tile) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(axLabels(host).contains(tile), "The tree returns after the job")
    }

    /// A new job that replaces the old one at its mount deadline waits for
    /// its own delay.
    func testANewJobAtTheMountDeadlineWaitsForItsOwnDelay() async throws {
        let store = SessionStore()
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        store.progressPanelMountDelay = .milliseconds(250)
        let sheet = WindowSheetState()
        sheet.setSheetFreeForTesting(true)
        var showing = false
        let size = CGSize(width: 600, height: 400)
        let host = NSHostingView(rootView: ProgressPanelLayer(store: store, sheetState: sheet,
                                                              isShowing: Binding(get: { showing }, set: { showing = $0 }))
            .frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        let moving = CleanUpProgress(action: .movingToTrash, done: 0, total: 8)
        let restoring = CleanUpProgress(action: .restoring, done: 0, total: 8)

        store.presentCleanUpProgressForTesting(moving)
        try await Task.sleep(for: .milliseconds(230))
        store.presentCleanUpProgressForTesting(nil)
        store.presentCleanUpProgressForTesting(restoring)
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(showing, "The first job's deadline doesn't show the second")
        XCTAssertEqual(spoken, [])
        for _ in 0..<50 where !showing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(showing)
        XCTAssertEqual(spoken, [restoring.title])
        store.presentCleanUpProgressForTesting(nil)
    }

    // MARK: Real input: ⌘W, text editing, scrolling

    /// ⌘W is File > Close, which sends `performClose:` to the key window.
    /// Offscreen, AppKit has no key window to route the menu's key
    /// equivalent to, so the test sends that action to the window itself.
    func testCloseWindowActionIsRefusedWhileLocked() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let close = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        XCTAssertTrue(NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: window, from: close))
        try await settle(window)
        XCTAssertTrue(window.isVisible, "Close Window is refused while locked")
        store.endProgressFlow(flow)
        try await settle(window)
        XCTAssertTrue(NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: window, from: close))
        try await settle(window)
        XCTAssertFalse(window.isVisible, "Close Window works after the job")
    }

    /// A text edit in progress (Info's filename) ends when the lock starts,
    /// so neither typing nor ⌘V reaches it.
    func testLockEndsTheInfoFilenameEdit() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.viewMode = .gallery
        store.showMetadataPanel = true
        let window = try await mountRoot(store)
        defer { unmount(window) }
        let views = SelectionInteractionFixture.descendants(try XCTUnwrap(window.contentView?.superview))
        let inspector = try XCTUnwrap(views.first { String(describing: type(of: $0)).contains("InspectorStyleContext") })
        let column = inspector.convert(inspector.bounds, to: nil)
        // The filename button leads the inspector's first row.
        try SelectionInteractionFixture.click(CGPoint(x: column.minX + 12 + 40, y: column.maxY - 12 - 18), window: window)
        try await settle(window)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "The filename editor has focus")
        XCTAssertTrue(editor.isFieldEditor)
        let draft = editor.string

        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        XCTAssertFalse(window.firstResponder is NSText, "The edit ends with the lock")
        XCTAssertNil(NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil) as? NSText,
                     "No text view takes ⌘V")
        sendKey(0, "a", in: window)
        try await settle(window)
        XCTAssertEqual(editor.string, draft, "Typing reaches nothing")
        store.endProgressFlow(flow)
    }

    /// A Grid scroll already in motion stops when the lock starts: its
    /// momentum events go straight to the scroll view.
    func testLockStopsAScrollInMotion() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 40)
        store.viewMode = .gallery
        store.setIndex(0)
        // The Browser with RootView's lock modifier: a RootView window doesn't
        // apply synthetic wheel deltas offscreen, a plain host does.
        let host = NSHostingView(rootView: LockedBrowser(store: store).environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: BrowserView.width, height: 600))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let content = try XCTUnwrap(window.contentView)
        let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(content)
            .compactMap { $0 as? ReviewCollectionScrollView }.first)
        // Over a Browser tile that hit-tests as itself.
        let tile = try XCTUnwrap(SelectionInteractionFixture.descendants(scroll)
            .compactMap { $0 as? GridImmediateClickSurface.ClickView }.first { candidate in
                let center = candidate.convert(CGPoint(x: candidate.bounds.midX, y: candidate.bounds.midY), to: nil)
                return content.hitTest(content.superview?.convert(center, from: nil) ?? center) === candidate
            })
        let point = tile.convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
        // Offscreen windows can't run AppKit's gesture-scroll tracking loop,
        // so precise pixel deltas stand in for a trackpad scroll.
        func wheel() throws -> NSEvent {
            let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                                wheelCount: 2, wheel1: -120, wheel2: 0, wheel3: 0))
            let screen = window.convertPoint(toScreen: point)
            cgEvent.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
            cgEvent.timestamp = DispatchTime.now().uptimeNanoseconds
            cgEvent.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cgEvent.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                                         value: Int64(window.windowNumber))
            // Display arrangements differ; correct the global point once.
            let probe = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
            cgEvent.location.x -= probe.locationInWindow.x - point.x
            cgEvent.location.y += probe.locationInWindow.y - point.y
            return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        }
        var offset = scroll.contentView.bounds.minY
        for _ in 0..<2 { window.sendEvent(try wheel()) }
        try await settle(window)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, offset, "The scroll starts")
        offset = scroll.contentView.bounds.minY

        // The rest of a scroll in motion goes straight to its scroll view,
        // whatever the window's hit testing says.
        let flow = store.beginProgressFlow(.cleanUp, origin: .sheet)
        try await settle(window)
        for _ in 0..<2 { scroll.scrollWheel(with: try wheel()) }
        try await settle(window)
        XCTAssertEqual(scroll.contentView.bounds.minY, offset, "The lock stops it")
        store.endProgressFlow(flow)
        try await settle(window)
        for _ in 0..<2 { scroll.scrollWheel(with: try wheel()) }
        try await settle(window)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, offset, "The same events scroll after the job")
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

    /// Labels VoiceOver can reach: accessibility children only, no subviews.
    private func axLabels(_ root: NSView) -> Set<String> {
        var labels = Set<String>(), visited = Set<ObjectIdentifier>()
        func walk(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let label = SelectionInteractionFixture.label(object), !label.isEmpty { labels.insert(label) }
            if object.responds(to: NSSelectorFromString("accessibilityValue")),
               let value = object.value(forKey: "accessibilityValue") as? String { labels.insert(value) }
            let selector = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: selector),
               let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] { children.forEach(walk) }
        }
        walk(root)
        return labels
    }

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

/// BrowserView under RootView's lock modifier, for the wheel test.
private struct LockedBrowser: View {
    @ObservedObject var store: SessionStore
    var body: some View { BrowserView(store: store).disabled(store.isProgressFlowLocking) }
}
