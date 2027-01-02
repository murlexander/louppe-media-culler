#if LOUPPE_TEST_SEAMS
import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Louppe

/// A tile keeps its content while its `MediaTileState` stays equal. So whatever
/// changes, a kept tile must act on the photo it shows.
@MainActor
final class MediaTileStateTests: XCTestCase {
    private var fixture: SelectionInteractionFixture!
    private var store: SessionStore!
    private var windows: [NSWindow] = []

    /// Photo, photo, playable audio, photo. The first two have a high ISO, and
    /// every measured photo has clipped highlights.
    override func setUp() async throws {
        fixture = try SelectionInteractionFixture()
        CameraQualityWarningPreferences(isEnabled: false).save(to: fixture.defaults)
        store = makeStore()
        store.items = try fixture.readyStore(count: 4).items
        let sound = fixture.root.appendingPathComponent("SOUND.wav")
        try writeSilence(to: sound)
        store.items[0] = item(0, iso: 25_600)
        store.items[1] = item(1, iso: 25_600)
        store.items[2] = PhotoItem(id: "SOUND.wav", primaryURL: sound, pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil,
                                   mediaKind: .audio, duration: 20, audioCodec: "Linear PCM", audioIsPlayable: true, fileSize: 1)
        prepare(store)
        store.setIndex(3)
        try await loadThumbnails()
    }

    override func tearDown() async throws {
        for window in windows { window.contentView = nil; window.close() }
        store.videoPlayback.stop()
        store.beginTerminationPreparation()
        fixture.remove()
    }

