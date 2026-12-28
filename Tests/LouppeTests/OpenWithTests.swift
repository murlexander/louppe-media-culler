import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Launch Services stand-in: no editor is ever opened by these tests.
final class FakeOpenWithWorkspace: OpenWithWorkspace, @unchecked Sendable {
    struct App { let identifier: String; let name: String; let version: String? }
    private let lock = NSLock()
    var byIdentifier: [String: [URL]] = [:]
    var byContentType: [UTType: [URL]] = [:]
    var apps: [URL: App] = [:]
    var defaults: [URL: URL] = [:]
    var openError: (any Error)?
    private(set) var opens: [(urls: [URL], app: URL)] = []
    private(set) var lookups = 0

    func install(_ path: String, _ identifier: String, version: String? = nil, name: String? = nil) -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        apps[url] = App(identifier: identifier,
                        name: name ?? url.deletingPathExtension().lastPathComponent, version: version)
        byIdentifier[identifier, default: []].append(url)
        return url
    }

    func applicationURLs(bundleIdentifier: String) -> [URL] {
        lock.withLock { lookups += 1 }
        return byIdentifier[bundleIdentifier] ?? []
    }
    func applicationURLs(toOpen contentType: UTType) -> [URL] { byContentType[contentType] ?? [] }
    func bundleIdentifier(ofApplicationAt url: URL) -> String? { apps[url]?.identifier }
    func displayName(ofApplicationAt url: URL) -> String { apps[url]?.name ?? url.lastPathComponent }
    func version(ofApplicationAt url: URL) -> String? { apps[url]?.version }
    func defaultApplicationURL(toOpen fileURL: URL) -> URL? { defaults[fileURL.standardizedFileURL] }
    private(set) var iconsGiven: [(url: URL, icon: NSImage, onMain: Bool)] = []
    func icon(ofApplicationAt url: URL) -> NSImage {
        let icon = NSImage(size: NSSize(width: 32, height: 32))
        lock.withLock { iconsGiven.append((url, icon, Thread.isMainThread)) }
        return icon
    }
    func open(_ urls: [URL], withApplicationAt applicationURL: URL,
              completion: @escaping @Sendable ((any Error)?) -> Void) {
        lock.withLock { opens.append((urls, applicationURL)) }
        completion(openError)
    }
    var openCount: Int { lock.withLock { opens.count } }
}

@MainActor
final class OpenWithTests: XCTestCase {
    override func tearDown() async throws {
        await PhotoEditorCatalog.shared.replaceWorkspaceForTesting(LiveOpenWithWorkspace())
        OriginalFilesOpener.didFinishPlanning = nil
        try await super.tearDown()
    }

    // MARK: - Catalog

    // MARK: - Plans

    // MARK: - Dispatcher

