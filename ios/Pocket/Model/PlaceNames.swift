import Foundation

/// Names for coordinates from a list inside the app, because Apple's geocoder needs the network.
/// Towns of 5,000 people and up, from GeoNames (CC BY 4.0).
struct PlaceNames: Sendable {
    struct Place: Sendable {
        let name: String
        let country: String
        let coordinate: Coordinate
        let population: Int
        var zone = ""
    }

    /// Sorted by latitude, so a lookup reads only a narrow band.
    private let places: [Place]

    init(places: [Place]) { self.places = places.sorted { $0.coordinate.latitude < $1.coordinate.latitude } }

    init(contentsOf url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        places = text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 6, let latitude = Double(parts[2]), let longitude = Double(parts[3]) else { return nil }
            return Place(name: String(parts[0]), country: String(parts[1]),
                         coordinate: Coordinate(latitude: latitude, longitude: longitude), population: Int(parts[4]) ?? 0, zone: String(parts[5]))
        }
    }

    static let bundled: PlaceNames = Bundle.main.url(forResource: "places", withExtension: "tsv")
        .flatMap { try? PlaceNames(contentsOf: $0) } ?? PlaceNames(places: [])

    /// The nearest town, with larger ones reaching further: a city's suburb should carry the city's name.
    func nearest(to coordinate: Coordinate) -> Place? {
        let band = 0.6
        var low = 0, high = places.count
        while low < high {
            let middle = (low + high) / 2
            if places[middle].coordinate.latitude < coordinate.latitude - band { low = middle + 1 } else { high = middle }
        }
        var best: (place: Place, score: Double)?
        while low < places.count, places[low].coordinate.latitude <= coordinate.latitude + band {
            let place = places[low]
            low += 1
            let distance = place.coordinate.distance(to: coordinate)
            guard distance < 60 else { continue }
            let score = distance - 4 * log10(Double(max(place.population, 1000)) / 1000)
            if best == nil || score < best!.score { best = (place, score) }
        }
        return best?.place
    }

    /// Fills in the time zone of every photo with a place, and of the ones taken within a day of it.
    func zoned(_ photos: [Photo]) -> [Photo] {
        struct Cell: Hashable { let latitude, longitude: Int }
        var cells: [Cell: TimeZone?] = [:]
        var photos = photos
        for (index, photo) in photos.enumerated() {
            guard let place = photo.coordinate else { continue }
            let cell = Cell(latitude: Int((place.latitude * 10).rounded()), longitude: Int((place.longitude * 10).rounded()))
            if cells[cell] == nil { cells[cell] = .some(nearest(to: place).flatMap { TimeZone(identifier: $0.zone) }) }
            photos[index].zone = cells[cell]!
        }
        func spread(_ order: some Sequence<Int>, _ found: inout [Int: (TimeZone, TimeInterval)]) {
            var last: (zone: TimeZone, date: Date)?
            for index in order {
                if photos[index].coordinate != nil {
                    last = photos[index].zone.map { ($0, photos[index].date) }
                } else if let last {
                    let pause = abs(photos[index].date.timeIntervalSince(last.date))
                    if pause < 86400, pause < found[index]?.1 ?? .infinity { found[index] = (last.zone, pause) }
                }
            }
        }
        var found: [Int: (TimeZone, TimeInterval)] = [:]
        spread(photos.indices, &found)
        spread(photos.indices.reversed(), &found)
        for (index, zone) in found { photos[index].zone = zone.0 }
        return photos
    }

    /// "Bansko", or "Lisbon and Sintra" when a trip had two centres.
    func title(for places: [Coordinate]) -> String? {
        var names: [String] = []
        for coordinate in places.prefix(3) {
            if let name = nearest(to: coordinate)?.name, !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? nil : names.prefix(2).formatted(.list(type: .and))
    }
}
