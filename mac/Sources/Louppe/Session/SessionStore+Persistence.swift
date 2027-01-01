import Foundation

/// Saving the session.
extension SessionStore {
    var canRetryPersistence: Bool {
        let hasLiveSession: Bool
        if sourceFolder != nil,
           persistenceAccess != nil,
           case .ready = phase,
           !isLegacySessionMigrationConfirmationPresented {
            hasLiveSession = true
        } else {
            hasLiveSession = false
        }
        return persistenceWarning != nil
            && !persistenceRejectedInvalidSnapshot
            && activePersistenceSaveCount == 0
            && (hasLiveSession || retrySaveRequest != nil)
    }
    var hasDeferredPersistenceSave: Bool {
        saveRequestedWhilePersistenceBusy
    }

    /// A completed older write must never make a newer decision look saved.
    var sessionSaveStatus: String {
        if isLegacySessionMigrationConfirmationPresented { return L10n.text("Not saved") }
        if persistenceWarning != nil {
            if sessionChangeGeneration == 0 { return L10n.text("Check saving") }
            return currentSessionIsDurable ? L10n.text("Saved · see notice") : L10n.text("Not saved")
        }
        if activePersistenceSaveCount > 0 { return L10n.text("Saving…") }
        if sessionChangeGeneration == 0 { return L10n.text("Saved") }
        return currentSessionIsDurable ? L10n.text("Saved") : L10n.text("Saving…")
    }

    func markSessionChanged() {
        if sessionChangeGeneration < UInt64.max {
            sessionChangeGeneration += 1
        }
        // A sidecar-repair warning describes the previous generation. The
        // scheduled save warns again only if the newer snapshot fails.
        if retrySaveIsOptionalSidecarRepair {
            persistenceWarning = nil
        }
    }