    func testOpenWithSendsTheSameOriginalsAsDragOut() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 5)
        let jpeg = store.items[2].primaryURL
        let raw = jpeg.deletingPathExtension().appendingPathExtension("CR3")
        try Data("raw".utf8).write(to: raw)
        store.items[2] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: jpeg,
                                   captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 3)
        store.rebuildDerivedDataForTesting()
        store.setIndex(0)
        store.setSelection([0, 2])
        let workspace = FakeOpenWithWorkspace()
        let preview = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        let rawApp = workspace.install("/Applications/RAW.app", "com.example.raw")
        workspace.defaults = [store.items[0].primaryURL.standardizedFileURL: preview,
                              raw.standardizedFileURL: rawApp, jpeg.standardizedFileURL: preview]
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: workspace).first)
        let dragged = try XCTUnwrap(store.originalFileTargets(for: .item(index: 2, revision: store.items[2].contentRevision)))

        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { workspace.openCount == 1 }
        XCTAssertEqual(workspace.opens[0].urls, dragged.urls, "Open With and drag-out share one resolver")
        XCTAssertEqual(workspace.opens[0].app, preview)

        OriginalFilesOpener.open(.selection, with: .defaultApplication, store: store, workspace: workspace)
        try await waitUntil { workspace.openCount == 3 }
        XCTAssertEqual(workspace.opens[1].app, preview)
        XCTAssertEqual(workspace.opens[1].urls, [store.items[0].primaryURL, jpeg])
        XCTAssertEqual(workspace.opens[2].app, rawApp)
        XCTAssertEqual(workspace.opens[2].urls, [raw])
        XCTAssertNil(store.originalHandoffAlert)
    }

    func testStaleMenuTargetReportsInsteadOfFailingSilently() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.setIndex(0)
        let workspace = FakeOpenWithWorkspace()
        let stale = store.items[0].contentRevision
        OriginalFilesOpener.open(.item(index: 2, revision: stale), with: .defaultApplication,
                                 store: store, workspace: workspace)
        XCTAssertEqual(store.originalHandoffAlert?.message,
                       L10n.text("The originals are missing or changed since Louppe scanned them. Rescan the folder or reconnect its drive, then try again."))
        XCTAssertEqual(workspace.openCount, 0)
    }

    func testSameNameReplacementIsNotOpened() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 4)
        store.items = try store.items.map { item in
            PhotoItem(primaryFile: PhotoFile(id: item.id, url: item.primaryURL, captureDate: nil,
                cameraModel: nil, lensModel: nil, fileSize: item.fileSize,
                scannedIdentity: try FileOperationJournal.captureIdentity(at: item.primaryURL)))
        }
        store.rebuildDerivedDataForTesting()
        store.setIndex(0)
        store.setSelection([0, 1])
        // Opened in an editor before: attributes and permissions changed only.
        try touchMetadataLikeLaunchServices(store.items[0].primaryURL)
        // Re-exported in place by another app: same name, different file.
        let replaced = store.items[1].primaryURL
        try FileManager.default.removeItem(at: replaced)
        try FileManager.default.copyItem(at: store.items[3].primaryURL, to: replaced)
        let workspace = FakeOpenWithWorkspace()
        _ = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: workspace).first)

        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(workspace.opens.map(\.urls), [[store.items[0].primaryURL]],
                       "Only the untouched original is opened; the replacement is reported as missing")
        store.originalHandoffAlert = nil

        store.setSelection([1])
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(workspace.openCount, 1, "Nothing left: no request, the existing alert")
        XCTAssertEqual(store.originalHandoffAlert?.message,
                       L10n.text("The originals are missing or changed since Louppe scanned them. Rescan the folder or reconnect its drive, then try again."))
    }

    // MARK: - Menus and palette

    // MARK: - Confirmation above 50 originals

    func testFiftyOriginalsOpenAtOnceAndFiftyOneAskFirst() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 51)
        let workspace = FakeOpenWithWorkspace()
        _ = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: workspace).first)

        store.setIndex(0)
        store.setSelection(Set(0..<50))
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { workspace.openCount == 1 }
        XCTAssertEqual(workspace.opens[0].urls.count, 50, "Exactly 50 opens without asking")
        XCTAssertNil(store.pendingOpenWith)

        store.selectAllVisible()
        var planned = 0
        OriginalFilesOpener.didFinishPlanning = { _ in planned += 1 }
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let pending = try XCTUnwrap(store.pendingOpenWith)
        XCTAssertEqual(planned, 1)
        XCTAssertEqual(workspace.openCount, 1, "Nothing opens before the answer")
        XCTAssertEqual(pending.title, "Open 51 files in Preview?")
        XCTAssertEqual(pending.message, "Preview will open each file. The originals stay where they are.")
        XCTAssertTrue(store.isSessionCommandPresentationActive, "The confirmation owns input like other session alerts")
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        _ = SessionView(store: store).handleKey(key, context: .focusedSession,
                                                shortcutPreferences: ReviewShortcutPreferences(interpretation: .keyboardLayout))
        XCTAssertEqual(store.items[0].rating, .undecided, "Review shortcuts wait behind the confirmation")

        // The alert's Cancel button (role .cancel, also Esc) and its
        // dismissal binding, exactly as SessionView wires them.
        let view = SessionView(store: store)
        XCTAssertTrue(view.isOpenWithConfirmationPresented.wrappedValue)
        view.isOpenWithConfirmationPresented.wrappedValue = false
        XCTAssertNil(store.pendingOpenWith)
        XCTAssertFalse(view.isOpenWithConfirmationPresented.wrappedValue)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(workspace.openCount, 1, "Cancel opens nothing")
        XCTAssertFalse(store.isSessionCommandPresentationActive)
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        OriginalFilesOpener.cancelPending(store: store)
        XCTAssertNil(store.pendingOpenWith)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(workspace.openCount, 1, "The Cancel button opens nothing")

        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let again = try XCTUnwrap(store.pendingOpenWith)
        OriginalFilesOpener.confirm(again, store: store)
        OriginalFilesOpener.confirm(again, store: store)
        XCTAssertNil(store.pendingOpenWith)
        try await waitUntil { workspace.openCount == 2 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(workspace.openCount, 2, "Open sends one request, once")
        XCTAssertEqual(workspace.opens[1].urls, store.items.map(\.primaryURL))
        XCTAssertNil(store.originalHandoffAlert)
    }

    func testOpenChecksTheFilesAgainAndLeavesOutAReplacement() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 52)
        store.items = try store.items.map { item in
            PhotoItem(primaryFile: PhotoFile(id: item.id, url: item.primaryURL, captureDate: nil,
                cameraModel: nil, lensModel: nil, fileSize: item.fileSize,
                scannedIdentity: try FileOperationJournal.captureIdentity(at: item.primaryURL)))
        }
        store.rebuildDerivedDataForTesting()
        store.setIndex(0)
        store.setSelection(Set(0..<51))
        let workspace = FakeOpenWithWorkspace()
        _ = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: workspace).first)

        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let pending = try XCTUnwrap(store.pendingOpenWith)
        // Re-exported in place while the question is open: same name, different file.
        let replaced = store.items[3].primaryURL
        try FileManager.default.removeItem(at: replaced)
        try FileManager.default.copyItem(at: store.items[51].primaryURL, to: replaced)

        OriginalFilesOpener.confirm(pending, store: store)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(workspace.openCount, 1, "Open does not ask again although only 50 remain")
        XCTAssertEqual(workspace.opens[0].urls.count, 50)
        XCTAssertFalse(workspace.opens[0].urls.contains(replaced), "The replacement is not opened")
        XCTAssertEqual(store.originalHandoffAlert?.message,
                       L10n.plural("%lld originals are missing or changed since Louppe scanned them, so they weren't opened. Rescan the folder or reconnect its drive.", 1))
        XCTAssertNil(store.pendingOpenWith)
    }

    func testOpenSendsOnlyTheFilesTheQuestionNamed() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 53)
        store.setIndex(0)
        store.selectAllVisible()
        let workspace = FakeOpenWithWorkspace()
        let preview = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: workspace).first)

        // Offline when asked, back before Open: still not opened.
        let late = store.items[52].primaryURL
        let aside = late.appendingPathExtension("aside")
        try FileManager.default.moveItem(at: late, to: aside)
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let pending = try XCTUnwrap(store.pendingOpenWith)
        XCTAssertEqual(pending.title, "Open 52 files in Preview?")
        try FileManager.default.moveItem(at: aside, to: late)
        OriginalFilesOpener.confirm(pending, store: store)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(workspace.openCount, 1)
        XCTAssertEqual(workspace.opens[0].urls, store.items.prefix(52).map(\.primaryURL), "Only the named files, in order")
        XCTAssertEqual(store.originalHandoffAlert?.message,
                       L10n.plural("%lld originals are missing or changed since Louppe scanned them, so they weren't opened. Rescan the folder or reconnect its drive.", 1))
        store.originalHandoffAlert = nil

        // No default app when asked, one gained before Open: still not opened.
        let unhandled = store.items[0].primaryURL.standardizedFileURL
        for item in store.items.dropFirst() { workspace.defaults[item.primaryURL.standardizedFileURL] = preview }
        OriginalFilesOpener.open(.selection, with: .defaultApplication, store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let defaultPending = try XCTUnwrap(store.pendingOpenWith)
        XCTAssertEqual(defaultPending.title, "Open 52 files in their default apps?")
        workspace.defaults[unhandled] = preview
        OriginalFilesOpener.confirm(defaultPending, store: store)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(workspace.openCount, 2)
        XCTAssertEqual(workspace.opens[1].urls.count, 52)
        XCTAssertFalse(workspace.opens[1].urls.map(\.standardizedFileURL).contains(unhandled))
        XCTAssertEqual(store.originalHandoffAlert?.message,
                       L10n.plural("No app on this Mac opens %lld of these files by default. Choose an app from Open With instead.", 1))
    }

    func testLatePlansAreDroppedAfterARescanOrOutsideReady() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let source = try fixture.readyStore(count: 52)
        let folder = fixture.root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in source.items {
            try FileManager.default.copyItem(at: item.primaryURL, to: folder.appendingPathComponent(item.primaryURL.lastPathComponent))
        }
        let store = fixture.store()
        store.openFolder(folder)
        try await waitForReady(store, folder: folder, count: 52)
        defer { store.beginTerminationPreparation() }
        store.setIndex(store.visibleIndices[0])
        let fake = FakeOpenWithWorkspace()
        _ = fake.install("/System/Applications/Preview.app", "com.apple.Preview")
        let editor = try XCTUnwrap(PhotoEditorCatalog.resolve(using: fake).first)
        let workspace = StallingOpenWithWorkspace(fake)
        var planned = 0
        OriginalFilesOpener.didFinishPlanning = { _ in planned += 1 }

        // A same-folder rescan while a direct (≤ 50) Open With plans.
        store.setSelection(Set(store.visibleIndices.prefix(3)))
        workspace.stall()
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { workspace.isStalled }
        store.rescan()
        try await waitForReady(store, folder: folder, count: 52)
        workspace.release()
        try await waitUntil { planned == 1 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fake.openCount, 0, "A plan from before the rescan opens nothing")
        XCTAssertNil(store.originalHandoffAlert)

        // The session leaves Ready while the confirmed files are checked again.
        store.selectAllVisible()
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { store.pendingOpenWith != nil }
        let pending = try XCTUnwrap(store.pendingOpenWith)
        workspace.stall()
        OriginalFilesOpener.confirm(pending, store: store)
        try await waitUntil { workspace.isStalled }
        store.phase = .scanning(found: 0)
        workspace.release()
        try await waitUntil { planned == 3 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fake.openCount, 0, "Nothing is sent once the session is not Ready")
        store.phase = .ready

        // Unchanged session: the same request goes through.
        store.setSelection(Set(store.visibleIndices.prefix(3)))
        OriginalFilesOpener.open(.selection, with: .editor(editor), store: store, workspace: workspace)
        try await waitUntil { fake.openCount == 1 }
    }

    // MARK: - Helpers

    private func waitForReady(_ store: SessionStore, folder: URL, count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if case .ready = store.phase, !store.isSessionTransitioning,
               store.sourceFolder?.standardizedFileURL == folder.standardizedFileURL,
               store.items.count == count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The folder did not open: \(store.scanError ?? "no scan error")")
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenWith-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url.standardizedFileURL
    }
}

