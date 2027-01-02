import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Louppe

/// A Rename, Organize or restore hands its job from the setup sheet to the
/// glass progress panel; a clean result stays in the session's status panel
/// until closed, and a result with problems gets its own sheet.
@MainActor
final class SourceOperationPanelTests: XCTestCase {
    private func outcome(moved: Int = 3, failed: Int = 0, message: String? = nil, undo: Bool = false) -> SourceOrganizationOutcome {
        SourceOrganizationOutcome(movedFiles: moved, failedItems: failed, message: message, wasUndo: undo)
    }

    /// The refresh after a Rename still holds its Undo, so Esc closes the panel
    /// and never the folder: that would lose the Undo.
    func testEscDuringTheRefreshKeepsTheFolderAndUndo() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (window, close) = mountRootView(store)
        defer { close() }
        let gate = ScanGate()
        defer { gate.release.signal() }
        store.openingWorkerHooksForTesting = .init(willBeginStage: { stage in
            if stage == .discovery { gate.enter() }
        })
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("refresh held with the panel published") { gate.entered && store.hasStatusNotice }
        try await settleWindow(window)
        func escape() throws {
            _ = window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        }
        try escape()
        XCTAssertFalse(store.hasStatusNotice, "Esc closes the panel")
        try await settleWindow(window)
        try escape()
        guard case .scanning = store.phase else { return XCTFail("Esc left the folder") }
        gate.release.signal()
        try await waitUntil("refreshed") { if case .ready = store.phase { return store.canUndo }; return false }
        store.undo()
        try await waitUntil("restored") { FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path) }
    }

    /// A real Rename through the real RootView, with the refresh after it
    /// held at its discovery stage: the Rename sheet really ends before the
    /// panel is announced (once), the panel shows over the scanning view and
    /// stays, Undo follows the change's own undo record,
    /// and clicking the panel's Undo replaces it with the restore's panel.
    func testCleanRenameThroughRootViewAndUndoFromThePanel() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (window, close) = mountRootView(store)
        defer { close() }
        var spoken: [String] = []
        store.announce = { [weak window] text in
            XCTAssertNil(window?.attachedSheet, "Announced while the sheet was still attached")
            spoken.append(text)
        }
        // The real workers' speed doesn't decide what is spoken: no panel shows.
        store.progressPanelMountDelay = .seconds(600)
        let gate = ScanGate()
        defer { gate.release.signal() }

        store.presentMetadataFileRenaming()
        try await waitUntil("rename sheet", timeout: .seconds(10)) { window.attachedSheet != nil }
        XCTAssertEqual(window.attachedSheet?.alphaValue, 0, "The test sheet stays invisible")
        store.openingWorkerHooksForTesting = .init(willBeginStage: { stage in
            if stage == .discovery { gate.enter() }
        })
        store.startSourceRename(try renamePlan(store))

        // The refresh is held: the session view is gone, the scanning view shows.
        try await waitUntil("refresh held with the panel published", timeout: .seconds(10)) {
            gate.entered && store.sourceOperationNotice != nil
        }
        guard case .scanning = store.phase else { return XCTFail("The refresh is running") }
        XCTAssertFalse(store.isRenamePresented)
        let notice = try XCTUnwrap(store.sourceOperationNotice)
        // Spoken once the sheet has left the window, still during the refresh;
        // no Undo exists yet, so the speech has no ⌘Z reminder.
        try await waitUntil("announcement during the held refresh", timeout: .seconds(10)) { !spoken.isEmpty }
        guard case .scanning = store.phase else { return XCTFail("Still refreshing") }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(spoken, ["Files renamed, 1 file renamed"])
        try await settleWindow(window)
        XCTAssertTrue(control(L10n.text("Close"), in: window), "The panel shows over the scanning view")
        XCTAssertFalse(store.isNextUndo(of: notice))
        XCTAssertFalse(control(L10n.text("Undo"), in: window), "No Undo until the refresh lands the record")

        gate.release.signal()
        try await waitUntil("refreshed", timeout: .seconds(10)) {
            if case .ready = store.phase { return !store.isFileOperationRunning && store.isNextUndo(of: notice) }
            return false
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Renamed.png").path))
        XCTAssertEqual(store.sourceOperationNotice?.id, notice.id, "The refresh keeps the panel")
        try await settleWindow(window)
        XCTAssertTrue(control(L10n.text("Undo"), in: window))

        // A newer rating is the next step: Undo hides, and the
        // panel's Undo entry point refuses to pop the rating.
        let ratedID = try XCTUnwrap(store.items.first?.id)
        store.rate(.yes, at: 0)
        XCTAssertFalse(store.isNextUndo(of: notice))
        store.undoSourceChange(recordID: notice.undoRecordID)
        XCTAssertEqual(store.items.first { $0.id == ratedID }?.rating, .yes, "The rating stays")
        try await settleWindow(window)
        XCTAssertFalse(control(L10n.text("Undo"), in: window))
        store.undo() // ⌘Z undoes the rating, the next step.
        XCTAssertTrue(store.isNextUndo(of: notice))
        try await settleWindow(window)

        // The mounted panel's Undo restores the rename; its clean result is a new panel.
        try SelectionInteractionFixture.clickControl(L10n.text("Undo"), in: try XCTUnwrap(window.contentView), window: window)
        try await waitUntil("restore announced", timeout: .seconds(10)) { spoken.count == 2 }
        XCTAssertEqual(spoken, ["Files renamed, 1 file renamed", "Previous filenames restored, 1 file restored"])
        try await waitUntil("restore panel", timeout: .seconds(10)) {
            if case .ready = store.phase {
                return store.sourceOperationNotice?.outcome.wasUndo == true && !store.isFileOperationRunning
            }
            return false
        }
        let restore = try XCTUnwrap(store.sourceOperationNotice)
        XCTAssertNotEqual(restore.id, notice.id)
        XCTAssertEqual(restore.title, L10n.text("Previous filenames restored"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path))
        try await settleWindow(window)
        XCTAssertFalse(control(L10n.text("Undo"), in: window), "A restore offers only Close")
    }

    /// A manual reload clears the rename's undo record but keeps the panel;
    /// a later rating must not bring Undo or the reminder back.
    func testReloadRemovesTheRecordAndUndoStaysHidden() async throws {
        let (store, _, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (window, close) = mountRootView(store)
        defer { close() }
        store.presentMetadataFileRenaming()
        try await waitUntil("rename sheet", timeout: .seconds(10)) { window.attachedSheet != nil }
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("refreshed", timeout: .seconds(10)) {
            if case .ready = store.phase, let notice = store.sourceOperationNotice {
                return !store.isFileOperationRunning && store.isNextUndo(of: notice)
            }
            return false
        }
        let notice = try XCTUnwrap(store.sourceOperationNotice)
        XCTAssertGreaterThan(store.undoHistory.steps.count, 0)

        store.rescan()
        try await waitUntil("reloaded", timeout: .seconds(10)) {
            if case .ready = store.phase { return !store.isFileOperationRunning }
            return false
        }
        XCTAssertEqual(store.sourceOperationNotice?.id, notice.id, "The panel stays")
        XCTAssertEqual(store.undoHistory.steps.count, 0, "Reload removed the rename's undo record")
        store.rate(.yes, at: 0)
        XCTAssertTrue(store.canUndo)
        XCTAssertFalse(store.isNextUndo(of: notice))
        try await settleWindow(window)
        XCTAssertFalse(control(L10n.text("Undo"), in: window))
    }

    /// The Rename and Organize sheets belong to their folder's session:
    /// opening another folder retires an open result and its outcome.
    func testSourceSheetsRetireWithAnotherFolder() async throws {
        let problem = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1, message: nil, wasUndo: false)
        let (other, _, otherRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherFolder = try XCTUnwrap(other.sourceFolder)
        let (second, _, secondRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        second.isRenamePresented = true
        second.presentSourceOperationProblemForTesting(kind: .rename, outcome: problem)
        second.openFolder(otherFolder)
        try await waitUntil("other folder", timeout: .seconds(10)) {
            if case .ready = second.phase { return second.sourceFolder?.standardizedFileURL == otherFolder.standardizedFileURL }
            return false
        }
        XCTAssertFalse(second.isRenamePresented, "Opening another folder retires the sheet")
        XCTAssertNil(second.sourceOperationProblem, "and the problem sheet")
    }

    /// The problem sheet's Undo is bound to its change like the panel's: a
    /// later rating hides it and the reminder, and activation re-checks.
    func testProblemSheetUndoFollowsItsOwnRecord() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        store.presentMetadataFileRenaming()
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed", timeout: .seconds(10)) {
            if case .ready = store.phase, let id = store.lastSourceOperationOutcomeForTesting?.undoRecordID {
                return !store.isFileOperationRunning && store.isNextUndo(recordID: id)
            }
            return false
        }
        let recordID = try XCTUnwrap(store.lastSourceOperationOutcomeForTesting?.undoRecordID)
        // The same change, reported with a problem: it stays in the sheet.
        let partial = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1, message: nil, wasUndo: false,
                                                undoRecordID: recordID)
        let host = NSHostingView(rootView: SourceFileOperationOutcomeView(store: store, outcome: partial,
            kind: .rename, done: {}).frame(width: 540).environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 540, height: host.fittingSize.height))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        func has(_ text: String) -> Bool {
            SelectionInteractionFixture.elements(host).contains {
                SelectionInteractionFixture.label($0) == text
                    || ($0.responds(to: NSSelectorFromString("accessibilityValue"))
                        && $0.value(forKey: "accessibilityValue") as? String == text)
            }
        }
        // The reminder sits in the sheet's scroll view, which offscreen
        // accessibility can't reach; it follows the same `isNextUndo`.
        XCTAssertTrue(store.isNextUndo(recordID: recordID))
        XCTAssertTrue(has(L10n.text("Undo")))

        let ratedID = try XCTUnwrap(store.items.first?.id)
        store.rate(.yes, at: 0)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(store.isNextUndo(recordID: recordID), "A newer rating hides the reminder")
        XCTAssertFalse(has(L10n.text("Undo")), "A newer rating hides the sheet's Undo")
        store.undoSourceChange(recordID: recordID)
        XCTAssertEqual(store.items.first { $0.id == ratedID }?.rating, .yes, "Activation re-checks: the rating stays")

        store.undo() // ⌘Z undoes the rating.
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(has(L10n.text("Undo")))
        try SelectionInteractionFixture.clickControl(L10n.text("Undo"), in: host, window: window)
        XCTAssertTrue(store.isRenamingSource, "The sheet's Undo restores the rename")
        try await waitUntil("restored", timeout: .seconds(10)) {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path)
            }
            return false
        }
    }

    private func openDisposableFolder(holding saves: HeldSaves? = nil) async throws -> (SessionStore, URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe-SourcePanel-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: photos.appendingPathComponent("Original.png"))
        try png.write(to: photos.appendingPathComponent("Second.png"))
        let persistence = SessionPersistence(backupDirectory: root.appendingPathComponent("Backup"))
        await saves?.wrap(persistence)
        let store = SessionStore(
            persistence: saves ?? persistence,
            saveTrailingDelay: 0.01, saveMaximumDelay: 0.02,
            operationJournalDirectory: root.appendingPathComponent("Journals"))
        store.announce = { _ in }
        store.resultPanelVisibleDuration = .seconds(600)
        store.openFolder(photos)
        try await waitUntil("ready", timeout: .seconds(10)) { if case .ready = store.phase { return store.items.count == 2 }; return false }
        store.setIndex(0)
        return (store, photos, root)
    }

    private func renamePlan(_ store: SessionStore) throws -> SourceOrganizationPlan {
        let snapshot = try XCTUnwrap(store.sourceFileRenamingPlanningSnapshot(scope: .selected))
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: snapshot.sourceFolder, selectedItems: snapshot.selectedItems,
            familyContextItems: snapshot.familyContextItems,
            configuration: FileRenamingPlanner.sourceConfiguration(customBaseName: "Renamed"),
            knownOriginFolderPathBytesByFileID: snapshot.knownOriginFolderPathBytesByFileID)
        XCTAssertTrue(plan.canExecute)
        return plan
    }

    private func mountRootView(_ store: SessionStore) -> (NSWindow, () -> Void) {
        let window = SheetHidingWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1100, height: 760),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView(store: store).environment(\.accessibilityEnabled, true))
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
        return (window, { window.orderOut(nil); window.contentView = nil; window.close() })
    }

    private func settleWindow(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// A control with this accessibility label in the window's content.
    private func control(_ label: String, in window: NSWindow) -> Bool {
        SelectionInteractionFixture.elements(window.contentView!).contains {
            SelectionInteractionFixture.label($0) == label
        }
    }

    /// Holds the first refresh at its discovery stage until released.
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

    /// A result that needs recovery, with a real journal whose recovery
    /// restores a file: the panel goes, recovery runs (held here), its alert
    /// follows, and only then the problem sheet. The window stays locked
    /// throughout: Escape, a click and the close button do nothing until the
    /// problem sheet is done.
    func testRecoveryThenItsAlertThenTheProblemSheetWithTheWindowLocked() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (mounted, close) = mountRootView(store)
        defer { close() }
        let window = try XCTUnwrap(mounted as? SheetHidingWindow)
        // An interrupted rename of Second.png that recovery puts back.
        let journals = root.appendingPathComponent("Journals")
        try FileManager.default.createDirectory(at: journals, withIntermediateDirectories: true)
        let second = photos.appendingPathComponent("Second.png")
        let moved = photos.appendingPathComponent("Second-moved.png")
        let writer = try FileOperationJournal.start(kind: .renameSource, seeds: [
            .init(itemID: "Second", source: second, destination: moved,
                  expectedIdentity: try FileOperationJournal.captureIdentity(at: second)),
        ], directory: journals)
        try writer.mark(.started, fileAt: 0)
        try DurableFileIO.atomicExclusiveRename(from: second, to: moved)
        try writer.mark(.completed, fileAt: 0, identityAt: moved,
                        expectedIdentity: try FileOperationJournal.captureIdentity(at: moved))
        XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))

        let hold = RecoveryHold()
        store.operationRecoveryWillFinishForTesting = { await hold.wait() }
        store.presentMetadataFileRenaming()
        try await waitUntil("rename sheet", timeout: .seconds(10)) { window.attachedSheet != nil }
        let log = LockLog(store)
        let index = store.currentIndex
        store.sourceOrganizationResultForTesting = problemResult(recovery: true)
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("recovery held, Rename sheet gone", timeout: .seconds(10)) {
            hold.isWaiting && window.attachedSheet == nil
        }
        XCTAssertNotNil(store.sourceOperationProblem)
        XCTAssertNil(store.presentableSourceOperationProblem, "The problem waits for recovery")
        XCTAssertTrue(store.isProgressFlowLocking)
        try await settleWindow(window)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isEnabled, false, "Close waits too")
        // Real input before the problem sheet: none of it reaches the session.
        sendKey(53, "\u{1b}", in: window)
        let content = try XCTUnwrap(window.contentView)
        sendClick(at: CGPoint(x: content.bounds.midX, y: content.bounds.midY), in: window)
        sendClick(at: CGPoint(x: 60, y: content.bounds.height - 140), in: window)
        try await settleWindow(window)
        XCTAssertNotNil(store.sourceOperationProblem, "Escape didn't clear the result")
        XCTAssertEqual(store.currentIndex, index, "The click didn't reach the session")
        if case .welcome = store.phase { XCTFail("Escape didn't leave the session") }

        hold.release()
        try await waitUntil("recovery alert", timeout: .seconds(10)) { window.sheetBeganOnFreeWindow.count == 2 && window.attachedSheet != nil }
        XCTAssertTrue(store.operationRecoveryReportRequiresAcknowledgement, "The real recovery reported its journal")
        XCTAssertNil(store.presentableSourceOperationProblem, "The alert comes before the problem")
        XCTAssertTrue(store.isProgressFlowLocking)
        let ok = try XCTUnwrap(Self.button(L10n.text("OK"), in: try XCTUnwrap(window.attachedSheet?.contentView)))
        ok.performClick(nil)
        try await waitUntil("problem sheet after the alert", timeout: .seconds(10)) {
            window.sheetBeganOnFreeWindow.count == 3 && window.attachedSheet != nil
                && store.presentableSourceOperationProblem != nil
        }
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true, true], "Each sheet began on a window with no sheet")
        let started = try XCTUnwrap(log.entries.firstIndex { $0.locked }, "The job locked the window")
        XCTAssertTrue(log.entries[started...].allSatisfy(\.locked), "The command gate held from the job to the problem sheet")
        XCTAssertTrue(log.entries.contains { $0.recovering })
        XCTAssertFalse(log.entries.contains { $0.recovering && $0.problemPresentable })
        XCTAssertTrue(store.isProgressFlowLocking)

        store.dismissSourceOperationProblem()
        try await waitUntil("problem sheet ended", timeout: .seconds(10)) { window.attachedSheet == nil }
        XCTAssertFalse(store.isProgressFlowLocking)
        try await settleWindow(window)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isEnabled, true)
    }

    /// The setup sheet's actions wait for the save before the move: Escape
    /// and Cancel do nothing, and the files move only once the save lands.
    func testTheSetupSheetWaitsForTheSaveBeforeTheMove() async throws {
        let saves = HeldSaves()
        let (store, photos, root) = try await openDisposableFolder(holding: saves)
        defer { try? FileManager.default.removeItem(at: root) }
        let (mounted, close) = mountRootView(store)
        defer { close() }
        let window = try XCTUnwrap(mounted as? SheetHidingWindow)
        store.presentMetadataFileRenaming()
        try await waitUntil("rename sheet", timeout: .seconds(10)) { window.attachedSheet != nil }
        let plan = try renamePlan(store)
        await saves.hold()
        store.rate(.yes, at: 0)
        let log = LockLog(store)
        store.startSourceRename(plan)
        try await waitUntil("save held", timeout: .seconds(10)) { saves.heldNow > 0 }
        XCTAssertTrue(store.isSourceChangeSaving)
        let sheet = try XCTUnwrap(window.attachedSheet)
        try await settleWindow(sheet)
        let cancel = try XCTUnwrap(SelectionInteractionFixture.elements(try XCTUnwrap(sheet.contentView)).first {
            SelectionInteractionFixture.label($0) == L10n.text("Cancel")
        })
        XCTAssertEqual((cancel as AnyObject).value(forKey: "isAccessibilityEnabled") as? Bool, false, "Cancel waits")
        XCTAssertTrue(SelectionInteractionFixture.elements(try XCTUnwrap(sheet.contentView)).contains {
            [SelectionInteractionFixture.label($0), ($0 as AnyObject).value(forKey: "accessibilityValue") as? String]
                .contains(L10n.text("Saving review decisions…"))
        }, "The sheet says it is saving")
        sendKey(53, "\u{1b}", in: sheet)
        try await settleWindow(window)
        XCTAssertTrue(store.isRenamePresented, "Escape waits")

        XCTAssertTrue(log.flowOrigins.isEmpty, "Nothing moves while the save runs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path))

        await saves.release()
        try await waitUntil("renamed", timeout: .seconds(10)) {
            if case .ready = store.phase { return store.lastSourceOperationOutcomeForTesting != nil && !store.isFileOperationRunning }
            return false
        }
        XCTAssertFalse(store.isSourceChangeSaving)
        XCTAssertEqual(log.flowOrigins, [.sheet], "The rename ran on the panel after the save")
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Renamed.png").path))
    }

    /// Undo whose save fails moves nothing and starts no panel: the step
    /// stays next, the alert offers Retry, and Retry restores once the save
    /// works.
    func testUndoWithAFailedSaveOffersRetryAndKeepsTheStep() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        let manager = FileManager.default
        let backup = root.appendingPathComponent("Backup")
        defer {
            for url in [photos, backup] { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            try? manager.removeItem(at: root)
        }
        store.presentMetadataFileRenaming()
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed", timeout: .seconds(10)) {
            if case .ready = store.phase, let id = store.lastSourceOperationOutcomeForTesting?.undoRecordID {
                return !store.isFileOperationRunning && store.isNextUndo(recordID: id)
            }
            return false
        }
        let recordID = try XCTUnwrap(store.lastSourceOperationOutcomeForTesting?.undoRecordID)
        store.dismissStatusNotice()
        try manager.createDirectory(at: backup, withIntermediateDirectories: true)
        for url in [photos, backup] { try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path) }
        store.rate(.no, at: 0)
        store.undo() // the rating
        store.rate(.yes, at: 1)
        store.undo()
        XCTAssertTrue(store.isNextUndo(recordID: recordID))
        let log = LockLog(store)
        store.undo() // the rename, with a save that fails
        try await waitUntil("save failure", timeout: .seconds(10)) { store.sourceRestoreSaveFailure != nil && !store.isFileOperationRunning }
        XCTAssertTrue(log.flowOrigins.isEmpty, "No restore panel")
        XCTAssertFalse(store.isRenamePresented, "No setup sheet")
        XCTAssertTrue(store.isNextUndo(recordID: recordID), "The step stays next for ⌘Z")
        XCTAssertTrue(store.isSessionCommandPresentationActive, "The alert holds the session")
        XCTAssertTrue(manager.fileExists(atPath: photos.appendingPathComponent("Renamed.png").path))

        for url in [photos, backup] { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        store.retrySourceRestore()
        try await waitUntil("restored", timeout: .seconds(10)) {
            if case .ready = store.phase {
                return store.lastSourceOperationOutcomeForTesting?.wasUndo == true && !store.isFileOperationRunning
            }
            return false
        }
        XCTAssertNil(store.sourceRestoreSaveFailure)
        XCTAssertEqual(log.flowOrigins, [.undo])
        XCTAssertTrue(manager.fileExists(atPath: photos.appendingPathComponent("Original.png").path))
    }

    /// A save that fails before the files move keeps the Rename or Organize
    /// sheet with its error and Retry Saving; no flow starts and nothing moves.
    func testAFailedSaveKeepsTheSetupSheetAndStartsNoFlow() async throws {
        for kind in [SourceFileChangeKind.rename, .organization] {
            let (store, photos, root) = try await openDisposableFolder()
            let manager = FileManager.default
            let backup = root.appendingPathComponent("Backup")
            defer {
                for url in [photos, backup] { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
                try? manager.removeItem(at: root)
            }
            let plan: SourceOrganizationPlan
            if kind == .rename {
                store.presentMetadataFileRenaming()
                plan = try renamePlan(store)
            } else {
                store.presentSourceOrganization()
                let snapshot = try XCTUnwrap(store.sourceOrganizationPlanningSnapshot(scope: .all))
                plan = try SourceOrganizationPlanner.makePlan(sourceFolder: snapshot.sourceFolder,
                    selectedItems: snapshot.selectedItems, familyContextItems: snapshot.familyContextItems,
                    configuration: SourceOrganizationConfiguration.initial(hasMultipleTopLevelFolders: false),
                    knownOriginFolderPathBytesByFileID: snapshot.knownOriginFolderPathBytesByFileID)
                XCTAssertTrue(plan.canExecute, "\(plan.collisions)")
            }
            // Neither the folder's sidecar nor the backup can be written.
            try manager.createDirectory(at: backup, withIntermediateDirectories: true)
            for url in [photos, backup] { try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path) }
            store.rate(.yes, at: 0)
            let log = LockLog(store)
            store.sourceOrganizationResultForTesting = problemResult(recovery: false)
            if kind == .rename { store.startSourceRename(plan) } else { store.startSourceOrganization(plan) }
            try await waitUntil("save refused", timeout: .seconds(10)) { store.organizationError != nil && !store.isFileOperationRunning }
            XCTAssertTrue(kind == .rename ? store.isRenamePresented : store.isOrganizePresented,
                          "\(kind): the error stays in the setup sheet")
            XCTAssertTrue(log.flowOrigins.isEmpty, "\(kind): no flow started")
            XCTAssertNil(store.progressFlow)
            XCTAssertNil(store.sourceOperationProblem)
            XCTAssertNil(store.lastSourceOperationOutcomeForTesting)
            XCTAssertTrue(manager.fileExists(atPath: photos.appendingPathComponent("Original.png").path))

            // Offscreen accessibility can't read a Form's rows: the row itself,
            // then each sheet's use of it.
            let row = NSHostingView(rootView: SourceOperationSaveError(store: store, message: try XCTUnwrap(store.organizationError))
                .environment(\.accessibilityEnabled, true))
            let window = SelectionInteractionFixture.mount(row, size: CGSize(width: 600, height: 120))
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(row)
            XCTAssertTrue(SelectionInteractionFixture.elements(row).contains {
                SelectionInteractionFixture.label($0)?.contains(L10n.text("Retry Saving")) == true
            }, "\(kind): the error offers Retry Saving")
        }
        let rename = try appSource("RenameFilesView.swift")
        let organize = try appSource("OrganizeSourceView.swift")
        XCTAssertEqual(rename.components(separatedBy: "SourceOperationSaveError(").count - 1, 1,
                       "Rename's preview, shown in setup and review")
        XCTAssertEqual(organize.components(separatedBy: "SourceOperationSaveError(").count - 1, 2,
                       "Organize's preview and its move review")
    }

    /// Holds the session's saves on demand, around the real persistence.
    private final class HeldSaves: SessionPersistenceClient, @unchecked Sendable {
        private let lock = NSLock()
        private var real: SessionPersistence?
        private var holding = false
        private var held: [CheckedContinuation<Void, Never>] = []

        var heldNow: Int { lock.withLock { held.count } }

        func wrap(_ persistence: SessionPersistence) async { lock.withLock { real = persistence } }
        func hold() async { lock.withLock { holding = true } }
        func release() async {
            let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                holding = false
                defer { held = [] }
                return held
            }
            waiting.forEach { $0.resume() }
        }

        func save(_ session: SessionFile, for folder: URL, sequence: UInt64,
                  access: SessionPersistence.AccessContext) async -> SessionPersistence.SaveResult {
            if lock.withLock({ holding }) {
                await withCheckedContinuation { continuation in
                    let resumeNow = lock.withLock { () -> Bool in
                        guard holding else { return true }
                        held.append(continuation)
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            }
            return await lock.withLock { real! }.save(session, for: folder, sequence: sequence, access: access)
        }

        func read(for folder: URL, folderIdentity: SessionPersistence.SourceFolderIdentity,
                  legacySidecarRelocationAuthorization: SessionPersistence.LegacySidecarRelocationAuthorization?)
            async -> SessionPersistence.ReadResult {
            await lock.withLock { real! }.read(for: folder, folderIdentity: folderIdentity,
                legacySidecarRelocationAuthorization: legacySidecarRelocationAuthorization)
        }
    }

    /// Holds recovery after its worker, before its report lands.
    @MainActor
    private final class RecoveryHold {
        private(set) var isWaiting = false
        private var released = false

        func wait() async {
            isWaiting = true
            while !released { try? await Task.sleep(for: .milliseconds(10)) }
            isWaiting = false
        }

        func release() { released = true }
    }

    private static func button(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for subview in view.subviews { if let found = button(title, in: subview) { return found } }
        return nil
    }

    private func sendKey(_ code: UInt16, _ characters: String, in window: NSWindow) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }

    private func sendClick(at point: CGPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
        }
    }

    /// AppKit places a sheet of an offscreen window on a display: keep it
    /// transparent and click-through.
    private final class SheetHidingWindow: NSWindow {
        /// For each sheet begun, whether the window had no sheet then.
        private(set) var sheetBeganOnFreeWindow: [Bool] = []
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetBeganOnFreeWindow.append(attachedSheet == nil)
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginSheet(sheetWindow, completionHandler: handler)
        }
        override func beginCriticalSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetBeganOnFreeWindow.append(attachedSheet == nil)
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginCriticalSheet(sheetWindow, completionHandler: handler)
        }
    }

    /// The store's lock state after each turn that changed it.
    @MainActor
    private final class LockLog {
        struct Entry {
            let locked: Bool
            let recovering: Bool
            let problemPresentable: Bool
        }
        private(set) var entries: [Entry] = []
        /// Every flow begun, seen as it begins (even one that ends in the same turn).
        private(set) var flowOrigins: [ProgressFlow.Origin] = []
        private var subscription: AnyCancellable?
        private var flowSubscription: AnyCancellable?

        init(_ store: SessionStore) {
            flowSubscription = store.$progressFlow.dropFirst().sink { [weak self] flow in
                MainActor.assumeIsolated { if let flow { self?.flowOrigins.append(flow.origin) } }
            }
            subscription = store.objectWillChange.sink { [weak self, weak store] _ in
                Task { @MainActor [weak self, weak store] in
                    guard let self, let store else { return }
                    self.entries.append(Entry(locked: store.isSessionCommandPresentationActive,
                                              recovering: store.isRecoveringInterruptedOperations,
                                              problemPresentable: store.presentableSourceOperationProblem != nil))
                }
            }
        }
    }

    private func problemResult(recovery: Bool) -> SourceOrganizationResult {
        SourceOrganizationResult(movedItemIDs: [], movedFiles: 0, failedItems: 1, requiresRecovery: recovery,
                                 failureMessage: "Original.png could not be renamed.", undoRecord: nil)
    }


    func testPartialRenameAndOrganizeOfferWorkingUndo() async throws {
        for kind in [SourceFileChangeKind.rename, .organization] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("UIOutcome-\(UUID())")
            let media = root.appendingPathComponent("Photos")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            for name in ["A.txt", "B.txt"] { try Data(name.utf8).write(to: media.appendingPathComponent(name)) }
            let defaults = temporaryDefaults()
            let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                operationJournalDirectory: root.appendingPathComponent("Journals"), reviewDefaults: defaults)
            store.openFolder(media)
            try await waitUntil(timeout: .seconds(10)) { store.items.count == 2 && isReady(store) }
            let snapshot = try XCTUnwrap(store.sourceOrganizationPlanningSnapshot(scope: .all))
            let configuration = kind == .rename
                ? FileRenamingPlanner.sourceConfiguration(metadata: .initial)
                : SourceOrganizationConfiguration.initial(hasMultipleTopLevelFolders: false)
            let plan = try SourceOrganizationPlanner.makePlan(sourceFolder: media,
                selectedItems: snapshot.selectedItems, familyContextItems: snapshot.familyContextItems,
                configuration: configuration, knownOriginFolderPathBytesByFileID: [:])
            XCTAssertTrue(plan.canExecute, "\(plan.collisions)")
            if kind == .rename { store.startSourceRename(plan) } else { store.startSourceOrganization(plan) }
            try await waitUntil(timeout: .seconds(10)) { store.lastSourceOperationOutcomeForTesting != nil && isReady(store) && !store.isFileOperationRunning }
            XCTAssertEqual(store.lastSourceOperationOutcomeForTesting?.movedFiles, 2, store.lastSourceOperationOutcomeForTesting?.message ?? "")
            XCTAssertTrue(store.canUndo, "The completed files have a real undo record")
            // The result view accepts the worker's partial-success value. Use
            // its existing presentation seam without introducing filesystem
            // failures into this UI test (worker failures have separate owners).
            // It carries the real change's undo record, as the worker's does.
            let recordID = try XCTUnwrap(store.lastSourceOperationOutcomeForTesting?.undoRecordID,
                                         "The completed change names its undo record")
            let outcome = SourceOrganizationOutcome(movedFiles: 2, failedItems: 1,
                message: "Another item could not be changed.", wasUndo: false, undoRecordID: recordID)
            let host = NSHostingView(rootView: SourceFileOperationOutcomeView(store: store, outcome: outcome, kind: kind, done: {})
                .frame(width: 680, height: 400).environment(\.accessibilityEnabled, true))
            let window = mount(host, size: CGSize(width: 680, height: 400))
            defer { window.contentView = nil; window.close() }
            try await settle(host)
            let undo = try XCTUnwrap(elements(host).first { string($0, "accessibilityLabel") == "Undo" },
                                     "Partial success must offer Undo beside the result")
            let screen = try XCTUnwrap(undo.value(forKey: "accessibilityFrame") as? NSValue).rectValue
            let frame = window.convertFromScreen(screen)
            try click(CGPoint(x: frame.midX, y: frame.midY), window: window)
            try await waitUntil(timeout: .seconds(10)) { store.lastSourceOperationOutcomeForTesting?.wasUndo == true && isReady(store) && !store.isFileOperationRunning }
            XCTAssertEqual(try Data(contentsOf: media.appendingPathComponent("A.txt")), Data("A.txt".utf8))
            XCTAssertEqual(try Data(contentsOf: media.appendingPathComponent("B.txt")), Data("B.txt".utf8))
        }
    }

    func testResultsWithoutCompletedWorkOrAfterUndoHideUndo() async throws {
        let store = SessionStore()
        store.items = [PhotoItem(id: "A.JPG", primaryURL: URL(fileURLWithPath: "/tmp/A.JPG"),
            pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.rate(.yes, at: 0)
        XCTAssertTrue(store.canUndo)
        for outcome in [
            SourceOrganizationOutcome(movedFiles: 0, failedItems: 1, message: "No changes", wasUndo: false),
            SourceOrganizationOutcome(movedFiles: 1, failedItems: 0, message: nil, wasUndo: true)
        ] {
            let host = NSHostingView(rootView: SourceFileOperationOutcomeView(store: store, outcome: outcome,
                kind: .rename, done: {}).frame(width: 680, height: 400).environment(\.accessibilityEnabled, true))
            let window = mount(host, size: CGSize(width: 680, height: 400))
            defer { window.contentView = nil; window.close() }
            try await settle(host)
            XCTAssertFalse(elements(host).contains { string($0, "accessibilityLabel") == "Undo" })
        }
    }

    private func isReady(_ store: SessionStore) -> Bool {
        if case .ready = store.phase { return true }; return false
    }

    private func mount(_ host: NSView, size: CGSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
        return window
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func string(_ object: NSObject, _ name: String) -> String? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    private func elements(_ root: NSView) -> [NSObject] {
        var result: [NSObject] = []
        var visited = Set<ObjectIdentifier>()
        func walk(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            result.append(object)
            let selector = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: selector), let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] { children.forEach(walk) }
            if let view = object as? NSView { view.subviews.forEach(walk) }
        }
        walk(root)
        return result
    }

    private func click(_ point: CGPoint, window: NSWindow) throws {
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: time + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) { window.sendEvent(queued) }
    }
}
