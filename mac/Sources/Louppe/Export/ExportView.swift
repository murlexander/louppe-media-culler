import SwiftUI

func warningText(_ text: String, alignment: TextAlignment = .leading) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.orange)
        .multilineTextAlignment(alignment)
}

struct ExportView: View {
    @ObservedObject var store: SessionStore
    /// The flow's owner (`store.exportFlow`) holds the workers, so they
    /// outlive this sheet.
    @StateObject private var flow: ExportFlowOwner
    @State var mode: ExportMode
    /// Copy only: Move never routes.
    @State var isRoutingCopies: Bool
    @State var routingRoutes = [MultiDestinationExportRoute(predicate: .decision(.yes))]
    @State var routingIncludesXMP = false
    @State var routingEvaluation = MultiDestinationExportEvaluation
        .evaluate(routes: [], items: [])
    @State private var selectedRatings: Set<Rating>
    @State private var selectedStars: Set<PhotoItemStarRatingState>
    @State private var selectedColors: Set<PhotoItemColorLabelState>
    @State private var scope: CleanUpScope
    @State var selectionSnapshot = ExportSelectionSnapshot.empty
    @State var xmpProfile: XMPApplicationProfile = .universal
    @State private var universalDecisionKeywords = false
    @State var allowExternalLabelReplacement = false
    @State var showXMPDetails = false
    @State private var showEditingAppOptions = false
    /// Download from iCloud was off when the sheet opened, so Copy can't get every file. The switch stays once it is on.
    @State private var offersPhotosDownloads: Bool
    @State var conflictResolver: XMPConflictResolverPresentation?
    @State var conflictResolutionNotice: String?
    @State private var shareAnchor = ShareAnchor()
    @State private var shareAlert: OriginalHandoffAlert?

    var exporter: ExportManager { flow.exporter }
    var xmpInspection: ExportXMPInspectionState { flow.xmpInspection }

    /// A sheet mounted without a store flow (tests, previews) owns its own.
    init(store: SessionStore) {
        self.init(store: store, owner: store.exportFlow ?? ExportFlowOwner(store: store))
    }

    /// An explicit selection starts with all its items; otherwise Copy
    /// starts with keepers.
    private init(store: SessionStore, owner: ExportFlowOwner, routesCopies: Bool = false) {
        self.store = store
        _flow = StateObject(wrappedValue: owner)
        _mode = State(initialValue: owner.mode)
        _isRoutingCopies = State(initialValue: routesCopies)
        let selection = ExportSelectionConfiguration.initial(hasExplicitSelection: !store.selectedIndices.isEmpty)
        _selectedRatings = State(initialValue: selection.predicate.decisions)
        _selectedStars = State(initialValue: selection.predicate.starStates)
        _selectedColors = State(initialValue: selection.predicate.colorStates)
        _scope = State(initialValue: selection.scope)
        _offersPhotosDownloads = State(initialValue: store.reviewsApplePhotos && !store.photosDownloadsFromICloud)
    }

    #if LOUPPE_TEST_SEAMS
    init(
        store: SessionStore, exporter: ExportManager, mode: ExportMode = .copy, routesCopies: Bool = false,
        xmpInspector: @escaping ExportXMPInspectionState.Inspector = { selected, context in
            try XMPExportPlanner.inspectSources(selected: selected, familyContextItems: context)
        }
    ) {
        self.init(store: store, owner: ExportFlowOwner(store: store, mode: mode, exporter: exporter,
                                                       xmpInspection: ExportXMPInspectionState(inspector: xmpInspector)),
                  routesCopies: routesCopies)
    }
    #endif

