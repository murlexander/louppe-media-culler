import Foundation

/// A calendar year with its era, so repeated era years such as Heisei 6 and
/// Reiwa 6 in the Japanese calendar stay distinct. Eras ascend chronologically.
struct CaptureYear: Hashable, Comparable, Sendable {
    let era: Int32
    let year: Int32

    init(era: Int, year: Int) {
        self.era = Int32(clamping: era)
        self.year = Int32(clamping: year)
    }

    init(_ date: Date, calendar: Calendar) {
        let components = calendar.dateComponents([.era, .year], from: date)
        self.init(era: components.era ?? 0, year: components.year ?? 0)
    }

    static func < (lhs: CaptureYear, rhs: CaptureYear) -> Bool {
        (lhs.era, lhs.year) < (rhs.era, rhs.year)
    }

    /// A noon inside this era-year for labels. An era that begins mid-year
    /// (Reiwa 1) does not contain January 1, so December 31 is tried next.
    func representativeDate(in calendar: Calendar) -> Date? {
        for (month, day) in [(1, 1), (12, 31)] {
            let components = DateComponents(era: Int(era), year: Int(year), month: month, day: day, hour: 12)
            if let date = calendar.date(from: components), CaptureYear(date, calendar: calendar) == self {
                return date
            }
        }
        return nil
    }
}

struct PhotoSort: Hashable, Sendable {
    enum Key: String, CaseIterable, Hashable, Sendable {
        case captureDate
        case name
        case subfolder
        case folderHierarchy
        case fileType
        case mediaKind
        case camera
        case lens
        case aperture
        case shutterSpeed
        case iso
        case duration
        case videoResolution
        case videoFrameRate
        case videoCodec
        case decision
        case starRating
        case colorLabel

        var ascendingLabel: String {
            switch self {
            case .captureDate: return L10n.text("Oldest first")
            case .name, .subfolder, .fileType, .camera, .lens, .videoCodec: return "A–Z"
            case .folderHierarchy: return L10n.text("Folders A–Z")
            case .mediaKind: return L10n.text("Photos first")
            case .aperture: return L10n.text("Widest first")
            case .shutterSpeed: return L10n.text("Fastest first")
            case .iso: return L10n.text("Lowest first")
            case .duration: return L10n.text("Shortest first")
            case .videoResolution: return L10n.text("Smallest first")
            case .videoFrameRate: return L10n.text("Lowest first")
            case .decision: return L10n.text("Yes first")
            case .starRating: return L10n.text("Lowest first")
            case .colorLabel: return L10n.text("Red to Purple")
            }
        }

        var descendingLabel: String {
            switch self {
            case .captureDate: return L10n.text("Newest first")
            case .name, .subfolder, .fileType, .camera, .lens, .videoCodec: return "Z–A"
            case .folderHierarchy: return L10n.text("Folders Z–A")
            case .mediaKind: return L10n.text("Text first")
            case .aperture: return L10n.text("Narrowest first")
            case .shutterSpeed: return L10n.text("Slowest first")
            case .iso: return L10n.text("Highest first")
            case .duration: return L10n.text("Longest first")
            case .videoResolution: return L10n.text("Largest first")
            case .videoFrameRate: return L10n.text("Highest first")
            case .decision: return L10n.text("No first")
            case .starRating: return L10n.text("Highest first")
            case .colorLabel: return L10n.text("Purple to Red")
            }
        }

