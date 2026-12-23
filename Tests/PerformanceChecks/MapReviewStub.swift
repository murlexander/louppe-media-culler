#if LOUPPE_TESTING
import Foundation

/// The performance checks compile SessionStore without the map's views. This
/// keeps the part of `MapReviewState` that SessionStore calls; MapReviewTests
/// and LouppeSpeedMapTests cover the real one.
@MainActor
final class MapReviewState {
    var previousView: ViewMode = .gallery
    var isCheckingLocations = false

    init(defaults: UserDefaults) {}

    func reset() {}
}
#endif
