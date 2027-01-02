import SwiftUI

/// The info panel: filename and review metadata, photo histogram, camera/lens,
/// shooting settings, then the remaining EXIF fields.
struct MetadataPanel: View {
    /// EXIF detail and histogram analysis are secondary to the visible photo.
    /// A short dwell prevents key repeat from opening every transient file.
    private static let inspectionDebounceNanoseconds: UInt64 = 80_000_000

    @Environment(\.mediaReadAccess) private var sourceAccess
    @ObservedObject var store: SessionStore
    let item: PhotoItem

    @State private var fields: [MetadataField] = []
    @State private var fieldsRevision: PhotoContentRevision?
    @State private var histogram: HistogramAnalysis?
    @State private var histogramLoadFailed = false
    @State private var histogramRevision: PhotoContentRevision?
    @State private var rawHistogram: HistogramAnalysis?
    @State private var rawHistogramIsPending = false
    @State private var rawHistogramRevision: PhotoContentRevision?
    @State private var audioLevels: AudioLevelAnalysis?
    @State private var audioLevelsLoadFailed = false
    @State private var audioLevelsRevision: PhotoContentRevision?
    @State private var isEditingFilename = false
    @State private var filenameDraft = ""
    @State private var filenamePlan: SourceOrganizationPlan?
    @State private var filenamePlanningError: String?
    @State private var isPlanningFilename = false
    @State private var filenameSubmissionPending = false
    @State private var filenamePlanningTask: Task<Void, Never>?
    @State private var filenamePlanningCancelFlag: CancelFlag?
    @FocusState private var filenameIsFocused: Bool
    private struct MetadataLoadID: Hashable {
        let contentRevision: PhotoContentRevision
        let isMultipleSelection: Bool
    }

    private struct HistogramLoadID: Hashable {
        let contentRevision: PhotoContentRevision
        let isEligible: Bool
    }

    private struct AudioLevelsLoadID: Hashable {
        let contentRevision: PhotoContentRevision
        let isEligible: Bool
    }

    // Large camera-display values; focal length leads the labeled row below.
    private let shootingLabels = ["Aperture", "Shutter", "ISO"]
    private let secondaryShootingLabels = ["Focal length", "Exposure comp.", "White balance"]
    private let promotedLabels = [
        "Filename", "Camera", "Lens", "Aperture", "Shutter", "ISO",
        "Focal length", "Exposure comp.", "White balance"
    ]

    private var displayedHistogram: HistogramAnalysis? {
        displayedRawHistogram
            ?? (histogramRevision == item.contentRevision ? histogram : nil)
    }

    private var displayedRawHistogram: HistogramAnalysis? {
        rawHistogramRevision == item.contentRevision ? rawHistogram : nil
    }

    private var displayedHistogramSource: HistogramAnalysisSource {
        displayedRawHistogram == nil ? .renderedPreview : .rawDecode
    }

    private var displayedRawHistogramIsPending: Bool {
        rawHistogramRevision == item.contentRevision && rawHistogramIsPending
    }

    private var displayedHistogramLoadFailed: Bool {
        displayedHistogram == nil
            && histogramRevision == item.contentRevision
            && histogramLoadFailed
            && !displayedRawHistogramIsPending
    }

    private var showsAudioLevels: Bool {
        store.selectedIndices.count <= 1
            && (item.isVideo || item.isAudio)
            && item.isPlayableMedia
    }

    private var filenameExtension: String {
        let ext = item.primaryURL.pathExtension
        return ext.isEmpty ? "" : ".\(ext)"
    }

    private var audioLevelsLoadID: AudioLevelsLoadID {
        AudioLevelsLoadID(
            contentRevision: item.contentRevision,
            isEligible: showsAudioLevels
        )
    }

    private var displayedAudioLevels: AudioLevelAnalysis? {
        audioLevelsRevision == item.contentRevision ? audioLevels : nil
    }

    private var displayedAudioLevelsLoadFailed: Bool {
        audioLevelsRevision == item.contentRevision
            && audioLevelsLoadFailed
    }

    private var cameraName: String? {
        fields.first { $0.label == "Camera" }?.value
    }

    private var lensName: String? {
        fields.first { $0.label == "Lens" }?.value
    }

    private var primaryShootingFields: [MetadataField] {
        fields(for: shootingLabels)
    }

    private var secondaryShootingFields: [MetadataField] {
        fields(for: secondaryShootingLabels)
    }

