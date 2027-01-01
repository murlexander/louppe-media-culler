import Foundation
import OSLog

/// Pure, non-observable session indexing state.
///
/// `SessionStore` remains the UI-facing source of truth, but delegates
/// structure-dependent lookup work here so sorting, filtering, grouping, and
/// navigation maps can be tested without creating a window or observable
/// object. The item array itself stays owned by `SessionStore`.
struct PreparedSessionIndex: Sendable {
    private static let signposter = OSSignposter(
        subsystem: "com.alexandermarkin.louppe",
        category: "Session Index"
    )

    struct VisibleLocation: Equatable, Sendable {
        let position: Int
        let groupIndex: Int
        let positionInGroup: Int
    }

    /// Stable Browser identity prepared only when visibility changes. Keeping
    /// this beside `visibleIndices` avoids rebuilding an O(N) id/index array
    /// every time a rating or loading indicator publishes the store.
    struct VisibleEntry: Identifiable, Equatable, Sendable {
        let id: String
        let index: Int
    }

    /// Grid sections borrow the Browser's prepared entries. Slices preserve
    /// stable photo identity without allocating another entry for every tile.
    struct VisibleGroup: Identifiable, Equatable, Sendable {
        let id: PhotoGroup.ID
        let title: String?
        let entries: ArraySlice<VisibleEntry>
    }

    private struct SortRanks: Sendable {
        let itemRanks: [Int]
        /// The final bucket is always the missing-value bucket.
        let counts: [Int]
    }

    private(set) var sortedIndices: [Int] = [] {
        didSet {
            sortPositions = Array(repeating: .max, count: sortedIndices.count)
            for (position, index) in sortedIndices.enumerated() where sortPositions.indices.contains(index) {
                sortPositions[index] = position
            }
        }
    }
    /// Prepared once per sort, so a small folder scope never scans the full
    /// archive to recover its ordering.
    private var sortPositions: [Int] = []
    /// Immutable capture-date/name/ID order for the current item structure.
    /// Review metadata mutations share small stores and cannot change this order.
    private var chronologicalIndices: [Int]?
    /// Built at the first sort by a key, retired with the item structure.
    private var sortRanks: [PhotoSort: SortRanks] = [:]
    /// Item-indexed bucket ranks from the latest finite metadata sort. Ranks map
    /// one-to-one to that key's group values, so grouping compares bytes
    /// instead of reading lock-backed metadata twice more per visible photo.
    /// Any sort rebuild replaces them; every review-metadata change re-sorts.
    private var metadataSortRanks: (key: PhotoSort.Key, ranks: [UInt8])?
    /// Item-indexed IDs from the facet pass (`SessionOpeningFacets`): equal
    /// IDs mean equal `subfolderLabel`s, so grouping compares integers instead
    /// of bridged path strings. Retired with the item structure.
    private var subfolderGroupIDs: [UInt32]?
    private var hasPreparedPresentation = false
    private var preparedGroupingKey: PhotoSort.Key?
    private(set) var itemIndexByID: [String: Int] = [:]
    private(set) var visibleIndices: [Int] = []
    private(set) var visibleEntries: [VisibleEntry] = []
    private(set) var visibleGridGroups: [VisibleGroup] = []
    private(set) var visibleGroups: [PhotoGroup] = []
    private(set) var visibleGroupTitles: [Int: String] = [:]
    private(set) var visibleLocations: [Int: VisibleLocation] = [:]

