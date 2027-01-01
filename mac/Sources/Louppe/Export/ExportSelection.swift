import Foundation

enum ExportMode: Equatable, Sendable {
    case copy
    /// Moved photos leave the session, and Louppe can't undo the move.
    case move
    /// Writes review metadata into sidecars beside the originals. No media is
    /// copied, moved or embedded.
    case metadataXMP
}

struct ExportSelectionPredicate: Equatable, Sendable {
    static let allStarStates = Set(
        [PhotoItemStarRatingState.unrated, .mixed]
            + StarRating.allCases.map(PhotoItemStarRatingState.stars)
    )
    static let allColorStates = Set(
        [PhotoItemColorLabelState.none, .mixed]
            + PhotoColorLabel.allCases.map(PhotoItemColorLabelState.label)
    )

    var decisions: Set<Rating> = [.yes]
    var starStates = allStarStates
    var colorStates = allColorStates

    func matches(_ item: PhotoItem) -> Bool {
        matches(item.metadataState)
    }

    func matches(_ metadata: PhotoItemMetadataState) -> Bool {
        guard decisions.contains(metadata.decision.effectiveRating) else {
            return false
        }
        return starStates.contains(metadata.stars)
            && colorStates.contains(metadata.color)
    }
}

/// One prepared pass over the session, so SwiftUI doesn't filter every item
/// while laying out the Export sheet.
struct ExportSelectionSnapshot: Equatable, Sendable {
    static let empty = ExportSelectionSnapshot(
        itemIndices: [],
        physicalFileCount: 0,
        mixedDecisionCount: 0,
        mixedStarsCount: 0,
        mixedColorCount: 0
    )

    let itemIndices: [Int]
    let physicalFileCount: Int
    let mixedDecisionCount: Int
    let mixedStarsCount: Int
    let mixedColorCount: Int

    var itemCount: Int { itemIndices.count }

    init(
        items: [PhotoItem],
        candidateIndices: [Int]? = nil,
        predicate: ExportSelectionPredicate
    ) {
        var indices: [Int] = []
        var files = 0
        var mixedDecisions = 0
        var mixedStars = 0
        var mixedColors = 0
        let candidates = candidateIndices ?? Array(items.indices)
        indices.reserveCapacity(candidates.count)
        for index in candidates where items.indices.contains(index) {
            let item = items[index]
            let metadata = item.metadataState
            guard predicate.matches(metadata) else { continue }
            indices.append(index)
            files += item.allURLs.count
            if metadata.decision == .mixed { mixedDecisions += 1 }
            if metadata.stars == .mixed { mixedStars += 1 }
            if metadata.color == .mixed { mixedColors += 1 }
        }
        self.init(
            itemIndices: indices,
            physicalFileCount: files,
            mixedDecisionCount: mixedDecisions,
            mixedStarsCount: mixedStars,
            mixedColorCount: mixedColors
        )
    }

    private init(
        itemIndices: [Int],
        physicalFileCount: Int,
        mixedDecisionCount: Int,
        mixedStarsCount: Int,
        mixedColorCount: Int
    ) {
        self.itemIndices = itemIndices
        self.physicalFileCount = physicalFileCount
        self.mixedDecisionCount = mixedDecisionCount
        self.mixedStarsCount = mixedStarsCount
        self.mixedColorCount = mixedColorCount
    }

    func selectedItems(from items: [PhotoItem]) -> [PhotoItem] {
        itemIndices.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }
}
