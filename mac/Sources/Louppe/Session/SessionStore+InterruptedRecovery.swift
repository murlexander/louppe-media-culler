import Foundation

/// Recovery of file operations that a crash or a lost drive interrupted.
extension SessionStore {
    /// Recovery needs acknowledging only when it changed something visible.
    var operationRecoveryReportRequiresAcknowledgement: Bool {
        guard let report = operationRecoveryReport,
              !Self.recoveryReportNeedsAttention(report) else { return false }
        return report.preservedCopies > 0
            || report.preservedMoves > 0
            || report.restoredFiles > 0
            || report.removedPartialCopies > 0
    }
    /// Reconnecting a drive is suggested only when Recovery found one missing;
    /// mismatches and lock contention need other advice.
    var recoveryAttentionMessage: String? {
        guard recoveryNeedsAttention,
              let report = operationRecoveryReport else { return nil }

        if report.operationLockUnavailable {
            return L10n.text("Another Louppe window is recovering files. Close it, then retry recovery. Reviewing remains available.")
        }

        let interruptionPrefix = operationRecoveryCause.map {
            $0.hasSuffix(".") ? "\($0) " : "\($0). "
        } ?? ""
        let completedNotice = report.preservedCopies > 0
                || report.preservedMoves > 0
                || report.restoredFiles > 0
                || report.removedPartialCopies > 0
            ? L10n.text("Other files were handled safely. ")
            : ""
        if !report.unavailableVolumes.isEmpty {
            let driveNames = report.unavailableVolumes.map { path in
                let name = URL(fileURLWithPath: path).lastPathComponent
                return name.isEmpty ? path : name
            }
            let drives = driveNames.count == 1
                ? "“\(driveNames[0])”"
                : driveNames.map { "“\($0)”" }.joined(separator: ", ")
            return interruptionPrefix + completedNotice
                + L10n.plural("recovery-unavailable-drives", driveNames.count)
                + L10n.text("Reconnect \(drives), then retry recovery. Reviewing remains available.")
        }

        let count = max(report.unresolvedFiles, 1)
        let message = interruptionPrefix + completedNotice
            + L10n.plural("Louppe couldn't finish checking %lld interrupted files. ", count)
            + L10n.text("Uncertain files remain untouched. Reviewing stays available; Copy, Move, Rename, Organize, and Clean Up are paused until recovery finishes.")
        return message
    }

    var canRetryInterruptedOperationRecovery: Bool {
        recoveryNeedsAttention && !isFileOperationRunning
    }

    func retryInterruptedOperationRecovery() {
        guard canRetryInterruptedOperationRecovery else { return }
        // The affected folder may have been opened while the warning was up.
        beginInterruptedOperationRecovery(rescanOnSuccess: sourceFolder != nil)
    }

    /// Discards only Louppe's recovery bookkeeping. Media stays where it is, so
    /// one ambiguous record can't block file operations forever.
    func keepInterruptedFilesAsTheyAre() {
        guard canRetryInterruptedOperationRecovery else { return }
        captureRecoveryRescanTargetForCurrentFolder()
        runRecoveryWorker(reportsChanges: false) {
            FileOperationJournal.keepFilesAsTheyAreAndForgetPendingOperations(directory: $0)
        }
    }

    func dismissOperationRecoveryReport() {
        operationRecoveryReport = nil
        operationRecoveryCause = nil
    }

    func beginInterruptedOperationRecovery(
        rescanOnSuccess: Bool = false
    ) {
        guard !isFileOperationRunning else { return }
        if recoveryDestinationAccesses.isEmpty {
            recoveryDestinationAccesses = SecurityScopedFolderBookmarks
                .beginRecoveryDestinationAccesses()
        }
        if rescanOnSuccess {
            captureRecoveryRescanTargetForCurrentFolder()
        }
        runRecoveryWorker(reportsChanges: true) { FileOperationJournal.recoverPendingOperations(directory: $0) }
    }

    /// Then opens the folder chosen meanwhile, or scans the affected one again.
    private func runRecoveryWorker(
        reportsChanges: Bool, _ recover: @escaping @Sendable (URL?) -> FileOperationJournal.RecoveryReport
    ) {
        operationRecoveryReport = nil
        recoveryNeedsAttention = false
        isRecoveringInterruptedOperations = true

        let journalDirectory = operationJournalDirectory
        let worker = Task.detached(priority: .userInitiated) { recover(journalDirectory) }
        Task { @MainActor [weak self] in
            let report = await worker.value
            #if LOUPPE_TEST_SEAMS
            if let hold = self?.operationRecoveryWillFinishForTesting { await hold() }
            #endif
            guard let self else { return }
            self.isRecoveringInterruptedOperations = false
            let needsAttention = Self.recoveryReportNeedsAttention(report)
            self.recoveryNeedsAttention = needsAttention
            self.finishRecoveryDestinationAccesses(retaining: needsAttention)
            let changedFiles = report.preservedCopies > 0 || report.preservedMoves > 0
                || report.restoredFiles > 0 || report.removedPartialCopies > 0
            let showsReport = needsAttention || (reportsChanges && changedFiles)
            self.operationRecoveryReport = showsReport ? report : nil
            if !showsReport { self.operationRecoveryCause = nil }

            let deferred = self.deferredOpen
            self.deferredOpen = nil
            let rescanTarget = self.recoveryRescanTarget
            if !needsAttention { self.recoveryRescanTarget = nil }
            if let deferred, deferred.generation == self.sourceOpenRequestGeneration {
                self.openFolder(deferred.url, expectedPinnedIdentity: deferred.pinnedIdentity,
                                selection: deferred.selection)
            } else if let rescanTarget, self.recoveryRescanTargetMatchesCurrentSession(rescanTarget) {
                self.rescan()
            }
        }
    }

    private func finishRecoveryDestinationAccesses(retaining needsAttention: Bool) {
        guard !needsAttention else { return }
        recoveryDestinationAccesses.forEach { $0.stop() }
        recoveryDestinationAccesses = []
        SecurityScopedFolderBookmarks.clearRecoveryDestinations()
    }

    private func captureRecoveryRescanTargetForCurrentFolder() {
        // The folder may have changed since the last capture: never keep its target.
        recoveryRescanTarget = nil
        guard let folder = sourceFolder,
           let identity = persistenceAccess?.folderIdentity
                ?? (try? SessionPersistence.SourceFolderIdentity.capture(
                    at: folder
                )) else {
            return
        }
        recoveryRescanTarget = RecoveryRescanTarget(
            folder: folder,
            identity: identity
        )
    }

    static func recoveryReportNeedsAttention(
        _ report: FileOperationJournal.RecoveryReport
    ) -> Bool {
        report.operationLockUnavailable || report.hasUnresolvedFiles
    }

    private func recoveryRescanTargetMatchesCurrentSession(
        _ target: RecoveryRescanTarget
    ) -> Bool {
        guard let folder = sourceFolder,
              FileOperationJournal.exactPathsEqual(folder, target.folder)
        else { return false }
        return target.identity.matches(folder: folder)
    }
}