    /// `subfolderGroupIDs` must come from the facet pass over these exact
    /// items; an incomplete (cancelled) pass falls back to comparing labels.
    mutating func rebuildItems(
        _ items: [PhotoItem],
        sort: PhotoSort,
        subfolderGroupIDs: [UInt32]? = nil
    ) {
        let interval = Self.signposter.beginInterval("Rebuild Item Index")
        defer {
            Self.signposter.endInterval("Rebuild Item Index", interval)
        }
        var indicesByID: [String: Int] = [:]
        indicesByID.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            indicesByID[item.id] = index
        }
        itemIndexByID = indicesByID
        invalidateItemOrder()
        if let subfolderGroupIDs { adoptSubfolderGroupIDs(subfolderGroupIDs) }
        chronologicalIndices = Self.chronologicalOrder(for: items)
        rebuildPreparedSort(items, sort: sort)
    }

    /// For IDs that arrive after `rebuildItems` over the same items.
    mutating func adoptSubfolderGroupIDs(_ ids: [UInt32]) {
        if ids.count == itemIndexByID.count { subfolderGroupIDs = ids }
    }

    /// Pure entry point for arbitrary input, including a different permutation
    /// or same-count replacement. It never trusts an earlier item's chronology.
    mutating func rebuildSort(
        _ items: [PhotoItem],
        sort: PhotoSort
    ) {
        invalidateItemOrder()
        rebuildPreparedSort(items, sort: sort)
    }

    /// Call when immutable items change, before any sort-only projection. The
    /// structural owner still rebuilds ID/maps through `rebuildItems` as usual.
    mutating func invalidateItemOrder() {
        chronologicalIndices = nil
        sortRanks = [:]
        metadataSortRanks = nil
        subfolderGroupIDs = nil
        hasPreparedPresentation = false
    }

    /// Sort-only entry point for the item structure prepared by `rebuildItems`.
    /// Callers must invalidate/rebuild after replacing, reordering or enriching
    /// immutable items. Ratings, stars and colors do not invalidate chronology.
    mutating func rebuildPreparedSort(
        _ items: [PhotoItem],
        sort: PhotoSort
    ) {
        let interval = Self.signposter.beginInterval("Sort Session")
        defer {
            Self.signposter.endInterval("Sort Session", interval)
        }
        metadataSortRanks = nil
        if sort == PhotoSort() {
            sortedIndices = preparedChronologicalOrder(for: items)
            return
        }
        switch sort.key {
        case .decision, .starRating, .colorLabel:
            rebuildMetadataSort(items, sort: sort)
        case .name:
            sortedIndices = items.indices.sorted {
                sort.areInOrder(items[$0], items[$1])
            }
        default:
            rebuildRankedSort(items, sort: sort)
        }
    }

    private mutating func preparedChronologicalOrder(for items: [PhotoItem]) -> [Int] {
        if let chronologicalIndices, chronologicalIndices.count == items.count {
            return chronologicalIndices
        }
        let order = Self.chronologicalOrder(for: items)
        chronologicalIndices = order
        return order
    }

    /// Localized comparisons scale with distinct values, not photo pairs.
    /// Equal localized values share a rank, including different spellings;
    /// their final order must come solely from canonical chronology/name/ID.
    private static func stringSortRanks(
        for items: [PhotoItem], key: PhotoSort.Key
    ) -> SortRanks {
        // Swift String equality merges canonical Unicode spellings, whereas
        // localizedStandardCompare can distinguish their exact encodings.
        // Deduplicate exact encodings first; merge only comparator-equal ranks.
        var values: [String] = []
        let itemValues: [Int?]
        if key == .subfolder {
            // Subfolders are bridged NSStrings: compare their UTF-16 units
            // literally instead of copying UTF-8 bytes per item.
            var valueIndices: [ExactUTF16: Int] = [:]
            itemValues = items.map { item -> Int? in
                guard let value = item.subfolder else { return nil }
                let identity = ExactUTF16(value as NSString)
                if let index = valueIndices[identity] { return index }
                let index = values.count
                values.append(value)
                valueIndices[identity] = index
                return index
            }
        } else {
            func label(_ item: PhotoItem) -> String? {
                switch key {
                case .camera: item.cameraModel
                case .lens: item.lensModel
                case .videoCodec: item.videoCodec
                default: item.fileTypeLabel
                }
            }
            var valueIndices: [Data: Int] = [:]
            itemValues = items.map { item -> Int? in
                guard let value = label(item) else { return nil }
                let identity = Data(value.utf8)
                if let index = valueIndices[identity] { return index }
                let index = values.count
                values.append(value)
                valueIndices[identity] = index
                return index
            }
        }
        let orderedValues = values.indices.sorted {
            values[$0].localizedStandardCompare(values[$1]) == .orderedAscending
        }
        var valueRanks = Array(repeating: 0, count: values.count)
        var rank = -1
        var previous: String?
        for index in orderedValues {
            let value = values[index]
            if previous == nil || previous!.localizedStandardCompare(value) != .orderedSame {
                rank += 1
            }
            valueRanks[index] = rank
            previous = value
        }
        let missingRank = rank + 1
        var counts = Array(repeating: 0, count: missingRank + 1)
        let itemRanks = itemValues.map { valueIndex in
            let itemRank = valueIndex.map { valueRanks[$0] } ?? missingRank
            counts[itemRank] += 1
            return itemRank
        }
        return SortRanks(itemRanks: itemRanks, counts: counts)
    }

    /// Literal UTF-16 identity (composed and decomposed spellings differ).
    /// `NSString.hash` samples only parts of long strings, so many long paths
    /// differing in the middle would share one bucket; this hashes every unit.
    private struct ExactUTF16: Hashable {
        let string: NSString

        init(_ string: NSString) { self.string = string }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.string.isEqual(rhs.string) }

        func hash(into hasher: inout Hasher) {
            let length = string.length
            withUnsafeTemporaryAllocation(of: unichar.self, capacity: length) { buffer in
                guard let base = buffer.baseAddress else { return }
                string.getCharacters(base, range: NSRange(location: 0, length: length))
                hasher.combine(bytes: UnsafeRawBufferPointer(buffer))
            }
            hasher.combine(length)
        }
    }

    /// Equal values share a rank, like equal localized strings.
    private static func valueRanks<Value: Comparable>(_ values: [Value?]) -> SortRanks {
        let order = values.indices.filter { values[$0] != nil }.sorted { values[$0]! < values[$1]! }
        var itemRanks = Array(repeating: 0, count: values.count)
        var counts: [Int] = []
        var previous: Value?
        for index in order {
            if values[index] != previous { counts.append(0) }
            previous = values[index]
            itemRanks[index] = counts.count - 1
            counts[counts.count - 1] += 1
        }
        for index in values.indices where values[index] == nil { itemRanks[index] = counts.count }
        counts.append(values.count - order.count)
        return SortRanks(itemRanks: itemRanks, counts: counts)
    }

    private static func ranks(for items: [PhotoItem], sort: PhotoSort) -> SortRanks {
        switch sort.key {
        case .captureDate: valueRanks(items.map(\.captureDate))
        case .mediaKind: valueRanks(items.map(\.mediaKind.sortOrder))
        case .aperture: valueRanks(items.map(\.aperture))
        case .shutterSpeed: valueRanks(items.map(\.shutterSpeed))
        case .iso: valueRanks(items.map(\.iso))
        case .duration: valueRanks(items.map(\.duration))
        case .videoResolution: valueRanks(items.map(\.videoResolution))
        case .videoFrameRate: valueRanks(items.map(\.videoFrameRate))
        case .folderHierarchy: folderRanks(for: items, ascending: sort.ascending)
        default: stringSortRanks(for: items, key: sort.key)
        }
    }

    /// Direction only changes the order of the buckets, except for folders:
    /// their ranks already include it, because parents always come first.
    private static func rankKey(_ sort: PhotoSort) -> PhotoSort {
        sort.key == .folderHierarchy ? sort : PhotoSort(key: sort.key, ascending: true)
    }

    private func preparedRanks(for sort: PhotoSort, itemCount: Int) -> SortRanks? {
        guard let ranks = sortRanks[Self.rankKey(sort)], ranks.itemRanks.count == itemCount else { return nil }
        return ranks
    }

    private mutating func rebuildRankedSort(_ items: [PhotoItem], sort: PhotoSort) {
        let ranks = preparedRanks(for: sort, itemCount: items.count) ?? Self.ranks(for: items, sort: sort)
        sortRanks[Self.rankKey(sort)] = ranks
        let missingRank = ranks.counts.count - 1
        var positions = Array(repeating: 0, count: ranks.counts.count)
        var offset = 0
        if sort.ascending || sort.key == .folderHierarchy {
            for rank in 0..<missingRank {
                positions[rank] = offset
                offset += ranks.counts[rank]
            }
        } else {
            for rank in (0..<missingRank).reversed() {
                positions[rank] = offset
                offset += ranks.counts[rank]
            }
        }
        positions[missingRank] = offset
        var result = Array(repeating: 0, count: items.count)
        for index in preparedChronologicalOrder(for: items) {
            let rank = ranks.itemRanks[index]
            result[positions[rank]] = index
            positions[rank] += 1
        }
        sortedIndices = result
    }

    /// Scans normally arrive canonical, so verify once in O(N). Exceptional
    /// reconstruction and pure callers may supply any permutation; normalize
    /// those with the same comparator instead of assuming raw array order.
    private static func chronologicalOrder(for items: [PhotoItem]) -> [Int] {
        let chronological = PhotoSort()
        let indices = Array(items.indices)
        for index in items.indices.dropFirst() {
            if chronological.areInOrder(items[index], items[index - 1]) {
                return indices.sorted {
                    chronological.areInOrder(items[$0], items[$1])
                }
            }
        }
        return indices
    }

    /// Finite review values use a stable linear pass over canonical chronology.
    /// Direction changes the value buckets only: equal values retain oldest,
    /// Finder-name and exact-ID order. Missing stars/colors precede Mixed and
    /// stay last in either direction, matching `PhotoSort`.
    private mutating func rebuildMetadataSort(_ items: [PhotoItem], sort: PhotoSort) {
        let chronological = preparedChronologicalOrder(for: items)
        let valueCount = sort.key == .decision ? 4 : (
            sort.key == .starRating ? StarRating.allCases.count : PhotoColorLabel.allCases.count
        )
        let bucketCount = sort.key == .decision ? valueCount : valueCount + 2
        var buckets = Array(repeating: [Int](), count: bucketCount)
        var ranks = [UInt8](repeating: 0, count: items.count)
        for index in chronological {
            let metadata = items[index].metadataState
            let rank: Int
            switch sort.key {
            case .decision:
                let natural: Int
                switch metadata.decision {
                case .yes: natural = 0
                case .undecided: natural = 1
                case .mixed: natural = 2
                case .no: natural = 3
                }
                rank = sort.ascending ? natural : valueCount - 1 - natural
            case .starRating:
                switch metadata.stars {
                case .stars(let value):
                    rank = sort.ascending ? value.count - 1 : valueCount - value.count
                case .unrated: rank = valueCount
                case .mixed: rank = valueCount + 1
                }
            case .colorLabel:
                switch metadata.color {
                case .label(let label):
                    let natural = PhotoColorLabel.allCases.firstIndex(of: label)!
                    rank = sort.ascending ? natural : valueCount - 1 - natural
                case .none: rank = valueCount
                case .mixed: rank = valueCount + 1
                }
            default:
                preconditionFailure("A finite metadata key is required")
            }
            buckets[rank].append(index)
            ranks[index] = UInt8(rank)
        }
        var result: [Int] = []
        result.reserveCapacity(items.count)
        for bucket in buckets { result.append(contentsOf: bucket) }
        sortedIndices = result
        metadataSortRanks = (sort.key, ranks)
    }

    /// Ranks prepared by the latest sort for this exact grouping key.
    private func preparedMetadataRanks(for key: PhotoSort.Key, itemCount: Int) -> [UInt8]? {
        guard let metadataSortRanks, metadataSortRanks.key == key,
              metadataSortRanks.ranks.count == itemCount else { return nil }
        return metadataSortRanks.ranks
    }

    /// Compare each distinct directory only once, then sort by small ranks.
    /// Large folders should not repeatedly split paths or perform localized
    /// component comparisons for every pair of photos in the sort.
    private static func folderRanks(for items: [PhotoItem], ascending: Bool) -> SortRanks {
        var folderIndexByIdentity: [Data: Int] = [:]
        var folders: [PhotoSort.FolderPath] = []
        let itemFolders = items.map { item in
            let identity = PhotoSort.FolderPath.identity(for: item)
            if let index = folderIndexByIdentity[identity] { return index }
            let index = folders.count
            folderIndexByIdentity[identity] = index
            folders.append(PhotoSort.FolderPath(identity: identity))
            return index
        }
        let orderedFolders = folders.indices.sorted {
            folders[$0].isOrdered(before: folders[$1], ascending: ascending)
        }
        var ranks = Array(repeating: 0, count: folders.count)
        for (rank, index) in orderedFolders.enumerated() { ranks[index] = rank }
        // Every photo has a folder, so the missing-value bucket stays empty.
        var counts = Array(repeating: 0, count: folders.count + 1)
        let itemRanks = itemFolders.map { folder in
            counts[ranks[folder]] += 1
            return ranks[folder]
        }
        return SortRanks(itemRanks: itemRanks, counts: counts)
    }

    mutating func applyFilter(
        _ filter: PhotoFilter,
        to items: [PhotoItem],
        sort: PhotoSort,
        isGroupingEnabled: Bool,
        qualityCueMatches: [QualityCueMatch]? = nil,
        candidateIndices: [Int]? = nil
    ) {
        let interval = Self.signposter.beginInterval("Filter Session")
        defer {
            Self.signposter.endInterval("Filter Session", interval)
        }
        let prepared = PreparedPhotoFilter(filter)
        let unrestricted = prepared.isUnrestricted
        let ordered = candidateIndices.map(orderedCandidates) ?? sortedIndices
        let matches: [Int]
        if let qualityCueMatches, !filter.selectedQualityCues.isEmpty {
            precondition(qualityCueMatches.count == items.count, "Cue matches must follow the item structure")
            let selected = QualityCueMatch(filter.selectedQualityCues)
            matches = ordered.filter {
                !qualityCueMatches[$0].intersection(selected).isEmpty
                    && (unrestricted || prepared.matches(items[$0]))
            }
        } else if unrestricted {
            matches = ordered
        } else {
            matches = ordered.filter { prepared.matches(items[$0]) }
        }
        if matches != visibleIndices {
            visibleIndices = matches
            hasPreparedPresentation = false
        }
        rebuildGroups(
            for: items,
            sort: sort,
            isGroupingEnabled: isGroupingEnabled
        )
    }

    /// Invalid/stale/duplicate candidates fail closed rather than indexing a
    /// different generation. Folder membership is an input, never sort authority.
    func orderedCandidates(_ candidates: [Int]) -> [Int] {
        var isCandidate = [Bool](repeating: false, count: sortPositions.count)
        var unique: [Int] = []
        for index in candidates
        where isCandidate.indices.contains(index) && sortPositions[index] != .max && !isCandidate[index] {
            isCandidate[index] = true
            unique.append(index)
        }
        // Past this share of the library, one pass in order beats a sort.
        if unique.count > sortedIndices.count / 16 { return sortedIndices.filter { isCandidate[$0] } }
        return unique.sorted { sortPositions[$0] < sortPositions[$1] }
    }

    mutating func rebuildGroups(
        for items: [PhotoItem],
        sort: PhotoSort,
        isGroupingEnabled: Bool
    ) {
        let groupingKey = isGroupingEnabled && sort.key != .name ? sort.key : nil
        if hasPreparedPresentation, groupingKey == preparedGroupingKey,
           mutableGroupsAreUnchanged(for: items, key: groupingKey) {
            return
        }
        let interval = Self.signposter.beginInterval("Build Visible Groups")
        defer {
            Self.signposter.endInterval("Build Visible Groups", interval)
        }
        visibleGroups = makeGroups(
            for: items,
            sort: sort,
            isGroupingEnabled: isGroupingEnabled
        )
        rebuildVisiblePresentation(for: items)
        preparedGroupingKey = groupingKey
        hasPreparedPresentation = true
    }

    /// Review values can change even when sorting yields identical indices
    /// (for example, rating every visible photo Yes). Verify their actual
    /// values before reusing group identities, titles and position maps.
    private func mutableGroupsAreUnchanged(for items: [PhotoItem], key: PhotoSort.Key?) -> Bool {
        guard let key, key.isReviewMetadata else {
            return true
        }
        if let ranks = preparedMetadataRanks(for: key, itemCount: items.count) {
            // Equal ranks share one value; the first member proves which.
            return visibleGroups.allSatisfy { group in
                guard let first = group.indices.first,
                      key.groupID(for: items[first]) == group.id else { return false }
                let rank = ranks[first]
                return group.indices.allSatisfy { ranks[$0] == rank }
            }
        }
        return visibleGroups.allSatisfy { group in
            group.indices.allSatisfy { key.groupID(for: items[$0]) == group.id }
        }
    }

    /// Projects one already-filtered session into a review-only group layout.
    /// The analyzer owns stable item IDs; this index maps them back into the
    /// current item generation. Capture bursts retain partially filtered
    /// membership (even one remaining member) with full/visible counts; exact
    /// and similar groups still require two visible members. The original sorted
    /// list remains untouched, so leaving grouped review is a cheap rebuild.
    mutating func applyGroupedReview(
        _ reviewGroups: [DuplicateBurstAnalysis.Group],
        to items: [PhotoItem]
    ) {
        // Review groups replace the normal layout, even when all items survive.
        // The next ordinary filter/group rebuild must restore normal sections.
        hasPreparedPresentation = false
        guard !reviewGroups.isEmpty, !visibleIndices.isEmpty else {
            visibleIndices = []
            visibleGroups = []
            rebuildVisiblePresentation(for: items)
            return
        }

        let visibleSet = Set(visibleIndices)
        let normalPosition = Dictionary(
            uniqueKeysWithValues: visibleIndices.enumerated().map {
                ($0.element, $0.offset)
            }
        )
        var projectedGroups: [PhotoGroup] = []
        var seenIndices = Set<Int>()
        for reviewGroup in reviewGroups {
            let indices = reviewGroup.itemIDs.compactMap(itemIndex(forID:))
                .filter { visibleSet.contains($0) && !seenIndices.contains($0) }
                .sorted {
                    (normalPosition[$0] ?? .max) < (normalPosition[$1] ?? .max)
                }
            guard !indices.isEmpty,
                  reviewGroup.mode == .captureBursts || indices.count >= 2 else { continue }
            seenIndices.formUnion(indices)
            projectedGroups.append(
                PhotoGroup(
                    id: PhotoGroup.ID(
                        key: nil,
                        value: .text("review-\(reviewGroup.id)")
                    ),
                    title: reviewGroup.mode != .captureBursts || indices.count == reviewGroup.itemIDs.count
                        ? reviewGroup.title(itemCount: indices.count)
                        : reviewGroup.title(itemCount: indices.count)
                            + L10n.text(" (\(L10n.number(indices.count)) of \(L10n.number(reviewGroup.itemIDs.count)) shown)"),
                    indices: indices
                )
            )
        }
        projectedGroups.sort {
            (normalPosition[$0.indices[0]] ?? .max) < (normalPosition[$1.indices[0]] ?? .max)
        }
        visibleGroups = projectedGroups
        visibleIndices = projectedGroups.flatMap(\.indices)
        rebuildVisiblePresentation(for: items)
    }

    private mutating func rebuildVisiblePresentation(for items: [PhotoItem]) {
        visibleEntries = visibleIndices.compactMap { index in
            guard items.indices.contains(index) else { return nil }
            return VisibleEntry(id: items[index].id, index: index)
        }

        var entryPosition = 0
        visibleGridGroups = visibleGroups.map { group in
            let end = entryPosition + group.indices.count
            defer { entryPosition = end }
            return VisibleGroup(id: group.id, title: group.title,
                                entries: visibleEntries[entryPosition..<end])
        }

        var titles: [Int: String] = [:]
        var locations: [Int: VisibleLocation] = [:]
        locations.reserveCapacity(visibleIndices.count)
        var visiblePosition = 0
        for (groupIndex, group) in visibleGroups.enumerated() {
            if let title = group.title, let first = group.indices.first {
                titles[first] = title
            }
            for (positionInGroup, itemIndex) in group.indices.enumerated() {
                locations[itemIndex] = VisibleLocation(
                    position: visiblePosition,
                    groupIndex: groupIndex,
                    positionInGroup: positionInGroup
                )
                visiblePosition += 1
            }
        }
        visibleGroupTitles = titles
        visibleLocations = locations
    }

    func itemIndex(forID id: String) -> Int? {
        itemIndexByID[id]
    }

    func location(forItemIndex index: Int) -> VisibleLocation? {
        visibleLocations[index]
    }

    mutating func reset() {
        self = PreparedSessionIndex()
    }

    private func makeGroups(
        for items: [PhotoItem],
        sort: PhotoSort,
        isGroupingEnabled: Bool
    ) -> [PhotoGroup] {
        guard !visibleIndices.isEmpty else { return [] }
        guard isGroupingEnabled, sort.key != .name else {
            return [
                PhotoGroup(
                    id: .ungrouped,
                    title: nil,
                    indices: visibleIndices
                )
            ]
        }

        let key = sort.key
        var groups: [PhotoGroup] = []
        var run: [Int] = []

        func closeRun() {
            guard let first = run.first else { return }
            let firstItem = items[first]
            groups.append(
                PhotoGroup(
                    id: key.groupID(for: firstItem),
                    title: key.groupTitle(for: firstItem),
                    indices: run
                )
            )
        }

        if let ranks = preparedMetadataRanks(for: key, itemCount: items.count) {
            var previousRank: UInt8?
            for index in visibleIndices {
                let rank = ranks[index]
                if let previousRank, previousRank != rank {
                    closeRun()
                    run = []
                }
                run.append(index)
                previousRank = rank
            }
            closeRun()
            return groups
        }

        // The labels `sameGroup` compares, read one per visible item.
        switch key {
        case .captureDate: return makeLabelGroups(for: items, key: key) { items[$0].captureDay }
        case .camera: return makeLabelGroups(for: items, key: key) { items[$0].cameraLabel }
        case .subfolder:
            if let ids = subfolderGroupIDs, ids.count == items.count {
                return makeLabelGroups(for: items, key: key) { ids[$0] }
            }
            return makeLabelGroups(for: items, key: key) { items[$0].subfolderLabel }
        case .fileType: return makeLabelGroups(for: items, key: key) { items[$0].fileTypeLabel }
        default: break
        }

        // Photos of one rank share one value, so most pairs need no look at
        // the items. Not codecs: their ranks compare localized text.
        let ranks = key == .videoCodec ? nil : preparedRanks(for: sort, itemCount: items.count)?.itemRanks
        var previous: Int?
        for index in visibleIndices {
            if let previous, ranks.map({ $0[previous] != $0[index] }) ?? true,
               !key.sameGroup(items[previous], items[index]) {
                closeRun()
                run = []
            }
            run.append(index)
            previous = index
        }
        closeRun()
        return groups
    }

    /// Same runs as `sameGroup` for keys that compare one label with `==`:
    /// adjacent visible items with different labels split groups, and each
    /// group's ID and title come from its first visible member. Reading one
    /// label per item and slicing `visibleIndices` avoids copying every
    /// `PhotoItem` and growing runs. Sort ranks can't stand in for labels:
    /// camera ranks use localized comparison, grouping uses `==`.
    private func makeLabelGroups<Label: Equatable>(
        for items: [PhotoItem],
        key: PhotoSort.Key,
        label: (Int) -> Label
    ) -> [PhotoGroup] {
        var groups: [PhotoGroup] = []
        var start = visibleIndices.startIndex
        var previous = label(visibleIndices[start])

        func closeGroup(endingAt end: Int) {
            let first = items[visibleIndices[start]]
            groups.append(
                PhotoGroup(
                    id: key.groupID(for: first),
                    title: key.groupTitle(for: first),
                    indices: Array(visibleIndices[start..<end])
                )
            )
        }

        for position in visibleIndices.indices.dropFirst() {
            let current = label(visibleIndices[position])
            if current != previous {
                closeGroup(endingAt: position)
                start = position
                previous = current
            }
        }
        closeGroup(endingAt: visibleIndices.endIndex)
        return groups
    }
}

extension PhotoSort.Key {
    /// Decision, stars and color: mutable review values with finite buckets.
    var isReviewMetadata: Bool {
        self == .decision || self == .starRating || self == .colorLabel
    }
}

private extension PreparedPhotoFilter {
    /// Inspect the prepared predicate rather than UI flags: invalid ranges,
    /// whitespace-only queries and untouched specific-date/year sets are neutral.
    var isUnrestricted: Bool {
        excludedMediaKinds.isEmpty && excludedTypes.isEmpty
            && excludedCameras.isEmpty && excludedLenses.isEmpty
            && excludedFilmSimulations.isEmpty && excludedVideoResolutions.isEmpty
            && excludedVideoCodecs.isEmpty && excludedSubfolders.isEmpty
            && excludedDecisionStates.isEmpty && excludedStarStates.isEmpty
            && excludedColorStates.isEmpty && place == nil && dateRange == nil
            && (!usesSpecificDates || (excludedDates.isEmpty && !excludesUnknownDate))
            && (!usesSpecificYears || (excludedYears.isEmpty && !excludesUnknownYear))
            && apertureRange == nil && shutterRange == nil && isoRange == nil
            && durationRange == nil && videoFrameRateRange == nil && searchTokens.isEmpty
    }
}
