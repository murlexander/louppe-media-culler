import Foundation

/// Which items the two rating-based Clean Up actions consider.
enum CleanUpScope: Hashable, Sendable {
    case all
    case filtered
    case selected

    func candidateIndices<All: Sequence>(
        all: All,
        filtered: [Int],
        selected: Set<Int>
    ) -> [Int] where All.Element == Int {
        switch self {
        case .all:
            return Array(all)
        case .filtered:
            return filtered
        case .selected:
            return selected.sorted()
        }
    }
}

/// All of them move files to the macOS Trash, never delete permanently.
/// `SessionStore.cleanUpTargets` decides which photos each one targets.
enum CleanUpMode: Equatable, Sendable {
    case selection
    case trashNo
    /// Everything not marked Yes is trashed.
    case keepOnlyYes
    /// The JPEG of each unambiguous RAW+JPEG pair.
    case pairedJPEGs
    /// The RAW of each unambiguous RAW+JPEG pair.
    case pairedRAWs
}

struct CleanUpProgress: Sendable {
    enum Action: Sendable {
        case movingToTrash
        case restoring
    }
    let action: Action
    let done: Int
    let total: Int

    var title: String {
        switch action {
        case .movingToTrash: return L10n.text("Moving files to the Trash…")
        case .restoring: return L10n.text("Restoring files from the Trash…")
        }
    }
}