    var body: some View {
        VStack(spacing: 16) {
            if mode == .metadataXMP {
                xmpContent
            } else {
                switch exporter.state {
                // Checks show inline in the setup, which also shows while the sheet
                // closes for the panel.
                case .summary, .validatingDestination, .preparingXMP, .preparingMultiDestination, .working:
                    summaryView
                case .awaitingXMPConfirmation(let confirmation):
                    xmpExportPreflightView(confirmation)
                case .awaitingMultiDestinationConfirmation(let plan):
                    multiDestinationConfirmationView(plan)
                case .finished(let outcome):
                    finishedView(outcome: outcome.resolvingRecovery(flow.recoveryDisposition))
                case .failed(let message):
                    failedView(message: message)
                }
            }
        }
        .operationSheetFrame(width: 640, height: fitsContent ? nil : 620)
        .background(Color.appBackground)
        .tint(Color.louppeAccent)
        .controlSize(.regular)
        .interactiveDismissDisabled(isWorking)
        .onAppear {
            refreshSelectionSnapshot()
            refreshRoutingEvaluation()
        }
        .onChange(of: mode) {
            showXMPDetails = false
            showEditingAppOptions = false
            if mode != .copy { isRoutingCopies = false }
            store.resetXMPPublication()
            refreshSelectionSnapshot()
        }
        .onChange(of: isRoutingCopies) { refreshRoutingEvaluation() }
        .onChange(of: routingRoutes) { refreshRoutingEvaluation() }
        .onChange(of: selectedRatings) { refreshSelectionSnapshot() }
        .onChange(of: selectedStars) { refreshSelectionSnapshot() }
        .onChange(of: selectedColors) { refreshSelectionSnapshot() }
        .onChange(of: scope) {
            refreshSelectionSnapshot()
            refreshRoutingEvaluation()
        }
        .onChange(of: store.items.count) {
            refreshSelectionSnapshot()
            refreshRoutingEvaluation()
        }
        .onChange(of: store.selectedIndices) {
            refreshSelectionSnapshot()
            refreshRoutingEvaluation()
        }
        // Background recovery can restore decisions or change the filtered
        // membership while the summary is open. Follow it until Export,
        // routing or XMP preparation freezes its inputs.
        .onChange(of: store.reviewStateRevision) {
            guard acceptsLiveScopeChanges else { return }
            refreshSelectionSnapshot()
            refreshRoutingEvaluation()
        }
        .alert(shareAlert?.title ?? "", isPresented: .presence({ shareAlert != nil }, onDismiss: { shareAlert = nil }),
               presenting: shareAlert) { _ in
            Button(L10n.text("OK")) { shareAlert = nil }
        } message: { Text($0.message) }
        .sheet(item: $conflictResolver) { presentation in
            XMPConflictResolverView(
                conflicts: presentation.conflicts,
                onCancel: { conflictResolver = nil },
                onApply: { requests in
                    applyConflictResolutions(
                        requests,
                        origin: presentation.origin
                    )
                }
            )
        }
    }

    /// Only the editable summary follows live session changes; validation,
    /// confirmations and running work keep the inputs they captured.
    private var acceptsLiveScopeChanges: Bool {
        guard exporter.state == .summary else { return false }
        switch store.xmpPublicationState {
        case .idle, .finished, .failed: return true
        case .preflighting, .awaitingConfirmation, .publishing, .cancelling: return false
        }
    }

    private var fitsContent: Bool {
        guard mode != .metadataXMP else {
            switch store.xmpPublicationState {
            case .finished, .failed: return true
            default: return false
            }
        }
        switch exporter.state {
        case .finished, .failed: return true
        default: return false
        }
    }

    private var isWorking: Bool {
        if store.isXMPPublicationRunning { return true }
        switch exporter.state {
        case .validatingDestination, .preparingXMP, .preparingMultiDestination, .working: return true
        default: return false
        }
    }

    /// A check before any file changes, shown inline in the setup.
    private struct InlineCheck {
        let status: String
        var count: String?
        let stopTitle: String
        var isStopEnabled = true
        let stop: () -> Void
    }

    private var inlineCheck: InlineCheck? {
        if mode == .metadataXMP {
            switch store.xmpPublicationState {
            case .preflighting(let done, let total):
                return InlineCheck(
                    status: L10n.text("Checking sidecars…"),
                    count: total > 0 ? L10n.plural("%@ of %lld sidecar families", total, arguments: [L10n.number(done)]) : nil,
                    stopTitle: L10n.text("Stop Checking")) { store.cancelXMPPublication() }
            case .cancelling where !store.isProgressFlowLocking:
                return InlineCheck(status: L10n.text("Stopping at a safe boundary…"),
                                   stopTitle: L10n.text("Stop Checking"), isStopEnabled: false) {}
            default:
                return nil
            }
        }
        switch exporter.state {
        case .validatingDestination:
            return InlineCheck(status: L10n.text("Checking folder…"), stopTitle: L10n.text("Cancel"),
                               stop: exporter.cancelDestinationValidation)
        case .preparingXMP:
            return InlineCheck(status: L10n.text("Checking XMP sidecars…"), stopTitle: L10n.text("Stop Checking"),
                               stop: exporter.cancelXMPPreparation)
        case .preparingMultiDestination:
            return InlineCheck(status: L10n.text("Checking routing copy plan…"), stopTitle: L10n.text("Cancel"),
                               stop: exporter.cancelMultiDestinationPreparation)
        default:
            return nil
        }
    }