        /// Whether two adjacent photos in the sorted order share a group. Names
        /// never divide.
        func sameGroup(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
            switch self {
            case .captureDate:
                return a.captureDay == b.captureDay
            case .name:
                return true
            case .subfolder:
                return a.subfolderLabel == b.subfolderLabel
            case .folderHierarchy:
                return FolderPath.identity(for: a) == FolderPath.identity(for: b)
            case .fileType:
                return a.fileTypeLabel == b.fileTypeLabel
            case .mediaKind:
                return a.mediaKind == b.mediaKind
            case .camera:
                return a.cameraLabel == b.cameraLabel
            case .lens:
                return a.lensLabel == b.lensLabel
            case .aperture:
                return groupNumberBits(a.aperture) == groupNumberBits(b.aperture)
            case .shutterSpeed:
                return groupNumberBits(a.shutterSpeed) == groupNumberBits(b.shutterSpeed)
            case .iso:
                return groupNumberBits(a.iso) == groupNumberBits(b.iso)
            case .duration:
                return roundedDurationBucket(a.duration)
                    == roundedDurationBucket(b.duration)
            case .videoResolution:
                return a.videoResolution == b.videoResolution
            case .videoFrameRate:
                return groupNumberBits(a.videoFrameRate)
                    == groupNumberBits(b.videoFrameRate)
            case .videoCodec:
                return a.videoCodec == b.videoCodec
            case .decision:
                return a.ratingState == b.ratingState
            case .starRating:
                return a.starRatingState == b.starRatingState
            case .colorLabel:
                return a.colorLabelState == b.colorLabelState
            }
        }

        func groupTitle(for item: PhotoItem) -> String {
            switch self {
            case .captureDate:
                guard let date = item.captureDate else { return L10n.text("Unknown date") }
                return AppDateFormat.day(date)
            case .name:
                return ""
            case .subfolder:
                return item.subfolder ?? L10n.text("None")
            case .folderHierarchy:
                return item.subfolder ?? L10n.text("Source folder")
            case .fileType:
                return item.fileTypeLabel
            case .mediaKind:
                return item.mediaKind.localizedLabel
            case .camera:
                return item.cameraModel ?? L10n.text("Unknown")
            case .lens:
                return item.lensModel ?? L10n.text("Unknown")
            case .aperture:
                guard let aperture = item.aperture else { return L10n.text("Unknown aperture") }
                return "f/\(MetadataFormat.decimal(aperture))"
            case .shutterSpeed:
                guard let shutter = item.shutterSpeed else { return L10n.text("Unknown shutter speed") }
                return MetadataFormat.shutter(shutter)
            case .iso:
                guard let iso = item.iso else { return L10n.text("Unknown ISO") }
                return "ISO \(MetadataFormat.iso(iso))"
            case .duration:
                return item.duration.map { MediaDurationFormat.display($0) } ?? L10n.text("Unknown duration")
            case .videoResolution:
                return item.videoResolutionLabel ?? L10n.text("Unknown resolution")
            case .videoFrameRate:
                guard let frameRate = item.videoFrameRate else {
                    return L10n.text("Unknown frame rate")
                }
                return VideoMetadataFormat.frameRate(frameRate)
            case .videoCodec:
                return item.videoCodec ?? L10n.text("Unknown video codec")
            case .decision:
                switch item.ratingState {
                case .yes: return L10n.text("Yes")
                case .undecided: return L10n.text("Unmarked")
                case .mixed: return L10n.text("Mixed")
                case .no: return L10n.text("No")
                }
            case .starRating:
                switch item.starRatingState {
                case .unrated: return L10n.text("Unrated")
                case .stars(let rating):
                    return L10n.plural("%lld stars", rating.count)
                case .mixed: return L10n.text("Mixed")
                }
            case .colorLabel:
                switch item.colorLabelState {
                case .none: return L10n.text("None")
                case .label(let label): return label.localizedDisplayName
                case .mixed: return L10n.text("Mixed")
                }
            }
        }

