import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class SelectionInteractionFixture {
    let root: URL
    let defaults: UserDefaults
    private let suite = "SelectionInteraction.\(UUID())"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SelectionInteraction-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: ReviewPreferences.Keys.advancesAfterDecision)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func store() -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
            photosDecisions: PhotosReviewDecisions(directory: root.appendingPathComponent("photos")),
            operationJournalDirectory: root.appendingPathComponent("operations"), reviewDefaults: defaults,
            pinnedFolders: PinnedFoldersStore(storageDirectory: root.appendingPathComponent("pins"), observesSystemChanges: false),
            archiveNavigationPersistence: ArchiveNavigationPersistence(fileURL: root.appendingPathComponent("navigation.json")))
    }

    func readyStore(count: Int) throws -> SessionStore {
        let store = store()
        store.items = try (0..<count).map { index in
            let name = String(format: "PHOTO_%03d.JPG", index)
            let image = NSImage(size: CGSize(width: 480, height: 320), flipped: false) { rect in
                NSColor(calibratedHue: CGFloat(index % 12) / 12, saturation: 0.3, brightness: 0.65, alpha: 1).setFill()
                rect.fill()
                ("Disposable \(index)" as NSString).draw(at: CGPoint(x: 30, y: 130),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.white])
                return true
            }
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])).write(to: root.appendingPathComponent(name))
            return PhotoItem(id: name, primaryURL: root.appendingPathComponent(name), pairedURL: nil,
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.viewMode = .grid
        store.sort = PhotoSort(key: .name, ascending: true)
        store.isGroupingEnabled = false
        store.rebuildDerivedDataForTesting()
        return store
    }

    /// One item's tile: a photo in a collection of its own, as Browser or Grid
    /// makes it, any other file as the SwiftUI tile it still has.
    @ViewBuilder
    static func tile(_ index: Int, of store: SessionStore, _ mode: ViewMode, sizes: GridTileImageSizes = GridTileImageSizes()) -> some View {
        let id = store.items[index].id, entry = ReviewCollectionEntry(id: id, index: index, physicalFileIDs: store.items[index].physicalFileIDs)
        let tiles = MediaTileSource(store: store, isGrid: mode == .grid, open: { store.setIndex($0) }, imageSizes: sizes)
        Group {
            if tiles.handles(entry) {
                ReviewCollection(
                    projection: ReviewCollectionProjection(sections: [ReviewCollectionSection(id: "tile", title: nil, entries: [entry])]),
                    style: mode == .grid ? .grid(thumbnailSize: 150) : .browser, tiles: tiles) { _ in AnyView(EmptyView()) }
            } else if mode == .grid {
                GridCell(store: store, index: index, id: id, onPointerCurrentChange: {}, tileImageSizes: sizes)
            } else {
                BrowserRow(store: store, index: index, id: id) { store.setIndex(index) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.accessibilityEnabled, true)
    }

    /// `scale` pins the backing scale (text measures in whole points at 1x
    /// and half points at 2x); nil follows the test Mac's screen.
    static func mount(_ host: NSView, size: CGSize, scale: CGFloat? = nil) -> NSWindow {
        _ = NSApplication.shared
        let frame = CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size)
        let window = scale.map { FixedScaleTestWindow(contentRect: frame, scale: $0) }
            ?? NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(NSApp.isActive)
        return window
    }

    static func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
    }

    static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    static func elements(_ root: NSView) -> [NSObject] {
        var result: [NSObject] = [], visited = Set<ObjectIdentifier>()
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

    static func label(_ object: NSObject) -> String? {
        let selector = NSSelectorFromString("accessibilityLabel")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    static func clickControl(_ label: String, in host: NSView, window: NSWindow) throws {
        let button = try XCTUnwrap(elements(host).first { Self.label($0) == label }, "Missing mounted control: \(label)")
        let frame = window.convertFromScreen(try XCTUnwrap(button.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
        XCTAssertTrue(host.convert(host.bounds, to: nil).contains(frame))
        try click(CGPoint(x: frame.midX, y: frame.midY), window: window)
    }

    /// For `NSApp.sendEvent`. No public call gives an event a place in a window
    /// off every screen: AppKit takes it from the window server's own field.
    static func wheelEvent(in window: NSWindow, at point: CGPoint, y: Int, phase: CGScrollPhase? = nil) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: 0, wheel3: 0)!
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.flags = []
        if let phase { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
        for field in [CGEventField(rawValue: 51)!, .mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            event.setIntegerValueField(field, value: Int64(window.windowNumber))
        }
        typealias SetLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")!
        unsafeBitCast(symbol, to: SetLocation.self)(event, CGPoint(x: point.x, y: window.frame.height - point.y))
        return NSEvent(cgEvent: event)!
    }

    static func click(_ point: CGPoint, window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: modifiers, timestamp: time, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
            modifierFlags: modifiers, timestamp: time + 0.01, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) { window.sendEvent(queued) }
    }

    static func assertCurrentVisible(_ store: SessionStore, in scroll: NSScrollView,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(store.currentItem)
        guard let tile = elements(scroll).first(where: { label($0) == item.displayName }) else {
            XCTFail("Current tile must be mounted in the native viewport: \(item.displayName)", file: file, line: line)
            return
        }
        let frame = scroll.window!.convertFromScreen(try XCTUnwrap(tile.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
        let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        XCTAssertTrue(frame.intersects(viewport), "Actual current tile \(frame) must intersect native viewport \(viewport)", file: file, line: line)
    }

    func capture(_ host: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["LOUPPE_SELECTION_CAPTURE_OUTPUT"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + ".png"))
    }
}

/// An offscreen test window with a fixed backing scale, so layout measured
/// in pixels doesn't depend on the test Mac's screen (CI has a 1x display).
final class FixedScaleTestWindow: NSWindow {
    private let scale: CGFloat

    init(contentRect: CGRect, scale: CGFloat) {
        self.scale = scale
        super.init(contentRect: contentRect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    }

    override var backingScaleFactor: CGFloat { scale }
}

/// One small view for each value that views follow without a general
/// publication of the store. What it shows must equal a reading made now.
@MainActor
final class FollowedValues {
    private static let readings: [(name: String, read: (SessionStore) -> String)] = {
        var all: [(String, (SessionStore) -> String)] = [
            ("current photo", { "\($0.currentIndex) \($0.currentItem?.id ?? "none")" }),
            ("selection", { "\($0.selectedIndices.sorted())" }),
            ("photos acted on", { "\($0.effectiveSelection.sorted())" }),
            ("current decision", { "\($0.effectiveDecisionState)" }),
            ("current stars", { "\($0.effectiveStarRatingState)" }),
            ("current color", { "\($0.effectiveColorLabelState)" }),
            ("a tile", { store in
                let tile = MediaTileState(store: store, index: 0, id: store.items[0].id)!
                return "\(tile.marks) \(tile.isCurrent) \(tile.isSelected)"
            }),
            ("tally", { "\($0.yesCount) \($0.noCount) \($0.undecidedCount) \($0.mixedCount) \($0.ratedCount)" }),
            ("folder tally", { "\($0.archiveYesCount) \($0.archiveNoCount) \($0.archiveMixedCount)" }),
            ("star counts", { store in "\(StarRating.allCases.map { store.starCount($0) }) \(store.unratedStarCount)" }),
            ("color counts", { store in "\(PhotoColorLabel.allCases.map { store.colorCount($0) }) \(store.noColorCount)" }),
            ("Undo", { "\($0.canUndo)" }),
            ("toolbar", { "\($0.drawWindowFrame())" }),
            ("the filter", { "\($0.isFilterActive) \($0.filterCanReset) \($0.filter.searchText)" }),
            ("its result", { "\($0.visibleIndices) \($0.gridGroups.map(\.entries.count)) \($0.visibleGroups.count)" }),
            ("the strip", { "\($0.browserEntries.map(\.id)) \($0.currentVisiblePosition ?? -1)" }),
            ("Clear Stars and Labels", { "\($0.canClearArchiveStarsAndLabels)" }),
        ]
        for mode in [CleanUpMode.selection, .trashNo, .keepOnlyYes] {
            all.append(("Clean Up \(mode)", { "\($0.hasCleanUpTargets(for: mode))" }))
            all.append(("Clean Up count \(mode)", { "\($0.cleanUpCounts(for: mode))" }))
        }
        return all
    }()

    private struct Reader: View {
        @ObservedObject var store: SessionStore
        let read: (SessionStore) -> String
        let shown: (String) -> Void

        var body: some View {
            let _ = shown(read(store))
            Color.clear
        }
    }

    private let store: SessionStore
    private let menus: SessionMenus
    private let window: NSWindow
    private var shown: [String: String] = [:]

    init(_ store: SessionStore) {
        self.store = store
        menus = SessionMenus(store: store)
        window = SelectionInteractionFixture.mount(NSView(), size: CGSize(width: 40, height: 40))
        window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
            ForEach(Self.readings, id: \.name) { reading in
                Reader(store: store, read: reading.read) { [weak self] in self?.shown[reading.name] = $0 }
            }
        })
    }

    func close() { window.contentView = nil; window.close() }

    func assertCurrent(after change: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await SelectionInteractionFixture.settle(try XCTUnwrap(window.contentView))
        for reading in Self.readings {
            XCTAssertEqual(shown[reading.name], reading.read(store), "\(reading.name) after \(change)", file: file, line: line)
        }
        XCTAssertEqual(menus.state, SessionMenuState(store), "The menus after \(change)", file: file, line: line)
    }
}
