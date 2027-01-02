import Foundation

/// Totals, the current item and the sort state.
extension SessionStore {
    private var followedTally: ReviewTally { _ = reviewStateRevision; return tally }
    var yesCount: Int { followedTally.yes }
    var noCount: Int { followedTally.no }
    var undecidedCount: Int { followedTally.undecided }
    /// Filter shows Mixed apart from Unmarked; Export's Undecided total holds both.
    var plainUndecidedCount: Int { let tally = followedTally; return max(0, tally.undecided - tally.mixed) }
    var mixedCount: Int { followedTally.mixed }
    var ratedCount: Int { let tally = followedTally; return tally.yes + tally.no + tally.mixed }
    func starCount(_ rating: StarRating) -> Int { followedTally.stars[rating, default: 0] }
    var unratedStarCount: Int { followedTally.unrated }
    var mixedStarCount: Int { followedTally.mixedStars }
    func colorCount(_ label: PhotoColorLabel) -> Int { followedTally.colors[label, default: 0] }
    var noColorCount: Int { followedTally.noColor }
    var mixedColorCount: Int { followedTally.mixedColors }

    /// Also true for hidden day or year exclusions and the other date mode, which
    /// don't light the toolbar's filter icon.
    var filterCanReset: Bool {
        filter.isActive
            || filter.dateMode != .range
            || !filter.excludedDates.isEmpty
            || filter.excludesUnknownDate
            || !filter.excludedYears.isEmpty
            || filter.excludesUnknownYear
    }

    var currentItem: PhotoItem? {
        // Nothing visible means no current photo: Info must not show a hidden item,
        // and the keyboard must not act on one.
        _ = visibleIndices
        return visibleItem(at: currentIndex)
    }

    var currentItemID: String? {
        items.indices.contains(currentIndex) ? items[currentIndex].id : nil
    }

    var currentVisiblePosition: Int? {
        _ = visibleIndices
        return preparedIndex.location(forItemIndex: currentIndex)?.position
    }

    var isFilterActive: Bool {
        filter.isActive || groupedReview.mode == .captureBursts
    }

    /// True when the order differs from the Settings default, or a Sort-panel
    /// review group (duplicates, similar photos) is on. Bursts count as a filter.
    var isSortActive: Bool {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        return sort != preferences.defaultSort
            || isGroupingEnabled != preferences.isGroupingEnabled
            || (groupedReview.isActive && groupedReview.mode != .captureBursts)
    }

    /// Sort's Reset: the Settings order and grouping, and normal review again.
    /// A burst review stays; it belongs to Filter.
    func resetSort() {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        if groupedReview.isActive && groupedReview.mode != .captureBursts { groupedReview.exit() }
        sort = preferences.defaultSort
        isGroupingEnabled = preferences.isGroupingEnabled
    }

    var browserEntries: [PreparedSessionIndex.VisibleEntry] {
        _ = visibleIndices
        return preparedIndex.visibleEntries
    }
}
