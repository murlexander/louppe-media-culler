import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Every job's progress panel has Clean Up's layout and size: centered
/// headline, bar with a stop ✕ beside it when the job can be stopped, count
/// and notes. Checks before a job starts are inline rows in its setup sheet.
/// Real clicks and keys reach the production views in offscreen windows.
@MainActor
final class OperationProgressPanelTests: XCTestCase {
    private func attribute(_ name: String, of object: NSObject) -> Any? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil
    }

    private func role(_ object: NSObject) -> String? { attribute("accessibilityRole", of: object) as? String }

    private func frame(_ object: NSObject) throws -> CGRect {
        try XCTUnwrap(attribute("accessibilityFrame", of: object) as? NSValue).rectValue
    }

    private func element(_ label: String, role expected: NSAccessibility.Role, in host: NSView) -> NSObject? {
        SelectionInteractionFixture.elements(host).first {
            SelectionInteractionFixture.label($0) == label && role($0) == expected.rawValue
        }
    }

    private let panelWidth = FloatingStatusPanelMetrics.outerWidth

    private func mount(_ view: some View, width: CGFloat = FloatingStatusPanelMetrics.outerWidth,
                       direction: LayoutDirection = .leftToRight) async throws -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view
            .environment(\.layoutDirection, direction)
            .environment(\.accessibilityEnabled, true)))
        let size = CGSize(width: width, height: max(host.fittingSize.height, 60))
        let window = SheetHidingWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
        try await SelectionInteractionFixture.settle(host)
        return (host, window)
    }

    /// The "Stop copying?" dialog is a sheet, which AppKit would place on a
    /// display for an offscreen window: keep it transparent and click-through.
    private final class SheetHidingWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginSheet(sheetWindow, completionHandler: handler)
        }
        override func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginCriticalSheet(sheetWindow, completionHandler: handler)
        }
    }

    private func pressEscape(_ host: NSView, window: NSWindow) throws -> Bool {
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        return host.performKeyEquivalent(with: escape)
    }

    /// Clicks at a window point, then closes the Stop request it made (the
    /// dialog itself is RootView's, `ExportPanelHandoffTests`).
    private func clickRequestsStop(_ point: CGPoint, exporter: ExportManager, host: NSView,
                                   window: NSWindow) async throws -> Bool {
        try SelectionInteractionFixture.click(point, window: window)
        try await SelectionInteractionFixture.settle(host)
        let asked = exporter.isCopyStopConfirmationPresented
        exporter.dismissCopyStopConfirmation()
        return asked
    }

    /// The panel the store derives for a running Copy or Move.
    private func exportPanel(_ exporter: ExportManager) -> ProgressPanel {
        guard case .working(let mode, let completed, let total) = exporter.state else { fatalError("not working") }
        return ProgressPanel(state: .export(
            mode: mode, completedBytes: completed, totalBytes: total, isPhotos: false, photosOriginalProgress: 0,
            isStopping: exporter.isCancellingCopy, isConfirmingStop: exporter.isCopyStopConfirmationPresented,
            requestStop: exporter.requestCopyStopConfirmation))
    }

    /// The ✕ sits at the trailing end of the bar, on its row, in both directions.
    func testCopyStopSitsAtTheTrailingEndOfTheBarAndAsksFirst() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let exporter = ExportManager()
            exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
            let (host, window) = try await mount(exportPanel(exporter), direction: direction)
            defer { window.contentView = nil; window.close() }
            let stop = try XCTUnwrap(element(L10n.text("Stop Copying…"), role: .button, in: host), "\(direction)")
            let bar = try XCTUnwrap(element(L10n.text("Copying media"), role: .progressIndicator, in: host), "\(direction)")
            let stopFrame = try frame(stop), barFrame = try frame(bar)
            XCTAssertEqual(stopFrame.midY, barFrame.midY, accuracy: 3, "\(direction): on the bar's row")
            if direction == .leftToRight {
                XCTAssertGreaterThan(stopFrame.minX, barFrame.maxX, "The ✕ trails the bar")
            } else {
                XCTAssertLessThan(stopFrame.maxX, barFrame.minX, "The ✕ trails the bar in RTL")
            }
            // The panel's metrics: the bar starts at the 18-point padding and
            // the ✕'s 24-point bezel ends at it.
            let hostFrame = host.window!.convertToScreen(host.convert(host.bounds, to: nil))
            XCTAssertEqual(hostFrame.width, panelWidth, accuracy: 0.5, "\(direction): the panel's width")
            let bezelInset = (RoundCloseButton.hitTarget - RoundAccessoryButton.diameter) / 2
            let padding = FloatingStatusPanelMetrics.padding
            if direction == .leftToRight {
                XCTAssertEqual(barFrame.minX - hostFrame.minX, padding, accuracy: 1, "\(direction): bar at the padding")
                XCTAssertEqual(hostFrame.maxX - stopFrame.maxX, padding - bezelInset, accuracy: 1, "\(direction): ✕ at the padding")
            } else {
                XCTAssertEqual(hostFrame.maxX - barFrame.maxX, padding, accuracy: 1, "\(direction): bar at the padding")
                XCTAssertEqual(stopFrame.minX - hostFrame.minX, padding - bezelInset, accuracy: 1, "\(direction): ✕ at the padding")
            }
            XCTAssertEqual(attribute("accessibilityHelp", of: stop) as? String, L10n.text("Stop Copying…"))
            // The accessibility frame is the 36-point hit square around the
            // 24-point bezel; it clears the bar and the headline.
            XCTAssertEqual(stopFrame.width, RoundCloseButton.hitTarget, accuracy: 1)
            let hitSquare = stopFrame
            XCTAssertFalse(hitSquare.intersects(barFrame), "\(direction): hit area clears the bar")
            let heading = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                role($0) == "AXHeading" || (attribute("accessibilityValue", of: $0) as? String == L10n.text("Copying media…"))
            }, "\(direction): headline")
            XCTAssertFalse(hitSquare.intersects(try frame(heading)), "\(direction): hit area clears the headline")
            XCTAssertEqual(try frame(heading).midX, hostFrame.midX, accuracy: 1, "\(direction): the headline is centered")
            if #available(macOS 26.0, *) {
                XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
                    role($0) == "AXHeading" && [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String]
                        .contains(L10n.text("Copying media…"))
                }, "\(direction): the headline is the panel's VoiceOver heading")
            }
            // The bezel's centre, then each side of the 36-point square
            // outside the 24-point bezel (3 points in from its edge).
            let square = window.convertFromScreen(stopFrame)
            for (point, place) in [(CGPoint(x: square.midX, y: square.midY), "centre"),
                                   (CGPoint(x: square.maxX - 3, y: square.midY), "right"),
                                   (CGPoint(x: square.minX + 3, y: square.midY), "left"),
                                   (CGPoint(x: square.midX, y: square.maxY - 3), "top"),
                                   (CGPoint(x: square.midX, y: square.minY + 3), "bottom")] {
                let asked = try await clickRequestsStop(point, exporter: exporter, host: host, window: window)
                XCTAssertTrue(asked, "\(direction) \(place): asks Stop copying? first")
            }
        }
    }

    /// VoiceOver lands on Copy's enabled ✕ when the panel mounts, as it did
    /// in the sheet; Stopping… and Move leave it on the panel. Focus is set
    /// once, on mount, so progress ticks never move it.
    func testCopysEnabledStopTakesVoiceOverFocusOnMount() {
        func state(_ mode: ExportMode, stopping: Bool) -> ProgressPanelState {
            .export(mode: mode, completedBytes: 1, totalBytes: 10, isPhotos: false, photosOriginalProgress: 0,
                    isStopping: stopping, isConfirmingStop: false, requestStop: {})
        }
        XCTAssertEqual(state(.copy, stopping: false).stop?.focusesOnAppear, true)
        XCTAssertEqual(state(.copy, stopping: true).stop?.focusesOnAppear, false)
        XCTAssertNil(state(.move, stopping: false).stop)
        XCTAssertNotEqual(ProgressPanelState.cleanUp(CleanUpProgress(action: .movingToTrash, done: 1, total: 4))
            .stop?.focusesOnAppear, true, "Other panels keep focus on the panel")
    }

    func testStoppingCopyShowsADisabledStopAndTheStoppingHeadline() async throws {
        let exporter = ExportManager()
        exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
        exporter.setCancellingCopyForTesting()
        let (host, window) = try await mount(exportPanel(exporter))
        defer { window.contentView = nil; window.close() }
        let stop = try XCTUnwrap(element(L10n.text("Stopping…"), role: .button, in: host))
        XCTAssertEqual(attribute("isAccessibilityEnabled", of: stop) as? Bool, false)
        XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
            [attribute("accessibilityValue", of: $0) as? String, SelectionInteractionFixture.label($0)].contains(L10n.text("Stopping…"))
                && [NSAccessibility.Role.staticText.rawValue, "AXHeading"].contains(role($0))
        }, "The headline says Stopping…")
        XCTAssertNil(element(L10n.text("Stop Copying…"), role: .button, in: host))
    }

    /// Move, Rename and Organize can't be stopped: no ✕ and no other button.
    func testStepsThatCantStopHaveNoButtons() async throws {
        let exporter = ExportManager()
        exporter.state = .working(mode: .move, completedBytes: 42_000_000, totalBytes: 100_000_000)
        let progress = SourceOrganizationProgress(action: .organizing, done: 4, total: 10)
        let views: [(String, AnyView)] = [
            ("Move", AnyView(exportPanel(exporter))),
            ("Rename", AnyView(ProgressPanel(state: .sourceOperation(.rename, progress)))),
            ("Organize", AnyView(ProgressPanel(state: .sourceOperation(.organization, progress)))),
        ]
        for (name, view) in views {
            XCTAssertEqual(NSHostingView(rootView: view).fittingSize.width, panelWidth, accuracy: 0.5, "\(name) has the panel's width")
            let (host, window) = try await mount(view)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
            XCTAssertTrue(buttons.isEmpty, "\(name) has no stop: \(buttons.compactMap(SelectionInteractionFixture.label))")
            let bar = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                role($0) == NSAccessibility.Role.progressIndicator.rawValue
            }, "\(name) keeps its bar")
            // Without a ✕ the bar spans the panel's content width, as Clean Up's does.
            XCTAssertEqual(try frame(bar).width, FloatingStatusPanelMetrics.width, accuracy: 1, "\(name)")
        }
    }

    /// Checks before any file changes are inline rows in the setup sheet:
    /// a spinner and what it checks, with Cancel or Stop in Cancel's place
    /// and the primary action disabled. Escape runs it and the setup returns.
    func testChecksBeforeAJobAreInlineRowsInTheSetup() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let steps: [(ExportManager.State, String, String)] = [
            (.validatingDestination(.copy), L10n.text("Cancel"), L10n.text("Checking folder…")),
            (.preparingXMP(.copy), L10n.text("Stop Checking"), L10n.text("Checking XMP sidecars…")),
            (.preparingMultiDestination, L10n.text("Cancel"), L10n.text("Checking routing copy plan…")),
        ]
        for (state, stopTitle, status) in steps {
            let exporter = ExportManager()
            exporter.state = state
            let (host, window) = try await mount(ExportView(store: store, exporter: exporter), width: 640)
            defer { window.contentView = nil; window.close() }
            XCTAssertNotNil(element(stopTitle, role: .button, in: host), "\(state)")
            XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
                [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String].contains(status)
            }, "\(state): its status shows inline")
            XCTAssertNil(element(L10n.text("Copying media"), role: .progressIndicator, in: host), "\(state): no progress card")
            XCTAssertTrue(try pressEscape(host, window: window), "\(state): Escape")
            XCTAssertEqual(exporter.state, .summary, "\(state) cancels on Escape")
        }
    }

    /// One rule: Escape runs every progress ✕. Copy's still asks first.
    func testEscapeRunsEveryStop() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)

        let exporter = ExportManager()
        exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
        do {
            let (host, window) = try await mount(exportPanel(exporter))
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window), "Copy: Escape")
            XCTAssertTrue(exporter.isCopyStopConfirmationPresented, "Copy asks Stop copying? first")
            if case .working = exporter.state {} else { XCTFail("Copy keeps running until confirmed") }
        }
        // While that dialog is open, Escape is the dialog's, not the ✕'s.
        do {
            let (host, window) = try await mount(exportPanel(exporter))
            defer { window.contentView = nil; window.close() }
            XCTAssertFalse(try pressEscape(host, window: window), "The ✕ has no Escape while the dialog asks")
            exporter.dismissCopyStopConfirmation()
        }

        // Checking sidecars is an inline row in the setup; writing them is a panel.
        for state in [XMPPublicationLifecycleState.preflighting(done: 2, total: 10), .preflighting(done: 0, total: 0)] {
            store.presentXMPPublicationForTesting(state)
            let (host, window) = try await mount(ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP),
                                                 width: 640)
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window), "\(state): Escape")
            XCTAssertEqual(store.xmpPublicationState, .cancelling, "\(state) stops on Escape")
        }
        store.presentXMPPublicationForTesting(.idle)
        var stops = 0
        let writing = try XCTUnwrap(ProgressPanelState.xmp(.publishing(done: 4, total: 10)) { stops += 1 })
        do {
            let (host, window) = try await mount(ProgressPanel(state: writing))
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window))
            XCTAssertEqual(stops, 1, "Writing sidecars stops on Escape")
        }

        var cancels = 0
        let (host, window) = try await mount(ProgressPanel(state: .album(
            message: "Adding…", completed: 4, total: 10, cancelling: false) { cancels += 1 }))
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(try pressEscape(host, window: window))
        XCTAssertEqual(cancels, 1, "Add to Album's panel cancels on Escape")
    }

    /// Until the planner reports a total, checking shows no "0 of 0" count;
    /// writing shows a moving bar until the worker knows its total.
    func testMetadataXMPHasNoCountUntilItKnowsItsTotal() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let zero = L10n.plural("%@ of %lld sidecar families", 0, arguments: [L10n.number(0)])
        store.presentXMPPublicationForTesting(.preflighting(done: 0, total: 0))
        defer { store.presentXMPPublicationForTesting(.idle) }
        let (host, window) = try await mount(ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP),
                                             width: 640)
        defer { window.contentView = nil; window.close() }
        XCTAssertFalse(SelectionInteractionFixture.elements(host).contains {
            [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String].contains(zero)
        }, "No 0 of 0 count")
        XCTAssertNotNil(element(L10n.text("Stop Checking"), role: .button, in: host))
        let writing = try XCTUnwrap(ProgressPanelState.xmp(.publishing(done: 0, total: 0)) {})
        guard case .indeterminate = writing.progress else { return XCTFail("A moving bar until the total is known") }
    }

    /// Apple Photos opening reports in the progress panel with Cancel; Add
    /// to Album's first read is an inline row in its setup sheet, whose
    /// Cancel (and Escape) closes it.
    func testPhotosOpeningIsAPanelAndAlbumReadingIsInline() async throws {
        for progress in [nil, PhotosBatchProgress(completed: 12, total: 100, downloadFraction: 0.4)] {
            var cancels = 0
            let panel = ProgressPanel(state: .photosOpening(progress) { cancels += 1 })
            let fitting = NSHostingView(rootView: panel).fittingSize
            XCTAssertEqual(fitting.width, panelWidth, accuracy: 0.5, "\(String(describing: progress))")
            XCTAssertLessThan(fitting.height, 200, "\(String(describing: progress))")
            let (host, window) = try await mount(panel)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
                .compactMap(SelectionInteractionFixture.label)
            XCTAssertEqual(buttons, [L10n.text("Cancel")])
            XCTAssertTrue(try pressEscape(host, window: window))
            XCTAssertEqual(cancels, 1, "Escape cancels the opening")
        }

        let model = PhotosOrganizationReviewModel(phase: .loading)
        var dismissed = 0
        let albums = PhotosOrganizationView(model: model, onConfirm: { _ in }, onDismiss: { dismissed += 1 }, onReload: {})
        XCTAssertEqual(NSHostingView(rootView: albums).fittingSize.width, 560, accuracy: 0.5, "The setup sheet's width")
        let (host, window) = try await mount(albums, width: 560)
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
            [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String]
                .contains(L10n.text("Reading Photos albums and folders…"))
        }, "Reading shows inline")
        XCTAssertNil(element(L10n.text("Album update progress"), role: .progressIndicator, in: host), "No progress card")
        XCTAssertTrue(try pressEscape(host, window: window))
        XCTAssertEqual(dismissed, 1, "Escape cancels, as before")
    }

    func testMetadataXMPWritingIsACompactPanelWithItsStop() async throws {
        let cases: [(XMPPublicationLifecycleState, String?)] = [
            (.publishing(done: 4, total: 10), L10n.text("Stop Writing")),
            (.cancelling, nil),
        ]
        for (state, stopTitle) in cases {
            let panel = ProgressPanel(state: try XCTUnwrap(ProgressPanelState.xmp(state) {}))
            let fitting = NSHostingView(rootView: panel).fittingSize
            XCTAssertEqual(fitting.width, panelWidth, accuracy: 0.5, "\(state) has the panel's width")
            XCTAssertLessThan(fitting.height, 160, "\(state) hugs its content")
            let (host, window) = try await mount(panel)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
                .compactMap(SelectionInteractionFixture.label)
            XCTAssertEqual(buttons, stopTitle.map { [$0] } ?? [], "\(state)")
        }
        XCTAssertNil(ProgressPanelState.xmp(.preflighting(done: 1, total: 2)) {}, "Checking is never a panel")
    }

    func testPhotosAlbumProgressCancelsFromItsStop() async throws {
        var cancels = 0
        let panel = ProgressPanel(state: .album(message: "Adding to Album…", completed: 4, total: 10,
                                                cancelling: false) { cancels += 1 })
        let fitting = NSHostingView(rootView: panel).fittingSize
        XCTAssertEqual(fitting.width, panelWidth, accuracy: 0.5)
        XCTAssertLessThan(fitting.height, 220)
        let (host, window) = try await mount(panel)
        defer { window.contentView = nil; window.close() }
        if #available(macOS 26.0, *) {
            // The headline is the one heading.
            let headings = SelectionInteractionFixture.elements(host).filter { role($0) == "AXHeading" }
                .map { [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? "" }
            XCTAssertEqual(headings, ["Adding to Album…"])
        }
        try SelectionInteractionFixture.clickControl(L10n.text("Cancel"), in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(cancels, 1)

        let (cancelling, cancellingWindow) = try await mount(ProgressPanel(state: .album(
            message: "Adding to Album…", completed: 4, total: 10, cancelling: true) { cancels += 1 }))
        defer { cancellingWindow.contentView = nil; cancellingWindow.close() }
        let stopping = try XCTUnwrap(element(L10n.text("Cancelling…"), role: .button, in: cancelling))
        XCTAssertEqual(attribute("isAccessibilityEnabled", of: stopping) as? Bool, false)
    }

    /// Every job's panel is Clean Up's: the same width, and the same
    /// headline and bar position for the same content.
    func testEveryPanelMatchesCleanUpsLayout() async throws {
        let title = CleanUpProgress(action: .movingToTrash, done: 4, total: 10).title
        let panel = ProgressPanel(state: .cleanUp(CleanUpProgress(action: .movingToTrash, done: 4, total: 10)))
        let width = NSHostingView(rootView: panel).fittingSize.width
        XCTAssertEqual(width, panelWidth, accuracy: 0.5)
        let move = ExportManager()
        move.state = .working(mode: .move, completedBytes: 4, totalBytes: 10)
        let others: [(String, ProgressPanel)] = [
            ("Move", exportPanel(move)),
            ("XMP", ProgressPanel(state: try XCTUnwrap(ProgressPanelState.xmp(.cancelling) {}))),
            ("Rename", ProgressPanel(state: .sourceOperation(.rename, .init(action: .organizing, done: 4, total: 10)))),
        ]
        for (name, other) in others {
            XCTAssertEqual(NSHostingView(rootView: other).fittingSize.width, width, accuracy: 0.5, name)
        }

        func headline(_ view: some View, _ text: String) async throws -> CGRect {
            let (host, window) = try await mount(view)
            defer { window.contentView = nil; window.close() }
            let hostFrame = host.window!.convertToScreen(host.convert(host.bounds, to: nil))
            let heading = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String].contains(text)
                    && [NSAccessibility.Role.staticText.rawValue, "AXHeading"].contains(role($0))
            })
            // Distance from the panel's top edge (screen coordinates rise upward).
            let frame = try frame(heading)
            return CGRect(x: frame.minX - hostFrame.minX, y: hostFrame.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        }
        let cleanUp = try await headline(panel, title)
        let moving = try await headline(exportPanel(move), L10n.text("Moving media…"))
        XCTAssertEqual(cleanUp.minY, moving.minY, accuracy: 0.5, "The headline sits at the same top inset")
    }

    /// The panel's Close and every progress ✕ are one component, and every
    /// job's panel one content view.
    func testCloseAndStopShareOneButton() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let panel = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/SessionStatusPanel.swift"), encoding: .utf8)
        XCTAssertTrue(panel.contains("RoundCloseButton(title: L10n.text(\"Close\")"))
        let content = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/OperationProgressContent.swift"), encoding: .utf8)
        XCTAssertTrue(content.contains("RoundCloseButton(title: stop.title"))
        XCTAssertFalse(content.contains("struct OperationProgressSheet"), "No progress in sheets")
        let host = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/ProgressPanelHost.swift"), encoding: .utf8)
        let panelView = try XCTUnwrap(host.range(of: "struct ProgressPanel: View"))
        XCTAssertTrue(host[panelView.lowerBound...].prefix(500).contains("OperationProgressContent("))
    }
}
