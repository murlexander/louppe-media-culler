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
                        Text("2 files copied to Desktop")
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

    /// Metadata (XMP) and Photos Add to Album: a result fits its content in
    /// the presented sheet (a long result scrolls under SheetForm's cap); OK
    /// back to XMP setup and Photos' review grow it to their fixed height.
    /// Their progress is on the panel.
    func testXMPAndPhotosResultsFitAndSetupGrowsBack() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.presentXMPPublicationForTesting(.preflighting(done: 4, total: 10))
        defer { store.presentXMPPublicationForTesting(.idle) }
        let xmpModel = Model()
        let (xmpWindow, closeXMP) = present(Host(model: xmpModel, sheet:
            ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP)))
        defer { closeXMP() }
        xmpModel.isPresented = true
        let xmpSheet = try await attachedSheet(of: xmpWindow)
        try await waitUntil("XMP checking is inline in the setup, got \(xmpSheet.contentLayoutRect.size)") {
            abs(xmpSheet.contentLayoutRect.height - 620) < 1 && abs(xmpSheet.contentLayoutRect.width - 640) < 1
        }
        store.presentXMPPublicationForTesting(.failed("The sidecar folder is read-only."))
        try await waitUntil("XMP failure fits, got \(xmpSheet.contentLayoutRect.size)") {
            xmpSheet.contentLayoutRect.height > 120 && xmpSheet.contentLayoutRect.height < 330
                && abs(xmpSheet.contentLayoutRect.width - 640) < 1
        }
        store.presentXMPPublicationForTesting(.finished(XMPPublicationResult(created: 3, updated: 2,
            alreadyCurrent: 1, skipped: 0, conflicts: 0, failed: 0, cancelled: false, details: [])))
        try await waitUntil("XMP result fits, got \(xmpSheet.contentLayoutRect.height)") {
            xmpSheet.contentLayoutRect.height > 150 && xmpSheet.contentLayoutRect.height < 420
        }
        // OK on a failure returns to setup, at the setup height.
        store.resetXMPPublication()
        try await waitUntil("XMP setup at 620, got \(xmpSheet.contentLayoutRect.height)") {
            abs(xmpSheet.contentLayoutRect.height - 620) < 1
        }
        XCTAssertEqual(xmpSheet.alphaValue, 0, "The test sheet stayed invisible")
        xmpModel.isPresented = false
        try await waitUntil("dismissal") { xmpWindow.attachedSheet == nil }

        let albums = PhotosOrganizationReviewModel(phase: .loading)
        let photosModel = Model()
        let (photosWindow, closePhotos) = present(Host(model: photosModel, sheet: PhotosOrganizationView(
            model: albums, onConfirm: { _ in }, onDismiss: {}, onReload: {})))
        defer { closePhotos() }
        photosModel.isPresented = true
        let photosSheet = try await attachedSheet(of: photosWindow)
        // Reading albums is an inline row in the setup, at the setup's size;
        // adding to the album reports in the progress panel, not this sheet.
        try await waitUntil("album reading at the setup's size, got \(photosSheet.contentLayoutRect.size)") {
            abs(photosSheet.contentLayoutRect.height - 510) < 1 && abs(photosSheet.contentLayoutRect.width - 560) < 1
        }
        albums.phase = .finished(.init(disposition: .completed, requested: 10, verified: 10, alreadyPresent: 0,
            missing: 0, uncertain: 0, unprocessed: 0, message: nil, destinationPath: "Trips"))
        try await waitUntil("album result fits, got \(photosSheet.contentLayoutRect.size)") {
            photosSheet.contentLayoutRect.height > 120 && photosSheet.contentLayoutRect.height < 400
                && abs(photosSheet.contentLayoutRect.width - 560) < 1
        }
        let short = photosSheet.contentLayoutRect.height
        let longMessage = (1...80).map { "Line \($0) of a long Photos report." }.joined(separator: "\n")
        albums.phase = .finished(.init(disposition: .partial, requested: 10, verified: 4, alreadyPresent: 0,
            missing: 0, uncertain: 2, unprocessed: 4, message: longMessage, destinationPath: "Trips"))
        try await waitUntil("long album result capped, got \(photosSheet.contentLayoutRect.height)") {
            photosSheet.contentLayoutRect.height > short + 100
                && photosSheet.contentLayoutRect.height <= SheetForm<EmptyView, EmptyView>.maximumFittedBodyHeight + 200
        }
        albums.phase = .choosing
        try await waitUntil("album setup at 510, got \(photosSheet.contentLayoutRect.height)") {
            abs(photosSheet.contentLayoutRect.height - 510) < 1
        }
        XCTAssertEqual(photosSheet.alphaValue, 0, "The test sheet stayed invisible")
        photosModel.isPresented = false
        try await waitUntil("dismissal") { photosWindow.attachedSheet == nil }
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