/// Holds planning inside Launch Services lookups, like a slow volume or a
/// busy Launch Services daemon.
final class StallingOpenWithWorkspace: OpenWithWorkspace, @unchecked Sendable {
    private let base: FakeOpenWithWorkspace
    private let condition = NSCondition()
    private var stalling = false
    private var waiting = false
    init(_ base: FakeOpenWithWorkspace) { self.base = base }

    func stall() { condition.lock(); stalling = true; condition.unlock() }
    func release() { condition.lock(); stalling = false; condition.broadcast(); condition.unlock() }
    var isStalled: Bool { condition.lock(); defer { condition.unlock() }; return waiting }
    private func pause() {
        condition.lock()
        while stalling { waiting = true; condition.wait() }
        waiting = false
        condition.unlock()
    }

    func applicationURLs(bundleIdentifier: String) -> [URL] { base.applicationURLs(bundleIdentifier: bundleIdentifier) }
    func applicationURLs(toOpen contentType: UTType) -> [URL] { base.applicationURLs(toOpen: contentType) }
    func bundleIdentifier(ofApplicationAt url: URL) -> String? { pause(); return base.bundleIdentifier(ofApplicationAt: url) }
    func displayName(ofApplicationAt url: URL) -> String { base.displayName(ofApplicationAt: url) }
    func version(ofApplicationAt url: URL) -> String? { base.version(ofApplicationAt: url) }
    func defaultApplicationURL(toOpen fileURL: URL) -> URL? { pause(); return base.defaultApplicationURL(toOpen: fileURL) }
    func icon(ofApplicationAt url: URL) -> NSImage { base.icon(ofApplicationAt: url) }
    func open(_ urls: [URL], withApplicationAt applicationURL: URL,
              completion: @escaping @Sendable ((any Error)?) -> Void) {
        base.open(urls, withApplicationAt: applicationURL, completion: completion)
    }
}
