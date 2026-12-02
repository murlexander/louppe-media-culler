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
/// When files start to change the sheet hands the flow to the progress
/// panel (`isHandedOff`); a result with problems reopens the sheet.
@MainActor
final class ExportFlowOwner: ObservableObject {
    let exporter: ExportManager
    let xmpInspection: ExportXMPInspectionState
    /// The sheet writes its edits back here.
    var setup: ExportSetup
    /// The job runs on the panel; closing the setup sheet doesn't end it.
    var isHandedOff = false
    /// The sheet reopened on the handed-off job's result, which stays up
    /// through a same-folder refresh (a setup sheet closes then).
    var showsHandedOffResult = false
    /// An interrupted Copy or Move's recovery, once it finished; its result
    /// says what recovery did.
    var recoveryDisposition: ExportRecoveryDisposition?
    /// The sheet now showing this flow; a late disappearance of an
    /// earlier one is ignored.
    var mountedPresentation: UUID?
    private weak var store: SessionStore?
    private var forwarding: [AnyCancellable] = []

    init(store: SessionStore?, setup: ExportSetup, exporter: ExportManager = ExportManager(),
         xmpInspection: ExportXMPInspectionState = ExportXMPInspectionState()) {
        self.store = store
        self.setup = setup
        self.exporter = exporter
        self.xmpInspection = xmpInspection
        // A sheet's `@StateObject` keeps its first owner, so the first owner
        // of a worker keeps its callback too.
        if exporter.onStateChange == nil {
            exporter.onStateChange = { [weak self] state in self?.exporterStateDidChange(state) }
        }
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

    /// Copy or Move starting hands the flow to the panel; its finish
    /// routes the result (status panel, result sheet, or nothing at Quit).
    private func exporterStateDidChange(_ state: ExportManager.State) {
        switch state {
        case .working: store?.beginExportJob(.export, owner: self)
        case .finished(let outcome): store?.presentExportCompletion(outcome, owner: self)
        default: break
        }
    }

    /// The flow's end: stops the sidecar check and any worker step and
    /// releases every destination's access.
    func end() {
        xmpInspection.cancel()
        exporter.reset()
    }
}

/// Lets a view observe whichever object currently drives it, such as the
/// handed-off Export flow, without observing the whole store.
@MainActor
final class ObservableRelay: ObservableObject {}
