import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Files picked in Finder open without the rest of their folder, and decisions
/// for the other files survive.
@MainActor
final class FileSelectionTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    /// Outside `root`, whose JSON files would open as text.
    private var support: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeFileSelection-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in ["a.txt", "b.txt", "c.txt", "sub/d.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        suite = "LouppeFileSelection-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: support)
        defaults.removePersistentDomain(forName: suite)
    }

    func testOnlySelectedFilesOpenAndOtherDecisionsSurvive() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        XCTAssertEqual(names(first), ["a.txt", "b.txt", "c.txt", "sub/d.txt"])
        try rate("a.txt", .yes, in: first)
        try rate("c.txt", .yes, in: first)
        try rate("sub/d.txt", .no, in: first)
        try await close(first)

        let store = makeStore()
        let opening = FolderOpening()
        opening.store = store
        XCTAssertNil(opening.open([file("b.txt"), file("c.txt")]))
        await opening.validationTask?.value
        XCTAssertNil(opening.error)
        try await waitUntilReady(store)
        XCTAssertEqual(names(store), ["b.txt", "c.txt"], "Nothing else is listed, so Clean Up can't reach it")
        XCTAssertEqual(rating("c.txt", in: store), .yes, "A saved decision shows in the selection")
        XCTAssertFalse(store.canRenameSource)
        XCTAssertFalse(store.canOrganizeSource)
        XCTAssertFalse(store.canPinCurrentFolder)
        XCTAssertTrue(store.canCleanUp)
        try rate("b.txt", .no, in: store)
        try await close(store)

        let last = makeStore()
        last.openFolder(root)
        try await waitUntilReady(last)
        XCTAssertNil(last.fileSelection)
        XCTAssertEqual(rating("a.txt", in: last), .yes)
        XCTAssertEqual(rating("b.txt", in: last), .no)
        XCTAssertEqual(rating("c.txt", in: last), .yes)
        XCTAssertEqual(rating("sub/d.txt", in: last), .no)
        try await close(last)
    }

    func testRescanKeepsTheSelectionAndOpeningTheFolderEndsIt() async throws {
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["a.txt", "b.txt"]))
        try await waitUntilReady(store)
        try rate("a.txt", .yes, in: store)
        try FileManager.default.removeItem(at: file("b.txt"))
        try Data("new".utf8).write(to: file("e.txt"))
        store.rescan()
        try await waitUntilReady(store) { self.names(store) == ["a.txt"] }
        XCTAssertEqual(rating("a.txt", in: store), .yes)
        XCTAssertNotNil(store.fileSelection)

        store.filter.searchText = "a.txt"
        store.openFolder(root)
        try await waitUntilReady(store) { store.fileSelection == nil && store.items.count == 4 }
        XCTAssertEqual(store.visibleIndices.count, 4, "The selection's filter must not hide the other files")
        XCTAssertEqual(rating("a.txt", in: store), .yes)
        try await close(store)
        XCTAssertNil(store.fileSelection)
    }

    func testRescanWithoutTheSelectedFilesOffersTheWholeFolder() async throws {
        let store = makeStore()
        XCTAssertFalse(store.canOpenWholeFolder)
        store.openFolder(root, selection: FileSelection(folder: root, names: ["a.txt"]))
        try await waitUntilReady(store)
        let rename = try XCTUnwrap(ActionPaletteView(store: store).actions.first { $0.id == "rename-files-from-metadata" })
        XCTAssertEqual(ActionPaletteView(store: store).unavailableReason(for: rename), store.wholeFolderToolsUnavailableReason)
        try FileManager.default.removeItem(at: file("a.txt"))
        store.rescan()
        for _ in 0..<500 where store.scanError == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.scanError, L10n.text("The files you selected are no longer in “\(root.lastPathComponent)”."))
        store.openWholeFolder()
        try await waitUntilReady(store) { store.items.count == 3 }
        XCTAssertFalse(store.canOpenWholeFolder)
        XCTAssertNil(store.wholeFolderToolsUnavailableReason)
        try await close(store)
    }

    func testUnicodeSpellingOfANameDoesNotMatter() async throws {
        let composed = "caf\u{E9}.txt"
        try Data("x".utf8).write(to: file(composed))
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: [composed.decomposedStringWithCanonicalMapping]))
        try await waitUntilReady(store)
        XCTAssertEqual(store.items.count, 1)
        try await close(store)
    }

    func testMixedOrUnsupportedSelectionsSayWhy() async throws {
        try Data("x".utf8).write(to: file("notes.pdf"))
        let store = makeStore()
        let opening = FolderOpening()
        opening.store = store
        XCTAssertEqual(opening.open([file("a.txt"), file("sub/d.txt")]), L10n.text("Select files from one folder at a time."))
        // A folder without a trailing slash is recognized only on disk.
        XCTAssertNil(opening.open([file("a.txt"), URL(fileURLWithPath: root.path + "/sub", isDirectory: false)]))
        await opening.validationTask?.value
        XCTAssertEqual(opening.error, L10n.text("Open one folder at a time."))
        XCTAssertNil(opening.open([file("notes.pdf")]))
        await opening.validationTask?.value
        XCTAssertEqual(opening.error, L10n.text("Louppe can’t open these files. Select a folder, or photos, videos, audio or text files."))
        XCTAssertNil(store.sourceFolder)
        XCTAssertNil(opening.open([file("notes.pdf"), file("a.txt")]))
        await opening.validationTask?.value
        XCTAssertNil(opening.error)
        try await waitUntilReady(store)
        XCTAssertEqual(names(store), ["a.txt"])
        try await close(store)
    }

    func testAFolderMacOSDidNotShareIsAskedForAndMustMatch() async throws {
        let store = makeStore()
        var asked: [URL] = [], corrections: [String?] = []
        var answers: [URL] = []
        let opening = FolderOpening(canListFolder: { _ in false }, chooseFolder: {
            asked.append($0)
            corrections.append($1)
            return answers.isEmpty ? nil : answers.removeFirst()
        })
        opening.store = store
        opening.open([file("a.txt")])
        await opening.validationTask?.value
        XCTAssertEqual(asked.map(\.path), [root.path])
        XCTAssertNil(store.sourceFolder, "Cancel opens nothing")
        XCTAssertNil(opening.error)

        // A wrong folder asks again, and says which one is needed.
        answers = [root.appendingPathComponent("sub"), root]
        corrections = []
        opening.open([file("a.txt")])
        await opening.validationTask?.value
        XCTAssertNil(opening.error)
        XCTAssertEqual(corrections.count, 2)
        XCTAssertNil(corrections[0])
        XCTAssertNotNil(corrections[1])
        try await waitUntilReady(store)
        XCTAssertEqual(names(store), ["a.txt"])
        try await close(store)
    }

    func testDecisionsFromAMovedFolderNeedTheWholeFolderFirst() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("a.txt", .yes, in: first)
        try await close(first)
        let moved = root.deletingLastPathComponent().appendingPathComponent("Moved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        let sidecar = SessionPersistence.sidecarURL(for: moved)
        let saved = try Data(contentsOf: sidecar)

        let store = makeStore()
        store.openFolder(moved, selection: FileSelection(folder: moved, names: ["b.txt"]))
        for _ in 0..<500 where store.scanError == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.scanError,
                       FileSelection.OpeningError.needsWholeFolder(moved.lastPathComponent).localizedDescription)
        XCTAssertFalse(store.canOpenIdentityConflictAsNewSession, "Nothing here may replace the other files' decisions")
        XCTAssertEqual(try Data(contentsOf: sidecar), saved)

        XCTAssertTrue(store.canOpenWholeFolder)
        store.openWholeFolder()
        try await waitUntilReady(store)
        XCTAssertEqual(rating("a.txt", in: store), .yes)
        try rate("c.txt", .yes, in: store)
        try await close(store)
        let again = makeStore()
        again.openFolder(moved, selection: FileSelection(folder: moved, names: ["a.txt"]))
        try await waitUntilReady(again)
        XCTAssertEqual(rating("a.txt", in: again), .yes)
        try await close(again)
    }

    func testFilesRenamedIntoEachOthersNamesNeedTheWholeFolderFirst() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("b.txt", .yes, in: first)
        try rate("c.txt", .no, in: first)
        try await close(first)
        // c becomes d, b becomes c, a becomes b: every saved name now names another file.
        for (from, to) in [("c.txt", "d.txt"), ("b.txt", "c.txt"), ("a.txt", "b.txt")] {
            try FileManager.default.moveItem(at: file(from), to: file(to))
        }
        let sidecar = SessionPersistence.sidecarURL(for: root)
        let saved = try Data(contentsOf: sidecar)
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["b.txt"]))
        for _ in 0..<500 where store.scanError == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.scanError, FileSelection.OpeningError.needsWholeFolder(root.lastPathComponent).localizedDescription)
        XCTAssertEqual(try Data(contentsOf: sidecar), saved)

        store.openFolder(root)
        try await waitUntilReady(store)
        XCTAssertEqual(rating("b.txt", in: store), .undecided)
        XCTAssertEqual(rating("c.txt", in: store), .yes)
        XCTAssertEqual(rating("d.txt", in: store), .no)
        try await close(store)
    }

    /// The new file took the original's name. In the whole folder the original
    /// claims its decision by identity; a selection doesn't list it.
    func testACopyThatTookTheOriginalsNameLeavesItsDecisionAlone() async throws {
        for (contents, expected) in [("b.txt", "identical copy"), ("edited", "edited copy")] {
            let first = makeStore()
            first.openFolder(root)
            try await waitUntilReady(first)
            try rate("b.txt", .yes, in: first)
            try await waitForSavedFingerprint(of: "b.txt")
            try await close(first)
            try FileManager.default.moveItem(at: file("b.txt"), to: file("original.txt"))
            try Data(contents.utf8).write(to: file("b.txt"))

            let store = makeStore()
            store.openFolder(root, selection: FileSelection(folder: root, names: ["b.txt"]))
            try await waitUntilReady(store)
            // Content checks run after Ready; give one time to finish.
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(rating("b.txt", in: store), .undecided, expected)
            XCTAssertFalse(store.showsSessionRecoveryNotice, "\(expected): only the whole folder can settle it")
            try rate("b.txt", .no, in: store)
            try await close(store)

            let last = makeStore()
            last.openFolder(root)
            try await waitUntilReady(last)
            for _ in 0..<500 where rating("original.txt", in: last) != .yes { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(rating("original.txt", in: last), .yes, expected)
            XCTAssertEqual(rating("b.txt", in: last), .no, expected)
            try await close(last)
            // Start the second case from a clean folder.
            try FileManager.default.removeItem(at: file("original.txt"))
            try FileManager.default.removeItem(at: SessionPersistence.sidecarURL(for: root))
            try? FileManager.default.removeItem(at: support)
            try Data("b.txt".utf8).write(to: file("b.txt"))
        }
    }

    func testChangingOnlyTheCaseOfANameDoesNotNeedTheWholeFolder() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("a.txt", .yes, in: first)
        try await close(first)
        XCTAssertEqual(rename(file("a.txt").path, file("A.TXT").path), 0)
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["A.TXT"]))
        try await waitUntilReady(store)
        XCTAssertEqual(rating("A.TXT", in: store), .yes)
        try await close(store)
    }

    func testAHardLinkToASavedFileNeedsTheWholeFolderFirst() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("a.txt", .yes, in: first)
        try await close(first)
        try FileManager.default.linkItem(at: file("a.txt"), to: file("link.txt"))
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["link.txt"]))
        for _ in 0..<500 where store.scanError == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.scanError, FileSelection.OpeningError.needsWholeFolder(root.lastPathComponent).localizedDescription)
    }

    func testARenamedFileKeepsItsDecisionInASelection() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("a.txt", .yes, in: first)
        try await close(first)
        try FileManager.default.moveItem(at: file("a.txt"), to: file("renamed.txt"))
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["renamed.txt"]))
        try await waitUntilReady(store)
        XCTAssertEqual(rating("renamed.txt", in: store), .yes)
        try await close(store)
    }

    func testSelectingInTheOpenFolderReusesItsAccessAndDropsItsFilter() async throws {
        let store = makeStore()
        store.openFolder(root)
        try await waitUntilReady(store)
        try rate("a.txt", .no, in: store)
        store.filter.searchText = "c.txt"
        // Listing would only prove access that ends with the open session.
        let opening = FolderOpening(canListFolder: { _ in false }, chooseFolder: { _, _ in XCTFail("Already granted"); return nil })
        opening.store = store
        opening.open([file("a.txt"), file("b.txt")])
        await opening.validationTask?.value
        try await waitUntilReady(store) { store.fileSelection != nil && store.items.count == 2 }
        XCTAssertEqual(store.visibleIndices.count, 2)
        XCTAssertEqual(rating("a.txt", in: store), .no)
        try await close(store)
    }

    func testCleanUpSeesOnlyTheSelection() async throws {
        let first = makeStore()
        first.openFolder(root)
        try await waitUntilReady(first)
        try rate("a.txt", .no, in: first)
        try rate("b.txt", .no, in: first)
        try await close(first)
        let store = makeStore()
        store.openFolder(root, selection: FileSelection(folder: root, names: ["c.txt"]))
        try await waitUntilReady(store)
        XCTAssertFalse(store.hasCleanUpTargets(for: .trashNo), "a and b are No, but not in this selection")
        try rate("c.txt", .no, in: store)
        XCTAssertTrue(store.hasCleanUpTargets(for: .trashNo))
        try await close(store)
    }

    func testASelectionOpenedDuringLaunchRecoveryStaysASelection() async throws {
        let journals = support.appendingPathComponent("Interrupted")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let source = support.appendingPathComponent("SOURCE.JPG")
        try Data("photo".utf8).write(to: source)
        let writer = try FileOperationJournal.start(kind: .exportMove, seeds: [
            .init(itemID: "SOURCE.JPG", source: source, destination: support.appendingPathComponent("EXPORTED.JPG")),
        ], directory: journals)
        XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))
        let store = makeStore(recovers: journals)
        XCTAssertTrue(store.isRecoveringInterruptedOperations)
        store.openFolder(root, selection: FileSelection(folder: root, names: ["b.txt"]))
        XCTAssertNil(store.sourceFolder)
        try await waitUntilReady(store)
        XCTAssertEqual(names(store), ["b.txt"])
        try await close(store)
    }

    func testDroppingSeveralFilesOpensThem() async throws {
        let store = makeStore()
        let opening = FolderOpening()
        opening.store = store
        XCTAssertTrue(opening.openDroppedFolder(["a.txt", "c.txt"].map {
            NSItemProvider(item: file($0) as NSURL, typeIdentifier: UTType.fileURL.identifier)
        }))
        for _ in 0..<500 where store.sourceFolder == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await waitUntilReady(store)
        XCTAssertNil(opening.error)
        XCTAssertEqual(names(store), ["a.txt", "c.txt"])
        try await close(store)
    }

    // MARK: Helpers

    private func makeStore(recovers journals: URL? = nil) -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: support.appendingPathComponent("Backups")),
                     operationJournalDirectory: journals ?? support.appendingPathComponent("Journals"),
                     automaticallyRecoversInterruptedOperations: journals != nil,
                     reviewDefaults: defaults, usageCountsSender: nil)
    }
    private func file(_ name: String) -> URL { root.appendingPathComponent(name) }
    private func names(_ store: SessionStore) -> [String] { store.items.map(\.id).sorted() }
    private func rating(_ id: String, in store: SessionStore) -> Rating? { store.items.first { $0.id == id }?.rating }

    private func rate(_ id: String, _ rating: Rating, in store: SessionStore) throws {
        store.setIndex(try XCTUnwrap(store.items.firstIndex { $0.id == id }))
        store.rate(rating)
    }

    private func waitForSavedFingerprint(of name: String) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for _ in 0..<1_000 {
            if let data = try? Data(contentsOf: SessionPersistence.sidecarURL(for: root)),
               let session = try? decoder.decode(SessionFile.self, from: data),
               session.entries.first(where: { $0.filename == name })?.contentSHA256 != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No fingerprint was saved for \(name)")
    }

    private func close(_ store: SessionStore) async throws {
        store.closeSession()
        for _ in 0..<500 where store.sourceFolder != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(store.sourceFolder)
    }

    private func waitUntilReady(_ store: SessionStore, until condition: () -> Bool = { true }) async throws {
        for _ in 0..<500 {
            if case .ready = store.phase, !store.isFileOperationRunning, condition() { return }
            if let error = store.scanError { XCTFail(error); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The disposable folder did not open")
    }
}
