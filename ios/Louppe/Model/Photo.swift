import Foundation

struct Coordinate: Hashable, Codable, Sendable {
    var latitude: Double
    var longitude: Double

    /// Kilometres along the surface.
    func distance(to other: Coordinate) -> Double {
        let radians = Double.pi / 180
        let dLat = (other.latitude - latitude) * radians, dLon = (other.longitude - longitude) * radians
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(latitude * radians) * cos(other.latitude * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6371 * asin(min(1, sqrt(a)))
    }

    /// Whether it is nearer than so many kilometres. A degree of latitude is over 111 of them, which settles it
    /// for most far places without the work above.
    func isWithin(_ kilometres: Double, of other: Coordinate) -> Bool {
        abs(other.latitude - latitude) * 111 < kilometres && distance(to: other) < kilometres
    }
}

/// What Louppe knows about one picture without opening it.
struct Photo: Identifiable, Hashable, Sendable {
    var id: String
    let date: Date
    var coordinate: Coordinate?
    var width = 4032
    var height = 3024
    /// Or a recording of the screen, for a video.
    var isScreenshot = false
    var isFavorite = false
    /// Shared by all shots of one camera burst.
    var burst: String?
    /// Changes when the photo is edited in Photos.
    var modified: Date?
    /// Where the photo was taken, if that is known.
    var zone: TimeZone?
    var isVideo = false
    /// In seconds, for videos whose length is known.
    var duration: TimeInterval?
    /// The files it consists of, for photos on a card. Photos tells it later, see `PhotoLibrary.fileKinds`.
    var files: FileKind?

    var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : 1 }
}

extension Photo {
    /// The date as clocks showed it where the photo was taken.
    func when(_ style: Date.FormatStyle) -> String {
        var style = style
        if let zone { style.timeZone = zone }
        return date.formatted(style)
    }

    /// The day on the calendar where the photo was taken, as a running number.
    var day: Int {
        Int(((date.timeIntervalSince1970 + Double((zone ?? .current).secondsFromGMT(for: date))) / 86400).rounded(.down))
    }
}

/// Where a picture came from. Screenshots are known at once; the rest needs a look inside the file.
enum PhotoKind: String, Codable, CaseIterable, Sendable {
    case camera, screenshot, recording, receipt, saved
}

/// The result of looking inside one picture: its kind and its feature print.
struct PhotoReading: Codable, Sendable {
    var kind: PhotoKind
    /// What the picture shows.
    var print: [Float]
    /// Where in the frame its light and edges lie.
    var layout: [Float] = []
    /// The longer side of the copy that was read, in pixels. Small when the photo is in iCloud.
    var side = 1200
    /// The version of the photo that was read.
    var modified: Date?
    /// Only the kind was asked for, so the prints for grouping are still to be made.
    var isKindOnly: Bool?

    static let fullSide = 600
}

/// A picture not looked at yet counts as a photo.
enum CameraFilter {
    static func kind(of photo: Photo, reading: PhotoReading?) -> PhotoKind {
        photo.isScreenshot ? photo.isVideo ? .recording : .screenshot : reading?.kind ?? .camera
    }
}

/// How days are written: the month in three letters, in the order of the Date Format in Settings. iOS itself keeps to
/// that setting only for dates of nothing but numbers, and to that of the language for a span of days.
enum DayWords {
    enum Order: Equatable, Sendable { case yearFirst, monthFirst, dayFirst }

    /// What comes first in a pattern such as “y.MM.dd”.
    private static func order(of pattern: String?) -> Order? {
        pattern?.first { "yMLd".contains($0) }.map { $0 == "y" ? .yearFirst : $0 == "d" ? .dayFirst : .monthFirst }
    }
    private static func order(_ style: DateFormatter.Style, _ locale: Locale) -> Order? {
        let formatter = DateFormatter()
        (formatter.locale, formatter.dateStyle) = (locale, style)
        return order(of: formatter.dateFormat)
    }

    static let order = order(.short, .current)

    /// English has a region for either order. Other languages have one order.
    private static let locale: Locale = {
        var parts = Locale.Components(locale: .current)
        let region = Locale.current.language.languageCode == .english ? order == .dayFirst ? .unitedKingdom : .unitedStates : Locale.current.region
        (parts.languageComponents.region, parts.region) = (region, region)
        return Locale(components: parts)
    }()
    /// No English writes the year first, so it is put there. Chinese and Japanese do it by themselves.
    private static let putsYearFirst = order == .yearFirst && order(.medium, locale) != .yearFirst

    static func write(_ days: Range<Date>, in zone: TimeZone = .current, withYear: Bool = true) -> String {
        var style = Date.IntervalFormatStyle(locale: locale).day().month(.abbreviated)
        style.timeZone = zone
        guard withYear else { return days.formatted(style) }
        guard putsYearFirst else { return days.formatted(style.year()) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let first = calendar.component(.year, from: days.lowerBound), last = calendar.component(.year, from: days.upperBound)
        func whole(_ day: Date, _ year: Int) -> String { "\(year) " + (day..<day).formatted(style) }
        return first == last ? "\(first) " + days.formatted(style) : whole(days.lowerBound, first) + " – " + whole(days.upperBound, last)
    }
}
