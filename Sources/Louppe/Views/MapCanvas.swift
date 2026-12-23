import AppKit
import MapKit
import SwiftUI

/// Owns the MapKit view behind the map review view: pins, the fitted region,
/// clicks and the area rectangle. Grouping runs off the main thread for the
/// whole world at once, so moving the map only picks from a finished level.
@MainActor
final class MapCanvas: NSObject, MKMapViewDelegate {
    let view: MapCanvasView
    var mapView: MKMapView { view.mapView }

    private weak var store: SessionStore?
    private weak var state: MapReviewState?
    private var points: MapPointSet?
    private var pointsGeneration: UInt64 = 0
    private var level: MapClusterLevel?
    private var levels: [Int: MapClusterLevel] = [:]
    private var levelTask: Task<Void, Never>?
    private var levelTaskStep: Int?
    private var pins: [PhotoPin.Key: PhotoPin] = [:]
    /// The part of the world that `pins` covers.
    private var coveredRect: WorldRect?
    private var hasFitted = false
    private var needsFit = false
    private var shown = Shown()
    private var areaOverlay: MKPolygon?
    private var isRightToLeft = false
    private var reduceMotion = false
    private var observers: [NSObjectProtocol] = []

    /// The last store values drawn, so unrelated store changes cost nothing.
    private struct Shown: Equatable {
        var currentIndex = -1
        var selection: Set<Int> = []
        var revision: UInt64 = 0
        var place: PlaceFilter?
        var isRightToLeft = false
    }

    /// More pins than any window has room for.
    static let maximumPins = 600
    /// Closest automatic zoom: about 1.5 km across at the equator.
    private static let minimumFitWidth = 1.5 / 40_075
    /// Room for a whole pin, the controls below and the offline notice above.
    private var pinInsets: NSEdgeInsets {
        NSEdgeInsets(top: state?.isOffline == true ? 80 : 32, left: 32, bottom: 80, right: 32)
    }
    private var fitInsets: NSEdgeInsets {
        NSEdgeInsets(top: pinInsets.top + 12, left: 44, bottom: 92, right: 44)
    }

