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

    /// Count first: a clean result is one phrase; the stop, rollback and
    /// safety details follow it as sentences.
    func testResultLeadsWithTheCount() {
        let phrase = L10n.plural("%lld files copied to %@", 2, arguments: ["Desktop"])
        XCTAssertEqual(outcome().resultMessage, phrase)
        XCTAssertEqual(outcome(mode: .move).resultMessage, L10n.plural("%lld files moved to %@", 2, arguments: ["Desktop"]))
        let routed = [URL(fileURLWithPath: "/tmp/A"), URL(fileURLWithPath: "/tmp/B")]
        XCTAssertEqual(outcome(destinations: routed).resultMessage,
                       L10n.plural("%lld files copied to %lld folders", counts: [2, 2]))
        XCTAssertEqual(outcome(mode: .move, destinations: routed).resultMessage,
                       L10n.plural("%lld files moved to %lld folders", counts: [2, 2]))
        XCTAssertEqual(outcome(failedPhotos: 1).resultMessage,
                       phrase + L10n.plural(" — %lld items couldn't be copied and rolled back.", 1))
        XCTAssertEqual(outcome(cancelled: true).resultMessage,
                       phrase + L10n.text(". Completed photos stay at the destination; the photo in progress rolled back.")
                       + " \(ExportWorker.CopyCancellationReason.userConfirmed.userMessage)")
        let unsafe = ExportManager.Outcome(mode: .move, files: 2, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: false, cancellationReason: nil, journalFailure: true, recoveryRequired: false,
            failureMessage: "The journal is read-only", destination: routed[0], destinations: [routed[0]], xmpSummary: nil)
        XCTAssertEqual(unsafe.resultMessage, L10n.plural("%lld files moved to %@", 2, arguments: ["A"]) + "."
            + L10n.text(" Safety checks stopped the operation before the next file. Affected originals remain at their last verified location.")
            + " The journal is read-only.")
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

    /// Clean results through a real sheet and the status panel. A clean
    /// Copy closes Export's sheet; its panel shows once the sheet has ended,
    /// is spoken once and closes after its duration. A notice dismissed
    /// under a sheet is never spoken; a Rename panel never closes itself.
    func testCleanResultsShowAfterTheSheetSpeakOnceAndClose() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.exportCompletionVisibleDuration = .milliseconds(300)
        let exporter = ExportManager()
        let window = PinnedOffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1000, height: 800),
                                           styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NoticeHost(store: store, exporter: exporter)
            .environment(\.accessibilityEnabled, true))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        var spoken: [String] = []
        store.announce = { [weak window] text in
            XCTAssertNil(window?.attachedSheet, "Announced while a sheet was attached")
            spoken.append(text)
        }
        let content = try XCTUnwrap(window.contentView)
        func panelShows() -> Bool {
            SelectionInteractionFixture.elements(content).contains { SelectionInteractionFixture.label($0) == L10n.text("Close") }
        }
        func sheet(_ presented: Bool) async throws {
            store.isExportPresented = presented
            try await waitUntil("sheet \(presented)") { (window.attachedSheet != nil) == presented }
        }

        try await sheet(true)
        store.simulateCopyLifecycleForTesting()
        exporter.state = .finished(outcome())
        XCTAssertFalse(store.isExportPresented, "The sheet closes")
        let notice = try XCTUnwrap(store.exportCompletionNotice)
        try await waitUntil("panel after the sheet") { window.attachedSheet == nil && panelShows() && !spoken.isEmpty }
        XCTAssertEqual(spoken, [notice.announcement])
        try await waitUntil("timed close") { store.exportCompletionNotice == nil }

        try await sheet(true)
        store.presentSourceFileOperationNoticeForTesting(kind: .organization, outcome: restored)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(panelShows(), "The panel waits for the sheet")
        store.dismissStatusNotice()
        try await sheet(false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(spoken.count, 1, "A dismissed notice is never spoken")

        try await sheet(true)
        store.presentSourceFileOperationNoticeForTesting(kind: .rename, outcome: restored)
        try await sheet(false)
        try await waitUntil("spoken after the sheet") { spoken.count == 2 && panelShows() }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNotNil(store.sourceOperationNotice, "A Rename panel stays until closed")
        try SelectionInteractionFixture.clickControl(L10n.text("Close"), in: content, window: window)
        try await waitUntil("closed") { store.statusNotice == nil }
    }

    private let restored = SourceOrganizationOutcome(movedFiles: 3, failedItems: 0, message: nil, wasUndo: true)

    /// RootView's notice composition with Export's sheet.
    private struct NoticeHost: View {
        @ObservedObject var store: SessionStore
        let exporter: ExportManager
        @StateObject private var sheetState = WindowSheetState()

        var body: some View {
            Color.clear
                .frame(width: 1000, height: 800)
                .overlay { StatusNoticeLayer(store: store, sheetState: sheetState) }
                .modifier(StatusNoticeHosting(store: store, sheetState: sheetState))
                .sheet(isPresented: $store.isExportPresented) { ExportView(store: store, exporter: exporter) }
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        if !condition() { XCTFail("Timed out waiting for \(what)") }
    }

    func testNoticeEndsWithExportAnotherOperationOrTheFolder() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        func show() {
            store.isExportPresented = true
            store.simulateCopyLifecycleForTesting()
            store.presentExportCompletion(outcome())
            XCTAssertNotNil(store.exportCompletionNotice)
        }

        show()
        store.dismissStatusNotice()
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
        store.phase = .scanning(found: 0)
        XCTAssertNil(store.exportCompletionNotice, "Leaving Ready, even to reload the same folder")

        store.phase = .ready
        show()
        store.isOrganizePresented = true
        store.presentSourceOperationProblemForTesting(kind: .organization,
            outcome: .init(movedFiles: 1, failedItems: 1, message: nil, wasUndo: false))
        store.phase = .welcome
        XCTAssertNil(store.exportCompletionNotice, "Closing or changing the folder")
        XCTAssertFalse(store.isOrganizePresented, "A failed refresh back to Welcome retires the sheet")
        XCTAssertNil(store.sourceOperationProblem, "and the problem sheet")

        // A result arriving after a rescan entered Scanning closes the sheet
        // but publishes nothing, then or once the session is Ready again.
        store.phase = .ready
        store.isExportPresented = true
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        store.phase = .scanning(found: 0)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        store.presentExportCompletion(outcome())
        XCTAssertNil(store.exportCompletionNotice, "Late result during the rescan")
        XCTAssertFalse(store.isExportPresented)
    }

    func testTimerRunsOnlyWhileNobodyUsesThePanel() {
        XCTAssertTrue(SessionStatusPanel.closesItself(hovered: false, focused: false, voiceOver: false))
        XCTAssertFalse(SessionStatusPanel.closesItself(hovered: true, focused: false, voiceOver: false), "Pointer")
        XCTAssertFalse(SessionStatusPanel.closesItself(hovered: false, focused: true, voiceOver: false), "Keyboard focus")
        XCTAssertFalse(SessionStatusPanel.closesItself(hovered: false, focused: false, voiceOver: true), "VoiceOver")
    }

    /// Clean Up's progress and the result notices are one panel: the same
    /// width, and a VoiceOver heading for each title.
    func testStatusPanelsShareTheirContainerAndHeadings() async throws {
        let progress = NSHostingView(rootView: ProgressPanel(state: .cleanUp(CleanUpProgress(action: .movingToTrash, done: 3, total: 8)))
            .environment(\.accessibilityEnabled, true))
        let notice = NSHostingView(rootView: SessionStatusPanel(title: "Export complete", detail: "2 files copied to Desktop",
            dismiss: {}).environment(\.accessibilityEnabled, true))
        let expected = FloatingStatusPanelMetrics.width + 2 * FloatingStatusPanelMetrics.padding
        XCTAssertEqual(progress.fittingSize.width, expected, accuracy: 0.5)
        XCTAssertEqual(notice.fittingSize.width, expected, accuracy: 0.5)
        guard #available(macOS 26.0, *) else { return }
        for (host, title) in [(progress as NSView, CleanUpProgress(action: .movingToTrash, done: 3, total: 8).title),
                              (notice as NSView, "Export complete")] {
            let window = SelectionInteractionFixture.mount(host, size: host.fittingSize)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
                $0.responds(to: NSSelectorFromString("accessibilityRole"))
                    && $0.value(forKey: "accessibilityRole") as? String == "AXHeading"
                    && (SelectionInteractionFixture.label($0) == title
                        || $0.value(forKey: "accessibilityValue") as? String == title)
            }, "\(title) is a heading")
        }
    }
}
