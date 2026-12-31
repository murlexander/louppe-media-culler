import SwiftUI

/// The open trip, album or days, and the tile he was reading, noted as the app leaves the front. iOS keeps it when it
/// closes the app, and throws it away when he swipes the app away. Never a card: its list would have to be read again.
struct Whereabouts: Codable {
    var id: String
    var kind: Source.Kind
    var title: String
    /// Nil at the end of the grid, where it opens anyway.
    var tile: Tile?

    /// A photo, and where its tile stands between the bars, from 0 to 1.
    struct Tile: Codable { var photo: String, date: Date, part: CGFloat }

    static let key = "whereabouts"

    /// Tests start on Home.
    static var isKept: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["POCKET_STORE"] == nil
        #else
        true
        #endif
    }
}

/// Stands apart so that the grid is not drawn again as the app comes and goes.
struct KeepingWhereabouts: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @SceneStorage(Whereabouts.key) private var kept: Data?
    let now: () -> Whereabouts?

    func body(content: Content) -> some View {
        content.onChange(of: phase) { if phase != .active, Whereabouts.isKept { kept = now().flatMap { try? JSONEncoder().encode($0) } } }
    }
}
