import SwiftUI

private enum XMPConflictResolutionOrigin {
    case standalone
    case copyOrMove
}

private struct XMPConflictResolverPresentation: Identifiable {
    let id = UUID()
    let conflicts: [XMPSameStemConflictDescriptor]
    let origin: XMPConflictResolutionOrigin
}

struct ExportView: View {
    @ObservedObject var store: SessionStore
    /// The flow's owner (`store.exportFlow`) holds the workers, so they
    /// outlive this sheet.
    @StateObject private var flow: ExportFlowOwner
    @State private var mode: ExportMode
    /// Routing is intentionally a Copy-only subflow. Keeping it out of the
    /// toolbar and separate from Move makes the non-destructive default clear.
    @State private var isRoutingCopies: Bool
    @State private var routingRoutes = [MultiDestinationExportRoute(predicate: .decision(.yes))]
    @State private var routingIncludesXMP = false
    @State private var routingEvaluation = MultiDestinationExportEvaluation
        .evaluate(routes: [], items: [])
    @State private var selectedRatings: Set<Rating>
    @State private var selectedStars: Set<PhotoItemStarRatingState>
    @State private var selectedColors: Set<PhotoItemColorLabelState>
    @State private var scope: CleanUpScope
    @State private var selectionSnapshot = ExportSelectionSnapshot.empty
    @State private var xmpProfile: XMPApplicationProfile = .universal
    @State private var universalDecisionKeywords = false
    @State private var allowExternalLabelReplacement = false
    @State private var showXMPDetails = false
    @State private var showEditingAppOptions = false
    @State private var conflictResolver: XMPConflictResolverPresentation?
    @State private var conflictResolutionNotice: String?
    @State private var shareAnchor = ShareAnchor()
    @State private var shareAlert: OriginalHandoffAlert?

    private var exporter: ExportManager { flow.exporter }
    private var xmpInspection: ExportXMPInspectionState { flow.xmpInspection }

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
        let selection = ExportSelectionConfiguration.initial(hasExplicitSelection: !store.selectedIndices.isEmpty,
                                                             keepersOnly: store.exportKeepersRequested)
        _selectedRatings = State(initialValue: selection.predicate.decisions)
        _selectedStars = State(initialValue: selection.predicate.starStates)
        _selectedColors = State(initialValue: selection.predicate.colorStates)
        _scope = State(initialValue: selection.scope)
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
                // Checks before any file changes show inline in the setup;
                // a running Copy or Move is on the panel, so the setup only
                // shows here while the sheet closes.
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
        .alert(shareAlert?.title ?? "", isPresented: Binding(get: { shareAlert != nil },
                                                             set: { if !$0 { shareAlert = nil } }),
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

    /// Result steps shrink the sheet to their content.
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
        if case .validatingDestination = exporter.state { return true }
        if case .preparingXMP = exporter.state { return true }
        if case .preparingMultiDestination = exporter.state { return true }
        if case .working = exporter.state { return true }
        return false
    }

    /// A check before any file changes, shown inline in the setup: a
    /// spinner, what it checks and a count, and its Cancel or Stop.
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
    private var isSetupFrozen: Bool {
        if inlineCheck != nil || store.isProgressFlowLocking { return true }
        if case .working = exporter.state { return true }
        return false
    }