    init(store: SessionStore, state: MapReviewState) {
        self.store = store
        self.state = state
        view = MapCanvasView()
        super.init()
        mapView.delegate = self
        mapView.register(PhotoPinView.self, forAnnotationViewWithReuseIdentifier: PhotoPinView.reuseIdentifier)
        view.onLayout = { [weak self] in self?.layoutChanged() }
        view.onClick = { [weak self] point, count, modifiers in self?.click(at: point, count: count, modifiers: modifiers) }
        view.onArea = { [weak self] rect in self?.chooseArea(rect) }
        view.isPin = { [weak self] point in self?.pinView(at: point) != nil }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, window === self.view.window else { return }
                    self.renderPins()
                }
            })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.renderPins() }
            })
    }

    func stop() {
        levelTask?.cancel()
        levelTask = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
        mapView.delegate = nil
        mapView.removeAnnotations(mapView.annotations)
        view.removeFromSuperview()
        store = nil
    }

    // MARK: - Following the session

    /// Called from SwiftUI's update; does nothing when no shown value changed.
    func update(isRightToLeft: Bool, reduceMotion: Bool) {
        guard let store, let state, let points = state.points else { return }
        self.isRightToLeft = isRightToLeft
        self.reduceMotion = reduceMotion
        // Indexes of an older item list mean nothing in this one.
        guard state.pointsGeneration == store.itemsGeneration else { return }
        let previous = shown
        shown = Shown(currentIndex: store.currentItem == nil ? -1 : store.currentIndex, selection: store.selectedIndices,
                      revision: store.reviewStateRevision, place: store.filter.place, isRightToLeft: isRightToLeft)
        if pointsVersion != state.pointsVersion {
            pointsVersion = state.pointsVersion
            setPoints(points, generation: state.pointsGeneration)
        } else if shown == previous {
            return
        } else {
            updatePins()
        }
        if shown.place != previous.place { updateAreaOverlay() }
        if shown.currentIndex != previous.currentIndex { followCurrent() }
    }

    private var pointsVersion: UInt64 = 0

    private func setPoints(_ points: MapPointSet, generation: UInt64) {
        levelTask?.cancel()
        levelTask = nil
        levelTaskStep = nil
        levels = [:]
        level = nil
        self.points = points
        if pointsGeneration != generation {
            // New items: old pins would name the wrong photos.
            pointsGeneration = generation
            removeAllPins()
        }
        // The position belongs to the photographer. Fit only the first time,
        // or when nothing that is left would be on screen.
        if points.bounds != nil, !hasFitted || !points.points.contains(where: visibleRect.contains) {
            needsFit = true
        }
        fitIfNeeded()
        reload()
    }

    private func layoutChanged() {
        fitIfNeeded()
        reload()
    }

    private func fitIfNeeded() {
        guard needsFit, view.bounds.width > 100, view.bounds.height > 100 else { return }
        needsFit = false
        fit(animated: hasFitted)
        hasFitted = true
    }

    /// Fits every point, or the given ones.
    func fit(_ rect: WorldRect? = nil, animated: Bool = true) {
        guard let rect = rect ?? points?.bounds else { return }
        let width = max(rect.width, Self.minimumFitWidth), height = max(rect.height, Self.minimumFitWidth)
        let target = WorldRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        let insets = view.bounds.width > 260 && view.bounds.height > 260 ? fitInsets : NSEdgeInsetsZero
        mapView.setVisibleMapRect(MKMapRect(target), edgePadding: insets, animated: animated && !reduceMotion)
    }

    /// ⌘+ and ⌘−, around the middle of the map.
    func zoom(larger: Bool) {
        let visible = visibleRect
        let scale = larger ? 0.5 : 2
        guard visible.width * scale > 1e-7, larger || visible.width < 1 else { return }
        mapView.setVisibleMapRect(MKMapRect(visible.insetBy(dx: visible.width * (1 - scale) / 2, dy: visible.height * (1 - scale) / 2)),
                                  animated: !reduceMotion)
    }

    /// Moves only when the current photo is off screen or under the edge, and
    /// never changes the zoom.
    private func followCurrent() {
        guard let points, let point = points.point(forItem: shown.currentIndex), !needsFit else { return }
        let position = points.points[point]
        let visible = visibleRect
        let x = visible.unwrappedX(position.x)
        // In view means the whole pin, clear of the controls: always so after a fit.
        let size = view.bounds.size, insets = pinInsets
        let across = (x - visible.x) / visible.width * size.width, down = (position.y - visible.y) / visible.height * size.height
        guard across < insets.left || across > size.width - insets.right
                || down < insets.top || down > size.height - insets.bottom else { return }
        let distance = max(abs(x - visible.midX) / visible.width, abs(position.y - visible.midY) / visible.height)
        let target = WorldRect(x: x - visible.width / 2, y: position.y - visible.height / 2,
                               width: visible.width, height: visible.height)
        // A long flight loads a trail of tiles nobody looks at.
        mapView.setVisibleMapRect(MKMapRect(target), animated: !reduceMotion && distance < 4)
    }

    // MARK: - Pins

    var visibleRect: WorldRect { WorldRect(mapView.visibleMapRect) }

    private var pointsPerWorld: Double {
        let width = mapView.visibleMapRect.width
        return width > 0 ? Double(mapView.bounds.width) * MKMapRect.world.width / width : 0
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { reload() }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        reload()
        updateHasItemsInView()
    }

    func mapViewDidFinishLoadingMap(_ mapView: MKMapView) { state?.mapDidLoad() }
    func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) { state?.mapDidFail() }

    private func updateHasItemsInView() {
        guard let points, let state else { return }
        let rect = visibleRect
        let hasItems = points.points.contains(where: rect.contains)
        if state.hasItemsInView != hasItems { state.hasItemsInView = hasItems }
    }

    /// Picks the zoom step, then the pins around the visible part.
    private func reload() {
        guard let points, !needsFit, view.bounds.width > 0 else { return }
        let step = MapClusterLevel.step(pointsPerWorld: pointsPerWorld)
        if let ready = levels[step] {
            if level?.step != step || level == nil {
                show(ready, points: points)
            } else if let coveredRect, !coveredRect.covers(visibleRect) {
                show(ready, points: points)
            }
        } else {
            // The previous step's pins stay in their places meanwhile.
            prepare(step: step, points: points)
            if let level, let coveredRect, !coveredRect.covers(visibleRect) { show(level, points: points) }
        }
    }

    private func prepare(step: Int, points: MapPointSet) {
        guard levelTaskStep != step else { return }
        levelTask?.cancel()
        levelTaskStep = step
        levelTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                MapClusterLevel.make(points, step: step, spacing: Double(PhotoPinView.spacing), isCancelled: { Task.isCancelled })
            }
            let made = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, let made else { return }
            self.levels[step] = made
            self.levelTaskStep = nil
            self.levelTask = nil
            self.reload()
        }
    }

    private func show(_ next: MapClusterLevel, points: MapPointSet) {
        let previous = level
        level = next
        let visible = visibleRect
        let covered = visible.insetBy(dx: -visible.width * 0.3, dy: -visible.height * 0.3)
        coveredRect = covered
        let zoomsIn = previous.map { next.step > $0.step } ?? false
        var wanted: [PhotoPin.Key: PhotoPin] = [:]
        var added: [PhotoPin] = []
        for (index, cluster) in next.clusters.enumerated() where covered.contains(cluster.center) {
            guard wanted.count < Self.maximumPins else { break }
            let items = next.members(of: index).map { points.itemIndices[Int($0)] }
            let key = PhotoPin.key(items)
            if let existing = pins[key], existing.center == cluster.center {
                existing.origin = nil
                wanted[key] = existing
                continue
            }
            let pin = PhotoPin(itemIndices: items, center: cluster.center)
            if zoomsIn, let previous, let first = next.members(of: index).first {
                pin.origin = previous.clusters[Int(previous.clusterByPoint[Int(first)])].center
            }
            wanted[key] = pin
            added.append(pin)
        }
        let removed = pins.filter { wanted[$0.key] !== $0.value }.map(\.value)
        pins = wanted
        mapView.removeAnnotations(removed)
        mapView.addAnnotations(added)
        updatePins()
        updateHasItemsInView()
    }

    private func removeAllPins() {
        mapView.removeAnnotations(Array(pins.values))
        pins = [:]
        coveredRect = nil
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let pin = annotation as? PhotoPin else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: PhotoPinView.reuseIdentifier, for: pin)
        if let view = view as? PhotoPinView { configure(view, pin: pin, selected: selectedCount(in: pin)) }
        return view
    }

    /// Pins leave their old group instead of appearing next to it.
    func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
        guard !reduceMotion else { return }
        for view in views {
            guard let pin = view.annotation as? PhotoPin, let origin = pin.origin, let layer = view.layer,
                  let superview = view.superview else { continue }
            pin.origin = nil
            let start = mapView.convert(CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude), toPointTo: superview)
            let end = mapView.convert(pin.coordinate, toPointTo: superview)
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: CGPoint(x: start.x - end.x, y: start.y - end.y))
            move.toValue = NSValue(point: .zero)
            move.isAdditive = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.22
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(group, forKey: "split")
        }
    }

    private func updatePins() {
        guard let level, let points else { return }
        // One pass over the selection, not over every pin's members.
        var selected: [Int: Int] = [:]
        for item in shown.selection {
            guard let point = points.point(forItem: item) else { continue }
            selected[Int(level.clusterByPoint[point]), default: 0] += 1
        }
        for pin in pins.values {
            guard let view = mapView.view(for: pin) as? PhotoPinView, let first = pin.itemIndices.first,
                  let point = points.point(forItem: first) else { continue }
            configure(view, pin: pin, selected: selected[Int(level.clusterByPoint[point])] ?? 0)
        }
    }

    private func selectedCount(in pin: PhotoPin) -> Int {
        guard !shown.selection.isEmpty else { return 0 }
        return pin.itemIndices.reduce(0) { shown.selection.contains($1) ? $0 + 1 : $0 }
    }

    private func configure(_ view: PhotoPinView, pin: PhotoPin, selected: Int) {
        guard let store, let first = pin.itemIndices.first else { return }
        let isCurrent = isCurrent(pin)
        // The current photo is its group's face, so stepping shows progress.
        let face = isCurrent ? shown.currentIndex : first
        guard store.items.indices.contains(face) else { return }
        let item = store.items[face]
        view.show(item, sourceAccess: store.mediaReadAccess)
        view.apply(PhotoPinAppearance(
            count: pin.itemIndices.count, isCurrent: isCurrent, isSelected: selected > 0,
            isWhollySelected: selected == pin.itemIndices.count,
            rating: pin.isCluster ? .undecided : item.rating, isRightToLeft: isRightToLeft))
        view.makeMenu = { [weak self, weak pin] in pin.flatMap { self?.menu(for: $0) } }
        view.press = { [weak self, weak pin] in
            guard let self, let pin else { return }
            self.store?.selectOnMap(pin.itemIndices, modifiers: [])
        }
        if pin.isCluster {
            view.setAccessibilityLabel(L10n.plural("%lld items", pin.itemIndices.count))
            var parts: [String] = []
            if isCurrent { parts.append(L10n.text("Current item")) }
            if selected > 0 { parts.append(L10n.plural("%lld selected", selected)) }
            view.setAccessibilityValue(parts.joined(separator: ", "))
        } else {
            view.setAccessibilityLabel(item.displayName)
            view.setAccessibilityValue(MediaTileAccessibility.value(for: item, isCurrent: isCurrent, isSelected: selected > 0))
        }
        view.setAccessibilitySelected(isCurrent || selected > 0)
        view.setAccessibilityCustomActions(accessibilityActions(for: pin))
    }

    private func isCurrent(_ pin: PhotoPin) -> Bool {
        guard shown.currentIndex >= 0, let points else { return false }
        if !pin.isCluster { return pin.itemIndices[0] == shown.currentIndex }
        guard let level, let current = points.point(forItem: shown.currentIndex),
              let first = points.point(forItem: pin.itemIndices[0]) else { return false }
        return level.clusterByPoint[current] == level.clusterByPoint[first]
    }

    private func renderPins() {
        for pin in pins.values { (mapView.view(for: pin) as? PhotoPinView)?.render() }
        updateAreaOverlay()
    }

    // MARK: - Clicks and menus

    private func pinView(at point: CGPoint) -> PhotoPinView? {
        // The topmost pin wins where a selected one overlaps a neighbour.
        pins.values.compactMap { mapView.view(for: $0) as? PhotoPinView }
            .filter { $0.window != nil && $0.convert($0.bounds, to: view).insetBy(dx: -4, dy: -4).contains(point) }
            .max { $0.zPriority.rawValue < $1.zPriority.rawValue }
    }

    /// The map itself, not MapKit's zoom buttons or legal link.
    private func isGround(at point: CGPoint) -> Bool {
        guard let hit = mapView.hitTest(view.convert(point, to: mapView.superview)) else { return false }
        return hit === mapView || pins.values.contains { mapView.view(for: $0)?.isDescendant(of: hit) == true }
    }

    private func click(at point: CGPoint, count: Int, modifiers: NSEvent.ModifierFlags) {
        guard let store else { return }
        guard let pin = pinView(at: point)?.annotation as? PhotoPin else {
            if count == 1, modifiers.isDisjoint(with: [.command, .shift]), isGround(at: point) { store.clearSelection() }
            return
        }
        if count == 1 {
            store.selectOnMap(pin.itemIndices, modifiers: modifiers)
        } else if modifiers.isDisjoint(with: [.command, .shift]) {
            open(pin)
        }
    }

    /// A photo opens in Gallery. A group comes apart, or opens in Gallery when
    /// its photos share one spot.
    private func open(_ pin: PhotoPin) {
        guard let store else { return }
        if !pin.isCluster {
            store.openInGalleryFromMap(pin.itemIndices[0])
        } else if canSeparate(pin) {
            zoom(to: pin)
        } else {
            let current = isCurrent(pin) ? shown.currentIndex : pin.itemIndices[0]
            store.openInGalleryFromMap(current)
        }
    }

    private func bounds(of pin: PhotoPin) -> WorldRect? {
        guard let points else { return nil }
        return WorldRect.fitting(pin.itemIndices.compactMap { points.point(forItem: $0) }.map { points.points[$0] })
    }

    private func canSeparate(_ pin: PhotoPin) -> Bool {
        guard let bounds = bounds(of: pin) else { return false }
        // About two meters: closer than that MapKit cannot zoom usefully.
        return max(bounds.width, bounds.height) > 5e-8
    }

    private func zoom(to pin: PhotoPin) {
        guard let bounds = bounds(of: pin) else { return }
        // A tight group may need more than the usual closest fit.
        let width = max(bounds.width, bounds.height * Double(view.bounds.width / max(view.bounds.height, 1)), 1e-7)
        let height = width * Double(view.bounds.height / max(view.bounds.width, 1))
        let target = WorldRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        mapView.setVisibleMapRect(MKMapRect(target), edgePadding: fitInsets, animated: !reduceMotion)
    }

    private struct PinAction {
        let title: String
        var isEnabled = true
        var startsGroup = false
        let run: () -> Void
    }

    /// One list for the context menu and for VoiceOver's actions.
    private func actions(for pin: PhotoPin) -> [PinAction] {
        guard let store else { return [] }
        let isSelected = Set(pin.itemIndices).isSubset(of: store.selectedIndices)
        var actions: [PinAction] = []
        if pin.isCluster, canSeparate(pin) {
            actions.append(PinAction(title: L10n.text("Zoom In")) { [weak self] in self?.zoom(to: pin) })
        } else {
            actions.append(PinAction(title: L10n.text("Show in Gallery")) { [weak self] in
                guard let self else { return }
                self.store?.openInGalleryFromMap(self.isCurrent(pin) ? self.shown.currentIndex : pin.itemIndices[0])
            })
        }
        actions.append(PinAction(title: isSelected ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")) {
            store.selectOnMap(pin.itemIndices, modifiers: .command)
        })
        if pin.isCluster {
            actions.append(PinAction(title: L10n.text("Show Only This Area")) { [weak self] in
                guard let self, let bounds = self.bounds(of: pin) else { return }
                // Rounding must not lose the photos on the edge.
                self.store?.showOnly(GeoArea(bounds.insetBy(dx: -1e-9, dy: -1e-9)))
            })
        }
        for (offset, action) in MediaTileAccessibility.RatingAction.allCases.enumerated() {
            actions.append(PinAction(title: L10n.label(action.rawValue), isEnabled: store.canRate, startsGroup: offset == 0) {
                if pin.isCluster {
                    store.selectOnMap(pin.itemIndices, modifiers: [])
                    store.rate(action.rating)
                } else {
                    store.rate(action.rating, at: pin.itemIndices[0])
                }
            })
        }
        return actions
    }

    private func menu(for pin: PhotoPin) -> NSMenu? {
        guard store?.isFileOperationRunning == false else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions(for: pin) {
            if action.startsGroup { menu.addItem(.separator()) }
            let item = MapMenuItem(title: action.title, run: action.run)
            item.isEnabled = action.isEnabled
            menu.addItem(item)
        }
        return menu
    }

    private func accessibilityActions(for pin: PhotoPin) -> [NSAccessibilityCustomAction] {
        actions(for: pin).filter(\.isEnabled).map { action in
            NSAccessibilityCustomAction(name: action.title) { action.run(); return true }
        }
    }

    // MARK: - Area

    /// The visible part of the map, for "Show Only This Area".
    var visibleArea: GeoArea { GeoArea(visibleRect) }

    private func chooseArea(_ rect: CGRect) {
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)]
            .map { MKMapPoint(mapView.convert($0, toCoordinateFrom: view)) }
        // Points past the date line come back on the other side of the world.
        let visible = visibleRect
        let xs = corners.map { visible.unwrappedX($0.x / MKMapRect.world.width) }
        let ys = corners.map { $0.y / MKMapRect.world.height }
        let area = WorldRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard area.width > 0, area.height > 0 else { return }
        store?.showOnly(GeoArea(area))
    }

    private func updateAreaOverlay() {
        if let areaOverlay { mapView.removeOverlay(areaOverlay) }
        areaOverlay = nil
        guard case .area(let area) = shown.place else { return }
        let rect = MKMapRect(area.worldRect)
        let polygon = MKPolygon(points: [
            MKMapPoint(x: rect.minX, y: rect.minY), MKMapPoint(x: rect.maxX, y: rect.minY),
            MKMapPoint(x: rect.maxX, y: rect.maxY), MKMapPoint(x: rect.minX, y: rect.maxY)], count: 4)
        areaOverlay = polygon
        mapView.addOverlay(polygon)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polygon = overlay as? MKPolygon else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolygonRenderer(polygon: polygon)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = NSColor(cgColor: NSColor.louppeAccentColor.cgColor) ?? .louppeAccentColor
            renderer.strokeColor = ink
            renderer.fillColor = ink.withAlphaComponent(0.08)
        }
        renderer.lineWidth = 2
        return renderer
    }

