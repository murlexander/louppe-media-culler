import Combine
import Foundation

/// The Export sheet's choices, kept by `ExportFlowOwner` so a sheet made
/// again for the same flow starts where the last one stopped.
struct ExportSetup: Equatable {
    var mode: ExportMode = .copy
    /// Routing is a Copy-only subflow, off by default.
    var isRoutingCopies = false
    var routingRoutes = [MultiDestinationExportRoute(predicate: .decision(.yes))]
    var routingIncludesXMP = false
    var selection: ExportSelectionConfiguration
    var xmpProfile: XMPApplicationProfile = .universal
    var universalDecisionKeywords = false
    var allowExternalLabelReplacement = false

    /// An explicit selection starts with all its items; otherwise Copy
    /// starts with keepers.
    static func initial(hasExplicitSelection: Bool, keepersOnly: Bool, mode: ExportMode = .copy) -> Self {
        ExportSetup(mode: mode, selection: .initial(hasExplicitSelection: hasExplicitSelection,
                                                    keepersOnly: keepersOnly))
    }
}

/// One Export flow: its setup and its workers, owned by the store so they
/// outlive the sheet. `SessionStore.presentExport` starts it and
/// `SessionStore.endExportFlow(_:)` ends it, releasing destination access.
@MainActor
final class ExportFlowOwner: ObservableObject {
    let exporter: ExportManager
    let xmpInspection: ExportXMPInspectionState
    /// The sheet writes its edits back here.
    var setup: ExportSetup
    private var forwarding: [AnyCancellable] = []

    init(setup: ExportSetup, exporter: ExportManager = ExportManager(),
         xmpInspection: ExportXMPInspectionState = ExportXMPInspectionState()) {
        self.setup = setup
        self.exporter = exporter
        self.xmpInspection = xmpInspection
        // The sheet observes the owner; its workers' changes redraw it.
        forwarding = [
            exporter.objectWillChange.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.objectWillChange.send() }
            },
            xmpInspection.objectWillChange.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.objectWillChange.send() }
            },
        ]
    }

    /// The flow's end: stops the sidecar check and any worker step and
    /// releases every destination's access.
    func end() {
        xmpInspection.cancel()
        exporter.reset()
    }
}
