import MapKit
import SwiftUI

/// A small map of all trips, and under it every trip, the newest first under its year.
struct TripsScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.horizontalSizeClass) private var widthClass
    let room: Namespace.ID
    let open: (Source) -> Void
    let expand: () -> Void
    @State private var width: CGFloat = 0
    /// The page has come in and stands still.
    @State private var isHere = false

    private struct Year: Identifiable { let id: Int; var trips: [Source] }

    private var years: [Year] {
        model.trips.reduce(into: []) { years, trip in
            guard case .trip(let days) = trip.kind else { return }
            let year = Calendar.current.component(.year, from: days.start)
            if years.last?.id == year { years[years.count - 1].trips.append(trip) } else { years.append(Year(id: year, trips: [trip])) }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if model.trips.contains(where: { $0.place != nil }) { map }
                ForEach(years) { year in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(String(year.id)).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        TripRows(trips: year.trips, columns: HomeCount.columns(in: width, atLeast: 320, spacing: 20), open: open)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .scenePadding(.horizontal).padding(.vertical, 12)
        }
        .overlay { if model.trips.isEmpty { ContentUnavailableView("No Trips", systemImage: "suitcase") } }
        .background { Arrival { isHere = true } }
        .navigationTitle("Trips")
    }

    /// Any touch meant for the map opens the large one. Up and down still scrolls the page. The pins come together,
    /// or the map would move with each. Making the first map takes so long that the title and the way back came half a
    /// second after the page, so it is made once the page is here.
    private var map: some View {
        ZStack {
            Color(uiColor: .secondarySystemFill)
            if isHere { TripsMap(trips: model.isWhole ? model.trips : [], isSmall: true) { _ in }.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: isHere)
        .allowsHitTesting(false).accessibilityHidden(true)
        .frame(height: widthClass == .regular ? 320 : 230)
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .contentShape(.rect(cornerRadius: 20, style: .continuous))
        .pointed(.rect(cornerRadius: 20, style: .continuous))
        .matchedTransitionSource(id: Page.map, in: room)
        .onTapGesture(perform: expand)
        .reached(open: expand)
        .simultaneousGesture(MagnifyGesture().onChanged { _ in expand() })
        .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { if abs($0.translation.width) > 2 * abs($0.translation.height) { expand() } })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map of trips").accessibilityAddTraits(.isButton).accessibilityAction(.default, expand)
        .accessibilityIdentifier("map")
    }
}

/// Tells when the page it lies in has come in, which SwiftUI itself doesn't say.
private struct Arrival: UIViewControllerRepresentable {
    let arrived: () -> Void

    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        (host.arrived, host.view.isUserInteractionEnabled) = (arrived, false)
        return host
    }
    func updateUIViewController(_ host: Host, context: Context) {}

    final class Host: UIViewController {
        var arrived: () -> Void = {}

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            arrived()
        }
    }
}

/// The whole screen for the map, with nothing but the way back. A pin opens its trip.
struct TripsMapScreen: View {
    @Environment(LouppeModel.self) private var model
    let open: (Source) -> Void
    /// Trips to the same place, from one pin.
    @State private var together: Together?

    private struct Together: Identifiable { let id = UUID(); let trips: [Source] }

    var body: some View {
        TripsMap(trips: model.isWhole ? model.trips : []) { trips in if trips.count == 1 { show(trips[0]) } else { together = Together(trips: trips) } }
            .ignoresSafeArea()
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $together) { here in
                NavigationStack {
                    ScrollView {
                        VStack(spacing: 14) {
                            ForEach(here.trips) { trip in
                                Button { together = nil; show(trip) } label: { TripCard(source: trip, picks: model.tripPicks[trip.id] ?? 0) }.buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                    .navigationTitle("\(here.trips.count) Trips").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { together = nil }.keyboardShortcut(.cancelAction) } }
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .presentationDetents([.medium, .large])
            }
    }

    /// A pin may have been made before photos came or went.
    private func show(_ trip: Source) { if let now = model.trips.first(where: { $0.id == trip.id }) { open(now) } }
}

/// Apple's map with a picture of each trip. Its tiles come from Apple over the network, and nothing but the
/// part of the map in view is asked for. SwiftUI's own map can't gather pins that lie on each other.
private struct TripsMap: UIViewRepresentable {
    let trips: [Source]
    /// The map on top of the list, which shows all of them and stands still.
    var isSmall = false
    /// One trip, or several to the same place.
    let choose: ([Source]) -> Void