    /// The setup's action row: Cancel and the primary action, or during a
    /// check its status with Cancel or Stop in Cancel's place.
    @ViewBuilder
    private func setupActions(primaryTitle: String, primaryDisabled: Bool,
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
                    Button(L10n.text("Share…"), action: shareIncludedItems)
                        .background(ShareAnchorView(anchor: shareAnchor))
                        .disabled(selectionSnapshot.itemCount == 0 || isSetupFrozen)
                        .help(L10n.text("Send these originals with AirDrop, Messages or another app instead of copying them to a folder. RAW+JPEG pairs send only the JPEG."))
                }
            } trailing: {
                SheetCancelButton { store.isExportPresented = false }
                SheetPrimaryButton(primaryTitle, runsOnReturn: true, action: primary)
                    .disabled(primaryDisabled || isSetupFrozen)
            }
        }
    }

    /// Share sends originals as they are, so it stands beside a plain Copy
    /// only. Apple Photos items have no original file to hand over.
    private var canShare: Bool {
        mode == .copy && !isRoutingCopies && store.photosBatch == nil && store.camera == nil
    }

    /// Sends the items Copy would include, without XMP sidecars or the RAW of
    /// a RAW+JPEG pair. The
    /// sheet closes once all are sent and stays open when nothing was, or to
    /// name missing originals. An app can finish after this sheet has closed.
    private func shareIncludedItems() {
        OriginalFilesSharer.share(
            store.originalFileTargets(forItems: selectionSnapshot.itemIndices),
            from: .view(shareAnchor), store: store,
            canPresent: { $0.isExportPresented },
            report: { shareAlert = $0 },
            didShare: { [shareAnchor] in
                if shareAnchor.isInWindow { store.isExportPresented = false }
            }
        )
    }

    @ViewBuilder
    private var summaryView: some View {
        if isRoutingCopies && mode == .copy {
            routingSummaryView
        } else {
            SheetForm(title: L10n.text("Export"), layout: .grouped) {
                Group {
                Section {
                    exportModePicker
                    if store.camera != nil {
                        Text(L10n.text("Photos on a camera can only be copied."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if mode == .copy && store.photosBatch?.mediaSession == nil {
                        Toggle(L10n.text("Route copies to multiple folders"), isOn: $isRoutingCopies)
                            .toggleStyle(LouppeToggleStyle(.switchControl))
                            .accessibilityHint(L10n.text("Create Copy routes, each with its own chosen folder"))
                    }

                    if mode == .move {
                        Text(L10n.text("Move works on the same drive only; use Copy for another drive or card. Moved items leave this session and cannot be undone in Louppe."))
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.leading)
                    }
                }

                Section(L10n.text("Media to include")) {
                    ArchiveActionScopeNote(store: store)
                    ExportPresetPicker(
                        configuration: Binding(get: { currentConfiguration }, set: applyConfiguration),
                        hasSelection: !store.selectedIndices.isEmpty,
                        keepersFromWholeFolder: store.exportKeepersRequested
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
                        Text(L10n.plural("%lld included RAW+JPEG pairs have different file decisions and are treated as Unmarked.", selectionSnapshot.mixedDecisionCount))
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.leading)
                    }

                    if scopeMixedStarCount > 0 || scopeMixedColorCount > 0 {
                        Text(mixedMetadataNote)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.leading)
                    }
                }

                if mode == .metadataXMP {
                    Section {
                        Text(L10n.text("Write decisions, stars, and colors to XMP sidecars for editing apps. Originals stay unchanged."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        editingAppOptions
                    }
                } else if store.photosBatch?.mediaSession != nil {
                    Section {
                        SettingsLink { Text(L10n.text("Open Settings…")) }
                        Text(L10n.text("Copy downloads exact primary originals one at a time. Review previews are never exported. Total bytes are unknown until originals load; destination space is checked for each file."))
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
                            Text(L10n.plural("%lld Lightroom .acr companions will stay in the source folder, unexported.", excludedACRCompanionCount))
                                .font(.caption)
                                .foregroundStyle(.orange)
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

    private var exportModePicker: some View {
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
                Text(L10n.text("Confirmed: conflicting external xmp:Label values may be replaced or removed by the chosen Louppe color."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Multi-destination Copy

    private var routingSummaryView: some View {
        SheetForm(title: L10n.text("Route Copies"), layout: .grouped) {
            Group {
            Section {
                exportModePicker

                Toggle(L10n.text("Route copies to multiple folders"), isOn: $isRoutingCopies)
                    .toggleStyle(LouppeToggleStyle(.switchControl))
                    .accessibilityHint(L10n.text("Turn off to return to normal one-folder Copy"))

                exportScopeRow

                Text(L10n.text("Choose media for each destination. Unmatched items stay in the source folder."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }

            ForEach($routingRoutes) { $route in
                routingRouteEditor($route)
            }

            Section {
                HStack {
                    Button(L10n.text("Add Route")) {
                        routingRoutes.append(MultiDestinationExportRoute(
                            predicate: .decision(.no)
                        ))
                    }
                    .disabled(routingRoutes.count >= 12)
                    Spacer()
                    Text(routingMatchSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let message = routingValidationMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.leading)
                        .accessibilityLabel(L10n.text("Routing issue: \(message)"))
                }

                if !routingEvaluation.unmatchedItemIndices.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("Unmatched — will stay in the source folder"))
                            .font(.caption.weight(.semibold))
                        Text(routingItemList(routingEvaluation.unmatchedItemIndices))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                Toggle(L10n.text("Include XMP sidecars (off by default)"), isOn: $routingIncludesXMP)
                    .toggleStyle(LouppeToggleStyle(.switchControl))
                Text(L10n.text("Sidecars follow media. Files sharing XMP must go to one folder."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            }
            .disabled(isSetupFrozen)
        } actions: {
            setupActions(primaryTitle: L10n.text("Review Copy Plan…"), primaryDisabled: !routingCanReview) {
                    exporter.prepareMultiDestinationExport(
                        routes: routingRoutes,
                        items: scopedItems,
                        sourceFolder: store.sourceFolder,
                        includeXMP: routingIncludesXMP,
                        familyContextItems: store.items,
                        sessionGeneration: store.xmpConflictSessionGeneration,
                        xmpProfile: xmpProfile,
                        visibleDecisionKeywords: effectiveVisibleDecisionKeywords,
                        allowExternalLabelReplacement:
                            allowExternalLabelReplacement,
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

    private func routingRouteEditor(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> some View {
        let routeID = route.wrappedValue.id
        return Section {
            Picker(L10n.text("Match"), selection: routingDimensionBinding(route)) {
                ForEach(MultiDestinationRoutePredicate.Dimension.allCases, id: \.self) {
                    Text($0.title).tag($0)
                }
            }

            routingValuePicker(route)

            LabeledContent(L10n.text("Destination")) {
                Button(route.wrappedValue.destination?.lastPathComponent ?? L10n.text("Choose Folder…")) {
                    chooseRoutingDestination(routeID)
                }
                .accessibilityLabel(
                    route.wrappedValue.destination == nil
                        ? L10n.text("Choose destination for \(route.wrappedValue.predicate.displayName)")
                        : L10n.text("Change destination for \(route.wrappedValue.predicate.displayName)")
                )
            }
            if let destination = route.wrappedValue.destination {
                Text(destination.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button(L10n.text("Remove")) {
                    exporter.removeRoutingDestinationAccess(for: routeID)
                    routingRoutes.removeAll { $0.id == routeID }
                }
                .disabled(routingRoutes.count == 1)
            }
        } header: {
            Text(route.wrappedValue.predicate.displayName)
        }
    }

    @ViewBuilder
    private func routingValuePicker(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> some View {
        switch route.wrappedValue.predicate.dimension {
        case .decision:
            Picker(L10n.text("Decision"), selection: routingDecisionBinding(route)) {
                ForEach([Rating.yes, .no, .undecided], id: \.self) {
                    Text($0.displayName).tag($0)
                }
            }
        case .stars:
            Picker(L10n.text("Stars"), selection: routingStarsBinding(route)) {
                ForEach(routingStarStates, id: \.self) {
                    Text($0.displayName).tag($0)
                }
            }
        case .color:
            Picker(L10n.text("Color"), selection: routingColorBinding(route)) {
                ForEach(routingColorStates, id: \.self) {
                    Text($0.displayName).tag($0)
                }
            }
        case .fileType:
            Picker(L10n.text("File type"), selection: routingFileTypeBinding(route)) {
                ForEach(store.availableTypes, id: \.self) { type in
                    Text(type).tag(type)
                }
            }
            .disabled(store.availableTypes.isEmpty)
        case .mediaKind:
            Picker(L10n.text("Media type"), selection: routingMediaKindBinding(route)) {
                Text(MediaKind.photo.label).tag(MediaKind.photo)
                Text(MediaKind.video.label).tag(MediaKind.video)
                Text(MediaKind.audio.label).tag(MediaKind.audio)
                Text(MediaKind.text.label).tag(MediaKind.text)
            }
        }
    }

    private var routingStarStates: [PhotoItemStarRatingState] {
        [.unrated] + StarRating.allCases.map(PhotoItemStarRatingState.stars) + [.mixed]
    }

    private var routingColorStates: [PhotoItemColorLabelState] {
        [.none] + PhotoColorLabel.allCases.map(PhotoItemColorLabelState.label) + [.mixed]
    }

    private func routingDimensionBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<MultiDestinationRoutePredicate.Dimension> {
        Binding {
            route.wrappedValue.predicate.dimension
        } set: { dimension in
            switch dimension {
            case .decision: route.wrappedValue.predicate = .decision(.yes)
            case .stars: route.wrappedValue.predicate = .stars(.unrated)
            case .color: route.wrappedValue.predicate = .color(.none)
            case .fileType:
                route.wrappedValue.predicate = .fileType(
                    store.availableTypes.first ?? L10n.text("Unknown")
                )
            case .mediaKind: route.wrappedValue.predicate = .mediaKind(.photo)
            }
        }
    }

    private func routingDecisionBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<Rating> {
        Binding {
            if case .decision(let value) = route.wrappedValue.predicate {
                return value
            }
            return .yes
        } set: { route.wrappedValue.predicate = .decision($0) }
    }

    private func routingStarsBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<PhotoItemStarRatingState> {
        Binding {
            if case .stars(let value) = route.wrappedValue.predicate {
                return value
            }
            return .unrated
        } set: { route.wrappedValue.predicate = .stars($0) }
    }

    private func routingColorBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<PhotoItemColorLabelState> {
        Binding {
            if case .color(let value) = route.wrappedValue.predicate {
                return value
            }
            return .none
        } set: { route.wrappedValue.predicate = .color($0) }
    }

    private func routingFileTypeBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<String> {
        Binding {
            if case .fileType(let value) = route.wrappedValue.predicate {
                return value
            }
            return store.availableTypes.first ?? L10n.text("Unknown")
        } set: { route.wrappedValue.predicate = .fileType($0) }
    }

    private func routingMediaKindBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<MediaKind> {
        Binding {
            if case .mediaKind(let value) = route.wrappedValue.predicate {
                return value
            }
            return .photo
        } set: { route.wrappedValue.predicate = .mediaKind($0) }
    }

    private var routingCanReview: Bool {
        !routingRoutes.isEmpty
            && routingRoutes.allSatisfy { $0.destination != nil }
            && routingEvaluation.overlappingItemIndices.isEmpty
            && routingEvaluation.emptyRouteIDs.isEmpty
    }

    private var routingMatchSummary: String {
        let routed = scopedItems.count
            - routingEvaluation.unmatchedItemIndices.count
            - routingEvaluation.overlappingItemIndices.count
        return L10n.plural("%lld routed · %lld unmatched", counts: [max(routed, 0), routingEvaluation.unmatchedItemIndices.count])
    }

    private var routingValidationMessage: String? {
        if routingRoutes.isEmpty { return L10n.text("Add at least one route.") }
        if routingRoutes.contains(where: { $0.destination == nil }) {
            return L10n.text("Choose a destination folder for every route.")
        }
        if !routingEvaluation.overlappingItemIndices.isEmpty {
            return L10n.plural("%lld items match more than one route: %@.", routingEvaluation.overlappingItemIndices.count, arguments: [routingItemList(routingEvaluation.overlappingItemIndices)])
        }
        if !routingEvaluation.emptyRouteIDs.isEmpty {
            return L10n.text("Each route must match at least one item.")
        }
        return nil
    }

    private func routingItemList(_ indices: [Int], limit: Int = 8) -> String {
        let names = indices.prefix(limit).compactMap { index in
            scopedItems.indices.contains(index) ? scopedItems[index].displayName : nil
        }
        let remainder = max(0, indices.count - names.count)
        return names.joined(separator: ", ")
            + (remainder > 0 ? L10n.plural(" and %lld more", remainder) : "")
    }

    private func refreshRoutingEvaluation() {
        routingEvaluation = MultiDestinationExportEvaluation.evaluate(
            routes: routingRoutes,
            items: scopedItems
        )
    }

    private func chooseRoutingDestination(_ routeID: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L10n.text("Choose this route’s destination.")
        panel.prompt = L10n.text("Use Folder")
        guard panel.runModal() == .OK, let destination = panel.url,
              let index = routingRoutes.firstIndex(where: { $0.id == routeID }) else {
            return
        }
        exporter.retainRoutingDestinationAccess(destination, for: routeID)
        routingRoutes[index].destination = destination
    }

    private func multiDestinationConfirmationView(
        _ plan: MultiDestinationExportPlan
    ) -> some View {
        SheetForm(title: L10n.text("Review Copy Plan")) {
            Text(L10n.plural("%lld files will be copied. Originals stay in place.", plan.totalFiles))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)

            MultiDestinationPlanPreviewList(plan: plan)

            Text(L10n.text("Completed copies stay at their destinations after interruption. Originals stay unchanged."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)

        } actions: {
            SheetActions {
                Button(L10n.text("Back")) { exporter.backFromMultiDestinationConfirmation() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                SheetPrimaryButton(L10n.text("Start Copy"), runsOnReturn: true) { exporter.confirmMultiDestinationExport() }
            }
        }
    }

    private func refreshSelectionSnapshot() {
        selectionSnapshot = currentConfiguration.snapshot(
            items: store.items,
            filtered: store.visibleIndices,
            selected: store.selectedIndices,
            all: currentConfiguration.scope == .all ? store.archiveActionIndices : nil
        )
        scheduleXMPInspection()
    }

    private func applyConflictResolutions(
        _ requests: [XMPConflictResolutionRequest],
        origin: XMPConflictResolutionOrigin
    ) {
        let outcome = store.applyXMPConflictResolutions(requests)
        conflictResolver = nil
        conflictResolutionNotice = resolutionNotice(outcome)

        // Resolution may change the active Export predicate. Rebuild it from
        // the authoritative session before either planner captures new input.
        refreshSelectionSnapshot()
        let selected = selectionSnapshot.selectedItems(from: store.items)
        switch origin {
        case .standalone:
            store.resetXMPPublication()
            guard !selected.isEmpty else { return }
            store.prepareXMPPublication(
                selected: selected,
                profile: xmpProfile,
                visibleDecisionKeywords: effectiveVisibleDecisionKeywords,
                allowExternalLabelReplacement:
                    allowExternalLabelReplacement
            )
        case .copyOrMove:
            exporter.reprepareXMPExportAfterResolution(
                selected: selected,
                familyContextItems: store.items,
                sessionGeneration: store.xmpConflictSessionGeneration
            )
        }
    }

    private func resolutionNotice(
        _ outcome: XMPConflictResolutionOutcome
    ) -> String? {
        var parts: [String] = []
        if outcome.appliedCount > 0 {
            parts.append(
                L10n.plural("Unified %lld RAW+JPEG conflicts in Louppe. Review the new plan before continuing.", outcome.appliedCount)
            )
        }
        let stale = outcome.staleConflictIDs.count
        if stale > 0 {
            parts.append(
                L10n.plural("%lld conflicts changed while the resolver was open and were not overwritten. The refreshed plan shows the current values.", stale)
            )
        }
        let ineligible = outcome.ineligibleConflictIDs.count
        if ineligible > 0 {
            parts.append(
                L10n.plural("%lld conflict choices were rejected because the files no longer formed one safe RAW+JPEG pair.", ineligible)
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var includeXMPBinding: Binding<Bool> {
        Binding {
            xmpInspection.inclusionChoice.isIncluded
        } set: { value in
            xmpInspection.inclusionChoice.setManually(value)
        }
    }

    private var existingXMPCount: Int {
        xmpInspection.inspection?.recognizedPacketCount ?? 0
    }

    private var excludedACRCompanionCount: Int {
        xmpInspection.inspection?.excludedACRCompanionCount ?? 0
    }

    private func scheduleXMPInspection() {
        cancelXMPInspection()
        guard mode != .metadataXMP, store.photosBatch?.mediaSession == nil else { return }
        xmpInspection.inspect(
            selected: selectionSnapshot.selectedItems(from: store.items),
            familyContextItems: store.items
        )
    }

    private func cancelXMPInspection() {
        xmpInspection.cancel()
    }

    private var copyMoveXMPExplanation: String {
        if xmpInspection.status == .checking {
            return L10n.text("Checking the selected photos for existing XMP sidecars…")
        }
        if xmpInspection.inclusionChoice.isIncluded || xmpInspection.status == .idle {
            return L10n.text("XMP shares decisions, stars, and colors with editing apps. Include existing sidecars and create missing ones.")
        }
        if existingXMPCount > 0 {
            return mode == .move
                ? L10n.text("Existing XMP sidecars will remain in the source folder.")
                : L10n.text("Existing sidecars will stay at the source and will not be copied.")
        }
        return L10n.text("No XMP sidecars found. Enable to create editing-app ratings beside exported media.")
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

    private var effectiveVisibleDecisionKeywords: Bool {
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

    private var scopedItems: [PhotoItem] {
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

    private var exportScopeRow: some View {
        Picker(L10n.text("Scope"), selection: $scope) {
            exportScopeLabel(store.archiveAllScopeLabel, scope: .all)
                .tag(CleanUpScope.all)
            exportScopeLabel(L10n.text("Filtered"), scope: .filtered)
                .tag(CleanUpScope.filtered)
            exportScopeLabel(L10n.text("Selected"), scope: .selected)
                .tag(CleanUpScope.selected)
                .disabled(store.selectedIndices.isEmpty)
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
            label: starStateLabel
        )
    }

    private var colorSelectionSummary: String {
        selectionSummary(
            selectedColors,
            all: ExportSelectionPredicate.allColorStates,
            label: colorStateLabel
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

    private func starStateLabel(_ state: PhotoItemStarRatingState) -> String {
        switch state {
        case .unrated: return L10n.text("Unrated")
        case .stars(let rating):
            return L10n.plural("%lld stars", rating.count)
        case .mixed: return L10n.text("Mixed")
        }
    }

    private func colorStateLabel(_ state: PhotoItemColorLabelState) -> String {
        switch state {
        case .none: return L10n.text("None")
        case .label(let label): return label.localizedDisplayName
        case .mixed: return L10n.text("Mixed")
        }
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

    func ratingToggle(_ rating: Rating, count: Int, label: String, in selection: Binding<Set<Rating>>) -> some View {
        ExportDecisionsRow.toggle(rating, count: count, label: label, in: selection)
    }

    @ViewBuilder
    private var xmpContent: some View {
        switch store.xmpPublicationState {
        // Checking shows inline in the setup; writing is on the panel, so
        // the setup only shows here while the sheet closes.
        case .idle, .preflighting, .publishing, .cancelling:
            summaryView
        case .awaitingConfirmation(let plan):
            xmpPreflightView(plan)
        case .finished(let result):
            xmpFinishedView(result)
        case .failed(let message):
            SheetForm(title: L10n.text("Metadata (XMP)"), layout: .fitted) {
                failureContent(message: message)
            } actions: {
                SheetActions {
                    SheetPrimaryButton(L10n.text("OK"), runsOnReturn: true) { store.resetXMPPublication() }
                }
            }
        }
    }

    private func xmpPreflightView(_ plan: XMPPublicationPlan) -> some View {
        let issues = plan.entries.filter { !$0.category.canPublish }
        let changes = plan.changeCounts
        return SheetForm(title: L10n.text("Metadata (XMP)")) {
            Text(L10n.text("Ready to write with \(plan.profile.displayName)"))
                .font(.headline)

            VStack(spacing: 6) {
                SheetCountRow(L10n.text("Selected Louppe items"), plan.selectedItemCount)
                SheetCountRow(L10n.text("Physical photo files"), plan.physicalFileCount)
                SheetCountRow(L10n.text("Sidecars to create"), plan.count(.create))
                SheetCountRow(L10n.text("Sidecars to update"), plan.count(.update))
                SheetCountRow(L10n.text("Already current"), plan.count(.alreadyCurrent))
                SheetCountRow(
                    L10n.text("Existing recognized sidecars"),
                    plan.existingRecognizedSidecarCount
                )
                ForEach(
                    XMPPublicationCategory.allCases.filter {
                        !$0.canPublish
                            && $0 != .copyUnchangedApplicationPacket
                            && plan.count($0) > 0
                    },
                    id: \.rawValue
                ) { category in
                    SheetCountRow(category.label, plan.count(category))
                }
            }

            Text(xmpApplicationNote(plan.profile))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)

            if !plan.bestEffortFilenames.isEmpty {
                warningText(L10n.text("This app may expect embedded metadata and ignore JPEG, TIFF, DNG, HEIC, or PNG sidecars. Originals stay unchanged. Affected: \(fileList(plan.bestEffortFilenames))"))
            }
            if changes.stars + changes.colors + changes.flags + changes.keywords > 0 {
                warningText(
                    L10n.text("Existing non-empty values will change — stars: \(L10n.number(changes.stars)), colors: \(L10n.number(changes.colors)), flags: \(L10n.number(changes.flags)), reserved decision keywords: \(L10n.number(changes.keywords)).")
                )
            }
            if plan.applicationPacketCount > 0 {
                Text(L10n.plural("%lld extension-qualified application packets will stay unchanged beside originals.", plan.applicationPacketCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            if plan.excludedACRCompanionCount > 0 {
                warningText(L10n.plural("%lld Lightroom .acr companions will stay untouched beside originals. Louppe never reads or changes Lightroom heavy-edit data.", plan.excludedACRCompanionCount))
            }
            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("These files will be skipped"))
                        .font(.caption.weight(.semibold))
                    ForEach(issues.prefix(6)) { issue in
                        Text("\(issue.filenames.joined(separator: ", ")) — \(issue.category.label)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if issues.count > 6 {
                        Text(L10n.plural("…and %lld more", issues.count - 6))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let conflictResolutionNotice {
                warningText(conflictResolutionNotice)
            }

        } actions: {
            SheetActions {
                Button(L10n.text("Back")) { store.resetXMPPublication() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                if !plan.resolvableSameStemConflicts.isEmpty {
                    Button(L10n.text("Resolve RAW + JPEG Conflicts…")) {
                        conflictResolutionNotice = nil
                        conflictResolver = XMPConflictResolverPresentation(
                            conflicts: plan.resolvableSameStemConflicts,
                            origin: .standalone
                        )
                    }
                }
                SheetPrimaryButton(L10n.text("Write Sidecars"), runsOnReturn: true) {
                    store.startXMPPublication(planID: plan.id)
                }
                .disabled(plan.publishableCount == 0)
            }
        }
    }

    private func xmpFinishedView(_ result: XMPPublicationResult) -> some View {
        let hasDetails = !result.details.isEmpty
        let title = result.cancelled
            ? L10n.text("Metadata writing stopped")
            : result.isClean
                ? L10n.text("Metadata (XMP) complete")
                : L10n.text("Metadata (XMP) finished with problems")
        return SheetForm(title: title, layout: .fitted) {
            VStack(spacing: 6) {
                SheetCountRow(L10n.text("Created"), result.created)
                SheetCountRow(L10n.text("Updated"), result.updated)
                SheetCountRow(L10n.text("Already current"), result.alreadyCurrent)
                SheetCountRow(L10n.text("Skipped"), result.skipped)
                SheetCountRow(L10n.text("Conflicts"), result.conflicts)
                SheetCountRow(L10n.text("Failed"), result.failed)
            }
            // VoiceOver lands on the counts; the heading reads the title.
            .accessibilityElement(children: .combine)
            .voiceOverFocusOnAppear()

            if result.cancelled {
                Text(L10n.text("Completed sidecars stay written. No packet was partly replaced."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showXMPDetails, hasDetails {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(result.details) { detail in
                        Text("\(detail.filenames.joined(separator: ", ")) — \(detail.category.label): \(detail.message)")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } actions: {
            SheetActions {
                if hasDetails {
                    Button(showXMPDetails ? L10n.text("Hide Details") : L10n.text("Show Details")) {
                        showXMPDetails.toggle()
                    }
                }
            } trailing: {
                // Root's dismissal (`endExportFlow`) resets the flow.
                SheetPrimaryButton(L10n.text("Done"), runsOnReturn: true) { store.isExportPresented = false }
            }
        }
    }

    private func warningText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.orange)
            .multilineTextAlignment(.center)
    }

    private func fileList(_ names: [String]) -> String {
        if names.count <= 4 { return names.joined(separator: ", ") }
        return names.prefix(4).joined(separator: ", ")
            + L10n.plural(", and %lld more", names.count - 4)
    }

    private func xmpApplicationNote(_ profile: XMPApplicationProfile) -> String {
        switch profile {
        case .lightroomClassic:
            return L10n.text("After writing, choose Lightroom Classic’s Read Metadata from Files to load the sidecars.")
        case .captureOne:
            return L10n.text("Capture One may need XMP Auto Sync or a manual metadata reload.")
        case .darktable:
            return L10n.text("darktable reads stem sidecars on import; its processing history stays unchanged.")
        case .bridge:
            return L10n.text("Bridge reads sidecar stars, colors, and Louppe decision keywords.")
        case .universal:
            return L10n.text("Universal XMP stores stars, colors, and the full Louppe decision in portable fields.")
        }
    }

    private func xmpExportPreflightView(
        _ confirmation: ExportManager.XMPConfirmation
    ) -> some View {
        let plan = confirmation.plan
        let changes = plan.changeCounts
        return SheetForm(title: confirmation.mode == .copy ? L10n.text("Copy with XMP") : L10n.text("Move with XMP")) {
            Text(L10n.text("Ready for \(confirmation.destination.lastPathComponent)"))
                .font(.headline)

            VStack(spacing: 6) {
                SheetCountRow(L10n.text("Selected Louppe items"), plan.selectedItemCount)
                SheetCountRow(L10n.text("Physical media files"), plan.physicalFileCount)
                SheetCountRow(
                    L10n.text("Existing recognized sidecars"),
                    plan.existingRecognizedPacketCount
                )
                SheetCountRow(L10n.text("Sidecars to create"), plan.count(.create))
                SheetCountRow(L10n.text("Sidecars to update"), plan.count(.update))
                SheetCountRow(
                    L10n.text("Already current"),
                    plan.count(.alreadyCurrent)
                )
                if plan.applicationPacketCount > 0 {
                    SheetCountRow(
                        L10n.text("Application packets copied unchanged"),
                        plan.applicationPacketCount
                    )
                }
                ForEach(
                    XMPPublicationCategory.allCases.filter {
                        !$0.canPublish
                            && $0 != .copyUnchangedApplicationPacket
                            && plan.count($0) > 0
                    },
                    id: \.rawValue
                ) { category in
                    SheetCountRow(category.label, plan.count(category))
                }
                if plan.excludedACRCompanionCount > 0 {
                    SheetCountRow(
                        L10n.text("Lightroom .acr companions excluded"),
                        plan.excludedACRCompanionCount
                    )
                }
            }

            if changes.stars + changes.colors + changes.flags
                + changes.keywords > 0 {
                Text(L10n.text("Existing non-empty values will change — stars: \(L10n.number(changes.stars)), colors: \(L10n.number(changes.colors)), flags: \(L10n.number(changes.flags)), reserved decision keywords: \(L10n.number(changes.keywords))."))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.leading)
            }

            if !plan.bestEffortFilenames.isEmpty {
                Text(L10n.text("Some apps may ignore sidecars for: \(plan.bestEffortFilenames.joined(separator: ", ")). Original media stays unchanged."))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.leading)
            }

            if !plan.issueFamilies.isEmpty {
                Group {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(plan.issueFamilies, id: \.id) { family in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(family.filenames.joined(separator: ", "))
                                    .font(.caption.weight(.semibold))
                                Text(family.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let conflictResolutionNotice {
                Text(conflictResolutionNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.leading)
            }

            Text(L10n.text("Included XMP sidecars follow media."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)

        } actions: {
            SheetActions {
                Button(L10n.text("Back")) { exporter.backFromXMPConfirmation() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                if !plan.resolvableSameStemConflicts.isEmpty {
                    Button(L10n.text("Resolve RAW + JPEG Conflicts…")) {
                        conflictResolutionNotice = nil
                        conflictResolver = XMPConflictResolverPresentation(
                            conflicts: plan.resolvableSameStemConflicts,
                            origin: .copyOrMove
                        )
                    }
                }
                SheetPrimaryButton(confirmation.mode == .copy ? L10n.text("Start Copy") : L10n.text("Start Move"), runsOnReturn: true) {
                    exporter.confirmXMPExport()
                }
            }
        }
    }

    private func finishedView(outcome: ExportManager.Outcome) -> some View {
        SheetForm(title: outcome.resultTitle, layout: .fitted) {
            VStack(spacing: 14) {
                Text(outcome.resultMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
    private func failureContent(message: String) -> some View {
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

/// Exact routing Copy preview. Every file and unmatched item is its own lazy
/// row, so a 10k-file route realizes only rows near the visible area while
/// retaining each exact source/destination path, role, and unmatched name.
struct MultiDestinationPlanPreviewList: View {
    let plan: MultiDestinationExportPlan

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(plan.routes) { route in
                Section {
                    ForEach(route.files) { file in
                        Text(Self.filePreviewText(file))
                            .font(.caption.monospaced())
                            .foregroundStyle(file.role == .media ? .primary : .secondary)
                            .textSelection(.enabled)
                            .padding(.top, 5)
                    }
                    Divider()
                        .padding(.vertical, 14)
                } header: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(route.route.predicate.displayName) → \(route.destination.path)")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(Self.routeCountText(route))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if plan.unmatchedNames.isEmpty {
                    Text(L10n.text("Every current item is routed exactly once."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                } else {
                    // Offsets, not names, identify rows: unmatched items in
                    // different subfolders can share a display name.
                    ForEach(plan.unmatchedNames.indices, id: \.self) { index in
                        Text(plan.unmatchedNames[index])
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(.top, 3)
                    }
                }
            } header: {
                Text(L10n.text("Unmatched — not copied"))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if let xmp = plan.xmpPlan {
                Divider()
                    .padding(.vertical, 14)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("XMP sidecars"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(L10n.plural(
                        "%lld existing · %lld to create · %lld to update · %lld application packets copied unchanged",
                        counts: [xmp.existingRecognizedPacketCount, xmp.count(.create),
                                 xmp.count(.update), xmp.applicationPacketCount]
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !xmp.issueFamilies.isEmpty {
                        Text(L10n.plural("%lld sidecar families are skipped after safety checks; listed media files still copy.", xmp.issueFamilies.count))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    static func routeCountText(
        _ route: MultiDestinationExportPlan.RoutePreview
    ) -> String {
        L10n.plural("%lld items · %lld media files", counts: [route.itemCount, route.mediaFileCount])
    }

    static func filePreviewText(
        _ file: MultiDestinationExportPlan.RoutePreview.FilePreview
    ) -> String {
        let copy = file.sourcePath == file.destinationPath
            ? file.sourcePath
            : "\(file.sourcePath) → \(file.destinationPath)"
        switch file.role {
        case .media: return copy
        case .applicationXMP: return L10n.text("\(copy) (XMP application packet)")
        case .preparedXMP: return L10n.text("\(copy) (prepared XMP sidecar)")
        case .retiredXMPSource: return L10n.text("\(copy) (XMP safety record)")
        }
    }
}
