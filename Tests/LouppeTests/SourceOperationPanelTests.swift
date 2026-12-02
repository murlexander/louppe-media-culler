import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// A clean Rename, Organize or restore result closes its sheet and stays in
/// the session's status panel until closed; problem results keep the sheet.
@MainActor
final class SourceOperationPanelTests: XCTestCase {
    private func outcome(moved: Int = 3, failed: Int = 0, message: String? = nil, undo: Bool = false) -> SourceOrganizationOutcome {
        SourceOrganizationOutcome(movedFiles: moved, failedItems: failed, message: message, wasUndo: undo)
    }

    func testOnlyCleanResultsBecomeNotices() throws {
        let rename = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(), error: nil))
        XCTAssertEqual(rename.title, L10n.text("Files renamed"))
        XCTAssertEqual(rename.detail, L10n.plural("%lld files renamed", 3))
        XCTAssertEqual(rename.reminder, L10n.text("Restore previous filenames with ⌘Z before closing this session."))
        let organize = try XCTUnwrap(SourceOperationNotice(kind: .organization, outcome: outcome(), error: nil))
        XCTAssertEqual(organize.reminder, L10n.text("Restore the previous layout with ⌘Z before closing this session."))
        let restore = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(undo: true), error: nil))
        XCTAssertEqual(restore.title, L10n.text("Previous filenames restored"))
        XCTAssertNil(restore.reminder, "A restore has no ⌘Z reminder")

        XCTAssertNil(SourceOperationNotice(kind: .rename, outcome: outcome(failed: 1), error: nil))
        XCTAssertNil(SourceOperationNotice(kind: .rename, outcome: outcome(message: "Kept its name."), error: nil))
        XCTAssertNil(SourceOperationNotice(kind: .organization, outcome: outcome(), error: "Could not save ratings."))
    }

    func testUndoMatchesTheResultSheetsConditions() throws {
        let rename = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(), error: nil, undoRecordID: UUID()))
        XCTAssertNotNil(SessionStatusPanel.undoAction(for: rename, isNextUndo: true, canUndo: true) {})
        XCTAssertEqual(SessionStatusPanel.undoAction(for: rename, isNextUndo: true, canUndo: false) {}?.isEnabled, false,
                       "Disabled while ⌘Z can't run (a file operation)")
        XCTAssertNil(SessionStatusPanel.undoAction(for: rename, isNextUndo: false, canUndo: true) {},
                     "Hidden when another step would undo")
        let nothingMoved = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(moved: 0), error: nil, undoRecordID: UUID()))
        XCTAssertNil(SessionStatusPanel.undoAction(for: nothingMoved, isNextUndo: true, canUndo: true) {})
        let restore = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(undo: true), error: nil, undoRecordID: UUID()))
        XCTAssertNil(restore.undoRecordID)
        XCTAssertNil(SessionStatusPanel.undoAction(for: restore, isNextUndo: true, canUndo: true) {},
                     "A restore offers only Close")
    }

    func testSourcePanelNeverClosesItself() async throws {
        var closed = 0
        let host = NSHostingView(rootView: SessionStatusPanel(title: "Files renamed", detail: "3 files renamed",
            lines: ["Restore previous filenames with ⌘Z before closing this session."],
            activity: L10n.text("Refreshing the session…"), closesAfter: nil, dismiss: { closed += 1 })
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: host.fittingSize)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(closed, 0)
        try SelectionInteractionFixture.clickControl(L10n.text("Close"), in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(closed, 1)
    }

    /// A real Rename through the real RootView, with the refresh after it
    /// held at its discovery stage: the Rename sheet really ends before the
    /// panel is announced (once), the panel shows over the scanning view and
    /// stays, Undo and the ⌘Z reminder follow the change's own undo record,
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
        let gate = ScanGate()
        defer { gate.release.signal() }
        let reminder = "Restore previous filenames with ⌘Z before closing this session."

        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        try await waitUntil("rename sheet") { window.attachedSheet != nil }
        XCTAssertEqual(window.attachedSheet?.alphaValue, 0, "The test sheet stays invisible")
        store.openingWorkerHooksForTesting = .init(willBeginStage: { stage in
            if stage == .discovery { gate.enter() }
        })
        store.startSourceRename(try renamePlan(store))

        // The refresh is held: the session view is gone, the scanning view shows.
        try await waitUntil("refresh held with the panel published") {
            gate.entered && store.sourceOperationNotice != nil
        }
        guard case .scanning = store.phase else { return XCTFail("The refresh is running") }
        XCTAssertFalse(store.isRenamePresented)
        let notice = try XCTUnwrap(store.sourceOperationNotice)
        // Spoken once the sheet has left the window, still during the refresh;
        // no Undo exists yet, so neither the line nor the speech has the reminder.
        try await waitUntil("announcement during the held refresh") { !spoken.isEmpty }
        guard case .scanning = store.phase else { return XCTFail("Still refreshing") }
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(spoken, ["Files renamed, 1 file renamed"])
        try await settleWindow(window)
        XCTAssertTrue(control(L10n.text("Close"), in: window), "The panel shows over the scanning view")
        XCTAssertFalse(shows(reminder, in: window), "No ⌘Z line while Undo is unavailable")
        XCTAssertFalse(store.isNextUndo(of: notice))
        XCTAssertFalse(control(L10n.text("Undo"), in: window), "No Undo until the refresh lands the record")

        gate.release.signal()
        try await waitUntil("refreshed") {
            if case .ready = store.phase { return !store.isFileOperationRunning && store.isNextUndo(of: notice) }
            return false
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Renamed.png").path))
        XCTAssertEqual(store.sourceOperationNotice?.id, notice.id, "The refresh keeps the panel")
        try await settleWindow(window)
        XCTAssertTrue(control(L10n.text("Undo"), in: window))
        XCTAssertTrue(shows(reminder, in: window), "The ⌘Z line shows with Undo")

        // A newer rating is the next step: Undo and the reminder hide, and the
        // panel's Undo entry point refuses to pop the rating.
        let ratedID = try XCTUnwrap(store.items.first?.id)
        store.rate(.yes, at: 0)
        XCTAssertFalse(store.isNextUndo(of: notice))
        store.undoSourceOperation(of: notice)
        XCTAssertEqual(store.items.first { $0.id == ratedID }?.rating, .yes, "The rating stays")
        try await settleWindow(window)
        XCTAssertFalse(control(L10n.text("Undo"), in: window))
        XCTAssertFalse(shows(reminder, in: window), "The ⌘Z line hides with Undo")
        store.undo() // ⌘Z undoes the rating, the next step.
        XCTAssertTrue(store.isNextUndo(of: notice))
        try await settleWindow(window)

        // The mounted panel's Undo restores the rename; its clean result is a new panel.
        try SelectionInteractionFixture.clickControl(L10n.text("Undo"), in: try XCTUnwrap(window.contentView), window: window)
        try await waitUntil("restore announced") { spoken.count == 2 }
        XCTAssertEqual(spoken, ["Files renamed, 1 file renamed", "Previous filenames restored, 1 file restored"])
        try await waitUntil("restore panel") {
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
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        try await waitUntil("rename sheet") { window.attachedSheet != nil }
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("refreshed") {
            if case .ready = store.phase, let notice = store.sourceOperationNotice {
                return !store.isFileOperationRunning && store.isNextUndo(of: notice)
            }
            return false
        }
        let notice = try XCTUnwrap(store.sourceOperationNotice)
        XCTAssertGreaterThan(store.undoStepCountForTesting, 0)

        store.rescan()
        try await waitUntil("reloaded") {
            if case .ready = store.phase { return !store.isFileOperationRunning }
            return false
        }
        XCTAssertEqual(store.sourceOperationNotice?.id, notice.id, "The panel stays")
        XCTAssertEqual(store.undoStepCountForTesting, 0, "Reload removed the rename's undo record")
        store.rate(.yes, at: 0)
        XCTAssertTrue(store.canUndo)
        XCTAssertFalse(store.isNextUndo(of: notice))
        try await settleWindow(window)
        XCTAssertFalse(control(L10n.text("Undo"), in: window))
    }

    /// A restore can finish before SwiftUI ever attaches its progress sheet:
    /// the result still shows, with no sheet or dismissal callback involved.
    func testResultShowsWhenNoSheetEverAttaches() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        // No view hosts the store: the sheet flags toggle with nothing attached.
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed") {
            if case .ready = store.phase, let notice = store.sourceOperationNotice {
                return !store.isFileOperationRunning && store.isNextUndo(of: notice)
            }
            return false
        }
        let notice = try XCTUnwrap(store.sourceOperationNotice)
        XCTAssertFalse(store.isRenamePresented)
        store.undoSourceOperation(of: notice)
        XCTAssertTrue(store.isRenamePresented, "The restore asks for its progress sheet")
        try await waitUntil("restore shown") {
            if case .ready = store.phase {
                return store.sourceOperationNotice?.outcome.wasUndo == true && !store.isFileOperationRunning
            }
            return false
        }
        XCTAssertFalse(store.isRenamePresented)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path))
    }

    /// The announcer waits for an attached sheet to end, and stays silent
    /// for a notice dismissed before that.
    func testAnnouncerWaitsForTheSheetAndForgetsADismissedNotice() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        var spoken: [String] = []
        let model = SheetModel()
        let window = mountNoticeHost(store, model)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        store.announce = { [weak window] text in
            XCTAssertNil(window?.attachedSheet, "Announced while a sheet was attached")
            spoken.append(text)
        }

        // No sheet: spoken at once.
        store.presentSourceFileOperationNoticeForTesting(kind: .rename, outcome: outcome(undo: true))
        try await waitUntil("spoken") { spoken.count == 1 }
        XCTAssertEqual(spoken, ["Previous filenames restored, 3 files restored"])

        // A sheet attached: dismissed before the sheet ends, never spoken.
        model.isPresented = true
        try await waitUntil("sheet") { window.attachedSheet != nil }
        store.presentSourceFileOperationNoticeForTesting(kind: .organization, outcome: outcome(undo: true))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(spoken.count, 1)
        store.dismissStatusNotice()
        model.isPresented = false
        try await waitUntil("sheet gone") { window.attachedSheet == nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(spoken.count, 1, "A dismissed notice is never spoken")

        // A sheet attached: spoken once it ends.
        model.isPresented = true
        try await waitUntil("sheet") { window.attachedSheet != nil }
        store.presentSourceFileOperationNoticeForTesting(kind: .rename, outcome: outcome(undo: true))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(spoken.count, 1)
        model.isPresented = false
        try await waitUntil("spoken after the sheet") { spoken.count == 2 }
    }

    /// The Export panel neither shows nor starts its 6 seconds while a sheet
    /// is still attached; both begin when the sheet ends.
    func testExportPanelAndTimerWaitForTheSheet() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.exportCompletionVisibleDuration = .milliseconds(300)
        let model = SheetModel()
        let window = mountNoticeHost(store, model)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        model.isPresented = true
        try await waitUntil("sheet") { window.attachedSheet != nil }

        store.isExportPresented = true
        store.simulateCopyLifecycleForTesting()
        store.presentExportCompletion(ExportManager.Outcome(mode: .copy, files: 2, failedPhotos: 0,
            inconsistentPhotos: 0, cancelled: false, cancellationReason: nil, journalFailure: false,
            recoveryRequired: false, failureMessage: nil, destination: fixture.root,
            destinations: [fixture.root], xmpSummary: nil))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNotNil(store.exportCompletionNotice, "The timer waits for the sheet")
        XCTAssertFalse(control(L10n.text("Close"), in: window), "The panel waits for the sheet")

        model.isPresented = false
        try await waitUntil("panel after the sheet") { control(L10n.text("Close"), in: window) }
        XCTAssertNotNil(store.exportCompletionNotice)
        try await waitUntil("timed close") { store.exportCompletionNotice == nil }
    }

    /// Closing the window while a notice waits ends the wait; a notice that
    /// replaces it while the closed window is still retained isn't spoken.
    func testClosedWindowStopsAnnouncing() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        let model = SheetModel()
        let window = mountNoticeHost(store, model)
        defer { window.orderOut(nil); window.contentView = nil }
        model.isPresented = true
        try await waitUntil("sheet") { window.attachedSheet != nil }
        store.presentSourceFileOperationNoticeForTesting(kind: .rename, outcome: outcome(undo: true))
        window.close()
        try await Task.sleep(for: .milliseconds(300))
        store.presentSourceFileOperationNoticeForTesting(kind: .organization, outcome: outcome(undo: true))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(spoken, [], "A closed window speaks nothing")
    }

    private final class SheetModel: ObservableObject {
        @Published var isPresented = false
    }

    private func mountNoticeHost(_ store: SessionStore, _ model: SheetModel) -> NSWindow {
        let window = SheetHidingWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 400),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NoticeHost(store: store, model: model)
            .environment(\.accessibilityEnabled, true))
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        return window
    }

    /// RootView's notice composition over a plain view with its own sheet.
    private struct NoticeHost: View {
        @ObservedObject var store: SessionStore
        @ObservedObject var model: SheetModel
        @StateObject private var sheetState = WindowSheetState()

        var body: some View {
            Color.clear
                .frame(width: 600, height: 400)
                .overlay { StatusNoticeLayer(store: store, sheetState: sheetState) }
                .modifier(StatusNoticeHosting(store: store, sheetState: sheetState))
                .sheet(isPresented: $model.isPresented) { Text("Sheet").frame(width: 200, height: 100) }
        }
    }

    /// The Rename and Organize sheets belong to their folder's session: a
    /// refresh that falls back to Welcome, or opening another folder,
    /// retires an open result and its outcome.
    func testSourceSheetsRetireWithTheirSession() async throws {
        let (store, _, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let problem = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1, message: nil, wasUndo: false)
        store.isOrganizePresented = true
        store.presentSourceFileOperationForTesting(outcome: problem)
        store.phase = .welcome
        XCTAssertFalse(store.isOrganizePresented, "A failed refresh back to Welcome retires the sheet")
        XCTAssertNil(store.organizationOutcome)

        let (other, _, otherRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherFolder = try XCTUnwrap(other.sourceFolder)
        let (second, _, secondRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        second.isRenamePresented = true
        second.presentSourceFileOperationForTesting(outcome: problem)
        second.openFolder(otherFolder)
        try await waitUntil("other folder") {
            if case .ready = second.phase { return second.sourceFolder?.standardizedFileURL == otherFolder.standardizedFileURL }
            return false
        }
        XCTAssertFalse(second.isRenamePresented, "Opening another folder retires the sheet")
        XCTAssertNil(second.organizationOutcome)
    }

    /// The problem sheet's Undo is bound to its change like the panel's: a
    /// later rating hides it and the reminder, and activation re-checks.
    func testProblemSheetUndoFollowsItsOwnRecord() async throws {
        let (store, photos, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed") {
            if case .ready = store.phase, let id = store.organizationOutcome?.undoRecordID {
                return !store.isFileOperationRunning && store.isNextUndo(recordID: id)
            }
            return false
        }
        let recordID = try XCTUnwrap(store.organizationOutcome?.undoRecordID)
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
        try await waitUntil("restored") {
            if case .ready = store.phase {
                return !store.isFileOperationRunning
                    && FileManager.default.fileExists(atPath: photos.appendingPathComponent("Original.png").path)
            }
            return false
        }
    }

    /// A panel announces its title with the detail. A result sheet's heading
    /// reads the title, so the summary VoiceOver lands on starts after it.
    /// (Offscreen accessibility can't reach a sheet body inside its scroll
    /// view, so this checks the labels the sheets set.)
    func testResultSpeechReadsTheTitleOnce() throws {
        let notice = try XCTUnwrap(SourceOperationNotice(kind: .rename, outcome: outcome(moved: 2), error: nil))
        XCTAssertEqual(notice.announcement(includingReminder: false), "\(notice.title), \(notice.detail)")

        let problem = SourceOrganizationOutcome(movedFiles: 2, failedItems: 1, message: "One file kept its name.",
                                                wasUndo: false)
        let title = problem.title(for: .rename)
        let sheet = SourceFileOperationOutcomeView.spokenSummary(outcome: problem, kind: .rename, message: problem.message)
        XCTAssertEqual(sheet, "\(problem.fileCountDescription(for: .rename)), One file kept its name.")
        XCTAssertFalse(sheet.contains(title), "The heading reads \(title); the summary doesn't repeat it")

        let folder = URL(fileURLWithPath: "/Volumes/Card/Picks")
        for failed in [0, 1] {
            let export = ExportManager.Outcome(mode: .copy, files: 2, failedPhotos: failed, inconsistentPhotos: 0,
                cancelled: false, cancellationReason: nil, journalFailure: false, recoveryRequired: false,
                failureMessage: nil, destination: folder, destinations: [folder], xmpSummary: nil)
            XCTAssertEqual(export.sheetSummary, export.resultMessage)
            XCTAssertFalse(export.sheetSummary.contains(export.resultTitle), "\(failed): no repeated title")
        }
    }

    /// The Export panel and a Rename panel are one at a time.
    func testANewNoticeReplacesTheCurrentOne() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.announce = { _ in }
        store.isExportPresented = true
        store.simulateCopyLifecycleForTesting()
        store.presentExportCompletion(ExportManager.Outcome(mode: .copy, files: 2, failedPhotos: 0,
            inconsistentPhotos: 0, cancelled: false, cancellationReason: nil, journalFailure: false,
            recoveryRequired: false, failureMessage: nil, destination: fixture.root,
            destinations: [fixture.root], xmpSummary: nil))
        XCTAssertNotNil(store.exportCompletionNotice)
        store.presentSourceFileOperationNoticeForTesting(kind: .rename, outcome: outcome())
        XCTAssertNil(store.exportCompletionNotice)
        XCTAssertNotNil(store.sourceOperationNotice)
    }

    private func openDisposableFolder() async throws -> (SessionStore, URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe-SourcePanel-\(UUID().uuidString)", isDirectory: true)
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
        try await waitUntil("ready") { if case .ready = store.phase { return store.items.count == 2 }; return false }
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
                                       styleMask: [.titled], backing: .buffered, defer: false)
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

    /// Static text with this value in the window's content.
    private func shows(_ text: String, in window: NSWindow) -> Bool {
        SelectionInteractionFixture.elements(window.contentView!).contains {
            $0.responds(to: NSSelectorFromString("accessibilityValue"))
                && $0.value(forKey: "accessibilityValue") as? String == text
                || SelectionInteractionFixture.label($0) == text
        }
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

    /// AppKit places a sheet of an offscreen window on a display: keep it
    /// transparent and click-through.
    private final class SheetHidingWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            sheetWindow.alphaValue = 0
            sheetWindow.ignoresMouseEvents = true
            super.beginSheet(sheetWindow, completionHandler: handler)
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard condition() else {
            XCTFail("Timed out waiting for \(what)")
            throw Timeout()
        }
    }

    private struct Timeout: Error {}
}
