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
}
