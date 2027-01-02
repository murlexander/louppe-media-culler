import Foundation
import Synchronization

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
    /// Some saved pictures have no date at all.
    var isDated: Bool { date > .distantPast }

    /// The date as clocks showed it where the photo was taken.
    func when(_ style: Date.FormatStyle) -> String {
        guard isDated else { return "No Date" }
        var style = style
        if let zone { style.timeZone = zone }
        return date.formatted(style)
    }

    /// Its day in the date format of the device: “2026.12.04”.
    var writtenDay: String { !isDated ? "No Date" : DayWords.write(date, in: zone ?? .current) }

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

/// How days are written: in the short form of the Date Format in Settings.
enum DayWords {
    /// Such as “y.MM.dd”, and cut into its fields and what stands between them.
    static let pattern = {
        let formatter = DateFormatter()
        (formatter.locale, formatter.dateStyle) = (.current, .short)
        return formatter.dateFormat ?? "y-MM-dd"
    }()
    private static let parts = pattern.reduce(into: [String]()) { parts, letter in
        if let last = parts.last?.last, last == letter || !isField(last) && !isField(letter) { parts[parts.count - 1].append(letter) } else { parts.append(String(letter)) }
    }
    private static func isField(_ letter: Character) -> Bool { letter.isASCII && letter.isLetter }

    private static let formatters = Mutex<[String: DateFormatter]>([:])
    private static func write(_ day: Date, _ pattern: String, _ zone: TimeZone) -> String {
        formatters.withLock { known in
            let key = pattern + " " + zone.identifier, formatter = known[key] ?? DateFormatter()
            if known[key] == nil {
                (formatter.locale, formatter.timeZone, formatter.dateFormat) = (.current, zone, pattern)
                known[key] = formatter
            }
            return formatter.string(from: day)
        }
    }

    static func write(_ day: Date, in zone: TimeZone = .current) -> String { write(day, pattern, zone) }

    /// A year or month that both days share is written once: “2026.02.14 – 20”, “14 – 20/02/2026”.
    static func write(_ days: Range<Date>, in zone: TimeZone = .current) -> String {
        let first = days.lowerBound, last = days.upperBound
        /// How much of the pattern both days have in common, counted from the side of the year.
        func shared(_ parts: some Sequence<String>) -> Int {
            var count = 0, whole = 0
            for part in parts {
                count += 1
                guard part.first.map(isField) == true else { continue }
                guard !part.hasPrefix("d"), write(first, part, zone) == write(last, part, zone) else { break }
                whole = count
            }
            return whole
        }
        let all = write(first, in: zone)
        if all == write(last, in: zone) { return all }
        if parts.first?.hasPrefix("y") == true {
            // The sign after the last field that is left out goes too.
            let same = shared(parts)
            return all + " – " + write(last, parts.dropFirst(same == 0 ? 0 : same + 1).joined(), zone)
        }
        let same = shared(parts.reversed())
        return write(first, parts.dropLast(same == 0 ? 0 : same + 1).joined(), zone) + " – " + write(last, in: zone)
    }

    /// Days as a name, without the year: “Feb 14 – 20”. English has a region for either order.
    static func name(_ days: Range<Date>, in zone: TimeZone = .current) -> String {
        var style = Date.IntervalFormatStyle(locale: nameLocale).day().month(.abbreviated)
        style.timeZone = zone
        return days.formatted(style)
    }
    private static let nameLocale: Locale = {
        var locale = Locale.Components(locale: .current)
        let isDayFirst = parts.first?.hasPrefix("d") == true
        let region = Locale.current.language.languageCode == .english ? isDayFirst ? .unitedKingdom : .unitedStates : Locale.current.region
        (locale.languageComponents.region, locale.region) = (region, region)
        return Locale(components: locale)
    }()
}
