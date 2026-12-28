import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Drag-out of originals through real AppKit mouse events on the rendered
/// Grid, Browser and Gallery. The native session is replaced by a recorder
/// (the global drag loop needs the desktop); pointer routing, the operation
/// mask and the pasteboard payload are the production objects.
@MainActor
final class OriginalFileDragTests: XCTestCase {
    private struct Started {
        let view: NSView
        let items: [NSDraggingItem]
        let event: NSEvent
        let source: OriginalFileDragSource
    }

    private var started: [Started] = []

    override func setUp() async throws {
        try await super.setUp()
        started = []
        OriginalFileDragStarter.override = { [weak self] view, items, event, source in
            self?.started.append(Started(view: view, items: items, event: event, source: source))
        }
        // Production reads the hardware button (`NSEvent.pressedMouseButtons`),
        // which synthetic events never press but someone using the Mac may:
        // a held button started this suite's sessions from an earlier event.
        // Tests of the held-pointer path opt in.
        OriginalFileDragArm.isPointerHeld = { false }
    }

    override func tearDown() async throws {
        started.forEach { $0.source.finish() }
        OriginalFileDragStarter.override = nil
        OriginalFileDragArm.isPointerHeld = { NSEvent.pressedMouseButtons & 1 != 0 }
        try await super.tearDown()
    }

    // MARK: - Grid

    func testGridMediaDragCopiesSelectionWithoutSelectingOrOpening() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        try addPair(to: store, fixture: fixture, at: 1)
        store.setIndex(0)
        store.setSelection([0, 1, 2])
        let selectionBefore = store.selectedIndices
        let (host, window) = mount(GridView(store: store), size: CGSize(width: 700, height: 560))
        defer { close(store, window) }
        try await SelectionInteractionFixture.settle(host)
        try await waitForThumbnails(store, indices: [0, 2])
        let surface = try mediaSurface(forItem: 2, store: store, in: host)

        // Below the threshold nothing starts; past it exactly one session.
        let down = try mouse(.leftMouseDown, surface, CGPoint(x: 0.5, y: 0.72), window, number: 1)
        NSApp.sendEvent(down)
        XCTAssertFalse(surface.dragArm.hasPendingSweepForTesting, "Mouse-down resolves and reads nothing")
        let crossing = try mouse(.leftMouseDragged, surface, CGPoint(x: 0.92, y: 0.9), window, number: 4)
        NSApp.sendEvent(try mouse(.leftMouseDragged, surface, CGPoint(x: 0.52, y: 0.72), window, number: 2))
        XCTAssertTrue(started.isEmpty, "Under 8 points is still a click")
        XCTAssertFalse(surface.dragArm.hasPendingSweepForTesting)
        NSApp.sendEvent(try mouse(.leftMouseDragged, surface, CGPoint(x: 0.9, y: 0.9), window, number: 3))
        XCTAssertTrue(surface.dragArm.hasPendingSweepForTesting, "The threshold starts the existence sweep")
        await surface.dragArm.waitForExistenceCheckForTesting()
        NSApp.sendEvent(crossing)
        NSApp.sendEvent(try mouse(.leftMouseUp, surface, CGPoint(x: 0.92, y: 0.9), window, number: 5))
        try await SelectionInteractionFixture.settle(host)

