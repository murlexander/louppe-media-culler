import Foundation

/// What Info shows for several selected items, from scan metadata only.
struct PhotoSelectionSummary: Equatable {
    let count: Int
    let fileCount: Int
    let photoCount: Int
    let videoCount: Int
    let audioCount: Int
    let textCount: Int
    let cameras: [String]
    let lenses: [String]
    let filmSimulations: [String]
    let captureDayRange: ClosedRange<Date>?
    let unknownDateCount: Int
    let totalBytes: Int64
    let fileTypes: [String]

    init(items: [PhotoItem]) {
        self.init(items: items, selected: items.indices)
    }

    /// One pass that copies no photo's record. `selected` holds valid indices.
    init(items: [PhotoItem], selected: some Collection<Int>) {
        var fileCount = 0, unknownDateCount = 0
        var kinds: [MediaKind: Int] = [:]
        var cameras = Set<String?>(), lenses = Set<String?>(), fileTypes = Set<String>()
        var filmSimulations = Set<FujiFilmSimulation>()
        var captureDayRange: ClosedRange<Date>?
        var totalBytes: Int64 = 0
        for index in selected {
            fileCount += items[index].pairedFile == nil ? 1 : 2
            kinds[items[index].mediaKind, default: 0] += 1
            cameras.insert(items[index].cameraModel)
            lenses.insert(items[index].lensModel)
            if let film = items[index].filmSimulation { filmSimulations.insert(film) }
            fileTypes.insert(items[index].fileTypeLabel)
            if let day = items[index].captureDay {
                captureDayRange = captureDayRange.map { min($0.lowerBound, day)...max($0.upperBound, day) } ?? day...day
            } else {
                unknownDateCount += 1
            }
            let (sum, overflowed) = totalBytes.addingReportingOverflow(items[index].totalFileSize)
            totalBytes = overflowed ? Int64.max : sum
        }
        count = selected.count
        self.fileCount = fileCount
        photoCount = kinds[.photo] ?? 0
        videoCount = kinds[.video] ?? 0
        audioCount = kinds[.audio] ?? 0
        textCount = kinds[.text] ?? 0
        self.cameras = Self.distinctMetadataLabels(cameras)
        self.lenses = Self.distinctMetadataLabels(lenses)
        self.filmSimulations = Set(filmSimulations.map(\.label)).sorted(by: Self.localizedOrder)
        self.captureDayRange = captureDayRange
        self.unknownDateCount = unknownDateCount
        self.totalBytes = totalBytes
        self.fileTypes = fileTypes.sorted(by: Self.localizedOrder)
    }

    private static func distinctMetadataLabels(_ values: Set<String?>) -> [String] {
        var known = Set<String>()
        var hasUnknown = false
        for value in values {
            if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                known.insert(value)
            } else {
                hasUnknown = true
            }
        }
        var result = known.sorted(by: localizedOrder)
        if hasUnknown { result.append(L10n.text("Unknown")) }
        return result
    }

    private static func localizedOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}
