import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Louppe

/// A large archive opens on its remembered folder, read-only, while the full
/// scan runs; Ready keeps that scope only by exact directory identity.
@MainActor
final class OpeningFolderScopeTests: XCTestCase {
    private static let names = ["root.JPG", "A/one.JPG", "A/Nested/two.JPG", "A/X.NEF", "B/X.JPG", "B/three.JPG"]

    func testReplacedRememberedFolderFallsBackToItsVerifiedAncestor() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A/Nested")
        try FileManager.default.moveItem(at: fixture.source.appendingPathComponent("A/Nested"),
                                         to: fixture.root.appendingPathComponent("previous-nested"))
        try FileManager.default.createDirectory(at: fixture.source.appendingPathComponent("A/Nested"),
                                                withIntermediateDirectories: true)
        try ArchiveMetadataFixture.jpeg(camera: "Replacement")
            .write(to: fixture.source.appendingPathComponent("A/Nested/new.JPG"))
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "A", "a replacement never inherits the remembered folder")
        XCTAssertTrue(opening.items.contains { $0.primaryFile.id == "A/Nested/new.JPG" })
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "A")
        await finish(store)
    }

    /// The cached preview's scope is verified before discovery. A folder
    /// replaced after that check is not the one the photographer browsed.
    func testFolderReplacedAfterCachedScopeHandsOffToAllMedia() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A")
        let gate = StageGate(.discovery)
        var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
        hooks.metadataIndex = try fixture.metadata.index()
        let store = fixture.store(hooks: hooks)
        store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
        let opening = try await waitForOpening(store)
        XCTAssertTrue(opening.isCached)
        XCTAssertEqual(opening.scope?.folderID, "A")
        let one = try XCTUnwrap(opening.items.first { $0.primaryFile.id == "A/one.JPG" })
        opening.select(one.id)
        try FileManager.default.moveItem(at: fixture.source.appendingPathComponent("A"),
                                         to: fixture.root.appendingPathComponent("previous-A"))
        try FileManager.default.createDirectory(at: fixture.source.appendingPathComponent("A"),
                                                withIntermediateDirectories: true)
        try ArchiveMetadataFixture.jpeg(camera: "Replacement")
            .write(to: fixture.source.appendingPathComponent("A/one.JPG"))
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "", "the browsed folder no longer exists")
        XCTAssertNotEqual(store.currentItem?.primaryFile.scannedIdentity, one.primaryFile.scannedIdentity)
        await finish(store)
    }

    /// The browsed folder was replaced after the cached scope check and every
    /// browsed anchor went with it: Ready still lands in All Media, never in
    /// the remembered parent.
    func testReplacedScopeWithoutSurvivingAnchorsHandsOffToAllMedia() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A/Nested")
        let gate = StageGate(.discovery)
        var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
        hooks.metadataIndex = try fixture.metadata.index()
        let store = fixture.store(hooks: hooks)
        store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "A/Nested")
        let two = try XCTUnwrap(opening.items.first { $0.primaryFile.id == "A/Nested/two.JPG" })
        opening.select(two.id)
        opening.recordViewport(.init(surface: .grid, physicalFileID: "A/Nested/two.JPG", topOffset: -4))
        try FileManager.default.moveItem(at: fixture.source.appendingPathComponent("A/Nested"),
                                         to: fixture.root.appendingPathComponent("previous-nested"))
        try FileManager.default.createDirectory(at: fixture.source.appendingPathComponent("A/Nested"),
                                                withIntermediateDirectories: true)
        try ArchiveMetadataFixture.jpeg(camera: "Replacement")
            .write(to: fixture.source.appendingPathComponent("A/Nested/two.JPG"))
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "", "the folder shown during opening is gone")
        XCTAssertNil(store.pendingOpeningViewportReceipt(for: .grid).flatMap {
            $0.topOffset == -4 ? $0 : nil }, "the replaced file's viewport is not handed off")
        await finish(store)
    }

    /// A pair split at Ready can leave its surviving RAW outside the folder
    /// the opening showed; it must not become an invisible current item.
    func testHandedOffCurrentOutsideReadyScopeFallsBackToAVisibleItem() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("B", includesDescendants: false)
        let gate = StageGate(.discovery)
        var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
        hooks.metadataIndex = try fixture.metadata.index()
        let store = fixture.store(hooks: hooks)
        store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "B")
        let pair = try XCTUnwrap(opening.items.first { $0.individualFiles.map(\.id).contains("B/X.JPG") })
        XCTAssertEqual(pair.individualFiles.count, 2)
        opening.select(pair.id)
        opening.recordViewport(.init(surface: .grid, physicalFileID: pair.primaryFile.id, topOffset: -6))
        try FileManager.default.removeItem(at: fixture.source.appendingPathComponent("B/X.JPG"))
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "B")
        XCTAssertEqual(store.currentItem?.primaryFile.id, "B/three.JPG", "fall back to what Ready shows")
        XCTAssertNotEqual(store.pendingOpeningViewportReceipt(for: .grid)?.physicalFileID, pair.primaryFile.id)
        await finish(store)
    }

    /// The root path replaced by a link to the original while the scope
    /// lookup waits: paths below it name another tree, so no scope.
    func testRootReplacedDuringScopeLookupShowsAllMedia() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A")
        let writes = WriteGate()
        let persistence = ArchiveNavigationPersistence(fileURL: fixture.navigation, write: writes.write)
        let entered = StageGate(.previewPublication, blocks: false)
        let held = StageGate(.metadata)
        let reads = ArchiveMetadataReads()
        let hooks = SessionOpeningWorker.Hooks(willBeginStage: { stage in
            try entered.stage(stage)
            try held.stage(stage)
        }, metadataReader: { reads.read($0) })
        let store = fixture.store(hooks: hooks, navigation: persistence)
        var scopes: [String] = []
        let observation = store.$openingSession.sink { state in
            if let state { scopes.append(state.scope?.folderID ?? "") }
        }
        defer { observation.cancel() }
        writes.arm()
        let unrelated = try PinnedFolderIdentity(source: .capture(at: fixture.root))
        let blocker = Task.detached {
            try? await persistence.save(ArchiveNavigationMemory(index: ArchiveFolderIndex(
                root: fixture.root, directories: [], items: [])), for: unrelated)
        }
        try await writes.waitUntilBlocked()
        store.openFolder(fixture.source)
        try await entered.waitUntilEntered()
        try await Task.sleep(for: .milliseconds(100))
        let moved = fixture.root.appendingPathComponent("moved-source")
        try FileManager.default.moveItem(at: fixture.source, to: moved)
        try FileManager.default.createSymbolicLink(at: fixture.source, withDestinationURL: moved)
        writes.release()
        await blocker.value
        _ = try await waitForOpening(store)
        XCTAssertEqual(scopes, [""], "a replaced root never verifies a folder below it")
        held.release()
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if case .scanning = store.phase { try await Task.sleep(for: .milliseconds(10)) } else { break }
        }
        await finish(store)
    }

    func testLateScopeResultAfterCloseRescanOrAnotherOpenNeverPublishes() async throws {
        for action in ["close", "rescan", "other"] {
            let fixture = try Fixture(); defer { fixture.remove() }
            try await fixture.remember("A")
            let other = try ArchiveMetadataFixture(names: ["other.JPG"])
            defer { other.remove() }
            let writes = WriteGate()
            let persistence = ArchiveNavigationPersistence(fileURL: fixture.navigation, write: writes.write)
            let entered = StageGate(.previewPublication, blocks: false)
            let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: entered), navigation: persistence)
            // Only the retired opening's archive matters; another open may preview.
            var published: [String] = []
            let retired = fixture.source.standardizedFileURL.path + "/"
            let observation = store.$openingSession.sink { state in
                guard let state, state.items.contains(where: {
                    $0.primaryFile.url.standardizedFileURL.path.hasPrefix(retired) }) else { return }
                published.append(state.scope?.folderID ?? "")
            }
            defer { observation.cancel() }
            // Occupy the navigation actor so the scope lookup waits behind it.
            writes.arm()
            let unrelated = try PinnedFolderIdentity(source: .capture(at: other.source))
            let blocker = Task.detached {
                try? await persistence.save(ArchiveNavigationMemory(index: ArchiveFolderIndex(
                    root: other.source, directories: [], items: [])), for: unrelated)
            }
            try await writes.waitUntilBlocked()
            store.openFolder(fixture.source)
            try await entered.waitUntilEntered()
            try await Task.sleep(for: .milliseconds(100))
            switch action {
            case "close": store.closeSession()
            case "rescan": store.rescan()
            default: store.openFolder(other.source)
            }
            writes.release()
            await blocker.value
            if action == "close" {
                try await Task.sleep(for: .milliseconds(300))
                if case .welcome = store.phase {} else { XCTFail("\(action): close did not return to Welcome") }
            } else {
                try await ready(store)
                XCTAssertEqual(store.sourceFolder, action == "rescan" ? fixture.source.standardizedFileURL
                                                                    : other.source.standardizedFileURL, action)
            }
            // A rescan before any preview keeps no filter, so its own opening
            // previews once; the retired one never does.
            XCTAssertEqual(published, action == "rescan" ? ["A"] : [], "\(action): a retired opening published")
            await finish(store)
        }
    }

    /// Resolving a pin on an absent server can take long; another folder shows
    /// its cached photos and reaches Ready without waiting for it.
    func testAnotherPinBeingResolvedNeverDelaysAnOpening() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A", current: "A/one.JPG")
        let other = fixture.root.appendingPathComponent("Server", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let entered = expectation(description: "the pin is being resolved")
        entered.assertForOverFulfill = false
        let server = DispatchSemaphore(value: 0)
        let persistence = PinnedFoldersPersistence(
            storageDirectory: fixture.root.appendingPathComponent("pins"),
            operations: .init(resolve: { _ in
                entered.fulfill()
                _ = server.wait(timeout: .now() + 12)
                return .init(url: other, isStale: false)
            }, create: { Data($0.absoluteString.utf8) }, exists: { _ in true },
               access: .init(start: { _ in true }, stop: { _ in })))
        let pin = Task { _ = try? await persistence.pinSelectedFolder(url: other); _ = await persistence.refresh() }
        await fulfillment(of: [entered], timeout: 10)
        let gate = StageGate(.discovery)
        var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
        hooks.metadataIndex = try fixture.metadata.index()
        let store = fixture.store(hooks: hooks, pins: PinnedFoldersStore(persistence: persistence, observesSystemChanges: false))
        let start = ContinuousClock.now
        store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
        let opening = try await waitForOpening(store)
        XCTAssertTrue(opening.isCached)
        XCTAssertEqual(opening.currentItem?.primaryFile.id, "A/one.JPG")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(6))
        gate.release()
        try await ready(store)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(9))
        for _ in 0..<8 { server.signal() }
        await pin.value
        await finish(store)
    }

    func testScopeVerificationFollowsRememberedIdentityOnly() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        let index = ArchiveFolderIndex(root: fixture.source, directories: inventory.directories, items: inventory.items)
        let memory = ArchiveNavigationMemory(index: index, selectedFolderID: "A/Nested", includesDescendants: false)
        let scope = try XCTUnwrap(OpeningArchiveScope.verified(memory: memory, root: fixture.source))
        XCTAssertEqual(scope.folderID, "A/Nested")
        XCTAssertFalse(scope.includesDescendants)
        XCTAssertTrue(scope.contains(PhotoItem(primaryFile: try XCTUnwrap(inventory.items.first {
            $0.primaryFile.id == "A/Nested/two.JPG" }).primaryFile)))
        XCTAssertFalse(scope.contains(try XCTUnwrap(inventory.items.first { $0.primaryFile.id == "A/one.JPG" })))
        // A sibling that only shares the prefix is never in scope.
        let lookalike = ArchiveNavigationMemory(index: index, selectedFolderID: "A")
        let aScope = try XCTUnwrap(OpeningArchiveScope.verified(memory: lookalike, root: fixture.source))
        let prefixSibling = PhotoItem(primaryFile: PhotoFile(id: "AB/x.JPG",
            url: fixture.source.appendingPathComponent("AB/x.JPG"), captureDate: nil, cameraModel: nil,
            lensModel: nil, fileSize: 1, metadataIsLoaded: false))
        XCTAssertFalse(aScope.contains(prefixSibling))
        // A symlink where the folder was never verifies.
        try FileManager.default.moveItem(at: fixture.source.appendingPathComponent("A/Nested"),
                                         to: fixture.root.appendingPathComponent("moved"))
        try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("A/Nested"),
                                                   withDestinationURL: fixture.root.appendingPathComponent("moved"))
        XCTAssertEqual(OpeningArchiveScope.verified(memory: memory, root: fixture.source)?.folderID, "A")
        XCTAssertNil(OpeningArchiveScope.verified(memory: ArchiveNavigationMemory(index: index), root: fixture.source))
    }

    /// lstat follows ancestor links: a symlinked ancestor pointing at the moved
    /// original would match the remembered inode. Discovery never follows it.
    func testSymlinkedAncestorNeverVerifies() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        let index = ArchiveFolderIndex(root: fixture.source, directories: inventory.directories, items: inventory.items)
        let memory = ArchiveNavigationMemory(index: index, selectedFolderID: "A/Nested")
        XCTAssertEqual(OpeningArchiveScope.verified(memory: memory, root: fixture.source)?.folderID, "A/Nested")
        let moved = fixture.root.appendingPathComponent("outside-A")
        try FileManager.default.moveItem(at: fixture.source.appendingPathComponent("A"), to: moved)
        try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("A"), withDestinationURL: moved)
        XCTAssertNil(OpeningArchiveScope.verified(memory: memory, root: fixture.source))
    }

    // MARK: - Support

    private func settle(_ host: NSView) async throws {
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
        }
        host.layoutSubtreeIfNeeded()
    }

    private func collection(_ host: NSView) throws -> ReviewCollectionDocument {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        return try XCTUnwrap(descendants(host).lazy.compactMap { $0 as? ReviewCollectionDocument }.first)
    }

    private func scroll(_ host: NSView, by delta: CGFloat) async throws {
        let scroll = try XCTUnwrap(collection(host).enclosingScrollView)
        scroll.contentView.setBoundsOrigin(CGPoint(x: 0, y: scroll.contentView.bounds.minY + delta))
        scroll.reflectScrolledClipView(scroll.contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try await settle(host)
    }

    private func waitForOpening(_ store: SessionStore) async throws -> OpeningSessionState {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let opening = store.openingSession { return opening }
            if let error = store.scanError { XCTFail(error); throw TestError.opening }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("opening preview did not appear")
        throw TestError.opening
    }

    private func ready(_ store: SessionStore) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if case .ready = store.phase { return }
            if let error = store.scanError { XCTFail(error); throw TestError.opening }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("archive did not become ready")
        throw TestError.opening
    }

    private func finish(_ store: SessionStore) async {
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
    }

    private enum TestError: Error { case opening }

    @MainActor
    private final class Fixture {
        let metadata: ArchiveMetadataFixture
        let defaultsName = "Louppe-OpeningScope-\(UUID())"
        let defaults: UserDefaults
        var root: URL { metadata.root }
        var source: URL { metadata.source }
        var navigation: URL { root.appendingPathComponent("navigation.json") }
        var sidecar: URL { source.appendingPathComponent(SessionConstants.sidecarName) }

        init(names: [String] = OpeningFolderScopeTests.names) throws {
            metadata = try ArchiveMetadataFixture(names: names)
            defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
            defaults.set(ViewMode.grid.rawValue, forKey: ReviewPreferences.Keys.defaultView)
        }

        func store(hooks: SessionOpeningWorker.Hooks? = nil,
                   navigation persistence: ArchiveNavigationPersistence? = nil,
                   pins: PinnedFoldersStore? = nil) -> SessionStore {
            let store = SessionStore(
                persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                reviewDefaults: defaults, pinnedFolders: pins,
                archiveNavigationPersistence: persistence ?? ArchiveNavigationPersistence(fileURL: navigation))
            store.setRawJPEGPairingMode(.together)
            if let hooks { store.openingWorkerHooksForTesting = hooks }
            return store
        }

        /// Without a metadata index every primary misses, so the fresh
        /// preview always mounts; `gate` holds the worker after it.
        func freshPreviewHooks(gate: StageGate) -> SessionOpeningWorker.Hooks {
            let reads = ArchiveMetadataReads()
            return SessionOpeningWorker.Hooks(willBeginStage: gate.stage, metadataReader: { reads.read($0) })
        }

        /// One Ready session selects the folder and saves its memory and the
        /// warm metadata cache used by pinned opens.
        func remember(_ folderID: String, includesDescendants: Bool = true, current: String? = nil,
                      leavingViewport: (SessionStore) async throws -> Void = { _ in }) async throws {
            _ = try metadata.prepare(FolderScanner.discoverInventory(source), reads: ArchiveMetadataReads())
            let store = store()
            store.openFolder(source)
            let deadline = ContinuousClock.now + .seconds(15)
            while ContinuousClock.now < deadline {
                if case .ready = store.phase { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard case .ready = store.phase else { throw TestError.opening }
            store.selectArchiveFolder(folderID)
            store.setArchiveIncludesDescendants(includesDescendants)
            if let current, let index = store.items.firstIndex(where: { $0.primaryFile.id == current }) {
                store.setIndex(index)
            }
            try await leavingViewport(store)
            store.beginTerminationPreparation()
            _ = await store.saveSessionForTermination()
        }

        func remove() {
            defaults.removePersistentDomain(forName: defaultsName)
            metadata.remove()
        }
    }
}

/// Holds the opening worker at one stage until released.
final class StageGate: @unchecked Sendable {
    private let target: SessionOpeningStage
    private let blocks: Bool
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var entered = false

    init(_ target: SessionOpeningStage, blocks: Bool = true) {
        self.target = target
        self.blocks = blocks
    }

    var stage: @Sendable (SessionOpeningStage) throws -> Void {
        { [self] stage in
            guard stage == target else { return }
            lock.withLock { entered = true }
            if blocks { _ = semaphore.wait(timeout: .now() + 15) }
        }
    }

    func release() { semaphore.signal() }

    func waitUntilEntered() async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !lock.withLock({ entered }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(lock.withLock { entered }, "worker never reached \(target)")
    }
}

/// Blocks the navigation actor inside its durable write while armed.
private final class WriteGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var armed = false
    private var blocked = false

    var write: @Sendable (Data, URL) throws -> Void {
        { [self] data, url in
            if lock.withLock({ armed }) {
                lock.withLock { blocked = true }
                _ = semaphore.wait(timeout: .now() + 15)
            }
            try DurableFileIO.atomicWrite(data, to: url, fullSync: false)
        }
    }

    func arm() { lock.withLock { armed = true } }

    func release() {
        lock.withLock { armed = false }
        semaphore.signal()
    }

    func waitUntilBlocked() async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !lock.withLock({ blocked }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(lock.withLock { blocked }, "navigation write never started")
    }
}
