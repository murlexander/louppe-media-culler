import Foundation

/// Filtering and searching the open session.
extension SessionStore {
    /// Opens Filter for Command-F and lets its search field claim focus once. The
    /// request waits here because the popover is created later, and an ordinary
    /// toolbar click must not take the keyboard.
    func presentFilterSearch() {
        filterSearchFocusRequestGeneration &+= 1
        isFilterPresented = true
    }

    func takeFilterSearchFocusRequest() -> Bool {
        guard fulfilledFilterSearchFocusRequestGeneration
                != filterSearchFocusRequestGeneration else { return false }
        fulfilledFilterSearchFocusRequestGeneration =
            filterSearchFocusRequestGeneration
        return true
    }

    func applyFilter(preservingCurrent: Bool = false) {
        qualityCues.filterIsStale = false
        projectedCalendar = Calendar.current
        preparedIndex.applyFilter(
            filter,
            to: items,
            sort: sort,
            isGroupingEnabled: isGroupingEnabled,
            qualityCueMatches: filter.selectedQualityCues.isEmpty ? nil : qualityCues.matches(),
            candidateIndices: archiveScopeIndices
        )
        if let groups = groupedReview.shownGroups { preparedIndex.applyGroupedReview(groups, to: items) }
        publishPreparedVisibility()
        applySelectionAndCurrentRules(preservingCurrent: preservingCurrent)
    }

    func applySelectionAndCurrentRules(preservingCurrent: Bool) {
        // An invisible photo must not receive a mark.
        if !selectedIndices.isEmpty {
            selectionState.retainVisible(items: items, preparedIndex: preparedIndex)
        }
        if !preservingCurrent, let replacementCurrent = selectionState.replacementCurrentIndex(
            currentIndex: currentIndex,
            preparedIndex: preparedIndex
        ) {
            currentIndex = replacementCurrent
        }
        // Forward first, else the last visible one.
        if !preservingCurrent, !visibleIndices.isEmpty,
           preparedIndex.location(forItemIndex: currentIndex) == nil {
            let current = currentIndex
            currentIndex = visibleIndices.first(where: { $0 >= current }) ?? visibleIndices.last!
        }
        // A mark that hides its photo advances onto a neighbour whose decode
        // may be running with the old window as its only waiter.
        prefetchAroundCurrent(handingOver: true)
    }

    func scheduleSearchFilter() {
        filterDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.filterDebounce = nil
            self.applyFilter()
        }
        filterDebounce = work
        // The list change must end before the next letter of fast typing. Past
        // this size it can't, so it waits for a pause instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + (items.count > 20_000 ? 0.15 : 0.05), execute: work)
    }

    /// Destructive actions must use the filter text on screen, not the results
    /// from before the last letter.
    func flushPendingFilter() {
        guard filterDebounce != nil else { return }
        filterDebounce?.cancel()
        filterDebounce = nil
        applyFilter()
    }

    /// A full-width range is the neutral filter. Untouched ranges grow to the new
    /// span; narrowed ones survive a rescan, clamped to it.
    func applyFilterToAvailableData() {
        var updated = filter
        updated.excludedTypes.formIntersection(facets.availableTypes)
        updated.excludedMediaKinds.formIntersection(facets.availableMediaKinds)
        updated.excludedCameras.formIntersection(facets.availableCameras)
        updated.excludedLenses.formIntersection(facets.availableLenses)
        updated.excludedFilmSimulations.formIntersection(facets.availableFilmSimulations)
        updated.excludedVideoResolutions.formIntersection(facets.availableVideoResolutions)
        updated.excludedVideoCodecs.formIntersection(facets.availableVideoCodecs)
        updated.excludedSubfolders.formIntersection(facets.availableSubfolders)
        updated.excludedDates.formIntersection(facets.availableCaptureDates)
        updated.excludedYears.formIntersection(facets.availableCaptureYears)

        if let available = facets.captureDateRange {
            if updated.dateRangeIsNarrowed || (updated.dateMode == .range && updated.dateEnabled) {
                updated.dateFrom = Self.clamp(updated.dateFrom, to: available)
                updated.dateTo = Self.clamp(updated.dateTo, to: available)
            } else {
                updated.dateFrom = available.lowerBound
                updated.dateTo = available.upperBound
            }
        }
        normalizeDateFilter(&updated)
        fitNumericRanges(of: &updated)

        // Assigning a changed filter applies it.
        if updated != filter { filter = updated } else { applyFilter() }
    }

    private func fitNumericRanges(of filter: inout PhotoFilter) {
        filter.aperture.fit(to: facets.apertureRange)
        filter.shutter.fit(to: facets.shutterRange)
        filter.iso.fit(to: facets.isoRange)
        filter.duration.fit(to: facets.durationRange)
        filter.videoFrameRate.fit(to: facets.videoFrameRateRange)
    }

    /// Not a bare `PhotoFilter()`: the date pickers' days must lie inside the
    /// folder's range.
    func resetFilter() {
        var reset = PhotoFilter()
        if let available = facets.captureDateRange {
            reset.dateFrom = available.lowerBound
            reset.dateTo = available.upperBound
        }
        fitNumericRanges(of: &reset)
        filter = reset
    }

    /// Media kind and file type answer the same question, so each command
    /// replaces the other's choice: "Videos Only" after "JPEG Only" must not
    /// leave an empty view.
    func showOnly(_ kind: MediaKind) {
        guard facets.availableMediaKinds.contains(kind) else { return }
        setTypeFilter(excludedKinds: Set(facets.availableMediaKinds).subtracting([kind]))
    }

    func showOnly(fileType: String) {
        guard facets.availableTypes.contains(fileType) else { return }
        setTypeFilter(excludedTypes: Set(facets.availableTypes).subtracting([fileType]))
    }

    func showAllTypes() { setTypeFilter() }

    var isFilteringByType: Bool {
        !filter.excludedMediaKinds.isEmpty || !filter.excludedTypes.isEmpty
    }

    private func setTypeFilter(excludedKinds: Set<MediaKind> = [], excludedTypes: Set<String> = []) {
        guard !isFileOperationRunning else { return }
        var updated = filter
        updated.excludedMediaKinds = excludedKinds
        updated.excludedTypes = excludedTypes
        filter = updated
    }

    /// Call after any date edit, mode switch or refresh.
    func normalizeDateFilter(_ filter: inout PhotoFilter) {
        filter.dateRangeIsNarrowed = dateRangeIsNarrowed(filter)
        filter.dateEnabled = dateFilterHasEffect(filter)
    }

    private func dateRangeIsNarrowed(_ candidate: PhotoFilter) -> Bool {
        guard let available = facets.captureDateRange else { return false }
        return candidate.dateFrom != available.lowerBound || candidate.dateTo != available.upperBound
    }

    /// Only the candidate's own date mode counts; the others keep their choices.
    func dateFilterHasEffect(_ candidate: PhotoFilter) -> Bool {
        switch candidate.dateMode {
        case .range:
            return dateRangeIsNarrowed(candidate)
        case .specificYears:
            return !candidate.excludedYears.isEmpty
                || (facets.unknownDateCount > 0 && candidate.excludesUnknownYear)
        case .specificDates:
            return !candidate.excludedDates.isEmpty
                || (facets.unknownDateCount > 0 && candidate.excludesUnknownDate)
        }
    }

    private static func clamp<Value: Comparable>(_ value: Value, to range: ClosedRange<Value>) -> Value {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
