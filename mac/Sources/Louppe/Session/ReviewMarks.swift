import Foundation

enum Rating: String, Codable, Sendable {
    case undecided
    case yes
    case no

    /// A fixed Yes or No clears when every target already has that decision,
    /// and otherwise marks them all. `.undecided` is always a clear.
    func resolvingDecisionToggle(for states: some Sequence<PhotoItemRatingState>) -> Rating {
        let requested: PhotoItemRatingState
        switch self {
        case .undecided: return .undecided
        case .yes: requested = .yes
        case .no: requested = .no
        }
        var sawTarget = false
        for state in states {
            guard state == requested else { return self }
            sawTarget = true
        }
        return sawTarget ? .undecided : self
    }
}

/// Portable XMP-style stars. `nil` means no stars were assigned yet.
enum StarRating: UInt8, Codable, CaseIterable, Hashable, Sendable {
    case one = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5

    var count: Int { Int(rawValue) }
}

/// Louppe's five color labels. XMP stores the English name.
enum PhotoColorLabel: String, Codable, CaseIterable, Hashable, Sendable {
    case red
    case yellow
    case green
    case blue
    case purple

    var displayName: String { rawValue.capitalized }
    var localizedDisplayName: String { L10n.label(displayName) }
}

enum RawJPEGPairingMode: String, Hashable, Sendable {
    case together
    case separate

    static let togetherControlTitle = L10n.text("Treat matching RAW + JPEG as one photo")
}

/// Which marks a change touched, and so what undo puts back.
struct MetadataDimension: OptionSet {
    let rawValue: UInt8
    static let decision = MetadataDimension(rawValue: 1)
    static let stars = MetadataDimension(rawValue: 2)
    static let color = MetadataDimension(rawValue: 4)
    static let all: MetadataDimension = [.decision, .stars, .color]
}

/// A file's marks without its ID and dates.
struct PhotoFileMarks {
    let rating: Rating
    let starRating: StarRating?
    let colorLabel: PhotoColorLabel?
}

struct PhotoFileMetadataSnapshot: Equatable, Sendable {
    let fileID: String
    var rating: Rating
    var ratedAt: Date?
    var starRating: StarRating?
    var starsChangedAt: Date?
    var colorLabel: PhotoColorLabel?
    var colorChangedAt: Date?

    init(
        fileID: String,
        rating: Rating,
        ratedAt: Date?,
        starRating: StarRating? = nil,
        starsChangedAt: Date? = nil,
        colorLabel: PhotoColorLabel? = nil,
        colorChangedAt: Date? = nil
    ) {
        self.fileID = fileID
        self.rating = rating
        self.ratedAt = ratedAt
        self.starRating = starRating
        self.starsChangedAt = starsChangedAt
        self.colorLabel = colorLabel
        self.colorChangedAt = colorChangedAt
    }
}

enum PhotoItemRatingState: Equatable, Hashable, Sendable {
    case yes
    case no
    case undecided
    case mixed

    var effectiveRating: Rating {
        switch self {
        case .yes: return .yes
        case .no: return .no
        case .undecided, .mixed: return .undecided
        }
    }

    var filterBit: UInt8 {
        switch self {
        case .yes: return 1
        case .no: return 2
        case .undecided: return 4
        case .mixed: return 8
        }
    }

    /// A pair whose files differ is Mixed.
    init(primary: Rating, paired: Rating?) {
        if let paired, paired != primary {
            self = .mixed
            return
        }
        switch primary {
        case .yes: self = .yes
        case .no: self = .no
        case .undecided: self = .undecided
        }
    }
}

enum PhotoItemStarRatingState: Equatable, Hashable, Sendable {
    case unrated
    case stars(StarRating)
    case mixed
}

enum PhotoItemColorLabelState: Equatable, Hashable, Sendable {
    case none
    case label(PhotoColorLabel)
    case mixed
}

/// One coherent read of every mutable mark of an item: each physical file gives
/// one complete read, so no fields from different moments are combined.
struct PhotoItemMetadataState: Equatable, Sendable {
    let decision: PhotoItemRatingState
    let stars: PhotoItemStarRatingState
    let color: PhotoItemColorLabelState

    init(
        primary: PhotoFileMarks,
        paired: PhotoFileMarks?
    ) {
        decision = PhotoItemRatingState(primary: primary.rating, paired: paired?.rating)

        if let paired, paired.starRating != primary.starRating {
            stars = .mixed
        } else {
            stars = primary.starRating.map(PhotoItemStarRatingState.stars)
                ?? .unrated
        }

        if let paired, paired.colorLabel != primary.colorLabel {
            color = .mixed
        } else {
            color = primary.colorLabel.map(PhotoItemColorLabelState.label)
                ?? .none
        }
    }
}

extension PhotoItemMetadataState {
    static let unmarked = PhotoItemMetadataState(decision: .undecided, stars: .unrated, color: .none)

    init(decision: PhotoItemRatingState, stars: PhotoItemStarRatingState, color: PhotoItemColorLabelState) {
        self.decision = decision
        self.stars = stars
        self.color = color
    }

    /// What a selection shows for both: each value they share, or Mixed.
    func common(with other: Self) -> Self {
        Self(decision: decision == other.decision ? decision : .mixed,
             stars: stars == other.stars ? stars : .mixed,
             color: color == other.color ? color : .mixed)
    }

    var isMixedThroughout: Bool { decision == .mixed && stars == .mixed && color == .mixed }
}
