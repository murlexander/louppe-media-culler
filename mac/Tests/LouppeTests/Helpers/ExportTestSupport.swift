@testable import Louppe

extension SessionStore {
    /// Runs the shared start and finish of an empty Copy, as ExportView does
    /// around its worker, so a result belongs to this session.
    func simulateCopyLifecycleForTesting() {
        _ = exportWillStart(mode: .copy)
        finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
    }
}
