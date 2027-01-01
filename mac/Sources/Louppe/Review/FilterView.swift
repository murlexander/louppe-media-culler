import SwiftUI

/// Only explicitly edited endpoints are parsed from their rounded display.
/// Untouched endpoints keep the exact filter value; opening/closing is a no-op.
enum NumericFilterRangeDraft {
    static func resolve(
        available: ClosedRange<Double>,
        currentFrom: Double, currentTo: Double, isEnabled: Bool,
        fromText: String, toText: String,
        editedFrom: Bool, editedTo: Bool,
        parse: (String) -> Double?,
        snap: (Double, Double) -> Double
    ) -> (from: Double, to: Double)? {
        guard editedFrom || editedTo else { return nil }
        let from: Double
        let to: Double
        if editedFrom {
            guard let parsed = parse(fromText) else { return nil }
            from = snap(parsed, available.lowerBound)
        } else {
            from = isEnabled ? currentFrom : available.lowerBound
        }
        if editedTo {
            guard let parsed = parse(toText) else { return nil }
            to = snap(parsed, available.upperBound)
        } else {
            to = isEnabled ? currentTo : available.upperBound
        }
        guard from.isFinite, to.isFinite, from <= to else { return nil }
        return (from, to)
    }
}

/// The toolbar filter popover. Metadata is cached during scanning, so every
/// control below only filters in-memory `PhotoItem` values.
struct FilterView: View {
    @ObservedObject var store: SessionStore

    private enum Disclosure {
        case quality, bursts, decision, stars, color, date, media, duration, videoDetails
        case cameraSettings, subfolders, fileTypes, cameras, lenses, filmSimulations
    }

    @State private var open: Set<Disclosure> = []
    @State private var settingTexts: [FilterNumericRange.Field: String] = [:]
    @State private var settingCommitTask: Task<Void, Never>?
    @State private var editedSettingFields: Set<FilterNumericRange.Field> = []
    @State private var isSearchFocusRequested = false
    @FocusState private var focusedSettingField: FilterNumericRange.Field?