    private var hasCameraLensInfo: Bool {
        cameraName != nil || lensName != nil
    }

    private var hasShootingInfo: Bool {
        !primaryShootingFields.isEmpty || !secondaryShootingFields.isEmpty
    }

    private var cameraLensText: String? {
        switch (cameraName, lensName) {
        case let (camera?, lens?): return "\(camera) + \(lens)"
        case let (camera?, nil): return camera
        case let (nil, lens?): return lens
        case (nil, nil): return nil
        }
    }

    private func fields(for labels: [String]) -> [MetadataField] {
        labels.compactMap { label in
            fields.first { $0.label == label }
        }
    }

    private var otherFields: [MetadataField] {
        // An Apple Photos item is headed by its number, so its file name has a row.
        fields.filter { !promotedLabels.contains($0.label) || ($0.label == "Filename" && store.reviewsApplePhotos && $0.value != item.displayName) }
    }

    private var metadataLoadID: MetadataLoadID {
        MetadataLoadID(
            contentRevision: item.contentRevision,
            isMultipleSelection: store.selectedIndices.count > 1
        )
    }

    private var showsHistogram: Bool {
        item.primaryFile.photosMedia == nil && store.selectedIndices.count <= 1
            && item.mediaKind == .photo
            && item.isSupported
    }

    private var histogramLoadID: HistogramLoadID {
        HistogramLoadID(
            contentRevision: item.contentRevision,
            isEligible: showsHistogram
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let multiSelectionSummary = store.multiSelectionSummary {
                    multiSelectionContent(multiSelectionSummary)
                } else {
                    singlePhotoContent
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.appBackground)
        #if LOUPPE_TEST_SEAMS
        .background(SessionRenderMarker(.metadata))
        #endif
        .task(id: metadataLoadID) {
            let requestedRevision = metadataLoadID.contentRevision
            // After a step from rest the last photo's rows stay, hidden, for the
            // next values. Quick steps would lay them out again on every press,
            // and text selected in them must not outlive their photo.
            if metadataLoadID.isMultipleSelection || !store.isIsolatedStep || Self.ownsSelectedText {
                fields = []
            }
            guard !metadataLoadID.isMultipleSelection else {
                // The selection summary uses scan-cached metadata only. Avoid
                // reopening the current file for fields that are not rendered.
                return
            }
            try? await Task.sleep(
                nanoseconds: Self.inspectionDebounceNanoseconds
            )
            guard !Task.isCancelled else { return }
            // The bounded reader retires this waiter on navigation; a queued
            // read never starts, and a running one keeps its own grant lease.
            let loaded: [MetadataField]?
            if let reference = item.primaryFile.photosMedia {
                loaded = MetadataExtractor.photosFields(for: item, details: await reference.session.details(assetID: reference.assetID))
            } else {
                // A slow drive or camera doesn't hold back what the scan already knows.
                let known = item.isVideo ? Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    fields = MetadataExtractor.openingFields(for: item)
                    fieldsRevision = requestedRevision
                } : nil
                loaded = await MetadataDetailPipeline.shared.fields(for: item, sourceAccess: sourceAccess)
                known?.cancel()
            }
            guard !Task.isCancelled else { return }
            fields = loaded ?? []
            fieldsRevision = requestedRevision
        }
        .task(id: histogramLoadID) {
            let requestedRevision = histogramLoadID.contentRevision
            guard histogramLoadID.isEligible else { return }
            try? await Task.sleep(
                nanoseconds: Self.inspectionDebounceNanoseconds
            )
            guard !Task.isCancelled else { return }
            let requestedItem = item
            let loaded = await HistogramPipeline.shared.analysis(
                for: requestedItem, sourceAccess: sourceAccess
            )
            guard !Task.isCancelled else { return }
            histogram = loaded
            histogramLoadFailed = (loaded == nil)
            histogramRevision = requestedRevision
        }
        .task(id: histogramLoadID) {
            let requestedRevision = histogramLoadID.contentRevision
            let requestedItem = item
            guard RawHistogramPipeline.supportsAnalysis(for: requestedItem) else { return }
            rawHistogramRevision = requestedRevision
            rawHistogram = RawHistogramPipeline.shared.cachedAnalysis(
                for: requestedItem
            )
            rawHistogramIsPending = histogramLoadID.isEligible && rawHistogram == nil
            guard rawHistogramIsPending else { return }

            let loaded = await RawHistogramPipeline.shared.analysis(
                for: requestedItem, sourceAccess: sourceAccess
            )
            guard !Task.isCancelled,
                  rawHistogramRevision == requestedRevision else { return }
            rawHistogram = loaded
            rawHistogramIsPending = false
        }
        .task(id: audioLevelsLoadID) {
            let requestedRevision = audioLevelsLoadID.contentRevision
            guard audioLevelsLoadID.isEligible else { return }
            try? await Task.sleep(
                nanoseconds: Self.inspectionDebounceNanoseconds
            )
            guard !Task.isCancelled else { return }
            let requestedItem = item
            let loaded = await AudioLevelPipeline.shared.analysis(for: requestedItem, sourceAccess: sourceAccess)
            guard !Task.isCancelled else { return }
            audioLevels = loaded
            audioLevelsLoadFailed = (loaded == nil)
            audioLevelsRevision = requestedRevision
        }
        .onChange(of: item.contentRevision) { _, _ in
            cancelFilenameEditing()
        }
        .onChange(of: store.selectedIndices.count > 1) { _, isMultiple in
            if isMultiple { cancelFilenameEditing() }
        }
        .onChange(of: filenameDraft) { _, _ in
            if isEditingFilename { refreshFilenamePlan() }
        }
        .onDisappear {
            cancelFilenameEditing()
        }
    }

