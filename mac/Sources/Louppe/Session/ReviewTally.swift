/// How many items have each mark. Opening counts them off the main actor; a mark
/// then moves only the items it changed.
struct ReviewTally: Sendable {
    private(set) var yes = 0
    private(set) var no = 0
    /// Includes Mixed: a pair whose files disagree is unresolved, so the three
    /// counts stay exhaustive.
    private(set) var undecided = 0
    private(set) var mixed = 0
    private(set) var stars: [StarRating: Int] = [:]
    private(set) var unrated = 0
    private(set) var mixedStars = 0
    private(set) var colors: [PhotoColorLabel: Int] = [:]
    private(set) var noColor = 0
    private(set) var mixedColors = 0

    mutating func add(_ state: PhotoItemMetadataState) {
        add(state.decision, 1)
        add(state.stars, 1)
        add(state.color, 1)
    }

    mutating func move(from old: PhotoItemMetadataState, to new: PhotoItemMetadataState) {
        move(from: old.decision, to: new.decision)
        move(from: old.stars, to: new.stars)
        move(from: old.color, to: new.color)
    }

    mutating func move(from old: PhotoItemRatingState, to new: PhotoItemRatingState) {
        guard old != new else { return }
        add(old, -1)
        add(new, 1)
    }

    mutating func move(from old: PhotoItemStarRatingState, to new: PhotoItemStarRatingState) {
        guard old != new else { return }
        add(old, -1)
        add(new, 1)
    }

    mutating func move(from old: PhotoItemColorLabelState, to new: PhotoItemColorLabelState) {
        guard old != new else { return }
        add(old, -1)
        add(new, 1)
    }

    mutating func clearDecisions() {
        undecided += yes + no
        (yes, no, mixed) = (0, 0, 0)
    }

    private mutating func add(_ state: PhotoItemRatingState, _ count: Int) {
        switch state {
        case .yes: yes += count
        case .no: no += count
        case .undecided: undecided += count
        case .mixed:
            undecided += count
            mixed += count
        }
    }

    private mutating func add(_ state: PhotoItemStarRatingState, _ count: Int) {
        switch state {
        case .unrated: unrated += count
        case .stars(let rating): stars[rating, default: 0] += count
        case .mixed: mixedStars += count
        }
    }

    private mutating func add(_ state: PhotoItemColorLabelState, _ count: Int) {
        switch state {
        case .none: noColor += count
        case .label(let label): colors[label, default: 0] += count
        case .mixed: mixedColors += count
        }
    }
}