    /// The photo is the same; only its place in the list changes.
    func testAKeptTileActsAtTheNewIndexOfItsPhoto() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let kept = mountTile(1, mode), photo = store.items[1]
            try await settle()
            try store.items.insert(newPhoto("FIRST-\(mode).JPG"), at: 0)
            prepare(store)
            // The old place holds another photo now.
            XCTAssertNotEqual(store.items[1].id, photo.id)
            let index = try XCTUnwrap(store.items.firstIndex { $0.id == photo.id })
            show(index, mode, in: kept)
            try await settle()
            XCTAssertEqual(try dragged(from: kept), [photo.primaryURL.lastPathComponent], "\(mode): a drag")
            try perform(L10n.text("Add to Selection"), on: photo, in: kept)
            XCTAssertTrue(store.selectedIndices.contains(index), "\(mode)")
            store.setSelection([])
            try perform("Mark Yes", on: photo, in: kept)
            XCTAssertEqual(store.items.filter { $0.rating == .yes }.map(\.id), [photo.id], "\(mode)")
            store.clearAllRatings()
            store.setIndex(3)
        }
    }

    /// Two sessions can hold equal items, as a folder opened again does.
    func testAKeptTileActsOnItsNewStore() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let kept = mountTile(1, mode)
            try await settle()
            let old = store!, new = makeStore()
            defer { new.beginTerminationPreparation(); store = old }
            new.items = old.items
            prepare(new)
            new.setIndex(3)
            store = new
            show(1, mode, in: kept)
            try await settle()
            try perform(L10n.text("Add to Selection"), on: new.items[1], in: kept)
            XCTAssertTrue(new.selectedIndices.contains(1), "\(mode)")
            XCTAssertEqual(old.selectedIndices, [], "\(mode)")
        }
    }

    /// A click can arrive after the list changed and before the tile follows.
    func testAClickBeforeTheTileFollowsTheListDoesNothing() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let kept = mountTile(0, mode)
            try await settle()
            let surfaces = SelectionInteractionFixture.descendants(kept).compactMap { $0 as? TileClickView }
            XCTAssertEqual(surfaces.count, 1)
            store.setIndex(3)
            store.items.swapAt(0, 1)
            for surface in surfaces {
                surface.onSingleClick([])
                surface.onSingleClick(.command)
                surface.onDoubleClick?()
            }
            XCTAssertEqual(store.currentIndex, 3, "\(mode)")
            XCTAssertEqual(store.selectedIndices, [], "\(mode)")
            store.items.swapAt(0, 1)
            surfaces[0].onSingleClick([])
            XCTAssertEqual(store.currentIndex, 0, "\(mode): a click on the photo shown")
            store.setIndex(3)
        }
    }

    /// A rolled-back rename changes a photo's scanned identity and nothing it shows.
    func testAKeptTileFollowsARefreshedIdentity() async throws {
        let photo = store.items[0]
        func rollBackARename() throws {
            let moved = photo.primaryURL.appendingPathExtension("moved"), before = photo.contentRevision
            try FileManager.default.moveItem(at: photo.primaryURL, to: moved)
            try FileManager.default.moveItem(at: moved, to: photo.primaryURL)
            try photo.primaryFile.refreshScannedIdentityFromDisk()
            XCTAssertNotEqual(photo.contentRevision, before)
        }
        for mode in [ViewMode.gallery, .grid] {
            store.setIndex(0)
            let kept = mountTile(0, mode)
            try await settle()
            try rollBackARename()
            store.objectWillChange.send()
            try await settle()
            let surface = try XCTUnwrap(SelectionInteractionFixture.descendants(kept).compactMap { $0 as? TileClickView }.first)
            let point = surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: try XCTUnwrap(kept.window).windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            var view = kept.window?.contentView?.superview?.hitTest(point), menu: NSMenu?
            while let hit = view, menu == nil { menu = hit.menu(for: event); view = hit.superview }
            menu?.delegate?.menuNeedsUpdate?(try XCTUnwrap(menu))
            let entry = try XCTUnwrap(menu?.items.first { $0.title == L10n.label("Mark Yes") })
            XCTAssertTrue(entry.isEnabled, "\(mode)")
            NSApp.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry)
            XCTAssertEqual(photo.rating, .yes, "\(mode): the menu acts")

            store.setIndex(3)
            try rollBackARename()
            surface.onSingleClick([])
            XCTAssertEqual(store.currentIndex, 0, "\(mode): a click acts before the tile follows")
            store.clearAllRatings()
        }
    }

    // MARK: Support

    private func makeStore() -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: fixture.root.appendingPathComponent("backups")),
                     saveTrailingDelay: 60, saveMaximumDelay: 60, reviewDefaults: fixture.defaults, qualityCueMeasurement: { item in
            QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100, shadowCount: 0, highlightCount: 50,
                                                                      width: 10, height: 10), source: .renderedPreview)
        }, qualityCueResources: { .init(lowPower: false, thermal: .nominal) }, qualityCueRest: { _ in })
    }

    private func prepare(_ store: SessionStore) {
        store.phase = .ready
        store.isGroupingEnabled = false
        if store.sort.key != .name { store.sort = PhotoSort(key: .name, ascending: true) }
        store.rebuildDerivedDataForTesting()
    }

    private func item(_ index: Int, id: String? = nil, iso: Double? = nil, size: Int64 = 1) -> PhotoItem {
        let name = String(format: "PHOTO_%03d.JPG", index)
        return PhotoItem(id: id ?? name, primaryURL: fixture.root.appendingPathComponent(name), pairedURL: nil, captureDate: nil,
                         cameraModel: nil, lensModel: nil, iso: iso, fileSize: size)
    }

    private func newPhoto(_ name: String) throws -> PhotoItem {
        let url = fixture.root.appendingPathComponent(name)
        try writeImage(hue: 0.8, to: url)
        return PhotoItem(id: name, primaryURL: url, pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
    }

    /// Cached pixels are in a tile's first frame, so no tile waits on a decode.
    private func loadThumbnails() async throws {
        for item in store.items where item.hasVisualPreview { _ = await ImagePipeline.shared.thumbnail(for: item) }
    }

    /// The files a drag from the middle of the tile would take.
    private func dragged(from host: NSView) throws -> [String] {
        let surface = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? TileClickView }.first { $0.dragPlan != nil })
        // Left of Grid's center, clear of the decision, on the photo's lower half.
        let point = CGPoint(x: surface.bounds.width * 0.3, y: surface.bounds.height * 0.6)
        return surface.dragPlan?(point, surface.bounds)?()?.targets.files.map(\.url.lastPathComponent) ?? []
    }

    private func writeImage(hue: CGFloat, size: CGSize = CGSize(width: 480, height: 320), to url: URL) throws {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedHue: hue, saturation: 0.8, brightness: 0.6, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])).write(to: url)
    }

    private func writeSilence(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160_000))
        buffer.frameLength = 160_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private func tile(_ index: Int, _ mode: ViewMode) -> AnyView {
        AnyView(SelectionInteractionFixture.tile(index, of: store, mode, sizes: sizes))
    }

    private var sizes = GridTileImageSizes()

    private func mountTile(_ index: Int, _ mode: ViewMode) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: tile(index, mode))
        host.sizingOptions = []
        windows.append(SelectionInteractionFixture.mount(host, size: CGSize(width: 200, height: 260)))
        show(index, mode, in: host)
        return host
    }

    private func show(_ index: Int, _ mode: ViewMode, in host: NSHostingView<AnyView>) {
        host.rootView = tile(index, mode)
    }

    private func settle() async throws {
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
        try await Task.sleep(for: .milliseconds(60))
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
    }

    private func perform(_ action: String, on photo: PhotoItem, in host: NSView) throws {
        let element = try XCTUnwrap(SelectionInteractionFixture.elements(host).first { SelectionInteractionFixture.label($0) == photo.displayName })
        let actions = Self.actions(of: element)
        let found = try XCTUnwrap(actions.first { $0.name == L10n.label(action) }, "\(action) in \(actions.map(\.name))")
        _ = found.handler?()
    }

    private static func actions(of element: NSObject) -> [NSAccessibilityCustomAction] {
        guard element.responds(to: NSSelectorFromString("accessibilityCustomActions")) else { return [] }
        return (element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? []
    }
}
#endif
