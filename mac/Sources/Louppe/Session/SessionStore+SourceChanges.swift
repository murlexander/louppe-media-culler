import Foundation

/// Organize, Rename and restoring them.
extension SessionStore {
    func organizationScopeCount(for scope: SourceOrganizationScope) -> Int {
        switch scope {
        case .all: return archiveScopeCount
        case .filtered: return visibleIndices.count
        case .selected: return effectiveSelection.count
        }
    }

    func indices(for scope: SourceOrganizationScope) -> [Int] {
        switch scope {
        case .all: archiveActionIndices
        case .filtered: visibleIndices
        case .selected: effectiveSelection.sorted()
        }
    }

    var hasMultipleOrganizationTopLevelFolders: Bool {
        var names = Set<String>()
        var hasRootFiles = false
        for file in items.flatMap(\.individualFiles) {
            if let origin = organizationOriginFolderPathBytesByFileID[file.id] {
                let components = origin.split(separator: UInt8(ascii: "/"))
                if let first = components.first {
                    names.insert(String(decoding: first, as: UTF8.self))
                } else {
                    hasRootFiles = true
                }
            } else if file.legacyPersistenceID.contains("/"),
                      let first = file.legacyPersistenceID.split(
                        separator: "/",
                        omittingEmptySubsequences: true
                      ).first {
                names.insert(String(first))
            } else {
                hasRootFiles = true
            }
            if names.count + (hasRootFiles ? 1 : 0) > 1 { return true }
        }
        return false
    }

    func presentSourceOrganization(
        configuration: SourceOrganizationConfiguration? = nil
    ) {
        guard canOrganizeSource else { return }
        flushPendingFilter()
        dismissStatusNotice()
        sourceOrganizationLaunchConfiguration = configuration
        organizationError = nil
        isOrganizePresented = true
    }

    func presentMetadataFileRenaming() {
        guard canRenameSource else { return }
        flushPendingFilter()
        dismissStatusNotice()
        organizationError = nil
        isRenamePresented = true
    }

    func sourceOrganizationPlanningSnapshot(
        scope: SourceOrganizationScope
    ) -> SourceOrganizationPlanningSnapshot? {
        guard case .ready = phase else { return nil }
        flushPendingFilter()
        return planningSnapshot(of: items(in: scope))
    }