    // MARK: - Single photo

    @ViewBuilder
    private var singlePhotoContent: some View {
        HStack(alignment: .center, spacing: 10) {
            filenameControl

            Spacer(minLength: 4)

            MetadataDecisionButton(store: store, size: 27)
        }

        MetadataEditingControls(store: store, showsDecision: false)

        Divider()

        if item.isPlayableMedia {
            MediaPlaybackSpeedControl(
                playback: store.videoPlayback,
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate
            )
            MediaTrackSelectionControls(item: item, playback: store.videoPlayback)
                .disabled(!store.canSetCurrentPlayableMediaPlaybackRate)
            Divider()
        }

        if showsAudioLevels {
            AudioLevelsSection(
                item: item,
                analysis: displayedAudioLevels,
                loadFailed: displayedAudioLevelsLoadFailed,
                playback: store.videoPlayback
            )
            Divider()
        }

        // Cues appear only when something needs attention, so they lead
        // before the always-present histogram.
        QualityCueDetailsView(store: store, item: item)

        if showsHistogram {
            QualityCueDivider(store: store, item: item)
            HistogramSection(
                item: item,
                analysis: displayedHistogram,
                source: displayedHistogramSource,
                loadFailed: displayedHistogramLoadFailed,
                store: store
            )
        }

        let isCurrent = fieldsRevision == item.contentRevision
        // Selectable text stays reachable for VoiceOver when it is hidden.
        if !fields.isEmpty, isCurrent || !NSWorkspace.shared.isVoiceOverEnabled {
            DrawnOnce(store: store, look: RowsLook(revision: fieldsRevision, fields: fields, showsHistogram: showsHistogram)) { look in
                VStack(alignment: .leading, spacing: 10) { fieldRows(of: look.revision) }
            }
            .equatable()
            .opacity(isCurrent ? 1 : 0)
            .allowsHitTesting(isCurrent)
            .accessibilityHidden(!isCurrent)
        }
    }

    private struct RowsLook: Equatable {
        let revision: PhotoContentRevision?
        let fields: [MetadataField]
        let showsHistogram: Bool
    }

    private static var ownsSelectedText: Bool {
        guard let window = NSApp.mainWindow, window.firstResponder !== window.contentView else { return false }
        return SessionKeyRoutingContext.responderOwnsText(window.firstResponder)
    }

