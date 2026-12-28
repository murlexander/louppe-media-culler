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

    /// The panel the store derives for a running Copy or Move.
    private func exportPanel(_ exporter: ExportManager) -> ProgressPanel {
        guard case .working(let mode, let completed, let total) = exporter.state else { fatalError("not working") }
        return ProgressPanel(state: .export(
            mode: mode, completedBytes: completed, totalBytes: total, isPhotos: false, photosOriginalProgress: 0,
            isStopping: exporter.isCancellingCopy, isConfirmingStop: exporter.isCopyStopConfirmationPresented,
            requestStop: exporter.requestCopyStopConfirmation))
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
}
