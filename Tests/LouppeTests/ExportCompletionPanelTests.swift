import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// A clean Copy or Move closes the Export sheet and reports in the session's
/// status panel; problem and XMP results stay in the sheet.
@MainActor
final class ExportCompletionPanelTests: XCTestCase {
    private func outcome(
        mode: ExportMode = .copy, failedPhotos: Int = 0, cancelled: Bool = false,
        destinations: [URL] = [URL(fileURLWithPath: "/Users/test/Desktop", isDirectory: true)],
        xmpSummary: ExportWorker.XMPResultSummary? = nil
    ) -> ExportManager.Outcome {
        ExportManager.Outcome(mode: mode, files: 2, failedPhotos: failedPhotos, inconsistentPhotos: 0,
            cancelled: cancelled, cancellationReason: cancelled ? .userConfirmed : nil, journalFailure: false,
            recoveryRequired: false, failureMessage: nil, destination: destinations[0],
            destinations: destinations, xmpSummary: xmpSummary)
    }

    func testOnlyCleanCopyOrMoveWithoutXMPBecomesANotice() throws {
        let copy = try XCTUnwrap(ExportCompletionNotice(outcome: outcome()))
        XCTAssertEqual(copy.title, L10n.text("Export complete"))
        XCTAssertEqual(copy.detail, outcome().resultMessage)
        XCTAssertEqual(copy.revealTitle, L10n.text("Show in Finder"))
        XCTAssertEqual(copy.revealURL.lastPathComponent, "Desktop")
        XCTAssertNotNil(ExportCompletionNotice(outcome: outcome(mode: .move)))

        let routed = [URL(fileURLWithPath: "/tmp/A"), URL(fileURLWithPath: "/tmp/B")]
        let first = try XCTUnwrap(ExportCompletionNotice(outcome: outcome(destinations: routed)))
        XCTAssertEqual(first.revealTitle, L10n.text("Show First Folder"))
        XCTAssertEqual(first.revealURL, routed[0])

        let xmp = ExportWorker.XMPResultSummary(plan:
            XMPExportPreparedPlan(selectedItemCount: 1, physicalFileCount: 1, families: []))
        XCTAssertNil(ExportCompletionNotice(outcome: outcome(xmpSummary: xmp)), "XMP counts stay in the sheet")
        XCTAssertNil(ExportCompletionNotice(outcome: outcome(failedPhotos: 1)))
        XCTAssertNil(ExportCompletionNotice(outcome: outcome(cancelled: true)))
    }

    func testCleanFinishClosesTheSheetAndAnnouncesTheNotice() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        let exporter = ExportManager()
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 620))
        defer { window.contentView = nil; window.close() }
        store.isExportPresented = true
        try await SelectionInteractionFixture.settle(host)

        exporter.state = .finished(outcome())
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(store.isExportPresented, "The sheet closes")
        XCTAssertNil(store.exportCompletionNotice, "The panel waits for the sheet to go")
        XCTAssertEqual(spoken, [])
        store.exportSheetDidDismiss()
        let notice = try XCTUnwrap(store.exportCompletionNotice)
        XCTAssertEqual(notice.title, L10n.text("Export complete"))
        XCTAssertEqual(spoken, [notice.announcement])
        store.exportSheetDidDismiss()
        XCTAssertEqual(spoken.count, 1, "Announced once")
    }

    func testProblemResultKeepsTheSheet() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in XCTFail("Problem results are read in the sheet") }
        let exporter = ExportManager()
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 620))
        defer { window.contentView = nil; window.close() }
        store.isExportPresented = true
        try await SelectionInteractionFixture.settle(host)

        for problem in [outcome(failedPhotos: 1), outcome(cancelled: true)] {
            exporter.state = .finished(problem)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertTrue(store.isExportPresented)
            XCTAssertNil(store.exportCompletionNotice)
            exporter.state = .summary
            try await SelectionInteractionFixture.settle(host)
        }
    }

    func testNoticeEndsWithExportAnotherOperationOrTheFolder() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        func show() {
            store.isExportPresented = true
            store.presentExportCompletion(outcome())
            store.exportSheetDidDismiss()
            XCTAssertNotNil(store.exportCompletionNotice)
        }

        show()
        store.dismissExportCompletion()
        XCTAssertNil(store.exportCompletionNotice, "Close")

        show()
        store.presentExport()
        XCTAssertNil(store.exportCompletionNotice, "Reopening Export")
        XCTAssertTrue(store.isExportPresented)

        show()
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        XCTAssertNil(store.exportCompletionNotice, "Another file operation")
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)

        show()
        store.phase = .welcome
        XCTAssertNil(store.exportCompletionNotice, "Closing or changing the folder")

        // A staged notice is dropped too: it never appears after the sheet goes.
        store.phase = .ready
        store.isExportPresented = true
        store.presentExportCompletion(outcome())
        store.dismissExportCompletion()
        store.exportSheetDidDismiss()
        XCTAssertNil(store.exportCompletionNotice)
    }

    func testTimerRunsOnlyWhileNobodyUsesThePanel() {
        XCTAssertTrue(ExportCompletionPanel.closesItself(hovered: false, focused: false, voiceOver: false))
        XCTAssertFalse(ExportCompletionPanel.closesItself(hovered: true, focused: false, voiceOver: false), "Pointer")
        XCTAssertFalse(ExportCompletionPanel.closesItself(hovered: false, focused: true, voiceOver: false), "Keyboard focus")
        XCTAssertFalse(ExportCompletionPanel.closesItself(hovered: false, focused: false, voiceOver: true), "VoiceOver")
    }

    /// The composed panel: a real click on Close, and the timed dismissal.
    func testPanelClosesOnCloseAndAfterItsDuration() async throws {
        let notice = try XCTUnwrap(ExportCompletionNotice(outcome: outcome()))
        var closed = 0
        let host = NSHostingView(rootView: ExportCompletionPanel(notice: notice, reveal: {
            XCTFail("Show in Finder is not clicked here")
        }, dismiss: { closed += 1 }, visibleDuration: .seconds(60))
            .environment(\.accessibilityEnabled, true)
            .frame(width: 420, height: 240))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 420, height: 240))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let labels = SelectionInteractionFixture.elements(host).compactMap(SelectionInteractionFixture.label)
        XCTAssertTrue(labels.contains(L10n.text("Show in Finder")), "\(labels)")
        try SelectionInteractionFixture.clickControl(L10n.text("Close"), in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(closed, 1)

        var timedOut = 0
        let timed = NSHostingView(rootView: ExportCompletionPanel(notice: notice, reveal: {},
            dismiss: { timedOut += 1 }, visibleDuration: .milliseconds(200)))
        let timedWindow = SelectionInteractionFixture.mount(timed, size: CGSize(width: 420, height: 240))
        defer { timedWindow.contentView = nil; timedWindow.close() }
        try await SelectionInteractionFixture.settle(timed)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while timedOut == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(timedOut, 1)
    }
}
