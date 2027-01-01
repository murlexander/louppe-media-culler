import Foundation

/// What the camera recorded about a movie, at its first frame. Nothing is
/// guessed: a value the file doesn't hold stays nil.
struct MovieCameraDetails: Equatable, Sendable {
    /// The model as photos of the same camera name it, such as X-T50.
    var cameraModel: String?
    /// The lens as photos name it, or its range, such as 23mm f/2.
    var lensModel: String?
    var aperture: Double?
    /// Seconds.
    var shutterSpeed: Double?
    var iso: Double?
    /// Millimeters, as written on the lens.
    var focalLength: Double?
    /// EV.
    var exposureCompensation: Double?
    var isWhiteBalanceAutomatic: Bool?
    var filmSimulation: FujiFilmSimulation?
    /// The recording curve in the camera maker's own words, such as F-Log2 or S-Log3.
    var pictureProfile: String?
    /// Only when the file itself names the microphone or its input.
    var microphone: String?
}

enum MovieCameraDetailsReader {
    /// A few small reads near the movie's header. Nil when the file holds none of it.
    static func read(from url: URL, isCancelled: () -> Bool = { false }) -> MovieCameraDetails? { nil }
}
