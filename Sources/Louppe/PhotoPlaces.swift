import Foundation

extension PhotoGPSCoordinate {
    /// A video's location tag: ISO 6709 latitude and longitude with an optional
    /// altitude and `/` (`+55.6761+012.5683+010.2/`). Degrees may carry packed
    /// minutes and seconds. Returns nil for anything else, for out-of-range
    /// numbers and for exactly 0,0, which writers without a fix leave behind.
    init?(iso6709 text: String) {
        var numbers: [Substring] = []
        var start: String.Index?
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in trimmed.indices {
            let character = trimmed[index]
            if character == "+" || character == "-" || character == "/" || character == "C" {
                if let start { numbers.append(trimmed[start..<index]) }
                start = character == "+" || character == "-" ? index : nil
                if character == "/" || character == "C" { break }
            } else if start == nil || !(character == "." || ("0"..."9").contains(character)) {
                return nil
            }
        }
        if let start { numbers.append(trimmed[start...]) }
        guard numbers.count >= 2,
              let latitude = Self.degrees(numbers[0], wholeDigits: 2),
              let longitude = Self.degrees(numbers[1], wholeDigits: 3),
              !(latitude == 0 && longitude == 0),
              let coordinate = PhotoGPSCoordinate(latitude: latitude, latitudeRef: nil,
                                                  longitude: longitude, longitudeRef: nil)
        else { return nil }
        self = coordinate
    }

    /// `±DD.D`, `±DDMM.M` or `±DDMMSS.S`; longitude has one more degree digit.
    private static func degrees(_ text: Substring, wholeDigits: Int) -> Double? {
        let body = text.dropFirst()
        let whole = body.prefix { $0 != "." }
        guard let value = Double(body) else { return nil }
        let degrees: Double
        switch whole.count {
        case ...wholeDigits:
            degrees = value
        case wholeDigits + 2:
            let minutes = value.truncatingRemainder(dividingBy: 100)
            guard minutes < 60 else { return nil }
            degrees = (value / 100).rounded(.down) + minutes / 60
        case wholeDigits + 4:
            let minutes = (value / 100).rounded(.down).truncatingRemainder(dividingBy: 100)
            let seconds = value.truncatingRemainder(dividingBy: 100)
            guard minutes < 60, seconds < 60 else { return nil }
            degrees = (value / 10_000).rounded(.down) + minutes / 60 + seconds / 3600
        default:
            return nil
        }
        return text.first == "-" ? -degrees : degrees
    }
}

/// Web Mercator with the whole world as one unit square: x grows east from the
/// date line, y grows south from 85°N. Clustering and areas use it, so neither
/// needs MapKit or the main thread.
struct WorldPoint: Equatable, Sendable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) { self.x = x; self.y = y }

    init(_ coordinate: PhotoGPSCoordinate) {
        x = (coordinate.longitude + 180) / 360
        let latitude = min(max(coordinate.latitude, -Self.maximumLatitude), Self.maximumLatitude) * .pi / 180
        y = min(max(0.5 - log(tan(.pi / 4 + latitude / 2)) / (2 * .pi), 0), 1)
    }

    var latitude: Double { (2 * atan(exp((0.5 - y) * 2 * .pi)) - .pi / 2) * 180 / .pi }
    var longitude: Double { x * 360 - 180 }

    static let maximumLatitude = 85.051_128_78
}

/// A rectangle of `WorldPoint`s. One that crosses the date line runs past x = 1.
struct WorldRect: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    /// `point`'s x on the copy of the world nearest this rectangle.
    func unwrappedX(_ pointX: Double) -> Double {
        pointX + (midX - pointX).rounded()
    }

    func contains(_ point: WorldPoint) -> Bool {
        guard point.y >= y, point.y <= y + height else { return false }
        if width >= 1 { return true }
        let shifted = unwrappedX(point.x)
        return shifted >= x && shifted <= x + width
    }

    func insetBy(dx: Double, dy: Double) -> WorldRect {
        let width = max(self.width - 2 * dx, 0), height = max(self.height - 2 * dy, 0)
        return WorldRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }

    /// The smallest rectangle around every point, choosing the way round the
    /// globe that leaves out the widest empty gap (Fiji and Samoa stay close).
    static func fitting(_ points: some Collection<WorldPoint>) -> WorldRect? {
        guard let first = points.first else { return nil }
        var minY = first.y, maxY = first.y
        var xs: [Double] = []
        xs.reserveCapacity(points.count)
        for point in points {
            xs.append(point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        xs.sort()
        var gap = xs[0] + 1 - xs[xs.count - 1], start = xs[0]
        for index in xs.indices.dropFirst() where xs[index] - xs[index - 1] > gap {
            gap = xs[index] - xs[index - 1]
            start = xs[index]
        }
        return WorldRect(x: start, y: minY, width: 1 - gap, height: maxY - minY)
    }
}

/// A place on Earth bounded by two parallels and two meridians. `west` is
/// greater than `east` when it crosses the date line.
struct GeoArea: Equatable, Hashable, Sendable {
    let south: Double
    let north: Double
    let west: Double
    let east: Double

    init(south: Double, north: Double, west: Double, east: Double) {
        self.south = south
        self.north = north
        self.west = west
        self.east = east
    }

    /// Map edges stop at 85°, so a rectangle touching one reaches the pole.
    init(_ rect: WorldRect) {
        let top = WorldPoint(x: 0, y: min(max(rect.y, 0), 1))
        let bottom = WorldPoint(x: 0, y: min(max(rect.y + rect.height, 0), 1))
        north = rect.y <= 0 ? 90 : top.latitude
        south = rect.y + rect.height >= 1 ? -90 : bottom.latitude
        if rect.width >= 1 {
            west = -180
            east = 180
        } else {
            let start = rect.x - rect.x.rounded(.down)
            let end = start + rect.width
            west = start * 360 - 180
            east = (end > 1 ? end - 1 : end) * 360 - 180
        }
    }

    func contains(_ coordinate: PhotoGPSCoordinate) -> Bool {
        guard coordinate.latitude >= south, coordinate.latitude <= north else { return false }
        return west <= east
            ? coordinate.longitude >= west && coordinate.longitude <= east
            : coordinate.longitude >= west || coordinate.longitude <= east
    }

    var worldRect: WorldRect {
        let northWest = WorldPoint(PhotoGPSCoordinate(latitude: north, longitude: west))
        let southEast = WorldPoint(PhotoGPSCoordinate(latitude: south, longitude: east))
        let width = southEast.x - northWest.x
        return WorldRect(x: northWest.x, y: northWest.y,
                         width: width < 0 ? width + 1 : width, height: southEast.y - northWest.y)
    }
}

/// The place facet of `PhotoFilter`: one area drawn or shown on the map, or
/// everything that has no location. Like every other filter it lasts while the
/// folder is open and is never written to the sidecar.
enum PlaceFilter: Equatable, Hashable, Sendable {
    case area(GeoArea)
    case withoutLocation

    func matches(_ item: PhotoItem) -> Bool {
        switch self {
        case .area(let area): item.location.map(area.contains) ?? false
        case .withoutLocation: item.location == nil
        }
    }
}
