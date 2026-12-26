import AppKit
import MapKit
import SwiftUI
import XCTest
@testable import Louppe

/// What a pin or key may touch: only photos the photographer can see on the
/// map now, and one photo when one was opened.
@MainActor
final class MapReviewTargetTests: XCTestCase {
    typealias Place = (latitude: Double, longitude: Double)
    private var fixture: SelectionInteractionFixture!
    private var store: SessionStore!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        try await super.setUp()
        fixture = try SelectionInteractionFixture()
        store = fixture.store()
    }

    override func tearDown() async throws {
        store.mapReview.reset()
        store.beginTerminationPreparation()
        for window in windows { window.contentView = nil; window.close() }
        windows = []
        store = nil
        fixture.remove()
        try await super.tearDown()
    }

    private func show(_ places: [Place?]) {
        store.items = places.enumerated().map { MapMedia.item(String(format: "P%05d.JPG", $0.offset), at: $0.element) }
        store.phase = .ready
        store.sort = PhotoSort(key: .name, ascending: true)
        store.isGroupingEnabled = false
        store.rebuildDerivedDataForTesting()
    }

    private func mountCanvas(_ size: CGSize = CGSize(width: 900, height: 600)) async throws -> MapCanvas {
        store.mapReview.allowAppleMaps()
        store.viewMode = .map
        windows.append(MapTestWindow.mount(NSHostingView(rootView: MapReviewView(store: store)), size: size))
        try await until { self.store.mapReview.canvas?.pinsForTesting.isEmpty == false }
        let canvas = try XCTUnwrap(store.mapReview.canvas)
        try await until { canvas.pinsForTesting.allSatisfy(canvas.isInPlaceForTesting) }
        return canvas
    }

    private func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
        SessionView(store: store).handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!)
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    private func marked(_ rating: Rating) -> [Int] { store.items.indices.filter { store.items[$0].rating == rating } }
    private let yes = L10n.label(MediaTileAccessibility.RatingAction.allCases[0].rawValue)

    // MARK: - Opening one photo

    func testOpeningAGroupsPhotoLeavesOnlyThatPhotoInPlay() async throws {
        show(Array(repeating: (10, 20), count: 40) + [(11, 21)])
        store.setIndex(40)
        let canvas = try await mountCanvas()
        let spot = try XCTUnwrap(canvas.pinsForTesting.first(where: \.isCluster))
        let ways: [(String, () throws -> Void)] = [
            ("double-click", { canvas.clickForTesting(spot, count: 1); canvas.clickForTesting(spot, count: 2) }),
            ("Return", { canvas.clickForTesting(spot); XCTAssertTrue(self.press(36, "\r")) }),
            ("menu", { canvas.clickForTesting(spot)
                try self.choose(L10n.text("Show in Gallery"), in: XCTUnwrap(canvas.menuForTesting(spot))) }),
        ]
        for (name, open) in ways {
            store.viewMode = .map
            try open()
            XCTAssertEqual(store.viewMode, .gallery, name)
            XCTAssertEqual(store.currentIndex, 0, name)
            XCTAssertEqual(store.effectiveSelection, [0], name)
            store.cleanUpScope = .selected
            XCTAssertEqual(store.cleanUpScopeCount(for: .selected), 1, name)
            XCTAssertTrue(press(2, "d"), name)
            XCTAssertEqual(marked(.no), [0], "\(name): D in Gallery marks the photo on screen")
            store.undo()
        }
    }

    func testTrashAfterOpeningAGroupsPhotoTakesOneFile() async throws {
        let root = try MapMedia.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appendingPathComponent("Media"), trash = root.appendingPathComponent("Trash")
        for folder in [media, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for index in 0..<4 { try MapMedia.photo(media, "P\(index).JPG", at: (10, 20), second: index) }
        store.makeCleanUpFileManagerForTesting = { FolderTrashFileManager(trash: trash) }
        store.cleanUpJournalDirectoryForTesting = root.appendingPathComponent("Operations")
        store.openFolder(media)
        try await until { if case .ready = self.store.phase { self.store.items.count == 4 } else { false } }
        let canvas = try await mountCanvas()
        let spot = try XCTUnwrap(canvas.pinsForTesting.first)
        XCTAssertEqual(spot.itemIndices.count, 4)
        canvas.clickForTesting(spot, count: 1)
        canvas.clickForTesting(spot, count: 2)
        XCTAssertEqual(store.viewMode, .gallery)
        let open = try XCTUnwrap(store.currentItem).displayName
        XCTAssertTrue(press(51, "\u{7F}", .command))
        try await until { !self.store.isCleaningUp }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [open])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.path).filter { $0.hasSuffix("JPG") }.count, 3)
        store.undo()
        try await until { !self.store.isCleaningUp }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
        _ = await store.waitForPersistenceIdleForTesting()
    }

    // MARK: - What a pin holds

    func testAFilterChangeNeverLeavesAHiddenPhotoInAPin() async throws {
        show(Array(repeating: (10, 20), count: 5))
        store.items[1].setRating(.yes, ratedAt: Date())
        store.items[2].setRating(.no, ratedAt: Date())
        store.rebuildDerivedDataForTesting()
        store.filter.excludedDecisionStates = [.yes]
        let canvas = try await mountCanvas()
        XCTAssertEqual(canvas.pinsForTesting.map(\.itemIndices), [[0, 2, 3, 4]])
        // First, last and count stay the same; one member does not.
        store.filter.excludedDecisionStates = [.no]
        XCTAssertEqual(store.visibleIndices, [0, 1, 3, 4])
        // Before the map has caught up, an old pin acts on what is left of it.
        canvas.clickForTesting(try XCTUnwrap(canvas.pinsForTesting.first))
        XCTAssertFalse(store.selectedIndices.contains(2), "Photo 2 is hidden")
        await store.mapReview.waitForPointsForTesting()
        try await until { canvas.pinsForTesting.map(\.itemIndices) == [[0, 1, 3, 4]] }
        try await until { canvas.pinsForTesting.allSatisfy(canvas.isInPlaceForTesting) }
        canvas.clickForTesting(canvas.pinsForTesting[0])
        XCTAssertEqual(store.selectedIndices, [0, 1, 3, 4])
        store.rate(.yes)
        XCTAssertEqual(marked(.no), [2], "The hidden photo keeps its decision")
    }

    func testEveryGroupInViewHasAPinInAVeryWideWindow() async throws {
        // One photo in every cell of a net finer than the widest window needs.
        var places: [Place] = []
        for row in 0..<60 { for column in 0..<140 { places.append((40 + Double(row) * 0.12, 5 + Double(column) * 0.12)) } }
        show(places)
        let size = CGSize(width: 3440, height: 1400)
        let canvas = try await mountCanvas(size)
        for degrees in [16.0, 9.0, 6.0] {
            let middle = WorldPoint(PhotoGPSCoordinate(latitude: 43.5, longitude: 13.4))
            let width = degrees / 360, height = width * size.height / size.width
            canvas.mapView.setVisibleMapRect(MKMapRect(WorldRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)), animated: false)
            try await until {
                canvas.levelForTesting?.step == MapClusterLevel.step(pointsPerWorld: Double(canvas.mapView.bounds.width) / canvas.visibleRect.width)
            }
            let level = try XCTUnwrap(canvas.levelForTesting), visible = canvas.visibleRect
            let groups = level.clusters.indices.filter { visible.contains(level.clusters[$0].center) }
            let shown = Set(canvas.pinsForTesting.compactMap(\.itemIndices.first))
            let points = try XCTUnwrap(store.mapReview.points)
            XCTAssertGreaterThan(groups.count, 200)
            XCTAssertEqual(groups.filter { !shown.contains(points.itemIndices[Int(level.members(of: $0).first!)]) }.count, 0, "\(groups.count) groups in view at \(degrees)°")
        }
    }

    func testUnchangedGroupsKeepTheirPinsWhileZooming() async throws {
        // Scattered like real photos: the order in which a group's photos are
        // added up then differs between zoom steps, and so does its rounding.
        var seed: UInt64 = 20_261_223
        func scatter() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 32) / Double(UInt32.max) * 0.004 - 0.002
        }
        show((0..<108).map { index -> (Double, Double) in
            let town = index / 9
            return (44 + Double(town / 4) * 2 + scatter(), 5 + Double(town % 4) * 2 + scatter())
        })
        let canvas = try await mountCanvas(CGSize(width: 1400, height: 900))
        var same = 0
        for _ in 0..<6 {
            let before = Dictionary(uniqueKeysWithValues: canvas.pinsForTesting.map { ($0.itemIndices, $0) })
            let step = canvas.levelForTesting?.step, rect = canvas.visibleRect
            canvas.mapView.setVisibleMapRect(MKMapRect(rect.insetBy(dx: rect.width * 0.146, dy: rect.height * 0.146)), animated: false)
            try await until { canvas.levelForTesting?.step != step }
            for pin in canvas.pinsForTesting where before[pin.itemIndices] != nil {
                XCTAssertTrue(before[pin.itemIndices] === pin, "The same photos keep their pin")
                same += 1
            }
        }
        XCTAssertGreaterThan(same, 12)
    }

    func testAnOpenMenuDoesNothingOnceItsPhotosHaveGone() async throws {
        func fresh() async throws -> (MapCanvas, PhotoPin, PhotoPin) {
            store.mapReview.reset()
            windows.last?.contentView = nil
            store.filter.place = nil
            show([(10, 20), (30, 40), (50, 60), (50, 60), (-20, -30)])
            let canvas = try await mountCanvas()
            return (canvas, try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == [1] }),
                    try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == [2, 3] }))
        }
        for group in [false, true] {
            var (canvas, single, pair) = try await fresh()
            let titles = try XCTUnwrap(canvas.menuForTesting(group ? pair : single)).items.filter { !$0.isSeparatorItem }.map(\.title)
            XCTAssertGreaterThanOrEqual(titles.count, 5)
            for title in titles {
                for removed in [true, false] {
                    (canvas, single, pair) = try await fresh()
                    let menu = try XCTUnwrap(canvas.menuForTesting(group ? pair : single))
                    if removed {
                        // The list moves up by one, so old positions name other photos.
                        store.items.removeSubrange(group ? 2...3 : 1...1)
                        store.rebuildDerivedDataForTesting()
                    } else {
                        store.filter.place = .area(GeoArea(south: -21, north: 11, west: -31, east: 21))
                        XCTAssertEqual(store.visibleIndices, [0, 4])
                    }
                    store.setIndex(0)
                    let place = store.filter.place, rect = canvas.visibleRect
                    try choose(title, in: menu)
                    let note = "\(title), group \(group), removed \(removed)"
                    XCTAssertEqual(marked(.yes) + marked(.no), [], note)
                    XCTAssertEqual(store.effectiveSelection, [0], note)
                    XCTAssertEqual(store.viewMode, .map, note)
                    XCTAssertEqual(store.filter.place, place, note)
                    XCTAssertEqual(canvas.visibleRect, rect, note)
                }
            }
        }
    }

    // MARK: - Photos without a location

    func testSelectingOnTheMapReachesOnlyPhotosWithAPin() async throws {
        show([(10, 20), (10.5, 20.5), nil, nil, (50, 60), (10, 20)])
        _ = try await mountCanvas()
        store.setIndex(0)
        XCTAssertTrue(press(0, "a", .command))
        XCTAssertEqual(store.selectedIndices, [0, 1, 4, 5], "⌘A")
        store.setIndex(0)
        store.selectOnMap([5], modifiers: .shift)
        XCTAssertEqual(store.selectedIndices, [0, 5], "⇧-click adds the clicked pin and nothing between")
        store.setIndex(1)
        XCTAssertTrue(press(124, "\u{F703}", [.command, .shift]))
        XCTAssertEqual(store.selectedIndices, [1, 4, 5], "⌘⇧→")
        store.setIndex(1)
        for (key, code, expected) in [("→", 124, 4), ("→", 124, 5), ("→", 124, 5), ("←", 123, 4), ("←", 123, 1), ("↓", 125, 4), ("↑", 126, 1)] as [(String, UInt16, Int)] {
            XCTAssertTrue(press(code, " "))
            XCTAssertEqual(store.currentIndex, expected, key)
        }
        fixture.defaults.set(true, forKey: ReviewPreferences.Keys.advancesAfterDecision)
        XCTAssertTrue(press(3, "f"))
        XCTAssertEqual(store.currentIndex, 4, "Advancing after a decision skips them too")
        store.viewMode = .grid
        store.selectAllVisible()
        XCTAssertEqual(store.selectedIndices.count, 6, "Grid is unchanged")
    }

    func testOpeningTheMapOnAPhotoWithoutALocationSaysSoAndGuardsIt() async throws {
        show([(10, 20), nil, (50, 60)])
        store.setIndex(1)
        store.viewMode = .map
        // Before Show Map there is neither a photo nor a notice on screen.
        for (code, key) in [(3, "f"), (2, "d"), (20, "3")] as [(UInt16, String)] { _ = press(code, key) }
        XCTAssertEqual(store.items[1].rating, .undecided)
        XCTAssertEqual(store.items[1].starRatingState, .unrated)
        store.mapReview.allowAppleMaps()
        let host = NSHostingView(rootView: MapReviewView(store: store).environment(\.accessibilityEnabled, true))
        windows.append(MapTestWindow.mount(host))
        try await until { self.store.mapReview.canvas?.pinsForTesting.isEmpty == false }
        let value = NSSelectorFromString("accessibilityValue")
        try await until {
            SelectionInteractionFixture.elements(host).contains { element in
                let texts = [SelectionInteractionFixture.label(element),
                             element.responds(to: value) ? element.perform(value)?.takeUnretainedValue() as? String : nil]
                return texts.contains { $0?.contains("P00001.JPG") == true }
            }
        }
        XCTAssertTrue(press(124, "\u{F703}"))
        XCTAssertEqual(store.currentIndex, 2)
        XCTAssertTrue(press(3, "f"))
        XCTAssertEqual(marked(.yes), [2])
    }

    // MARK: - What the menus offer

    func testMenusReachWhatIsOnTheMap() async throws {
        show([(10, 20), (50, 60), nil])
        store.viewMode = .map
        XCTAssertFalse(store.canZoomView, "No map before Show Map")
        XCTAssertFalse(store.canHandOffOriginals(.selection))
        let menus = SessionMenus(store: store)
        let canvas = try await mountCanvas()
        try await until { menus.state.canZoomView && menus.state.canHandOffSelection }

        store.setIndex(0)
        let width = canvas.visibleRect.width
        XCTAssertTrue(ActionPaletteView(store: store).actions.contains { $0.id == "grid-zoom-in" && $0.isEnabled })
        store.zoomView(larger: true)
        try await until { canvas.visibleRect.width < width * 0.75 }

        // As a mark does, sharing first shows the photo it will reach.
        store.zoomView(larger: true)
        store.zoomView(larger: true)
        try await until { !canvas.isInView(0) }
        XCTAssertFalse(store.admitsHandOff(.selection))
        try await until { canvas.isInView(0) }
        XCTAssertTrue(store.admitsHandOff(.selection))

        store.setIndex(2)
        XCTAssertFalse(store.canHandOffOriginals(.selection), "Not on the map")
        store.viewMode = .grid
        XCTAssertTrue(store.canHandOffOriginals(.selection))
    }

    func testTheCurrentPhotosOwnPinOffersNoSelectionWithNothingSelected() async throws {
        show([(10, 20), (50, 60)])
        store.setIndex(0)
        let canvas = try await mountCanvas()
        let add = L10n.text("Add to Selection")
        func offers(_ index: Int) throws -> Bool {
            let pin = try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == [index] })
            return try XCTUnwrap(canvas.menuForTesting(pin)).items.contains { $0.title == add }
        }
        XCTAssertFalse(try offers(0))
        XCTAssertTrue(try offers(1))
    }

    // MARK: - Apple's map

    func testReturnAloneNeverLoadsApplesMap() async throws {
        show([(10, 20), (11, 21)])
        store.viewMode = .map
        let host = NSHostingView(rootView: SessionView(store: store).environment(\.accessibilityEnabled, true))
        windows.append(MapTestWindow.mount(host))
        try await until { SelectionInteractionFixture.elements(host).contains { SelectionInteractionFixture.label($0) == L10n.text("Show Map") } }
        let window = try XCTUnwrap(windows.last)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: event)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(store.mapReview.allowsAppleMaps)
        XCTAssertNil(store.mapReview.canvas)
    }

    func testTheChoiceIsWithdrawnInSettings() async throws {
        show([(10, 20), (11, 21)])
        let canvas = try await mountCanvas()
        XCTAssertNotNil(canvas.view.window)
        store.mapReview.setAllowsAppleMaps(false)
        XCTAssertNil(store.mapReview.canvas)
        XCTAssertNil(canvas.view.superview, "The map goes at once")
        XCTAssertFalse(MapReviewState(defaults: fixture.defaults).allowsAppleMaps)
        try await Task.sleep(for: .milliseconds(200))
        let host = try XCTUnwrap(windows.last?.contentView)
        XCTAssertFalse(SelectionInteractionFixture.descendants(host).contains { $0 is MKMapView })
        XCTAssertNil(store.mapReview.canvas)
        store.mapReview.setAllowsAppleMaps(true)
        try await until { self.store.mapReview.canvas?.pinsForTesting.count == 2 }
    }

    // MARK: - Progress

    func testAMarkRedrawsItsOwnPinOnly() async throws {
        show((0..<90).map { index -> (Double, Double) in
            let spot = index / 3
            return (Double(spot / 6) * 8 - 20, Double(spot % 6) * 14 - 40)
        })
        let canvas = try await mountCanvas(CGSize(width: 1200, height: 800))
        let pins = canvas.pinsForTesting
        XCTAssertGreaterThan(pins.count, 10)
        let group = try XCTUnwrap(pins.first { !$0.itemIndices.contains(store.currentIndex) && $0.itemIndices.count == 3 })
        canvas.clickForTesting(group)
        canvas.update(isRightToLeft: false, reduceMotion: true)
        var drawn = canvas.drawnPinsForTesting
        store.rate(.yes)
        canvas.update(isRightToLeft: false, reduceMotion: true)
        XCTAssertEqual(canvas.drawnPinsForTesting - drawn, 1)
        let view = try XCTUnwrap(canvas.pinViewForTesting(group))
        XCTAssertEqual(view.appearanceState.yes, 3)
        store.setIndex(group.itemIndices[1])
        store.rate(.no)
        canvas.update(isRightToLeft: false, reduceMotion: true)
        XCTAssertEqual([view.appearanceState.yes, view.appearanceState.no], [2, 1])
        let spoken = try XCTUnwrap(view.accessibilityValue() as? String)
        let expected = L10n.text("\(L10n.number(2)) Yes, \(L10n.number(1)) No, \(L10n.number(0)) Unmarked")
        XCTAssertTrue(spoken.hasPrefix(expected), spoken)
        drawn = canvas.drawnPinsForTesting
        store.undo()
        store.undo()
        canvas.update(isRightToLeft: false, reduceMotion: true)
        XCTAssertEqual([view.appearanceState.yes, view.appearanceState.no], [0, 0])
        XCTAssertLessThanOrEqual(canvas.drawnPinsForTesting - drawn, 2)
        // Every pin agrees with the list after a zoom made new ones.
        for item in stride(from: 0, to: 90, by: 4) { store.rate(item % 8 == 0 ? .yes : .no, at: item) }
        canvas.zoom(larger: true)
        canvas.zoom(larger: false)
        try await Task.sleep(for: .milliseconds(600))
        for pin in canvas.pinsForTesting {
            XCTAssertEqual(pin.yes, pin.itemIndices.count { store.items[$0].rating == .yes })
            XCTAssertEqual(pin.no, pin.itemIndices.count { store.items[$0].rating == .no })
        }
    }

    func testCurrentAndSelectedPinsStandOut() async throws {
        show([(10, 20), (30, 40), (50, 60), (-20, -30)])
        store.setIndex(3)
        let canvas = try await mountCanvas()
        store.setIndex(0)
        store.selectOnMap([1], modifiers: .command)
        try await until { canvas.pinsForTesting.contains { canvas.pinViewForTesting($0)?.appearanceState.isSelected == true } }
        func state(_ index: Int) throws -> PhotoPinAppearance {
            try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == [index] }.flatMap(canvas.pinViewForTesting)).appearanceState
        }
        XCTAssertEqual(try [0, 1, 2].map { try state($0).isSelected }, [true, true, false])
        XCTAssertEqual(try [0, 1, 2].map { try state($0).isCurrent }, [true, false, false], "As in Grid, ⌘-click keeps the current photo")
    }

    private func until(_ predicate: () throws -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while try !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
