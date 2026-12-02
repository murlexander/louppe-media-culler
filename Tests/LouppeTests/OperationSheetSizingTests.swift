import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// The presented sheet window follows `operationSheetFrame` when a step
/// changes height after presentation. With `presentationSizing(.fitted)`,
/// macOS 27 kept the window at the setup height and only moved its content
/// size limits, so a short result floated in a 620-point sheet.
/// These present real sheets on an offscreen window that never becomes key.
@MainActor
final class OperationSheetSizingTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var isPresented = false
        @Published var fitsContent = false
    }

    private struct Step: View {
        @ObservedObject var model: Model

        var body: some View {
            VStack(spacing: 16) {
                if model.fitsContent {
                    SheetForm(title: "Export complete", layout: .fitted) {
                        Text("Copied files: 2. Destination: Desktop.")
                    } actions: {
                        Button("Done") {}
                    }
                } else {
                    SheetForm(title: "Export", layout: .grouped) {
                        Section { Text("Setup") }
                    } actions: {
                        Button("Copy") {}
                    }
                }
            }
            .operationSheetFrame(width: 640, height: model.fitsContent ? nil : 620)
        }
    }

    private struct Host<Sheet: View>: View {
        @ObservedObject var model: Model
        let sheet: Sheet

        var body: some View {
            Color.clear
                .frame(width: 1000, height: 800)
                .sheet(isPresented: $model.isPresented) { sheet }
        }
    }

    func testOperationSheetFollowsEachStepHeight() async throws {
        let model = Model()
        let (window, close) = present(Host(model: model, sheet: Step(model: model)))
        defer { close() }
        model.isPresented = true
        let sheet = try await attachedSheet(of: window)
        try await waitUntil("setup height") { abs(sheet.contentLayoutRect.height - 620) < 1 }
        XCTAssertEqual(sheet.contentLayoutRect.width, 640, accuracy: 1)

        model.fitsContent = true
        let fitted = NSHostingView(rootView: Step(model: model)).fittingSize.height
        XCTAssertLessThan(fitted, 300, "The fitted step is short")
        try await waitUntil("fitted height \(fitted), got \(sheet.contentLayoutRect.height)") {
            abs(sheet.contentLayoutRect.height - fitted) < 2
        }

        model.fitsContent = false
        try await waitUntil("setup height again, got \(sheet.contentLayoutRect.height)") {
            abs(sheet.contentLayoutRect.height - 620) < 1
        }
        XCTAssertEqual(sheet.alphaValue, 0, "The test sheet stayed invisible")
        model.isPresented = false
        try await waitUntil("dismissal") { window.attachedSheet == nil }
    }

    /// Export's own steps in a presented sheet: setup, progress, then a
    /// result with problems, which stays in the sheet and hugs its content.
    func testExportProgressAndProblemResultResizeThePresentedSheet() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let exporter = ExportManager()
        let model = Model()
        let (window, close) = present(Host(model: model, sheet: ExportView(store: store, exporter: exporter)))
        defer { close() }
        store.isExportPresented = true
        model.isPresented = true
        let sheet = try await attachedSheet(of: window)
        try await waitUntil("setup height") { abs(sheet.contentLayoutRect.height - 620) < 1 }

        let problem = ExportManager.Outcome(mode: .copy, files: 9, failedPhotos: 1, inconsistentPhotos: 0,
            cancelled: false, cancellationReason: nil, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: fixture.root, destinations: [fixture.root], xmpSummary: nil)
        for state: ExportManager.State in [
            .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000),
            .finished(problem),
        ] {
            exporter.state = state
            let fitted = NSHostingView(rootView: ExportView(store: store, exporter: exporter)).fittingSize.height
            XCTAssertLessThan(fitted, 330, "\(state)")
            try await waitUntil("\(state): fitted height \(fitted), got \(sheet.contentLayoutRect.height)") {
                abs(sheet.contentLayoutRect.height - fitted) < 2
            }
        }
        XCTAssertTrue(store.isExportPresented, "A result with problems stays in the sheet")
        XCTAssertNil(store.exportCompletionNotice)
        XCTAssertEqual(sheet.alphaValue, 0, "The test sheet stayed invisible")
        model.isPresented = false
        try await waitUntil("dismissal") { window.attachedSheet == nil }
    }

    private struct ExportHost: View {
        @ObservedObject var store: SessionStore
        let exporter: ExportManager

        var body: some View {
            Color.clear
                .frame(width: 1000, height: 800)
                .sheet(isPresented: $store.isExportPresented, onDismiss: { store.exportSheetDidDismiss() }) {
                    ExportView(store: store, exporter: exporter)
                }
        }
    }

    /// A clean Copy closes the real sheet; the panel appears and speaks once,
    /// after the sheet has gone. (The sheet content's onDisappear, which
    /// resets its ExportManager, doesn't run on this offscreen window.)
    func testCleanResultClosesTheSheetThenShowsOneNotice() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        let exporter = ExportManager()
        let (window, close) = present(ExportHost(store: store, exporter: exporter))
        defer { close() }
        store.isExportPresented = true
        let sheet = try await attachedSheet(of: window)
        try await waitUntil("setup height") { abs(sheet.contentLayoutRect.height - 620) < 1 }

        exporter.state = .finished(.init(mode: .copy, files: 2, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: false, cancellationReason: nil, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: fixture.root, destinations: [fixture.root], xmpSummary: nil))
        XCTAssertEqual(sheet.alphaValue, 0, "The test sheet stayed invisible")
        try await waitUntil("sheet dismissal") { window.attachedSheet == nil }
        try await waitUntil("notice") { store.exportCompletionNotice != nil }
        XCTAssertFalse(store.isExportPresented)
        let notice = try XCTUnwrap(store.exportCompletionNotice)
        XCTAssertEqual(notice.revealURL, fixture.root)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(spoken, [notice.announcement])
    }

    private func present<V: View>(_ view: V) -> (NSWindow, () -> Void) {
        _ = NSApplication.shared
        let window = OffscreenWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1000, height: 800),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertFalse(NSApp.isActive)
        return (window, {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        })
    }

    private func attachedSheet(of window: NSWindow) async throws -> NSWindow {
        try await waitUntil("sheet presentation") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(sheet.isKeyWindow)
        print("SHEET presented alpha=\(sheet.alphaValue) frame=\(sheet.frame)")
        guard sheet.alphaValue == 0 else {
            sheet.orderOut(nil)
            XCTFail("A visible test sheet reached a display: \(sheet.frame)")
            throw Timeout()
        }
        return sheet
    }

    private func waitUntil(_ what: @autoclosure () -> String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard condition() else {
            XCTFail("Timed out waiting for \(what())")
            throw Timeout()
        }
    }

    private struct Timeout: Error {}

    /// Never key or main, never moved onto a display. AppKit places a sheet
    /// of an offscreen window on the main display, so its sheets are
    /// transparent from the moment they begin.
    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginSheet(sheetWindow, completionHandler: handler)
        }
    }
}
