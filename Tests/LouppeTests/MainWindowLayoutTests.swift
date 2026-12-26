import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class MainWindowLayoutTests: XCTestCase {
    func testLaunchToolbarTitleCentersAtCompactAndExpandedWidths() async throws {
        _ = NSApplication.shared
        let store = SessionStore()
        store.recentFolders = []
        let drives = ConnectedDrivesStore { [] }
        defer { drives.stop() }
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 456, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host
        defer { window.close() }
        for layout in [MainWindowLayout.welcome, .scanning] {
            let content: AnyView = layout == .welcome
                ? AnyView(WelcomeView(store: store, connectedDrives: drives))
                : AnyView(ScanningView(store: store, found: 0))
            host.rootView = AnyView(content.frame(
                minWidth: layout.minimumContentSize.width,
                minHeight: layout.minimumContentSize.height
            ).background(WindowContentLayout(
                layout: layout, minimumContentSize: layout.minimumContentSize
            )))
            // Screen-fitting can move this window; keep it unordered throughout.
            host.layoutSubtreeIfNeeded()
            // Let SwiftUI mount the real toolbar and the window bridge.
            try await Task.sleep(for: .milliseconds(100))
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
            for width in [layout.minimumContentSize.width, 1100] {
                window.setContentSize(CGSize(width: width, height: 520))
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                let toolbar = try XCTUnwrap(window.toolbar)
                let title = try XCTUnwrap(toolbar.items.first {
                    toolbar.centeredItemIdentifiers.contains($0.itemIdentifier)
                }?.view)
                let titleFrame = title.convert(title.bounds, to: nil)
                XCTAssertEqual(titleFrame.midX, window.frame.width / 2, accuracy: 1,
                               "\(layout) title at width \(width)")
                XCTAssertEqual(window.titleVisibility, .hidden)
            }
        }
    }

    func testLeadingPaneButtonSitsBesideInfoAndHasAnOverflowAction() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let store = SessionStore()
            store.viewMode = .gallery
            store.showBrowser = true
            let controller = NSHostingController(rootView: SessionView(store: store)
                .environment(\.layoutDirection, direction).environment(\.accessibilityEnabled, true))
            controller.sceneBridgingOptions = [.toolbars, .title]
            let window = NSWindow(
                contentRect: CGRect(x: -20_000, y: -20_000, width: 1280, height: 640),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            defer { window.close() }

            for width in [1280.0, 900.0, 420.0] {
                window.setContentSize(CGSize(width: width, height: 640))
                try await Task.sleep(for: .milliseconds(150))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                let toolbar = try XCTUnwrap(window.toolbar)
                let title = L10n.text("Hide Browser")
                let matches = toolbar.items.filter { $0.label == title }
                XCTAssertEqual(matches.count, 1)
                let item = try XCTUnwrap(matches.first)
                let visible = try XCTUnwrap(toolbar.visibleItems)
                if width >= 900 {
                    XCTAssertTrue(visible.contains(item))
                    // Side by side with no space item between them, so they share a capsule.
                    let info = try XCTUnwrap(toolbar.items.firstIndex { item in
                        item.view.map(SelectionInteractionFixture.elements)?
                            .contains { SelectionInteractionFixture.label($0) == L10n.text("Hide Info") } == true
                    }, "\(toolbar.items.map { ($0.itemIdentifier.rawValue, $0.label, $0.toolTip ?? "") })")
                    let pane = try XCTUnwrap(toolbar.items.firstIndex(of: item))
                    XCTAssertEqual(pane, direction == .leftToRight ? info - 1 : info + 1)
                    let view = try XCTUnwrap(item.view)
                    XCTAssertGreaterThan(view.convert(view.bounds, to: nil).midX, window.frame.width / 2)
                } else {
                    XCTAssertLessThan(visible.count, toolbar.items.count)
                    let command = try XCTUnwrap(item.menuFormRepresentation)
                    XCTAssertEqual(command.title, title)
                    let action = try XCTUnwrap(command.action)
                    XCTAssertTrue(NSApp.sendAction(action, to: command.target, from: command))
                    XCTAssertFalse(store.isLeadingPaneVisible)
                }
            }
        }
    }

    /// L10n follows launch-time preferences, so a check in every language runs
    /// its test again in one process per language. True inside such a process.
    private func isLanguageChild(of test: String) throws -> Bool {
        let childKey = "LOUPPE_LANGUAGE_CHILD"
        if let language = ProcessInfo.processInfo.environment[childKey] {
            XCTAssertEqual(L10n.language, language)
            return true
        }
        for language in L10n.supportedLanguages {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["xctest", "-AppleLanguages", "(\(language))", "-XCTest",
                                 "LouppeTests.MainWindowLayoutTests/\(test)", Bundle(for: Self.self).bundlePath]
            process.environment = ProcessInfo.processInfo.environment.merging([childKey: language]) { $1 }
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(language): \(log)")
            for line in log.split(separator: "\n") where line.hasPrefix("Overflow after one step:")
                || line.hasPrefix("Ready toolbar:") { print(line) }
        }
        return false
    }

    /// Every toolbar button stays in place while marking, with a long folder
    /// name and with a filter and a selection in the status. The name gives way
    /// only as far as the buttons need.
    func testReadyToolbarKeepsItsButtonsAndAsMuchOfTheNameAsFitsInEveryLanguage() async throws {
        guard try isLanguageChild(of: "testReadyToolbarKeepsItsButtonsAndAsMuchOfTheNameAsFitsInEveryLanguage")
        else { return }
        _ = NSApplication.shared
        for (isFiltered, count) in [(false, 12), (true, 12), (true, 16_848)] {
            let fixture = try SelectionInteractionFixture()
            defer { fixture.remove() }
            let store = try fixture.readyStore(count: 12)
            if count > 12 {
                store.items = (0..<count).map { MapMedia.item(String(format: "P%05d.JPG", $0), at: nil) }
            }
            store.rebuildDerivedDataForTesting(
                sourceFolder: URL(fileURLWithPath: "/tmp/2026-12-23 Disposable photos, long name"))
            store.items[0].setRating(.no, ratedAt: Date())
            if isFiltered {
                store.filter.excludedDecisionStates = [.yes]
                store.selectAllVisible()
            }
            for width in [900.0, 960, 1079, 1280, 1600] {
                let controller = NSHostingController(rootView: SessionView(store: store).localizedInterface()
                    .background(WindowContentLayout(layout: .session,
                                                    minimumContentSize: MainWindowLayout.session.minimumContentSize)))
                controller.sceneBridgingOptions = [.toolbars, .title]
                let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 640),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = controller
                defer { window.close() }
                window.setContentSize(CGSize(width: width, height: 640))
                window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
                try await Task.sleep(for: .milliseconds(500))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                let toolbar = try XCTUnwrap(window.toolbar)
                let widths = toolbar.items.map { Int(($0.view?.frame.width ?? 0).rounded()) }
                let log = "\(L10n.language) \(Int(width)), \(count) items, filtered \(isFiltered): "
                    + "\(toolbar.visibleItems?.count ?? 0) of \(toolbar.items.count) items, widths \(widths)"
                print("Ready toolbar: \(log)")
                XCTAssertEqual(toolbar.visibleItems?.count, toolbar.items.count, log)
                // 547 points of buttons and gaps, the name's own 16 included.
                // The two widths step by 10 and 20 points.
                let status = try XCTUnwrap(toolbar.items.first {
                    toolbar.centeredItemIdentifiers.contains($0.itemIdentifier)
                }?.view).bounds.width
                let room = min(220, width - 547 - status)
                XCTAssertGreaterThanOrEqual(CGFloat(widths[2]) - 16, min(room - 34, 220), "The name gives way too early, \(log)")
            }
        }
    }

    #if LOUPPE_TEST_SEAMS
    /// In one open window the folder's name gives way to a longer status and
    /// comes back, without redrawing the session window for it.
    func testTheFolderNameFollowsTheStatusWithoutRedrawingTheSession() async throws {
        _ = NSApplication.shared
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.rebuildDerivedDataForTesting(
            sourceFolder: URL(fileURLWithPath: "/tmp/2026-12-23 Disposable photos, long name"))
        store.setSelection([0, 1])
        var evaluations = 0
        SessionView.didEvaluateBody = { evaluations += 1 }
        defer { SessionView.didEvaluateBody = nil }
        let controller = NSHostingController(rootView: SessionView(store: store).localizedInterface()
            .background(WindowContentLayout(layout: .session,
                                            minimumContentSize: MainWindowLayout.session.minimumContentSize)))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 900, height: 640),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { window.close() }
        window.setContentSize(CGSize(width: 900, height: 640))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))

        /// Waits until nothing redraws the session any more.
        func settle() async throws {
            var quiet = 0
            for _ in 0..<50 where quiet < 3 {
                let before = evaluations
                try await Task.sleep(for: .milliseconds(100))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                quiet = evaluations == before ? quiet + 1 : 0
            }
            XCTAssertEqual(quiet, 3, "The session keeps redrawing")
        }
        func select(_ selection: Set<Int>) async throws -> (redraws: Int, name: CGFloat) {
            let before = evaluations
            store.setSelection(selection)
            try await settle()
            let toolbar = try XCTUnwrap(window.toolbar)
            XCTAssertEqual(toolbar.visibleItems?.count, toolbar.items.count, "\(selection.count) selected")
            // The folder's item, as in the test above.
            return (evaluations - before, try XCTUnwrap(toolbar.items[2].view).frame.width)
        }

        try await settle()
        let three = try await select([0, 1, 2]), two = try await select([0, 1])
        XCTAssertGreaterThan(two.redraws, 0)
        XCTAssertEqual(two.name, three.name, "One digit for another moves nothing")
        // The status counts a selection from two photos on.
        let one = try await select([0]), twoAgain = try await select([0, 1])
        XCTAssertGreaterThanOrEqual(one.name, two.name + 20, "A shorter status gives the name its room back")
        XCTAssertEqual(twoAgain.name, two.name, "A longer status takes it again")
        XCTAssertLessThanOrEqual(max(one.redraws, twoAgain.redraws), two.redraws,
                                 "The status's width redraws only the folder's name")
    }

    /// Steps leave the view picker alone; it still follows the view, whoever
    /// changes it, and changes the view itself.
    func testTheViewPickerRedrawsOnlyWhenItChanges() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.viewMode = .gallery
        store.setIndex(0)
        var sessions = 0, pickers = 0
        SessionView.didEvaluateBody = { sessions += 1 }
        ViewModePicker.didEvaluateBody = { pickers += 1 }
        defer { SessionView.didEvaluateBody = nil; ViewModePicker.didEvaluateBody = nil }
        let window = ViewPickerWindow(store: store)
        defer { window.close() }

        try await window.settle()
        let shown = try window.picker()
        XCTAssertEqual(shown.control.segmentCount, 3)
        XCTAssertTrue(shown.control.isEnabled)
        if #available(macOS 27, *) { XCTAssertEqual(shown.control.role, .tabs, "No line between two views") }
        XCTAssertEqual(shown.item.label, L10n.text("View"))
        XCTAssertEqual(try window.checkedOverflowViews(), [0])
        XCTAssertFalse((shown.item.toolTip ?? "").isEmpty)
        XCTAssertGreaterThan(pickers, 0, "The count follows the picker")

        let before = (sessions, pickers)
        for _ in 0..<5 {
            store.goNext()
            try await window.settle()
        }
        XCTAssertEqual(store.currentIndex, 5)
        XCTAssertGreaterThanOrEqual(sessions - before.0, 5, "The status shows each step")
        XCTAssertEqual(pickers, before.1, "A step changes nothing in the picker")

        for (segment, mode) in [(1, ViewMode.grid), (2, .map), (0, .gallery)] {
            let drawn = pickers
            store.viewMode = mode
            try await window.settle()
            XCTAssertGreaterThan(pickers, drawn, "\(mode) redraws the picker")
            XCTAssertEqual(try window.picker().control.selectedSegment, segment, "\(mode) by key or menu")
            XCTAssertEqual(try window.checkedOverflowViews(), [segment], "\(mode) in the overflow menu")
        }
        try window.click(1)
        XCTAssertEqual(store.viewMode, .grid)
        try await window.settle()
        XCTAssertEqual(try window.picker().control.selectedSegment, 1)
        XCTAssertEqual(try window.checkedOverflowViews(), [1])
    }

    /// The opening's picker and Ready's look the same in Gallery, but each sets its own view.
    func testTheViewPickerSetsTheReadyViewAfterTheOpening() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.viewMode = .gallery
        let opening = OpeningSessionState(snapshot: .init(items: store.items), viewMode: .gallery, sourceAccess: nil)
        store.presentOpeningSessionForTesting(opening)
        let window = ViewPickerWindow(store: store)
        defer { window.close() }
        try await window.settle()
        XCTAssertEqual(try window.picker().control.selectedSegment, 0)

        store.finishOpeningSessionForTesting()
        try await window.settle()
        try window.click(1)
        XCTAssertEqual(store.viewMode, .grid)
        XCTAssertEqual(opening.viewMode, .gallery, "The opening is over")
        try await window.settle()
        XCTAssertEqual(try window.picker().control.selectedSegment, 1)
    }

    /// A click that is undone before the window redraws leaves the view as it
    /// was, so only the control itself has changed.
    func testTheViewPickerFollowsAViewThatChangesBackAtOnce() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.viewMode = .gallery
        let window = ViewPickerWindow(store: store)
        defer { window.close() }
        try await window.settle()

        try window.click(2)
        XCTAssertEqual(store.viewMode, .map)
        store.viewMode = .gallery
        try await window.settle()
        XCTAssertEqual(try window.picker().control.selectedSegment, 0)
        XCTAssertEqual(try window.checkedOverflowViews(), [0])
    }

    /// `SessionView` with its toolbar in a window off screen.
    @MainActor
    private struct ViewPickerWindow {
        private let window: NSWindow

        init(store: SessionStore) {
            _ = NSApplication.shared
            let controller = NSHostingController(rootView: SessionView(store: store).localizedInterface()
                .background(WindowContentLayout(layout: .session,
                                                minimumContentSize: MainWindowLayout.session.minimumContentSize)))
            controller.sceneBridgingOptions = [.toolbars, .title]
            window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1_200, height: 640),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(CGSize(width: 1_200, height: 640))
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        }

        func close() { window.close() }

        func settle() async throws {
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(100))
                window.contentView?.superview?.layoutSubtreeIfNeeded()
            }
        }

        func picker() throws -> (item: NSToolbarItem, control: NSSegmentedControl) {
            func segments(in view: NSView) -> [NSSegmentedControl] {
                [view as? NSSegmentedControl].compactMap { $0 } + view.subviews.flatMap(segments)
            }
            for item in try XCTUnwrap(window.toolbar).items {
                if let control = item.view.flatMap({ segments(in: $0).first }) { return (item, control) }
            }
            return try XCTUnwrap(nil, "No picker in the toolbar")
        }

        func click(_ segment: Int) throws {
            let control = try picker().control
            control.selectedSegment = segment
            control.sendAction(control.action, to: control.target)
        }

        /// The checked views in the menu the toolbar shows when the picker doesn't fit.
        func checkedOverflowViews() throws -> [Int] {
            let menu = try XCTUnwrap(try picker().item.menuFormRepresentation?.submenu)
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            XCTAssertEqual(menu.items.count, 3, "The overflow menu keeps the views")
            return menu.items.indices.filter { menu.items[$0].state == .on }
        }
    }
    #endif

    /// The opening's two status lines leave every toolbar button in place at
    /// the minimum window width, in each app language.
    func testOpeningStatusFitsTheMinimumWindowInEveryLanguage() async throws {
        guard try isLanguageChild(of: "testOpeningStatusFitsTheMinimumWindowInEveryLanguage") else { return }
        _ = NSApplication.shared
        let identity = try FileOperationJournal.captureIdentity(at: FileManager.default.temporaryDirectory)
        let items = [PhotoItem(primaryFile: PhotoFile(id: "A/one.JPG", url: URL(fileURLWithPath: "/tmp/A/one.JPG"),
            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, metadataIsLoaded: false))]
        for scope in [nil, OpeningArchiveScope(folderID: "A", includesDescendants: true, directoryIdentity: identity)] {
            let store = SessionStore(automaticallyRecoversInterruptedOperations: false)
            store.presentOpeningSessionForTesting(
                OpeningSessionState(snapshot: .init(items: items), viewMode: .grid, sourceAccess: nil, scope: scope),
                folder: URL(fileURLWithPath: "/tmp/2026-12-23 Disposable photos, long name"),
                progress: .init(stage: .metadata, completed: 16_848, total: 16_848))
            var widths: [CGFloat: CGFloat] = [:]
            // Opened at the minimum, dragged down to it, and moved there in one
            // step (window tiling).
            for path in [[900.0], [1280.0, 1079.0, 900.0], [1280.0, 900.0]] {
                let controller = NSHostingController(rootView: SessionView(store: store).localizedInterface()
                    .background(WindowContentLayout(layout: .session,
                                                    minimumContentSize: MainWindowLayout.session.minimumContentSize)))
                controller.sceneBridgingOptions = [.toolbars, .title]
                let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: path[0], height: 640),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = controller
                defer { window.close() }
                for width in path {
                    window.setContentSize(CGSize(width: width, height: 640))
                    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
                    try await Task.sleep(for: .milliseconds(300))
                    window.contentView?.superview?.layoutSubtreeIfNeeded()
                    let toolbar = try XCTUnwrap(window.toolbar)
                    let overflow = "\(L10n.language) \(path) at \(width), scope \(scope != nil): "
                        + "\(toolbar.visibleItems?.count ?? 0) of \(toolbar.items.count) items, "
                        + "widths \(toolbar.items.map { Int(($0.view?.frame.width ?? 0).rounded()) })"
                    if path == [1280, 900], width == 900, #unavailable(macOS 27.3) {
                        // macOS 27.0 keeps items in the overflow menu that fit
                        // again once the status is narrow (27.3 doesn't).
                        if toolbar.visibleItems?.count != toolbar.items.count {
                            window.setContentSize(CGSize(width: 901, height: 640))
                            try await Task.sleep(for: .milliseconds(300))
                            window.contentView?.superview?.layoutSubtreeIfNeeded()
                            print("Overflow after one step: \(overflow); after the next resize: \(toolbar.visibleItems?.count ?? 0)")
                        }
                    } else {
                        XCTAssertEqual(toolbar.visibleItems?.count, toolbar.items.count, overflow)
                    }
                    let status = try XCTUnwrap(toolbar.items.first {
                        toolbar.centeredItemIdentifiers.contains($0.itemIdentifier)
                    }?.view)
                    widths[width] = status.bounds.width
                }
            }
            func textWidth(_ text: String, _ style: NSFont.TextStyle) -> CGFloat {
                (text as NSString).size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: style)]).width
            }
            let title = L10n.text(scope == nil ? "Loading photo details…" : "Checking folder…")
            // Its first line may shrink to 90% instead.
            XCTAssertLessThanOrEqual(textWidth(title, .subheadline) * 0.9, OpeningSessionStatus.narrowWidth,
                                     "the first line is never truncated")
            XCTAssertLessThanOrEqual(textWidth(L10n.text("Marking starts after this"), .caption1),
                                     OpeningSessionStatus.narrowWidth, "the short second line is never truncated")
            // A roomy window shows both lines in full.
            let count = try XCTUnwrap(store.openingProgress?.archiveCount)
            let full = max(textWidth("\(title) \(count)", .subheadline),
                           textWidth(L10n.text("You can start marking when this finishes"), .caption1))
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(widths[1280]), full, L10n.language)
        }
    }

    func testWelcomeMinimumIncludesIntrinsicContentAndWarnings() {
        XCTAssertEqual(
            MainWindowLayout.welcome.minimumContentSize(measuredWelcome: .zero, warningHeight: 0),
            CGSize(width: 456, height: 180)
        )
        XCTAssertEqual(
            MainWindowLayout.welcome.minimumContentSize(
                measuredWelcome: CGSize(width: 961.2, height: 731.1), warningHeight: 27.4
            ),
            CGSize(width: 962, height: 759)
        )
        XCTAssertEqual(
            MainWindowLayout.scanning.minimumContentSize(
                measuredWelcome: CGSize(width: 1257, height: 800), warningHeight: 40
            ),
            CGSize(width: 520, height: 560),
            "the previous welcome measurement must not constrain scanning"
        )
        XCTAssertEqual(
            MainWindowLayout.session.minimumContentSize(
                measuredWelcome: CGSize(width: 1257, height: 800), warningHeight: 40
            ),
            CGSize(width: 900, height: 640)
        )
    }

    func testNativeMinimumReservesTheFullSizeToolbarAboveRequiredContent() {
        let required = CGSize(width: 961, height: 650)
        let (window, controller) = makeWindow(minimum: required)
        defer { window.close() }
        controller.apply()
        let fittedHeight = fittingWelcomeHeight(required.height, in: window)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertGreaterThan(window.contentMinSize.height, fittedHeight)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, required.width)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, fittedHeight)
        XCTAssertEqual(
            window.contentMinSize.height,
            fittedHeight + nativeCoveredHeight(window), accuracy: 0.5
        )
        window.setContentSize(window.contentMinSize)
        controller.apply()
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, fittedHeight)
    }

    func testWelcomeTracksMeasuredMinimumAsContentArrivesAndLeaves() {
        let (window, controller) = makeWindow()
        defer { window.close() }
        controller.minimumContentSize = CGSize(width: 961, height: 690)
        controller.apply()
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 961)
        XCTAssertGreaterThanOrEqual(
            window.contentLayoutRect.height, fittingWelcomeHeight(690, in: window)
        )
        let grownMinimum = window.contentMinSize

        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, controller.minimumContentSize.width, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, controller.minimumContentSize.height, accuracy: 1)
        XCTAssertLessThan(window.contentMinSize.width, grownMinimum.width)
        XCTAssertLessThan(window.contentMinSize.height, grownMinimum.height)
    }

    func testWelcomeOpensAtItsMeasuredMinimum() {
        let required = CGSize(width: 644, height: 510)
        let (window, controller) = makeWindow(minimum: required)
        defer { window.close() }
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, required.width, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, required.height, accuracy: 1)
    }

    func testLateRestoredFrameCannotEnlargeWelcome() {
        let required = CGSize(width: 644, height: 320)
        let (window, controller) = makeWindow(minimum: required)
        defer { window.close() }
        window.setContentSize(CGSize(width: 1200, height: 800))
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, required.width, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, required.height, accuracy: 1)

        controller.minimumContentSize = CGSize(width: 456, height: 250)
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, 456, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, 250, accuracy: 1)
    }

    func testWelcomeKeepsEdgeDragSizeThroughRemeasurement() {
        let (window, controller) = makeWindow()
        defer { window.close() }
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        window.setContentSize(CGSize(width: 1000, height: 520))
        let chosenFrame = window.frame
        controller.apply()
        controller.minimumContentSize = CGSize(width: 644, height: 300)
        controller.apply()
        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        controller.apply()
        XCTAssertEqual(window.frame, chosenFrame, "content updates must retain a size chosen by edge dragging")

        controller.windowLayout = .scanning
        controller.minimumContentSize = MainWindowLayout.scanning.minimumContentSize
        controller.apply()
        controller.windowLayout = .welcome
        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, 456, accuracy: 1,
                       "each new Welcome presentation starts compact")
        XCTAssertEqual(window.contentLayoutRect.height, 180, accuracy: 1)
    }

    func testDetachedWelcomeDoesNotObserveEdgeDrags() {
        let (window, controller) = makeWindow()
        defer { window.close() }
        let content = window.contentView!
        controller.removeFromSuperview()
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        window.setContentSize(CGSize(width: 1000, height: 520))
        content.addSubview(controller)
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, 456, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, 180, accuracy: 1)
    }

    func testLateToolbarInstallationRechecksUsableSpace() {
        let (window, controller) = makeWindow(toolbar: false)
        defer { window.close() }
        window.setContentSize(window.contentMinSize)
        let before = window.contentMinSize.height
        window.toolbar = NSToolbar(identifier: "LouppeLayoutLateToolbar")
        window.toolbarStyle = .unified
        window.contentView?.layoutSubtreeIfNeeded()
        controller.apply()
        XCTAssertGreaterThan(window.contentMinSize.height, before)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, controller.minimumContentSize.height)
    }

    func testPhaseTransitionsRetainLaunchGrowthAndRestoreSessionLayout() {
        let (window, controller) = makeWindow(minimum: CGSize(width: 961, height: 660))
        defer { window.close() }
        let welcomeSize = window.frame.size
        controller.windowLayout = .scanning
        controller.minimumContentSize = MainWindowLayout.scanning.minimumContentSize
        controller.apply()
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.frame.size, welcomeSize, "starting a scan should not collapse an expanded welcome window")

        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.titleVisibility, .hidden)
        guard let visible = window.screen?.visibleFrame else {
            XCTFail("window needs a screen")
            return
        }
        XCTAssertEqual(window.frame.width, visible.width, accuracy: 1)
        XCTAssertEqual(window.frame.height, visible.height, accuracy: 1)

        let sessionFrame = window.frame
        controller.windowLayout = .welcome
        controller.minimumContentSize = CGSize(width: 961, height: 650)
        controller.apply()
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 961)
        let fittedHeight = fittingWelcomeHeight(650, in: window)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, fittedHeight)
        XCTAssertEqual(window.contentLayoutRect.width, 961, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, fittedHeight, accuracy: 1)
        XCTAssertLessThanOrEqual(window.frame.height, sessionFrame.height,
                                 "Back opens Welcome at its own minimum, capped to the display")

        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        XCTAssertEqual(window.frame, sessionFrame, "returning to review restores its previous frame")
    }

    func testReplacementAndBackPreserveManuallyResizedSessionFrame() throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        let visible = try XCTUnwrap(window.screen).visibleFrame
        // Bound content as well as origin: native titlebar/toolbar chrome can
        // make 700 content points taller than a hosted runner's whole display.
        let maximumContent = window.contentRect(forFrameRect: visible).size
        guard maximumContent.width >= window.contentMinSize.width,
              maximumContent.height >= window.contentMinSize.height else {
            throw XCTSkip("Display cannot fit the session's native minimum size")
        }
        window.setContentSize(CGSize(
            width: min(1000, maximumContent.width),
            height: min(700, maximumContent.height)
        ))
        window.setFrameOrigin(CGPoint(
            x: visible.minX + max(0, min(20, visible.width - window.frame.width)),
            y: visible.minY + max(0, min(20, visible.height - window.frame.height))
        ))
        let chosenFrame = window.frame
        XCTAssertLessThanOrEqual(chosenFrame.width, visible.width)
        XCTAssertLessThanOrEqual(chosenFrame.height, visible.height)
        for layout in [MainWindowLayout.scanning, .session] {
            controller.windowLayout = layout
            controller.minimumContentSize = layout.minimumContentSize
            controller.apply()
            XCTAssertEqual(window.frame, chosenFrame, "\(layout) must keep the chosen frame")
        }
        controller.windowLayout = .welcome
        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, 456, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.height, 180, accuracy: 1)
        for layout in [MainWindowLayout.scanning, .session] {
            controller.windowLayout = layout
            controller.minimumContentSize = layout.minimumContentSize
            controller.apply()
        }
        XCTAssertEqual(window.frame, chosenFrame, "review restores the chosen frame after compact Welcome")
    }

    func testBackDiscardsOversizedSessionFrameForCompactWelcome() throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        let visible = try XCTUnwrap(window.screen).visibleFrame
        window.setContentSize(CGSize(width: 1000, height: visible.height + 100))
        let oversizedFrame = window.frame
        XCTAssertGreaterThan(oversizedFrame.height, visible.height)

        controller.windowLayout = .welcome
        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        controller.apply()

        XCTAssertEqual(window.contentLayoutRect.height, 180, accuracy: 1)
        XCTAssertEqual(window.contentLayoutRect.width, 456, accuracy: 1)
    }

    func testManyDrivesDetermineCompactWelcomeWidthOnBack() async throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        window.setContentSize(CGSize(width: 1000, height: 700))
        var usableSize: CGSize?
        controller.onCurrentContentSizeChange = { usableSize = $0 }
        controller.apply()
        try await Task.sleep(for: .milliseconds(30))
        let retainedWidth = try XCTUnwrap(usableSize).width
        XCTAssertEqual(retainedWidth, window.contentLayoutRect.width, accuracy: 1)

        let fixtures = (0..<13).map { index in
            ConnectedDrive(
                id: .init(volumeUUID: "retained-\(index)", mediaUUID: "retained-media-\(index)",
                          bsdName: "fixture\(index)",
                          mountURL: URL(fileURLWithPath: "/tmp/RetainedDrive-\(index)")),
                name: "Review drive \(index)", availableBytes: 1_000_000,
                totalBytes: 2_000_000, isRemovable: true
            )
        }
        let drives = ConnectedDrivesStore { fixtures }
        defer { drives.stop() }
        let store = SessionStore()
        store.recentFolders = (0..<5).map { URL(fileURLWithPath: "/tmp/RetainedRecent-\($0)") }
        var measured = CGSize.zero
        let host = NSHostingView(rootView: WelcomeView(
            store: store, availableScreenWidth: retainedWidth,
            connectedDrives: drives, onContentSizeChange: { measured = $0 }
        ))
        host.frame = window.contentLayoutRect
        window.contentView?.addSubview(host)
        for _ in 0..<40 where drives.drives.count != fixtures.count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(drives.drives.count, fixtures.count)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertGreaterThan(measured.width, 0)
        XCTAssertLessThanOrEqual(measured.width, retainedWidth,
                                "Drive columns on Back must fit the chosen review width")
        let frameBeforeBack = window.frame
        controller.windowLayout = .welcome
        controller.minimumContentSize = MainWindowLayout.welcome.minimumContentSize(
            measuredWelcome: measured, warningHeight: 0
        )
        controller.apply()
        XCTAssertEqual(window.contentLayoutRect.width, ceil(measured.width), accuracy: 1)
        XCTAssertLessThanOrEqual(window.frame.width, frameBeforeBack.width)
    }

    /// Welcome reports its padded intrinsic content, independent of the
    /// window it sits in; the fitted window follows from that size.
    func testWelcomeMeasuresItsIntrinsicContentForEachSourceMix() async throws {
        let cases: [(name: String, recents: Int, drives: Int, warning: Bool, width: CGFloat)] = [
            ("empty", 0, 0, false, 456), ("recent", 3, 0, false, 456), ("drives", 0, 2, false, 456),
            ("both", 3, 2, false, 644), ("warning", 3, 2, true, 644),
        ]
        for entry in cases {
            let fixture = try SelectionInteractionFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            store.recentFolders = (0..<entry.recents).map { fixture.root.appendingPathComponent("Recent \($0)") }
            if entry.warning {
                store.scanError = "Louppe couldn't open this folder. Check that the drive is connected and try again."
            }
            let mounted = (0..<entry.drives).map { index in
                ConnectedDrive(id: .init(volumeUUID: "measure-\(index)", mediaUUID: nil, bsdName: "measure\(index)",
                                         mountURL: fixture.root.appendingPathComponent("Drive \(index)")),
                               name: "Drive \(index)", availableBytes: 1_000_000, totalBytes: 2_000_000,
                               isRemovable: index == 0)
            }
            let drives = ConnectedDrivesStore { mounted }
            defer { drives.stop() }
            var measured = CGSize.zero
            let host = NSHostingView(rootView: WelcomeView(store: store, availableScreenWidth: 900, connectedDrives: drives,
                                                           onContentSizeChange: { measured = $0 }))
            let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 900, height: 700))
            defer { window.contentView = nil; window.close() }
            for _ in 0..<40 where drives.drives.count != mounted.count {
                try await Task.sleep(for: .milliseconds(10))
            }
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(measured.width, entry.width, accuracy: 0.5, entry.name)
            XCTAssertGreaterThan(measured.height, 200, entry.name)
            let fitted = MainWindowLayout.welcome.minimumContentSize(measuredWelcome: measured, warningHeight: 0)
            print("WELCOME SIZE \(entry.name) measured=\(measured) fitted=\(fitted)")
        }
    }

    /// The window keeps room for the usage-counts panel, so it covers no
    /// folder, and gives it back once the question is answered.
    func testWelcomeReservesRoomForTheUsageCountsPanelUntilAnswered() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.recentFolders = (0..<3).map { fixture.root.appendingPathComponent("Recent \($0)") }
        let drives = ConnectedDrivesStore { [] }
        defer { drives.stop() }
        var measured = CGSize.zero
        let host = NSHostingView(rootView: WelcomeView(store: store, availableScreenWidth: 900, connectedDrives: drives,
                                                       onContentSizeChange: { measured = $0 }))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 456, height: 700))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let plain = measured

        store.usageCounts.prepareForLaunch { false }
        try await SelectionInteractionFixture.settle(host)
        let panel = NSHostingView(rootView: UsageCountsConsentPanel { _ in }).fittingSize
        // 16 above the panel and 24 below it replace Help's 68-point footer.
        XCTAssertEqual(measured.height, plain.height - 68 + 16 + panel.height + 24, accuracy: 1)
        XCTAssertEqual(measured.width, plain.width, accuracy: 0.5)
        // Centered in the narrowest window, it stays clear of Help (28 + 24 points from the edge).
        XCTAssertLessThanOrEqual(panel.width, plain.width - 2 * (24 + 28 + 8))

        store.usageCounts.choose(.dontShare)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(measured.height, plain.height, accuracy: 0.5)
    }

    func testSessionKeepsManualResizeUntilDisplayChanges() throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        controller.windowLayout = .session
        controller.minimumContentSize = MainWindowLayout.session.minimumContentSize
        controller.apply()
        let visible = try XCTUnwrap(window.screen).visibleFrame
        window.setContentSize(CGSize(width: 950, height: 650))
        controller.apply()
        XCTAssertLessThan(window.frame.width, visible.width)

        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification,
            object: NSApplication.shared
        )
        XCTAssertEqual(window.frame.width, visible.width, accuracy: 1)
        XCTAssertEqual(window.frame.height, visible.height, accuracy: 1)
    }

    func testNativeScreenChangeReportsActualDisplayAndFitsAfterReflow() async throws {
        _ = NSApplication.shared
        let orderedScreens = NSScreen.screens.sorted { $0.visibleFrame.width < $1.visibleFrame.width }
        guard let small = orderedScreens.first, let large = orderedScreens.last,
              small.visibleFrame.width < large.visibleFrame.width else {
            throw XCTSkip("Screen transition requires two different display sizes")
        }
        let wide = min(large.visibleFrame.width - 20, small.visibleFrame.width + 100)
        let (window, controller) = makeWindow(minimum: CGSize(width: wide, height: 520))
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: large.visibleFrame.minX + 5, y: large.visibleFrame.minY + 5))
        var reportedWidth: CGFloat?
        controller.onAvailableContentSizeChange = { reportedWidth = $0.width }
        window.setFrameOrigin(CGPoint(x: small.visibleFrame.minX + 5, y: small.visibleFrame.minY + 5))
        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
        for _ in 0..<20 where reportedWidth != small.visibleFrame.width {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reportedWidth, small.visibleFrame.width)
        XCTAssertGreaterThan(window.frame.width, small.visibleFrame.width, "old content minimum stays protected until reflow")
        controller.minimumContentSize = CGSize(width: 961, height: 620)
        controller.apply()
        XCTAssertLessThanOrEqual(window.frame.width, small.visibleFrame.width)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 961)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 620)
    }

    func testScreenParameterChangesRefitOnSameDisplayAndDetachStopsObservation() throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        let screen = try XCTUnwrap(window.screen)
        let oversized = CGSize(
            width: screen.visibleFrame.width + 200,
            height: window.contentMinSize.height
        )
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        window.setContentSize(oversized)
        controller.apply()
        XCTAssertGreaterThan(window.frame.width, screen.visibleFrame.width)

        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification,
            object: NSApplication.shared
        )
        XCTAssertEqual(window.screen, screen, "this notification does not require moving to another display")
        XCTAssertLessThanOrEqual(window.frame.width, screen.visibleFrame.width)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, controller.minimumContentSize.width)

        controller.removeFromSuperview()
        window.setContentSize(oversized)
        let detachedFrame = window.frame
        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification,
            object: NSApplication.shared
        )
        XCTAssertEqual(window.frame, detachedFrame, "detached bridges must stop receiving global screen notifications")
    }

    func testOverflowCapsWelcomeHeightAndIncludesWarningsInScrollDecision() {
        let available = CGSize(width: 900, height: 580)
        let content = CGSize(width: 665, height: 560)
        XCTAssertFalse(MainWindowLayout.welcome.needsVerticalScrolling(
            measuredWelcome: content, warningHeight: 20, availableContentSize: available
        ))
        XCTAssertTrue(MainWindowLayout.welcome.needsVerticalScrolling(
            measuredWelcome: content, warningHeight: 40, availableContentSize: available
        ))
        XCTAssertEqual(MainWindowLayout.welcome.minimumContentSize(
            measuredWelcome: CGSize(width: 665, height: 1_100),
            warningHeight: 40, availableContentSize: available
        ), CGSize(width: 665, height: 580))
        XCTAssertEqual(MainWindowLayout.session.minimumContentSize(
            measuredWelcome: content, warningHeight: 40, availableContentSize: available
        ), CGSize(width: 900, height: 640), "the fallback is confined to the welcome page")
    }

    func testOversizedWelcomeStaysWithinNativeDisplayHeight() throws {
        let (window, controller) = makeWindow()
        defer { window.close() }
        let visible = try XCTUnwrap(window.screen).visibleFrame
        controller.minimumContentSize = CGSize(width: 665, height: visible.height + 500)
        controller.apply()
        XCTAssertLessThanOrEqual(window.frame.height, visible.height)
        XCTAssertLessThanOrEqual(
            window.contentMinSize.height,
            window.contentRect(forFrameRect: visible).height
        )
    }

    func testToolbarChangeReportsNewUsableHeightWithoutChangingScreenWidth() async throws {
        let (window, controller) = makeWindow(toolbar: false)
        defer { window.close() }
        var reports: [CGSize] = []
        controller.onAvailableContentSizeChange = { reports.append($0) }
        controller.apply()
        try await Task.sleep(for: .milliseconds(30))
        let before = try XCTUnwrap(reports.last)
        window.toolbar = NSToolbar(identifier: "LouppeOverflowToolbar")
        window.toolbarStyle = .unified
        window.contentView?.layoutSubtreeIfNeeded()
        controller.apply()
        try await Task.sleep(for: .milliseconds(30))
        let after = try XCTUnwrap(reports.last)
        XCTAssertEqual(after.width, before.width)
        XCTAssertLessThan(after.height, before.height)
    }

    func testOverflowScrollCanReachLastOfThirteenDriveRows() async throws {
        _ = NSApplication.shared
        let fixtures = (0..<13).map { index in
            ConnectedDrive(
                id: .init(volumeUUID: "layout-\(index)", mediaUUID: "layout-media-\(index)",
                          bsdName: "fixture\(index)",
                          mountURL: URL(fileURLWithPath: "/tmp/LayoutDrive-\(index)")),
                name: "Layout drive \(index)", availableBytes: 1_000_000,
                totalBytes: 2_000_000, isRemovable: true
            )
        }
        let drives = ConnectedDrivesStore { fixtures }
        let store = SessionStore()
        store.recentFolders = (0..<5).map { URL(fileURLWithPath: "/tmp/LayoutRecent-\($0)") }
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 665, height: 400),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: WelcomeView(
            store: store, availableScreenWidth: 900,
            connectedDrives: drives, scrollsVertically: true
        ))
        window.contentView = host
        defer { drives.stop(); window.close() }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        for _ in 0..<40 where drives.drives.count != 13 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(drives.drives.count, 13)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        func findScrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(findScrollView).first
        }
        let scroll = try XCTUnwrap(findScrollView(host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.bounds.height, scroll.contentView.bounds.height)
        let bottom = CGRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1)
        document.scrollToVisible(bottom)
        XCTAssertGreaterThanOrEqual(document.visibleRect.maxY, document.bounds.maxY - 1)
    }

    private func makeWindow(
        minimum: CGSize = MainWindowLayout.welcome.minimumContentSize,
        toolbar: Bool = true
    ) -> (NSWindow, WindowContentLayout.Configurator) {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 520, height: 520),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        if toolbar {
            window.toolbar = NSToolbar(identifier: "LouppeLayoutTests")
            window.toolbarStyle = .unified
        }
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content
        let controller = WindowContentLayout.Configurator(frame: content.bounds)
        controller.windowLayout = .welcome
        controller.minimumContentSize = minimum
        controller.autoresizingMask = [.width, .height]
        content.addSubview(controller)
        controller.apply()
        return (window, controller)
    }

    // Welcome preserves its intrinsic minimum until the display requires the
    // documented scroll fallback. Hosted runners can have only 608 usable points.
    private func fittingWelcomeHeight(_ required: CGFloat, in window: NSWindow) -> CGFloat {
        guard let screen = window.screen else {
            XCTFail("window needs a screen")
            return required
        }
        let available = window.contentRect(forFrameRect: screen.visibleFrame).height
            - nativeCoveredHeight(window)
        return min(required, available)
    }

    private func nativeCoveredHeight(_ window: NSWindow) -> CGFloat {
        window.contentRect(forFrameRect: window.frame).height - window.contentLayoutRect.height
    }
}