    /// Everything read from the file, all of the photo with `revision`.
    @ViewBuilder
    private func fieldRows(of revision: PhotoContentRevision?) -> some View {
        if hasCameraLensInfo || hasShootingInfo || !otherFields.isEmpty {
            if showsHistogram { Divider() } else { QualityCueDivider(store: store, item: item) }
        }

        if let cameraLensText {
            cameraLensLine(cameraLensText)
        }

        if hasCameraLensInfo && hasShootingInfo {
            Divider()
        }

        if hasShootingInfo {
            VStack(spacing: 12) {
                if !primaryShootingFields.isEmpty {
                    metadataRow(primaryShootingFields, showLabels: false, emphasized: true)
                }
                if !secondaryShootingFields.isEmpty {
                    metadataRow(secondaryShootingFields)
                }
            }
        }

        if hasShootingInfo && !otherFields.isEmpty {
            Divider()
        }

        ForEach(otherFields) { field in
            LabeledReadout(label: L10n.label(field.label)) {
                Text(field.value)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            if let coordinate = field.coordinate {
                openInMapsButton(coordinate, of: revision)
            }
        }
    }

    /// A sibling of the GPS readout, outside its combined accessibility
    /// element. Nothing is looked up or sent until it is clicked.
    private func openInMapsButton(_ coordinate: PhotoGPSCoordinate, of revision: PhotoContentRevision?) -> some View {
        // The same native push button as Info's Rename Files….
        Button(L10n.text("Open in Maps")) {
            // Keyboard focus can still reach a hidden row.
            guard store.currentItem?.contentRevision == revision else { return }
            MapsLauncher.open(coordinate) {
                store.originalHandoffAlert = OriginalHandoffAlert(
                    title: L10n.text("Open in Maps"),
                    message: L10n.text("Maps couldn't show this location. Try again."))
            }
        }
        .help(L10n.text("Show this photo's location in Apple Maps"))
        .accessibilityHint(L10n.text("Show this photo's location in Apple Maps"))
        .accessibilityIdentifier("louppe.openInMaps")
        #if LOUPPE_TEST_SEAMS
        .background { OpenInMapsTestMarker(()).allowsHitTesting(false).accessibilityHidden(true) }
        #endif
    }

    private var filenameControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isEditingFilename {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(L10n.text("Filename"), text: $filenameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3.weight(.semibold))
                        .focused($filenameIsFocused)
                        .onSubmit { submitFilenameRename() }
                        .onExitCommand { cancelFilenameEditing() }
                        .accessibilityLabel(L10n.text("Filename without extension"))
                        .accessibilityHint(
                            L10n.text("Edit the name without its extension. Matching RAW, JPEG, and XMP files are renamed together.")
                        )
                    Text(filenameExtension)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Button {
                        cancelFilenameEditing()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Cancel filename editing"))
                    .help(L10n.text("Cancel filename editing"))
                }

                if isPlanningFilename {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Checking filename…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let filenamePlanningError {
                    Label(filenamePlanningError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let filenamePlan,
                          !filenamePlan.collisions.isEmpty {
                    Label(
                        filenamePlan.collisions[0].message,
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else if store.isRenamingSource {
                HStack(spacing: 7) {
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    ProgressView()
                        .controlSize(.small)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel(L10n.text("Renaming \(item.displayName)"))
            } else {
                Button {
                    beginFilenameEditing()
                } label: {
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!store.canRenameSource)
                // Lead with the full name: the heading truncates in the middle.
                .help("\(item.displayName)\n\(store.wholeFolderToolsUnavailableReason ?? L10n.text("Click to edit filename"))")
                .accessibilityLabel(item.displayName)
                .accessibilityHint(store.wholeFolderToolsUnavailableReason ?? L10n.text("Click to edit the filename in place."))
            }

            if let operationError = store.organizationError,
               !isEditingFilename,
               !store.isRenamingSource {
                Label(operationError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func beginFilenameEditing() {
        guard store.canRenameSource else { return }
        filenamePlanningTask?.cancel()
        filenameDraft = (item.displayName as NSString).deletingPathExtension
        filenamePlan = nil
        filenamePlanningError = nil
        isEditingFilename = true
        DispatchQueue.main.async {
            filenameIsFocused = true
        }
        refreshFilenamePlan()
    }

    private func cancelFilenameEditing() {
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenamePlanningCancelFlag = nil
        filenamePlanningTask = nil
        isPlanningFilename = false
        filenameSubmissionPending = false
        isEditingFilename = false
        filenameIsFocused = false
        filenamePlan = nil
        filenamePlanningError = nil
    }

    private func refreshFilenamePlan() {
        filenameSubmissionPending = false
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenamePlanningTask = nil
        filenamePlanningCancelFlag = nil
        filenamePlan = nil
        filenamePlanningError = nil
        guard isEditingFilename else {
            isPlanningFilename = false
            return
        }
        let requestedItemID = item.id
        let configuration = FileRenamingPlanner.sourceConfiguration(
            customBaseName: filenameDraft
        )
        let cancelFlag = CancelFlag()
        filenamePlanningCancelFlag = cancelFlag
        isPlanningFilename = true
        filenamePlanningTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            guard let snapshot = store.sourceFileRenamingPlanningSnapshot(
                itemID: requestedItemID
            ) else {
                isPlanningFilename = false
                filenamePlanningError = L10n.text("This filename can no longer be edited.")
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try SourceOrganizationPlanner.makePlan(
                        sourceFolder: snapshot.sourceFolder,
                        selectedItems: snapshot.selectedItems,
                        familyContextItems: snapshot.familyContextItems,
                        configuration: configuration,
                        knownOriginFolderPathBytesByFileID:
                            snapshot.knownOriginFolderPathBytesByFileID,
                        pairedFiles: snapshot.pairedFiles,
                        isCancelled: { cancelFlag.isSet }
                    )
                }
            }.value
            guard !Task.isCancelled, isEditingFilename else { return }
            filenamePlanningCancelFlag = nil
            isPlanningFilename = false
            switch result {
            case .success(let prepared):
                filenamePlan = prepared
            case .failure(let error):
                filenamePlanningError = error.localizedDescription
            }
            if filenameSubmissionPending {
                filenameSubmissionPending = false
                submitFilenameRename()
            }
        }
    }

    private func submitFilenameRename() {
        // Return may arrive while the debounced preflight is still running.
        // Apply that exact draft when it is ready; editing or cancelling clears
        // the request so a stale result can never rename a different draft.
        if isPlanningFilename {
            filenameSubmissionPending = true
            return
        }
        guard let filenamePlan, filenamePlan.canExecute else {
            filenameIsFocused = true
            return
        }
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenameIsFocused = false
        isEditingFilename = false
        store.startSourceRename(filenamePlan, presentsSheet: false)
    }

    // MARK: - Multiple photos

    @ViewBuilder
    private func multiSelectionContent(_ summary: PhotoSelectionSummary) -> some View {
        Text(selectionTitle(for: summary))
            .font(.title3.weight(.semibold))

        MetadataEditingControls(store: store)

        if !store.reviewsApplePhotos {
            Button(L10n.text("Rename Files…")) {
                store.presentMetadataFileRenaming()
            }
            .disabled(!store.canRenameSource)
            .help(store.wholeFolderToolsUnavailableReason ?? "")
        }

        Divider()

        if !store.reviewsApplePhotos {
            selectionSummaryField(L10n.text("Cameras"), value: summary.cameras.joined(separator: ", "))
            selectionSummaryField(L10n.text("Lenses"), value: summary.lenses.joined(separator: ", "))
        }
        if !summary.filmSimulations.isEmpty {
            selectionSummaryField(L10n.text("Film simulation"), value: summary.filmSimulations.joined(separator: ", "))
        }
        selectionSummaryField(L10n.text("Captured"), value: captureDateText(for: summary))
        if !store.reviewsApplePhotos {
            selectionSummaryField(L10n.text("Total size"),
                                  value: ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file))
        }
        selectionSummaryField(L10n.text("Types"), value: summary.fileTypes.joined(separator: ", "))
    }

    private func selectionTitle(for summary: PhotoSelectionSummary) -> String {
        if store.reviewsApplePhotos { return L10n.plural("%lld selected", summary.count) }
        let counts = [summary.count, summary.fileCount]
        return summary.photoCount == summary.count
            ? L10n.plural("%lld photos selected · %lld files", counts: counts)
            : L10n.plural("%lld media items selected · %lld files", counts: counts)
    }

    private func selectionSummaryField(_ label: String, value: String) -> some View {
        LabeledReadout(label: label, spacing: 2) {
            Text(value)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 3)
    }

    private func captureDateText(for summary: PhotoSelectionSummary) -> String {
        var lines: [String] = []
        if let range = summary.captureDayRange {
            if range.lowerBound == range.upperBound {
                lines.append(AppDateFormat.day(range.lowerBound))
            } else {
                lines.append(AppDateFormat.dayRange(
                    from: range.lowerBound,
                    to: range.upperBound
                ))
            }
        }
        if summary.unknownDateCount > 0 {
            let label: String
            if summary.photoCount == summary.count {
                label = L10n.plural("%lld photos without a capture date", summary.unknownDateCount)
            } else {
                label = L10n.plural("%lld media items without a capture date", summary.unknownDateCount)
            }
            lines.append(label)
        }
        return lines.isEmpty ? L10n.text("Unknown") : lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func metadataRow(
        _ rowFields: [MetadataField],
        showLabels: Bool = true,
        emphasized: Bool = false
    ) -> some View {
        if !rowFields.isEmpty {
            // All values on one line when they fit; otherwise two rows.
            ViewThatFits(in: .horizontal) {
                metadataFieldsLine(rowFields, showLabels: showLabels, emphasized: emphasized)
                VStack(spacing: 10) {
                    let half = (rowFields.count + 1) / 2
                    metadataFieldsLine(Array(rowFields.prefix(half)), showLabels: showLabels, emphasized: emphasized)
                    metadataFieldsLine(Array(rowFields.dropFirst(half)), showLabels: showLabels, emphasized: emphasized)
                }
            }
        }
    }

    private func metadataFieldsLine(
        _ rowFields: [MetadataField],
        showLabels: Bool,
        emphasized: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(rowFields) { field in
                VStack(spacing: 2) {
                    if showLabels {
                        Text(displayLabel(for: field))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if emphasized {
                        settingValue(for: field)
                            .fixedSize()
                    } else {
                        Text(field.value)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity)
                // One element per setting, named in full: the visible label is
                // abbreviated (Exp. comp., WB) or hidden in the hero row.
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: "\(L10n.label(field.label)) \(field.value)"))
            }
        }
    }

    /// Camera-display sizes for the hero row's numbers and their units.
    private static let heroValueSize: CGFloat = 18
    private static let heroUnitSize: CGFloat = 12

    private func settingValue(for field: MetadataField) -> some View {
        let largeFont = Font.system(size: Self.heroValueSize, weight: .semibold)
        let smallFont = Font.system(size: Self.heroUnitSize, weight: .semibold)
        let value = field.value

        switch field.label {
        case "Aperture" where value.hasPrefix("f/"):
            return Text("f/\(Text(String(value.dropFirst(2))).font(largeFont))")
                .font(smallFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .textSelection(.enabled)
        case "Shutter" where value.hasPrefix("1/"):
            let remainder = String(value.dropFirst(2))
            let suffix = remainder.hasSuffix("s") ? "s" : ""
            let number = suffix.isEmpty ? remainder : String(remainder.dropLast())
            return Text("1/\(Text(number).font(largeFont))\(suffix)")
                .font(smallFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .textSelection(.enabled)
        case "ISO":
            return Text("ISO\u{2009}\(Text(value).font(largeFont))")
                .font(smallFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .textSelection(.enabled)
        default:
            return Text(value)
                .font(largeFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .textSelection(.enabled)
        }
    }

    private func displayLabel(for field: MetadataField) -> String {
        switch field.label {
        case "Exposure comp.": return L10n.text("Exp. comp.")
        case "White balance": return L10n.text("WB")
        default: return L10n.label(field.label)
        }
    }

    /// Camera and lens on one line when they fit; otherwise each on its own
    /// line, wrapping long lens names instead of clipping them.
    private func cameraLensLine(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
                .font(.subheadline)
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            VStack(spacing: 2) {
                if let cameraName { metadataValue(cameraName, emphasized: true) }
                if let lensName { metadataValue(lensName, emphasized: true) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func metadataValue(_ value: String, emphasized: Bool = false) -> some View {
        Text(value)
            .font(emphasized ? .subheadline : .callout)
            .foregroundStyle(emphasized ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
    }

}

private struct MediaPlaybackSpeedControl: View {
    @ObservedObject var playback: VideoPlaybackController
    let isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Playback speed"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Picker(
                L10n.text("Media playback speed"),
                selection: Binding(
                    get: { playback.playbackRate },
                    set: { playback.setPlaybackRate($0) }
                )
            ) {
                ForEach(VideoPlaybackController.availablePlaybackRates, id: \.self) {
                    rate in
                    Text(speedLabel(rate)).tag(rate)
                }
            }
            .pickerStyle(.segmented)
            .tint(Color.louppeFilledAccent)
            .labelsHidden()
            .disabled(!isEnabled)
            .accessibilityHint(L10n.text("Applies to video and audio playback."))
        }
    }

    private func speedLabel(_ rate: Double) -> String {
        rate.rounded() == rate ? "\(Int(rate))×" : "\(rate)×"
    }
}