    func scheduleSave(markChanged: Bool = true) {
        if markChanged { markSessionChanged() }
        startSessionContentChecks()
        saveDebounce?.cancel()
        foregroundDeferredSaveTask?.cancel()
        foregroundDeferredSaveTask = nil
        saveTrailingGeneration &+= 1
        let trailingGeneration = saveTrailingGeneration
        let trailingWork = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.saveTrailingGeneration == trailingGeneration,
                      self.saveDebounce != nil else { return }
                self.foregroundDeferredSaveTask = Task { @MainActor [weak self] in
                    guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                          !Task.isCancelled, let self,
                          self.saveTrailingGeneration == trailingGeneration,
                          self.saveDebounce != nil else { return }
                    self.foregroundDeferredSaveTask = nil
                    self.performScheduledSave()
                }
            }
        }
        saveDebounce = trailingWork
        DispatchQueue.main.asyncAfter(
            deadline: .now() + saveTrailingDelay,
            execute: trailingWork
        )

        // The trailing save alone could wait forever while someone marks without
        // a pause, so each dirty cycle also has one fixed deadline.
        if saveDeadline == nil {
            saveCycleGeneration &+= 1
            let cycleGeneration = saveCycleGeneration
            let deadlineWork = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self,
                          self.saveCycleGeneration == cycleGeneration,
                          self.saveDeadline != nil else { return }
                    self.performScheduledSave()
                }
            }
            saveDeadline = deadlineWork
            DispatchQueue.main.asyncAfter(
                deadline: .now() + saveMaximumDelay,
                execute: deadlineWork
            )
        }
    }

    /// While culling, the next mark's save usually follows within seconds and can
    /// carry these fingerprints instead of a second sidecar write.
    func scheduleContentCheckpoint() {
        contentCheckpointPending = true
        guard saveDebounce == nil, !saveRequestedWhilePersistenceBusy,
              contentCheckpointWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.contentCheckpointWork = nil
            // A transition's barrier flushes the pending fingerprints itself.
            guard self.contentCheckpointPending, !self.isSessionTransitioning,
                  !self.isPreparingForTermination else { return }
            self.scheduleSave(markChanged: false)
        }
        contentCheckpointWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + contentCheckpointDelay, execute: work)
    }

    func cancelContentCheckpoint() {
        contentCheckpointWork?.cancel()
        contentCheckpointWork = nil
        contentCheckpointPending = false
    }

    func cancelScheduledSave() {
        foregroundDeferredSaveTask?.cancel()
        foregroundDeferredSaveTask = nil
        saveDebounce?.cancel()
        saveDeadline?.cancel()
        saveDebounce = nil
        saveDeadline = nil
        saveTrailingGeneration &+= 1
        saveCycleGeneration &+= 1
    }

    private func performScheduledSave() {
        cancelScheduledSave()
        guard activePersistenceSaveCount == 0 else {
            // Remember only that a newer snapshot is needed. When slow storage
            // finishes, one fresh capture replaces a queue of old ones.
            saveRequestedWhilePersistenceBusy = true
            return
        }
        saveSession()
    }

    func saveSession() {
        cancelScheduledSave()
        guard let request = makeSaveRequest() else { return }
        saveRequestedWhilePersistenceBusy = false
        enqueuePersistenceSave(request)
    }

    /// AppKit's asynchronous termination waits for this. A running checkpoint is
    /// always awaited; a clean session starts no new write.
    func saveSessionForTermination() async -> SessionPersistence.SaveResult? {
        await pinnedFolderPreparation.cancelAndWait()
        // Quitting on the legacy question equals Close Folder: write nothing.
        guard !isLegacySessionMigrationConfirmationPresented else {
            return nil
        }
        return await persistCurrentSessionIfNeededBeforeDiscard()
    }

    /// The barrier of Close, Open, Rescan and Quit. The caller first raises
    /// `isSessionTransitioning` or `isPreparingForTermination`, so nothing can
    /// change after the generation checked here.
    func persistCurrentSessionIfNeededBeforeDiscard() async
        -> SessionPersistence.SaveResult? {
        cancelScheduledSave()
        capturePinnedPosition()
        await pinnedPositions.flush()
        await flushArchiveNavigation()

        // A checkpoint in flight may hold the complete session. Deciding before it
        // ends would repeat slow work, or report a failure after an identical
        // snapshot was secured.
        var awaitedResult: SessionPersistence.SaveResult?
        if activePersistenceSaveCount > 0,
           let task = pendingPersistenceTask {
            // From here this transition owns the final save; the completion
            // observer must not start a third one.
            saveRequestedWhilePersistenceBusy = false
#if LOUPPE_TEST_SEAMS
            onAwaitingPersistenceCheckpointForTesting?()
#endif
            let outcome = await task.value
            applyPersistenceResult(outcome.result, request: outcome.request)
            awaitedResult = outcome.result
        }

        if persistenceRejectedInvalidSnapshot {
            return .rejectedInvalidSnapshot
        }

        if currentSessionIsDurable {
            // Still write fingerprints proven since the last snapshot. Their
            // failure never blocks the transition.
            if contentCheckpointPending || contentResultsNeedCheckpoint, let request = makeSaveRequest() {
                let outcome = await enqueuePersistenceSave(request).value
                applyPersistenceResult(outcome.result, request: outcome.request)
                if outcome.result.canDiscardInMemoryState { return outcome.result }
            }
            return awaitedResult?.canDiscardInMemoryState == true
                ? awaitedResult
                : nil
        }

        if let request = makeSaveRequest() {
            let outcome = await enqueuePersistenceSave(request).value
            applyPersistenceResult(outcome.result, request: outcome.request)
            return outcome.result
        }

        if let awaitedResult {
            if awaitedResult.canDiscardInMemoryState
                || awaitedResult == .rejectedInvalidSnapshot {
                return awaitedResult
            }
        }

        if let request = retrySaveRequest,
           !retrySaveIsOptionalSidecarRepair {
            let retry = refreshedSaveRequest(from: request)
            let outcome = await enqueuePersistenceSave(retry).value
            applyPersistenceResult(outcome.result, request: outcome.request)
            return outcome.result
        }
        return nil
    }

    /// AppKit stays interactive during `.terminateLater`. Raise this before the
    /// final snapshot, so that no mark arrives after it.
    func beginTerminationPreparation() {
        capturePinnedPosition()
        photosOpeningTask?.cancel()
        qualityCues.pause()
        pauseSessionContentChecks()
        isPreparingForTermination = true
        neighbourPrefetch.cancel()
        cancelMetadataIndexCommits()
        pinnedFolderPreparation.cancel()
    }

    /// For a Quit the photographer cancels after a failed save.
    func cancelTerminationPreparation() {
        isPreparingForTermination = false
        prefetchAroundCurrent()
        qualityCues.start()
        startSessionContentChecks()
        if case .welcome = phase { pinnedFolderPreparation.welcomeDidAppear() }
    }

    /// The newest live snapshot, or the one kept after a failed Close Folder.
    func retryPersistence() {
        guard canRetryPersistence else { return }
        cancelScheduledSave()
        if let request = makeSaveRequest() {
            enqueuePersistenceSave(request)
        } else if let request = retrySaveRequest {
            enqueuePersistenceSave(refreshedSaveRequest(from: request))
        }
    }

    struct SaveRequest: Sendable {
        let folder: URL
        let capture: SessionSnapshotCapture
        var sequence: UInt64
        let access: SessionPersistence.AccessContext
        let changeGeneration: UInt64
        let photosDecisions: [String: PhotosReviewDecision]?
    }

    struct SaveOutcome: Sendable {
        let request: SaveRequest
        let result: SessionPersistence.SaveResult
    }

    @discardableResult
    private func enqueuePersistenceSave(
        _ request: SaveRequest
    ) -> Task<SaveOutcome, Never> {
        // This snapshot is at least as fresh as the coalesced request. Leaving
        // the flag set could start an unawaited write after Open, Close or Quit
        // has passed its save barrier.
        saveRequestedWhilePersistenceBusy = false
        activePersistenceSaveCount += 1
        let task = Task.detached { [persistence, photosDecisions] in
            let result: SessionPersistence.SaveResult
            if let decisions = request.photosDecisions {
                do {
                    let saved = try await photosDecisions.save(decisions,
                        writerID: request.access.id, sequence: request.sequence)
                    result = saved ? .savedToSidecar : .superseded
                } catch {
                    result = .failed(.init(sidecar: .other, backup: .other))
                }
            } else {
                result = await persistence.save(
                    request.capture.makeSession(), for: request.folder, sequence: request.sequence, access: request.access)
            }
            return SaveOutcome(request: request, result: result)
        }
        pendingPersistenceTask = task
        Task { @MainActor [weak self] in
            let outcome = await task.value
            self?.persistenceSaveDidComplete(
                outcome.result,
                request: outcome.request
            )
        }
        return task
    }

    private func persistenceSaveDidComplete(
        _ result: SessionPersistence.SaveResult,
        request: SaveRequest
    ) {
        activePersistenceSaveCount = max(0, activePersistenceSaveCount - 1)
        if activePersistenceSaveCount == 0 {
            pendingPersistenceTask = nil
        }
        applyPersistenceResult(result, request: request)
        guard activePersistenceSaveCount == 0,
              saveRequestedWhilePersistenceBusy else { return }
        saveRequestedWhilePersistenceBusy = false
        saveSession()
    }

    private func applyPersistenceResult(
        _ result: SessionPersistence.SaveResult,
        request: SaveRequest
    ) {
        guard request.sequence >= latestReportedSaveSequence else { return }
        if let folder = sourceFolder,
           folder.standardizedFileURL != request.folder.standardizedFileURL {
            return
        }
        let appliesToLiveSession =
            persistenceGenerationAccessID == request.access.id
        let appliesToRetainedRetry = persistenceGenerationAccessID == nil
            && sourceFolder == nil
            && retrySaveRequest?.access.id == request.access.id
        guard appliesToLiveSession || appliesToRetainedRetry else { return }
        guard result != .superseded else { return }
        latestReportedSaveSequence = request.sequence
        let liveRequestWasAlreadyDurable = appliesToLiveSession
            && durableSessionChangeGeneration.map {
                $0 >= request.changeGeneration
            } == true
        let requestWasAlreadyDurable = liveRequestWasAlreadyDurable || (
            appliesToRetainedRetry && retrySaveIsOptionalSidecarRepair
        )
        let liveSessionHasNewerChanges = appliesToLiveSession
            && sessionChangeGeneration > request.changeGeneration

        switch result {
        case .savedToSidecar:
            recordDurableGeneration(for: request)
            retrySaveRequest = nil
            retrySaveIsOptionalSidecarRepair = false
        case .savedToBackup:
            recordDurableGeneration(for: request)
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = true
        case .failed, .sourceFolderChanged, .sidecarChanged:
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = requestWasAlreadyDurable
        case .rejectedInvalidSnapshot:
            retrySaveRequest = nil
            retrySaveIsOptionalSidecarRepair = false
        case .superseded:
            break
        }
        persistenceRejectedInvalidSnapshot = result == .rejectedInvalidSnapshot
        persistenceWarning = result.warning(isRepair: requestWasAlreadyDurable, hasNewerChanges: liveSessionHasNewerChanges)
    }

    private func recordDurableGeneration(for request: SaveRequest) {
        guard persistenceGenerationAccessID == request.access.id else { return }
        durableSessionChangeGeneration = max(
            durableSessionChangeGeneration ?? 0,
            request.changeGeneration
        )
    }

    var currentSessionIsDurable: Bool {
        guard let access = persistenceAccess,
              persistenceGenerationAccessID == access.id,
              let durableSessionChangeGeneration else { return false }
        return durableSessionChangeGeneration >= sessionChangeGeneration
    }

    /// The same snapshot as a newer write.
    private func refreshedSaveRequest(from request: SaveRequest) -> SaveRequest {
        saveSequence &+= 1
        var request = request
        request.sequence = saveSequence
        return request
    }

    /// Freezes only the mutable metadata. Building entries, encoding and I/O run
    /// off the main actor, and this exact generation stays for a retry.
    private func makeSaveRequest() -> SaveRequest? {
        guard let folder = sourceFolder,
              let access = persistenceAccess,
              !isLegacySessionMigrationConfirmationPresented,
              case .ready = phase else { return nil }
        let capture = SessionSnapshotCapture(
            sourcePath: folder.path,
            items: items,
            retainedEntries: retainedMissingSessionEntries,
            originPaths: organizationOriginFolderPathBytesByFileID,
            contentProofs: sessionContentProofs,
            recoveryEntries: sessionRecoveryEntries
        )
        sessionContentCapturedProofs = sessionContentProofs
        cancelContentCheckpoint()
        contentResultsNeedCheckpoint = false
        saveSequence &+= 1
        return SaveRequest(
            folder: folder,
            capture: capture,
            sequence: saveSequence,
            access: access,
            changeGeneration: sessionChangeGeneration,
            photosDecisions: photosBatch.map { batch in
                var decisions: [String: PhotosReviewDecision] = [:]
                for item in items {
                    for file in item.individualFiles {
                        if let id = batch.assetIDsByPath[file.url.path] {
                            decisions[id] = PhotosReviewDecision(file.metadataSnapshot)
                        }
                    }
                }
                return decisions
            }
        )
    }
}