    /// A check runs, or the sheet is closing for the panel: the setup can't
    /// change.
    var isSetupFrozen: Bool {
        if inlineCheck != nil || store.isProgressFlowLocking { return true }
        if case .working = exporter.state { return true }
        return false
    }

    /// The setup's action row: Cancel and the primary action, or during a
    /// check its status with Cancel or Stop in Cancel's place.
    @ViewBuilder
    func setupActions(primaryTitle: String, primaryDisabled: Bool,
                              primary: @escaping () -> Void) -> some View {
        if let check = inlineCheck {
            SheetActions {
                ProgressView().controlSize(.small)
                Text(check.status).font(.caption).foregroundStyle(.secondary)
                if let count = check.count {
                    Text(count).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } trailing: {
                SheetCancelButton(check.stopTitle, action: check.stop).disabled(!check.isStopEnabled)
                SheetPrimaryButton(primaryTitle, runsOnReturn: true) {}.disabled(true)
            }
            // A new check is a new Cancel, never the previous one's action.
            .id(check.status)
        } else {
            SheetActions {
                if canShare {
                    ShareChoice(hasPairs: selectionSnapshot.physicalFileCount > selectionSnapshot.itemCount,
                                share: shareIncludedItems)
                        .menuStyle(.button)
                        .fixedSize()
                        .background(ShareAnchorView(anchor: shareAnchor))
                        .disabled(selectionSnapshot.itemCount == 0 || isSetupFrozen || store.camera != nil)
                        .help(store.camera != nil ? CameraSession.unavailable
                              : L10n.text("Send these originals with AirDrop, Messages or another app instead of copying them to a folder."))
                }
            } trailing: {
                SheetCancelButton { store.isExportPresented = false }
                SheetPrimaryButton(primaryTitle, runsOnReturn: true, action: primary)
                    .disabled(primaryDisabled || isSetupFrozen)
            }
        }
    }

    /// Share sends originals as they are, so it stands beside a plain Copy
    /// only. Apple Photos items have no original file to hand over. Photos on a
    /// camera gray it out, like every action a camera can't do.
    private var canShare: Bool {
        mode == .copy && !isRoutingCopies && store.photosBatch == nil
    }

    /// Sends the items Copy would include, without XMP sidecars. The sheet
    /// closes once all are sent and stays open when nothing was, or to name
    /// missing originals. An app can finish after this sheet has closed.
    private func shareIncludedItems(includesPairedRAWs: Bool) {
        OriginalFilesSharer.share(
            store.originalFileTargets(forItems: selectionSnapshot.itemIndices), includesPairedRAWs: includesPairedRAWs,
            from: .view(shareAnchor), store: store,
            canPresent: { $0.isExportPresented },
            report: { shareAlert = $0 },
            didShare: { [shareAnchor] in
                if shareAnchor.isInWindow { store.isExportPresented = false }
            }
        )
    }

    @ViewBuilder
    var summaryView: some View {
        if isRoutingCopies && mode == .copy {
            routingSummaryView
        } else {
            SheetForm(title: L10n.text("Export"), layout: .grouped) {
                Group {
                // Apple Photos can only be copied, to one folder: nothing to choose.
                if !store.reviewsApplePhotos {
                    Section {
                        exportModePicker
                        if store.camera != nil {
                            Text(L10n.text("Photos on a camera can only be copied."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if mode == .copy {
                            Toggle(L10n.text("Route copies to multiple folders"), isOn: $isRoutingCopies)
                                .toggleStyle(LouppeToggleStyle(.switchControl))
                                .accessibilityHint(L10n.text("Create Copy routes, each with its own chosen folder"))
                        }

                        if mode == .move {
                            warningText(L10n.text("Move works on the same drive only; use Copy for another drive or card. Moved items leave this session and cannot be undone in Louppe."))
                        }
                    }
                }

                Section(L10n.text("Media to include")) {
                    ArchiveActionScopeNote(store: store)
                    ExportPresetPicker(
                        configuration: Binding(get: { currentConfiguration }, set: applyConfiguration),
                        hasSelection: !store.selectedIndices.isEmpty
                    )

                    exportScopeRow

                    Text(L10n.text("Decisions, stars, and colors are independent. Items must match every chosen criterion."))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ExportDecisionsRow(selection: $selectedRatings, count: scopeRatingCount)

                    LabeledContent(L10n.text("Stars")) {
                        Menu(starSelectionSummary) {
                            Toggle(
                                L10n.text("Unrated"),
                                isOn: membershipBinding(
                                    .unrated,
                                    in: $selectedStars
                                )
                            )
                            ForEach(StarRating.allCases, id: \.self) { rating in
                                Toggle(
                                    L10n.plural("%lld stars", rating.count),
                                    isOn: membershipBinding(
                                        .stars(rating),
                                        in: $selectedStars
                                    )
                                )
                            }
                            Toggle(
                                L10n.text("Mixed"),
                                isOn: membershipBinding(.mixed, in: $selectedStars)
                            )
                        }
                        .accessibilityLabel(L10n.text("Star ratings"))
                        .accessibilityValue(starSelectionSummary)
                    }

                    LabeledContent(L10n.text("Color")) {
                        Menu(colorSelectionSummary) {
                            Toggle(
                                L10n.text("None"),
                                isOn: membershipBinding(
                                    .none,
                                    in: $selectedColors
                                )
                            )
                            ForEach(PhotoColorLabel.allCases, id: \.self) { label in
                                Toggle(
                                    isOn: membershipBinding(
                                        .label(label),
                                        in: $selectedColors
                                    )
                                ) {
                                    HStack(spacing: 7) {
                                        ColorLabelMark.shape
                                            .fill(label.swatchColor)
                                            .frame(width: 10, height: 10)
                                        Text(label.localizedDisplayName)
                                    }
                                }
                            }
                            Toggle(
                                L10n.text("Mixed"),
                                isOn: membershipBinding(.mixed, in: $selectedColors)
                            )
                        }
                        .accessibilityLabel(L10n.text("Color labels"))
                        .accessibilityValue(colorSelectionSummary)
                    }

                    exportPreview

                    if selectionSnapshot.mixedDecisionCount > 0 {
                        warningText(L10n.plural("%lld included RAW+JPEG pairs have different file decisions and are treated as Unmarked.", selectionSnapshot.mixedDecisionCount))
                    }

                    if scopeMixedStarCount > 0 || scopeMixedColorCount > 0 {
                        warningText(mixedMetadataNote)
                    }
                }

                if mode == .metadataXMP {
                    Section {
                        Text(L10n.text("Write decisions, stars, and colors to XMP sidecars for editing apps. Originals stay unchanged."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        editingAppOptions
                    }
                } else if store.reviewsApplePhotos {
                    Section {
                        if offersPhotosDownloads {
                            Toggle(L10n.text("Download from iCloud"), isOn: Binding(
                                get: { store.photosDownloadsFromICloud },
                                set: { store.setPhotosDownloads(allowed: $0) }))
                                .toggleStyle(LouppeToggleStyle(.switchControl))
                            PhotosDownloadsDescription()
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(L10n.text("Copies full-size files, without edits made in Photos. Their total size isn’t known in advance, so Louppe checks for free space before each one."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Toggle(
                            L10n.text("Include XMP sidecars for editing apps"),
                            isOn: includeXMPBinding
                        )
                        .toggleStyle(LouppeToggleStyle(.switchControl))

                        if xmpInspection.status == .failed {
                            HStack(alignment: .firstTextBaseline) {
                                Text(L10n.text("Louppe couldn't check for existing XMP sidecars."))
                                    .foregroundStyle(.secondary)
                                Button(L10n.text("Try Again"), action: xmpInspection.retry)
                                    .buttonStyle(.borderless)
                                    .tint(Color.primary)
                            }
                            .font(.caption)
                        } else {
                            Text(copyMoveXMPExplanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if excludedACRCompanionCount > 0 {
                            warningText(L10n.plural("%lld Lightroom .acr companions will stay in the source folder, unexported.", excludedACRCompanionCount))
                        }

                        if xmpInspection.inclusionChoice.isIncluded {
                            editingAppOptions
                        }
                    }
                }
                }
                .disabled(isSetupFrozen)
            } actions: {
                setupActions(
                    primaryTitle: mode == .metadataXMP ? L10n.text("Review Sidecars…") : L10n.text("Choose Destination…"),
                    primaryDisabled: selectionSnapshot.itemCount == 0
                        || (mode != .metadataXMP && xmpInspection.status == .checking)
                ) {
                        if mode == .metadataXMP {
                            store.prepareXMPPublication(
                                selected: selectionSnapshot.selectedItems(from: store.items),
                                profile: xmpProfile,
                                visibleDecisionKeywords: effectiveVisibleDecisionKeywords,
                                allowExternalLabelReplacement: allowExternalLabelReplacement
                            )
                        } else {
                            exporter.promptDestinationAndExport(
                                sourceFolder: store.sourceFolder,
                                selected: selectionSnapshot.selectedItems(from: store.items),
                                familyContextItems: store.items,
                                sessionGeneration:
                                    store.xmpConflictSessionGeneration,
                                mode: mode,
                                includeXMP: xmpInspection.inclusionChoice.isIncluded,
                                xmpProfile: xmpProfile,
                                visibleDecisionKeywords: effectiveVisibleDecisionKeywords,
                                allowExternalLabelReplacement: allowExternalLabelReplacement,
                                onOperationWillStart: { store.exportWillStart(mode: $0) },
                                onOperationDidFinish: {
                                    store.finishExport(
                                        mode: $0,
                                        movedIDs: $1,
                                        requiresRecovery: $2,
                                        interruptionMessage: $3
                                    )
                                }
                            )
                        }
                }
            }
        }
    }

    var exportModePicker: some View {
        Picker(L10n.text("Mode"), selection: $mode) {
            Text(L10n.text("Copy")).tag(ExportMode.copy)
            if store.photosBatch == nil {
                Text(L10n.text("Move")).tag(ExportMode.move).selectionDisabled(store.camera != nil)
                Text(L10n.text("Metadata (XMP)")).tag(ExportMode.metadataXMP).selectionDisabled(store.camera != nil)
            }
        }
    }

    private var selectionPredicate: ExportSelectionPredicate {
        ExportSelectionPredicate(
            decisions: selectedRatings,
            starStates: selectedStars,
            colorStates: selectedColors
        )
    }

    private var currentConfiguration: ExportSelectionConfiguration {
        ExportSelectionConfiguration(
            scope: scope,
            predicate: selectionPredicate
        )
    }

    private func applyConfiguration(_ configuration: ExportSelectionConfiguration) {
        scope = configuration.scope
        selectedRatings = configuration.predicate.decisions
        selectedStars = configuration.predicate.starStates
        selectedColors = configuration.predicate.colorStates
    }

    private var exportPreview: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(exportDescription)
                .font(.callout.weight(.semibold))
            Text(exclusionDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var exclusionDescription: String {
        let excludedByChoices = max(0, scopeIndices.count - selectionSnapshot.itemCount)
        let outsideScope = max(0, store.items.count - scopeIndices.count)
        var parts: [String] = []
        if excludedByChoices > 0 {
            parts.append(L10n.plural("%lld excluded by decision, stars, or color", excludedByChoices))
        }
        if outsideScope > 0 {
            parts.append(L10n.plural("%lld outside this scope", outsideScope))
        }
        return parts.isEmpty ? L10n.text("Nothing excluded.") : parts.joined(separator: " · ") + "."
    }

    private var editingAppOptions: some View {
        DisclosureGroup(L10n.text("Editing app options"), isExpanded: $showEditingAppOptions) {
            Picker(L10n.text("Application"), selection: $xmpProfile) {
                ForEach(XMPApplicationProfile.allCases, id: \.self) {
                    Text($0.displayName).tag($0)
                }
            }
            if xmpProfile == .universal {
                Toggle(
                    L10n.text("Make decisions visible as keywords"),
                    isOn: $universalDecisionKeywords
                )
                .toggleStyle(LouppeToggleStyle(.switchControl))
            }
            Toggle(
                L10n.text("Allow replacing or removing external color labels"),
                isOn: $allowExternalLabelReplacement
            )
            .toggleStyle(LouppeToggleStyle(.switchControl))
            if allowExternalLabelReplacement {
                warningText(L10n.text("Confirmed: conflicting external xmp:Label values may be replaced or removed by the chosen Louppe color."))
            }
        }
    }

    func refreshSelectionSnapshot() {
        selectionSnapshot = currentConfiguration.snapshot(
            items: store.items,
            filtered: store.visibleIndices,
            selected: store.selectedIndices,
            all: currentConfiguration.scope == .all ? store.archiveActionIndices : nil
        )
        scheduleXMPInspection()
    }

    private var includeXMPBinding: Binding<Bool> {
        Binding {
            xmpInspection.inclusionChoice.isIncluded
        } set: { value in
            xmpInspection.inclusionChoice.setManually(value)
        }
    }

    var existingXMPCount: Int {
        xmpInspection.inspection?.recognizedPacketCount ?? 0
    }

    var excludedACRCompanionCount: Int {
        xmpInspection.inspection?.excludedACRCompanionCount ?? 0
    }

    private var exportDescription: String {
        if selectedRatings.isEmpty {
            return L10n.text("Select at least one decision tile above to export.")
        }
        if selectedStars.isEmpty {
            return L10n.text("Select at least one star rating to export.")
        }
        if selectedColors.isEmpty {
            return L10n.text("Select at least one color label to export.")
        }
        if selectionSnapshot.itemCount == 0 {
            return selectedRatings == [.yes]
                && selectedStars == ExportSelectionPredicate.allStarStates
                && selectedColors == ExportSelectionPredicate.allColorStates
                ? L10n.text("Mark some items Yes (press F) before exporting.")
                : L10n.text("No items match all selected metadata.")
        }
        let count = selectionSnapshot.itemCount
        var text: String
        switch mode {
        case .copy:
            text = L10n.plural("%lld items will be copied", count)
        case .move:
            text = L10n.plural("%lld items will be moved", count)
        case .metadataXMP:
            text = L10n.plural("%lld items will be prepared for XMP publication", count)
        }
        if selectionSnapshot.physicalFileCount != selectionSnapshot.itemCount {
            text += L10n.plural(" (%lld files, including RAW+JPEG pairs)", selectionSnapshot.physicalFileCount)
        }
        text += mode == .copy || mode == .metadataXMP
            ? L10n.text(". Originals are never touched.")
            : "."
        return text
    }

    var effectiveVisibleDecisionKeywords: Bool {
        xmpProfile == .universal
            ? universalDecisionKeywords
            : xmpProfile.usesVisibleDecisionKeywordsByDefault
    }

    private var mixedMetadataNote: String {
        var parts: [String] = []
        var total = 0
        if scopeMixedStarCount > 0 {
            parts.append(L10n.plural("%lld mixed-star pairs", scopeMixedStarCount))
            total += scopeMixedStarCount
        }
        if scopeMixedColorCount > 0 {
            parts.append(L10n.plural("%lld mixed-color pairs", scopeMixedColorCount))
            total += scopeMixedColorCount
        }
        let pairs = parts.joined(separator: L10n.text(" and "))
        return L10n.plural("%@ match only when Mixed is selected in the corresponding menu.", total, arguments: [pairs])
    }

    private var scopeIndices: [Int] {
        currentConfiguration.candidateIndices(
            all: scope == .all ? store.archiveActionIndices : [],
            filtered: store.visibleIndices,
            selected: store.selectedIndices
        )
    }

    var scopedItems: [PhotoItem] {
        scopeIndices.compactMap {
            store.items.indices.contains($0) ? store.items[$0] : nil
        }
    }

    private func scopeRatingCount(_ rating: Rating) -> Int {
        scopedItems.count { $0.ratingState.effectiveRating == rating }
    }

    private var scopeMixedStarCount: Int {
        scopedItems.count { $0.starRatingState == .mixed }
    }

    private var scopeMixedColorCount: Int {
        scopedItems.count { $0.colorLabelState == .mixed }
    }

    var exportScopeRow: some View {
        Picker(L10n.text("Scope"), selection: $scope) {
            exportScopeLabel(store.archiveAllScopeLabel, scope: .all)
                .tag(CleanUpScope.all)
            exportScopeLabel(L10n.text("Filtered"), scope: .filtered)
                .tag(CleanUpScope.filtered)
            exportScopeLabel(L10n.text("Selected"), scope: .selected)
                .tag(CleanUpScope.selected)
                .selectionDisabled(store.selectedIndices.isEmpty)
        }
        .accessibilityLabel(L10n.text("Media to consider"))
    }

    private func exportScopeLabel(_ title: String, scope: CleanUpScope) -> Text {
        let count = scope.candidateIndices(
            all: scope == .all ? store.archiveActionIndices : [],
            filtered: store.visibleIndices,
            selected: store.selectedIndices
        ).count
        return Text("\(title) (\(L10n.number(count)))")
    }

    private var starSelectionSummary: String {
        selectionSummary(
            selectedStars,
            all: ExportSelectionPredicate.allStarStates,
            label: \.displayName
        )
    }

    private var colorSelectionSummary: String {
        selectionSummary(
            selectedColors,
            all: ExportSelectionPredicate.allColorStates,
            label: \.displayName
        )
    }

    private func selectionSummary<Value: Hashable>(
        _ selected: Set<Value>,
        all: Set<Value>,
        label: (Value) -> String
    ) -> String {
        if selected == all { return L10n.text("All selected") }
        if selected.isEmpty { return L10n.text("None selected") }
        if selected.count == 1, let only = selected.first {
            return label(only)
        }
        return L10n.plural("%lld selected", selected.count)
    }

    private func membershipBinding<Value: Hashable>(
        _ value: Value,
        in selection: Binding<Set<Value>>
    ) -> Binding<Bool> {
        Binding {
            selection.wrappedValue.contains(value)
        } set: { isSelected in
            if isSelected {
                selection.wrappedValue.insert(value)
            } else {
                selection.wrappedValue.remove(value)
            }
        }
    }

    func fileList(_ names: [String]) -> String {
        if names.count <= 4 { return names.joined(separator: ", ") }
        return names.prefix(4).joined(separator: ", ")
            + L10n.plural(", and %lld more", names.count - 4)
    }

    private func finishedView(outcome: ExportManager.Outcome) -> some View {
        SheetForm(title: outcome.resultTitle, layout: .fitted) {
            Text(outcome.resultMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(outcome.sheetSummary)
            // A clean result closes the sheet and speaks from the status
            // panel; focusing it here would make VoiceOver read it twice.
            .voiceOverFocusOnAppear(ExportCompletionNotice(outcome: outcome) == nil)
            if let xmp = outcome.xmpSummary {
                VStack(spacing: 6) {
                    SheetCountRow((outcome.mode == .copy ? L10n.text("Media copied") : L10n.text("Media moved")), xmp.mediaFiles)
                    SheetCountRow(L10n.text("Sidecars created"), xmp.created)
                    SheetCountRow(L10n.text("Sidecars updated"), xmp.updated)
                    SheetCountRow(L10n.text("Sidecars already current"), xmp.alreadyCurrent)
                    SheetCountRow(
                        L10n.text("Application packets copied unchanged"),
                        xmp.copiedUnchanged
                    )
                    if xmp.unsupported > 0 {
                        SheetCountRow(L10n.text("Unsupported media"), xmp.unsupported)
                    }
                    if xmp.skipped > 0 {
                        SheetCountRow(L10n.text("Skipped"), xmp.skipped)
                    }
                    if xmp.conflicts > 0 {
                        SheetCountRow(L10n.text("Conflicts"), xmp.conflicts)
                    }
                    if xmp.failed > 0 {
                        SheetCountRow(L10n.text("XMP failures"), xmp.failed)
                    }
                }
            }
        } actions: {
            SheetActions {
                Button(outcome.revealTitle) {
                    exporter.revealInFinder(outcome.destination)
                }
            } trailing: {
                SheetPrimaryButton(L10n.text("Done"), runsOnReturn: true) { store.isExportPresented = false }
            }
        }
    }

    private func failedView(message: String) -> some View {
        SheetForm(title: L10n.text("Export"), layout: .fitted) {
            failureContent(message: message)
        } actions: {
            SheetActions {
                SheetPrimaryButton(L10n.text("OK"), runsOnReturn: true) {
                    exporter.reset(keepingRoutingDestinations: true)
                }
            }
        }
    }

    /// A failed Export or Metadata (XMP) step. The triangle, unlike an ✕,
    /// can't be mistaken for a button; VoiceOver lands on the message.
    @ViewBuilder
    func failureContent(message: String) -> some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.title2)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        Text(message)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .voiceOverFocusOnAppear()
    }
}
