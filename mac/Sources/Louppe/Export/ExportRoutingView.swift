import AppKit
import SwiftUI

extension ExportView {
    // MARK: - Multi-destination Copy

    var routingSummaryView: some View {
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
                    warningText(message)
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

            // Another dimension is another picker, not new choices in this one.
            let dimension = route.wrappedValue.predicate.dimension
            Picker(dimension.title, selection: route.predicate) {
                ForEach(routingChoices(dimension), id: \.self) { choice in
                    Text(choice.valueName).tag(choice)
                }
            }
            .disabled(dimension == .fileType && store.availableTypes.isEmpty)
            .id(dimension)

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

    /// What a route can match in one dimension; the first is its default.
    private func routingChoices(_ dimension: MultiDestinationRoutePredicate.Dimension) -> [MultiDestinationRoutePredicate] {
        switch dimension {
        case .decision:
            [.decision(.yes), .decision(.no), .decision(.undecided)]
        case .stars:
            [.stars(.unrated)] + StarRating.allCases.map { .stars(.stars($0)) } + [.stars(.mixed)]
        case .color:
            [.color(.none)] + PhotoColorLabel.allCases.map { .color(.label($0)) } + [.color(.mixed)]
        case .fileType:
            store.availableTypes.map { .fileType($0) }
        case .mediaKind:
            [.mediaKind(.photo), .mediaKind(.video), .mediaKind(.audio), .mediaKind(.text)]
        }
    }

    private func routingDimensionBinding(
        _ route: Binding<MultiDestinationExportRoute>
    ) -> Binding<MultiDestinationRoutePredicate.Dimension> {
        Binding {
            route.wrappedValue.predicate.dimension
        } set: { dimension in
            route.wrappedValue.predicate = routingChoices(dimension).first ?? .fileType(L10n.text("Unknown"))
        }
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

    private func routingItemList(_ indices: [Int]) -> String {
        let names = indices.prefix(8).compactMap { index in
            scopedItems.indices.contains(index) ? scopedItems[index].displayName : nil
        }
        let remainder = max(0, indices.count - names.count)
        return names.joined(separator: ", ")
            + (remainder > 0 ? L10n.plural(" and %lld more", remainder) : "")
    }

    func refreshRoutingEvaluation() {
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

    func multiDestinationConfirmationView(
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
}
