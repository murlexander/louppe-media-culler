import Combine
import Foundation

/// One Export flow and its workers, owned by the store so they outlive the
/// sheet. `SessionStore.presentExport` starts it and Root's sheet dismissal
/// (`SessionStore.endExportFlow()`) ends it, releasing destination access.
/// When files start to change the sheet hands the flow to the progress
/// panel (`isHandedOff`); a result with problems reopens the sheet.
@MainActor
final class ExportFlowOwner: ObservableObject {
    let exporter: ExportManager
    let xmpInspection: ExportXMPInspectionState
    /// The mode a sheet for this flow opens in: Metadata (XMP) once its
    /// writing hands off, so its report reopens in that mode.
    var mode: ExportMode
    /// The job runs on the panel; closing the setup sheet doesn't end it.
    var isHandedOff = false
    /// The sheet reopened on the handed-off job's result, which stays up
    /// through a same-folder refresh (a setup sheet closes then).
    var showsHandedOffResult = false
    /// An interrupted Copy or Move's recovery, once it finished; its result
    /// says what recovery did.
    var recoveryDisposition: ExportRecoveryDisposition?
    private weak var store: SessionStore?
    private var forwarding: [AnyCancellable] = []

    init(store: SessionStore?, mode: ExportMode = .copy, exporter: ExportManager = ExportManager(),
         xmpInspection: ExportXMPInspectionState = ExportXMPInspectionState()) {
        self.store = store
        self.mode = mode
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
