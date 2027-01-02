import Foundation

enum DateFilterMode: Hashable {
    case range
    case specificYears
    case specificDates
}

enum QualityCueKind: String, CaseIterable, Hashable, Sendable {
    case highISO
    case slowShutter
    case highlightClipping
    case shadowClipping

    var title: String {
        switch self {
        case .highISO: return L10n.text("High ISO")
        case .slowShutter: return L10n.text("Slow shutter")
        case .highlightClipping: return L10n.text("Near-white area")
        case .shadowClipping: return L10n.text("Near-black area")
        }
    }

    var symbol: String {
        switch self {
        case .highISO: return "aqi.medium"
        case .slowShutter: return "timer"
        case .highlightClipping: return "sun.max"
        case .shadowClipping: return "moon"
        }
    }
}

/// One number range, such as the aperture. `isEnabled` becomes true only when the
/// range is narrower than what the folder offers; it is not a UI toggle.
struct NumericRangeFilter: Equatable {
    var isEnabled = false
    var from = 0.0
    var to = 0.0

    /// An untouched range grows to the new span; a narrowed one survives a rescan,
    /// clamped to it.
    mutating func fit(to available: ClosedRange<Double>?) {
        guard let available else { self = NumericRangeFilter(); return }
        from = isEnabled ? min(max(from, available.lowerBound), available.upperBound) : available.lowerBound
        to = isEnabled ? min(max(to, available.lowerBound), available.upperBound) : available.upperBound
        isEnabled = from != available.lowerBound || to != available.upperBound
    }

    /// Nil accepts everything.
    func accepted(allowingZero: Bool = false) -> ClosedRange<Double>? {
        guard isEnabled, from.isFinite, to.isFinite, allowingZero ? from >= 0 : from > 0, from <= to else { return nil }
        return from...to
    }
}

struct PhotoFilter: Equatable {
    /// Any selected cue matches; the result intersects every other facet.
    var selectedQualityCues: Set<QualityCueKind> = []
    var searchText = ""
    /// Each `Enabled` flag becomes true only when the user narrows that range or
    /// unchecks a date. They are not UI toggles.
    var dateEnabled = false
    var dateMode: DateFilterMode = .range
    var dateFrom = Date()
    var dateTo = Date()
    /// Exclusion sets keep newly discovered values visible after a refresh.
    var excludedDates: Set<Date> = []
    var excludesUnknownDate = false
    var excludedYears: Set<CaptureYear> = []
    var excludesUnknownYear = false
    /// Kept while another mode is active, so a refresh clamps the Range bounds
    /// instead of resetting them. `SessionStore.normalizeDateFilter` maintains it.
    var dateRangeIsNarrowed = false
    var aperture = NumericRangeFilter()
    var shutter = NumericRangeFilter()
    var iso = NumericRangeFilter()
    var duration = NumericRangeFilter()
    var videoFrameRate = NumericRangeFilter()
    var excludedMediaKinds: Set<MediaKind> = []
    var excludedTypes: Set<String> = []
    var excludedCameras: Set<String> = []
    var excludedLenses: Set<String> = []
    var excludedFilmSimulations: Set<FujiFilmSimulation> = []
    /// The video facets affect only videos, and only once narrowed.
    var excludedVideoResolutions: Set<String> = []
    var excludedVideoCodecs: Set<String> = []
    /// "None" is the folder root.
    var excludedSubfolders: Set<String> = []
    var excludedDecisionStates: Set<PhotoItemRatingState> = []
    var excludedStarStates: Set<PhotoItemStarRatingState> = []
    var excludedColorStates: Set<PhotoItemColorLabelState> = []
    /// One area of the map, or everything without a location.
    var place: PlaceFilter?

    var isActive: Bool {
        !selectedQualityCues.isEmpty || !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || dateEnabled
            || aperture.isEnabled || shutter.isEnabled || iso.isEnabled
            || duration.isEnabled || videoFrameRate.isEnabled
            || excludesAnyFacet
            || place != nil
    }

