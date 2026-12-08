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

    private let panelWidth = FloatingStatusPanelMetrics.width + 2 * FloatingStatusPanelMetrics.padding

    private func mount(_ view: some View, width: CGFloat = FloatingStatusPanelMetrics.width + 2 * FloatingStatusPanelMetrics.padding,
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

    /// Every job's panel has Clean Up's width and at most one ✕. Escape runs
    /// an enabled ✕; Copy's asks "Stop copying?" first and leaves Escape to
    /// that dialog while it asks. Steps that can't stop have no button.
    func testEachPanelsStopAndEscape() async throws {
        var stops = 0
        let stop = { stops += 1 }
        let copy = ExportManager(), move = ExportManager()
        copy.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
        move.state = .working(mode: .move, completedBytes: 42_000_000, totalBytes: 100_000_000)
        let organizing = SourceOrganizationProgress(action: .organizing, done: 4, total: 10)
        let stoppingCopy = ProgressPanelState.export(
            mode: .copy, completedBytes: 1, totalBytes: 10, isPhotos: false, photosOriginalProgress: 0,
            isStopping: true, isConfirmingStop: false, requestStop: stop)
        // (name, panel, its ✕ and whether Escape runs it)
        let cases: [(String, ProgressPanelState, String?, Bool)] = [
            ("Stopping Copy", stoppingCopy, L10n.text("Stopping…"), false),
            ("Move", exportPanel(move).state, nil, false),
            ("Rename", .sourceOperation(.rename, organizing), nil, false),
            ("Organize", .sourceOperation(.organization, organizing), nil, false),
            ("XMP", try XCTUnwrap(ProgressPanelState.xmp(.publishing(done: 4, total: 10), stop: stop)), L10n.text("Stop Writing"), true),
            ("XMP stopping", try XCTUnwrap(ProgressPanelState.xmp(.cancelling, stop: stop)), nil, false),
            ("Album", .album(message: "Adding…", completed: 4, total: 10, cancelling: false, cancel: stop), L10n.text("Cancel"), true),
            ("Album cancelling", .album(message: "Adding…", completed: 4, total: 10, cancelling: true, cancel: stop),
             L10n.text("Cancelling…"), false),
            ("Photos saving", .photosOpening(nil, cancel: stop), L10n.text("Cancel"), true),
            ("Photos preparing", .photosOpening(PhotosBatchProgress(completed: 12, total: 100, downloadFraction: 0.4), cancel: stop),
             L10n.text("Cancel"), true),
        ]
        for (name, state, stopTitle, escapes) in cases {
            let panel = ProgressPanel(state: state)
            let fitting = NSHostingView(rootView: panel).fittingSize
            XCTAssertEqual(fitting.width, panelWidth, accuracy: 0.5, "\(name) has the panel's width")
            XCTAssertLessThan(fitting.height, 220, "\(name) hugs its content")
            let (host, window) = try await mount(panel)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
            XCTAssertEqual(buttons.compactMap(SelectionInteractionFixture.label), stopTitle.map { [$0] } ?? [], name)
            if let button = buttons.first {
                XCTAssertEqual(attribute("isAccessibilityEnabled", of: button) as? Bool, escapes, "\(name): enabled")
            } else if case .determinate = state.progress {
                // Without a ✕ the bar spans the panel's content width, as Clean Up's does.
                let bar = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
                    role($0) == NSAccessibility.Role.progressIndicator.rawValue
                }, "\(name) keeps its bar")
                XCTAssertEqual(try frame(bar).width, FloatingStatusPanelMetrics.width, accuracy: 1, name)
            }
            let before = stops
            _ = try pressEscape(host, window: window)
            XCTAssertEqual(stops, before + (escapes ? 1 : 0), "\(name): Escape")
        }

        // Copy's ✕ asks first, and the dialog then owns Escape.
        do {
            let (host, window) = try await mount(exportPanel(copy))
            defer { window.contentView = nil; window.close() }
            XCTAssertTrue(try pressEscape(host, window: window), "Copy: Escape")
            XCTAssertTrue(copy.isCopyStopConfirmationPresented, "Copy asks Stop copying? first")
            if case .working = copy.state {} else { XCTFail("Copy keeps running until confirmed") }
        }
        let (host, window) = try await mount(exportPanel(copy))
        defer { window.contentView = nil; window.close() }
        XCTAssertFalse(try pressEscape(host, window: window), "The ✕ has no Escape while the dialog asks")
        copy.dismissCopyStopConfirmation()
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
        XCTAssertTrue(try pressEscape(host, window: window))
        XCTAssertEqual(store.xmpPublicationState, .cancelling, "Checking stops on Escape")
        let writing = try XCTUnwrap(ProgressPanelState.xmp(.publishing(done: 0, total: 0)) {})
        guard case .indeterminate = writing.progress else { return XCTFail("A moving bar until the total is known") }
    }

    /// Add to Album's first read is an inline row in its setup sheet, whose
    /// Cancel (and Escape) closes it.
    func testAlbumReadingIsInline() async throws {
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
}
