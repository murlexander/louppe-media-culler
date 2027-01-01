import Foundation

/// The legacy question, pairing changes, Rescan and Close.
extension SessionStore {
    func setRawJPEGPairingMode(_ mode: RawJPEGPairingMode) {
        guard mode != rawJPEGPairingMode,
              !isFileOperationRunning,
              !isXMPPublicationRunning else { return }
        if photosBatch?.mediaSession != nil { rawJPEGPairingMode = mode; return }
        groupedReview.invalidate(rebuildLayout: false)
        let previousMode = rawJPEGPairingMode
        pairingMetadataError = nil
        rawJPEGPairingMode = mode
        guard let folder = sourceFolder, case .ready = phase, !items.isEmpty else { return }

        flushPendingFilter()

        let sourceItems = items
        let currentFileID = items.indices.contains(currentIndex)
            ? items[currentIndex].primaryFile.id
            : nil
        let selectedFileIDs = Set(
            selectedIndices.flatMap { index in
                items.indices.contains(index)
                    ? items[index].individualFiles.map(\.id)
                    : []
            }
        )
        isSessionTransitioning = true
        isChangingRawJPEGPairingMode = true
        neighbourPrefetch.cancel()
        let requestedMode = mode
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let projection = try FolderScanner.projectPairingMode(
                    requestedMode,
                    from: sourceItems,
                    root: folder
                )
                await self?.finishPairingModeChange(
                    projection,
                    requestedMode: requestedMode,
                    folder: folder,
                    currentFileID: currentFileID,
                    selectedFileIDs: selectedFileIDs
                )
            } catch {
                await MainActor.run { [weak self] in
                    guard let self,
                          self.rawJPEGPairingMode == requestedMode,
                          self.sourceFolder == folder,
                          case .ready = self.phase else { return }
                    self.rawJPEGPairingMode = previousMode
                    self.isChangingRawJPEGPairingMode = false
                    self.isSessionTransitioning = false
                    self.prefetchAroundCurrent()
                    if !(error is CancellationError) {
                        self.pairingMetadataError = error.localizedDescription
                    }
                }
            }
        }
    }

    private func finishPairingModeChange(
        _ projection: FolderScanner.PairingProjection,
        requestedMode: RawJPEGPairingMode,
        folder: URL,
        currentFileID: String?,
        selectedFileIDs: Set<String>
    ) {
        guard rawJPEGPairingMode == requestedMode,
              sourceFolder?.standardizedFileURL == folder.standardizedFileURL,
              case .ready = phase else {
            isChangingRawJPEGPairingMode = false
            isSessionTransitioning = false
            return
        }

        // Only after enrichment succeeds: a failed split leaves the filter alone.
        var updatedFilter = filter
        updatedFilter.excludedTypes = []
        filter = updatedFilter
        clearSelection()
        items = projection.items
        emptySessionReason = nil
        rebuildDerivedData()
        let currentItemID = currentFileID.flatMap {
            projection.itemIDByFileID[$0]
        }
        restoreCurrentItem(itemID: currentItemID, fallbackIndex: currentIndex)
        applyFilterToAvailableData()
        let selectedItemIDs = Set(
            selectedFileIDs.compactMap { projection.itemIDByFileID[$0] }
        )
        restoreSelection(itemIDs: selectedItemIDs)
        prefetchAroundCurrent()
        isChangingRawJPEGPairingMode = false
        isSessionTransitioning = false
        prefetchAroundCurrent()
        saveSession()
    }

    /// Accepts the exact filename matches of a legacy snapshot and saves them bound
    /// to physical identity.
    func confirmLegacySessionMigration() {
        guard isLegacySessionMigrationConfirmationPresented,
              !leftOutFoldersBlockLegacySessionMigration,
              case .ready = phase,
              sourceFolder != nil else { return }
        legacyMigration = nil
        // Forgetting absent entries is the user's change, not maintenance.
        markSessionChanged()
        saveSession()
    }

    /// Leave the legacy sidecar and backup byte-for-byte untouched.
    func closeLegacySessionWithoutMigrating() {
        guard isLegacySessionMigrationConfirmationPresented else { return }
        legacyMigration = nil
        finishClosingSession()
    }

    /// Saves first, then scans again. Decisions come back by physical identity.
    func rescan() {
        sourceOpenRequestGeneration &+= 1
        if let batch = photosBatch {
            openPhotosBatch(page: batch.range.page, continuing: true)
            return
        }
        if let camera {
            refreshCamera(camera) { [weak self] in self?.rescanSource() }
            return
        }
        rescanSource()
    }

    /// Scans the opened folder again. A camera is listed before.
    func rescanSource() {
        if hasXMPPublicationSessionState {
            return endXMPPublication { $0.rescanSource() }
        }
        guard !isFileOperationRunning, let folder = sourceFolder else { return }
        var retiredOpening = false
        if case .scanning = phase {
            // Retire the running opening now: while this rescan awaits below,
            // its late preview or result must not pass the generation guard.
            scanTask?.cancel()
            scanGeneration &+= 1
            retiredOpening = true
        }
        isSessionTransitioning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self
                .persistCurrentSessionIfNeededBeforeDiscard()
            self.isSessionTransitioning = false
            // A retired opening has nothing to keep and must restart.
            guard result?.canDiscardInMemoryState != false || retiredOpening else { return }
            guard self.sourceFolder == folder else { return }
            self.scanAgain(folder)
        }
    }

    func closeSession() {
        sourceOpenRequestGeneration &+= 1
        if hasXMPPublicationSessionState {
            return endXMPPublication { $0.closeSession() }
        }
        guard !isFileOperationRunning else { return }
        if case .scanning = phase {
            // Nothing to save during opening. Retire its generation in this turn, so
            // that no queued preview or result can publish.
            isSessionTransitioning = false
            finishClosingSession()
            return
        }
        if isLegacySessionMigrationConfirmationPresented {
            closeLegacySessionWithoutMigrating()
            return
        }
        isSessionTransitioning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self
                .persistCurrentSessionIfNeededBeforeDiscard()
            self.isSessionTransitioning = false
            guard result?.canDiscardInMemoryState != false else { return }
            self.finishClosingSession()
        }
    }

    private func finishClosingSession() {
        sourceOpenRequestGeneration &+= 1
        // The session just warmed this pin's caches; Welcome need not repeat it.
        if let pinID = currentPinnedFolderID { pinnedFolderPreparation.noteRecentlyOpened(pinID: pinID) }
        resetSessionRecovery()
        finishXMPPublicationLifecycle()
        groupedReview.invalidate(rebuildLayout: false)
        cancelScheduledSave()
        videoPlayback.resetRememberedPositions()
        zoomMode = .fit
        photoZoomScale = 1
        showClippingWarnings = false
        showFocusPeaking = false
        actualSizeViewport.reset()
        scanTask?.cancel()
        cancelMetadataRechecks()
        scanTask = nil
        openingProgress = nil
        openingSession = nil
        openingViewportReceipts = [:]
        pinnedViewportReceipts = [:]
        resetArchiveNavigation()
        scanGeneration &+= 1
        cleanUpGeneration &+= 1
        filterDebounce?.cancel()
        filterDebounce = nil
        neighbourPrefetch.cancel()
        // Up to 384 MB of previews, 128 MB of tiles and four whole JPEG XL photos.
        ImagePipeline.shared.releaseFullImages()
        HighResolutionImagePipeline.shared.releaseSourcesAndTiles()
        scanResumeIdentity = nil
        retainedMissingSessionEntries = []
        pendingLegacySidecarRelocationAuthorization = nil
        canOpenMismatchedSessionAnyway = false
        canOpenIdentityConflictAsNewSession = false
        if retrySaveRequest == nil {
            persistenceWarning = nil
            persistenceRejectedInvalidSnapshot = false
        }
        persistenceAccess = nil
        Task { [persistence] in await persistence.releaseKeptSnapshot() }
        persistenceGenerationAccessID = nil
        durableSessionChangeGeneration = nil
        sessionChangeGeneration = 0
        legacyMigration = nil
        items = []
        emptySessionReason = nil
        resetDerivedData()
        sourceFolderAccess?.stop()
        sourceFolderAccess = nil
        videoPlayback.sourceAccess = nil
        activePinnedOpeningIdentity = nil
        sourceFolder = nil
        fileSelection = nil
        if let batch = photosBatch {
            photosBatch = nil
            Task { await self.photosLibrary.remove(batch) }
        }
        undoHistory.removeAll()
        clearSelection()
        isClearAllRatingsConfirmationPresented = false
        isClearStarsAndLabelsConfirmationPresented = false
        pendingCleanUp = nil
        dismissCleanUpError()
        pairingMetadataError = nil
        originalHandoffAlert = nil
        pendingOpenWith = nil
        currentIndex = 0
        filter = PhotoFilter()
        applyReviewDefaults()
        mapReview.reset()
        visibleIndices = []
        isFilterPresented = false
        isSortPresented = false
        isReviewStatusPresented = false
        isOrganizePresented = false
        isRenamePresented = false
        sourceRestoreSaveFailure = nil
        isActionPalettePresented = false
        actionPaletteFollowUp = nil
        phase = .welcome
    }
}