    var excludesAnyFacet: Bool {
        excludesFileFacet || !excludedDecisionStates.isEmpty || !excludedStarStates.isEmpty
            || !excludedColorStates.isEmpty
    }

    var excludesFileFacet: Bool {
        !excludedMediaKinds.isEmpty || !excludedTypes.isEmpty
            || !excludedCameras.isEmpty || !excludedLenses.isEmpty
            || !excludedFilmSimulations.isEmpty || !excludedVideoResolutions.isEmpty
            || !excludedVideoCodecs.isEmpty || !excludedSubfolders.isEmpty
    }
}

/// Work shared by the whole list (date bounds, query) is done once.
struct PreparedPhotoFilter {
    let filter: PhotoFilter
    /// As bits, so the decision-only path skips hashing.
    private let excludedDecisionBits: UInt8
    /// One check instead of eight for an item that no such facet can hide.
    private let excludesFileFacet: Bool
    let dateRange: Range<Date>?
    let usesSpecificDates: Bool
    let usesSpecificYears: Bool
    let apertureRange: ClosedRange<Double>?
    let shutterRange: ClosedRange<Double>?
    let isoRange: ClosedRange<Double>?
    let durationRange: ClosedRange<Double>?
    let videoFrameRateRange: ClosedRange<Double>?
    let searchTokens: [Substring]
    /// UTF-8 bytes of every search token when all are printable ASCII. Nil sends
    /// every item through the general matcher.
    private let printableASCIISearchTokens: [[UInt8]]?

