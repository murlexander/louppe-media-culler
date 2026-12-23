import AppKit
import Foundation
import Network

/// What the map view keeps while one folder is open: whether Apple's map may
/// load, the located items, and the canvas with its position, so returning
/// from Gallery lands where the photographer left. Nothing here is saved to
/// the session, and nothing starts until the map view is opened.
@MainActor
final class MapReviewState: ObservableObject {
    /// Set once per Mac by "Show Map". Until then no MapKit view exists, so
    /// opening the map view alone contacts nobody.
    static let consentKey = "map.showsAppleMaps.v1"

    @Published private(set) var allowsAppleMaps: Bool
    /// The located part of the visible items; nil until the first pass ends.
    @Published private(set) var points: MapPointSet?
    /// The `SessionStore.itemsGeneration` that `points` indexes into.
    private(set) var pointsGeneration: UInt64 = 0
    private(set) var pointsVersion: UInt64 = 0
    /// A folder remembered from before locations were read gains them after
    /// opening. Until then "no location" may only mean "not read yet".
    @Published var isCheckingLocations = false
    /// The visible part of the map holds at least one item.
    @Published var hasItemsInView = false
    /// Apple's map cannot load. Pins keep their places without it.
    @Published private(set) var isOffline = false

    /// The view to return to when the map key is pressed again.
    var previousView: ViewMode = .gallery
    /// MapKit's view is slow to make and holds loaded tiles; it lives until the
    /// folder closes. `MapCanvas` owns every MapKit call.
    private(set) var canvas: MapCanvas?

    private let defaults: UserDefaults
    private var pointsTask: Task<Void, Never>?
    private var pointsKey: PointsKey?
    private var pathMonitor: NWPathMonitor?
    private var hasNetwork = true { didSet { updateOffline() } }
    private var tilesFailed = false { didSet { updateOffline() } }

    private struct PointsKey: Equatable {
        let items: UInt64
        let visible: [Int]
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        allowsAppleMaps = defaults.bool(forKey: Self.consentKey)
    }

    func allowAppleMaps() {
        defaults.set(true, forKey: Self.consentKey)
        allowsAppleMaps = true
    }

    /// Follows the visible items. Cheap when neither the items nor the filter,
    /// sort or folder changed, as after a decision.
    func refresh(from store: SessionStore) {
        let key = PointsKey(items: store.itemsGeneration, visible: store.visibleIndices)
        guard key != pointsKey else { return }
        pointsKey = key
        let items = store.items
        pointsTask?.cancel()
        pointsTask = Task { [weak self] in
            let points = await Task.detached(priority: .userInitiated) {
                MapPointSet(items: items, visibleIndices: key.visible)
            }.value
            guard !Task.isCancelled, let self, self.pointsKey == key else { return }
            self.pointsGeneration = key.items
            self.pointsVersion &+= 1
            self.points = points
        }
    }

    /// How many of the folder's items have a location, whatever the filter.
    func locationCounts(for store: SessionStore) -> (located: Int, missing: Int) {
        if let countsCache, countsCache.generation == store.itemsGeneration {
            return (countsCache.located, store.items.count - countsCache.located)
        }
        let located = store.items.reduce(0) { $1.location == nil ? $0 : $0 + 1 }
        countsCache = (store.itemsGeneration, located)
        return (located, store.items.count - located)
    }

    private var countsCache: (generation: UInt64, located: Int)?

    /// The one place that creates MapKit's view, after "Show Map".
    func canvas(for store: SessionStore) -> MapCanvas {
        if let canvas { return canvas }
        let canvas = MapCanvas(store: store, state: self)
        self.canvas = canvas
        startWatchingNetwork()
        return canvas
    }

    /// Called when the folder closes or another one opens.
    func reset() {
        pointsTask?.cancel()
        pointsTask = nil
        pointsKey = nil
        canvas?.stop()
        canvas = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        if points != nil { points = nil }
        if hasItemsInView { hasItemsInView = false }
        hasNetwork = true
        tilesFailed = false
        previousView = .gallery
    }

    func mapDidLoad() { if tilesFailed { tilesFailed = false } }
    func mapDidFail() { if !tilesFailed { tilesFailed = true } }

    private func startWatchingNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let hasNetwork = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.pathMonitor != nil, self.hasNetwork != hasNetwork else { return }
                self.hasNetwork = hasNetwork
                if hasNetwork { self.tilesFailed = false }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.alexandermarkin.louppe.map-network"))
        pathMonitor = monitor
    }

    private func updateOffline() {
        let offline = !hasNetwork || tilesFailed
        if isOffline != offline { isOffline = offline }
    }

#if LOUPPE_TEST_SEAMS
    func setOfflineForTesting(_ offline: Bool) {
        pathMonitor?.cancel()
        pathMonitor = nil
        hasNetwork = !offline
    }

    func waitForPointsForTesting() async { await pointsTask?.value }
#endif
}

extension SessionStore {
    /// The map key: to the map, or back to the view it was opened from.
    func toggleMap() {
        viewMode = viewMode == .map ? mapReview.previousView : .map
    }

    /// A click on a pin. One photo behaves like a Grid tile; a cluster selects
    /// all its photos, or adds and removes them with ⌘ and ⇧.
    func selectOnMap(_ indices: [Int], modifiers: NSEvent.ModifierFlags) {
        guard !isFileOperationRunning, let first = indices.first else { return }
        if indices.count == 1 {
            handleThumbnailClick(at: first, modifiers: modifiers) { setIndex(first) }
            return
        }
        let cluster = Set(indices)
        guard modifiers.contains(.command) || modifiers.contains(.shift) else {
            setSelection(cluster)
            commitSelectionAnchor()
            return
        }
        // As in Grid, the current item belongs to a selection being extended.
        var selection = selectedIndices.isEmpty && currentItem != nil ? [currentIndex] : selectedIndices
        if modifiers.contains(.command), cluster.isSubset(of: selection) {
            selection.subtract(cluster)
        } else {
            selection.formUnion(cluster)
        }
        setSelection(selection)
        commitSelectionAnchor()
    }

    func openInGalleryFromMap(_ index: Int? = nil) {
        guard let index = index ?? (currentItem == nil ? nil : currentIndex) else { return }
        if index != currentIndex { setIndex(index) }
        viewMode = .gallery
    }

    func showOnly(_ area: GeoArea) { filter.place = .area(area) }

    func showAllPlaces() { filter.place = nil }

    /// Files without a location cannot stand on the map, so they show in Grid.
    func showItemsWithoutLocation() {
        filter.place = .withoutLocation
        viewMode = .grid
    }
}
