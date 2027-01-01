import Foundation

/// The one answer to “Download from iCloud”. It covers pictures while browsing
/// and full-size files for zoom, playback and Copy, in every Photos review.
enum PhotosDownloadPermission: Equatable, Sendable {
    /// Counts as off until the chooser or Settings gets an answer.
    case notAsked
    case off
    case allowed

    private static let key = "photosReview.downloadsFromICloud"
    /// Before 1.16, browsing and full-size files had separate switches.
    private static let earlierKeys = ["photosReview.allowNetworkImages", "photosReview.allowNetworkOriginals"]

    /// Reads without writing. Yes to one earlier switch wasn't yes to both, so
    /// it asks again.
    static func load(from defaults: UserDefaults) -> Self {
        if let answer = defaults.object(forKey: key) as? Bool { return answer ? .allowed : .off }
        let earlier = earlierKeys.map { defaults.object(forKey: $0) as? Bool }
        if earlier.allSatisfy({ $0 == true }) { return .allowed }
        if earlier.contains(true) || earlier.allSatisfy({ $0 == nil }) { return .notAsked }
        return .off
    }

    /// Removes the earlier switches, so an older Louppe can't act on a yes that
    /// was taken back here.
    static func save(_ allowed: Bool, to defaults: UserDefaults) {
        defaults.set(allowed, forKey: key)
        earlierKeys.forEach(defaults.removeObject)
    }
}