    final class Pin: NSObject, MKAnnotation {
        let trip: Source
        let coordinate: CLLocationCoordinate2D
        var title: String? { trip.title }

        init(_ trip: Source, _ place: Coordinate) {
            (self.trip, coordinate) = (trip, CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(isSmall: isSmall) }

    func makeUIView(context: Context) -> MKMapView {
        let map = Map()
        map.delegate = context.coordinator
        map.preferredConfiguration = { let look = MKStandardMapConfiguration(emphasisStyle: .muted); look.pointOfInterestFilter = .excludingAll; return look }()
        map.isPitchEnabled = false
        map.register(PinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        map.register(PinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.choose = choose
        let old = map.annotations.compactMap { $0 as? Pin }
        let pins = trips.compactMap { trip in trip.place.map { Pin(trip, $0) } }
        guard Set(old.map(\.trip)) != Set(pins.map(\.trip)) else { return }
        map.removeAnnotations(old)
        map.addAnnotations(pins)
        if old.isEmpty || isSmall { context.coordinator.showAll(on: map) }
    }

    /// Before it has a size, a map can't be told what to show. The small one shows all trips again when it
    /// gets another shape, as when the iPad is turned.
    private final class Map: MKMapView {
        private var fitted: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != fitted, !bounds.isEmpty, let coordinator = delegate as? Coordinator, coordinator.isSmall || fitted == .zero else { return }
            fitted = bounds.size
            coordinator.showAll(on: self)
        }
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var choose: ([Source]) -> Void = { _ in }
        let isSmall: Bool

        init(isSmall: Bool) { self.isSmall = isSmall }

        /// All trips, or where most of them are: Apple's map shows about half of the world at most.
        func showAll(on map: MKMapView) {
            guard !map.bounds.isEmpty else { return }
            let pins = trips(on: map)
            show(pins, on: map, animated: false)
            let edges = edges, scale = map.visibleMapRect.width / map.bounds.width
            let room = MKMapSize(width: (map.bounds.width - edges.left - edges.right) * scale, height: (map.bounds.height - edges.top - edges.bottom) * scale)
            func near(_ pin: Pin) -> [Pin] {
                let middle = MKMapPoint(pin.coordinate), area = MKMapRect(x: middle.x - room.width / 2, y: middle.y - room.height / 2, width: room.width, height: room.height)
                return pins.filter { area.contains(MKMapPoint($0.coordinate)) }
            }
            let places = pins.map { MKMapPoint($0.coordinate) }, xs = places.map(\.x), ys = places.map(\.y)
            guard let west = xs.min(), let east = xs.max(), let north = ys.min(), let south = ys.max(), east - west > room.width * 1.01 || south - north > room.height * 1.01 else { return }
            var most: [Pin] = []
            for pin in pins { let these = near(pin); if these.count > most.count { most = these } }
            show(most, on: map, animated: false)
        }

        /// The newest first.
        private func trips(on map: MKMapView) -> [Pin] { map.annotations.compactMap { $0 as? Pin }.sorted { $0.trip.photos[0].date > $1.trip.photos[0].date } }

        /// Apple’s name and “Legal” stay free at the bottom of the small one.
        private var edges: UIEdgeInsets { isSmall ? UIEdgeInsets(top: 34, left: 44, bottom: 78, right: 44) : UIEdgeInsets(top: 150, left: 50, bottom: 90, right: 50) }

        /// Never closer than `across` meters, or a single trip would show a street.
        func show(_ pins: [any MKAnnotation], on map: MKMapView, across: Double? = nil, animated: Bool) {
            guard !pins.isEmpty else { return }
            let around = pins.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint($1.coordinate), size: MKMapSize(width: 0, height: 0))) }
            let least = (across ?? (isSmall ? 1_000_000 : 150_000)) * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: around.midX, y: around.midY).coordinate.latitude)
            let area = around.insetBy(dx: min(0, (around.width - least) / 2), dy: min(0, (around.height - least) / 2))
            map.setVisibleMapRect(area, edgePadding: edges, animated: animated)
        }

