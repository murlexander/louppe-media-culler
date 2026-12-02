import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Every operation progress sheet is compact: headline, bar or spinner with a
/// stop ✕ at its trailing end when the step can be stopped, count and notes.
/// Real clicks and keys reach the production views in offscreen windows.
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

    private func mount(_ view: some View, width: CGFloat = 640,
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
        store.presentSourceFileOperationForTesting(progress: .init(action: .organizing, done: 4, total: 10))
        defer { store.presentSourceFileOperationForTesting() }
        let views: [(String, AnyView, CGFloat)] = [
            ("Move", AnyView(ExportView(store: store, exporter: exporter)), 640),
            ("Rename", AnyView(RenameFilesView(store: store)), 680),
            ("Organize", AnyView(OrganizeSourceView(store: store)), 680),
        ]
        for (name, view, width) in views {
            let (host, window) = try await mount(view, width: width)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
            XCTAssertTrue(buttons.isEmpty, "\(name) has no stop: \(buttons.compactMap(SelectionInteractionFixture.label))")
            XCTAssertTrue(SelectionInteractionFixture.elements(host).contains { role($0) == NSAccessibility.Role.progressIndicator.rawValue },
                          "\(name) keeps its bar")
        }
    }

    /// Spinner steps: the ✕ ends the spinner and headline row, and Escape
    /// runs it like every progress ✕.
    func testIndeterminateStepsEndTheirRowWithTheStop() async throws {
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
            // The 24-point bezel ends at the 24-point margin; its hit square reaches 6 further.
            XCTAssertEqual(hostFrame.maxX - stopFrame.maxX, 24 - (RoundCloseButton.hitTarget - RoundAccessoryButton.diameter) / 2,
                           accuracy: 2, "\(state): at the trailing margin")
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

        let model = PhotosOrganizationReviewModel(phase: .working(message: "Adding…", completed: 4, total: 10))
        var cancels = 0
        let (host, window) = try await mount(PhotosOrganizationView(model: model, onConfirm: { _ in },
            onCancelWork: { cancels += 1 }, onDismiss: {}, onReload: {}), width: 560)
        defer { window.contentView = nil; window.close() }
        XCTAssertTrue(try pressEscape(host, window: window))
        XCTAssertEqual(cancels, 1, "Add to Album cancels on Escape")
    }

    /// Until the planner reports a total, checking shows a spinner, not "0 of 0".
    func testMetadataXMPCheckingSpinsUntilItKnowsItsTotal() async throws {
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

    /// Apple Photos opening and Add to Album's first read are progress too.
    func testPhotosOpeningAndAlbumReadingAreCompactAndCancel() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.photosBrowser.isOpening = true
        defer { store.photosBrowser.isOpening = false; store.photosBrowser.progress = nil }
        for progress in [nil, PhotosBatchProgress(completed: 12, total: 100, downloadFraction: 0.4)] {
            store.photosBrowser.progress = progress
            let view = PhotosLibraryView(store: store, browser: store.photosBrowser)
            XCTAssertLessThan(NSHostingView(rootView: view).fittingSize.height, 200, "\(String(describing: progress))")
            let (host, window) = try await mount(view, width: 540)
            defer { window.contentView = nil; window.close() }
            let buttons = SelectionInteractionFixture.elements(host).filter { role($0) == NSAccessibility.Role.button.rawValue }
                .compactMap(SelectionInteractionFixture.label)
            XCTAssertEqual(buttons, [L10n.text("Cancel")])
        }

        let model = PhotosOrganizationReviewModel(phase: .loading)
        var dismissed = 0
        let albums = PhotosOrganizationView(model: model, onConfirm: { _ in }, onCancelWork: {},
                                            onDismiss: { dismissed += 1 }, onReload: {})
        XCTAssertLessThan(NSHostingView(rootView: albums).fittingSize.height, 160)
        let (host, window) = try await mount(albums, width: 560)
        defer { window.contentView = nil; window.close() }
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
        let model = PhotosOrganizationReviewModel(phase: .working(message: "Adding to Album…", completed: 4, total: 10))
        var cancels = 0
        let view = PhotosOrganizationView(model: model, onConfirm: { _ in }, onCancelWork: { cancels += 1 },
                                          onDismiss: {}, onReload: {})
        let fitting = NSHostingView(rootView: view).fittingSize
        XCTAssertEqual(fitting.width, 560)
        XCTAssertLessThan(fitting.height, 220, "Progress hugs its content, not the 510-point setup")
        let (host, window) = try await mount(view, width: 560)
        defer { window.contentView = nil; window.close() }
        if #available(macOS 26.0, *) {
            // The headline is the one heading: no title header above it.
            let headings = SelectionInteractionFixture.elements(host).filter { role($0) == "AXHeading" }
                .map { [SelectionInteractionFixture.label($0), attribute("accessibilityValue", of: $0) as? String]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? "" }
            XCTAssertEqual(headings, ["Adding to Album…"])
        }
        try SelectionInteractionFixture.clickControl(L10n.text("Cancel"), in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(cancels, 1)
        let stopping = try XCTUnwrap(element(L10n.text("Cancelling…"), role: .button, in: host))
        XCTAssertEqual(attribute("isAccessibilityEnabled", of: stopping) as? Bool, false)
    }

    /// The panel's Close and every progress ✕ are one component.
    func testCloseAndStopShareOneButton() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let panel = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/SessionStatusPanel.swift"), encoding: .utf8)
        XCTAssertTrue(panel.contains("RoundCloseButton(title: L10n.text(\"Close\")"))
        let sheet = try String(contentsOf: root.appendingPathComponent("Sources/Louppe/Views/Design/OperationProgressSheet.swift"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("RoundCloseButton(title: stop.title"))
    }
}