#if LOUPPE_TEST_SEAMS
    var pinsForTesting: [PhotoPin] { Array(pins.values) }
    var levelForTesting: MapClusterLevel? { level }
    func pinViewForTesting(_ pin: PhotoPin) -> PhotoPinView? { mapView.view(for: pin) as? PhotoPinView }
    func chooseAreaForTesting(_ rect: CGRect) { chooseArea(rect) }
    func menuForTesting(_ pin: PhotoPin) -> NSMenu? { menu(for: pin) }
    func clickForTesting(_ pin: PhotoPin, count: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        guard let pinView = pinViewForTesting(pin) else { return }
        click(at: pinView.convert(CGPoint(x: pinView.bounds.midX, y: pinView.bounds.midY), to: view), count: count, modifiers: modifiers)
    }
#endif
}

private final class MapMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func choose() { run() }
}

extension WorldRect {
    init(_ rect: MKMapRect) {
        self.init(x: rect.minX / MKMapRect.world.width, y: rect.minY / MKMapRect.world.height,
                  width: rect.width / MKMapRect.world.width, height: rect.height / MKMapRect.world.height)
    }

    func covers(_ other: WorldRect) -> Bool {
        other.x >= x && other.y >= y && other.x + other.width <= x + width && other.y + other.height <= y + height
    }
}