    var body: some View {
        // What the nested closures below read.
        let _ = (store.reviewStateRevision, store.filter, store.visibleIndices)
        CompactToolbarPopover(title: L10n.text("Filter"), height: 560,
                              done: { store.isFilterPresented = false },
                              reset: resetFilter, canReset: canResetFilter) {
            if let batch = store.photosBatch {
                HStack {
                    Text(L10n.plural("Apple Photos · %lld items", batch.range.isEntireSelection ? store.items.count : batch.range.total))
                        .font(.callout)
                    Spacer(minLength: 6)
                    Button(L10n.text("Choose Photos…")) { store.requestPhotosLibraryFromFilter() }
                        .disabled(store.isFileOperationRunning)
                        .fixedSize()
                }
                Divider()
            }
            searchField
            quickDecisionFilter
            if store.rawJPEGPairCount > 0 {
                rawJPEGPairingToggle
            }
            filterSections
        } footer: {
            Text(L10n.text("Showing \(L10n.number(store.visibleIndices.count)) of \(L10n.number(store.items.count))"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .onAppear {
            syncAllSettingDrafts()
            if store.takeFilterSearchFocusRequest() {
                isSearchFocusRequested = true
            }
        }
        .onDisappear {
            settingCommitTask?.cancel()
            settingCommitTask = nil
            commitAllSettingDrafts()
            store.finishFilterDismissal()
        }
        .onChange(of: focusedSettingField) { previous, current in
            if let previous, previous != current {
                restoreInvalidDraft(for: previous)
            }
        }
    }

    private var filterSections: some View {
        VStack(spacing: 0) {
            Divider()
            // Sections end on the search field and Decision control edge.
            PopoverScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Second-pass filters (stars, labels) come first.
                    starsSection
                    Divider()
                    colorSection
                    // Quality, codecs and file types are in the files, which Apple Photos may keep in iCloud.
                    if !store.reviewsApplePhotos {
                        Divider()
                        qualitySection
                    }
                    Divider()
                    captureBurstsSection
                    Divider()
                    dateSection
                    Divider()
                    FilterLocationSection(store: store)
                    decisionSection

                    if store.availableMediaKinds.count > 1 {
                        Divider()
                        mediaSection
                    }

                    if store.durationRange != nil {
                        Divider()
                        durationSection
                    }

                    if !store.reviewsApplePhotos,
                       !store.availableVideoResolutions.isEmpty
                        || !store.availableVideoCodecs.isEmpty
                        || store.videoFrameRateRange != nil {
                        Divider()
                        videoDetailsSection
                    }

                    if !store.reviewsApplePhotos {
                        Divider()
                        fileTypesSection
                    }

                    if store.availableSubfolders.count > 1 {
                        Divider()
                        subfoldersSection
                    }

                    if store.availableCameras.count > 1 {
                        Divider()
                        camerasSection
                    }

                    if !store.availableFilmSimulations.isEmpty {
                        Divider()
                        filmSimulationsSection
                    }

                    if store.availableLenses.count > 1 {
                        Divider()
                        lensesSection
                    }

                    if store.apertureRange != nil || store.shutterRange != nil || store.isoRange != nil {
                        Divider()
                        cameraSettingsSection
                    }
                }
            }
            Divider()
        }
    }

    private var qualitySection: some View {
        FilterDisclosureSection(title: L10n.text("Quality cues"), isExpanded: $open[contains: .quality]) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(CameraQualityWarning.Kind.allCases, id: \.self) { kind in
                    Toggle(isOn: Binding(
                        get: { store.filter.selectedQualityCues.contains(kind) },
                        set: { enabled in
                            if enabled { store.filter.selectedQualityCues.insert(kind) }
                            else { store.filter.selectedQualityCues.remove(kind) }
                        }
                    )) {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                }
                QualityCueCoverageText(store: store)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if store.qualityCuePreferences.needsHistogram {
                    Button(store.isQualityCueAnalysisPaused ? L10n.text("Resume checks") : L10n.text("Pause checks")) {
                        if store.isQualityCueAnalysisPaused { store.resumeQualityCueAnalysis() }
                        else { store.pauseQualityCueAnalysis(userInitiated: true) }
                    }
                    .buttonStyle(.borderless)
                    .tint(Color.primary)
                }
            }
        }
    }

