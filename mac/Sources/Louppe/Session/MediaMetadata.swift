import Foundation

enum MediaNumeric {
    private static func finiteValue(
        _ value: Double?,
        in range: ClosedRange<Double>
    ) -> Double? {
        guard let value, value.isFinite, range.contains(value) else {
            return nil
        }
        return value
    }

    /// `Double(Int.max)` rounds up to 2^63, so a comparison before `Int(...)`
    /// would not prevent a trap.
    static func roundedNonnegativeInt(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return Int(exactly: value.rounded())
    }

    static func roundedPositiveInt(_ value: Double?) -> Int? {
        guard let rounded = roundedNonnegativeInt(value),
              rounded > 0 else { return nil }
        return rounded
    }

    // Generous limits: they reject corrupt metadata, not specialist equipment.
    static func aperture(_ value: Double?) -> Double? {
        finiteValue(value, in: 0.1...1_024).map(simplest)
    }

    static func iso(_ value: Double?) -> Double? {
        finiteValue(value, in: 1...10_000_000)
    }

    static func focalLength(_ value: Double?) -> Double? {
        finiteValue(value, in: 1...100_000)
    }

    static func frameRate(_ value: Double?) -> Double? {
        finiteValue(value, in: 0.01...1_000_000)
    }

    static func exposureCompensation(_ value: Double?) -> Double? {
        finiteValue(value, in: -100...100)
    }

    static func latitude(_ value: Double?) -> Double? {
        finiteValue(value, in: -90...90)
    }

    static func longitude(_ value: Double?) -> Double? {
        finiteValue(value, in: -180...180)
    }

    static func duration(_ value: TimeInterval?) -> TimeInterval? {
        guard let value,
              roundedNonnegativeInt(value) != nil else { return nil }
        return value
    }

    static func shutterSpeed(_ value: Double?) -> Double? {
        guard let value = finiteValue(
            value,
            in: (1.0 / 1_000_000_000)...86_400
        ) else { return nil }
        if value < 1 {
            guard roundedPositiveInt(1 / value) != nil else { return nil }
        }
        return simplest(value)
    }

    /// The simplest fraction equal to the value as a Float. The system gives a RAW's
    /// f/6.3 as 6.300000190736682 and a JPEG's as 6.3; groups and filters need one number.
    private static func simplest(_ value: Double) -> Double {
        let goal = Float(value)
        var rest = Double(goal)
        var (top, lastTop, bottom, lastBottom) = (1.0, 0.0, 0.0, 1.0)
        for _ in 0..<32 {
            let whole = rest.rounded(.down)
            (top, lastTop) = (whole * top + lastTop, top)
            (bottom, lastBottom) = (whole * bottom + lastBottom, bottom)
            if Float(top / bottom) == goal { return top / bottom }
            rest = 1 / (rest - whole)
        }
        return value
    }

    static func pixelDimension(_ value: CGFloat) -> Int? {
        guard let value = finiteValue(
            Double(value),
            in: 1...1_000_000
        ) else { return nil }
        return roundedPositiveInt(value)
    }
}

/// Keeps the display orientation: a portrait clip is not its landscape twin.
struct VideoResolution: Hashable, Sendable, Comparable {
    let width: Int
    let height: Int

    var displayLabel: String { "\(width) × \(height)" }

    private var pixelCount: Int64 { Int64(width) * Int64(height) }

    static func < (lhs: VideoResolution, rhs: VideoResolution) -> Bool {
        if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
        if lhs.width != rhs.width { return lhs.width < rhs.width }
        return lhs.height < rhs.height
    }
}

enum VideoMetadataFormat {
    static func frameRate(_ value: Double) -> String {
        guard let frameRate = MediaNumeric.frameRate(value) else {
            return L10n.text("Unknown frame rate")
        }
        let text = String(format: "%.3f", frameRate)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        return L10n.text("\(text) fps")
    }
}

enum MetadataFormat {
    static func decimal(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        return String(format: "%.2f", value)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    static func shutter(_ seconds: Double) -> String {
        guard let seconds = MediaNumeric.shutterSpeed(seconds) else {
            return ""
        }
        if seconds >= 1 {
            return "\(decimal(seconds))s"
        }
        guard let denominator = MediaNumeric.roundedPositiveInt(1 / seconds)
        else { return "" }
        // A camera may write 10/1005; "0.01s" would say less than 1/101.
        if abs(seconds * Double(denominator) - 1) < 0.01 {
            return "1/\(denominator)"
        }
        return "\(decimal(seconds))s"
    }

    static func iso(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        return String(format: "%.0f", value)
    }
}

struct MetadataField: Identifiable, Equatable {
    let id: String
    let label: String
    let value: String
    /// Only Info's Open in Maps uses it; never logged or sent elsewhere.
    var coordinate: PhotoGPSCoordinate? = nil
}

/// A failure report for Open With and Open in Maps. Never contains GPS
/// coordinates.
struct OriginalHandoffAlert: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let message: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.message == rhs.message
    }
}

/// A validated, signed WGS-84 position read from a photo's EXIF GPS tags or a
/// video's location tag.
struct PhotoGPSCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    /// EXIF stores magnitudes with N/S and E/W references. A valid reference
    /// decides the sign; a missing one keeps the number's own sign. 0,0 is valid
    /// when both numbers are present.
    init?(latitude rawLatitude: Double?, latitudeRef: String?,
          longitude rawLongitude: Double?, longitudeRef: String?) {
        guard let latitude = MediaNumeric.latitude(rawLatitude),
              let longitude = MediaNumeric.longitude(rawLongitude) else { return nil }
        self.latitude = Self.signed(latitude, reference: latitudeRef, positive: "N", negative: "S")
        self.longitude = Self.signed(longitude, reference: longitudeRef, positive: "E", negative: "W")
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    private static func signed(_ value: Double, reference: String?, positive: String, negative: String) -> Double {
        let magnitude = abs(value)
        let result: Double
        switch reference?.trimmingCharacters(in: .whitespaces).uppercased() {
        case positive: result = magnitude
        case negative: result = -magnitude
        default: result = value
        }
        return result == 0 ? 0 : result // Normalize -0.
    }

    var displayString: String {
        String(format: "%.5f°%@, %.5f°%@",
               abs(latitude), latitude < 0 ? "S" : "N",
               abs(longitude), longitude < 0 ? "W" : "E")
    }
}
