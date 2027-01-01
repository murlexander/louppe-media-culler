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

    @State private var qualityExpanded = false
    @State private var burstsExpanded = false
    @State private var decisionExpanded = false
    @State private var starsExpanded = false
    @State private var colorExpanded = false
    @State private var dateExpanded = false
    @State private var mediaExpanded = false
    @State private var durationExpanded = false
    @State private var videoDetailsExpanded = false
    @State private var cameraSettingsExpanded = false
    @State private var subfoldersExpanded = false
    @State private var fileTypesExpanded = false
    @State private var camerasExpanded = false
    @State private var lensesExpanded = false
    @State private var filmSimulationsExpanded = false

    @State private var apertureFromText = ""
    @State private var apertureToText = ""
    @State private var shutterFromText = ""
    @State private var shutterToText = ""
    @State private var isoFromText = ""
    @State private var isoToText = ""
    @State private var durationFromText = ""
    @State private var durationToText = ""
    @State private var videoFrameRateFromText = ""
    @State private var videoFrameRateToText = ""
    @State private var settingCommitTask: Task<Void, Never>?
    @State private var editedSettingFields: Set<SettingField> = []
    @State private var isSearchFocusRequested = false
    @FocusState private var focusedSettingField: SettingField?

    private enum SettingField: Hashable {
        case apertureFrom, apertureTo
        case shutterFrom, shutterTo
        case isoFrom, isoTo
        case durationFrom, durationTo
        case videoFrameRateFrom, videoFrameRateTo

        var accessibilityLabel: String {
            switch self {
            case .apertureFrom: return L10n.text("Minimum aperture")
            case .apertureTo: return L10n.text("Maximum aperture")
            case .shutterFrom: return L10n.text("Minimum shutter speed")
            case .shutterTo: return L10n.text("Maximum shutter speed")
            case .isoFrom: return L10n.text("Minimum ISO")
            case .isoTo: return L10n.text("Maximum ISO")
            case .durationFrom: return L10n.text("Minimum media duration")
            case .durationTo: return L10n.text("Maximum media duration")
            case .videoFrameRateFrom: return L10n.text("Minimum video frame rate")
            case .videoFrameRateTo: return L10n.text("Maximum video frame rate")
            }
        }
    }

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

                    if store.facets.availableMediaKinds.count > 1 {
                        Divider()
                        mediaSection
                    }

                    if store.facets.durationRange != nil {
                        Divider()
                        durationSection
                    }

                    if !store.reviewsApplePhotos,
                       !store.facets.availableVideoResolutions.isEmpty
                        || !store.facets.availableVideoCodecs.isEmpty
                        || store.facets.videoFrameRateRange != nil {
                        Divider()
                        videoDetailsSection
                    }

                    if !store.reviewsApplePhotos {
                        Divider()
                        fileTypesSection
                    }

                    if store.facets.availableSubfolders.count > 1 {
                        Divider()
                        subfoldersSection
                    }

                    if store.facets.availableCameras.count > 1 {
                        Divider()
                        camerasSection
                    }

                    if !store.facets.availableFilmSimulations.isEmpty {
                        Divider()
                        filmSimulationsSection
                    }

                    if store.facets.availableLenses.count > 1 {
                        Divider()
                        lensesSection
                    }

                    if store.facets.apertureRange != nil || store.facets.shutterRange != nil || store.facets.isoRange != nil {
                        Divider()
                        cameraSettingsSection
                    }
                }
            }
            Divider()
        }
    }

    private var qualitySection: some View {
        FilterDisclosureSection(title: L10n.text("Quality cues"), isExpanded: $qualityExpanded) {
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
        FilterDisclosureSection(title: L10n.text("Capture bursts"), isExpanded: $burstsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.text("Show capture bursts"), isOn: Binding(
                    get: { store.groupedReview.mode == .captureBursts },
                    set: { enabled in
                        if enabled { store.groupedReview.enter(.captureBursts) }
                        else { store.groupedReview.cancelAnalysis(); store.groupedReview.exit() }
                    }
                ))
                .disabled(store.isFileOperationRunning || store.items.isEmpty)
                if store.groupedReview.isAnalyzing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Checking photo dates…"))
                        Button(L10n.text("Cancel")) { store.groupedReview.cancelAnalysis() }
                    }
                }
                Text(store.groupedReview.burstCoverageSummary)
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
        FilterDisclosureSection(title: L10n.text("Decision details"), isExpanded: $decisionExpanded,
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
        FilterDisclosureSection(title: L10n.text("Star rating"), isExpanded: $starsExpanded,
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
        FilterDisclosureSection(title: L10n.text("Color label"), isExpanded: $colorExpanded,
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
        FilterDateSection(store: store, isExpanded: $dateExpanded)
    }

    // MARK: - Media

    private var mediaSection: some View {
        FilterDisclosureSection(title: L10n.text("Media"), isExpanded: $mediaExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(store.facets.availableMediaKinds, id: \.self) { kind in
                    Toggle(isOn: exclusionBinding(kind, \.excludedMediaKinds)) {
                        labeledCount(kind.localizedLabel, store.facets.mediaKindCounts[kind, default: 0])
                    }
                }
            }
        }
    }

    private var durationSection: some View {
        FilterDisclosureSection(title: L10n.text("Media duration"), isExpanded: $durationExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(L10n.text("From"))
                    validatedTextField(
                        $durationFromText,
                        field: .durationFrom,
                        width: 76,
                        invalid: !durationDraftIsValid
                    )
                    Text(L10n.text("to")).foregroundStyle(.secondary)
                    validatedTextField(
                        $durationToText,
                        field: .durationTo,
                        width: 76,
                        invalid: !durationDraftIsValid
                    )
                }
                .padding(.leading, 20)
                Text(L10n.text("Use m:ss or h:mm:ss"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
                if !durationDraftIsValid { invalidRangeMessage }
            }
            .onChange(of: durationFromText) { scheduleSettingCommit() }
            .onChange(of: durationToText) { scheduleSettingCommit() }
        }
    }

    private var videoDetailsSection: some View {
        FilterDisclosureSection(title: L10n.text("Video details"), isExpanded: $videoDetailsExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if !store.facets.availableVideoResolutions.isEmpty {
                    videoFacet(
                        title: L10n.text("Resolution"),
                        values: store.facets.availableVideoResolutions,
                        counts: store.facets.videoResolutionCounts,
                        set: \.excludedVideoResolutions
                    )
                }
                if !store.facets.availableVideoCodecs.isEmpty {
                    videoFacet(
                        title: L10n.text("Codec"),
                        values: store.facets.availableVideoCodecs,
                        counts: store.facets.videoCodecCounts,
                        set: \.excludedVideoCodecs
                    )
                }
                if store.facets.videoFrameRateRange != nil {
                    videoFrameRateSetting
                }
            }
        }
    }

    private func videoFacet(
        title: String,
        values: [String],
        counts: [String: Int],
        set: WritableKeyPath<PhotoFilter, Set<String>>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout)
            ForEach(values, id: \.self) { value in
                Toggle(isOn: exclusionBinding(value, set)) {
                    labeledCount(value == "Unknown resolution" || value == "Unknown video codec" ? L10n.label(value) : value, counts[value, default: 0])
                }
            }
        }
    }

    private var videoFrameRateSetting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Frame rate"))
                .font(.callout)
            HStack(spacing: 5) {
                Text(L10n.text("From"))
                validatedTextField(
                    $videoFrameRateFromText,
                    field: .videoFrameRateFrom,
                    width: 62,
                    invalid: !videoFrameRateDraftIsValid
                )
                Text(L10n.text("to")).foregroundStyle(.secondary)
                validatedTextField(
                    $videoFrameRateToText,
                    field: .videoFrameRateTo,
                    width: 62,
                    invalid: !videoFrameRateDraftIsValid
                )
                Text("fps").foregroundStyle(.secondary)
            }
            .padding(.leading, 20)
            if !videoFrameRateDraftIsValid { invalidRangeMessage }
        }
        .onChange(of: videoFrameRateFromText) { scheduleSettingCommit() }
        .onChange(of: videoFrameRateToText) { scheduleSettingCommit() }
    }

    private var cameraSettingsSection: some View {
        FilterDisclosureSection(title: L10n.text("Camera settings"), isExpanded: $cameraSettingsExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if store.facets.apertureRange != nil { apertureSetting }
                if store.facets.shutterRange != nil { shutterSetting }
                if store.facets.isoRange != nil { isoSetting }
            }
        }
    }

    private var apertureSetting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Aperture"))
            HStack(spacing: 5) {
                Text(L10n.text("From"))
                Text("f/").foregroundStyle(.secondary)
                validatedTextField($apertureFromText, field: .apertureFrom, width: 52, invalid: !apertureDraftIsValid)
                Text(L10n.text("to")).foregroundStyle(.secondary)
                Text("f/").foregroundStyle(.secondary)
                validatedTextField($apertureToText, field: .apertureTo, width: 52, invalid: !apertureDraftIsValid)
            }
            .padding(.leading, 20)
            if !apertureDraftIsValid { invalidRangeMessage }
        }
        .onChange(of: apertureFromText) { scheduleSettingCommit() }
        .onChange(of: apertureToText) { scheduleSettingCommit() }
    }

    private var shutterSetting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Shutter speed"))
            HStack(spacing: 5) {
                Text(L10n.text("From"))
                validatedTextField($shutterFromText, field: .shutterFrom, width: 72, invalid: !shutterDraftIsValid)
                Text(L10n.text("to")).foregroundStyle(.secondary)
                validatedTextField($shutterToText, field: .shutterTo, width: 72, invalid: !shutterDraftIsValid)
            }
            .padding(.leading, 20)
            if !shutterDraftIsValid { invalidRangeMessage }
        }
        .onChange(of: shutterFromText) { scheduleSettingCommit() }
        .onChange(of: shutterToText) { scheduleSettingCommit() }
    }

    private var isoSetting: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ISO")
            HStack(spacing: 5) {
                Text(L10n.text("From"))
                validatedTextField($isoFromText, field: .isoFrom, width: 68, invalid: !isoDraftIsValid)
                Text(L10n.text("to")).foregroundStyle(.secondary)
                validatedTextField($isoToText, field: .isoTo, width: 68, invalid: !isoDraftIsValid)
            }
            .padding(.leading, 20)
            if !isoDraftIsValid { invalidRangeMessage }
        }
        .onChange(of: isoFromText) { scheduleSettingCommit() }
        .onChange(of: isoToText) { scheduleSettingCommit() }
    }

    private var invalidRangeMessage: some View {
        Label(L10n.text("Enter a valid range"), systemImage: "exclamationmark.circle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .padding(.leading, 20)
    }

    private func validatedTextField(
        _ text: Binding<String>,
        field: SettingField,
        width: CGFloat,
        invalid: Bool
    ) -> some View {
        TextField("", text: Binding {
            text.wrappedValue
        } set: { value in
            editedSettingFields.insert(field)
            text.wrappedValue = value
        })
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($focusedSettingField, equals: field)
            .accessibilityLabel(field.accessibilityLabel)
            .accessibilityHint(invalid ? L10n.text("Invalid range") : "")
            .frame(width: width)
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(invalid ? Color.red : Color.clear, lineWidth: 1)
            }
    }

    // MARK: - Facet sections

    private var subfoldersSection: some View {
        FilterDisclosureSection(title: L10n.text("Subfolders"), isExpanded: $subfoldersExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(store.facets.availableSubfolders, id: \.self) { subfolder in
                    Toggle(isOn: exclusionBinding(subfolder, \.excludedSubfolders)) {
                        labeledCount(subfolder == "None" ? L10n.text("None") : subfolder, store.facets.subfolderCounts[subfolder, default: 0])
                    }
                }
            }
        }
    }

    private var fileTypesSection: some View {
        FilterDisclosureSection(title: L10n.text("File types"), isExpanded: $fileTypesExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(store.facets.availableTypes, id: \.self) { type in
                    Toggle(isOn: exclusionBinding(type, \.excludedTypes)) {
                        labeledCount(type, store.facets.typeCounts[type, default: 0])
                    }
                }
            }
        }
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
        FilterDisclosureSection(title: L10n.text("Camera"), isExpanded: $camerasExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(store.facets.availableCameras, id: \.self) { camera in
                    Toggle(isOn: exclusionBinding(camera, \.excludedCameras)) {
                        labeledCount(camera == "Unknown" ? L10n.text("Unknown") : camera, store.facets.cameraCounts[camera, default: 0])
                    }
                }
            }
        }
    }

    private var lensesSection: some View {
        FilterDisclosureSection(title: L10n.text("Lens"), isExpanded: $lensesExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(store.facets.availableLenses, id: \.self) { lens in
                    Toggle(isOn: exclusionBinding(lens, \.excludedLenses)) {
                        labeledCount(lens == "Unknown" ? L10n.text("Unknown") : lens, store.facets.lensCounts[lens, default: 0])
                    }
                }
            }
        }
    }

    private var filmSimulationsSection: some View {
        FilterDisclosureSection(title: L10n.text("Film simulation"), isExpanded: $filmSimulationsExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                FilterSelectionActions(selectAllTitle: L10n.text("All"), clearTitle: L10n.text("None")) {
                    store.filter.excludedFilmSimulations = []
                } clear: {
                    store.filter.excludedFilmSimulations = Set(store.facets.availableFilmSimulations)
                }
                ForEach(store.facets.availableFilmSimulations, id: \.self) { simulation in
                    Toggle(isOn: exclusionBinding(simulation, \.excludedFilmSimulations)) {
                        labeledCount(simulation.label, store.facets.filmSimulationCounts[simulation, default: 0])
                    }
                }
            }
        }
    }

    private func resetFilter() {
        focusedSettingField = nil
        store.groupedReview.exit()
        store.resetFilter()
        syncAllSettingDrafts()
    }

    private var canResetFilter: Bool {
        store.filterCanReset || store.groupedReview.isActive || store.groupedReview.isAnalyzing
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

    private var apertureDraftIsValid: Bool {
        draftIsValid(
            available: store.facets.apertureRange,
            currentFrom: store.filter.aperture.from, currentTo: store.filter.aperture.to,
            isEnabled: store.filter.aperture.isEnabled,
            fromText: apertureFromText, toText: apertureToText,
            fromField: .apertureFrom, toField: .apertureTo,
            parse: Self.parseAperture,
            snap: { Self.snapAperture($0, toDisplayedBound: $1) }
        )
    }

    private var shutterDraftIsValid: Bool {
        draftIsValid(
            available: store.facets.shutterRange,
            currentFrom: store.filter.shutter.from, currentTo: store.filter.shutter.to,
            isEnabled: store.filter.shutter.isEnabled,
            fromText: shutterFromText, toText: shutterToText,
            fromField: .shutterFrom, toField: .shutterTo,
            parse: Self.parseShutter,
            snap: { Self.snapShutter($0, toDisplayedBound: $1) }
        )
    }

    private var isoDraftIsValid: Bool {
        draftIsValid(
            available: store.facets.isoRange,
            currentFrom: store.filter.iso.from, currentTo: store.filter.iso.to,
            isEnabled: store.filter.iso.isEnabled,
            fromText: isoFromText, toText: isoToText,
            fromField: .isoFrom, toField: .isoTo,
            parse: Self.parseISO,
            snap: { Self.snapISO($0, toDisplayedBound: $1) }
        )
    }

    private var durationDraftIsValid: Bool {
        draftIsValid(
            available: store.facets.durationRange,
            currentFrom: store.filter.duration.from, currentTo: store.filter.duration.to,
            isEnabled: store.filter.duration.isEnabled,
            fromText: durationFromText, toText: durationToText,
            fromField: .durationFrom, toField: .durationTo,
            parse: Self.parseDuration,
            snap: { Self.snapDuration($0, toDisplayedBound: $1) }
        )
    }

    private var videoFrameRateDraftIsValid: Bool {
        draftIsValid(
            available: store.facets.videoFrameRateRange,
            currentFrom: store.filter.videoFrameRate.from, currentTo: store.filter.videoFrameRate.to,
            isEnabled: store.filter.videoFrameRate.isEnabled,
            fromText: videoFrameRateFromText, toText: videoFrameRateToText,
            fromField: .videoFrameRateFrom, toField: .videoFrameRateTo,
            parse: Self.parseVideoFrameRate,
            snap: { Self.snapVideoFrameRate($0, toDisplayedBound: $1) }
        )
    }

    private func draftIsValid(
        available: ClosedRange<Double>?, currentFrom: Double, currentTo: Double,
        isEnabled: Bool, fromText: String, toText: String,
        fromField: SettingField, toField: SettingField,
        parse: (String) -> Double?, snap: (Double, Double) -> Double
    ) -> Bool {
        let editedFrom = editedSettingFields.contains(fromField)
        let editedTo = editedSettingFields.contains(toField)
        guard editedFrom || editedTo else { return true }
        guard let available else { return false }
        return NumericFilterRangeDraft.resolve(
            available: available, currentFrom: currentFrom, currentTo: currentTo,
            isEnabled: isEnabled, fromText: fromText, toText: toText,
            editedFrom: editedFrom, editedTo: editedTo, parse: parse, snap: snap
        ) != nil
    }

    private func commitApertureDrafts(to filter: inout PhotoFilter) {
        guard let available = store.facets.apertureRange,
              let resolved = NumericFilterRangeDraft.resolve(
                available: available,
                currentFrom: filter.aperture.from, currentTo: filter.aperture.to,
                isEnabled: filter.aperture.isEnabled,
                fromText: apertureFromText, toText: apertureToText,
                editedFrom: editedSettingFields.contains(.apertureFrom),
                editedTo: editedSettingFields.contains(.apertureTo),
                parse: Self.parseAperture,
                snap: { Self.snapAperture($0, toDisplayedBound: $1) }
              ) else { return }
        filter.aperture.from = resolved.from
        filter.aperture.to = resolved.to
        filter.aperture.isEnabled = resolved.from != available.lowerBound
            || resolved.to != available.upperBound
        editedSettingFields.subtract([.apertureFrom, .apertureTo])
    }

    private func commitShutterDrafts(to filter: inout PhotoFilter) {
        guard let available = store.facets.shutterRange,
              let resolved = NumericFilterRangeDraft.resolve(
                available: available,
                currentFrom: filter.shutter.from, currentTo: filter.shutter.to,
                isEnabled: filter.shutter.isEnabled,
                fromText: shutterFromText, toText: shutterToText,
                editedFrom: editedSettingFields.contains(.shutterFrom),
                editedTo: editedSettingFields.contains(.shutterTo),
                parse: Self.parseShutter,
                snap: { Self.snapShutter($0, toDisplayedBound: $1) }
              ) else { return }
        filter.shutter.from = resolved.from
        filter.shutter.to = resolved.to
        filter.shutter.isEnabled = resolved.from != available.lowerBound
            || resolved.to != available.upperBound
        editedSettingFields.subtract([.shutterFrom, .shutterTo])
    }

    private func commitISODrafts(to filter: inout PhotoFilter) {
        guard let available = store.facets.isoRange,
              let resolved = NumericFilterRangeDraft.resolve(
                available: available,
                currentFrom: filter.iso.from, currentTo: filter.iso.to,
                isEnabled: filter.iso.isEnabled,
                fromText: isoFromText, toText: isoToText,
                editedFrom: editedSettingFields.contains(.isoFrom),
                editedTo: editedSettingFields.contains(.isoTo),
                parse: Self.parseISO,
                snap: { Self.snapISO($0, toDisplayedBound: $1) }
              ) else { return }
        filter.iso.from = resolved.from
        filter.iso.to = resolved.to
        filter.iso.isEnabled = resolved.from != available.lowerBound
            || resolved.to != available.upperBound
        editedSettingFields.subtract([.isoFrom, .isoTo])
    }

    private func commitDurationDrafts(to filter: inout PhotoFilter) {
        guard let available = store.facets.durationRange,
              let resolved = NumericFilterRangeDraft.resolve(
                available: available,
                currentFrom: filter.duration.from, currentTo: filter.duration.to,
                isEnabled: filter.duration.isEnabled,
                fromText: durationFromText, toText: durationToText,
                editedFrom: editedSettingFields.contains(.durationFrom),
                editedTo: editedSettingFields.contains(.durationTo),
                parse: Self.parseDuration,
                snap: { Self.snapDuration($0, toDisplayedBound: $1) }
              ) else { return }
        filter.duration.from = resolved.from
        filter.duration.to = resolved.to
        filter.duration.isEnabled = resolved.from != available.lowerBound
            || resolved.to != available.upperBound
        editedSettingFields.subtract([.durationFrom, .durationTo])
    }

    private func commitVideoFrameRateDrafts(to filter: inout PhotoFilter) {
        guard let available = store.facets.videoFrameRateRange,
              let resolved = NumericFilterRangeDraft.resolve(
                available: available,
                currentFrom: filter.videoFrameRate.from, currentTo: filter.videoFrameRate.to,
                isEnabled: filter.videoFrameRate.isEnabled,
                fromText: videoFrameRateFromText, toText: videoFrameRateToText,
                editedFrom: editedSettingFields.contains(.videoFrameRateFrom),
                editedTo: editedSettingFields.contains(.videoFrameRateTo),
                parse: Self.parseVideoFrameRate,
                snap: { Self.snapVideoFrameRate($0, toDisplayedBound: $1) }
              ) else { return }
        filter.videoFrameRate.from = resolved.from
        filter.videoFrameRate.to = resolved.to
        filter.videoFrameRate.isEnabled = resolved.from != available.lowerBound
            || resolved.to != available.upperBound
        editedSettingFields.subtract([.videoFrameRateFrom, .videoFrameRateTo])
    }

    private func syncAllSettingDrafts() {
        editedSettingFields.removeAll()
        if let range = store.facets.apertureRange {
            let from = store.filter.aperture.from > 0 ? store.filter.aperture.from : range.lowerBound
            let to = store.filter.aperture.to > 0 ? store.filter.aperture.to : range.upperBound
            apertureFromText = Self.formatDecimal(from)
            apertureToText = Self.formatDecimal(to)
        }
        if let range = store.facets.shutterRange {
            let from = store.filter.shutter.from > 0 ? store.filter.shutter.from : range.lowerBound
            let to = store.filter.shutter.to > 0 ? store.filter.shutter.to : range.upperBound
            shutterFromText = Self.formatShutter(from)
            shutterToText = Self.formatShutter(to)
        }
        if let range = store.facets.isoRange {
            let from = store.filter.iso.from > 0 ? store.filter.iso.from : range.lowerBound
            let to = store.filter.iso.to > 0 ? store.filter.iso.to : range.upperBound
            isoFromText = Self.formatISO(from)
            isoToText = Self.formatISO(to)
        }
        if let range = store.facets.durationRange {
            let from = store.filter.duration.isEnabled ? store.filter.duration.from : range.lowerBound
            let to = store.filter.duration.isEnabled ? store.filter.duration.to : range.upperBound
            durationFromText = Self.formatDuration(from)
            durationToText = Self.formatDuration(to)
        }
        if let range = store.facets.videoFrameRateRange {
            let from = store.filter.videoFrameRate.isEnabled
                ? store.filter.videoFrameRate.from : range.lowerBound
            let to = store.filter.videoFrameRate.isEnabled
                ? store.filter.videoFrameRate.to : range.upperBound
            videoFrameRateFromText = Self.formatVideoFrameRate(from)
            videoFrameRateToText = Self.formatVideoFrameRate(to)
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
        commitApertureDrafts(to: &updated)
        commitShutterDrafts(to: &updated)
        commitISODrafts(to: &updated)
        commitDurationDrafts(to: &updated)
        commitVideoFrameRateDrafts(to: &updated)
        if updated != store.filter {
            // One assignment means one pass across the photo list even if
            // several camera-setting fields changed before the debounce fired.
            store.filter = updated
        }
    }

    private func restoreInvalidDraft(for field: SettingField) {
        switch field {
        case .apertureFrom where !apertureDraftIsValid:
            apertureFromText = Self.formatDecimal(store.filter.aperture.from)
        case .apertureTo where !apertureDraftIsValid:
            apertureToText = Self.formatDecimal(store.filter.aperture.to)
        case .shutterFrom where !shutterDraftIsValid:
            shutterFromText = Self.formatShutter(store.filter.shutter.from)
        case .shutterTo where !shutterDraftIsValid:
            shutterToText = Self.formatShutter(store.filter.shutter.to)
        case .isoFrom where !isoDraftIsValid:
            isoFromText = Self.formatISO(store.filter.iso.from)
        case .isoTo where !isoDraftIsValid:
            isoToText = Self.formatISO(store.filter.iso.to)
        case .durationFrom where !durationDraftIsValid:
            durationFromText = Self.formatDuration(store.filter.duration.from)
        case .durationTo where !durationDraftIsValid:
            durationToText = Self.formatDuration(store.filter.duration.to)
        case .videoFrameRateFrom where !videoFrameRateDraftIsValid:
            videoFrameRateFromText = Self.formatVideoFrameRate(
                store.filter.videoFrameRate.from
            )
        case .videoFrameRateTo where !videoFrameRateDraftIsValid:
            videoFrameRateToText = Self.formatVideoFrameRate(
                store.filter.videoFrameRate.to
            )
        default:
            return
        }
        editedSettingFields.remove(field)
    }

    // MARK: - Formatting

    private static func parseAperture(_ text: String) -> Double? {
        var value = normalizedNumberText(text).lowercased()
        if value.hasPrefix("f/") { value.removeFirst(2) }
        guard let number = Double(value), number.isFinite, number > 0 else { return nil }
        return number
    }

    private static func parseShutter(_ text: String) -> Double? {
        var value = normalizedNumberText(text).lowercased()
        if value.hasSuffix("s") { value.removeLast() }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        let seconds: Double?
        if components.count == 2,
           let numerator = Double(components[0]),
           let denominator = Double(components[1]),
           denominator != 0 {
            seconds = numerator / denominator
        } else if components.count == 1 {
            seconds = Double(value)
        } else {
            seconds = nil
        }
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private static func parseISO(_ text: String) -> Double? {
        guard let number = Double(normalizedNumberText(text)),
              number.isFinite,
              number > 0,
              number.rounded() == number else { return nil }
        return number
    }

    private static func parseDuration(_ text: String) -> Double? {
        var value = normalizedNumberText(text).lowercased()
        if value.hasSuffix("s") { value.removeLast() }
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        let seconds: Double?
        switch fields.count {
        case 1:
            seconds = Double(fields[0])
        case 2:
            if let minutes = Double(fields[0]), minutes >= 0,
               let remainder = Double(fields[1]), remainder >= 0, remainder < 60 {
                seconds = minutes * 60 + remainder
            } else {
                seconds = nil
            }
        case 3:
            if let hours = Double(fields[0]), hours >= 0,
               let minutes = Double(fields[1]), minutes >= 0, minutes < 60,
               let remainder = Double(fields[2]), remainder >= 0, remainder < 60 {
                seconds = hours * 3600 + minutes * 60 + remainder
            } else {
                seconds = nil
            }
        default:
            seconds = nil
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func parseVideoFrameRate(_ text: String) -> Double? {
        guard let value = Double(normalizedNumberText(text)),
              MediaNumeric.frameRate(value) != nil
        else { return nil }
        return value
    }

    private static func normalizedNumberText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
    }

    private static func formatDecimal(_ value: Double) -> String {
        MetadataFormat.decimal(value)
    }

    private static func formatShutter(_ seconds: Double) -> String {
        MetadataFormat.shutter(seconds)
    }

    private static func formatISO(_ value: Double) -> String {
        MetadataFormat.iso(value)
    }

    private static func formatDuration(_ value: Double) -> String {
        MediaDurationFormat.display(value)
    }

    private static func formatVideoFrameRate(_ value: Double) -> String {
        VideoMetadataFormat.frameRate(value)
            .replacingOccurrences(of: " fps", with: "")
    }

    /// Display formatting rounds some legal EXIF values. If the user-entered
    /// value equals what a folder bound displays, retain the exact bound so a
    /// neutral full range cannot accidentally exclude its edge photo.
    private static func snapAperture(_ value: Double, toDisplayedBound bound: Double) -> Double {
        parseAperture(formatDecimal(bound)) == value ? bound : value
    }

    private static func snapShutter(_ value: Double, toDisplayedBound bound: Double) -> Double {
        parseShutter(formatShutter(bound)) == value ? bound : value
    }

    private static func snapISO(_ value: Double, toDisplayedBound bound: Double) -> Double {
        parseISO(formatISO(bound)) == value ? bound : value
    }

    private static func snapDuration(_ value: Double, toDisplayedBound bound: Double) -> Double {
        parseDuration(formatDuration(bound)) == value ? bound : value
    }

    private static func snapVideoFrameRate(
        _ value: Double,
        toDisplayedBound bound: Double
    ) -> Double {
        parseVideoFrameRate(formatVideoFrameRate(bound)) == value ? bound : value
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
