import SwiftUI

/// Every step publishes on the store and draws each control that observes it
/// again. This draws `content` only when its look changes. Draw it from the look
/// alone: anything else read from the store would go stale. Actions read the
/// store. The accent and the environment still reach the content by themselves.
struct DrawnOnce<Look: Equatable & Sendable, Content: View>: View, Equatable {
    /// Whose state the look shows and the actions change.
    let store: SessionStore
    let look: Look
    @ViewBuilder let content: (Look) -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.store === rhs.store && lhs.look == rhs.look }

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = DrawnOnceTestProbe.didDraw?(String(reflecting: Look.self))
        #endif
        content(look)
    }
}

#if LOUPPE_TEST_SEAMS
enum DrawnOnceTestProbe {
    @MainActor static var didDraw: ((String) -> Void)?
}
#endif
