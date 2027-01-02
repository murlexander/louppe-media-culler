import Foundation

/// Everything computed from `items`: indices, the projection and what a changed decision refreshes.
extension SessionStore {
    /// Pass `subfolderGroupIDs` only from a facet pass over the current items.
    func rebuildStructuralIndices(subfolderGroupIDs: [UInt32]? = nil) {
        preparedIndex.rebuildItems(items, sort: sort, subfolderGroupIDs: subfolderGroupIDs)
        rebuildFileItemIndex()
        itemStructureNeedsRebuild = false
#if LOUPPE_TEST_SEAMS
        structuralIndexGenerationForTesting &+= 1
#endif
    }

    /// Follows `preparedIndex`'s own rebuild: an item's ID is its primary
    /// file's, so only the hidden half of a pair is missing there.
    private func rebuildFileItemIndex() {
        var indexByFileID = preparedIndex.itemIndexByID
        let items = items
        for index in items.indices {
            if let paired = items[index].pairedFile { indexByFileID[paired.id] = index }
        }
        itemIndexByFileID = indexByFileID
        updateMissedLocations()
        rebuildSessionRecoveryIndex()
    }

    func sessionFile(forID id: String) -> PhotoFile? {
        guard let index = itemIndexByFileID[id] else { return nil }
        return Self.physicalFile(id: id, at: index, in: items)
    }

    /// An `individualFiles` array costs more than the lookup at 100k files.
    static func physicalFile(id: String, at index: Int, in items: [PhotoItem]) -> PhotoFile? {
        guard items.indices.contains(index) else { return nil }
        if items[index].primaryFile.id == id { return items[index].primaryFile }
        if let paired = items[index].pairedFile, paired.id == id { return paired }
        return nil
    }

    /// The current decision of each marked item, so that no counter reads it again.
    struct KnownDecisions {
        let itemIndices: [Int]
        private let uniformState: PhotoItemRatingState?
        private let states: [PhotoItemRatingState]

        init(itemIndices: [Int], state: PhotoItemRatingState) {
            self.itemIndices = itemIndices
            uniformState = state
            states = []
        }

        /// `states[i]` is the current decision of `itemIndices[i]`.
        init(itemIndices: [Int], states: [PhotoItemRatingState]) {
            precondition(itemIndices.count == states.count)
            self.itemIndices = itemIndices
            uniformState = nil
            self.states = states
        }

        func state(at position: Int) -> PhotoItemRatingState {
            uniformState ?? states[position]
        }
    }

    func itemIndices(ofFiles fileIDs: [String]) -> [Int] {
        Set(fileIDs.compactMap { itemIndexByFileID[$0] }).filter { items.indices.contains($0) }
    }

    private func readDecisions(ofFiles fileIDs: [String]) -> KnownDecisions {
#if LOUPPE_TEST_SEAMS
        generalDecisionPublicationsForTesting += 1
#endif
        let indices = itemIndices(ofFiles: fileIDs)
        return KnownDecisions(itemIndices: indices, states: indices.map { items[$0].ratingState })
    }

    /// Marks are lock-backed and don't replace the `PhotoItem`, so refresh only a
    /// sort or filter that depends on the changed dimension.
    func publishMetadataMutation(
        _ dimension: MetadataDimension,
        affectedFileIDs: [String],
        preservingCurrent: Bool = false,
        knownDecisions: KnownDecisions? = nil,
        keepsDecisionFilterMembership: Bool = false
    ) {
        cachedSelectionMarks = nil
        sessionContentPendingFileIDs.formUnion(affectedFileIDs)
        if dimension.contains(.decision) {
            // A stale physical-file map makes the caller's item indices stale too.
            let known = (itemStructureNeedsRebuild ? nil : knownDecisions) ?? readDecisions(ofFiles: affectedFileIDs)
            mapReview.noteMarked(known.itemIndices)
            let selection = effectiveSelection
            for (position, index) in known.itemIndices.enumerated() {
                let state = known.state(at: position)
                cleanUpAvailability.setDecision(
                    state, at: index, isFiltered: preparedIndex.location(forItemIndex: index) != nil,
                    isSelected: selection.contains(index))
                if archiveScopeIndices != nil, archiveScopeReviewStates[index] != nil {
                    updateArchiveReviewCount(at: index, state: state)
                }
            }
            if archiveFolderProgressStorage != nil {
                updateArchiveFolderProgress(itemIndices: known.itemIndices) { Self.isReviewed(known.state(at: $0)) }
            }
        }
        if dimension != .decision, archiveScopeIndices != nil {
            for index in itemIndices(ofFiles: affectedFileIDs) where archiveScopeReviewStates[index] != nil {
                updateArchiveStarsOrLabel(at: index, in: items)
            }
        }
        let changesSort = switch sort.key {
        case .decision: dimension.contains(.decision)
        case .starRating: dimension.contains(.stars)
        case .colorLabel: dimension.contains(.color)
        default: false
        }
        let changesFilter = dimension.contains(.decision) && !filter.excludedDecisionStates.isEmpty
            || dimension.contains(.stars) && !filter.excludedStarStates.isEmpty
            || dimension.contains(.color) && !filter.excludedColorStates.isEmpty
        if isApplyingContentResults, changesSort || changesFilter {
            // The recovery batch projects once after its last file.
            contentResultsNeedProjection = true
        } else {
            if changesSort {
                preparedIndex.rebuildPreparedSort(items, sort: sort)
            }
            if !changesSort, changesFilter, dimension == .decision, keepsDecisionFilterMembership,
               projectionIsCurrent {
                // Same members in the same order: the projection, its groups
                // and the Clean Up counters (updated above) already hold.
#if LOUPPE_TEST_SEAMS
                keptDecisionProjectionsForTesting += 1
#endif
                applySelectionAndCurrentRules(preservingCurrent: preservingCurrent)
            } else if changesSort || changesFilter {
                applyFilter(preservingCurrent: preservingCurrent)
            }
        }
        advanceReviewState()
    }

