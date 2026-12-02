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

    /// Export's own steps in a presented sheet: setup, progress at the
    /// status panel's size, then a result with problems, which stays in the
    /// sheet at the setup width and hugs its content.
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
            let fitted = NSHostingView(rootView: ExportView(store: store, exporter: exporter)).fittingSize
            XCTAssertLessThan(fitted.height, 330, "\(state)")
            // Progress narrows the sheet to the status panel; the result widens it again.
            var isProgress = false
            if case .working = state { isProgress = true }
            XCTAssertEqual(fitted.width, isProgress ? FloatingStatusPanelMetrics.outerWidth : 640, accuracy: 0.5, "\(state)")
            try await waitUntil("\(state): fitted size \(fitted), got \(sheet.contentLayoutRect.size)") {
                abs(sheet.contentLayoutRect.height - fitted.height) < 2 && abs(sheet.contentLayoutRect.width - fitted.width) < 1
            }
        }
        XCTAssertTrue(store.isExportPresented, "A result with problems stays in the sheet")
        XCTAssertNil(store.exportCompletionNotice)
        XCTAssertEqual(sheet.alphaValue, 0, "The test sheet stayed invisible")
        model.isPresented = false
        try await waitUntil("dismissal") { window.attachedSheet == nil }
    }

    /// Metadata (XMP) and Photos Add to Album: progress and the result fit
    /// their content in the presented sheet (a long result scrolls under
    /// SheetForm's cap); OK back to XMP setup and Photos' review grow it to
    /// their fixed height.
    func testXMPAndPhotosResultsFitAndSetupGrowsBack() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.presentXMPPublicationForTesting(.publishing(done: 4, total: 10))
        defer { store.presentXMPPublicationForTesting(.idle) }
        let xmpModel = Model()
        let (xmpWindow, closeXMP) = present(Host(model: xmpModel, sheet:
            ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP)))
        defer { closeXMP() }
        xmpModel.isPresented = true
        let xmpSheet = try await attachedSheet(of: xmpWindow)
        try await waitUntil("XMP progress has the panel's size, got \(xmpSheet.contentLayoutRect.size)") {
            xmpSheet.contentLayoutRect.height > 40 && xmpSheet.contentLayoutRect.height < 200
                && abs(xmpSheet.contentLayoutRect.width - FloatingStatusPanelMetrics.outerWidth) < 1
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

        let albums = PhotosOrganizationReviewModel(phase: .working(message: "Adding to Album…", completed: 4, total: 10))
        let photosModel = Model()
        let (photosWindow, closePhotos) = present(Host(model: photosModel, sheet: PhotosOrganizationView(
            model: albums, onConfirm: { _ in }, onCancelWork: {}, onDismiss: {}, onReload: {})))
        defer { closePhotos() }
        photosModel.isPresented = true
        let photosSheet = try await attachedSheet(of: photosWindow)
        try await waitUntil("album progress has the panel's size, got \(photosSheet.contentLayoutRect.size)") {
            photosSheet.contentLayoutRect.height > 40 && photosSheet.contentLayoutRect.height < 220
                && abs(photosSheet.contentLayoutRect.width - FloatingStatusPanelMetrics.outerWidth) < 1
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

    /// Long Metadata (XMP) results scroll under the fitted cap: a failure
    /// with a long message, and a result with Show Details open on many rows.
    func testLongXMPResultsScrollUnderTheCap() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.presentXMPPublicationForTesting(.failed("The sidecar folder is read-only."))
        defer { store.presentXMPPublicationForTesting(.idle) }
        let model = Model()
        let (window, close) = present(Host(model: model, sheet:
            ExportView(store: store, exporter: ExportManager(), mode: .metadataXMP)
                .environment(\.accessibilityEnabled, true)))
        defer { close() }
        model.isPresented = true
        let sheet = try await attachedSheet(of: window)
        let cap = SheetForm<EmptyView, EmptyView>.maximumFittedBodyHeight + 200
        try await waitUntil("short XMP failure fits, got \(sheet.contentLayoutRect.height)") {
            sheet.contentLayoutRect.height > 120 && sheet.contentLayoutRect.height < 330
        }
        let shortFailure = sheet.contentLayoutRect.height
        let longMessage = (1...80).map { "Line \($0) of a long sidecar failure." }.joined(separator: "\n")
        store.presentXMPPublicationForTesting(.failed(longMessage))
        try await waitUntil("long XMP failure capped, got \(sheet.contentLayoutRect.height)") {
            sheet.contentLayoutRect.height > shortFailure + 100 && sheet.contentLayoutRect.height <= cap
        }

        let details = (1...60).map { index in
            XMPPublicationPlanEntry(id: "\(index)", filenames: ["IMG_\(index).CR3"], canonicalSidecar: nil,
                metadata: nil, category: .readOnlyPermissionFailure, message: "The folder is read-only.",
                fingerprint: nil, changeCounts: .init(), bestEffortFilenames: [], applicationPacketCount: 0,
                excludedACRCompanionCount: 0, sameStemConflict: nil, sourceValidation: nil,
                canonicalSidecarExisted: false)
        }
        store.presentXMPPublicationForTesting(.finished(XMPPublicationResult(created: 0, updated: 0,
            alreadyCurrent: 0, skipped: 60, conflicts: 0, failed: 0, cancelled: false, details: details)))
        try await waitUntil("XMP result fits, got \(sheet.contentLayoutRect.height)") {
            sheet.contentLayoutRect.height > 150 && sheet.contentLayoutRect.height < 420
        }
        let closed = sheet.contentLayoutRect.height
        let content = try XCTUnwrap(sheet.contentView)
        let showDetails = try XCTUnwrap(SelectionInteractionFixture.elements(content).first {
            SelectionInteractionFixture.label($0) == L10n.text("Show Details")
        })
        _ = showDetails.perform(NSSelectorFromString("accessibilityPerformPress"))
        try await waitUntil("details open and capped, got \(sheet.contentLayoutRect.height)") {
            sheet.contentLayoutRect.height > closed + 100 && sheet.contentLayoutRect.height <= cap
        }
        XCTAssertNotNil(SelectionInteractionFixture.elements(content).first {
            SelectionInteractionFixture.label($0) == L10n.text("Done")
        }, "Done stays below the scrolling details")
        XCTAssertEqual(sheet.alphaValue, 0, "The test sheet stayed invisible")
        model.isPresented = false
        try await waitUntil("dismissal") { window.attachedSheet == nil }
    }

    private struct ExportHost: View {
        @ObservedObject var store: SessionStore
        let exporter: ExportManager
        @StateObject private var sheetState = WindowSheetState()

        var body: some View {
            Color.clear
                .frame(width: 1000, height: 800)
                .overlay { StatusNoticeLayer(store: store, sheetState: sheetState) }
                .modifier(StatusNoticeHosting(store: store, sheetState: sheetState))
                .sheet(isPresented: $store.isExportPresented) {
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
        let exporter = ExportManager()
        let (window, close) = present(ExportHost(store: store, exporter: exporter))
        defer { close() }
        store.announce = { [weak window] text in
            XCTAssertNil(window?.attachedSheet, "Announced while the sheet was still attached")
            spoken.append(text)
        }
        store.isExportPresented = true
        let sheet = try await attachedSheet(of: window)
        try await waitUntil("setup height") { abs(sheet.contentLayoutRect.height - 620) < 1 }

        store.simulateCopyLifecycleForTesting()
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