extension MKMapRect {
    init(_ rect: WorldRect) {
        self.init(x: rect.x * MKMapRect.world.width, y: rect.y * MKMapRect.world.height,
                  width: rect.width * MKMapRect.world.width, height: rect.height * MKMapRect.world.height)
    }
}

/// The map with a clear layer above it that takes only ⇧-drags. Everything
/// else reaches MapKit, so panning works from on top of a pin too. Clicks are
/// read on their way there: MapKit's click recognizers hold on for the
/// double-click interval, and any recognizer beside them loses a quick click
/// on a second pin.
final class MapCanvasView: NSView {
    let mapView = MKMapView()
    private let areaView = MapAreaView()
    var onLayout: (() -> Void)?
    var onClick: ((CGPoint, Int, NSEvent.ModifierFlags) -> Void)?
    var onArea: ((CGRect) -> Void)? {
        get { areaView.onArea }
        set { areaView.onArea = newValue }
    }
    var isPin: ((CGPoint) -> Bool)?
    private var monitor: Any?
    private var press: (point: CGPoint, isTaken: Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = configuration
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsCompass = false
        mapView.showsZoomControls = true
        for subview in [mapView, areaView] as [NSView] {
            subview.frame = bounds
            subview.autoresizingMask = [.width, .height]
            addSubview(subview)
        }
        areaView.onClick = { [weak self] point, modifiers in self?.onClick?(point, 1, modifiers) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        press = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.passes(event) ?? true } ? event : nil
        }
    }

    /// False keeps the event from MapKit: the second click on a pin opens it
    /// and must not zoom the map one step as well.
    private func passes(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return true }
        let point = convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            press = nil
            guard let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                  hit.isDescendant(of: mapView) else { return true }
            let isTaken = event.clickCount == 2 && isPin?(point) ?? false
            press = (point, isTaken)
            return !isTaken
        case .leftMouseDragged:
            guard let press else { return true }
            if !press.isTaken, hypot(point.x - press.point.x, point.y - press.point.y) > 3 { self.press = nil }
            return !press.isTaken
        default:
            guard let press else { return true }
            self.press = nil
            onClick?(press.point, event.clickCount, event.modifierFlags)
            return !press.isTaken
        }
    }
}

/// Draws the ⇧-drag rectangle. Without ⇧ it is not there for the pointer.
private final class MapAreaView: NSView {
    var onArea: ((CGRect) -> Void)?
    var onClick: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
    private var start: CGPoint?
    private let shape = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.isHidden = true
        shape.lineWidth = 2
        layer?.addSublayer(shape)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, start != nil || event.modifierFlags.contains(.shift),
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let rect = rect(to: event), max(rect.width, rect.height) > 4 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            shape.strokeColor = NSColor.louppeAccentColor.cgColor
            shape.fillColor = NSColor.louppeAccentColor.withAlphaComponent(0.12).cgColor
        }
        shape.frame = bounds
        shape.path = CGPath(rect: rect, transform: nil)
        shape.isHidden = false
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            shape.isHidden = true
        }
        guard let rect = rect(to: event) else { return }
        if min(rect.width, rect.height) > 8 {
            onArea?(rect)
        } else if max(rect.width, rect.height) <= 4 {
            onClick?(convert(event.locationInWindow, from: nil), event.modifierFlags)
        }
    }

    private func rect(to event: NSEvent) -> CGRect? {
        guard let start else { return nil }
        let end = convert(event.locationInWindow, from: nil)
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(bounds)
    }
}
