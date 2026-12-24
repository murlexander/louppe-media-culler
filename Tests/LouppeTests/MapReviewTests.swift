import AppKit
import MapKit
import SwiftUI
import XCTest
@testable import Louppe

/// The map is a third view of the same session, not a session of its own.
@MainActor
final class MapReviewTests: XCTestCase {
    private var fixture: SelectionInteractionFixture!
    private var store: SessionStore!
    private var windows: [NSWindow] = []
    private var eventNumber = 0

    /// Two towns 100 km apart, one photo between them, two without a location.
    private static let places: [(latitude: Double, longitude: Double)?] = [
        (10.000, 20.000), (10.001, 20.001), (10.002, 20.000), nil, (10.5, 20.5), (11.000, 21.000), (11.001, 21.001), nil,
    ]

    override func setUp() async throws {
        try await super.setUp()
        fixture = try SelectionInteractionFixture()
        store = fixture.store()
        show(Self.places)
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

    private func show(_ places: [(latitude: Double, longitude: Double)?]) {
        store.items = places.enumerated().map { MapMedia.item(String(format: "P%05d.JPG", $0.offset), at: $0.element) }
        store.phase = .ready
        store.sort = PhotoSort(key: .name, ascending: true)
        store.isGroupingEnabled = false
        store.rebuildDerivedDataForTesting()
    }

    /// Marks reach the photos only once they stand on Apple's map.
    private func showOnTheMap() async {
        store.viewMode = .map
        store.mapReview.allowAppleMaps()
        store.mapReview.refresh(from: store)
        await store.mapReview.waitForPointsForTesting()
    }

    private let firstTown = GeoArea(south: 9.9, north: 10.1, west: 19.9, east: 20.1)

    // MARK: - Selection

    func testClickingPinsUsesTheSessionsOwnSelection() async {
        await showOnTheMap()
        store.selectOnMap([5], modifiers: [])
        XCTAssertEqual(store.currentIndex, 5)
        XCTAssertTrue(store.selectedIndices.isEmpty, "One photo is current, as after a Grid click")
        store.selectOnMap([0, 1, 2], modifiers: [])
        XCTAssertEqual(store.selectedIndices, [0, 1, 2])
        XCTAssertTrue(store.selectedIndices.contains(store.currentIndex), "F and D act on the group")
        store.selectOnMap([5, 6], modifiers: .command)
        XCTAssertEqual(store.selectedIndices, [0, 1, 2, 5, 6])
        store.selectOnMap([0, 1, 2], modifiers: .command)
        XCTAssertEqual(store.selectedIndices, [5, 6])
        store.viewMode = .grid
        store.viewMode = .map
        XCTAssertEqual(store.selectedIndices, [5, 6], "Switching views keeps the selection")
        store.rate(.yes)
        XCTAssertEqual(store.items.indices.filter { store.items[$0].rating == .yes }, [5, 6])
        store.undo()
        XCTAssertTrue(store.items.allSatisfy { $0.rating == .undecided })
    }

    func testKeysWorkOnTheMap() async {
        let view = SessionView(store: store)
        func press(_ code: UInt16, _ characters: String) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                         isARepeat: false, keyCode: code)!
            return view.handleKey(event)
        }
        store.viewMode = .grid
        XCTAssertTrue(press(46, "m"))
        XCTAssertEqual(store.viewMode, .map)
        XCTAssertTrue(press(46, "m"))
        XCTAssertEqual(store.viewMode, .grid, "M goes back where it came from")
        XCTAssertTrue(press(46, "m"))
        store.setIndex(0)
        XCTAssertTrue(press(124, "\u{F703}"))
        XCTAssertEqual(store.currentIndex, 1)
        XCTAssertTrue(press(125, "\u{F701}"))
        XCTAssertEqual(store.currentIndex, 2, "↓ follows the order; the map has no rows")
        XCTAssertTrue(press(126, "\u{F700}"))
        XCTAssertEqual(store.currentIndex, 1)
        XCTAssertTrue(press(5, "g"))
        XCTAssertEqual(store.viewMode, .grid)
        store.viewMode = .map
        XCTAssertFalse(press(36, "\r"), "Before Show Map there is nothing to open")
        XCTAssertFalse(press(3, "f"), "Nor anything to mark")
        XCTAssertEqual(store.items[1].rating, .undecided)
        store.mapReview.allowAppleMaps()
        store.mapReview.refresh(from: store)
        await store.mapReview.waitForPointsForTesting()
        XCTAssertTrue(press(3, "f"))
        XCTAssertEqual(store.items[1].rating, .yes)
        _ = store.mapReview.canvas(for: store)
        XCTAssertTrue(press(36, "\r"))
        XCTAssertEqual(store.viewMode, .gallery)
        XCTAssertEqual(store.currentIndex, 1)
    }

    func testBrowserStaysBesideTheMap() {
        store.viewMode = .map
        store.showBrowser = true
        XCTAssertTrue(store.isLeadingPaneVisible)
        XCTAssertTrue(store.isArchiveBrowserVisible)
        store.toggleBrowser()
        XCTAssertFalse(store.isLeadingPaneVisible)
        store.showLeadingPane(.browser)
        XCTAssertEqual(store.viewMode, .map)
        XCTAssertFalse(ViewMode.startingViews.contains(.map))
        fixture.defaults.set("map", forKey: ReviewPreferences.Keys.defaultView)
        XCTAssertEqual(ReviewPreferences.load(from: fixture.defaults).defaultView, .gallery)
    }

    // MARK: - Filter

    func testAreaFilterFollowsIntoEveryViewWithUndoAndResets() async {
        await showOnTheMap()
        store.showOnly(firstTown)
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        XCTAssertTrue(store.isFilterActive)
        for mode in [ViewMode.grid, .gallery, .map] {
            store.viewMode = mode
            XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        }
        store.setIndex(1)
        store.rate(.yes)
        store.selectAllVisible()
        store.rate(.no)
        XCTAssertEqual(store.items.map(\.rating).filter { $0 == .no }.count, 3, "Only the area is marked")
        store.undo()
        XCTAssertEqual(store.items[1].rating, .yes)
        XCTAssertEqual(store.items[0].rating, .undecided)
        XCTAssertEqual(store.filter.place, .area(firstTown), "Undo changes decisions, not the view")
        store.filter.excludedDecisionStates = [.yes]
        XCTAssertEqual(store.visibleIndices, [0, 2], "Facets combine")
        XCTAssertTrue(store.filterCanReset)
        store.resetFilter()
        XCTAssertNil(store.filter.place)
        XCTAssertEqual(store.visibleIndices.count, 8)
    }

    func testItemsWithoutALocationShowInGrid() {
        store.viewMode = .map
        store.showItemsWithoutLocation()
        XCTAssertEqual(store.viewMode, .grid)
        XCTAssertEqual(store.visibleIndices, [3, 7])
        store.showAllPlaces()
        XCTAssertEqual(store.visibleIndices.count, 8)
        let counts = store.mapReview.locationCounts(for: store)
        XCTAssertEqual(counts.located, 6)
        XCTAssertEqual(counts.missing, 2)
    }

    func testNeitherAreaNorCoordinatesReachTheSessionFile() async throws {
        let folder = try MapMedia.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        try MapMedia.photo(folder, "A.JPG", at: (12.3456, -45.6789))
        try MapMedia.photo(folder, "B.JPG", at: (50, 60), second: 1)
        store.openFolder(folder)
        try await until { if case .ready = self.store.phase { true } else { false } }
        XCTAssertNotNil(store.items.first?.location)
        await showOnTheMap()
        store.showOnly(GeoArea(south: 12, north: 13, west: -46, east: -45))
        XCTAssertEqual(store.visibleIndices.count, 1)
        store.rate(.yes)
        let idle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)
        let sidecar = try String(contentsOf: SessionPersistence.sidecarURL(for: folder), encoding: .utf8)
        XCTAssertTrue(sidecar.contains("A.JPG"))
        for text in ["12.3", "45.6", "latitude", "longitude", "\"place", "\"area", "\"map"] {
            XCTAssertFalse(sidecar.localizedCaseInsensitiveContains(text), text)
        }
        let generation = store.itemsGeneration
        store.rescan()
        try await until {
            if case .ready = self.store.phase { self.store.itemsGeneration != generation && self.store.items.count == 2 } else { false }
        }
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].displayName }, ["A.JPG"], "A rescan keeps the filter")
        XCTAssertEqual(store.items.first?.rating, .yes)
        store.closeSession()
        try await until { if case .welcome = self.store.phase { true } else { false } }
        XCTAssertNil(store.filter.place)
        XCTAssertNil(store.mapReview.canvas)
    }

    // MARK: - Consent and offline

    func testNoMapViewExistsBeforeShowMap() async throws {
        // The whole session view, as in the app.
        store.viewMode = .map
        let host = NSHostingView(rootView: SessionView(store: store).environment(\.accessibilityEnabled, true))
        windows.append(MapTestWindow.mount(host))
        try await until { self.store.mapReview.points != nil }
        try await until { SelectionInteractionFixture.elements(host).contains { SelectionInteractionFixture.label($0) == L10n.text("Show Map") } }
        XCTAssertNil(store.mapReview.canvas)
        XCTAssertFalse(SelectionInteractionFixture.descendants(host).contains { $0 is MKMapView })
        XCTAssertFalse(fixture.defaults.bool(forKey: MapReviewState.consentKey))
        store.mapReview.allowAppleMaps()
        try await until { SelectionInteractionFixture.descendants(host).contains { $0 is MKMapView } }
        XCTAssertTrue(MapReviewState(defaults: fixture.defaults).allowsAppleMaps, "Asked once per Mac")
    }

    func testAFolderWithoutLocationsNeverLoadsAMap() async throws {
        store.mapReview.allowAppleMaps()
        show([nil, nil])
        store.viewMode = .map
        let host = NSHostingView(rootView: MapReviewView(store: store).environment(\.accessibilityEnabled, true))
        windows.append(MapTestWindow.mount(host))
        await store.mapReview.waitForPointsForTesting()
        let value = NSSelectorFromString("accessibilityValue")
        try await until {
            SelectionInteractionFixture.elements(host).contains {
                // SwiftUI text carries its words in the accessibility value.
                $0.responds(to: value) && $0.perform(value)?.takeUnretainedValue() as? String == L10n.text("No Locations")
            }
        }
        XCTAssertNil(store.mapReview.canvas)
    }

    // MARK: - Canvas

    private func mountCanvas() async throws -> MapCanvas {
        store.mapReview.allowAppleMaps()
        store.viewMode = .map
        let host = NSHostingView(rootView: MapReviewView(store: store))
        windows.append(MapTestWindow.mount(host))
        try await until { self.store.mapReview.canvas?.pinsForTesting.isEmpty == false }
        let canvas = try XCTUnwrap(store.mapReview.canvas)
        try await mountedPins(canvas, count: 3)
        return canvas
    }

    /// MapKit adds and places the views a moment after the pins.
    private func mountedPins(_ canvas: MapCanvas, count: Int) async throws {
        try await until {
            canvas.pinsForTesting.count == count && canvas.pinsForTesting.allSatisfy { pin in
                guard let view = canvas.pinViewForTesting(pin), view.window != nil else { return false }
                let place = canvas.mapView.convert(pin.coordinate, toPointTo: canvas.view)
                // The picture stands above its spot; the pointer reaches it.
                let foot = view.convert(CGPoint(x: view.bounds.midX, y: view.isFlipped ? view.bounds.maxY : 0), to: canvas.view)
                let down = canvas.view.isFlipped ? 1.0 : -1
                return hypot(foot.x - place.x, foot.y + down * PhotoPinView.pointerHeight - place.y) < 2
            }
        }
    }

    private func center(_ canvas: MapCanvas, _ pin: PhotoPin) throws -> CGPoint {
        let view = try XCTUnwrap(canvas.pinViewForTesting(pin))
        return view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// Sends one mouse event the way the application does, to this window only.
    private func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(windows.last)
        if type == .leftMouseDown { eventNumber += 1 }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: eventNumber, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .init(rawValue: 1 << type.rawValue), until: .distantPast, inMode: .default, dequeue: true))
        NSApp.sendEvent(queued)
    }

    private func pin(_ canvas: MapCanvas, holding index: Int) throws -> PhotoPin {
        try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices.contains(index) }, "No pin for \(index)")
    }

    func testCanvasFitsClustersAndFollowsTheSession() async throws {
        let canvas = try await mountCanvas()
        for place in Self.places.compactMap({ $0 }) {
            let point = WorldPoint(PhotoGPSCoordinate(latitude: place.latitude, longitude: place.longitude))
            XCTAssertTrue(canvas.visibleRect.contains(point), "Opens fitted")
        }
        let town = try pin(canvas, holding: 0)
        XCTAssertEqual(town.itemIndices, [0, 1, 2])
        canvas.clickForTesting(town)
        XCTAssertEqual(store.selectedIndices, [0, 1, 2])
        try await until { canvas.pinViewForTesting(town)?.appearanceState.isWhollySelected == true }

        // The Browser's choice needs no move while its pin is in view.
        let before = canvas.visibleRect
        store.setIndex(5)
        try await until { (try? self.pin(canvas, holding: 5)).flatMap { canvas.pinViewForTesting($0) }?.appearanceState.isCurrent == true }
        XCTAssertEqual(canvas.visibleRect, before)

        // Off screen it does, at the same zoom.
        canvas.fit(WorldRect.fitting([0, 1, 2].map { WorldPoint(store.items[$0].location!) }), animated: false)
        try await until { canvas.visibleRect.width < before.width / 10 }
        let width = canvas.visibleRect.width
        store.setIndex(6)
        let target = WorldPoint(store.items[6].location!)
        try await until { canvas.visibleRect.contains(target) }
        XCTAssertEqual(canvas.visibleRect.width, width, accuracy: width * 0.02)

        // Gallery and back keeps the place.
        let place = canvas.visibleRect
        store.viewMode = .gallery
        store.viewMode = .map
        XCTAssertTrue(store.mapReview.canvas === canvas)
        XCTAssertEqual(canvas.visibleRect, place)
        XCTAssertFalse(NSApp.isActive)
    }

    func testDraggedAreaAndPinMenusReachTheStore() async throws {
        let canvas = try await mountCanvas()
        let town = try pin(canvas, holding: 0)
        let view = try XCTUnwrap(canvas.pinViewForTesting(town))
        let frame = view.convert(view.bounds, to: canvas.view)
        canvas.chooseAreaForTesting(frame.insetBy(dx: -10, dy: -10))
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        store.showAllPlaces()
        try await mountedPins(canvas, count: 3)

        let menu = try XCTUnwrap(canvas.menuForTesting(try pin(canvas, holding: 0)))
        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles.first, L10n.text("Zoom In"))
        let only = try XCTUnwrap(menu.items.first { $0.title == L10n.text("Show Only This Area") })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(only.action), to: only.target, from: only))
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        store.showAllPlaces()
        let single = try XCTUnwrap(canvas.menuForTesting(try pin(canvas, holding: 4)))
        XCTAssertEqual(single.items.first?.title, L10n.text("Show in Gallery"))
        XCTAssertFalse(single.items.contains { $0.title == L10n.text("Show Only This Area") })
    }

    func testRealMouseEventsSelectZoomAndChooseAnArea() async throws {
        let canvas = try await mountCanvas()
        let wide = canvas.visibleRect
        let town = try center(canvas, try pin(canvas, holding: 0))
        try send(.leftMouseDown, town)
        try send(.leftMouseUp, town)
        XCTAssertEqual(store.selectedIndices, [0, 1, 2])
        XCTAssertEqual(canvas.visibleRect, wide, "A click moves nothing")
        XCTAssertFalse(windows.last?.firstResponder is MKMapView, "Arrow keys belong to the review, not to panning")

        // Another pin at once, well inside the double-click interval.
        let single = try center(canvas, try pin(canvas, holding: 4))
        try send(.leftMouseDown, single, modifiers: .command)
        try send(.leftMouseUp, single, modifiers: .command)
        XCTAssertEqual(store.selectedIndices, [0, 1, 2, 4])

        // ⇧-drag around the town.
        let start = CGPoint(x: town.x - 50, y: town.y - 50), end = CGPoint(x: town.x + 50, y: town.y + 50)
        try send(.leftMouseDown, start, modifiers: .shift)
        try send(.leftMouseDragged, town, modifiers: .shift)
        try send(.leftMouseDragged, end, modifiers: .shift)
        try send(.leftMouseUp, end, modifiers: .shift)
        XCTAssertEqual(store.visibleIndices, [0, 1, 2])
        XCTAssertEqual(canvas.visibleRect, wide, "Choosing an area does not pan")
        store.showAllPlaces()
        try await mountedPins(canvas, count: 3)

        // A double-click takes the group apart: straight to its photos, not
        // MapKit's one step.
        try send(.leftMouseDown, town)
        try send(.leftMouseUp, town)
        try send(.leftMouseDown, town, clicks: 2)
        try send(.leftMouseUp, town, clicks: 2)
        try await until { canvas.visibleRect.width < wide.width / 20 }
        try await until { canvas.pinsForTesting.filter { !$0.isCluster }.count == 3 }
        for index in 0...2 { XCTAssertTrue(canvas.visibleRect.contains(WorldPoint(store.items[index].location!))) }
        XCTAssertFalse(NSApp.isActive)
    }

    func testEveryPinIsAnAccessibleButton() async throws {
        let canvas = try await mountCanvas()
        for pin in canvas.pinsForTesting {
            let view = try XCTUnwrap(canvas.pinViewForTesting(pin))
            XCTAssertEqual(view.accessibilityRole(), .button)
            XCTAssertEqual(view.accessibilityLabel(), pin.isCluster
                ? L10n.plural("%lld items", pin.itemIndices.count) : store.items[pin.itemIndices[0]].displayName)
            XCTAssertGreaterThanOrEqual(view.accessibilityCustomActions()?.count ?? 0, 5)
            XCTAssertEqual((view.accessibilityValue() as? String)?.isEmpty, false)
            XCTAssertTrue(view.accessibilityPerformPress())
            XCTAssertTrue(pin.isCluster ? store.selectedIndices == Set(pin.itemIndices) : store.currentIndex == pin.itemIndices[0])
        }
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
