import Foundation

/// Names for coordinates from a list inside the app, because Apple's geocoder needs the network.
/// Towns of 5,000 people and up, from GeoNames (CC BY 4.0), sorted by latitude.
struct PlaceNames: Sendable {
    struct Place: Sendable {
        let name: String
        let zone: String
    }

    /// Where a town lies and how far it reaches. Its name stays in the file until someone asks for it: Home
    /// waits for this list at every start, and making 65,000 names took most of that time.
    private struct Town: Sendable {
        let latitude, longitude, reach: Double
        let line: Int
    }

    private let text: Data
    /// Sorted by latitude, so a lookup reads only a narrow band.
    private let towns: [Town]

    init(text: Data = Data()) {
        self.text = text
        var towns: [Town] = []
        towns.reserveCapacity(text.count / 48)
        text.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var line = 0
            while line < bytes.count {
                // Name, country, latitude, longitude, population and time zone, with a tab between them.
                var field = 0, place = line, numbers = (0.0, 0.0, 0.0)
                var whole = 0, divisor = 1, isNegative = false, isFraction = false
                while place < bytes.count, bytes[place] != 10 {
                    let byte = bytes[place]
                    place += 1
                    if byte == 9 {
                        let number = Double(isNegative ? -whole : whole) / Double(divisor)
                        if field == 2 { numbers.0 = number } else if field == 3 { numbers.1 = number } else if field == 4 { numbers.2 = number }
                        (field, whole, divisor, isNegative, isFraction) = (field + 1, 0, 1, false, false)
                    } else if 2...4 ~= field {
                        switch byte {
                        case 45: isNegative = true
                        case 46: isFraction = true
                        default:
                            whole = whole * 10 + Int(byte) - 48
                            if isFraction { divisor *= 10 }
                        }
                    }
                }
                if field == 5 { towns.append(Town(latitude: numbers.0, longitude: numbers.1, reach: 4 * log10(max(numbers.2, 1000) / 1000), line: line)) }
                line = place + 1
            }
        }
        self.towns = towns
    }

    /// Read whole: after a restart, a mapped file comes in page by page and takes half as long again.
    static let bundled = PlaceNames(text: Bundle.main.url(forResource: "places", withExtension: "tsv")
        .flatMap { try? Data(contentsOf: $0) } ?? Data())

    private func place(_ town: Town) -> Place {
        let start = text.startIndex + town.line
        let fields = text[start..<(text[start...].firstIndex(of: 10) ?? text.endIndex)].split(separator: 9)
        return Place(name: String(decoding: fields[0], as: UTF8.self), zone: String(decoding: fields[5], as: UTF8.self))
    }

    /// The nearest town, with larger ones reaching further: a city's suburb should carry the city's name.
    func nearest(to coordinate: Coordinate) -> Place? {
        let band = 0.6
        var low = 0, high = towns.count
        while low < high {
            let middle = (low + high) / 2
            if towns[middle].latitude < coordinate.latitude - band { low = middle + 1 } else { high = middle }
        }
        var best: (town: Town, score: Double)?
        while low < towns.count, towns[low].latitude <= coordinate.latitude + band {
            let town = towns[low]
            low += 1
            let distance = Coordinate(latitude: town.latitude, longitude: town.longitude).distance(to: coordinate)
            guard distance < 60 else { continue }
            let score = distance - town.reach
            if best == nil || score < best!.score { best = (town, score) }
        }
        return best.map { place($0.town) }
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
