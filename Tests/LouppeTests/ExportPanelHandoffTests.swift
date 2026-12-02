import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Louppe

/// Export and Metadata (XMP) hand their job to the progress panel when
/// files start to change. A clean Copy, Move or XMP run reports in the
/// status panel; any other result reopens the sheet once the setup sheet
/// has gone. Quit shows none of them.
@MainActor
final class ExportPanelHandoffTests: XCTestCase {
    private func outcome(cancelled: Bool = false, failed: Int = 0, root: URL) -> ExportManager.Outcome {
        .init(mode: .copy, files: 2, failedPhotos: failed, inconsistentPhotos: 0, cancelled: cancelled,
              cancellationReason: cancelled ? .userConfirmed : nil, journalFailure: false, recoveryRequired: false,
              failureMessage: nil, destination: root, destinations: [root], xmpSummary: nil)
    }

    private func wait(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Escape as AppKit routes it to the key window's shortcuts. An inactive
    /// test app has no key window, so the window gets it directly; the lock's
    /// key monitor is covered by `ProgressLockTests`.
    private func pressEscape(in window: NSWindow) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                     charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        return window.performKeyEquivalent(with: event)
    }

    /// Copy runs on the panel: the sheet closes, Escape asks "Stop copying?"
    /// at Root, and a stopped result reopens the sheet only after the setup
    /// sheet ended, with the window locked until it attaches.
    func testCopyRunsOnThePanelAndAStoppedResultReopensTheSheetAfterIt() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.progressPanelMountDelay = .milliseconds(50)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await wait("setup sheet") { window.attachedSheet != nil }
        let setup = window.attachedSheet

        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 10, totalBytes: 100)
        XCTAssertFalse(store.isExportPresented, "The sheet hands the job to the panel")
        XCTAssertEqual(store.progressFlow?.kind, .export)
        XCTAssertTrue(store.isProgressFlowLocking)
        XCTAssertNotNil(store.exportFlow, "The flow outlives its sheet")
        XCTAssertEqual(store.progressPanelState?.headline, L10n.text("Copying media…"))
        try await wait("setup sheet ends") { window.attachedSheet == nil && !store.exportSheetClosedForHandoff }
        try await Task.sleep(for: .milliseconds(250))
        try await OffscreenRoot.settle(window)

        // The panel's ✕ takes Escape and asks at Root.
        XCTAssertTrue(pressEscape(in: window))
        try await wait("Stop copying? asks") { exporter.isCopyStopConfirmationPresented }
        try await wait("its dialog attaches") { window.attachedSheet != nil }
        XCTAssertEqual(store.progressPanelState?.stop?.handlesEscape, false, "The dialog owns Escape")
        if case .working = exporter.state {} else { XCTFail("Copy keeps running until confirmed") }
        exporter.dismissCopyStopConfirmation()
        try await wait("dialog ends") { window.attachedSheet == nil }

        // A stopped Copy: the panel retires and the sheet reopens on the result.
        let releases = AttachLog()
        let watch = store.$isExportResultPending.dropFirst().sink { pending in
            MainActor.assumeIsolated { if !pending { releases.values.append(window.attachedSheet != nil) } }
        }
        defer { watch.cancel() }
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(outcome(cancelled: true, root: fixture.root))
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.exportCompletionNotice, "A stopped Copy is not a clean result")
        XCTAssertTrue(store.isProgressFlowLocking, "Locked until the result sheet attaches")
        try await wait("result sheet") { store.isExportPresented && window.attachedSheet != nil }
        try await OffscreenRoot.settle(window)
        XCTAssertFalse(window.attachedSheet === setup)
        XCTAssertTrue(window.sheetBeganOnFreeWindow.allSatisfy { $0 }, "\(window.sheetBeganOnFreeWindow)")
        XCTAssertEqual(releases.values, [true])
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertEqual(exporter.state, .finished(outcome(cancelled: true, root: fixture.root)), "The sheet shows the result")

        store.isExportPresented = false
        try await wait("result closes") { window.attachedSheet == nil && store.exportFlow == nil }
        XCTAssertEqual(exporter.state, .summary, "Ending the flow resets its worker")
        XCTAssertFalse(store.isSessionCommandPresentationActive)
    }

    /// "Stop copying?" at Root owns Escape: Escape on the dialog keeps
    /// copying. A Copy that finishes while the dialog is open closes it, and
    /// exactly one result sheet opens after it.
    func testTheStopDialogTakesEscapeAndAFinishUnderItOpensOneResult() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.progressPanelMountDelay = .milliseconds(50)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await wait("setup sheet") { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 10, totalBytes: 100)
        try await wait("setup sheet ends") { window.attachedSheet == nil && !store.exportSheetClosedForHandoff }
        try await Task.sleep(for: .milliseconds(250))
        try await OffscreenRoot.settle(window)

        XCTAssertTrue(pressEscape(in: window))
        try await wait("Stop copying? attaches") { window.attachedSheet != nil }
        let dialog = try XCTUnwrap(window.attachedSheet)
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(pressEscape(in: dialog), "The dialog takes Escape")
        try await wait("dialog ends") { window.attachedSheet == nil }
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented)
        if case .working = exporter.state {} else { XCTFail("Escape on the dialog keeps copying") }
        XCTAssertEqual(store.progressFlow?.kind, .export)

        XCTAssertTrue(pressEscape(in: window))
        try await wait("asked again") { window.attachedSheet != nil && exporter.isCopyStopConfirmationPresented }
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(outcome(failed: 1, root: fixture.root))
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented, "The finish closes the dialog")
        try await wait("one result sheet") { window.sheetBeganOnFreeWindow.count == 4 && window.attachedSheet != nil }
        try await Task.sleep(for: .milliseconds(300))
        try await OffscreenRoot.settle(window)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true, true, true],
                       "Setup, the dialog twice, then exactly one result")
        XCTAssertTrue(store.isExportPresented)
        XCTAssertFalse(store.isProgressFlowLocking)
        store.isExportPresented = false
        try await wait("result closes") { window.attachedSheet == nil && store.exportFlow == nil }
    }

    /// Real key events while Copy runs on the panel: Space alone and every
    /// other key are swallowed; Tab moves keyboard focus to the panel's ✕ and
    /// Space then presses it ("Stop copying?").
    func testTabAndSpaceReachThePanelsStopAndNothingElse() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.progressPanelMountDelay = .milliseconds(50)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await wait("setup sheet") { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 10, totalBytes: 100)
        try await wait("setup sheet ends") { window.attachedSheet == nil && !store.exportSheetClosedForHandoff }
        try await Task.sleep(for: .milliseconds(250))
        try await OffscreenRoot.settle(window)
        let index = store.currentIndex

        func send(_ code: UInt16, _ characters: String) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        send(49, " ")
        send(124, "\u{F703}")
        send(3, "f")
        try await OffscreenRoot.settle(window)
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented, "Space before Tab presses nothing")
        XCTAssertEqual(store.currentIndex, index, "No key reached the session")

        send(48, "\t")
        send(49, " ")
        try await wait("Space pressed the focused ✕") { exporter.isCopyStopConfirmationPresented }
        exporter.dismissCopyStopConfirmation()
        try await wait("dialog ends") { window.attachedSheet == nil }
        XCTAssertEqual(store.currentIndex, index)
    }

    /// A worker that reports a problem in the handoff's own turn: the result
    /// waits for the setup sheet's dismissal and opens exactly once.
    func testAnImmediateProblemWaitsForTheSetupSheetAndOpensOnce() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await wait("setup sheet") { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(outcome(failed: 1, root: fixture.root))
        XCTAssertTrue(store.isExportResultPending)
        XCTAssertFalse(store.isExportResultPresentable, "It waits for the setup sheet's dismissal")
        XCTAssertTrue(store.isProgressFlowLocking)
        try await wait("result sheet") { window.sheetBeganOnFreeWindow.count == 2 && window.attachedSheet != nil }
        try await Task.sleep(for: .milliseconds(300))
        try await OffscreenRoot.settle(window)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true], "Exactly one result, after the setup sheet")
        XCTAssertFalse(store.isProgressFlowLocking)
        store.isExportPresented = false
        try await wait("result closes") { window.attachedSheet == nil && store.exportFlow == nil }
    }

    /// Only a clean Metadata (XMP) or Add to Album run becomes a status
    /// panel: a title and one count line, zero counts left out. Stopped,
    /// partial and failed runs keep their detailed sheet.
    func testOnlyCleanCountReportsBecomeStatusPanels() throws {
        func xmp(_ created: Int, _ updated: Int, _ current: Int, skipped: Int = 0, conflicts: Int = 0,
                 failed: Int = 0, cancelled: Bool = false) -> CountReportNotice? {
            CountReportNotice(xmp: XMPPublicationResult(created: created, updated: updated, alreadyCurrent: current,
                skipped: skipped, conflicts: conflicts, failed: failed, cancelled: cancelled, details: []))
        }
        let clean = try XCTUnwrap(xmp(3, 2, 1))
        XCTAssertEqual(clean.title, L10n.text("Metadata (XMP) complete"))
        XCTAssertEqual(clean.detail, [L10n.plural("%lld created", 3), L10n.plural("%lld updated", 2),
                                      L10n.plural("%lld already current", 1)].joined(separator: " · "))
        XCTAssertEqual(try XCTUnwrap(xmp(0, 2, 0)).detail, L10n.plural("%lld updated", 2), "Zero counts are left out")
        XCTAssertNil(xmp(3, 0, 0, skipped: 1))
        XCTAssertNil(xmp(3, 0, 0, conflicts: 1))
        XCTAssertNil(xmp(3, 0, 0, failed: 1))
        XCTAssertNil(xmp(3, 0, 0, cancelled: true))
        XCTAssertNil(xmp(0, 0, 0), "Nothing to count stays a sheet")

        func album(_ disposition: PhotosOrganizationReport.Disposition = .completed, verified: Int = 12,
                   missing: Int = 0, message: String? = nil, path: String? = "Keepers") -> CountReportNotice? {
            CountReportNotice(album: PhotosOrganizationReport(disposition: disposition, requested: 12,
                verified: verified, alreadyPresent: 0, missing: missing, uncertain: 0, unprocessed: 0,
                message: message, destinationPath: path))
        }
        let added = try XCTUnwrap(album())
        XCTAssertEqual(added.title, L10n.text("Album addition complete"))
        XCTAssertEqual(added.detail, L10n.plural("%lld photos added to %@", 12, arguments: ["Keepers"]))
        XCTAssertNil(album(.partial, verified: 6))
        XCTAssertNil(album(.cancelled, verified: 6))
        XCTAssertNil(album(.failed, verified: 0))
        XCTAssertNil(album(verified: 11))
        XCTAssertNil(album(missing: 1))
        XCTAssertNil(album(message: "The destination album or its location could not be verified."))
        XCTAssertNil(album(path: nil))
    }

    /// A clean Copy reports in the status panel, ends its flow and opens no
    /// sheet.
    func testACleanCopyReportsInTheStatusPanelAndEndsTheFlow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.exportCompletionVisibleDuration = .seconds(600)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await wait("setup sheet") { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(outcome(root: fixture.root))
        XCTAssertNotNil(store.exportCompletionNotice)
        XCTAssertNil(store.exportFlow)
        XCTAssertNil(store.progressFlow)
        XCTAssertFalse(store.isExportResultPending)
        try await wait("setup sheet ends") { window.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(store.isExportPresented)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true], "No result sheet")
        store.dismissStatusNotice()
    }

    /// Quit shows no result: one arriving during Quit, or one already queued.
    func testQuitShowsNoExportResult() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.exportSheetDidDismiss()
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(outcome(cancelled: true, root: fixture.root))
        XCTAssertTrue(store.isExportResultPresentable)
        store.beginTerminationPreparation()
        XCTAssertFalse(store.isExportResultPending, "A queued result is dropped")
        store.presentPendingExportResult()
        XCTAssertFalse(store.isExportPresented)
        XCTAssertFalse(store.isProgressFlowLocking)
        store.cancelTerminationPreparation()

        let next = ExportManager()
        store.presentExportForTesting(exporter: next)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        next.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.exportSheetDidDismiss()
        store.beginTerminationPreparation()
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        next.state = .finished(outcome(cancelled: true, root: fixture.root))
        XCTAssertFalse(store.isExportResultPending, "A result during Quit is not shown")
        XCTAssertNil(store.exportCompletionNotice)
        XCTAssertNil(store.exportFlow)
        XCTAssertNil(store.progressFlow)
        store.cancelTerminationPreparation()
    }

    /// Writing sidecars runs on the panel. A clean run reports its counts in
    /// the status panel; a run with problems reopens the sheet in XMP mode on
    /// its counts. A folder change or Quit retires it with no result.
    func testMetadataXMPWritesOnThePanelAndReopensOnItsReport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeXMPPanel-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let media = folder.appendingPathComponent("PANEL.NEF")
        try Data("raw".utf8).write(to: media)
        let item = PhotoItem(primaryFile: PhotoFile(
            id: media.lastPathComponent, url: media, captureDate: nil, cameraModel: nil, lensModel: nil,
            fileSize: 1, scannedIdentity: try? FileOperationJournal.captureIdentity(at: media),
            rating: .yes, starRating: nil, colorLabel: nil))
        let store = SessionStore()
        store.items = [item]
        store.phase = .ready

        func preflight() async throws -> UUID {
            store.prepareXMPPublication(selected: [item], profile: .universal, visibleDecisionKeywords: false)
            XCTAssertTrue(store.isExportPresented, "Checking stays in the sheet")
            XCTAssertNil(store.progressFlow)
            try await wait("review") {
                if case .awaitingConfirmation = store.xmpPublicationState { return true }
                return false
            }
            guard case .awaitingConfirmation(let plan) = store.xmpPublicationState else { throw CocoaError(.featureUnsupported) }
            return plan.id
        }

        store.announce = { _ in }
        store.presentExportForTesting(exporter: ExportManager(), mode: .metadataXMP)
        store.startXMPPublication(planID: try await preflight())
        XCTAssertEqual(store.progressFlow?.kind, .xmp)
        XCTAssertFalse(store.isExportPresented)
        XCTAssertTrue(store.isProgressFlowLocking)
        try await wait("written clean") { store.statusNotice != nil }
        guard case .countReport(let report) = store.statusNotice else { return XCTFail("A clean run is a status panel") }
        XCTAssertEqual(report.title, L10n.text("Metadata (XMP) complete"))
        XCTAssertEqual(report.detail, L10n.plural("%lld created", 1), "One count line, zero counts left out")
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.exportFlow, "The flow ends with the clean report")
        XCTAssertFalse(store.isExportResultPending)
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertEqual(store.xmpPublicationState, .idle)
        store.dismissStatusNotice()

        // A run that can't write its sidecar: the counts reopen the sheet.
        for sidecar in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where sidecar.pathExtension.lowercased() == "xmp" {
            try FileManager.default.removeItem(at: sidecar)
        }
        store.presentExportForTesting(exporter: ExportManager(), mode: .metadataXMP)
        let planID = try await preflight()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        store.startXMPPublication(planID: planID)
        try await wait("written with problems") {
            if case .finished = store.xmpPublicationState { return true }
            return false
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        if case .finished(let result) = store.xmpPublicationState { XCTAssertFalse(result.isClean, "\(result)") }
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.statusNotice)
        XCTAssertTrue(store.isExportResultPending, "A report with problems is a sheet")
        XCTAssertFalse(store.isExportResultPresentable, "after the setup sheet's dismissal")
        store.exportSheetDidDismiss()
        store.presentPendingExportResult()
        XCTAssertTrue(store.isExportPresented)
        XCTAssertEqual(store.exportFlow?.setup.mode, .metadataXMP, "The sheet reopens in XMP mode")
        store.followUpSheetDidAttach()
        XCTAssertFalse(store.isProgressFlowLocking)
        let flow = try XCTUnwrap(store.exportFlow)
        store.resetXMPPublication()
        store.isExportPresented = false
        store.endExportFlow(flow)

        // A folder change or Quit cancels the writing: no result, no flow.
        store.presentExportForTesting(exporter: ExportManager(), mode: .metadataXMP)
        store.startXMPPublication(planID: try await preflight())
        await store.cancelAndAwaitXMPPublication()
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.exportFlow)
        XCTAssertFalse(store.isExportResultPending)
        XCTAssertEqual(store.xmpPublicationState, .idle)
    }
}
