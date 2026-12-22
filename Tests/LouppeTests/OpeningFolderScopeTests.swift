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

    func testOpeningShowsRememberedFolderReadOnlyAndHandsOffScopeSelectionAndViewport() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A")
        let sidecar = try Data(contentsOf: fixture.sidecar)
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        let scope = try XCTUnwrap(opening.scope)
        XCTAssertEqual(scope.folderID, "A")
        XCTAssertTrue(scope.includesDescendants)
        // Pair-wide membership: the A/X.NEF + B/X.JPG pair belongs to A as well.
        XCTAssertEqual(Set(opening.items.flatMap(\.individualFiles).map(\.id)),
                       ["A/one.JPG", "A/Nested/two.JPG", "A/X.NEF", "B/X.JPG"])
        XCTAssertFalse(opening.isCached)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(store.canRate)
        store.rate(.yes)
        let nested = try XCTUnwrap(opening.items.first { $0.primaryFile.id == "A/Nested/two.JPG" })
        opening.select(nested.id)
        opening.recordViewport(.init(surface: .grid, physicalFileID: "A/Nested/two.JPG", topOffset: -8))
        XCTAssertEqual(try Data(contentsOf: fixture.sidecar), sidecar, "nothing is saved before Ready")
        gate.release()
        try await ready(store)
        XCTAssertNil(store.openingSession)
        XCTAssertEqual(store.archiveSelectedFolderID, "A", "browsing the remembered folder keeps its scope")
        XCTAssertTrue(store.archiveIncludesDescendants)
        XCTAssertEqual(store.currentItem?.primaryFile.id, "A/Nested/two.JPG")
        XCTAssertEqual(store.currentItem?.rating, .undecided, "opening is read-only")
        XCTAssertEqual(store.pendingOpeningViewportReceipt(for: .grid)?.physicalFileID, "A/Nested/two.JPG")
        XCTAssertEqual(store.pendingOpeningViewportReceipt(for: .grid)?.topOffset, -8)
        await finish(store)
    }

    func testDirectScopeAndCrossFolderPairWithoutInteractionRestoresRememberedPosition() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("B", includesDescendants: false, current: "A/X.NEF")
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "B")
        XCTAssertEqual(opening.scope?.includesDescendants, false)
        XCTAssertEqual(Set(opening.items.flatMap(\.individualFiles).map(\.id)), ["B/three.JPG", "A/X.NEF", "B/X.JPG"])
        XCTAssertNotEqual(opening.items.first?.primaryFile.id, "A/X.NEF", "fixture: not the default start")
        XCTAssertEqual(opening.currentItem?.primaryFile.id, "A/X.NEF", "remembered current is the starting point")
        XCTAssertNil(opening.handoff().currentPhysicalFileID, "a remembered starting point is not user intent")
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "B")
        XCTAssertFalse(store.archiveIncludesDescendants)
        XCTAssertEqual(store.currentItem?.primaryFile.id, "A/X.NEF")
        await finish(store)
    }

    func testScrollOnlyOpeningKeepsRememberedCurrentAndTheScroll() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("B", includesDescendants: false, current: "A/X.NEF")
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.currentItem?.primaryFile.id, "A/X.NEF")
        opening.recordViewport(.init(surface: .grid, physicalFileID: "B/three.JPG", topOffset: -12))
        XCTAssertNil(opening.handoff().currentPhysicalFileID)
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "B")
        XCTAssertEqual(store.currentItem?.primaryFile.id, "A/X.NEF", "the photo shown while opening stays current")
        XCTAssertEqual(store.pendingOpeningViewportReceipt(for: .grid)?.physicalFileID, "B/three.JPG")
        XCTAssertEqual(store.pendingOpeningViewportReceipt(for: .grid)?.topOffset, -12)
        await finish(store)
    }

    func testEmptyRememberedFolderKeepsAllMediaUntilReady() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.source.appendingPathComponent("Empty"),
                                                withIntermediateDirectories: true)
        try await fixture.remember("Empty")
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertNil(opening.scope, "no verified member to show: keep the current opening view")
        XCTAssertEqual(opening.items.flatMap(\.individualFiles).count, Self.names.count)
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "Empty")
        await finish(store)
    }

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

    /// On a case-insensitive volume the cached folder still verifies after a
    /// rename that changes only its case, but the scan lists it under a new ID.
    func testFolderRenamedOnlyInCaseStaysSelectedAtReady() async throws {
        for browses in [false, true] {
            let fixture = try Fixture(); defer { fixture.remove() }
            guard try fixture.source.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames == false else { throw XCTSkip("needs a case-insensitive volume") }
            try await fixture.remember("A/Nested", includesDescendants: false)
            XCTAssertEqual(rename(fixture.source.appendingPathComponent("A").path,
                                  fixture.source.appendingPathComponent("a").path), 0)
            let gate = StageGate(.discovery)
            var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
            hooks.metadataIndex = try fixture.metadata.index()
            let store = fixture.store(hooks: hooks)
            store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
            let opening = try await waitForOpening(store)
            XCTAssertEqual(opening.scope?.folderID, "A/Nested")
            if browses {
                opening.select(try XCTUnwrap(opening.items.first { $0.primaryFile.id == "A/Nested/two.JPG" }).id)
            }
            gate.release()
            try await ready(store)
            XCTAssertEqual(store.archiveSelectedFolderID, "a/Nested", "browses: \(browses)")
            XCTAssertFalse(store.archiveIncludesDescendants)
            XCTAssertEqual(store.currentItem?.primaryFile.id, "a/Nested/two.JPG")
            await finish(store)
        }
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

    /// A multi-selection that Ready still shows outranks the remembered
    /// current even when the handed-off current (a split pair's RAW) is hidden.
    func testSurvivingSelectionOutranksRememberedCurrentWhenHandedOffCurrentIsHidden() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try ArchiveMetadataFixture.jpeg(camera: "Fourth").write(to: fixture.source.appendingPathComponent("B/four.JPG"))
        try await fixture.remember("B", includesDescendants: false, current: "B/four.JPG")
        let gate = StageGate(.discovery)
        var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
        hooks.metadataIndex = try fixture.metadata.index()
        let store = fixture.store(hooks: hooks)
        store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "B")
        let pair = try XCTUnwrap(opening.items.first { $0.individualFiles.map(\.id).contains("B/X.JPG") })
        XCTAssertEqual(pair.primaryFile.id, "A/X.NEF", "fixture: the RAW leads the pair")
        let three = try XCTUnwrap(opening.items.first { $0.primaryFile.id == "B/three.JPG" })
        let four = try XCTUnwrap(opening.items.first { $0.primaryFile.id == "B/four.JPG" })
        opening.select(pair.id)
        opening.select(three.id, toggling: true)
        opening.select(four.id, toggling: true)
        XCTAssertEqual(opening.currentItem?.id, pair.id)
        // The JPEG goes, so the RAW stands alone in A, outside B.
        try FileManager.default.removeItem(at: fixture.source.appendingPathComponent("B/X.JPG"))
        gate.release()
        try await ready(store)
        XCTAssertEqual(store.archiveSelectedFolderID, "B")
        XCTAssertEqual(Set(store.selectedIndices.map { store.items[$0].primaryFile.id }),
                       ["B/three.JPG", "B/four.JPG"], "the surviving selection is kept")
        let current = try XCTUnwrap(store.currentItem?.primaryFile.id)
        XCTAssertTrue(["B/three.JPG", "B/four.JPG"].contains(current))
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

    /// A cached identity can predate a change: the remembered current needs
    /// a live match before it becomes the cached preview's starting point.
    func testCachedStartingPointNeedsALiveMatch() async throws {
        for changed in [false, true] {
            let fixture = try Fixture(); defer { fixture.remove() }
            try await fixture.remember("B", includesDescendants: false, current: "A/X.NEF")
            if changed {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                    ofItemAtPath: fixture.source.appendingPathComponent("A/X.NEF").path)
            }
            let gate = StageGate(.discovery)
            var hooks = SessionOpeningWorker.Hooks(willBeginStage: gate.stage)
            hooks.metadataIndex = try fixture.metadata.index()
            let store = fixture.store(hooks: hooks)
            store.openFolder(fixture.source, expectedPinnedIdentity: .init(source: try .capture(at: fixture.source)))
            let opening = try await waitForOpening(store)
            XCTAssertTrue(opening.isCached)
            XCTAssertEqual(opening.scope?.folderID, "B")
            XCTAssertNotEqual(opening.items.first?.primaryFile.id, "A/X.NEF", "fixture: not the default start")
            if changed {
                XCTAssertEqual(opening.currentItem?.id, opening.items.first?.id, "a changed file is not the start")
            } else {
                XCTAssertEqual(opening.currentItem?.primaryFile.id, "A/X.NEF", "an unchanged file is the start")
            }
            gate.release()
            try await ready(store)
            await finish(store)
        }
    }

    func testChangedRememberedCurrentIsNotThePreviewStartingPoint() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        // Folder memory whose current names A/X.NEF with another revision,
        // as after a same-name replacement.
        let inventory = try FolderScanner.discoverInventory(fixture.source)
        let index = ArchiveFolderIndex(root: fixture.source, directories: inventory.directories, items: inventory.items)
        let other = try FileOperationJournal.captureIdentity(at: fixture.source.appendingPathComponent("B/three.JPG"))
        let anchor = PinnedFolderFileAnchor(physicalFileID: "A/X.NEF", identity: other)
        let stale = PinnedFolderPosition(current: anchor, browser: nil, grid: .init(anchor: anchor, topOffset: -8))
        let memory = ArchiveNavigationMemory(index: index, selectedFolderID: "B", includesDescendants: false,
            entries: [.init(folderID: "B", directoryIdentity: index.node(for: "B")?.identity, position: stale)])
        try await ArchiveNavigationPersistence(fileURL: fixture.navigation)
            .save(memory, for: PinnedFolderIdentity(source: .capture(at: fixture.source)))
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "B")
        XCTAssertNotEqual(opening.items.first?.primaryFile.id, "A/X.NEF", "fixture: the fallback differs")
        XCTAssertEqual(opening.currentItem?.id, opening.items.first?.id,
                       "a changed file never becomes the starting point")
        XCTAssertNil(opening.startingViewport(for: .grid), "nor the starting viewport")
        gate.release()
        try await ready(store)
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

    /// An untouched opening starts at the saved viewport, so Ready moves
    /// nothing: in the remembered folder and in All Media, Grid and Browser.
    func testUntouchedOpeningKeepsItsViewportAtReady() async throws {
        for (folder, mode) in [("A", ViewMode.grid), ("", .grid), ("", .gallery)] {
            let label = "\(folder.isEmpty ? "All Media" : folder) \(mode)"
            let fixture = try Fixture(names: (0..<150).map { String(format: "A/p%03d.JPG", $0) } + ["B/x.JPG"])
            defer { fixture.remove() }
            fixture.defaults.set(mode.rawValue, forKey: ReviewPreferences.Keys.defaultView)
            try await fixture.remember(folder, current: "A/p080.JPG", leavingViewport: { store in
                let (window, host) = self.mount(store)
                defer { window.close() }
                try await self.settle(host)
                // The current tile stays, away from where following would put it.
                try await self.scroll(host, by: 200)
            })
            for scrolls in [false, true] {
                let gate = StageGate(.metadata)
                let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
                store.openFolder(fixture.source)
                let opening = try await waitForOpening(store)
                XCTAssertEqual(opening.scope?.folderID ?? "", folder, label)
                XCTAssertEqual(opening.currentItem?.primaryFile.id, "A/p080.JPG", label)
                let surface: OpeningViewportSurface = mode == .grid ? .grid : .browser
                XCTAssertNotNil(opening.startingViewport(for: surface), label)
                let (window, host) = mount(store)
                defer { window.close() }
                try await settle(host)
                let start = try XCTUnwrap(collection(host).snapshotViewport())
                if scrolls { try await scroll(host, by: -700) }
                let shown = try XCTUnwrap(collection(host).snapshotViewport())
                XCTAssertEqual(shown.physicalFileID != start.physicalFileID, scrolls, label)
                gate.release()
                try await ready(store)
                try await settle(host)
                // On screen, not the scroll offset: Ready adds a day header above.
                let after = try XCTUnwrap(collection(host).snapshotViewport())
                XCTAssertEqual(after.physicalFileID, shown.physicalFileID,
                               "\(label): \(scrolls ? "the scroll wins" : "nothing moves at Ready")")
                XCTAssertEqual(after.topOffset, shown.topOffset, accuracy: 1, label)
                await finish(store)
            }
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

    /// The drive drops out while opening. Welcome says to reconnect it, and
    /// opening it again shows the remembered folder first, as the first time.
    func testReopeningAfterAFailedOpeningShowsTheRememberedFolder() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A")
        let gate = StageGate(.metadata)
        let store = fixture.store(hooks: fixture.freshPreviewHooks(gate: gate))
        store.openFolder(fixture.source)
        _ = try await waitForOpening(store)
        let away = fixture.root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: fixture.source, to: away)
        gate.release()
        let deadline = ContinuousClock.now + .seconds(15)
        while store.scanError == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.scanError, L10n.text("The selected folder changed while Louppe was reading it. Nothing was saved; reconnect the original folder and try again."))
        guard case .welcome = store.phase else { return XCTFail("a failed opening returns to Welcome") }

        try FileManager.default.moveItem(at: away, to: fixture.source)
        let second = StageGate(.metadata)
        store.openingWorkerHooksForTesting = fixture.freshPreviewHooks(gate: second)
        store.openFolder(fixture.source)
        let opening = try await waitForOpening(store)
        XCTAssertEqual(opening.scope?.folderID, "A")
        second.release()
        try await ready(store)

        // Ready's rescan keeps its filter and selection, so it shows no preview.
        var previews = 0
        let observation = store.$openingSession.sink { if $0 != nil { previews += 1 } }
        defer { observation.cancel() }
        let rescanned = StageGate(.metadata, blocks: false)
        store.openingWorkerHooksForTesting = fixture.freshPreviewHooks(gate: rescanned)
        store.rescan()
        try await rescanned.waitUntilEntered()
        try await ready(store)
        XCTAssertEqual(previews, 0)
        await finish(store)
    }

    /// Rescan Folder needs an open folder, so Welcome never asks for it.
    func testFailedOpeningNamesAnActionWelcomeHas() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let changed = FolderScanner.ScanError.fileChangedDuringMetadataLoad
        XCTAssertEqual(FolderScanner.openingFailureMessage(changed, folder: fixture.source),
                       FolderScanner.ScanError.filesChangedDuringScan.localizedDescription)
        XCTAssertNotEqual(changed.localizedDescription,
                          FolderScanner.ScanError.filesChangedDuringScan.localizedDescription, "Ready keeps its own text")
        let gone = fixture.root.appendingPathComponent("gone")
        XCTAssertTrue(FolderScanner.openingFailureMessage(changed, folder: gone).contains(
            L10n.text("The selected folder changed while Louppe was reading it. Nothing was saved; reconnect the original folder and try again.")))
    }

    /// The toolbar count covers the whole archive, and appears only while
    /// metadata loads towards a known total.
    func testOpeningCountIsArchiveWideAndOnlyWhereTheTotalIsHonest() async throws {
        XCTAssertNil(SessionOpeningProgress(stage: .discovery, completed: 5, total: nil).archiveCount)
        XCTAssertNil(SessionOpeningProgress(stage: .pairing, completed: 6, total: 6).archiveCount)
        XCTAssertNil(SessionOpeningProgress(stage: .metadata, completed: 0, total: nil).archiveCount)
        XCTAssertEqual(SessionOpeningProgress(stage: .metadata, completed: 1_200, total: 16_848).archiveCount,
                       "\(L10n.number(1_200)) / \(L10n.number(16_848))")
        let fixture = try Fixture(); defer { fixture.remove() }
        try await fixture.remember("A")
        // Slower than the 100 ms progress updates.
        let store = fixture.store(hooks: SessionOpeningWorker.Hooks(metadataReader: { url in
            Thread.sleep(forTimeInterval: 0.4)
            return MetadataExtractor.scanInfo(for: url)
        }))
        var totals: Set<Int> = []
        let observation = store.$openingProgress.sink { progress in
            if let progress, progress.archiveCount != nil, let total = progress.total { totals.insert(total) }
        }
        defer { observation.cancel() }
        store.openFolder(fixture.source)
        let shown = try await waitForOpening(store).items.count
        try await ready(store)
        XCTAssertLessThan(shown, store.items.count, "fixture: only the folder is shown")
        XCTAssertEqual(totals, [store.items.count], "the count covers the archive, not the shown folder")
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

    private func mount(_ store: SessionStore) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: SessionView(store: store).localizedInterface())
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1200, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(CGSize(width: 1200, height: 700))
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        return (window, host)
    }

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