        func mapView(_ map: MKMapView, didSelect annotation: any MKAnnotation) {
            map.deselectAnnotation(annotation, animated: false)
            if let pin = annotation as? Pin { return choose([pin.trip]) }
            guard let cluster = annotation as? MKClusterAnnotation else { return }
            let pins = cluster.memberAnnotations.compactMap { $0 as? Pin }, first = MKMapPoint(cluster.coordinate)
            // Pins this near to each other would not come apart on any map that still shows a region.
            if pins.allSatisfy({ MKMapPoint($0.coordinate).distance(to: first) < 20_000 }) {
                choose(pins.map(\.trip).sorted { $0.photos[0].date > $1.photos[0].date })
            } else {
                show(pins, on: map, across: 20_000, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    /// A picture of the trip over its name. Several that lie on each other show the newest one and their number.
    final class PinView: MKAnnotationView {
        private static let side: CGFloat = 56
        private let picture = UIImageView(), name = PaddedLabel(), number = PaddedLabel()
        private var shown: String?

        override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            frame = CGRect(x: 0, y: 0, width: 96, height: Self.side + 22)
            // The middle of the picture stands on the place.
            centerOffset = CGPoint(x: 0, y: 11)
            picture.frame = CGRect(x: (bounds.width - Self.side) / 2, y: 0, width: Self.side, height: Self.side)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.backgroundColor = .secondarySystemFill
            picture.layer.cornerRadius = 12
            picture.layer.cornerCurve = .continuous
            picture.layer.borderWidth = 2
            picture.layer.borderColor = UIColor.white.cgColor
            for (label, color, ink) in [(name, UIColor.systemBackground.withAlphaComponent(0.85), UIColor.label), (number, .louppeFilledAccent, .white)] {
                label.font = .systemFont(ofSize: 11, weight: .semibold)
                label.textAlignment = .center
                label.backgroundColor = color
                label.textColor = ink
                label.clipsToBounds = true
            }
            for view in [picture, name, number] { addSubview(view) }
            gather()
            layer.shadowOpacity = 0.25
            layer.shadowRadius = 3
            layer.shadowOffset = CGSize(width: 0, height: 1)
            collisionMode = .rectangle
            isAccessibilityElement = true
            accessibilityTraits = .button
            addInteraction(UIPointerInteraction())
        }

        required init?(coder: NSCoder) { fatalError() }

        /// The map asks for this before the view is on it, so later is too late.
        override var annotation: (any MKAnnotation)? {
            didSet { gather() }
        }

        private func gather() {
            clusteringIdentifier = annotation is Pin ? "trip" : nil
            displayPriority = .required
        }

        override func prepareForReuse() { super.prepareForReuse(); picture.image = nil; shown = nil }

        override func prepareForDisplay() {
            super.prepareForDisplay()
            let pins = (annotation as? MKClusterAnnotation)?.memberAnnotations.compactMap { $0 as? Pin } ?? [annotation as? Pin].compactMap { $0 }
            guard let newest = pins.max(by: { $0.trip.photos[0].date < $1.trip.photos[0].date })?.trip else { return }
            let titles = Set(pins.map(\.trip.title))
            name.text = titles.count == 1 ? newest.title : "\(newest.title) +\(titles.count - 1)"
            let size = name.sizeThatFits(CGSize(width: bounds.width, height: 18)), width = min(bounds.width, size.width)
            name.frame = CGRect(x: (bounds.width - width) / 2, y: Self.side + 4, width: width, height: 18)
            name.layer.cornerRadius = 9
            number.isHidden = pins.count == 1
            number.text = "\(pins.count)"
            let badge = max(20, number.sizeThatFits(.zero).width)
            number.frame = CGRect(x: picture.frame.maxX - badge + 8, y: -6, width: badge, height: 20)
            number.layer.cornerRadius = 10
            accessibilityLabel = pins.count == 1 ? "\(newest.title), \(newest.dates)" : "\(pins.count) trips, \(titles.sorted().formatted(.list(type: .and)))"
            guard let cover = LouppeModel.covers(newest.photos).first?.id, cover != shown else { return }
            shown = cover
            ImageLoader.shared.load(cover, .tile(200)) { [weak self] image in if self?.shown == cover { self?.picture.image = image } }
        }
    }

    private final class PaddedLabel: UILabel {
        override func drawText(in rect: CGRect) { super.drawText(in: rect.insetBy(dx: 6, dy: 0)) }
        override func sizeThatFits(_ size: CGSize) -> CGSize { let own = super.sizeThatFits(size); return CGSize(width: own.width + 13, height: own.height) }
    }
}
