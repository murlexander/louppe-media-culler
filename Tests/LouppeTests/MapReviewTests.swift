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
        store.rate(.yes, at: 1)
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
        store.rate(.yes, at: store.visibleIndices[0])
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

    private func pin(_ canvas: MapCanvas, holding index: Int) throws -> PhotoPin {
        try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices.contains(index) }, "No pin for \(index)")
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
