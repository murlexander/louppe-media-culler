import SwiftUI

struct MetadataPanel: View {
    /// EXIF detail and histogram analysis are secondary to the visible photo.
    /// A short dwell prevents key repeat from opening every transient file.
    private static let inspectionDebounceNanoseconds: UInt64 = 80_000_000

    @Environment(\.mediaReadAccess) private var sourceAccess
    @ObservedObject var store: SessionStore
    let item: PhotoItem

    @State var fields: [MetadataField] = []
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
    @State var isEditingFilename = false
    @State var filenameDraft = ""
    @State var filenamePlan: SourceOrganizationPlan?
    @State var filenamePlanningError: String?
    @State var isPlanningFilename = false
    @State var filenameSubmissionPending = false
    @State var filenamePlanningTask: Task<Void, Never>?
    @State var filenamePlanningCancelFlag: CancelFlag?
    @FocusState var filenameIsFocused: Bool

    /// What restarts a load: another photo, or whether the panel shows it.
    private struct LoadID: Hashable {
        let contentRevision: PhotoContentRevision
        let isEligible: Bool
    }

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

    var filenameExtension: String {
        let ext = item.primaryURL.pathExtension
        return ext.isEmpty ? "" : ".\(ext)"
    }

    private var audioLevelsLoadID: LoadID {
        LoadID(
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

    var primaryShootingFields: [MetadataField] {
        fields(for: shootingLabels)
    }

    var secondaryShootingFields: [MetadataField] {
        fields(for: secondaryShootingLabels)
    }

    func fields(for labels: [String]) -> [MetadataField] {
        labels.compactMap { label in
            fields.first { $0.label == label }
        }
    }

    private var otherFields: [MetadataField] {
        // An Apple Photos item is headed by its number, so its file name has a row.
        fields.filter { !promotedLabels.contains($0.label) || ($0.label == "Filename" && store.reviewsApplePhotos && $0.value != item.displayName) }
    }

    private var metadataLoadID: LoadID {
        LoadID(
            contentRevision: item.contentRevision,
            isEligible: store.selectedIndices.count <= 1
        )
    }

    private var showsHistogram: Bool {
        item.primaryFile.photosMedia == nil && store.selectedIndices.count <= 1
            && item.mediaKind == .photo
            && item.isSupported
    }

    private var histogramLoadID: LoadID {
        LoadID(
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
            if !metadataLoadID.isEligible || !store.isIsolatedStep || Self.ownsSelectedText {
                fields = []
            }
            guard metadataLoadID.isEligible else {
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
}
