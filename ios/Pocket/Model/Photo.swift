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

    var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : 1 }
}

/// Where a picture came from. Screenshots are known at once; the rest needs a look inside the file.
enum PhotoKind: String, Codable, CaseIterable, Sendable {
    case camera, screenshot, receipt, saved
}

/// The result of looking inside one picture: its kind and its feature print.
struct PhotoReading: Codable, Sendable {
    var kind: PhotoKind
    var print: [Float]
}

enum Show: String, CaseIterable, Sendable {
    case cameraOnly, everything
}

struct Filtered: Equatable, Sendable {
    var shown: [Photo]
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
            if show == .everything || kind == .camera || picks.contains(photo.id) {
                result.shown.append(photo)
            } else {
                result.hidden[kind, default: 0] += 1
            }
        }
        return result
    }
}