        XCTAssertEqual(started.count, 1)
        let session = try XCTUnwrap(started.first)
        XCTAssertTrue(session.view === surface)
        XCTAssertEqual(session.event.type, .leftMouseDragged, "The session starts from the latest drag event")
        XCTAssertEqual(session.event.locationInWindow, crossing.locationInWindow)
        XCTAssertNotEqual(session.event.locationInWindow, down.locationInWindow)
        let expected = [0, 1, 2].flatMap { store.items[$0].individualFiles.map(\.url) }
        XCTAssertEqual(expected.count, 4, "The RAW+JPEG pair contributes both files")
        XCTAssertEqual(try pasteboardURLs(session.items), expected)
        XCTAssertEqual(session.source.targets.files[session.source.targets.leaderFileIndex].itemIndex, 2,
                       "The grabbed tile leads the drag")
        assertCopyOnly(session.source)
        XCTAssertEqual(store.selectedIndices, selectionBefore, "Drag never changes selection")
        XCTAssertEqual(store.currentIndex, 0, "Drag is not a click")
        XCTAssertEqual(store.viewMode, .grid, "Drag never opens Gallery")
        XCTAssertTrue(OriginalFileDragSource.hasActiveSession, "Louppe's own drop target refuses this session")
        session.source.finish()
        XCTAssertFalse(OriginalFileDragSource.hasActiveSession)
    }

    func testGridDragOfUnselectedTileCarriesOnlyThatItem() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 12)
        store.setIndex(0)
        store.setSelection([0, 1])
        let (host, window) = mount(GridView(store: store), size: CGSize(width: 700, height: 560))
        defer { close(store, window) }
        try await SelectionInteractionFixture.settle(host)
        try await waitForThumbnails(store, indices: [4])
        let surface = try mediaSurface(forItem: 4, store: store, in: host)
        try await drag(surface, from: CGPoint(x: 0.5, y: 0.72), to: CGPoint(x: 0.1, y: 0.95), window: window)

        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(try pasteboardURLs(try XCTUnwrap(started.first).items), [store.items[4].primaryURL])
        XCTAssertEqual(store.selectedIndices, [0, 1])
        XCTAssertEqual(store.currentIndex, 0)
    }

    func testMissingOriginalsAreLeftOutAndAllMissingStartsNothing() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 8)
        store.setIndex(0)
        store.setSelection([0, 1])
        try FileManager.default.removeItem(at: store.items[1].primaryURL)
        let (host, window) = mount(GridView(store: store), size: CGSize(width: 700, height: 560))
        defer { close(store, window) }
        try await SelectionInteractionFixture.settle(host)
        try await waitForThumbnails(store, indices: [0, 6])
        let surface = try mediaSurface(forItem: 0, store: store, in: host)
        try await drag(surface, from: CGPoint(x: 0.5, y: 0.72), to: CGPoint(x: 0.9, y: 0.95), window: window)
        XCTAssertEqual(try pasteboardURLs(try XCTUnwrap(started.first).items), [store.items[0].primaryURL])
        started.forEach { $0.source.finish() }
        started = []

        try FileManager.default.removeItem(at: store.items[6].primaryURL)
        let missing = try mediaSurface(forItem: 6, store: store, in: host)
        try await drag(missing, from: CGPoint(x: 0.5, y: 0.72), to: CGPoint(x: 0.9, y: 0.95), window: window)
        XCTAssertTrue(started.isEmpty, "No existing original: no drag")
        XCTAssertEqual(store.currentIndex, 0, "The abandoned drag is not a click either")
    }

    // MARK: - Browser

    // MARK: - Gallery

    func testGalleryDragPressedOnOnePhotoNeverDragsTheNext() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 4)
        store.viewMode = .gallery
        store.setIndex(2)
        let (host, window) = mount(GalleryView(store: store), size: CGSize(width: 900, height: 600))
        defer { close(store, window) }
        _ = try await waitForView(FittedImageDoubleClickView.self, in: host)
        try await Task.sleep(for: .milliseconds(300)) // Photo B's preview is now cached.
        store.setIndex(1)
        let fitted = try await waitForView(FittedImageDoubleClickView.self, in: host)
        try await Task.sleep(for: .milliseconds(300))
        let counter = DragReadCounter()
        OriginalFileDragArm.presenceCheckForTesting = { _ in counter.increment(); return true }
        defer { OriginalFileDragArm.presenceCheckForTesting = nil }

        // Press on A, step to B with the button held, then cross the threshold.
        NSApp.sendEvent(try mouse(.leftMouseDown, fitted, CGPoint(x: 0.5, y: 0.5), window, number: 1))
        XCTAssertTrue(fitted.dragArm.isArmed)
        store.goNext()
        XCTAssertEqual(store.currentIndex, 2)
        try await SelectionInteractionFixture.settle(host)
        let current = try await waitForView(FittedImageDoubleClickView.self, in: host)
        XCTAssertTrue(current === fitted, "The cached photo reuses the fitted view (the case under test)")
        NSApp.sendEvent(try mouse(.leftMouseDragged, fitted, CGPoint(x: 0.7, y: 0.7), window, number: 2))
        XCTAssertFalse(fitted.dragArm.hasPendingSweepForTesting, "The stale gesture reads nothing")
        XCTAssertFalse(fitted.dragArm.isArmed, "The stale gesture is cancelled")
        NSApp.sendEvent(try mouse(.leftMouseDragged, fitted, CGPoint(x: 0.8, y: 0.8), window, number: 3))
        NSApp.sendEvent(try mouse(.leftMouseUp, fitted, CGPoint(x: 0.8, y: 0.8), window, number: 4))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(started.isEmpty, "Neither A nor B is dragged")
        XCTAssertEqual(counter.value, 0, "No file of either photo is read")

        // A new press on B drags B.
        try await drag(fitted, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.7, y: 0.7), window: window)
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(try pasteboardURLs(try XCTUnwrap(started.first).items), [store.items[2].primaryURL])
    }

    // MARK: - Mouse-down cost, cancellation, window ordering, touch scrolling

    func testStalledSweepIsNeverStackedAndOnlyTheNewestGestureReads() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 4)
        store.setIndex(0)
        let (host, window) = mount(GridView(store: store), size: CGSize(width: 700, height: 560))
        defer { close(store, window) }
        try await SelectionInteractionFixture.settle(host)
        let surface = try mediaSurface(forItem: 0, store: store, in: host)

        // A stalled network share: every read blocks until the gate opens.
        let gate = DragGate()
        let entered = DragEntryLog()
        OriginalFileDragArm.presenceCheckForTesting = { file in
            entered.record(file.fileID)
            gate.waitUntilOpen()
            return true
        }
        defer { OriginalFileDragArm.presenceCheckForTesting = nil; gate.open() }
        OriginalFileDragArm.isPointerHeld = { true }
        let scopes = DragReadCounter()
        let access = MediaReadAccess(authorizedURL: fixture.root, resourceAccess: SecurityScopedResourceAccess(
            start: { _ in scopes.increment(); return true }, stop: { _ in scopes.decrement() }))
        func targets(_ prefix: String) -> OriginalFileTargets {
            OriginalFileTargets(files: (0..<40).map {
                OriginalFileTarget(fileID: "\(prefix)\($0)", url: URL(fileURLWithPath: "/Volumes/NAS/\(prefix)\($0).CR3"),
                                   itemIndex: 0)
            }, leaderFileIndex: 0)
        }
        func gesture(_ prefix: String, number: Int) throws -> OriginalFileDragArm {
            let arm = OriginalFileDragArm()
            let payload = targets(prefix)
            arm.arm(event: try mouse(.leftMouseDown, surface, CGPoint(x: 0.5, y: 0.72), window, number: number),
                    at: .zero, resolve: {
                OriginalFileDragPlan(targets: payload, mediaFrame: surface.bounds, leaderImage: nil,
                                     readAccess: access, cachedImage: { _ in nil }, isStillValid: { true })
            })
            arm.dragged(try mouse(.leftMouseDragged, surface, CGPoint(x: 0.9, y: 0.95), window, number: number + 1),
                        to: CGPoint(x: 20, y: 20), in: surface)
            XCTAssertTrue(arm.hasPendingSweepForTesting)
            return arm
        }

        let first = try gesture("a", number: 1)
        let deadline = ContinuousClock.now + .seconds(5)
        while entered.count < OriginalFileTargets.checkConcurrency, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(entered.count, OriginalFileTargets.checkConcurrency, "Every lane is blocked")
        // Cancel and re-arm twice while the first sweep's reads are stuck.
        first.mouseUp()
        let second = try gesture("b", number: 3)
        try await Task.sleep(for: .milliseconds(100))
        second.mouseUp()
        let third = try gesture("c", number: 5)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(entered.count, OriginalFileTargets.checkConcurrency, "No further reads enter while reads are blocked")
        XCTAssertEqual(scopes.value, 1, "Only the blocked sweep holds a read scope; a waiting gesture takes one when its reads start")
        XCTAssertTrue(started.isEmpty)

        gate.open()
        await third.waitForExistenceCheckForTesting()
        let ids = entered.ids
        XCTAssertFalse(ids.contains { $0.hasPrefix("b") }, "The superseded gesture never reads")
        XCTAssertEqual(ids.filter { $0.hasPrefix("a") }.count, OriginalFileTargets.checkConcurrency,
                       "The cancelled sweep stops after its in-flight reads")
        XCTAssertEqual(ids.filter { $0.hasPrefix("c") }.count, 40, "The newest gesture checks every file")
        let firstC = try XCTUnwrap(ids.firstIndex { $0.hasPrefix("c") })
        XCTAssertFalse(ids[firstC...].contains { $0.hasPrefix("a") }, "Its reads begin only after the stuck ones return")
        XCTAssertEqual(started.count, 1, "The held pointer gets its drag")
        XCTAssertEqual(try pasteboardURLs(try XCTUnwrap(started.first).items).count, 40)
        XCTAssertEqual(scopes.value, 1, "Only the live drag session keeps a read scope")
        started.forEach { $0.source.finish() }
        started = []
        XCTAssertEqual(scopes.value, 0)
        _ = second
    }

    func testSameNameReplacementIsLeftOutOfTheDrag() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 6)
        try bindScannedIdentities(store)
        store.setIndex(0)
        store.setSelection([0, 1])
        // Another app moves the reviewed file aside and writes a new one.
        let replaced = store.items[1].primaryURL
        try FileManager.default.moveItem(at: replaced, to: replaced.appendingPathExtension("moved"))
        try FileManager.default.copyItem(at: store.items[4].primaryURL, to: replaced)
        let (host, window) = mount(GridView(store: store), size: CGSize(width: 700, height: 560))
        defer { close(store, window) }
        try await SelectionInteractionFixture.settle(host)
        try await waitForThumbnails(store, indices: [0])
        // Opened elsewhere: attributes and permissions change, the file doesn't.
        try touchMetadataLikeLaunchServices(store.items[0].primaryURL)
        let surface = try mediaSurface(forItem: 0, store: store, in: host)
        try await drag(surface, from: CGPoint(x: 0.5, y: 0.72), to: CGPoint(x: 0.9, y: 0.95), window: window)
        XCTAssertEqual(try pasteboardURLs(try XCTUnwrap(started.first).items), [store.items[0].primaryURL],
                       "The replacement is not the reviewed original; the neighbor, whose xattrs and permissions changed, stays")
        started.forEach { $0.source.finish() }
        started = []

        // Only the replacement selected: no drag at all.
        store.setSelection([1])
        let replacedTile = try mediaSurface(forItem: 1, store: store, in: host)
        try await drag(replacedTile, from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.9, y: 0.95), window: window)
        XCTAssertTrue(started.isEmpty)
    }

    func testIdentityCheckMakesOneStatPerOriginalAndKeepsItsRules() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DragIdentity-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
        let names = ["current.JPG", "touched.JPG", "replaced.JPG", "missing.JPG", "link.JPG", "folder.JPG"]
        var files = try names.enumerated().map { offset, name in
            let url = try make(name)
            return OriginalFileTarget(fileID: name, url: url, itemIndex: offset,
                                      identity: try FileOperationJournal.captureIdentity(at: url))
        }
        let legacyFile = try make("legacy.JPG")
        let legacyLink = root.appendingPathComponent("legacy-link.JPG")
        try FileManager.default.createSymbolicLink(at: legacyLink, withDestinationURL: legacyFile)
        files.append(OriginalFileTarget(fileID: "legacy", url: legacyFile, itemIndex: 6))
        files.append(OriginalFileTarget(fileID: "legacy-link", url: legacyLink, itemIndex: 7))

        try touchMetadataLikeLaunchServices(files[1].url) // ctime only: still current.
        try FileManager.default.moveItem(at: files[2].url, to: root.appendingPathComponent("aside"))
        try Data("new bytes".utf8).write(to: files[2].url) // Same name, new file.
        try FileManager.default.removeItem(at: files[3].url)
        try FileManager.default.removeItem(at: files[4].url)
        try FileManager.default.createSymbolicLink(at: files[4].url, withDestinationURL: files[0].url)
        try FileManager.default.removeItem(at: files[5].url)
        try FileManager.default.createDirectory(at: files[5].url, withIntermediateDirectories: false)

        let targets = OriginalFileTargets(files: files, leaderFileIndex: 2)
        OriginalFileTargets.statCallsForTesting = 0
        let present = try XCTUnwrap(targets.existing())
        XCTAssertEqual(OriginalFileTargets.statCallsForTesting, files.count, "One lstat per original")
        XCTAssertEqual(present.files.map(\.fileID), ["current.JPG", "touched.JPG", "legacy"],
                       "Replacement, missing file, symlink and folder are left out; xattr-only changes stay")
        XCTAssertEqual(present.leaderFileIndex, 0, "A missing leader falls back to the first present file")
    }

    // MARK: - Resolver

    func testResolverOriginRulesPairsAndPhotos() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 5)
        try addPair(to: store, fixture: fixture, at: 3)
        store.rate(.yes, at: 3)
        store.setIndex(1)

        // No explicit selection: the current item.
        XCTAssertEqual(store.originalFileTargets(for: .selection)?.urls, [store.items[1].primaryURL])
        store.setSelection([3, 0])
        let selected = try XCTUnwrap(store.originalFileTargets(for: .selection))
        XCTAssertEqual(selected.urls, [store.items[0].primaryURL] + store.items[3].individualFiles.map(\.url),
                       "Visible order, primary before companion")
        let grabbed = try XCTUnwrap(store.originalFileTargets(for: .item(index: 3, revision: store.items[3].contentRevision)))
        XCTAssertEqual(grabbed.urls, selected.urls)
        XCTAssertEqual(grabbed.files[grabbed.leaderFileIndex].url, store.items[3].primaryURL)
        XCTAssertEqual(store.originalFileTargets(for: .item(index: 4, revision: store.items[4].contentRevision))?.urls,
                       [store.items[4].primaryURL], "Outside the selection: only the grabbed item")
        XCTAssertNil(store.originalFileTargets(for: .item(index: 4, revision: store.items[0].contentRevision)),
                     "A stale revision resolves nothing")

        store.phase = .scanning(found: 0)
        XCTAssertFalse(store.canHandOffOriginals(.selection))
        XCTAssertNil(store.originalFileTargets(for: .selection))
        store.phase = .ready

        // Apple Photos items carry synthetic URLs and are never handed off.
        let photos = PhotoItem(primaryFile: PhotoFile(id: "photos-1", url: fixture.root.appendingPathComponent("photos-1.heic"),
            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1,
            photosMedia: PhotosMediaReference(assetID: "asset-0",
                session: PhotosMediaSession(provider: MockPhotosMedia(), folder: fixture.root))))
        store.items.append(photos)
        store.rebuildDerivedDataForTesting()
        let photosIndex = store.items.count - 1
        XCTAssertFalse(store.canDragOriginal(at: photosIndex))
        XCTAssertNil(store.originalFileTargets(for: .item(index: photosIndex, revision: photos.contentRevision)))
    }

    func testCopyMaskIgnoresModifiersAndBothContexts() {
        XCTAssertEqual(OriginalFileDragSource.operationMask(for: .outsideApplication), .copy)
        XCTAssertEqual(OriginalFileDragSource.operationMask(for: .withinApplication), .copy)
    }

    // MARK: - Helpers

    private func assertCopyOnly(_ source: OriginalFileDragSource, file: StaticString = #filePath, line: UInt = #line) {
        let session = NSDraggingSession()
        for context in [NSDraggingContext.outsideApplication, .withinApplication] {
            XCTAssertEqual(source.draggingSession(session, sourceOperationMaskFor: context), .copy,
                           "Copy only, never Move, Link or Delete", file: file, line: line)
        }
        XCTAssertTrue(source.ignoreModifierKeys(for: session), "Command/Option cannot change the mask", file: file, line: line)
    }

    private func pasteboardURLs(_ items: [NSDraggingItem]) throws -> [URL] {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("louppe.test.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting }))
        XCTAssertEqual(pasteboard.pasteboardItems?.count, items.count, "One pasteboard item per original")
        let urls = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL])
        XCTAssertEqual(urls.count, items.count, "Only file URLs, no promises or other types")
        return urls.map(\.standardizedFileURL)
    }

    /// Gives fixture items the identity a real folder scan records.
    private func bindScannedIdentities(_ store: SessionStore) throws {
        store.items = try store.items.map { item in
            PhotoItem(primaryFile: PhotoFile(id: item.id, url: item.primaryURL, captureDate: nil,
                cameraModel: nil, lensModel: nil, fileSize: item.fileSize,
                scannedIdentity: try FileOperationJournal.captureIdentity(at: item.primaryURL)))
        }
        store.rebuildDerivedDataForTesting()
    }

    private func addPair(to store: SessionStore, fixture: SelectionInteractionFixture, at index: Int) throws {
        let jpeg = store.items[index].primaryURL
        let raw = jpeg.deletingPathExtension().appendingPathExtension("CR3")
        try Data("raw".utf8).write(to: raw)
        store.items[index] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: jpeg,
                                       captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 3)
        store.rebuildDerivedDataForTesting()
    }

    private func mount<V: View>(_ view: V, size: CGSize) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.accessibilityEnabled, true)))
        return (host, SelectionInteractionFixture.mount(host, size: size))
    }

    private func close(_ store: SessionStore, _ window: NSWindow) {
        store.beginTerminationPreparation()
        window.contentView = nil
        window.close()
    }

    private func waitForThumbnails(_ store: SessionStore, indices: [Int]) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while indices.contains(where: { ImagePipeline.shared.cachedThumbnail(for: store.items[$0]) == nil }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Thumbnails did not load") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func waitForView<T: NSView>(_ type: T.Type, in host: NSView) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let view = SelectionInteractionFixture.descendants(host).compactMap({ $0 as? T }).first(where: { $0.bounds.width > 50 }) {
                try await Task.sleep(for: .milliseconds(50))
                return view
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("\(T.self) did not mount")
        throw CancellationError()
    }

    /// The media-square surface of the tile showing `index` (its caption
    /// surface is shorter than 100 points).
    private func mediaSurface(forItem index: Int, store: SessionStore, in host: NSView) throws -> GridImmediateClickSurface.ClickView {
        let name = store.items[index].displayName
        let element = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
            SelectionInteractionFixture.label($0) == name
        }, "Tile \(name) is not mounted")
        let frame = try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue
        let windowFrame = try XCTUnwrap(host.window).convertFromScreen(frame)
        return try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? GridImmediateClickSurface.ClickView }
            .filter { $0.bounds.height > 100 }
            .first { $0.convert($0.bounds, to: nil).intersection(windowFrame).width > 50 })
    }

    /// A point given as fractions of the view's bounds, from its top-left.
    private func mouse(_ type: NSEvent.EventType, _ view: NSView, _ unit: CGPoint, _ window: NSWindow,
                       number: Int) throws -> NSEvent {
        let local = CGPoint(x: view.bounds.width * unit.x,
                            y: view.isFlipped ? view.bounds.height * unit.y : view.bounds.height * (1 - unit.y))
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    private func drag(_ view: NSView, from: CGPoint, to: CGPoint, window: NSWindow) async throws {
        NSApp.sendEvent(try mouse(.leftMouseDown, view, from, window, number: 1))
        NSApp.sendEvent(try mouse(.leftMouseDragged, view, to, window, number: 2))
        if let arm = (view as? GridImmediateClickSurface.ClickView)?.dragArm ?? (view as? FittedImageDoubleClickView)?.dragArm {
            await arm.waitForExistenceCheckForTesting()
        }
        NSApp.sendEvent(try mouse(.leftMouseDragged, view, to, window, number: 3))
        NSApp.sendEvent(try mouse(.leftMouseUp, view, to, window, number: 4))
        try await Task.sleep(for: .milliseconds(30))
    }
}

