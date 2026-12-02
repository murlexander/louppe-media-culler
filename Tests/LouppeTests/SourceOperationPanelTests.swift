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
        // The real workers' speed doesn't decide what is spoken: no panel shows.
        store.progressPanelMountDelay = .seconds(600)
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

    /// A rename and its restore finish with no view attached: the result
    /// still shows, with no sheet or dismissal callback involved.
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
        let log = LockLog(store)
        store.undoSourceOperation(of: notice)
        XCTAssertFalse(store.isRenamePresented, "A restore has no sheet")
        XCTAssertNil(store.progressFlow, "The panel waits for the save before the restore")
        try await waitUntil("restore shown") {
            if case .ready = store.phase {
                return store.sourceOperationNotice?.outcome.wasUndo == true && !store.isFileOperationRunning
            }
            return false
        }
        XCTAssertFalse(store.isRenamePresented)
        XCTAssertEqual(log.flowOrigins, [.undo], "The restore reported in the panel")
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
        store.presentSourceOperationProblemForTesting(kind: .organization, outcome: problem)
        store.phase = .welcome
        XCTAssertFalse(store.isOrganizePresented, "A failed refresh back to Welcome retires the sheet")
        XCTAssertNil(store.sourceOperationProblem, "and the problem sheet")

        let (other, _, otherRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherFolder = try XCTUnwrap(other.sourceFolder)
        let (second, _, secondRoot) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        second.isRenamePresented = true
        second.presentSourceOperationProblemForTesting(kind: .rename, outcome: problem)
        second.openFolder(otherFolder)
        try await waitUntil("other folder") {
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
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed") {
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

    /// A worker that reports in the handoff's own turn: the Rename sheet
    /// closes, the panel never shows or speaks, and the problem sheet begins
    /// only once the Rename sheet has ended. The window stays locked until
    /// the problem sheet is done.
    func testAZeroLatencyProblemWaitsForTheRenameSheetToEnd() async throws {
        let (store, _, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (mounted, close) = mountRootView(store)
        defer { close() }
        let window = try XCTUnwrap(mounted as? SheetHidingWindow)
        var spoken: [String] = []
        store.announce = { spoken.append($0) }

        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        try await waitUntil("rename sheet") { window.attachedSheet != nil }
        store.sourceOrganizationResultForTesting = problemResult(recovery: false)
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("problem") { store.sourceOperationProblem != nil }
        XCTAssertFalse(store.isRenamePresented)
        XCTAssertNil(store.progressFlow, "The flow ended with the worker")
        XCTAssertNil(store.statusNotice, "A problem is not a status panel")
        XCTAssertTrue(store.isSessionCommandPresentationActive, "The problem keeps the window locked")
        XCTAssertTrue(store.isProgressFlowLocking, "and the window itself, until its sheet is done")
        try await settleWindow(window)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isEnabled, false)

        try await waitUntil("problem sheet") { window.sheetBeganOnFreeWindow.count == 2 && window.attachedSheet != nil }
        XCTAssertEqual(window.sheetBeganOnFreeWindow, [true, true], "The problem sheet began after the Rename sheet ended")
        let sheet = try XCTUnwrap(window.attachedSheet?.contentView)
        XCTAssertTrue(SelectionInteractionFixture.elements(sheet).contains {
            SelectionInteractionFixture.label($0) == L10n.text("Done")
        }, "The problem sheet shows its result")
        try await Task.sleep(for: store.progressPanelMountDelay + .milliseconds(100))
        XCTAssertFalse(spoken.contains(L10n.text("Renaming files…")), "The panel never showed")

        store.dismissSourceOperationProblem()
        try await waitUntil("problem sheet ended") { window.attachedSheet == nil }
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        XCTAssertEqual(window.sheetBeganOnFreeWindow.count, 2, "No sheet came back")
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
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        try await waitUntil("rename sheet") { window.attachedSheet != nil }
        let log = LockLog(store)
        let index = store.currentIndex
        store.sourceOrganizationResultForTesting = problemResult(recovery: true)
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("recovery held, Rename sheet gone") {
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
        try await waitUntil("recovery alert") { window.sheetBeganOnFreeWindow.count == 2 && window.attachedSheet != nil }
        XCTAssertTrue(store.operationRecoveryReportRequiresAcknowledgement, "The real recovery reported its journal")
        XCTAssertNil(store.presentableSourceOperationProblem, "The alert comes before the problem")
        XCTAssertTrue(store.isProgressFlowLocking)
        let ok = try XCTUnwrap(Self.button(L10n.text("OK"), in: try XCTUnwrap(window.attachedSheet?.contentView)))
        ok.performClick(nil)
        try await waitUntil("problem sheet after the alert") {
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
        try await waitUntil("problem sheet ended") { window.attachedSheet == nil }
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
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        try await waitUntil("rename sheet") { window.attachedSheet != nil }
        let plan = try renamePlan(store)
        await saves.hold()
        store.rate(.yes, at: 0)
        let log = LockLog(store)
        store.startSourceRename(plan)
        try await waitUntil("save held") { saves.heldNow > 0 }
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
        try await waitUntil("renamed") {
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
        store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
        store.startSourceRename(try renamePlan(store))
        try await waitUntil("renamed and refreshed") {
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
        try await waitUntil("save failure") { store.sourceRestoreSaveFailure != nil && !store.isFileOperationRunning }
        XCTAssertTrue(log.flowOrigins.isEmpty, "No restore panel")
        XCTAssertFalse(store.isRenamePresented, "No setup sheet")
        XCTAssertTrue(store.isNextUndo(recordID: recordID), "The step stays next for ⌘Z")
        XCTAssertTrue(store.isSessionCommandPresentationActive, "The alert holds the session")
        XCTAssertTrue(manager.fileExists(atPath: photos.appendingPathComponent("Renamed.png").path))

        for url in [photos, backup] { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        store.retrySourceRestore()
        try await waitUntil("restored") {
            if case .ready = store.phase {
                return store.lastSourceOperationOutcomeForTesting?.wasUndo == true && !store.isFileOperationRunning
            }
            return false
        }
        XCTAssertNil(store.sourceRestoreSaveFailure)
        XCTAssertEqual(log.flowOrigins, [.undo])
        XCTAssertTrue(manager.fileExists(atPath: photos.appendingPathComponent("Original.png").path))
    }

    /// A rename from Info's pencil runs as a flow without a panel or lock,
    /// and its problem stays in Info: no problem sheet, no status panel.
    func testInfoPencilRenameShowsNoPanelOrSheet() async throws {
        let (store, _, root) = try await openDisposableFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = LockLog(store)
        store.sourceOrganizationResultForTesting = problemResult(recovery: false)
        store.startSourceRename(try renamePlan(store), presentsSheet: false)
        try await waitUntil("finished") { store.lastSourceOperationOutcomeForTesting != nil && !store.isFileOperationRunning }
        XCTAssertEqual(log.flowOrigins, [.pencil], "The rename ran as a pencil flow")
        XCTAssertFalse(log.entries.contains { $0.locked }, "The pencil's rename never locks the window")
        XCTAssertNil(store.sourceOperationProblem)
        XCTAssertNil(store.statusNotice)
        XCTAssertEqual(store.organizationError, "Original.png could not be renamed.", "Info shows the error in place")
        XCTAssertFalse(store.isRenamePresented)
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
                store.presentSingleFileRenaming(itemID: try XCTUnwrap(store.currentItem?.id))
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
            try await waitUntil("save refused") { store.organizationError != nil && !store.isFileOperationRunning }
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
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Louppe/Views")
        let rename = try String(contentsOf: sources.appendingPathComponent("RenameFilesView.swift"), encoding: .utf8)
        let organize = try String(contentsOf: sources.appendingPathComponent("OrganizeSourceView.swift"), encoding: .utf8)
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
