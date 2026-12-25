#if LOUPPE_TEST_SEAMS
import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import Louppe

/// A tile keeps its content while its `MediaTileState` stays equal. So whatever
/// changes, a kept tile must look, read and act like one built just now.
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

    // MARK: How much is rebuilt

    func testAPublicationRebuildsOnlyTheTilesItChanges() async throws {
        store.items = try fixture.readyStore(count: 30).items
        prepare(store)
        for mode in [ViewMode.gallery, .grid] {
            store.viewMode = mode
            store.clearAllRatings()
            store.setStarRating(nil, at: 2)
            store.setIndex(1)
            store.setSelection([])
            let mounted = try await mountCollection(mode)
            defer { mounted.close() }
            var bodies: [String] = [], tiles: [String] = []
            BrowserRow.didEvaluateBody = { bodies.append($0) }
            GridCell.didEvaluateBody = { bodies.append($0) }
            BrowserTile.didEvaluateBody = { tiles.append($0) }
            GridTile.didEvaluateBody = { tiles.append($0) }
            defer {
                BrowserRow.didEvaluateBody = nil; GridCell.didEvaluateBody = nil
                BrowserTile.didEvaluateBody = nil; GridTile.didEvaluateBody = nil
            }
            func check(_ name: String, rebuilds indices: [Int], _ change: () -> Void) async throws {
                bodies = []; tiles = []
                change()
                try await mounted.settle()
                XCTAssertGreaterThan(bodies.count, 5, "\(mode) \(name): every tile reads the store")
                XCTAssertEqual(tiles.sorted(), indices.map { store.items[$0].id }, "\(mode) \(name)")
            }
            try await check("a step", rebuilds: [1, 2]) { store.setIndex(2) }
            try await check("a mark", rebuilds: [2]) { store.rate(.yes, at: 2) }
            try await check("a star", rebuilds: [2]) { store.setStarRating(.three, at: 2) }
            try await check("a selection", rebuilds: [2, 3]) { store.setSelection([2, 3]) }
            try await check("nothing a tile shows", rebuilds: []) { store.objectWillChange.send() }
        }
    }

    // MARK: One input at a time

    private struct Change {
        let name: String
        /// The photo of the tile.
        let index: Int
        var modes: [ViewMode] = [.gallery, .grid]
        /// Makes the change visible: a badge to move, a mark to clear.
        var before: @MainActor (MediaTileStateTests) async throws -> Void = { _ in }
        let apply: @MainActor (MediaTileStateTests) async throws -> Void
    }

    private static let changes: [Change] = [
        Change(name: "content revision", index: 0) { test in
            // The same path and name hold another picture.
            try test.writeImage(hue: 0.6, to: test.store.items[0].primaryURL)
            try await test.replace(0, with: test.item(0, iso: 25_600, size: 2))
        },
        Change(name: "current photo", index: 0) { $0.store.setIndex(0) },
        Change(name: "selection", index: 0) { $0.store.setSelection([0, 1]) },
        Change(name: "decision", index: 0) { $0.store.rate(.yes, at: 0) },
        Change(name: "stars", index: 0) { $0.store.setStarRating(.four, at: 0) },
        Change(name: "color label", index: 0) { $0.store.setColorLabel(.green, at: 0) },
        Change(name: "cleared decisions", index: 1, before: { $0.store.rate(.no, at: 1) }) { $0.store.clearAllRatings() },
        Change(name: "locked decisions", index: 0) { $0.setLocked(true) },
        Change(name: "cue rules", index: 0) { test in
            var rules = CameraQualityWarningPreferences(isEnabled: false)
            rules.isEnabled = true
            rules.isHighlightClippingEnabled = false
            rules.isShadowClippingEnabled = false
            test.store.updateQualityCuePreferences(rules)
        },
        Change(name: "room for cues", index: 3, before: { test in
            // On a low photo the badges make way for the cues.
            try test.writeImage(hue: 0.1, size: CGSize(width: 480, height: 140), to: test.store.items[3].primaryURL)
            try await test.replace(3, with: test.item(3, size: 2))
            test.store.setColorLabel(.red, at: 3)
            test.store.setStarRating(.five, at: 3)
        }) { test in
            var rules = test.store.qualityCuePreferences
            rules.isEnabled = true
            rules.isHighlightClippingEnabled = false
            rules.isShadowClippingEnabled = false
            test.store.updateQualityCuePreferences(rules)
        },
        Change(name: "cue results", index: 3) { test in
            var rules = test.store.qualityCuePreferences
            rules.isEnabled = true
            test.store.updateQualityCuePreferences(rules)
            try await test.waitUntil { test.store.qualityCueEvidence.count == 3 }
        },
        Change(name: "playing", index: 2, modes: [.grid]) { test in
            test.store.videoPlayback.toggle(test.store.items[2])
            try await test.waitUntil { test.store.videoPlayback.isPlaying && test.store.videoPlayback.currentTimeSeconds > 0.1 }
        },
        Change(name: "stopped playing", index: 2, modes: [.grid], before: { test in
            test.store.videoPlayback.toggle(test.store.items[2])
            try await test.waitUntil { test.store.videoPlayback.isPlaying && test.store.videoPlayback.currentTimeSeconds > 0.1 }
        }) { test in
            test.store.videoPlayback.toggle(test.store.items[2])
            try await test.waitUntil { !test.store.videoPlayback.isPlaying }
        },
        Change(name: "playable video", index: 0, before: { try await $0.replace(0, with: $0.video(isPlayable: false)) }) {
            try await $0.replace(0, with: $0.video(isPlayable: true))
        },
        Change(name: "paired file", index: 0) { test in
            let old = test.store.items[0]
            try await test.replace(0, with: PhotoItem(primaryFile: old.primaryFile, pairedFile: test.store.items[1].primaryFile))
        },
        Change(name: "decision of the paired file", index: 0, before: { test in
            let old = test.store.items[0]
            try await test.replace(0, with: PhotoItem(primaryFile: old.primaryFile, pairedFile: test.item(3, id: "PARTNER.JPG").primaryFile))
        }) { test in
            test.store.objectWillChange.send()
            test.store.items[0].pairedFile?.setRating(.no, ratedAt: nil)
        },
        Change(name: "playable", index: 2) { test in
            let old = test.store.items[2]
            try await test.replace(2, with: test.sound(old, duration: old.duration, isPlayable: false))
        },
        Change(name: "duration", index: 2) { test in
            try await test.replace(2, with: test.sound(test.store.items[2], duration: 4_000, isPlayable: true))
        },
        Change(name: "tile size", index: 0, modes: [.grid]) { $0.size.width = 260; $0.size.height = 300 },
        Change(name: "layout direction", index: 0, before: { $0.store.setStarRating(.four, at: 0); $0.store.setColorLabel(.green, at: 0) }) {
            $0.look.layoutDirection = .rightToLeft
        },
        Change(name: "appearance", index: 2) { $0.look.isDark.toggle() },
        Change(name: "enabled", index: 0, modes: [.grid]) { $0.look.isEnabled = false },
        Change(name: "color names", index: 0, before: { $0.store.setColorLabel(.green, at: 0) }) { $0.look.namesColors = true },
        Change(name: "active window", index: 0, before: { $0.store.setIndex(0) }) { $0.look.isActive = true },
        Change(name: "accent", index: 0, before: { $0.store.setIndex(0); $0.look.isActive = true }) { _ in
            LouppeAccentStore.shared.show(AccentPalette(choice: AccentRGB(0x1F8A8A)))
        },
    ]

    func testAKeptTileFollowsEveryInput() async throws {
        let accent = LouppeAccentStore.shared.palette
        defer { LouppeAccentStore.shared.show(accent) }
        for change in Self.changes {
            for mode in change.modes {
                try await tearDown()
                windows = []; size = Self.tileSize; look = Look()
                LouppeAccentStore.shared.show(accent)
                try await setUp()
                try await change.before(self)
                let kept = mountTile(change.index, mode)
                try await settle()
                let before = try snapshot(kept)
                try await change.apply(self)
                show(change.index, mode, in: kept)
                try await settle()
                let after = try snapshot(kept)
                XCTAssertTrue(before != after, "\(mode) \(change.name): the change must show")
                let fresh = mountTile(change.index, mode)
                try await settle()
                expect(after, equals: try snapshot(fresh), "\(mode) \(change.name)")
            }
        }
    }

    /// The current photo's playback starts, pauses and ends without the store.
    func testGridsPlayButtonFollowsPlaybackWithoutAStorePublication() async throws {
        store.setIndex(2)
        let item = store.items[2], playback = store.videoPlayback
        let kept = mountTile(2, .grid)
        try await settle()
        let turns = store.publicationTurnsForTesting
        var reads = 0
        GridCell.didEvaluateBody = { _ in reads += 1 }
        defer { GridCell.didEvaluateBody = nil }
        func check(_ name: String, isPlaying: Bool) async throws {
            // The player can report waiting once more until its time moves.
            let from = playback.currentTimeSeconds
            try await waitUntil { playback.isPlaying == isPlaying && (!isPlaying || playback.currentTimeSeconds != from) }
            try await settle()
            let labels = SelectionInteractionFixture.elements(kept).compactMap(SelectionInteractionFixture.label)
            let kind = L10n.label(item.mediaKind.singularLabel)
            XCTAssertEqual(labels.contains(L10n.text("Pause \(kind)")), isPlaying, name)
            XCTAssertEqual(labels.contains(L10n.text("Play \(kind)")), !isPlaying, name)
        }
        playback.toggle(item)
        try await check("started", isPlaying: true)
        try await waitUntil { playback.currentTimeSeconds > 0.1 }
        reads = 0
        try await waitUntil { playback.currentTimeSeconds > 0.5 }
        XCTAssertEqual(reads, 0, "Time updates reach no tile")
        playback.toggle(item)
        try await check("paused", isPlaying: false)
        playback.toggle(item)
        try await check("started again", isPlaying: true)
        playback.seek(item, by: 19.2)
        try await check("ended by itself", isPlaying: false)
        playback.toggle(item)
        try await check("played again", isPlaying: true)
        playback.stop()
        try await check("stopped", isPlaying: false)
        XCTAssertEqual(store.publicationTurnsForTesting, turns)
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

    func testAKeptGridTileReadsItsNewImageSizes() async throws {
        let kept = mountTile(0, .grid)
        try await settle()
        XCTAssertEqual(try dragged(from: kept), ["PHOTO_000.JPG"])
        sizes = GridTileImageSizes()
        // So narrow that the point is beside the photo.
        sizes.report(CGSize(width: 10, height: 320), for: store.items[0].contentRevision, from: ObjectIdentifier(self))
        show(0, .grid, in: kept)
        try await settle()
        XCTAssertEqual(try dragged(from: kept), [])
    }

    /// The list trades the playing file for a changed one and back. Playback
    /// says nothing of it, and nothing rebinds the tile.
    func testGridsPlayButtonFollowsAStorePublicationAlone() async throws {
        let playing = store.items[2], changed = sound(playing, duration: playing.duration, isPlayable: true, size: 2)
        store.setIndex(3)
        store.items[2] = changed
        store.videoPlayback.toggle(playing)
        try await waitUntil { self.store.videoPlayback.currentTimeSeconds > 0.1 }
        let kept = mountTile(2, .grid)
        try await settle()
        let kind = L10n.label(playing.mediaKind.singularLabel), titles = [L10n.text("Play \(kind)"), L10n.text("Pause \(kind)")]
        func shown() -> [String] { SelectionInteractionFixture.elements(kept).compactMap(SelectionInteractionFixture.label).filter(titles.contains) }
        XCTAssertEqual(shown(), [titles[0]])
        store.items[2] = playing
        try await settle()
        XCTAssertEqual(shown(), [titles[1]])
        store.items[2] = changed
        try await settle()
        XCTAssertEqual(shown(), [titles[0]])
        XCTAssertTrue(store.videoPlayback.isPlaying)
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
            let surfaces = SelectionInteractionFixture.descendants(kept).compactMap { $0 as? GridImmediateClickSurface.ClickView }
            XCTAssertEqual(surfaces.count, mode == .grid ? 2 : 1)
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
            let surface = try XCTUnwrap(SelectionInteractionFixture.descendants(kept).compactMap { $0 as? GridImmediateClickSurface.ClickView }.first)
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

    // MARK: Many changes in any order

    /// The kept collection and one opened just now, after each of many changes.
    func testKeptTilesMatchFreshOnesAfterRandomChanges() async throws {
        let environment = ProcessInfo.processInfo.environment
        let seed = environment["LOUPPE_TILE_SEED"].flatMap(UInt64.init) ?? 7
        let steps = environment["LOUPPE_TILE_STEPS"].flatMap(Int.init) ?? 24
        for mode in [ViewMode.gallery, .grid] {
            try await randomWalk(mode, seed: seed, steps: steps)
        }
    }

    private func randomWalk(_ mode: ViewMode, seed: UInt64, steps: Int) async throws {
        var random = SeededGenerator(state: seed)
        let source = try fixture.readyStore(count: 14).items
        store.items = source.enumerated().map { index, _ in item(index, iso: index % 3 == 0 ? 25_600 : 100) } + [store.items[2]]
        try await loadThumbnails()
        store.viewMode = mode
        setLocked(false)
        prepare(store)
        let kept = try await mountCollection(mode)
        var added = 0, history: [String] = [], tested = 0
        for step in 0..<steps {
            let count = store.items.count, index = Int.random(in: 0..<count, using: &random)
            let name: String
            switch Int.random(in: 0..<17, using: &random) {
            case 0, 1: name = "step to \(index)"; store.setIndex(index)
            case 2: name = "select \(index)"; store.toggleSelection(of: index)
            case 3: name = "deselect"; store.setSelection([])
            case 4, 5: name = "rate \(index)"; store.rate([.yes, .no, .undecided].randomElement(using: &random)!, at: index)
            case 6: name = "stars \(index)"; store.setStarRating([.one, .five, nil].randomElement(using: &random)!, at: index)
            case 7: name = "color \(index)"; store.setColorLabel([.red, .blue, nil].randomElement(using: &random)!, at: index)
            case 8: name = "undo"; store.undo()
            case 9: name = "clear all"; store.clearAllRatings()
            case 10: name = "filter"; store.filter.excludedDecisionStates = store.filter.excludedDecisionStates.isEmpty ? [.no] : []
            case 11: name = "sort"; store.sort = PhotoSort(key: .name, ascending: !store.sort.ascending)
            case 12:
                name = "cue rules"
                var rules = store.qualityCuePreferences
                rules.isEnabled.toggle()
                store.updateQualityCuePreferences(rules)
            case 13:
                name = "pair \(index)"
                let old = store.items[index]
                try await replace(index, with: PhotoItem(primaryFile: old.primaryFile, pairedFile: old.pairedFile == nil && old.mediaKind == .photo
                    ? item(index % 14, id: "PARTNER-\(step).JPG").primaryFile : nil))
            case 14:
                name = "insert at \(index)"
                added += 1
                try store.items.insert(newPhoto("PHOTO_\(String(format: "%03d", index))-\(added).JPG"), at: index)
                try await loadThumbnails()
                prepare(store)
            case 15: name = "remove \(index)"; if count > 10 { store.items.remove(at: index); prepare(store) }
            default: name = "lock"; setLocked(store.canRate)
            }
            history.append(name)
            try await kept.settle()
            let fresh = try await mountCollection(mode)
            fresh.scroll(to: kept.offset)
            try await fresh.settle()
            let shown = try kept.snapshot(), expected = try fresh.snapshot()
            let trail = "\(mode) seed \(seed) step \(step): \(history.suffix(4))"
            XCTAssertEqual(shown.texts.isEmpty, store.visibleIndices.isEmpty, trail)
            guard expect(shown, equals: expected, trail) else { return }
            fresh.close()
            // Every tile acts on the photo it names.
            if let position = store.visibleIndices.randomElement(using: &random), !store.isFileOperationRunning {
                let photo = store.items[position]
                if let show = kept.action(mode == .grid ? L10n.text("Make Current") : L10n.text("Show in Gallery"), of: photo) {
                    show()
                    XCTAssertEqual(store.currentItem?.id, photo.id, trail)
                    tested += 1
                }
            }
            // The snapshot reads every tile; only refilled ones are under test.
            kept.forgetReads()
        }
        XCTAssertGreaterThan(tested, 3)
        kept.close()
    }

    // MARK: Support

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    private struct Look {
        var layoutDirection = LayoutDirection.leftToRight
        var isDark = false, isEnabled = true, isActive = false, namesColors = false
    }

    private static let tileSize = CGSize(width: 170, height: 200)
    private var size = MediaTileStateTests.tileSize
    private var look = Look()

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

    private func sound(_ old: PhotoItem, duration: TimeInterval?, isPlayable: Bool, size: Int64 = 1) -> PhotoItem {
        PhotoItem(id: old.id, primaryURL: old.primaryURL, pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil,
                  mediaKind: .audio, duration: duration, audioIsPlayable: isPlayable, fileSize: size)
    }

    /// Cached pixels are in a tile's first frame, so no tile waits on a decode.
    private func loadThumbnails() async throws {
        for item in store.items where item.hasVisualPreview { _ = await ImagePipeline.shared.thumbnail(for: item) }
    }

    private func video(isPlayable: Bool) -> PhotoItem {
        PhotoItem(id: "PHOTO_000.JPG", primaryURL: fixture.root.appendingPathComponent("CLIP.MOV"), pairedURL: nil, captureDate: nil,
                  cameraModel: nil, lensModel: nil, mediaKind: .video, duration: 3, videoIsPlayable: isPlayable, fileSize: 1)
    }

    /// The files a drag from the middle of the tile would take.
    private func dragged(from host: NSView) throws -> [String] {
        let surface = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? GridImmediateClickSurface.ClickView }.first { $0.dragPlan != nil })
        // Left of Grid's center, clear of the decision, on the photo's lower half.
        let point = CGPoint(x: surface.bounds.width * 0.3, y: surface.bounds.height * 0.6)
        return surface.dragPlan?(point, surface.bounds)?()?.targets.files.map(\.url.lastPathComponent) ?? []
    }

    private func replace(_ index: Int, with item: PhotoItem) async throws {
        if item.hasVisualPreview { _ = await ImagePipeline.shared.thumbnail(for: item) }
        store.items[index] = item
        store.rebuildDerivedDataForTesting()
    }

    /// `canRate` as a running Clean Up leaves it.
    private func setLocked(_ isLocked: Bool) {
        store.presentCleanUpProgressForTesting(isLocked ? CleanUpProgress(action: .movingToTrash, done: 0, total: 1) : nil)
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
        let id = store.items[index].id, store = self.store!
        return AnyView(Group {
            if mode == .grid {
                GridCell(store: store, index: index, id: id, onPointerCurrentChange: {}, tileImageSizes: sizes)
            } else {
                BrowserRow(store: store, index: index, id: id) { store.setIndex(index) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.accessibilityEnabled, true)
        .environment(\.layoutDirection, look.layoutDirection)
        .environment(\.appearsActive, look.isActive)
        .environment(\._accessibilityDifferentiateWithoutColor, look.namesColors)
        .disabled(!look.isEnabled))
    }

    private var sizes = GridTileImageSizes()

    private func mountTile(_ index: Int, _ mode: ViewMode) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: tile(index, mode))
        host.sizingOptions = []
        windows.append(SelectionInteractionFixture.mount(host, size: size))
        show(index, mode, in: host)
        return host
    }

    private func show(_ index: Int, _ mode: ViewMode, in host: NSHostingView<AnyView>) {
        host.window?.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        host.window?.setContentSize(size)
        host.rootView = tile(index, mode)
    }

    private func settle() async throws {
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
        try await Task.sleep(for: .milliseconds(60))
        for window in windows { window.contentView?.layoutSubtreeIfNeeded() }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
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

    /// What a tile shows and what VoiceOver finds in it.
    private struct Snapshot: Equatable {
        var texts: [String]
        var pixels: NSBitmapImageRep

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.texts == rhs.texts && lhs.pixels.tiffRepresentation == rhs.pixels.tiffRepresentation }
    }

    private func snapshot(_ host: NSView) throws -> Snapshot { try Self.snapshot(of: host, in: host.bounds) }

    private static func snapshot(of view: NSView, in area: CGRect) throws -> Snapshot {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: area))
        view.cacheDisplay(in: area, to: bitmap)
        let origin = try XCTUnwrap(view.window).convertPoint(toScreen: view.convert(area, to: nil).origin)
        let visible = try XCTUnwrap(view.window).convertToScreen(view.convert(area, to: nil))
        let texts = SelectionInteractionFixture.elements(view).compactMap { object -> String? in
            if let label = object as? HoverLabel.LabelView {
                return label.convert(label.bounds, to: view).intersects(area) ? "hover \(label.toolTip ?? "")" : nil
            }
            guard !(object is NSView) else { return nil }
            // SwiftUI's elements answer the methods without adopting the protocol.
            func read(_ name: String, _ getter: String? = nil) -> Any? {
                object.responds(to: NSSelectorFromString(getter ?? name)) ? object.value(forKey: name) : nil
            }
            func text(_ name: String) -> String { read(name).map { "\($0)" } ?? "-" }
            guard let frame = (read("accessibilityFrame") as? NSValue)?.rectValue, frame.intersects(visible) else { return nil }
            let place = frame.offsetBy(dx: -origin.x, dy: -origin.y)
            return ["\(Int(place.minX.rounded())),\(Int(place.minY.rounded())) \(Int(place.width.rounded()))x\(Int(place.height.rounded()))",
                    text("accessibilityRole"), text("accessibilityLabel"), text("accessibilityValue"), text("accessibilityHelp"),
                    "enabled \(read("accessibilityEnabled", "isAccessibilityEnabled") ?? "-")",
                    "selected \(read("accessibilitySelected", "isAccessibilitySelected") ?? "-")",
                    actions(of: object).map(\.name).joined(separator: "/")].joined(separator: " | ")
        }
        return Snapshot(texts: texts.sorted(), pixels: bitmap)
    }

    @discardableResult
    private func expect(_ kept: Snapshot, equals fresh: Snapshot, _ name: String, line: UInt = #line) -> Bool {
        if kept == fresh { return true }
        let difference = kept.texts.difference(from: fresh.texts)
        let lost = difference.removals.map { "\($0)" }, stale = difference.insertions.map { "\($0)" }
        XCTFail("\(name): the kept tile reads \(stale), a fresh one \(lost); pixels \(kept.texts == fresh.texts ? "differ" : "?")", line: line)
        if let folder = ProcessInfo.processInfo.environment["LOUPPE_TILE_OUT"] {
            for (part, shot) in [("kept", kept), ("fresh", fresh)] {
                try? shot.pixels.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: folder).appendingPathComponent("\(name.prefix(40).replacingOccurrences(of: "/", with: "-"))-\(part).png"))
            }
        }
        return false
    }

    @MainActor
    private struct Collection {
        let window: NSWindow
        let document: ReviewCollectionDocument
        private var clip: NSClipView { document.enclosingScrollView!.contentView }
        private var hosts: [ReviewTileHost] { SelectionInteractionFixture.descendants(document).compactMap { $0 as? ReviewTileHost } }

        var offset: CGPoint { clip.bounds.origin }

        func settle() async throws {
            for _ in 0..<100 {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(40))
                window.contentView?.layoutSubtreeIfNeeded()
                if document.pendingTileCount == 0 { return }
            }
        }

        func scroll(to offset: CGPoint) {
            clip.setBoundsOrigin(offset)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        func snapshot() throws -> Snapshot { try MediaTileStateTests.snapshot(of: document, in: clip.bounds) }

        func action(_ name: String, of photo: PhotoItem) -> (() -> Void)? {
            let element = SelectionInteractionFixture.elements(document).first { SelectionInteractionFixture.label($0) == photo.displayName && !($0 is NSView) }
            return element.flatMap { MediaTileStateTests.actions(of: $0).first { $0.name == name } }.map { action in { _ = action.handler?() } }
        }

        func forgetReads() { for host in hosts { host.menuUse.wasReadByAccessibility = false } }

        func close() { window.contentView = nil; window.close() }
    }

    private func mountCollection(_ mode: ViewMode) async throws -> Collection {
        let store = self.store!
        let host = NSHostingView(rootView: Group {
            if mode == .gallery { BrowserView(store: store) } else { GridView(store: store) }
        }.environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: mode == .gallery ? BrowserView.width : 700, height: 560))
        host.layoutSubtreeIfNeeded()
        let document = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? ReviewCollectionDocument }.first)
        let collection = Collection(window: window, document: document)
        try await collection.settle()
        collection.forgetReads()
        return collection
    }
}
#endif
