#if LOUPPE_TESTING
import Foundation

/// The performance checks compile SessionStore without the map's views. This
/// keeps the part of `MapReviewState` that SessionStore calls; MapReviewTests
/// and LouppeSpeedMapTests cover the real one.
@MainActor
final class MapReviewState {
    var previousView: ViewMode = .gallery
    var locationCheck = MapLocationCheck.settled
    var isCheckingLocations: Bool { locationCheck == .running }

    init(defaults: UserDefaults) {}

    func reset() {}
    func noteMarked(_ items: @autoclosure () -> some Sequence<Int>) {}
    func showsPhotos(of store: SessionStore) -> Bool { true }
    func zoom(larger: Bool) {}
    func isInView(_ index: Int) -> Bool { true }
    func bringIntoView(_ index: Int) -> Bool { true }
}
#endif
