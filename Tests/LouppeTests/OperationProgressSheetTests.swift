import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Every progress step has Clean Up's panel layout and size: centered
/// headline, bar with a stop ✕ beside it when the step can be stopped, count
/// and notes. Real clicks and keys reach the production views in offscreen
/// windows.
@MainActor
final class OperationProgressSheetTests: XCTestCase {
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

    /// Clicks at a window point, then asks for and closes the Stop dialog.
    private func clickRequestsStop(_ point: CGPoint, exporter: ExportManager, host: NSView,
                                   window: NSWindow) async throws -> Bool {
        try SelectionInteractionFixture.click(point, window: window)
        try await SelectionInteractionFixture.settle(host)
        let asked = exporter.isCopyStopConfirmationPresented
        if let dialog = window.attachedSheet { XCTAssertEqual(dialog.alphaValue, 0, "The dialog stays invisible") }
        exporter.dismissCopyStopConfirmation()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while window.attachedSheet != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(window.attachedSheet)
        return asked
    }

    /// The ✕ sits at the trailing end of the bar, on its row, in both directions.
    func testCopyStopSitsAtTheTrailingEndOfTheBarAndAsksFirst() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let exporter = ExportManager()
            exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
            let (host, window) = try await mount(ExportView(store: store, exporter: exporter), direction: direction)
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
                }, "\(direction): the headline is the sheet's VoiceOver heading")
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
                XCTAssertTrue(asked, "\(direction) \(place): the same Stop copying? dialog")
            }
        }
    }

    func testStoppingCopyShowsADisabledStopAndTheStoppingHeadline() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let exporter = ExportManager()
        exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
        exporter.setCancellingCopyForTesting()
        let (host, window) = try await mount(ExportView(store: store, exporter: exporter))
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
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let exporter = ExportManager()
        exporter.state = .working(mode: .move, completedBytes: 42_000_000, totalBytes: 100_000_000)
        let progress = SourceOrganizationProgress(action: .organizing, done: 4, total: 10)
        let views: [(String, AnyView)] = [
            ("Move", AnyView(ExportView(store: store, exporter: exporter))),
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

    /// Steps without a known total show a moving bar where the filling bar
    /// goes, with the ✕ beside it; Escape runs it like every progress ✕.
    func testIndeterminateStepsShowABarWithTheStopBesideIt() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let steps: [(ExportManager.State, String, String)] = [
            (.validatingDestination(.copy), L10n.text("Cancel"), L10n.text("Checking folder…")),
            (.preparingXMP(.copy), L10n.text("Stop Checking"), L10n.text("Checking XMP sidecars")),
            (.preparingMultiDestination, L10n.text("Cancel"), L10n.text("Checking routing copy plan")),
        ]
        for (state, stopTitle, spinnerLabel) in steps {
            let exporter = ExportManager()
            exporter.state = state
            let (host, window) = try await mount(ExportView(store: store, exporter: exporter))
            defer { window.contentView = nil; window.close() }
            let stop = try XCTUnwrap(element(stopTitle, role: .button, in: host), "\(state)")
            let spinner = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                SelectionInteractionFixture.label($0) == spinnerLabel
                    && [NSAccessibility.Role.progressIndicator.rawValue, NSAccessibility.Role.busyIndicator.rawValue].contains(role($0))
            }, "\(state)")
            let stopFrame = try frame(stop), spinnerFrame = try frame(spinner)
            XCTAssertEqual(stopFrame.midY, spinnerFrame.midY, accuracy: 4, "\(state): one row")
            let hostFrame = host.window!.convertToScreen(host.convert(host.bounds, to: nil))
            XCTAssertEqual(hostFrame.width, panelWidth, accuracy: 0.5, "\(state): the panel's width")
            // A bar from the padding to the ✕, not a spinner.
            let spacing = FloatingStatusPanelMetrics.spacing, padding = FloatingStatusPanelMetrics.padding
            XCTAssertEqual(spinnerFrame.minX - hostFrame.minX, padding, accuracy: 1, "\(state): bar at the padding")
            XCTAssertEqual(spinnerFrame.width, FloatingStatusPanelMetrics.width - spacing - RoundAccessoryButton.diameter,
                           accuracy: 1, "\(state): the bar fills the row up to the ✕")
            // The 24-point bezel ends at the padding; its hit square reaches 6 further.
            XCTAssertEqual(hostFrame.maxX - stopFrame.maxX, padding - (RoundCloseButton.hitTarget - RoundAccessoryButton.diameter) / 2,
                           accuracy: 2, "\(state): at the trailing padding")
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
            let (host, window) = try await mount(ExportView(store: store, exporter: exporter))
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window), "Copy: Escape")
            try await SelectionInteractionFixture.settle(host)
            XCTAssertTrue(exporter.isCopyStopConfirmationPresented, "Copy asks Stop copying? first")
            if case .working = exporter.state {} else { XCTFail("Copy keeps running until confirmed") }
            if let dialog = window.attachedSheet { XCTAssertEqual(dialog.alphaValue, 0, "The dialog stays invisible") }
            exporter.dismissCopyStopConfirmation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while window.attachedSheet != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNil(window.attachedSheet)
        }

        for state in [XMPPublicationLifecycleState.preflighting(done: 2, total: 10), .preflighting(done: 0, total: 0),
                      .publishing(done: 4, total: 10)] {
            store.presentXMPPublicationForTesting(state)
            let (host, window) = try await mount(ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP))
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window), "\(state): Escape")
            XCTAssertEqual(store.xmpPublicationState, .cancelling, "\(state) stops on Escape")
        }
        store.presentXMPPublicationForTesting(.idle)

        var cancels = 0
        let (host, window) = try await mount(ProgressPanel(state: .album(
            message: "Adding…", completed: 4, total: 10, cancelling: false) { cancels += 1 }))
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(try pressEscape(host, window: window))
        XCTAssertEqual(cancels, 1, "Add to Album's panel cancels on Escape")
    }

    /// Until the planner reports a total, checking shows a moving bar, not "0 of 0".
    func testMetadataXMPCheckingHasNoCountUntilItKnowsItsTotal() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.presentXMPPublicationForTesting(.preflighting(done: 0, total: 0))
        defer { store.presentXMPPublicationForTesting(.idle) }
        let (host, window) = try await mount(ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP))
        defer { window.contentView = nil; window.close() }
        XCTAssertFalse(SelectionInteractionFixture.elements(host).contains { attribute("accessibilityValue", of: $0) as? String
            == L10n.plural("%@ of %lld sidecar families", 0, arguments: [L10n.number(0)]) }, "No 0 of 0 count")
        XCTAssertNotNil(element(L10n.text("Stop Checking"), role: .button, in: host))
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

    func testMetadataXMPProgressIsCompactWithItsStop() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let cases: [(XMPPublicationLifecycleState, String?)] = [
            (.preflighting(done: 2, total: 10), L10n.text("Stop Checking")),
            (.publishing(done: 4, total: 10), L10n.text("Stop Writing")),
            (.cancelling, nil),
        ]
        for (state, stopTitle) in cases {
            store.presentXMPPublicationForTesting(state)
            let host = NSHostingView(rootView: ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP)
                .environment(\.accessibilityEnabled, true))
            XCTAssertEqual(host.fittingSize.width, panelWidth, accuracy: 0.5, "\(state) has the panel's width")
            XCTAssertLessThan(host.fittingSize.height, 160, "\(state) hugs its content")
            let window = SelectionInteractionFixture.mount(host, size: host.fittingSize)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
                .compactMap(SelectionInteractionFixture.label)
            XCTAssertEqual(buttons, stopTitle.map { [$0] } ?? [], "\(state)")
        }
        store.presentXMPPublicationForTesting(.idle)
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

    /// A sheet's progress step and Clean Up's panel are one layout: the same
    /// size for the same content, with the headline and bar in the same place.
    func testSheetProgressMatchesCleanUpsPanel() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let title = CleanUpProgress(action: .movingToTrash, done: 4, total: 10).title
        let count = L10n.plural("%@ of %lld files", 10, arguments: [L10n.number(4)])
        let panel = ProgressPanel(state: .cleanUp(CleanUpProgress(action: .movingToTrash, done: 4, total: 10)))
        let sheet = OperationProgressSheet(headline: title,
            progress: .determinate(value: 4, total: 10, summary: count), accessibilityLabel: title)
        XCTAssertEqual(NSHostingView(rootView: sheet).fittingSize, NSHostingView(rootView: panel).fittingSize,
                       "Same content, same size")

        func layout(_ view: some View) async throws -> (headline: CGRect, bar: CGRect) {
            let (host, window) = try await mount(view)
            defer { window.contentView = nil; window.close() }
            let hostFrame = host.window!.convertToScreen(host.convert(host.bounds, to: nil))
            let heading = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String].contains(title)
                    && [NSAccessibility.Role.staticText.rawValue, "AXHeading"].contains(role($0))
            })
            let bar = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                role($0) == NSAccessibility.Role.progressIndicator.rawValue
            })
            return (try frame(heading).offsetBy(dx: -hostFrame.minX, dy: -hostFrame.minY),
                    try frame(bar).offsetBy(dx: -hostFrame.minX, dy: -hostFrame.minY))
        }
        let inPanel = try await layout(panel), inSheet = try await layout(sheet)
        for (a, b, what) in [(inPanel.headline, inSheet.headline, "headline"), (inPanel.bar, inSheet.bar, "bar")] {
            XCTAssertEqual(a.minX, b.minX, accuracy: 0.5, what)
            XCTAssertEqual(a.minY, b.minY, accuracy: 0.5, what)
            XCTAssertEqual(a.width, b.width, accuracy: 0.5, what)
            XCTAssertEqual(a.height, b.height, accuracy: 0.5, what)
        }

        // The production Rename panel: the same width, headline and bar, plus its note.
        let rename = NSHostingView(rootView: ProgressPanel(
            state: .sourceOperation(.rename, .init(action: .organizing, done: 4, total: 10)))).fittingSize
        XCTAssertEqual(rename.width, NSHostingView(rootView: panel).fittingSize.width, accuracy: 0.5)
        XCTAssertGreaterThan(rename.height, NSHostingView(rootView: panel).fittingSize.height, "Rename adds its keep-open note")
    }

    /// The panel's Close and every progress ✕ are one component, and Clean
    /// Up's panel and the sheets' progress steps one content view.
    func testCloseAndStopShareOneButton() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let panel = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/SessionStatusPanel.swift"), encoding: .utf8)
        XCTAssertTrue(panel.contains("RoundCloseButton(title: L10n.text(\"Close\")"))
        let sheet = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/OperationProgressSheet.swift"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("RoundCloseButton(title: stop.title"))
        XCTAssertTrue(sheet.contains("OperationProgressContent(headline: headline"))
        let host = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/ProgressPanelHost.swift"), encoding: .utf8)
        let panelView = try XCTUnwrap(host.range(of: "struct ProgressPanel: View"))
        XCTAssertTrue(host[panelView.lowerBound...].prefix(500).contains("OperationProgressContent("))
    }
}
