import AppKit
import MapKit
import SwiftUI

/// Owns the MapKit view behind the map review view: pins, the fitted region,
/// clicks and the area rectangle. Grouping runs off the main thread for the
/// whole world at once, so moving the map only picks from a finished level.
@MainActor
final class MapCanvas: NSObject, MKMapViewDelegate, PhotoPinActions {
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
    /// The pins by their group in `level`, so a mark finds its pin at once.
    private var pinByCluster: [Int: PhotoPin] = [:]
    /// Each point's decision when its pin was last drawn.
    private var decisions: [PinDecision] = []
    /// The part of the world that `pins` covers.
    private var coveredRect: WorldRect?
    /// Where a running move will stop, and by when. Keys pressed meanwhile are
    /// judged there: the next photo is already coming into view.
    private var destination: (rect: WorldRect, end: ContinuousClock.Instant)?
    private var hasFitted = false
    private var needsFit = false
    private var shown = Shown()
    private var areaOverlay: MKPolygon?
    private let paperOverlay = MKPolygon(points: [
        MKMapPoint(x: 0, y: 0), MKMapPoint(x: MKMapRect.world.maxX, y: 0),
        MKMapPoint(x: MKMapRect.world.maxX, y: MKMapRect.world.maxY), MKMapPoint(x: 0, y: MKMapRect.world.maxY)], count: 4)
    private var isRightToLeft = false
    private var reduceMotion = false
    private var observers: [NSObjectProtocol] = []

    /// The last store values drawn, so unrelated store changes cost nothing.
    private struct Shown: Equatable {
        var currentIndex = -1
        var selection: Set<Int> = []
        var place: PlaceFilter?
        var isRightToLeft = false
    }

    private enum PinDecision: UInt8 {
        case open, yes, no

        init(_ item: PhotoItem) {
            switch item.ratingState {
            case .yes: self = .yes
            case .no: self = .no
            // A pair with two answers still needs one.
            case .undecided, .mixed: self = .open
            }
        }
    }