    init(_ filter: PhotoFilter, calendar: Calendar = .current) {
        self.filter = filter
        excludedDecisionBits = filter.excludedDecisionStates.reduce(0) { $0 | $1.filterBit }
        excludesFileFacet = filter.excludesFileFacet
        usesSpecificDates = filter.dateEnabled && filter.dateMode == .specificDates
        usesSpecificYears = filter.dateEnabled && filter.dateMode == .specificYears
        if filter.dateEnabled, filter.dateMode == .range,
           let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: filter.dateTo)) {
            dateRange = calendar.startOfDay(for: filter.dateFrom)..<end
        } else {
            dateRange = nil
        }
        apertureRange = filter.aperture.accepted()
        shutterRange = filter.shutter.accepted()
        isoRange = filter.iso.accepted()
        durationRange = filter.duration.accepted(allowingZero: true)
        videoFrameRateRange = filter.videoFrameRate.accepted()
        let query = PhotoItem.normalizeForSearch(filter.searchText.trimmingCharacters(in: .whitespaces))
        searchTokens = query.split(whereSeparator: \.isWhitespace)
        printableASCIISearchTokens = Self.printableASCIIBytes(of: searchTokens)
    }

    func matches(_ item: PhotoItem) -> Bool {
        if excludesFileFacet, !matchesFileFacets(item) { return false }
        if let place = filter.place, !place.matches(item) { return false }
        if !filter.excludedStarStates.isEmpty || !filter.excludedColorStates.isEmpty {
            let metadata = item.metadataState
            if filter.excludedDecisionStates.contains(metadata.decision) { return false }
            if filter.excludedStarStates.contains(metadata.stars) { return false }
            if filter.excludedColorStates.contains(metadata.color) { return false }
        } else if excludedDecisionBits != 0,
                  excludedDecisionBits & item.ratingState.filterBit != 0 {
            return false
        }
        if let dateRange {
            guard let date = item.captureDate, dateRange.contains(date) else { return false }
        }
        if usesSpecificDates {
            if let day = item.captureDay {
                if filter.excludedDates.contains(day) { return false }
            } else if filter.excludesUnknownDate {
                return false
            }
        }
        if usesSpecificYears {
            if let year = item.captureYear {
                if filter.excludedYears.contains(year) { return false }
            } else if filter.excludesUnknownYear {
                return false
            }
        }
        if let apertureRange {
            guard let aperture = item.aperture, apertureRange.contains(aperture) else { return false }
        }
        if let shutterRange {
            guard let shutterSpeed = item.shutterSpeed, shutterRange.contains(shutterSpeed) else { return false }
        }
        if let isoRange {
            guard let iso = item.iso, isoRange.contains(iso) else { return false }
        }
        if let durationRange {
            guard let duration = item.duration, durationRange.contains(duration) else { return false }
        }
        if let videoFrameRateRange {
            guard item.isVideo,
                  let frameRate = item.videoFrameRate,
                  videoFrameRateRange.contains(frameRate)
            else { return false }
        }
        return matchesSearch(item.searchableText)
    }

    private func matchesFileFacets(_ item: PhotoItem) -> Bool {
        // An empty facet excludes nothing; skip deriving its label.
        if !filter.excludedMediaKinds.isEmpty, filter.excludedMediaKinds.contains(item.mediaKind) { return false }
        if !filter.excludedTypes.isEmpty, filter.excludedTypes.contains(item.fileTypeLabel) { return false }
        if !filter.excludedCameras.isEmpty, filter.excludedCameras.contains(item.cameraLabel) { return false }
        if !filter.excludedLenses.isEmpty, filter.excludedLenses.contains(item.lensLabel) { return false }
        if !filter.excludedFilmSimulations.isEmpty,
           filter.excludedFilmSimulations.contains(item.filmSimulationFacet) { return false }
        if !filter.excludedVideoResolutions.isEmpty {
            guard item.isVideo else { return false }
            if filter.excludedVideoResolutions.contains(
                item.videoResolutionLabel ?? "Unknown resolution"
            ) { return false }
        }
        if !filter.excludedVideoCodecs.isEmpty {
            guard item.isVideo else { return false }
            if filter.excludedVideoCodecs.contains(item.videoCodec ?? "Unknown video codec") {
                return false
            }
        }
        if !filter.excludedSubfolders.isEmpty, filter.excludedSubfolders.contains(item.subfolderLabel) { return false }
        return true
    }

    /// In printable ASCII each byte is one Character, so a byte search gives
    /// exactly the general matcher's answer.
    func matchesSearch(_ text: String) -> Bool {
        if searchTokens.isEmpty { return true }
        if let printableASCIISearchTokens,
           let result = Self.printableASCIIMatch(text, tokens: printableASCIISearchTokens) {
            return result
        }
        return Self.generalSearchMatch(text, tokens: searchTokens)
    }

    static func generalSearchMatch(_ text: String, tokens: [Substring]) -> Bool {
        for token in tokens where !text.contains(token) {
            return false
        }
        return true
    }

    static func printableASCIIBytes(of tokens: [Substring]) -> [[UInt8]]? {
        var result: [[UInt8]] = []
        result.reserveCapacity(tokens.count)
        for token in tokens {
            let bytes = Array(token.utf8)
            guard !bytes.isEmpty, bytes.allSatisfy(isPrintableASCII) else { return nil }
            result.append(bytes)
        }
        return result
    }

    /// nil when `text` is not contiguous printable ASCII.
    static func printableASCIIMatch(_ text: String, tokens: [[UInt8]]) -> Bool? {
        text.utf8.withContiguousStorageIfAvailable { haystack -> Bool? in
            guard haystack.allSatisfy(isPrintableASCII) else { return nil }
            for token in tokens {
                guard token.count <= haystack.count,
                      let base = haystack.baseAddress else { return false }
                let found = token.withUnsafeBytes { needle in
                    memmem(base, haystack.count, needle.baseAddress!, needle.count) != nil
                }
                if !found { return false }
            }
            return true
        } ?? nil
    }

    @inline(__always)
    private static func isPrintableASCII(_ byte: UInt8) -> Bool {
        byte &- 0x20 < 0x5F
    }
}