        /// Stable identity for a Grid section: it survives filtering members in and
        /// out of the group.
        func groupID(for item: PhotoItem) -> PhotoGroup.ID {
            let value: PhotoGroup.ID.Value
            switch self {
            case .captureDate:
                value = .date(item.captureDay)
            case .name:
                value = .ungrouped
            case .subfolder:
                value = .text(item.subfolderLabel)
            case .folderHierarchy:
                value = .folderPath(FolderPath.identity(for: item))
            case .fileType:
                value = .text(item.fileTypeLabel)
            case .mediaKind:
                value = .mediaKind(item.mediaKind)
            case .camera:
                value = .text(item.cameraLabel)
            case .lens:
                value = .text(item.lensLabel)
            case .aperture:
                value = .numberBits(groupNumberBits(item.aperture))
            case .shutterSpeed:
                value = .numberBits(groupNumberBits(item.shutterSpeed))
            case .iso:
                value = .numberBits(groupNumberBits(item.iso))
            case .duration:
                value = .roundedDuration(roundedDurationBucket(item.duration))
            case .videoResolution:
                value = .text(item.videoResolutionLabel ?? "Unknown resolution")
            case .videoFrameRate:
                value = .numberBits(groupNumberBits(item.videoFrameRate))
            case .videoCodec:
                value = .text(item.videoCodec ?? "Unknown video codec")
            case .decision:
                value = .decision(item.ratingState)
            case .starRating:
                value = .stars(item.starRatingState)
            case .colorLabel:
                value = .color(item.colorLabelState)
            }
            return PhotoGroup.ID(key: self, value: value)
        }

        private func groupNumberBits(_ value: Double?) -> UInt64? {
            guard let value, value.isFinite else { return nil }
            // -0 and +0 are equal but have different bits.
            return (value == 0 ? 0.0 : value).bitPattern
        }

        private func roundedDurationBucket(_ value: TimeInterval?) -> Int? {
            MediaNumeric.roundedNonnegativeInt(value)
        }
    }
    /// A relative source directory with lossless identity: display strings would
    /// merge canonically equivalent Unicode folder names.
    struct FolderPath {
        private struct Component {
            let identity: Data
            let name: String
        }

        let identity: Data
        private let components: [Component]

        static func identity(for item: PhotoItem) -> Data {
            let path = item.primaryFile.id
            guard let separator = path.lastIndex(of: "/") else { return Data() }
            return Data(path[..<separator].utf8)
        }

        init(identity: Data) {
            self.identity = identity
            components = String(decoding: identity, as: UTF8.self)
                .split(separator: "/")
                .map {
                    let encodedName = String($0)
                    return Component(
                        identity: Data(encodedName.utf8),
                        name: encodedName.removingPercentEncoding ?? encodedName
                    )
                }
        }

        /// Depth first: a folder's own files precede its descendants. Reversing
        /// changes sibling order, never the tree.
        func isOrdered(before other: FolderPath, ascending: Bool) -> Bool {
            for (left, right) in zip(components, other.components) {
                guard left.identity != right.identity else { continue }
                let comparison = left.name.localizedStandardCompare(right.name)
                let precedes = comparison == .orderedSame
                    ? left.identity.lexicographicallyPrecedes(right.identity)
                    : comparison == .orderedAscending
                return ascending ? precedes : !precedes
            }
            return components.count < other.components.count
        }
    }

    var key: Key = .captureDate
    var ascending = true

    func areInOrder(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        keyOrder(a, b) ?? dateThenNameInOrder(a, b)
    }

    /// Nil when both photos have the same value.
    private func keyOrder(_ a: PhotoItem, _ b: PhotoItem) -> Bool? {
        switch key {
        case .captureDate: return valueOrder(a.captureDate, b.captureDate, ascending: ascending)
        case .name: return namesInOrder(a, b, ascending: ascending)
        case .subfolder: return textOrder(a.subfolder, b.subfolder)
        case .folderHierarchy:
            let aFolder = FolderPath(identity: FolderPath.identity(for: a))
            let bFolder = FolderPath(identity: FolderPath.identity(for: b))
            guard aFolder.identity != bFolder.identity else { return nil }
            return aFolder.isOrdered(before: bFolder, ascending: ascending)
        case .fileType: return textOrder(a.fileTypeLabel, b.fileTypeLabel)
        case .mediaKind: return valueOrder(a.mediaKind.sortOrder, b.mediaKind.sortOrder, ascending: ascending)
        case .camera: return textOrder(a.cameraModel, b.cameraModel)
        case .lens: return textOrder(a.lensModel, b.lensModel)
        case .aperture: return valueOrder(a.aperture, b.aperture, ascending: ascending)
        case .shutterSpeed: return valueOrder(a.shutterSpeed, b.shutterSpeed, ascending: ascending)
        case .iso: return valueOrder(a.iso, b.iso, ascending: ascending)
        case .duration: return valueOrder(a.duration, b.duration, ascending: ascending)
        case .videoResolution: return valueOrder(a.videoResolution, b.videoResolution, ascending: ascending)
        case .videoFrameRate: return valueOrder(a.videoFrameRate, b.videoFrameRate, ascending: ascending)
        case .videoCodec: return textOrder(a.videoCodec, b.videoCodec)
        case .decision: return valueOrder(decisionRank(a.ratingState), decisionRank(b.ratingState), ascending: ascending)
        case .starRating: return markOrder(starSortValue(a.starRatingState), starSortValue(b.starRatingState))
        case .colorLabel: return markOrder(colorSortValue(a.colorLabelState), colorSortValue(b.colorLabelState))
        }
    }