    var undoRereadsDecisions: Bool {
#if LOUPPE_TEST_SEAMS
        undoRereadsDecisionsForTesting
#else
        false
#endif
    }

    /// No structural, search, quality-cue or recovery projection is waiting.
    private var projectionIsCurrent: Bool {
#if LOUPPE_TEST_SEAMS
        if reprojectsEveryDecisionForTesting { return false }
#endif
        return !itemStructureNeedsRebuild && filterDebounce == nil
            && !qualityCues.filterIsStale && !contentResultsNeedProjection
            && (!filter.dateEnabled || projectedCalendar == Calendar.current)
    }

    /// Whether moving every edited item from `states` to `state` keeps its
    /// decision-filter membership. Order depends on it only when sorted by decision.
    func keepsDecisionFilterMembership(
        from states: some Sequence<PhotoItemRatingState>, to state: PhotoItemRatingState
    ) -> Bool {
        let excluded = filter.excludedDecisionStates
        guard !excluded.isEmpty else { return true }
        let hidden = excluded.contains(state)
        return states.allSatisfy { excluded.contains($0) == hidden }
    }

    func publishPreparedVisibility() {
        advanceReviewState()
        visibleIndices = preparedIndex.visibleIndices
        visibleGroups = preparedIndex.visibleGroups
        gridGroups = preparedIndex.visibleGridGroups
        visibleGroupTitles = preparedIndex.visibleGroupTitles
        redrawWindowFrameIfNeeded()
        cleanUpAvailability.setFiltered(visibleIndices)
        cleanUpAvailability.setSelected(effectiveSelection)
    }

    /// Everything derived from the items, in one pass. Marks update incrementally.
    func rebuildDerivedData(
        physicalPairs: [(raw: PhotoFile, jpeg: PhotoFile)]? = nil,
        openingFacets: SessionOpeningFacets? = nil,
        openingIndex: PreparedSessionIndex? = nil,
        openingSort: PhotoSort? = nil,
        keepingArchiveViewport: Bool = false
    ) {
        let facets = openingFacets ?? SessionOpeningFacets(items: items)
        tally = facets.tally
        self.facets = facets
        if let activeID = videoPlayback.itemID,
           let activeItem = items.first(where: { $0.id == activeID }) {
            if !videoPlayback.represents(activeItem), photosVideoFile.map(videoPlayback.represents) != true {
                videoPlayback.stop()
            }
        } else if videoPlayback.itemID != nil {
            videoPlayback.stop()
        }
        if let openingIndex, openingSort == sort {
            preparedIndex = openingIndex
            rebuildFileItemIndex()
            itemStructureNeedsRebuild = false
#if LOUPPE_TEST_SEAMS
            structuralIndexGenerationForTesting &+= 1
#endif
        } else {
            rebuildStructuralIndices(subfolderGroupIDs: facets.subfolderGroupIDs)
        }
        if openingIndex == nil, let index = archiveFolderIndex {
            replaceArchiveFolderIndex(index.reproject(items: items), keepingViewport: keepingArchiveViewport)
        }
        if sourceFolder != nil { qualityCues.start() }
        if let physicalPairs {
            rawJPEGPairs = physicalPairs
        } else if let sourceFolder {
            rawJPEGPairs = FolderScanner.rawJPEGPairs(
                from: items,
                root: sourceFolder
            )
        } else {
            rawJPEGPairs = []
        }
        cleanUpAvailability = makeCleanUpAvailability()
    }

    /// After files left or came back: what derives from `items`, then the save.
    func finishReplacingItems(currentID: String?, fallbackIndex: Int) {
        rebuildDerivedData()
        restoreCurrentItem(itemID: currentID, fallbackIndex: fallbackIndex)
        applyFilterToAvailableData()
        markSessionChanged()
        saveSession()
    }

    func resetDerivedData() {
        cleanUpAvailability = CleanUpAvailability()
        preparedIndex.reset()
        publishPreparedVisibility()
        tally = ReviewTally()
        itemIndexByFileID = [:]
        rawJPEGPairs = []
        facets = SessionOpeningFacets(items: [])
    }
}
