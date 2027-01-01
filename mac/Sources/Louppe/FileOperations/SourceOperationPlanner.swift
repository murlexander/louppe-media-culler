import Foundation

/// The plan behind the Organize and Rename sheets, made off the main thread.
/// Every change starts a new one; a cancelled plan is never published.
@MainActor
final class SourceOperationPlanner: ObservableObject {
    /// Stays the previous plan while the next one is made.
    @Published private(set) var plan: SourceOrganizationPlan?
    @Published private(set) var error: String?
    @Published private(set) var isPlanning = false
    private var task: Task<Void, Never>?
    private var cancelFlag: CancelFlag?

    /// Without a snapshot there is nothing to plan, and the last plan goes.
    /// `isCurrent` is asked once more before the plan is published.
    func start(
        _ snapshot: SourceOrganizationPlanningSnapshot?, configuration: SourceOrganizationConfiguration,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        cancel()
        error = nil
        guard let snapshot else {
            plan = nil
            isPlanning = false
            return
        }
        let cancelFlag = CancelFlag()
        self.cancelFlag = cancelFlag
        isPlanning = true
        task = Task {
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
            guard !Task.isCancelled, !cancelFlag.isSet, isCurrent() else { return }
            self.cancelFlag = nil
            isPlanning = false
            switch result {
            case .success(let prepared):
                plan = prepared
            case .failure(let failure):
                plan = nil
                error = failure.localizedDescription
            }
        }
    }

    func cancel() {
        cancelFlag?.set()
        cancelFlag = nil
        task?.cancel()
        task = nil
    }
}
