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

        store.simulateCopyLifecycleForTesting()
        exporter.state = .finished(outcome())
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(store.isExportPresented, "The sheet closes")
        let notice = try XCTUnwrap(store.exportCompletionNotice, "Shown as the sheet flag clears")
        XCTAssertEqual(notice.title, L10n.text("Export complete"))
        XCTAssertEqual(spoken, [], "RootView's announcer speaks it, once the sheet has gone")
        store.announceStatusNoticeIfNeeded()
        store.announceStatusNoticeIfNeeded()
        XCTAssertEqual(spoken, [notice.announcement], "Announced once")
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
        store.phase = .welcome
        XCTAssertNil(store.exportCompletionNotice, "Closing or changing the folder")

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

    /// The composed panel: a real click on Close, and the timed dismissal.
    func testPanelClosesOnCloseAndAfterItsDuration() async throws {
        let notice = try XCTUnwrap(ExportCompletionNotice(outcome: outcome()))
        var closed = 0
        let host = NSHostingView(rootView: SessionStatusPanel(title: notice.title, detail: notice.detail,
            action: .init(title: notice.revealTitle) { XCTFail("Show in Finder is not clicked here") },
            closesAfter: .seconds(60), dismiss: { closed += 1 })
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
        let timed = NSHostingView(rootView: SessionStatusPanel(title: notice.title, detail: notice.detail,
            action: .init(title: notice.revealTitle) {}, closesAfter: .milliseconds(200), dismiss: { timedOut += 1 }))
        let timedWindow = SelectionInteractionFixture.mount(timed, size: CGSize(width: 420, height: 240))
        defer { timedWindow.contentView = nil; timedWindow.close() }
        try await SelectionInteractionFixture.settle(timed)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while timedOut == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(timedOut, 1)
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
