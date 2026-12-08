import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// An Export result belongs to its session, not to SessionView: it is
/// presented from RootView, stays up through the refresh that follows
/// recovery, is retired with a lost session, and Quit withdraws it and
/// releases its destinations.
@MainActor
final class ExportResultLifecycleTests: XCTestCase {
    private func wait(_ what: String, seconds: Int = 8, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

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
        try await wait("ready") { if case .ready = store.phase { return store.items.count == 2 }; return false }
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
        try await wait("setup sheet") { window.attachedSheet != nil }
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: true,
                           interruptionMessage: "The destination disconnected.")
        exporter.state = .finished(outcome(recovery: true, root: root))
        XCTAssertTrue(store.isExportResultPending)
        try await wait("setup sheet ends") { window.attachedSheet == nil }
        try await OffscreenRoot.settle(window)
        XCTAssertFalse(store.isExportPresented, "The result waits for recovery")
        XCTAssertTrue(store.isProgressFlowLocking)

        recoveryDone.isSet = true
        try await wait("refresh held while the result attaches") {
            gate.entered && window.attachedSheet != nil && !store.isExportResultPending
        }
        if case .scanning = store.phase {} else { XCTFail("The refresh is still scanning: \(store.phase)") }
        let result = window.attachedSheet
        XCTAssertFalse(store.isProgressFlowLocking, "The lock passed to the result sheet")
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(shows(L10n.text("Copy interrupted"), in: result), "Recovery finished, and the result says so")

        gate.release.signal()
        try await wait("refresh done") { if case .ready = store.phase { return true }; return false }
        try await OffscreenRoot.settle(window)
        XCTAssertTrue(window.attachedSheet === result, "The same result sheet stays up through the refresh")
        XCTAssertTrue(store.isExportPresented)
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true], "The setup sheet, then one result sheet")

        store.isExportPresented = false
        try await wait("result closes") { window.attachedSheet == nil && store.exportFlow == nil }
        XCTAssertFalse(store.isSessionCommandPresentationActive)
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
        try await wait("recovery ends") { !store.isRecoveringInterruptedOperations }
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

    /// Quit withdraws a result that is waiting or requested but not
    /// attached, and ends its finished flow at once, releasing every
    /// destination it held, so a Quit cancelled after a failed save leaks
    /// nothing and shows nothing.
    func testQuitWithdrawsARequestedResultAndReleasesItsDestinations() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let accesses = AccessCounter()
        for requestsSheet in [false, true] {
            let exporter = ExportManager(makeFolderAccess: { .init(url: $0, resourceAccess: accesses.access) })
            exporter.retainRoutingDestinationAccess(fixture.root, for: UUID())
            XCTAssertEqual(accesses.active, 1)
            runCopy(store, exporter: exporter, result: outcome(recovery: false, root: fixture.root))
            store.exportSheetDidDismiss()
            XCTAssertTrue(store.isExportResultPending)
            if requestsSheet {
                store.presentPendingExportResult()
                XCTAssertTrue(store.isExportPresented, "Requested, not yet attached")
            }
            store.beginTerminationPreparation()
            XCTAssertFalse(store.isExportPresented, "Quit withdraws the requested sheet")
            XCTAssertFalse(store.isExportResultPending)
            XCTAssertNil(store.exportFlow, "The finished flow ends")
            XCTAssertEqual(accesses.active, 0, "Its destinations are released")
            XCTAssertFalse(store.isProgressFlowLocking)

            // The final save failed and the photographer cancelled Quit.
            store.cancelTerminationPreparation()
            await store.cancelAndAwaitXMPPublication()
            store.presentPendingExportResult()
            XCTAssertFalse(store.isExportPresented, "Nothing reappears")
            XCTAssertEqual(accesses.active, 0)
        }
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
            try await wait("setup sheet") { window.attachedSheet != nil }
            if finishes {
                XCTAssertTrue(store.exportWillStart(mode: .copy))
                exporter.state = .working(mode: .copy, completedBytes: 0, totalBytes: 100)
                try await wait("handed off") { window.attachedSheet == nil }
                store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
                exporter.state = .finished(outcome(recovery: false, root: fixture.root))
                try await wait("result sheet") { window.attachedSheet != nil && store.isExportPresented }
                XCTAssertEqual(accesses.active, 1, "The result keeps its destination until Done")
            }
            store.isExportPresented = false
            try await wait("flow ends") { window.attachedSheet == nil && store.exportFlow == nil }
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
}