/// Thread-safe counter for injected off-main checks.
private final class DragReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
    func decrement() { lock.withLock { count -= 1 } }
}

/// Blocks injected reads until opened, like a stalled network volume.
private final class DragGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false
    func open() { condition.lock(); isOpen = true; condition.broadcast(); condition.unlock() }
    func waitUntilOpen() { condition.lock(); while !isOpen { condition.wait() }; condition.unlock() }
}

/// The order in which injected reads began.
private final class DragEntryLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    var ids: [String] { lock.withLock { entries } }
    var count: Int { lock.withLock { entries.count } }
    func record(_ id: String) { lock.withLock { entries.append(id) } }
}

/// What macOS and Launch Services do to a file opened elsewhere: an extended
/// attribute and a permission change. Content, inode and mtime stay; ctime moves.
func touchMetadataLikeLaunchServices(_ url: URL) throws {
    var before = stat()
    XCTAssertEqual(lstat(url.path, &before), 0)
    usleep(20_000)
    let value = Data(repeating: 7, count: 16)
    let result = value.withUnsafeBytes { bytes in
        setxattr(url.path, "com.apple.lastuseddate#PS", bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
    }
    XCTAssertEqual(result, 0, "setxattr")
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    var after = stat()
    XCTAssertEqual(lstat(url.path, &after), 0)
    XCTAssertNotEqual(after.st_ctimespec.tv_sec * 1_000_000_000 + after.st_ctimespec.tv_nsec,
                      before.st_ctimespec.tv_sec * 1_000_000_000 + before.st_ctimespec.tv_nsec,
                      "The fixture must move the inode change time")
    XCTAssertEqual(after.st_ino, before.st_ino)
}