    private func decisionRank(_ state: PhotoItemRatingState) -> Int {
        switch state {
        case .yes: return 0
        case .undecided: return 1
        case .mixed: return 2
        case .no: return 3
        }
    }

    /// Bucket 1 holds missing and Mixed values. Only bucket 0 reverses.
    private func starSortValue(_ state: PhotoItemStarRatingState) -> (bucket: Int, rank: Int) {
        switch state {
        case .stars(let rating): return (0, rating.count)
        case .unrated: return (1, 0)
        case .mixed: return (1, 1)
        }
    }

    private func colorSortValue(_ state: PhotoItemColorLabelState) -> (bucket: Int, rank: Int) {
        switch state {
        case .label(let label):
            return (0, PhotoColorLabel.allCases.firstIndex(of: label) ?? 0)
        case .none: return (1, 0)
        case .mixed: return (1, 1)
        }
    }

    private func markOrder(_ a: (bucket: Int, rank: Int), _ b: (bucket: Int, rank: Int)) -> Bool? {
        guard a.bucket == b.bucket else { return a.bucket < b.bucket }
        return valueOrder(a.rank, b.rank, ascending: ascending || a.bucket != 0)
    }

    /// Finder-style: IMG_9 comes before IMG_10. Ties break on the stable id.
    private func namesInOrder(_ a: PhotoItem, _ b: PhotoItem, ascending: Bool) -> Bool {
        let comparison = a.displayName.localizedStandardCompare(b.displayName)
        if comparison != .orderedSame {
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        return a.id < b.id
    }

    /// The tie-break is independent of the primary direction, so repeated sorts
    /// are stable.
    private func dateThenNameInOrder(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        valueOrder(a.captureDate, b.captureDate, ascending: true) ?? namesInOrder(a, b, ascending: true)
    }

    /// Missing values go last in either direction.
    private func valueOrder<Value: Comparable>(_ a: Value?, _ b: Value?, ascending: Bool) -> Bool? {
        guard let a, let b else { return (a == nil) == (b == nil) ? nil : b == nil }
        guard a != b else { return nil }
        return ascending ? a < b : a > b
    }

    private func textOrder(_ a: String?, _ b: String?) -> Bool? {
        guard let a, let b else { return (a == nil) == (b == nil) ? nil : b == nil }
        let comparison = a.localizedStandardCompare(b)
        guard comparison != .orderedSame else { return nil }
        return comparison == (ascending ? .orderedAscending : .orderedDescending)
    }
}

/// One run of visible photos with the same value of the active sort key.
/// `title` is nil when no header is drawn.
struct PhotoGroup: Equatable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        enum Value: Hashable, Sendable {
            case ungrouped
            case date(Date?)
            case text(String)
            case folderPath(Data)
            case mediaKind(MediaKind)
            case numberBits(UInt64?)
            case roundedDuration(Int?)
            case decision(PhotoItemRatingState)
            case stars(PhotoItemStarRatingState)
            case color(PhotoItemColorLabelState)
        }

        let key: PhotoSort.Key?
        let value: Value

        static let ungrouped = ID(key: nil, value: .ungrouped)
    }

    let id: ID
    let title: String?
    let indices: [Int]
}