    private func items(in scope: SourceOrganizationScope) -> [PhotoItem] {
        indices(for: scope).compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    func sourceFileRenamingPlanningSnapshot(
        scope: SourceOrganizationScope
    ) -> SourceOrganizationPlanningSnapshot? {
        guard case .ready = phase else { return nil }
        flushPendingFilter()
        return planningSnapshot(of: withWholeFamilies(items(in: scope)))
    }

    /// Always the displayed filename, whatever is selected elsewhere.
    func sourceFileRenamingPlanningSnapshot(
        itemID: String
    ) -> SourceOrganizationPlanningSnapshot? {
        guard case .ready = phase else { return nil }
        flushPendingFilter()
        guard let target = items.first(where: { $0.id == itemID }) else { return nil }
        return planningSnapshot(of: withWholeFamilies([target]))
    }

    private func planningSnapshot(of selectedItems: [PhotoItem]) -> SourceOrganizationPlanningSnapshot? {
        guard let sourceFolder else { return nil }
        return SourceOrganizationPlanningSnapshot(
            sourceFolder: sourceFolder,
            selectedItems: selectedItems,
            familyContextItems: items,
            pairedFiles: rawJPEGPairs.map {
                SourceOrganizationPairedFiles(rawFileID: $0.raw.id, jpegFileID: $0.jpeg.id)
            },
            knownOriginFolderPathBytesByFileID: organizationOriginFolderPathBytesByFileID
        )
    }

    /// A rename takes the whole RAW+JPEG family, even when filtering or the review
    /// mode shows one member.
    private func withWholeFamilies(_ scopedItems: [PhotoItem]) -> [PhotoItem] {
        var itemIDs = Set(scopedItems.map(\.id))
        let fileIDs = Set(scopedItems.flatMap(\.individualFiles).map(\.id))
        for pair in rawJPEGPairs where fileIDs.contains(pair.raw.id) || fileIDs.contains(pair.jpeg.id) {
            for file in [pair.raw, pair.jpeg] {
                if let index = itemIndexByFileID[file.id], items.indices.contains(index) { itemIDs.insert(items[index].id) }
            }
        }
        return items.filter { itemIDs.contains($0.id) }
    }

    func startSourceOrganization(_ plan: SourceOrganizationPlan) {
        guard plan.changeKind == .organization else { return }
        startSourceFileChange(plan)
    }

    func startSourceRename(
        _ plan: SourceOrganizationPlan,
        presentsSheet: Bool = true
    ) {
        guard plan.changeKind == .rename else { return }
        startSourceFileChange(plan, presentsSheet: presentsSheet)
    }

    private func startSourceFileChange(
        _ plan: SourceOrganizationPlan,
        presentsSheet: Bool = true
    ) {
        guard canOrganizeSource,
              plan.canExecute,
              let folder = sourceFolder,
              folder.standardizedFileURL
                == plan.sourceFolder.standardizedFileURL else { return }

        if plan.changeKind == .organization {
            var capturedNewOrigin = false
            for (fileID, origin) in plan.originFolderPathBytesByFileID {
                if organizationOriginFolderPathBytesByFileID[fileID] == nil {
                    organizationOriginFolderPathBytesByFileID[fileID] = origin
                    capturedNewOrigin = true
                }
            }
            if capturedNewOrigin { markSessionChanged() }
        }

        // Organize always runs from its sheet; Rename also from Info's pencil.
        let origin: ProgressFlow.Origin = plan.changeKind == .organization || presentsSheet ? .sheet : .pencil
        let generation = claimSourceFileChange(plan.changeKind)
        // The sheet's actions wait for the save (no Cancel or Escape midway).
        isSourceChangeSaving = origin == .sheet

        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.persistCurrentSessionIfNeededBeforeDiscard()
            if self.organizationGeneration == generation { self.isSourceChangeSaving = false }
            guard self.organizationGeneration == generation,
                  self.isChangingSourceFiles else { return }
            // A failed save stays in the setup sheet.
            guard self.currentSessionIsDurable else {
                self.activeFileOperation = nil
                self.organizationError = plan.changeKind == .rename
                    ? L10n.text("Louppe could not save the current ratings safely. Retry Saving before renaming files.")
                    : L10n.text("Louppe could not save the current ratings safely. Retry Saving before organizing the source folder.")
                return
            }
            self.beginProgressFlow(ProgressFlow.Kind(plan.changeKind), origin: origin)
            self.organizationProgress = SourceOrganizationProgress(
                action: .organizing,
                done: 0,
                total: plan.workerPlan.totalFiles
            )
            if origin == .sheet {
                if plan.changeKind == .organization { self.isOrganizePresented = false } else { self.isRenamePresented = false }
            }
            let reporter = self.sourceChangeReporter(.organizing, generation: generation)
            #if LOUPPE_TEST_SEAMS
            // A worker that reports in the handoff's own turn.
            if let result = self.sourceOrganizationResultForTesting {
                return self.finishSourceOrganization(result, plan: plan, generation: generation, origin: origin)
            }
            #endif
            let journalDirectory = self.operationJournalDirectory
            let task = Task.detached(priority: .userInitiated) {
                SourceOrganizationWorker.organize(
                    plan,
                    journalDirectory: journalDirectory,
                    progress: reporter
                )
            }
            let result = await task.value
            self.finishSourceOrganization(result, plan: plan, generation: generation, origin: origin)
        }
    }

    /// Claims the window for a Rename, an Organize or the undo of one.
    private func claimSourceFileChange(_ kind: SourceFileChangeKind) -> UInt64 {
        organizationGeneration &+= 1
        sourceOperationProblem = nil
        organizationError = nil
        #if LOUPPE_TEST_SEAMS
        lastSourceOperationOutcomeForTesting = nil
        #endif
        videoPlayback.stop()
        activeFileOperation = kind == .rename ? .renameSource : .organizeSource
        return organizationGeneration
    }

