import SwiftUI

enum XMPConflictResolutionOrigin {
    case standalone
    case copyOrMove
}

struct XMPConflictResolverPresentation: Identifiable {
    let id = UUID()
    let conflicts: [XMPSameStemConflictDescriptor]
    let origin: XMPConflictResolutionOrigin
}

extension ExportView {
    func applyConflictResolutions(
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

    func scheduleXMPInspection() {
        xmpInspection.cancel()
        guard mode != .metadataXMP, store.photosBatch?.mediaSession == nil else { return }
        xmpInspection.inspect(
            selected: selectionSnapshot.selectedItems(from: store.items),
            familyContextItems: store.items
        )
    }

    var copyMoveXMPExplanation: String {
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

    @ViewBuilder
    var xmpContent: some View {
        switch store.xmpPublicationState {
        // The setup only shows here while the sheet closes.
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
                xmpIssueRows(plan.count)
            }

            Text(xmpApplicationNote(plan.profile))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)

            if !plan.bestEffortFilenames.isEmpty {
                warningText(L10n.text("This app may expect embedded metadata and ignore JPEG, TIFF, DNG, HEIC, or PNG sidecars. Originals stay unchanged. Affected: \(fileList(plan.bestEffortFilenames))"), alignment: .center)
            }
            xmpChangesWarning(plan.changeCounts, alignment: .center)
            if plan.applicationPacketCount > 0 {
                Text(L10n.plural("%lld extension-qualified application packets will stay unchanged beside originals.", plan.applicationPacketCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            if plan.excludedACRCompanionCount > 0 {
                warningText(L10n.plural("%lld Lightroom .acr companions will stay untouched beside originals. Louppe never reads or changes Lightroom heavy-edit data.", plan.excludedACRCompanionCount), alignment: .center)
            }
            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("These files will be skipped"))
                        .font(.caption.weight(.semibold))
                    ForEach(issues.prefix(6)) { issue in
                        warningText("\(issue.filenames.joined(separator: ", ")) — \(issue.category.label)")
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
                warningText(conflictResolutionNotice, alignment: .center)
            }
        } actions: {
            SheetActions {
                Button(L10n.text("Back")) { store.resetXMPPublication() }
                    .keyboardShortcut(.cancelAction)
            } trailing: {
                resolveConflictsButton(plan.resolvableSameStemConflicts, origin: .standalone)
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

    // MARK: - Shared by the two XMP checks

    private func xmpIssueRows(_ count: (XMPPublicationCategory) -> Int) -> some View {
        let rows = XMPPublicationCategory.allCases
            .filter { !$0.canPublish && $0 != .copyUnchangedApplicationPacket }
            .map { (category: $0, count: count($0)) }
            .filter { $0.count > 0 }
        return ForEach(rows, id: \.category.rawValue) { SheetCountRow($0.category.label, $0.count) }
    }

    @ViewBuilder
    private func xmpChangesWarning(_ changes: XMPPublicationChangeCounts, alignment: TextAlignment) -> some View {
        if changes.stars + changes.colors + changes.flags + changes.keywords > 0 {
            warningText(L10n.text("Existing non-empty values will change — stars: \(L10n.number(changes.stars)), colors: \(L10n.number(changes.colors)), flags: \(L10n.number(changes.flags)), reserved decision keywords: \(L10n.number(changes.keywords))."), alignment: alignment)
        }
    }

    @ViewBuilder
    private func resolveConflictsButton(_ conflicts: [XMPSameStemConflictDescriptor],
                                        origin: XMPConflictResolutionOrigin) -> some View {
        if !conflicts.isEmpty {
            Button(L10n.text("Resolve RAW + JPEG Conflicts…")) {
                conflictResolutionNotice = nil
                conflictResolver = XMPConflictResolverPresentation(conflicts: conflicts, origin: origin)
            }
        }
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

    func xmpExportPreflightView(
        _ confirmation: ExportManager.XMPConfirmation
    ) -> some View {
        let plan = confirmation.plan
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
                xmpIssueRows(plan.count)
                if plan.excludedACRCompanionCount > 0 {
                    SheetCountRow(
                        L10n.text("Lightroom .acr companions excluded"),
                        plan.excludedACRCompanionCount
                    )
                }
            }

            xmpChangesWarning(plan.changeCounts, alignment: .leading)

            if !plan.bestEffortFilenames.isEmpty {
                warningText(L10n.text("Some apps may ignore sidecars for: \(plan.bestEffortFilenames.joined(separator: ", ")). Original media stays unchanged."))
            }

            if !plan.issueFamilies.isEmpty {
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

            if let conflictResolutionNotice {
                warningText(conflictResolutionNotice)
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
                resolveConflictsButton(plan.resolvableSameStemConflicts, origin: .copyOrMove)
                SheetPrimaryButton(confirmation.mode == .copy ? L10n.text("Start Copy") : L10n.text("Start Move"), runsOnReturn: true) {
                    exporter.confirmXMPExport()
                }
            }
        }
    }
}
