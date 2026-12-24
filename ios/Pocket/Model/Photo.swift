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
}

/// What Pocket knows about one picture without opening it.
struct Photo: Identifiable, Hashable, Sendable {
    let id: String
    let date: Date
    var coordinate: Coordinate?
    var width = 4032
    var height = 3024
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
    case camera, screenshot, receipt, saved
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

    static let fullSide = 600
}

enum Show: String, CaseIterable, Sendable {
    case cameraOnly, everything
    /// What the camera filter leaves out, to check it.
    case hidden
}

struct Filtered: Equatable, Sendable {
    var shown: [Photo]
    /// What the camera filter leaves out, whether or not it is on.
    var hidden: [PhotoKind: Int]
    var hiddenCount: Int { hidden.values.reduce(0, +) }
}

enum CameraFilter {
    static func kind(of photo: Photo, reading: PhotoReading?) -> PhotoKind {
        photo.isScreenshot ? .screenshot : reading?.kind ?? .camera
    }

    /// A picture not looked at yet stays visible, and so does one marked Yes: a wrong guess
    /// must never make a pick disappear.
    static func apply(_ show: Show, to photos: [Photo], readings: [String: PhotoReading], keeping picks: Set<String>) -> Filtered {
        var result = Filtered(shown: [], hidden: [:])
        for photo in photos {
            let kind = kind(of: photo, reading: readings[photo.id])
            let isCamera = kind == .camera || picks.contains(photo.id)
            if !isCamera { result.hidden[kind, default: 0] += 1 }
            if show == .everything || isCamera == (show == .cameraOnly) { result.shown.append(photo) }
        }
        return result
    }
}
