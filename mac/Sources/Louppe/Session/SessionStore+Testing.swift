#if LOUPPE_TEST_SEAMS
import Foundation

/// What only tests call.
extension SessionStore {
    /// Mounts a read-only opening without a worker. Authoritative items stay
    /// as the caller left them; real openings keep them empty.
    func presentOpeningSessionForTesting(_ state: OpeningSessionState, folder: URL? = nil,
                                         progress: SessionOpeningProgress? = nil) {
        if let folder { sourceFolder = folder }
        openingProgress = progress
        phase = .scanning(found: state.items.count)
        openingSession = state
    }

    /// Simulates final publication: the opening state retires in the same
    /// turn as Ready, as in `finishScan`.
    func finishOpeningSessionForTesting() {
        openingSession = nil
        phase = .ready
    }

    func waitForMetadataIndexCommitForTesting() async {
        while let task = metadataIndexCommitTask {
            await task.value
            if metadataIndexCommitTask == task { return }
        }
    }

    func waitForPhotosNetworkSettingsForTesting() async {
        await photosNetworkSettingsTask?.value
    }

    /// For observers that run apart from a caller awaiting one save.
    @discardableResult
    func waitForPersistenceIdleForTesting(
        timeout: Duration = .seconds(5)
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while activePersistenceSaveCount > 0
            || saveRequestedWhilePersistenceBusy {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return true
    }
    var pendingRecoveryResultCountForTesting: Int { pendingContentResults.count }
    var contentCheckpointIsPendingForTesting: Bool { contentCheckpointPending }
    var contentResultsNeedCheckpointForTesting: Bool { contentResultsNeedCheckpoint }
    var pendingContentFileIDsForTesting: Set<String> { sessionContentPendingFileIDs }

    func presentSourceFileOperationNoticeForTesting(kind: SourceFileChangeKind, outcome: SourceOrganizationOutcome,
                                                    undoRecordID: UUID? = nil) {
        guard let notice = SourceOperationNotice(kind: kind, outcome: outcome, error: nil, undoRecordID: undoRecordID) else { return }
        publishStatusNotice(.sourceOperation(notice))
    }

    func presentCountReportForTesting(_ notice: CountReportNotice) {
        publishStatusNotice(.countReport(notice))
    }

    func presentExportForTesting(exporter: ExportManager, mode: ExportMode = .copy) {
        exportFlow = ExportFlowOwner(store: self, mode: mode, exporter: exporter)
        isExportPresented = true
    }

    func presentXMPPublicationForTesting(_ state: XMPPublicationLifecycleState) {
        xmpPublicationState = state
    }

    func presentSourceFileOperationForTesting(progress: SourceOrganizationProgress? = nil) {
        organizationProgress = progress
    }

    /// A result with problems in its Root sheet, as if its job had just ended.
    func presentSourceOperationProblemForTesting(kind: SourceFileChangeKind, outcome: SourceOrganizationOutcome,
                                                 error: String? = nil) {
        organizationError = error
        sourceOperationProblem = SourceOperationProblem(kind: kind, outcome: outcome)
    }

    /// Clean Up running (or, with nil, finished) without the worker: the flow,
    /// the lock and the panel follow `cleanUpProgress` as in production.
    func presentCleanUpProgressForTesting(_ progress: CleanUpProgress?) {
        activeFileOperation = progress == nil ? nil : .cleanUp
        cleanUpProgress = progress
    }
    /// The same derived-data boundary as a completed scan, without files.
    func rebuildDerivedDataForTesting(sourceFolder: URL? = nil) {
        if let sourceFolder { self.sourceFolder = sourceFolder }
        rebuildDerivedData()
        applyFilter()
    }

    /// Applies a finished worker outcome without touching Trash or journal.
    func finishCleanUpForTesting(
        _ result: TrashBatchResult,
        mode: CleanUpMode,
        preparedSurvivors: [PhotoItem],
        survivorMetadataError: String? = nil
    ) {
        activeFileOperation = .cleanUp
        finishCleanUp(
            result,
            mode: mode,
            preparedSurvivors: preparedSurvivors,
            survivorMetadataError: survivorMetadataError,
            previousItemID: currentItemID,
            previousIndex: currentIndex,
            generation: cleanUpGeneration
        )
    }

    /// Production reaches this state only through the journal worker.
    func presentOperationRecoveryReportForTesting(
        _ report: FileOperationJournal.RecoveryReport?,
        cause: String? = nil
    ) {
        operationRecoveryReport = report
        operationRecoveryCause = cause
        recoveryNeedsAttention = report.map(Self.recoveryReportNeedsAttention)
            ?? false
    }

    /// Puts a Clean Up below later marks, to prove that an unavailable restore
    /// is kept instead of popped.
    func pushCleanUpUndoForTesting() {
        undoHistory.push(.cleanUp(
            [],
            previousItemID: currentItemID,
            previousIndex: currentIndex,
            pairComponents: false
        ))
    }
    /// Saved decision history, indexed as an opening indexes it.
    func replaceSessionRecoveryEntriesForTesting(_ entries: [SessionRecoveryEntry]) {
        sessionRecoveryEntryStorage = entries
        rebuildSessionRecoveryIndex()
    }

    /// Names every incremental decision counter that differs from a full recount.
    var decisionCounterMismatchesForTesting: [String] {
        var mismatches: [String] = []
        let recount = SessionOpeningFacets(items: items).tally
        if (recount.yes, recount.no, recount.undecided, recount.mixed)
            != (tally.yes, tally.no, tally.undecided, tally.mixed) {
            mismatches.append("rating tally")
        }
        if !cleanUpAvailability.isEmpty, cleanUpAvailability != makeCleanUpAvailability() {
            mismatches.append("Clean Up availability")
        }
        if let scope = archiveScopeIndices {
            var states = [PhotoItemRatingState?](repeating: nil, count: items.count)
            var counts = (yes: 0, no: 0, mixed: 0)
            for index in scope where items.indices.contains(index) {
                let state = items[index].ratingState
                states[index] = state
                if state == .yes { counts.yes += 1 }
                if state == .no { counts.no += 1 }
                if state == .mixed { counts.mixed += 1 }
            }
            if states != archiveScopeReviewStates || counts != archiveScopeReviewCounts {
                mismatches.append("archive review counts")
            }
        }
        if let progress = archiveFolderProgressStorage, let index = archiveFolderIndex,
           progress.generation == index.generation, progress.itemCount == items.count {
            let fresh = ArchiveFolderProgress(index: index) { Self.isReviewed(self.items[$0]) }
            if index.orderedFolderIDs.contains(where: {
                fresh.directReviewedCount(for: $0, index: index) != progress.directReviewedCount(for: $0, index: index)
            }) {
                mismatches.append("archive folder progress")
            }
        }
        return mismatches
    }
    func presentLegacySessionMigrationConfirmationForTesting() {
        guard case .ready = phase else { return }
        legacyMigration = LegacyMigration()
    }
    func setSessionContentAdmissionTurnForTesting(_ count: Int) { sessionContentAdmissionTurn = count }
}
#endif
