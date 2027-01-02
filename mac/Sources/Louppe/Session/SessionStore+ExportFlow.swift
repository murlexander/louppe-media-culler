import AppKit

/// The Export sheet, its job and its result.
extension SessionStore {
    func presentExport() {
        guard canExport else { return }
        dismissStatusNotice()
        exportFlow = ExportFlowOwner(store: self)
        isExportPresented = true
    }

    /// Stops its workers, releases destination access and clears a standalone XMP
    /// result. The App Store prompt gets its chance here, not at Quit.
    func endExportFlow() {
        guard let flow = exportFlow else { return }
        flow.end()
        resetXMPPublication()
        exportFlow = nil
        isExportResultPending = false
        exportPanelForwarding = nil
        #if APP_STORE
        appStoreReviewPrompt.jobDidSettle(store: self)
        #endif
    }

    /// Files or sidecars start to change, so the sheet hands its flow to the
    /// panel. Without a sheet (tests) the job still runs on it.
    func beginExportJob(_ kind: ProgressFlow.Kind, owner: ExportFlowOwner?) {
        guard exportJobFlow == nil else { return }
        if let owner {
            owner.isHandedOff = true
            if kind == .xmp { owner.mode = .metadataXMP }
            exportFlow = owner
            exportPanelForwarding = owner.objectWillChange.sink { [relay = exportPanelRelay] _ in
                MainActor.assumeIsolated { relay.objectWillChange.send() }
            }
        }
        exportJobFlow = beginProgressFlow(kind, origin: .sheet)
        isExportPresented = false
    }

    func endExportJobFlow() {
        if exportJobFlow != nil { endProgressFlow() }
        exportJobFlow = nil
    }

    /// A sheet the photographer closed ends the flow; one closed to hand its job
    /// to the panel doesn't.
    func exportSheetDidDismiss() {
        guard !isExportPresented, exportFlow?.isHandedOff == false else { return }
        endExportFlow()
    }

    /// Recovery and its alert come before the result.
    var isExportResultPresentable: Bool {
        isExportResultPending && !isRecoveringInterruptedOperations && !operationRecoveryReportRequiresAcknowledgement
    }

    /// Once the window has no sheet. The lock holds until the result attaches
    /// (`followUpSheetDidAttach`).
    func presentPendingExportResult() {
        guard isExportResultPresentable, !isExportPresented, let flow = exportFlow else { return }
        flow.isHandedOff = false
        flow.showsHandedOffResult = true
        if case .finished(let outcome) = flow.exporter.state, outcome.recoveryRequired {
            flow.recoveryDisposition = recoveryNeedsAttention ? .needsAttention : .finished
        }
        isExportPresented = true
    }

    /// A clean result goes to the status panel, anything else reopens the sheet.
    func finishHandedOffExportJob(notice: SessionStatusNotice?) {
        endExportJobFlow()
        guard let notice else {
            isExportResultPending = true
            return
        }
        publishStatusNotice(notice)
        endExportFlow()
    }

    /// A handed-off job with problems reopens the sheet on its result; a sheet
    /// still showing keeps it.
    func presentExportCompletion(_ outcome: ExportManager.Outcome, owner: ExportFlowOwner? = nil) {
        let notice = ExportCompletionNotice(outcome: outcome).map(SessionStatusNotice.export)
        recordFinishedJob(.export(outcome))
        if owner?.isHandedOff == true {
            finishHandedOffExportJob(notice: notice)
            return
        }
        guard isExportPresented, let notice else { return }
        isExportPresented = false
        publishStatusNotice(notice)
    }

    func revealExportCompletion() {
        guard let notice = exportCompletionNotice else { return }
        NSWorkspace.shared.activateFileViewerSelecting([notice.revealURL])
    }

    /// Claims the shared operation state before Copy or Move touches anything.
    func exportWillStart(mode: ExportMode) -> Bool {
        guard photosBatch == nil && camera == nil || mode == .copy else { return false }
        guard !isNewFileOperationBlocked else { return false }
        guard mode != .metadataXMP else { return false }
        videoPlayback.stop()
        operationRecoveryCause = nil
        activeFileOperation = mode == .copy ? .exportCopy : .exportMove
        return true
    }

    /// A Move can't be undone: its files have left the folder.
    func finishExport(
        mode: ExportMode,
        movedIDs: [String],
        requiresRecovery: Bool,
        interruptionMessage: String? = nil
    ) {
        guard mode != .metadataXMP else { return }
        let expectedOperation: FileOperationKind = mode == .copy ? .exportCopy : .exportMove
        guard activeFileOperation == expectedOperation else { return }
        activeFileOperation = nil
        if mode == .move, !movedIDs.isEmpty {
            removeCompletedMovedItems(movedIDs)
        }
        if requiresRecovery {
            operationRecoveryCause = interruptionMessage
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
        }
    }

    /// Only worker-confirmed, complete pairs. They leave the session at once, even
    /// when the interrupted rest still needs recovery.
    private func removeCompletedMovedItems(_ movedIDs: [String]) {
        let ids = Set(movedIDs)
        let previousIndex = currentIndex
        let previousItemID = currentItemID
        let removedBefore = items.prefix(min(previousIndex, items.count)).filter { ids.contains($0.id) }.count
        clearSelection()
        items = items.filter { !ids.contains($0.id) }
        emptySessionReason = items.isEmpty ? .movedOut : nil
        undoHistory.removeAll()
        finishReplacingItems(currentID: previousItemID, fallbackIndex: previousIndex - removedBefore)
    }
}