    private var captureBurstsSection: some View {
        FilterDisclosureSection(title: L10n.text("Capture bursts"), isExpanded: $open[contains: .bursts]) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.text("Show capture bursts"), isOn: Binding(
                    get: { store.groupedReviewMode == .captureBursts },
                    set: { enabled in
                        if enabled { store.enterGroupedReview(.captureBursts) }
                        else { store.cancelDuplicateBurstAnalysis(); store.exitGroupedReview() }
                    }
                ))
                .disabled(store.isFileOperationRunning || store.items.isEmpty)
                if store.isDuplicateBurstAnalysisRunning {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Checking photo dates…"))
                        Button(L10n.text("Cancel")) { store.cancelDuplicateBurstAnalysis() }
                    }
                }
                Text(store.captureBurstCoverageSummary)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Review metadata

    /// These four shortcuts change only the Decision facet. A narrower date,
    /// search, or other choice stays in place until the full filter is reset.
    /// A native segmented control shows the active choice without relying on
    /// color; custom Decision details leave no segment selected.
    private var quickDecisionFilter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Decision"))
                .font(.subheadline.weight(.semibold))
            Picker(L10n.text("Decision"), selection: quickDecisionSelection) {
                Text(L10n.text("All"))
                    .accessibilityLabel(L10n.text("All decisions"))
                    .tag(Optional(QuickDecision.all))
                Text(L10n.text("Unmarked")).tag(Optional(QuickDecision.undecided))
                Text(L10n.text("Yes")).tag(Optional(QuickDecision.yes))
                Text(L10n.text("No")).tag(Optional(QuickDecision.no))
            }
            .pickerStyle(.segmented)
            .tint(Color.louppeFilledAccent)
            .labelsHidden()
            .controlSize(.small)
            .fullWidthSegments()
        }
    }

    private enum QuickDecision: CaseIterable, Hashable {
        case all, undecided, yes, no

        var exclusions: Set<PhotoItemRatingState> {
            let states: Set<PhotoItemRatingState> = [.yes, .no, .undecided, .mixed]
            switch self {
            case .all: return []
            // Mixed RAW/JPEG decisions still need review and belong in the
            // same quick bucket as undecided photos.
            case .undecided: return [.yes, .no]
            case .yes: return states.subtracting([.yes])
            case .no: return states.subtracting([.no])
            }
        }
    }

    private var quickDecisionSelection: Binding<QuickDecision?> {
        Binding(
            get: {
                QuickDecision.allCases.first {
                    $0.exclusions == store.filter.excludedDecisionStates
                }
            },
            set: { choice in
                guard let choice else { return }
                var filter = store.filter
                filter.excludedDecisionStates = choice.exclusions
                store.filter = filter
            }
        )
    }

    private var decisionSection: some View {
        FilterDisclosureSection(title: L10n.text("Decision details"), isExpanded: $open[contains: .decision],
                                isActive: !store.filter.excludedDecisionStates.isEmpty) {
            VStack(alignment: .leading, spacing: 7) {
                metadataToggle(
                    L10n.text("Yes"),
                    count: store.yesCount,
                    value: PhotoItemRatingState.yes,
                    set: \.excludedDecisionStates
                )
                metadataToggle(
                    L10n.text("No"),
                    count: store.noCount,
                    value: PhotoItemRatingState.no,
                    set: \.excludedDecisionStates
                )
                metadataToggle(
                    L10n.text("Unmarked"),
                    count: store.plainUndecidedCount,
                    value: PhotoItemRatingState.undecided,
                    set: \.excludedDecisionStates
                )
                metadataToggle(
                    L10n.text("Mixed"),
                    count: store.mixedCount,
                    value: PhotoItemRatingState.mixed,
                    set: \.excludedDecisionStates
                )
            }
        }
    }

    private var starsSection: some View {
        FilterDisclosureSection(title: L10n.text("Star rating"), isExpanded: $open[contains: .stars],
                                isActive: !store.filter.excludedStarStates.isEmpty) {
            VStack(alignment: .leading, spacing: 7) {
                metadataToggle(
                    L10n.text("Unrated"),
                    count: store.unratedStarCount,
                    value: PhotoItemStarRatingState.unrated,
                    set: \.excludedStarStates
                )
                ForEach(StarRating.allCases, id: \.self) { rating in
                    metadataToggle(
                        L10n.plural("%lld stars", rating.count),
                        count: store.starCount(rating),
                        value: PhotoItemStarRatingState.stars(rating),
                        set: \.excludedStarStates
                    )
                }
                metadataToggle(
                    L10n.text("Mixed"),
                    count: store.mixedStarCount,
                    value: PhotoItemStarRatingState.mixed,
                    set: \.excludedStarStates
                )
            }
        }
    }

    private var colorSection: some View {
        FilterDisclosureSection(title: L10n.text("Color label"), isExpanded: $open[contains: .color],
                                isActive: !store.filter.excludedColorStates.isEmpty) {
            VStack(alignment: .leading, spacing: 7) {
                metadataToggle(
                    L10n.text("None"),
                    count: store.noColorCount,
                    value: PhotoItemColorLabelState.none,
                    set: \.excludedColorStates
                )
                ForEach(PhotoColorLabel.allCases, id: \.self) { label in
                    Toggle(
                        isOn: exclusionBinding(
                            PhotoItemColorLabelState.label(label),
                            \.excludedColorStates
                        )
                    ) {
                        HStack(spacing: 7) {
                            ColorLabelMark.shape
                                .fill(label.swatchColor)
                                .frame(width: 10, height: 10)
                            labeledCount(label.localizedDisplayName, store.colorCount(label))
                        }
                    }
                }
                metadataToggle(
                    L10n.text("Mixed"),
                    count: store.mixedColorCount,
                    value: PhotoItemColorLabelState.mixed,
                    set: \.excludedColorStates
                )
            }
        }
    }

    private func metadataToggle<Value: Hashable>(
        _ label: String,
        count: Int,
        value: Value,
        set: WritableKeyPath<PhotoFilter, Set<Value>>
    ) -> some View {
        Toggle(isOn: exclusionBinding(value, set)) {
            labeledCount(label, count)
        }
    }

    private var searchField: some View {
        NativeSearchField(
            text: $store.filter.searchText,
            placeholder: store.reviewsApplePhotos
                ? L10n.text("Search media")
                : L10n.text("Search name, type, camera, lens…"),
            accessibilityLabel: L10n.text("Search media"),
            accessibilityIdentifier: "louppe.filterSearch",
            clearAccessibilityLabel: L10n.text("Clear Search"),
            focusRequested: $isSearchFocusRequested
        )
        .searchBezelInset()
    }

    // MARK: - Date

    private var dateSection: some View {
        FilterDateSection(store: store, isExpanded: $open[contains: .date])
    }

    // MARK: - Media

    private var mediaSection: some View {
        facetSection(L10n.text("Media"), .media, store.availableMediaKinds, \.excludedMediaKinds,
                     counts: store.mediaKindCounts) { $0.localizedLabel }
    }

    private var durationSection: some View {
        FilterDisclosureSection(title: L10n.text("Media duration"), isExpanded: $open[contains: .duration]) {
            rangeSetting(.duration)
        }
    }

    private var videoDetailsSection: some View {
        FilterDisclosureSection(title: L10n.text("Video details"), isExpanded: $open[contains: .videoDetails]) {
            VStack(alignment: .leading, spacing: 10) {
                if !store.availableVideoResolutions.isEmpty {
                    videoFacet(L10n.text("Resolution"), store.availableVideoResolutions, \.excludedVideoResolutions,
                               counts: store.videoResolutionCounts)
                }
                if !store.availableVideoCodecs.isEmpty {
                    videoFacet(L10n.text("Codec"), store.availableVideoCodecs, \.excludedVideoCodecs,
                               counts: store.videoCodecCounts)
                }
                if store.videoFrameRateRange != nil {
                    rangeSetting(.videoFrameRate)
                }
            }
        }
    }

    private func videoFacet(_ title: String, _ values: [String], _ set: WritableKeyPath<PhotoFilter, Set<String>>,
                            counts: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout)
            facetList(values, set, counts: counts) {
                $0 == "Unknown resolution" || $0 == "Unknown video codec" ? L10n.label($0) : $0
            }
        }
    }

    private var cameraSettingsSection: some View {
        FilterDisclosureSection(title: L10n.text("Camera settings"), isExpanded: $open[contains: .cameraSettings]) {
            VStack(alignment: .leading, spacing: 10) {
                if store.apertureRange != nil { rangeSetting(.aperture) }
                if store.shutterRange != nil { rangeSetting(.shutter) }
                if store.isoRange != nil { rangeSetting(.iso) }
            }
        }
    }

    private func rangeSetting(_ range: FilterNumericRange) -> some View {
        let isValid = draftIsValid(range)
        return VStack(alignment: .leading, spacing: 6) {
            if let title = range.title {
                Text(title)
                    .font(range == .videoFrameRate ? .callout : nil)
            }
            HStack(spacing: 5) {
                Text(L10n.text("From"))
                if range == .aperture { Text(verbatim: "f/").foregroundStyle(.secondary) }
                rangeField(range.from, invalid: !isValid)
                Text(L10n.text("to")).foregroundStyle(.secondary)
                if range == .aperture { Text(verbatim: "f/").foregroundStyle(.secondary) }
                rangeField(range.to, invalid: !isValid)
                if range == .videoFrameRate { Text(verbatim: "fps").foregroundStyle(.secondary) }
            }
            .padding(.leading, 20)
            if range == .duration {
                Text(L10n.text("Use m:ss or h:mm:ss"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            if !isValid { invalidRangeMessage }
        }
        .onChange(of: settingTexts[range.from]) { scheduleSettingCommit() }
        .onChange(of: settingTexts[range.to]) { scheduleSettingCommit() }
    }

    private var invalidRangeMessage: some View {
        Label(L10n.text("Enter a valid range"), systemImage: "exclamationmark.circle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .padding(.leading, 20)
    }

    private func rangeField(_ field: FilterNumericRange.Field, invalid: Bool) -> some View {
        TextField("", text: Binding {
            settingTexts[field, default: ""]
        } set: { value in
            editedSettingFields.insert(field)
            settingTexts[field] = value
        })
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($focusedSettingField, equals: field)
            .accessibilityLabel(field.range.accessibilityLabel(of: field.bound))
            .accessibilityHint(invalid ? L10n.text("Invalid range") : "")
            .frame(width: field.range.fieldWidth)
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(invalid ? Color.red : Color.clear, lineWidth: 1)
            }
    }

    // MARK: - Facet sections

    /// A checklist of a facet's values; clearing one leaves its items out.
    private func facetList<Value: Hashable>(
        _ values: [Value], _ set: WritableKeyPath<PhotoFilter, Set<Value>>,
        counts: [Value: Int], label: @escaping (Value) -> String
    ) -> some View {
        ForEach(values, id: \.self) { value in
            metadataToggle(label(value), count: counts[value, default: 0], value: value, set: set)
        }
    }

    private func facetSection<Value: Hashable>(
        _ title: String, _ disclosure: Disclosure, _ values: [Value], _ set: WritableKeyPath<PhotoFilter, Set<Value>>,
        counts: [Value: Int], label: @escaping (Value) -> String
    ) -> some View {
        FilterDisclosureSection(title: title, isExpanded: $open[contains: disclosure]) {
            VStack(alignment: .leading, spacing: 7) {
                facetList(values, set, counts: counts, label: label)
            }
        }
    }

    private var subfoldersSection: some View {
        facetSection(L10n.text("Subfolders"), .subfolders, store.availableSubfolders, \.excludedSubfolders,
                     counts: store.subfolderCounts) { $0 == "None" ? L10n.text("None") : $0 }
    }

    private var fileTypesSection: some View {
        facetSection(L10n.text("File types"), .fileTypes, store.availableTypes, \.excludedTypes,
                     counts: store.typeCounts) { $0 }
    }

    private var rawJPEGPairingToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: rawJPEGPairingBinding) {
                HStack {
                    Text(RawJPEGPairingMode.togetherControlTitle)
                    Spacer()
                    if store.isChangingRawJPEGPairingMode {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(L10n.text("Preparing JPEG metadata"))
                    }
                }
            }
            .disabled(
                store.isChangingRawJPEGPairingMode
                    || store.isFileOperationRunning
                    || store.isXMPPublicationRunning
            )
            .accessibilityLabel(L10n.text("Treat matching RAW and JPEG as one photo"))
            .accessibilityHint(rawJPEGPairingStatus)
            .help(
                L10n.text("Ratings and item actions apply to both files, except RAW-only and JPEG-only Trash.")
            )

            Text(rawJPEGPairingStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var rawJPEGPairingStatus: String {
        if store.isChangingRawJPEGPairingMode {
            return L10n.text("Updating RAW + JPEG review…")
        }
        if store.isFileOperationRunning {
            return L10n.text("Available when file work finishes.")
        }
        if store.isXMPPublicationRunning {
            return L10n.text("Available when XMP work finishes.")
        }
        let count = store.rawJPEGPairCount
        if store.rawJPEGPairingMode == .together {
            return L10n.plural("%lld matching pairs reviewed together.", count)
        }
        return L10n.plural("%lld matching pairs reviewed separately.", count)
    }

    private var rawJPEGPairingBinding: Binding<Bool> {
        Binding(
            get: { store.rawJPEGPairingMode == .together },
            set: { store.setRawJPEGPairingMode($0 ? .together : .separate) }
        )
    }

    private var camerasSection: some View {
        facetSection(L10n.text("Camera"), .cameras, store.availableCameras, \.excludedCameras,
                     counts: store.cameraCounts) { $0 == "Unknown" ? L10n.text("Unknown") : $0 }
    }

    private var lensesSection: some View {
        facetSection(L10n.text("Lens"), .lenses, store.availableLenses, \.excludedLenses,
                     counts: store.lensCounts) { $0 == "Unknown" ? L10n.text("Unknown") : $0 }
    }

    private var filmSimulationsSection: some View {
        FilterDisclosureSection(title: L10n.text("Film simulation"), isExpanded: $open[contains: .filmSimulations]) {
            VStack(alignment: .leading, spacing: 7) {
                FilterSelectionActions(selectAllTitle: L10n.text("All"), clearTitle: L10n.text("None")) {
                    store.filter.excludedFilmSimulations = []
                } clear: {
                    store.filter.excludedFilmSimulations = Set(store.availableFilmSimulations)
                }
                facetList(store.availableFilmSimulations, \.excludedFilmSimulations,
                          counts: store.filmSimulationCounts) { $0.label }
            }
        }
    }

    private func resetFilter() {
        focusedSettingField = nil
        store.exitGroupedReview()
        store.resetFilter()
        syncAllSettingDrafts()
    }

    private var canResetFilter: Bool {
        store.filterCanReset || store.isGroupedReviewActive || store.isDuplicateBurstAnalysisRunning
    }

    // MARK: - Filter bindings

    private func exclusionBinding<Value: Hashable>(
        _ value: Value,
        _ set: WritableKeyPath<PhotoFilter, Set<Value>>
    ) -> Binding<Bool> {
        Binding {
            !store.filter[keyPath: set].contains(value)
        } set: { isIncluded in
            var filter = store.filter
            if isIncluded {
                filter[keyPath: set].remove(value)
            } else {
                filter[keyPath: set].insert(value)
            }
            store.filter = filter
        }
    }

    // MARK: - Range drafts

    private func draftIsValid(_ range: FilterNumericRange) -> Bool {
        editedSettingFields.isDisjoint(with: [range.from, range.to]) || resolvedDraft(range) != nil
    }

    private func resolvedDraft(_ range: FilterNumericRange) -> (from: Double, to: Double)? {
        guard let available = range.available(in: store) else { return nil }
        return NumericFilterRangeDraft.resolve(
            available: available,
            currentFrom: store.filter[keyPath: range.fields.from], currentTo: store.filter[keyPath: range.fields.to],
            isEnabled: store.filter[keyPath: range.fields.isEnabled],
            fromText: settingTexts[range.from, default: ""], toText: settingTexts[range.to, default: ""],
            editedFrom: editedSettingFields.contains(range.from), editedTo: editedSettingFields.contains(range.to),
            parse: range.parse, snap: range.snap
        )
    }

    private func syncAllSettingDrafts() {
        editedSettingFields.removeAll()
        for range in FilterNumericRange.allCases {
            guard let available = range.available(in: store) else { continue }
            let isEnabled = store.filter[keyPath: range.fields.isEnabled]
            settingTexts[range.from] = range.format(isEnabled ? store.filter[keyPath: range.fields.from] : available.lowerBound)
            settingTexts[range.to] = range.format(isEnabled ? store.filter[keyPath: range.fields.to] : available.upperBound)
        }
    }

    /// Numeric text can be valid on every keystroke ("3", "32", "320"),
    /// but each assignment walks the full photo list. Coalesce continuous
    /// typing just like metadata search while preserving responsive results.
    private func scheduleSettingCommit() {
        guard !editedSettingFields.isEmpty else { return }
        settingCommitTask?.cancel()
        settingCommitTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            commitAllSettingDrafts()
            settingCommitTask = nil
        }
    }

    private func commitAllSettingDrafts() {
        var updated = store.filter
        for range in FilterNumericRange.allCases {
            guard let available = range.available(in: store), let resolved = resolvedDraft(range) else { continue }
            updated[keyPath: range.fields.from] = resolved.from
            updated[keyPath: range.fields.to] = resolved.to
            updated[keyPath: range.fields.isEnabled] = resolved.from != available.lowerBound
                || resolved.to != available.upperBound
            editedSettingFields.subtract([range.from, range.to])
        }
        if updated != store.filter {
            // One assignment means one pass across the photo list even if
            // several camera-setting fields changed before the debounce fired.
            store.filter = updated
        }
    }

    private func restoreInvalidDraft(for field: FilterNumericRange.Field) {
        guard !draftIsValid(field.range) else { return }
        let fields = field.range.fields
        settingTexts[field] = field.range.format(store.filter[keyPath: field.bound == .from ? fields.from : fields.to])
        editedSettingFields.remove(field)
    }

    private func labeledCount(_ label: String, _ count: Int) -> some View {
        FilterCountLabel(label: label, count: count)
    }
}

/// A facet label with its trailing item count.
struct FilterCountLabel: View {
    let label: String
    let count: Int

    var body: some View {
        HStack {
            Text(label)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(L10n.number(count))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// The two bulk choices in a facet checklist. The facet owns their effects.
struct FilterSelectionActions: View {
    let selectAllTitle: String
    let clearTitle: String
    let selectAll: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack {
            Button(selectAllTitle, action: selectAll)
            Button(clearTitle, action: clear)
            Spacer()
        }
        .buttonStyle(.borderless)
        .tint(Color.primary)
        .controlSize(.small)
    }
}

/// A Filter facet with a trailing status when it narrows the results.
struct FilterDisclosureSection<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @Binding var isExpanded: Bool
    /// Shows that this section currently narrows the results.
    var isActive = false
    private let content: Content

    init(
        title: String,
        isExpanded: Binding<Bool>,
        isActive: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isActive = isActive
        _isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        // Opening slides the controls in; Reduce Motion shows them at once.
        DisclosureGroup(isExpanded: $isExpanded.animation(reduceMotion ? nil : .snappy(duration: 0.2))) {
            content
                .padding(.bottom, 12)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if isActive {
                    Text(L10n.text("Filtered"))
                        .font(.caption)
                        .foregroundStyle(Color.louppeAccent)
                }
            }
        }
        // One header height whether open or closed, so titles never jump.
        .disclosureGroupStyle(FullWidthDisclosureStyle(minimumHeaderHeight: 38, headerPadding: 8))
    }
}

private extension Set {
    /// Membership as a binding, which keeps the disclosure's animation.
    subscript(contains member: Element) -> Bool {
        get { contains(member) }
        set {
            if newValue { insert(member) } else { remove(member) }
        }
    }
}

private extension View {
    /// The macOS 26 search bezel strokes 1 point outside the field's frame;
    /// inset it so the visible outline ends on the content edge.
    @ViewBuilder
    func searchBezelInset() -> some View {
        if #available(macOS 26.0, *) {
            padding(.horizontal, 1)
        } else {
            self
        }
    }

    /// Segments share the content width on macOS 26 and later; earlier
    /// systems keep the native fitted control at the leading edge.
    @ViewBuilder
    func fullWidthSegments() -> some View {
        if #available(macOS 26.0, *) {
            buttonSizing(.flexible).frame(maxWidth: .infinity)
        } else {
            fixedSize()
        }
    }
}
