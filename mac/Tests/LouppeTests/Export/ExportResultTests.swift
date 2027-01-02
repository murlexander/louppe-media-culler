import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Louppe

/// An Export result belongs to its session, not to SessionView: it is
/// presented from RootView, stays up through the refresh that follows
/// recovery, is retired with a lost session, and Quit withdraws it and
/// releases its destinations.
@MainActor
final class ExportResultTests: XCTestCase {
    private func openDisposableFolder() async throws -> (SessionStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe-ExportResult-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: photos.appendingPathComponent("Original.png"))
        try png.write(to: photos.appendingPathComponent("Second.png"))
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backup")),
            saveTrailingDelay: 0.01, saveMaximumDelay: 0.02,
            operationJournalDirectory: root.appendingPathComponent("Journals"))
        store.announce = { _ in }
        store.openFolder(photos)
        try await waitUntil("ready", timeout: .seconds(8)) { if case .ready = store.phase { return store.items.count == 2 }; return false }
        return (store, root)
    }

    private func outcome(recovery: Bool, root: URL) -> ExportManager.Outcome {
        .init(mode: .copy, files: 1, failedPhotos: recovery ? 0 : 1, inconsistentPhotos: 0, cancelled: false,
              cancellationReason: nil, journalFailure: false, recoveryRequired: recovery,
              failureMessage: recovery ? "The destination disconnected." : nil,
              destination: root, destinations: [root], xmpSummary: nil)
    }

    /// Starts a Copy on the panel and finishes it with `result`.
    private func runCopy(_ store: SessionStore, exporter: ExportManager, result: ExportManager.Outcome) {
        store.presentExportForTesting(exporter: exporter)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: result.recoveryRequired,
                           interruptionMessage: result.failureMessage)
        exporter.state = .finished(result)
    }

    private func shows(_ text: String, in window: NSWindow?) -> Bool {
        guard let view = window?.contentView else { return false }
        return SelectionInteractionFixture.elements(view).contains {
            SelectionInteractionFixture.label($0) == text
                || ($0.responds(to: NSSelectorFromString("accessibilityValue"))
                    && $0.value(forKey: "accessibilityValue") as? String == text)
        }
    }

    private final class ScanGate: @unchecked Sendable {
        private let lock = NSLock()
        private var hasEntered = false
        let release = DispatchSemaphore(value: 0)
        var entered: Bool { lock.lock(); defer { lock.unlock() }; return hasEntered }
        func enter() {
            lock.lock()
            let first = !hasEntered
            hasEntered = true
            lock.unlock()
            if first { _ = release.wait(timeout: .now() + 10) }
        }
    }

    /// A Copy that needs recovery: the result sheet opens after recovery,
    /// while its same-folder refresh is still scanning, and stays up through
    /// it. It says recovery finished, and the lock passed to it.
    func testARecoveredCopyResultStaysUpThroughItsRefresh() async throws {
        let (store, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        store.progressPanelMountDelay = .seconds(600)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let gate = ScanGate()
        defer { gate.release.signal() }
        let recoveryDone = Flag()
        store.operationRecoveryWillFinishForTesting = {
            while !recoveryDone.isSet { try? await Task.sleep(for: .milliseconds(10)) }
        }
        store.openingWorkerHooksForTesting = .init(willBeginStage: { stage in
            if stage == .discovery { gate.enter() }
        })
        let exporter = ExportManager()
        store.presentExportForTesting(exporter: exporter)
        try await waitUntil("setup sheet", timeout: .seconds(8)) { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: true,
                           interruptionMessage: "The destination disconnected.")
        exporter.state = .finished(outcome(recovery: true, root: root))
        XCTAssertTrue(store.isExportResultPending)
        try await waitUntil("setup sheet ends", timeout: .seconds(8)) { window.attachedSheet == nil }
        try await OffscreenRoot.settle(window)
        XCTAssertFalse(store.isExportPresented, "The result waits for recovery")
        XCTAssertTrue(store.isProgressFlowLocking)

        recoveryDone.isSet = true
        try await waitUntil("refresh held while the result attaches", timeout: .seconds(8)) {
            gate.entered && window.attachedSheet != nil && !store.isExportResultPending
        }
        if case .scanning = store.phase {} else { XCTFail("The refresh is still scanning: \(store.phase)") }
        let result = window.attachedSheet
        XCTAssertFalse(store.isProgressFlowLocking, "The lock passed to the result sheet")
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(shows(L10n.text("Copy interrupted"), in: result), "Recovery finished, and the result says so")

        gate.release.signal()
        try await waitUntil("refresh done", timeout: .seconds(8)) { if case .ready = store.phase { return true }; return false }
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(window.attachedSheet === result, "The same result sheet stays up through the refresh")
        XCTAssertTrue(store.isExportPresented)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true], "The setup sheet, then one result sheet")

        store.isExportPresented = false
        try await waitUntil("result closes", timeout: .seconds(8)) { window.attachedSheet == nil && store.exportFlow == nil }
        XCTAssertFalse(store.isSessionCommandPresentationActive)
    }

    func testAFinishedMoveRemovesItsPhotosAndEndsUndo() {
        func store(_ names: [String]) -> SessionStore {
            let store = SessionStore()
            store.items = names.map {
                PhotoItem(id: $0, primaryURL: URL(fileURLWithPath: "/tmp/\($0)"), pairedURL: nil,
                          captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
            }
            store.sort = PhotoSort(key: .name, ascending: true)
            return store
        }
        let names = (0..<10).map { "IMG_\($0).JPG" }
        let some = store(names)
        for index in 0..<4 { some.items[index].rating = .yes }
        some.rate(.no)
        XCTAssertTrue(some.canUndo)

        XCTAssertTrue(some.exportWillStart(mode: .copy))
        XCTAssertTrue(some.isCopyingExport && some.isFileOperationRunning)
        XCTAssertFalse(some.exportWillStart(mode: .move), "one file operation at a time")
        some.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        XCTAssertFalse(some.isFileOperationRunning)

        XCTAssertTrue(some.exportWillStart(mode: .move))
        XCTAssertTrue(some.isMovingExport)
        some.finishExport(mode: .move, movedIDs: Array(names[..<4]), requiresRecovery: false)
        XCTAssertFalse(some.isMovingExport)
        XCTAssertEqual(some.items.map(\.id), Array(names[4...]))
        XCTAssertEqual(some.yesCount, 0)
        XCTAssertEqual(some.visibleIndices.count, 6)
        XCTAssertTrue(some.items.indices.contains(some.currentIndex))
        XCTAssertFalse(some.canUndo, "the undo steps name photos that left")

        let all = store(["ONLY.JPG"])
        XCTAssertTrue(all.exportWillStart(mode: .move))
        all.finishExport(mode: .move, movedIDs: ["ONLY.JPG"], requiresRecovery: false)
        XCTAssertTrue(all.items.isEmpty)
        XCTAssertEqual(all.emptySessionReason, .movedOut)
        XCTAssertFalse(all.canUndo)
    }

    /// A refresh that loses the session (the source is gone and Louppe
    /// returns to Welcome) retires a result still waiting or requested but
    /// not attached, and releases the lock it held.
    func testALostSessionRetiresItsResultAndUnlocks() async throws {
        let (store, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        // Waiting for recovery.
        let waiting = ExportManager()
        let recoveryDone = Flag()
        store.operationRecoveryWillFinishForTesting = {
            while !recoveryDone.isSet { try? await Task.sleep(for: .milliseconds(10)) }
        }
        runCopy(store, exporter: waiting, result: outcome(recovery: true, root: root))
        store.exportSheetDidDismiss()
        XCTAssertTrue(store.isExportResultPending)
        XCTAssertTrue(store.isProgressFlowLocking)
        store.phase = .welcome
        XCTAssertFalse(store.isExportResultPending)
        XCTAssertNil(store.exportFlow)
        XCTAssertFalse(store.isExportPresented)
        XCTAssertFalse(store.isProgressFlowLocking, "No sheet will attach, so the lock ends here")
        XCTAssertEqual(waiting.state, .summary, "Its worker and destinations are released")
        recoveryDone.isSet = true
        try await waitUntil("recovery ends", timeout: .seconds(8)) { !store.isRecoveringInterruptedOperations }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(store.isExportPresented, "Nothing reopens after recovery")

        // Requested but not yet attached: the sheet request is withdrawn.
        let (second, secondRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        let requested = ExportManager()
        runCopy(second, exporter: requested, result: outcome(recovery: false, root: secondRoot))
        second.exportSheetDidDismiss()
        second.presentPendingExportResult()
        XCTAssertTrue(second.isExportPresented)
        second.phase = .welcome
        XCTAssertFalse(second.isExportPresented)
        XCTAssertNil(second.exportFlow)
        XCTAssertFalse(second.isProgressFlowLocking)
    }

    /// Root's sheet dismissal ends the flow: Cancel on the setup and Done
    /// on a reopened result each release every destination it held.
    func testCancelAndDoneReleaseTheFlowsDestinations() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        let accesses = AccessCounter()
        for finishes in [false, true] {
            let exporter = ExportManager(makeFolderAccess: { .init(url: $0, resourceAccess: accesses.access) })
            exporter.retainRoutingDestinationAccess(fixture.root, for: UUID())
            XCTAssertEqual(accesses.active, 1)
            store.presentExportForTesting(exporter: exporter)
            try await waitUntil("setup sheet", timeout: .seconds(8)) { window.attachedSheet != nil }
            if finishes {
                XCTAssertTrue(store.exportWillStart(mode: .copy))
                exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
                try await waitUntil("handed off", timeout: .seconds(8)) { window.attachedSheet == nil }
                store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
                exporter.state = .finished(outcome(recovery: false, root: fixture.root))
                try await waitUntil("result sheet", timeout: .seconds(8)) { window.attachedSheet != nil && store.isExportPresented }
                XCTAssertEqual(accesses.active, 1, "The result keeps its destination until Done")
            }
            store.isExportPresented = false
            try await waitUntil("flow ends", timeout: .seconds(8)) { window.attachedSheet == nil && store.exportFlow == nil }
            XCTAssertEqual(accesses.active, 0, finishes ? "Done releases" : "Cancel releases")
        }
    }

    @MainActor private final class Flag { var isSet = false }

    private final class AccessCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var active: Int { lock.lock(); defer { lock.unlock() }; return count }
        var access: SecurityScopedResourceAccess {
            .init(start: { _ in
                self.lock.lock(); defer { self.lock.unlock() }
                self.count += 1
                return true
            }, stop: { _ in
                self.lock.lock(); defer { self.lock.unlock() }
                self.count -= 1
            })
        }
    }

    private func panelOutcome(cancelled: Bool = false, failed: Int = 0, root: URL) -> ExportManager.Outcome {
        .init(mode: .copy, files: 2, failedPhotos: failed, inconsistentPhotos: 0, cancelled: cancelled,
              cancellationReason: cancelled ? .userConfirmed : nil, journalFailure: false, recoveryRequired: false,
              failureMessage: nil, destination: root, destinations: [root], xmpSummary: nil)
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

    /// Copy runs on the panel: the sheet closes. Space and other keys do
    /// nothing until Tab focuses the ✕; Space or Escape then asks "Stop
    /// copying?" at Root, whose dialog owns Escape. A stopped Copy that
    /// finishes under the dialog closes it and reopens the sheet once, on
    /// its result, with the window locked until it attaches.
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
        try await waitUntil("setup sheet", timeout: .seconds(8)) { window.attachedSheet != nil }
        let setup = window.attachedSheet

        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 10, totalBytes: 100)
        XCTAssertFalse(store.isExportPresented, "The sheet hands the job to the panel")
        XCTAssertEqual(store.progressFlow?.kind, .export)
        XCTAssertTrue(store.isProgressFlowLocking)
        XCTAssertNotNil(store.exportFlow, "The flow outlives its sheet")
        XCTAssertEqual(store.progressPanelState?.headline, L10n.text("Copying media…"))
        try await waitUntil("setup sheet ends", timeout: .seconds(8)) { window.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(250))
        try await OffscreenRoot.settle(window)

        // Real keys: only Tab, then Space, reach the panel's ✕.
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
        try await waitUntil("Space pressed the focused ✕", timeout: .seconds(8)) { exporter.isCopyStopConfirmationPresented }
        try await waitUntil("its dialog attaches", timeout: .seconds(8)) { window.attachedSheet != nil }
        let dialog = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(store.progressPanelState?.stop?.handlesEscape, false, "The dialog owns Escape")
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(pressEscape(in: dialog), "The dialog takes Escape")
        try await waitUntil("dialog ends", timeout: .seconds(8)) { window.attachedSheet == nil }
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented)
        if case .working = exporter.state {} else { XCTFail("Escape on the dialog keeps copying") }
        XCTAssertEqual(store.currentIndex, index)

        // Escape on the panel asks again; the stopped Copy finishes under it.
        // The ✕ takes Escape back on the next view update after the dialog
        // ends, which a loaded runner hasn't drawn yet, so press until it does.
        try await waitUntil("the panel takes Escape again", timeout: .seconds(8)) { pressEscape(in: window) }
        try await waitUntil("asked again", timeout: .seconds(8)) { window.attachedSheet != nil && exporter.isCopyStopConfirmationPresented }
        let releases = AttachLog()
        let watch = store.$isExportResultPending.dropFirst().sink { pending in
            MainActor.assumeIsolated { if !pending { releases.values.append(window.attachedSheet != nil) } }
        }
        defer { watch.cancel() }
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        exporter.state = .finished(panelOutcome(cancelled: true, root: fixture.root))
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented, "The finish closes the dialog")
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.exportCompletionNotice, "A stopped Copy is not a clean result")
        XCTAssertTrue(store.isProgressFlowLocking, "Locked until the result sheet attaches")
        try await waitUntil("result sheet", timeout: .seconds(8)) {
            window.sheetBeganOnFreeWindow.count == 4 && store.isExportPresented && window.attachedSheet != nil
        }
        try await Task.sleep(for: .milliseconds(300))
        try await OffscreenRoot.settle(window)
        XCTAssertFalse(window.attachedSheet === setup)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true, true, true],
                       "Setup, the dialog twice, then exactly one result")
        XCTAssertEqual(releases.values, [true])
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertEqual(exporter.state, .finished(panelOutcome(cancelled: true, root: fixture.root)), "The sheet shows the result")

        store.isExportPresented = false
        try await waitUntil("result closes", timeout: .seconds(8)) { window.attachedSheet == nil && store.exportFlow == nil }
        XCTAssertEqual(exporter.state, .summary, "Ending the flow resets its worker")
        XCTAssertFalse(store.isSessionCommandPresentationActive)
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
        XCTAssertEqual(added.title, L10n.text("Added to the album"))
        XCTAssertEqual(added.detail, L10n.plural("%lld items added to %@", 12, arguments: ["Keepers"]))
        XCTAssertNil(album(.partial, verified: 6))
        XCTAssertNil(album(.cancelled, verified: 6))
        XCTAssertNil(album(.failed, verified: 0))
        XCTAssertNil(album(verified: 11))
        XCTAssertNil(album(missing: 1))
        XCTAssertNil(album(message: "The destination album or its location could not be verified."))
        XCTAssertNil(album(path: nil))
    }

    /// Writing sidecars runs on the panel. A clean run reports its counts in
    /// the status panel; a run with problems reopens the sheet in XMP mode on
    /// its counts. A folder change or Quit retires it with no result.
    func testMetadataXMPWritesOnThePanelAndReopensOnItsReport() async throws {
        let folder = try temporaryFolder("XMPPanel")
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
            try await waitUntil("review", timeout: .seconds(8)) {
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
        try await waitUntil("written clean", timeout: .seconds(8)) { store.statusNotice != nil }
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
        // The owner starts in Copy mode: the handoff itself switches it to XMP.
        store.presentExportForTesting(exporter: ExportManager())
        let planID = try await preflight()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        store.startXMPPublication(planID: planID)
        try await waitUntil("written with problems", timeout: .seconds(8)) {
            if case .finished = store.xmpPublicationState { return true }
            return false
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        if case .finished(let result) = store.xmpPublicationState { XCTAssertFalse(result.isClean, "\(result)") }
        XCTAssertNil(store.progressFlow)
        XCTAssertNil(store.statusNotice)
        XCTAssertTrue(store.isExportResultPending, "A report with problems is a sheet")
        store.exportSheetDidDismiss()
        store.presentPendingExportResult()
        XCTAssertTrue(store.isExportPresented)
        XCTAssertEqual(store.exportFlow?.mode, .metadataXMP, "The sheet reopens in XMP mode")
        store.followUpSheetDidAttach()
        XCTAssertFalse(store.isProgressFlowLocking)
        store.resetXMPPublication()
        store.isExportPresented = false
        store.endExportFlow()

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