    /// Pins outside the window are prepared up to this many in all. Every
    /// group inside the window has a pin whatever its size.
    static let maximumPins = 600
    /// Closest automatic zoom: about 1.5 km across at the equator.
    private static let minimumFitWidth = 1.5 / 40_075
    /// Room for a whole pin above its spot, the controls below and a notice above.
    private var pinInsets: NSEdgeInsets {
        let notices = (state?.isOffline == true ? 1.0 : 0) + (store?.unlocatedTargets.isEmpty == false ? 1 : 0)
        return NSEdgeInsets(top: 76 + 44 * notices, left: 40, bottom: 60, right: 40)
    }
    private var fitInsets: NSEdgeInsets {
        NSEdgeInsets(top: pinInsets.top + 12, left: 52, bottom: 76, right: 52)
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
        view.isControl = { [weak self] point in self?.isControl(at: point) ?? false }
        view.onTakeover = { [weak self] in self?.destination = nil }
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
        updatePaperOverlay()
        view.onAppearance = { [weak self] in self?.updatePaperOverlay() }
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
                      place: store.filter.place, isRightToLeft: isRightToLeft)
        if pointsVersion != state.pointsVersion {
            pointsVersion = state.pointsVersion
            setPoints(points, generation: state.pointsGeneration)
        } else {
            let marked = state.takeMarkedItems()
            if marked.isEmpty, shown == previous { return }
            updatePins(marked: marked, previous: previous)
        }
        if shown.place != previous.place { updateAreaOverlay() }
        if shown.currentIndex != previous.currentIndex { follow(shown.currentIndex) }
    }

    private var pointsVersion: UInt64 = 0

    private func setPoints(_ points: MapPointSet, generation: UInt64) {
        levelTask?.cancel()
        levelTask = nil
        levelTaskStep = nil
        levels = [:]
        level = nil
        pinByCluster = [:]
        self.points = points
        // The one full read of the decisions; marks arrive one by one later.
        _ = state?.takeMarkedItems()
        let items = store?.items ?? []
        decisions = points.itemIndices.map { items.indices.contains($0) ? PinDecision(items[$0]) : .open }
        if pointsGeneration != generation {
            // New items: old pins would name the wrong photos.
            pointsGeneration = generation
            removeAllPins()
        }
        // The position belongs to the photographer. Fit only the first time,
        // or when nothing that is left would be on screen.
        if points.bounds != nil, !hasFitted || !points.points.contains(where: restingRect.contains) {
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
        move(to: target, insets: insets, animated: animated)
    }

    private func move(to rect: WorldRect, insets: NSEdgeInsets = NSEdgeInsetsZero, animated: Bool = true) {
        let target = Self.inWorld(WorldRect(mapView.mapRectThatFits(MKMapRect(rect), edgePadding: insets)))
        let animated = animated && !reduceMotion
        // Inside this call MapKit reports the end of the move before.
        mapView.setVisibleMapRect(MKMapRect(target), animated: animated)
        // A glide takes one second. In a window nobody can see it never ends.
        destination = animated ? (target, .now + .milliseconds(1_200)) : nil
    }

    private var restingRect: WorldRect {
        guard let destination, destination.end > .now else { return visibleRect }
        return destination.rect
    }

    /// MapKit stops at the top and bottom of the world.
    private static func inWorld(_ rect: WorldRect) -> WorldRect {
        WorldRect(x: rect.x, y: max(min(rect.y, 0.998 - rect.height), 0.002), width: rect.width, height: rect.height)
    }

    /// ⌘+ and ⌘−, around the middle of the map.
    func zoom(larger: Bool) {
        let visible = restingRect
        let scale = larger ? 0.5 : 2
        guard visible.width * scale > 1e-7, larger || visible.width < 1 else { return }
        move(to: visible.insetBy(dx: visible.width * (1 - scale) / 2, dy: visible.height * (1 - scale) / 2))
    }

    /// Moves only when the item's pin is off screen or under the edge, and
    /// keeps the zoom.
    func follow(_ index: Int) {
        let visible = restingRect
        guard !needsFit, let spot = spot(ofItem: index, in: visible), !shows(spot, in: visible) else { return }
        let x = visible.unwrappedX(spot.x)
        let distance = max(abs(x - visible.midX) / visible.width, abs(spot.y - visible.midY) / visible.height)
        let centered = WorldRect(x: x - visible.width / 2, y: spot.y - visible.height / 2, width: visible.width, height: visible.height)
        // Near a pole only a closer look brings the pin clear of the edge.
        var target = centered
        for _ in 0..<7 where !shows(spot, in: Self.inWorld(target)) {
            target = target.insetBy(dx: target.width / 4, dy: target.height / 4)
        }
        if !shows(spot, in: Self.inWorld(target)) { target = centered }
        // A long flight loads a trail of tiles nobody looks at.
        move(to: target, animated: distance < 4)
    }

    /// The item's pin exists and stands whole and clear of the controls where
    /// the map is, or will stop.
    func isInView(_ index: Int) -> Bool {
        guard view.window != nil, !needsFit, level != nil, pointsGeneration == store?.itemsGeneration,
              let spot = spot(ofItem: index, in: restingRect) else { return false }
        return shows(spot, in: restingRect)
    }

    /// Where the item's pin points: a group's pin stands apart from its photos.
    private func spot(ofItem index: Int, in rect: WorldRect) -> WorldPoint? {
        guard let points, let point = points.point(forItem: index) else { return nil }
        guard let level = levels[step(in: rect)] ?? level else { return points.points[point] }
        return level.clusters[Int(level.clusterByPoint[point])].center
    }

    /// Always true for every pin after a fit.
    private func shows(_ spot: WorldPoint, in rect: WorldRect) -> Bool {
        let size = view.bounds.size, insets = pinInsets
        let across = (rect.unwrappedX(spot.x) - rect.x) / rect.width * size.width, down = (spot.y - rect.y) / rect.height * size.height
        return across >= insets.left && across <= size.width - insets.right
            && down >= insets.top && down <= size.height - insets.bottom
    }

    // MARK: - Pins

    var visibleRect: WorldRect { WorldRect(mapView.visibleMapRect) }

    private func step(in rect: WorldRect) -> Int {
        MapClusterLevel.step(pointsPerWorld: rect.width > 0 ? Double(mapView.bounds.width) / rect.width : 0)
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { reload() }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        destination = nil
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
        let step = step(in: visibleRect)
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
        let (clusters, covered) = clustersToShow(in: next)
        coveredRect = covered
        let zoomsIn = previous.map { next.step > $0.step } ?? false
        var wanted: [PhotoPin.Key: PhotoPin] = [:]
        var added: [PhotoPin] = []
        pinByCluster = [:]
        for index in clusters {
            let members = next.members(of: index)
            let key = PhotoPin.Key(members: members.map { points.itemIndices[Int($0)] })
            let pin: PhotoPin
            if let existing = pins[key] {
                // Rounding may move the group's average by less than a pixel.
                pin = existing
                pin.origin = nil
            } else {
                pin = PhotoPin(key: key, center: next.clusters[index].center)
                if zoomsIn, let previous, let first = members.first {
                    pin.origin = previous.clusters[Int(previous.clusterByPoint[Int(first)])].center
                }
                added.append(pin)
            }
            pin.yes = 0
            pin.no = 0
            pin.selected = 0
            for point in members {
                switch decisions[Int(point)] {
                case .open: break
                case .yes: pin.yes += 1
                case .no: pin.no += 1
                }
            }
            wanted[key] = pin
            pinByCluster[index] = pin
        }
        // One pass over the selection, not over every pin's members.
        for item in shown.selection { pin(forItem: item)?.selected += 1 }
        let removed = pins.filter { wanted[$0.key] !== $0.value }.map(\.value)
        pins = wanted
        mapView.removeAnnotations(removed)
        mapView.addAnnotations(added)
        for pin in wanted.values { draw(pin) }
        updateHasItemsInView()
    }

    /// Every group in the window, and as much around it as the limit allows,
    /// so a short pan finds its pins ready.
    private func clustersToShow(in level: MapClusterLevel) -> (clusters: [Int], covered: WorldRect) {
        let visible = visibleRect, size = view.bounds.size
        // A pin reaches this far into the window from a spot outside it.
        let reach = Double(PhotoPinView.side + PhotoPinView.pointerHeight + 20)
        let reachX = reach / Double(max(size.width, 1)), reachY = reach / Double(max(size.height, 1))
        func clusters(margin: Double) -> (clusters: [Int], covered: WorldRect) {
            let covered = visible.insetBy(dx: -visible.width * max(margin, reachX), dy: -visible.height * max(margin, reachY))
            return (level.clusters.indices.filter { covered.contains(level.clusters[$0].center) }, covered)
        }
        for margin in [0.3, 0.15] {
            let wide = clusters(margin: margin)
            if wide.clusters.count <= Self.maximumPins { return wide }
        }
        return clusters(margin: 0)
    }

    private func removeAllPins() {
        mapView.removeAnnotations(Array(pins.values))
        pins = [:]
        pinByCluster = [:]
        coveredRect = nil
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let pin = annotation as? PhotoPin else { return nil }
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: PhotoPinView.reuseIdentifier, for: pin)
        if let view = view as? PhotoPinView {
            view.actions = self
            configure(view, pin: pin)
        }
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

    /// The pin that holds an item, if it is on the map near the window.
    private func pin(forItem index: Int) -> PhotoPin? {
        guard let level, let point = points?.point(forItem: index) else { return nil }
        return pinByCluster[Int(level.clusterByPoint[point])]
    }

    /// Redraws only the pins that a mark, the selection or the current photo
    /// touched, so a mark costs the same with ten pins and with a thousand.
    private func updatePins(marked: [Int], previous: Shown) {
        guard let points, let items = store?.items else { return }
        var changed: Set<PhotoPin> = []
        for item in marked {
            guard let point = points.point(forItem: item), items.indices.contains(item) else { continue }
            let old = decisions[point], new = PinDecision(items[item])
            decisions[point] = new
            guard let pin = pin(forItem: item) else { continue }
            changed.insert(pin)
            if old == .yes { pin.yes -= 1 } else if old == .no { pin.no -= 1 }
            if new == .yes { pin.yes += 1 } else if new == .no { pin.no += 1 }
        }
        if shown.selection != previous.selection {
            for item in previous.selection where !shown.selection.contains(item) {
                if let pin = pin(forItem: item) { pin.selected -= 1; changed.insert(pin) }
            }
            for item in shown.selection where !previous.selection.contains(item) {
                if let pin = pin(forItem: item) { pin.selected += 1; changed.insert(pin) }
            }
        }
        if shown.currentIndex != previous.currentIndex {
            for item in [previous.currentIndex, shown.currentIndex] {
                if let pin = pin(forItem: item) { changed.insert(pin) }
            }
        }
        if shown.isRightToLeft != previous.isRightToLeft { changed.formUnion(pins.values) }
        for pin in changed { draw(pin) }
    }

    /// MapKit makes views only for pins near the window.
    private func draw(_ pin: PhotoPin) {
#if LOUPPE_TEST_SEAMS
        drawnPinsForTesting += 1
#endif
        if let view = mapView.view(for: pin) as? PhotoPinView { configure(view, pin: pin) }
    }

    private func configure(_ view: PhotoPinView, pin: PhotoPin) {
        guard let store, let first = pin.itemIndices.first else { return }
        let isCurrent = isCurrent(pin)
        // The current photo is its group's face, so stepping shows progress.
        let face = isCurrent ? shown.currentIndex : first
        guard store.items.indices.contains(face) else { return }
        let item = store.items[face]
        view.show(item, sourceAccess: store.mediaReadAccess)
        view.apply(PhotoPinAppearance(
            count: pin.itemIndices.count, yes: pin.isCluster ? pin.yes : 0, no: pin.isCluster ? pin.no : 0,
            isCurrent: isCurrent, isSelected: pin.selected > 0, isWhollySelected: pin.selected == pin.itemIndices.count,
            rating: pin.isCluster ? .undecided : item.rating, isRightToLeft: isRightToLeft))
    }

    private func isCurrent(_ pin: PhotoPin) -> Bool {
        shown.currentIndex >= 0 && self.pin(forItem: shown.currentIndex) === pin
    }

    private func renderPins() {
        for pin in pins.values { (mapView.view(for: pin) as? PhotoPinView)?.render() }
        updateAreaOverlay()
    }

    // MARK: - Clicks and menus

    private func pinView(at point: CGPoint) -> PhotoPinView? {
        guard !isControl(at: point) else { return nil }
        // The topmost pin wins where a selected one overlaps a neighbour.
        return pins.values.compactMap { mapView.view(for: $0) as? PhotoPinView }
            .filter { $0.window != nil && $0.convert($0.bounds, to: view).insetBy(dx: -4, dy: -4).contains(point) }
            .max { $0.zPriority.rawValue < $1.zPriority.rawValue }
    }

    /// MapKit's zoom buttons or legal link, which lie above the pins: neither
    /// the map itself, nor a pin, nor what holds the pins.
    private func isControl(at point: CGPoint) -> Bool {
        guard let hit = mapView.hitTest(view.convert(point, to: mapView.superview)), hit !== mapView else { return false }
        return !pins.values.contains {
            guard let pin = mapView.view(for: $0) else { return false }
            return pin.isDescendant(of: hit) || hit.isDescendant(of: pin)
        }
    }

    private func click(at point: CGPoint, count: Int, modifiers: NSEvent.ModifierFlags) {
        guard let store else { return }
        guard let pin = pinView(at: point)?.annotation as? PhotoPin else {
            if count == 1, modifiers.isDisjoint(with: [.command, .shift]), !isControl(at: point) { store.clearSelection() }
            return
        }
        if count == 1 {
            store.selectOnMap(presentItems(of: pin), modifiers: modifiers)
        } else if modifiers.isDisjoint(with: [.command, .shift]) {
            open(pin)
        }
    }

    /// The pin's photos that are still in the list. After a filter change a
    /// pin is a moment older than the list; after new items it names others.
    private func presentItems(of pin: PhotoPin) -> [Int] {
        guard let store, pointsGeneration == store.itemsGeneration else { return [] }
        return pin.itemIndices.filter { store.visiblePosition(ofItem: $0) != nil }
    }

    /// A photo opens in Gallery. A group comes apart, or opens in Gallery when
    /// its photos share one spot.
    private func open(_ pin: PhotoPin) {
        let indices = presentItems(of: pin)
        if canSeparate(indices) { zoom(to: indices) } else { openInGallery(indices) }
    }

    private func openInGallery(_ indices: [Int]) {
        guard let store, let first = indices.first else { return }
        store.openInGalleryFromMap(indices.contains(store.currentIndex) ? store.currentIndex : first)
    }

    private func bounds(of indices: [Int]) -> WorldRect? {
        guard let points else { return nil }
        return WorldRect.fitting(indices.compactMap { points.point(forItem: $0) }.map { points.points[$0] })
    }

    private func canSeparate(_ indices: [Int]) -> Bool {
        guard indices.count > 1, let bounds = bounds(of: indices) else { return false }
        // About two meters: closer than that MapKit cannot zoom usefully.
        return max(bounds.width, bounds.height) > 5e-8
    }

    private func zoom(to indices: [Int]) {
        guard let bounds = bounds(of: indices) else { return }
        // A tight group may need more than the usual closest fit.
        let width = max(bounds.width, bounds.height * Double(view.bounds.width / max(view.bounds.height, 1)), 1e-7)
        let height = width * Double(view.bounds.height / max(view.bounds.width, 1))
        let target = WorldRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        move(to: target, insets: fitInsets)
    }

    private struct PinAction {
        let title: String
        var isEnabled = true
        var startsGroup = false
        /// The whole selection, when the action covers more than this pin.
        var selection: [Int]?
        /// Gets the photos that are left when the action is chosen.
        let run: ([Int]) -> Void
    }

    /// One list for the context menu and for VoiceOver's actions, made when
    /// either is opened. Nothing here is prepared while photos are marked.
    private func actions(for pin: PhotoPin) -> [PinAction] {
        let indices = presentItems(of: pin)
        guard let store, !store.isFileOperationRunning, !indices.isEmpty else { return [] }
        let isSelected = store.selectedIndices.isSuperset(of: indices)
        var actions: [PinAction] = []
        if canSeparate(indices) {
            actions.append(PinAction(title: L10n.text("Zoom In")) { [weak self] in self?.zoom(to: $0) })
        } else {
            actions.append(PinAction(title: L10n.text("Show in Gallery")) { [weak self] in self?.openInGallery($0) })
        }
        if !store.isOnlyTheCurrentPhoto(indices) {
            actions.append(PinAction(title: isSelected ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")) {
                store.selectOnMap($0, modifiers: .command)
            })
        }
        if indices.count > 1 {
            actions.append(PinAction(title: L10n.text("Show Only This Area")) { [weak self] in
                guard let self, let bounds = self.bounds(of: $0) else { return }
                // Rounding must not lose the photos on the edge.
                self.store?.showOnly(GeoArea(bounds.insetBy(dx: -1e-9, dy: -1e-9)))
            })
        }
        // As in Grid, a mark on part of the selection covers all of it, and one
        // on any other pin covers that pin.
        let selection = isSelected ? store.selectedIndices.sorted() : nil
        for (offset, action) in MediaTileAccessibility.RatingAction.allCases.enumerated() {
            actions.append(PinAction(title: L10n.label(action.rawValue), isEnabled: store.canRate, startsGroup: offset == 0, selection: selection) {
                if selection == nil { store.selectOnMap($0, modifiers: []) }
                store.rate(action.rating, all: $0)
            })
        }
        // A filter, a rescan or a clean-up can run while a menu is open. As in
        // Grid, an action then reaches only the same photos that are still there.
        let items = store.items
        return actions.map { action in
            let members = action.selection ?? pin.itemIndices
            return PinAction(title: action.title, isEnabled: action.isEnabled, startsGroup: action.startsGroup, selection: action.selection) { [weak store] _ in
                guard let store, !store.isFileOperationRunning else { return }
                let left = members.filter {
                    store.items.indices.contains($0) && store.visiblePosition(ofItem: $0) != nil
                        && store.items[$0].contentRevision == items[$0].contentRevision
                }
                if !left.isEmpty { action.run(left) }
            }
        }
    }

    func menu(for pin: PhotoPin) -> NSMenu? {
        let actions = actions(for: pin)
        guard !actions.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            if action.startsGroup {
                menu.addItem(.separator())
                if let selection = action.selection { menu.addItem(.sectionHeader(title: L10n.plural("%lld selected", selection.count))) }
            }
            let item = MapMenuItem(title: action.title) { action.run([]) }
            item.isEnabled = action.isEnabled
            menu.addItem(item)
        }
        return menu
    }

    // MARK: - VoiceOver

    func press(_ pin: PhotoPin) { store?.selectOnMap(presentItems(of: pin), modifiers: []) }

    func accessibilityActions(for pin: PhotoPin) -> [NSAccessibilityCustomAction] {
        actions(for: pin).filter(\.isEnabled).map { action in
            let count = action.selection.map { L10n.plural("%lld selected", $0.count) }
            return NSAccessibilityCustomAction(name: [action.title, count].compactMap { $0 }.joined(separator: ", ")) { action.run([]); return true }
        }
    }

    private func onlyItem(of pin: PhotoPin) -> PhotoItem? {
        guard !pin.isCluster, let items = store?.items, let index = pin.itemIndices.first, items.indices.contains(index) else { return nil }
        return items[index]
    }

    func accessibilityName(of pin: PhotoPin) -> String {
        onlyItem(of: pin)?.displayName ?? L10n.plural("%lld items", pin.itemIndices.count)
    }

    func accessibilityState(of pin: PhotoPin) -> String {
        if let item = onlyItem(of: pin) {
            return MediaTileAccessibility.value(for: item, isCurrent: isCurrent(pin), isSelected: pin.selected > 0)
        }
        let open = pin.itemIndices.count - pin.yes - pin.no
        var parts = [L10n.text("\(L10n.number(pin.yes)) Yes, \(L10n.number(pin.no)) No, \(L10n.number(open)) Unmarked")]
        if isCurrent(pin) { parts.append(L10n.text("Current item")) }
        if pin.selected > 0 { parts.append(L10n.plural("%lld selected", pin.selected)) }
        return parts.joined(separator: ", ")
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

    /// How far the light map fades toward white. Its names stay as they are.
    static let paperOpacity = 0.35

    /// Even MapKit's muted light style is stronger than the pins' pictures. A
    /// thin white sheet under the names calms it; the dark style needs none.
    private func updatePaperOverlay() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let isShown = mapView.overlays.contains { $0 === paperOverlay }
        if isDark, isShown { mapView.removeOverlay(paperOverlay) }
        if !isDark, !isShown { mapView.insertOverlay(paperOverlay, at: 0, level: .aboveRoads) }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polygon = overlay as? MKPolygon else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolygonRenderer(polygon: polygon)
        if polygon === paperOverlay {
            renderer.fillColor = NSColor.white.withAlphaComponent(Self.paperOpacity)
            return renderer
        }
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
    /// Pins redrawn so far.
    private(set) var drawnPinsForTesting = 0
    func pinViewForTesting(_ pin: PhotoPin) -> PhotoPinView? { mapView.view(for: pin) as? PhotoPinView }
    /// On a busy Mac MapKit makes the views a moment before it places them.
    func isInPlaceForTesting(_ pin: PhotoPin) -> Bool {
        guard let pinView = pinViewForTesting(pin), pinView.window != nil, let superview = pinView.superview else { return false }
        return abs(mapView.convert(pin.coordinate, toPointTo: superview).x - pinView.frame.midX) < 1
    }
    var isMovingForTesting: Bool { destination.map { $0.end > .now } ?? false }
    func chooseAreaForTesting(_ rect: CGRect) { chooseArea(rect) }
    func menuForTesting(_ pin: PhotoPin) -> NSMenu? { menu(for: pin) }
    func clickForTesting(_ pin: PhotoPin, count: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        guard let pinView = pinViewForTesting(pin) else { return }
        click(at: pinView.convert(CGPoint(x: pinView.bounds.midX, y: pinView.bounds.midY), to: view), count: count, modifiers: modifiers)
    }
    func clickForTesting(at point: CGPoint, count: Int, modifiers: NSEvent.ModifierFlags) { click(at: point, count: count, modifiers: modifiers) }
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
    var isControl: ((CGPoint) -> Bool)? {
        get { areaView.isControl }
        set { areaView.isControl = newValue }
    }
    /// The person moves the map: whatever it was heading for no longer counts.
    var onTakeover: (() -> Void)?
    var onAppearance: (() -> Void)?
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        press = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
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
            if isControl?(point) ?? false { onTakeover?() }
            return !isTaken
        case .leftMouseDragged:
            guard let press else { return true }
            if !press.isTaken, hypot(point.x - press.point.x, point.y - press.point.y) > 3 {
                self.press = nil
                onTakeover?()
            }
            return !press.isTaken
        case .scrollWheel, .magnify, .smartMagnify:
            if bounds.contains(point) { onTakeover?() }
            return true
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
    var isControl: ((CGPoint) -> Bool)?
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
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type), start != nil || isControl?(point) != true else { return nil }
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