    private func sourceChangeReporter(
        _ action: SourceOrganizationProgress.Action, generation: UInt64
    ) -> SourceOrganizationWorker.Progress {
        { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, self.organizationGeneration == generation, self.isChangingSourceFiles else { return }
                self.organizationProgress = SourceOrganizationProgress(action: action, done: done, total: total)
            }
        }
    }

    /// False when a newer change or a recovery took over. Recovery, a result sheet
    /// or the status panel follows in this same turn, so the window stays locked.
    private func settleSourceFileChange(
        _ result: SourceOrganizationResult, outcome: SourceOrganizationOutcome, kind: SourceFileChangeKind,
        origin: ProgressFlow.Origin, generation: UInt64, interruption: @autoclosure () -> String
    ) -> Bool {
        endProgressFlow()
        guard organizationGeneration == generation, isChangingSourceFiles else { return false }
        activeFileOperation = nil
        organizationProgress = nil
        guard result.requiresRecovery else { return true }
        organizationError = result.failureMessage ?? interruption()
        operationRecoveryCause = organizationError
        beginInterruptedOperationRecovery(rescanOnSuccess: true)
        presentSourceOperationResult(outcome, kind: kind, origin: origin)
        return false
    }

    private func finishSourceOrganization(
        _ result: SourceOrganizationResult,
        plan: SourceOrganizationPlan,
        generation: UInt64,
        origin: ProgressFlow.Origin
    ) {
        let outcome = SourceOrganizationOutcome(
            movedFiles: result.movedFiles,
            failedItems: result.failedItems,
            message: result.failureMessage,
            wasUndo: false,
            undoRecordID: result.undoRecord?.id
        )
        guard settleSourceFileChange(
            result, outcome: outcome, kind: plan.changeKind, origin: origin, generation: generation,
            interruption: plan.changeKind == .rename
                ? L10n.text("The interrupted rename needs recovery before another file operation.")
                : L10n.text("The interrupted organization needs recovery before another file operation.")
        ) else { return }
        defer { presentSourceOperationResult(outcome, kind: plan.changeKind, origin: origin) }
        guard !result.movedItemIDs.isEmpty,
              let folder = sourceFolder else {
            if result.failedItems > 0 {
                organizationError = result.failureMessage
                    ?? (plan.changeKind == .rename
                        ? L10n.text("Some items could not be renamed and kept their previous names.")
                        : L10n.text("Some items could not be organized and stayed in their original folders."))
            }
            return
        }

        let movedItemIDs = Set(result.movedItemIDs)
        func destination(of id: String) -> String {
            movedItemIDs.contains(id) ? plan.destinationItemIDBySourceItemID[id] ?? id : id
        }
        nextScanResumeIdentityOverride = ScanResumeIdentity(
            folder: folder.standardizedFileURL,
            currentItemID: currentItemID.map(destination),
            selectedItemIDs: Set(selectionState.itemIDs.map(destination))
        )
        deferredOrganizationUndo = result.undoRecord
        scanAgain(folder)
    }

    /// A clean result shows in the status panel, one with problems in its own sheet
    /// after any recovery. Info's pencil reports its error in place.
    private func presentSourceOperationResult(_ outcome: SourceOrganizationOutcome, kind: SourceFileChangeKind,
                                              origin: ProgressFlow.Origin) {
        #if LOUPPE_TEST_SEAMS
        lastSourceOperationOutcomeForTesting = outcome
        #endif
        guard origin != .pencil else { return }
        if let notice = SourceOperationNotice(kind: kind, outcome: outcome, error: organizationError) {
            recordFinishedJob(.sourceOperation(outcome))
            publishStatusNotice(.sourceOperation(notice))
        } else {
            sourceOperationProblem = SourceOperationProblem(kind: kind, outcome: outcome)
        }
    }

    /// Repeats the restore if its step is still next; it saves again first.
    func retrySourceRestore() {
        guard let failure = sourceRestoreSaveFailure else { return }
        sourceRestoreSaveFailure = nil
        guard isNextUndo(recordID: failure.recordID) else { return }
        undo()
    }

    func dismissSourceRestoreSaveFailure() { sourceRestoreSaveFailure = nil }

    /// Undoes exactly that change, and nothing if another step is next.
    func undoSourceChange(recordID: UUID?) {
        guard isNextUndo(recordID: recordID), canUndo else { return }
        undo()
    }

    func isNextUndo(of notice: SourceOperationNotice) -> Bool {
        isNextUndo(recordID: notice.undoRecordID)
    }

    /// Whether ⌘Z would undo exactly this Rename/Organize change.
    func isNextUndo(recordID: UUID?) -> Bool {
        _ = reviewStateRevision
        guard let recordID else { return false }
        #if LOUPPE_TEST_SEAMS
        if treatsNoticeAsNextUndoForTesting { return true }
        #endif
        guard case .organization(let record)? = undoHistory.steps.last else { return false }
        return record.id == recordID
    }

    func undoSourceOrganization(
        _ record: SourceOrganizationUndoRecord
    ) {
        guard !isNewFileOperationBlocked,
              let folder = sourceFolder,
              folder.standardizedFileURL
                == record.sourceFolder.standardizedFileURL else { return }
        sourceRestoreSaveFailure = nil
        let generation = claimSourceFileChange(record.changeKind)
        let reporter = sourceChangeReporter(.restoring, generation: generation)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // The restore reloads decisions from the sidecar, so an unsaved decision
            // Undo would come back as the old value.
            _ = await self.persistCurrentSessionIfNeededBeforeDiscard()
            guard self.organizationGeneration == generation,
                  self.isChangingSourceFiles else { return }
            guard self.currentSessionIsDurable else {
                // Nothing moved: the step stays next for ⌘Z.
                self.activeFileOperation = nil
                self.undoHistory.push(.organization(record))
                self.sourceRestoreSaveFailure = SourceRestoreSaveFailure(kind: record.changeKind, recordID: record.id)
                return
            }
            self.beginProgressFlow(ProgressFlow.Kind(record.changeKind), origin: .undo)
            self.organizationProgress = SourceOrganizationProgress(
                action: .restoring,
                done: 0,
                total: record.reversePlan.totalFiles
            )
            let currentItems = self.items
            let journalDirectory = self.operationJournalDirectory
            let resumeIdentity = ScanResumeIdentity(
                folder: folder.standardizedFileURL,
                currentItemID: self.currentItemID.map {
                    record.sourceItemIDByDestinationItemID[$0] ?? $0
                },
                selectedItemIDs: Set(self.selectionState.itemIDs.map {
                    record.sourceItemIDByDestinationItemID[$0] ?? $0
                })
            )
            Task.detached(priority: .userInitiated) { [weak self] in
                let result = SourceOrganizationWorker.undo(
                    record,
                    currentItems: currentItems,
                    journalDirectory: journalDirectory,
                    progress: reporter
                )
                await self?.finishUndoSourceOrganization(
                    result,
                    record: record,
                    resumeIdentity: resumeIdentity,
                    generation: generation
                )
            }
        }
    }

    private func finishUndoSourceOrganization(
        _ result: SourceOrganizationResult,
        record: SourceOrganizationUndoRecord,
        resumeIdentity: ScanResumeIdentity,
        generation: UInt64
    ) {
        let outcome = SourceOrganizationOutcome(
            movedFiles: result.movedFiles,
            failedItems: result.failedItems,
            message: result.failureMessage,
            wasUndo: true
        )
        guard settleSourceFileChange(
            result, outcome: outcome, kind: record.changeKind, origin: .undo, generation: generation,
            interruption: L10n.text("The interrupted restore needs recovery before another file operation.")
        ) else { return }
        defer { presentSourceOperationResult(outcome, kind: record.changeKind, origin: .undo) }
        guard result.movedFiles > 0, let folder = sourceFolder else {
            organizationError = result.failureMessage
                ?? (record.changeKind == .rename
                    ? L10n.text("The previous filenames could not be restored.")
                    : L10n.text("The previous folder layout could not be restored."))
            return
        }
        // Persistence follows each file back to its previous ID, so a normal scan
        // of the same folder is enough.
        nextScanResumeIdentityOverride = resumeIdentity
        scanAgain(folder)
    }
}
