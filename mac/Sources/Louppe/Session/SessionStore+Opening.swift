import AppKit

/// Folder requests and the scan that answers them.
extension SessionStore {
    func promptForSourceFolder(initialDirectory: URL? = nil) {
        guard !isFileOperationRunning else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialDirectory
        panel.message = L10n.text("Choose a media folder or external drive to review.")
        panel.prompt = L10n.text("Open Folder")
        if panel.runModal() == .OK, let url = panel.url {
            openFolder(url)
        }
    }

    /// External validation and bookmark resolution take their place in the request
    /// order before they have a folder.
    func beginExternalFolderRequest() -> UInt64 {
        sourceOpenRequestGeneration &+= 1
        return sourceOpenRequestGeneration
    }

    /// A URL that keeps its access to `folder` after this session closes: the
    /// open session's own grant, or a recent folder's.
    func authorizedURL(forFolder folder: URL) -> URL? {
        if sourceFolder?.standardizedFileURL.path == folder.path, photosBatch == nil {
            return sourceFolderAccess?.makeReadAuthority().authorizedURL
        }
        return recentFolders.first { $0.standardizedFileURL.path == folder.path }
    }

    /// With a `selection`, `url` is its folder and only those files open.
    func openFolder(_ url: URL, expectedPinnedIdentity: PinnedFolderIdentity? = nil,
                    selection: FileSelection? = nil) {
        sourceOpenRequestGeneration &+= 1
        pinnedFolderPreparation.cancel()
        if isRecoveringInterruptedOperations {
            deferredOpen = DeferredOpen(url: url, pinnedIdentity: expectedPinnedIdentity,
                                        selection: selection, generation: sourceOpenRequestGeneration)
            return
        }
        if hasXMPPublicationSessionState {
            return endXMPPublication { $0.openFolder(url, expectedPinnedIdentity: expectedPinnedIdentity, selection: selection) }
        }
        guard !isFileOperationRunning else { return }
        folderOpenGeneration &+= 1
        let openGeneration = folderOpenGeneration
        if let currentFolder = sourceFolder,
           case .ready = phase {
            isSessionTransitioning = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await self
                    .persistCurrentSessionIfNeededBeforeDiscard()
                guard self.folderOpenGeneration == openGeneration else { return }
                self.isSessionTransitioning = false
                guard result?.canDiscardInMemoryState != false,
                      self.sourceFolder?.standardizedFileURL
                        == currentFolder.standardizedFileURL else { return }
                self.beginOpening(url, selection: selection, expectedPinnedIdentity: expectedPinnedIdentity)
            }
            return
        }
        beginOpening(url, selection: selection, expectedPinnedIdentity: expectedPinnedIdentity)
    }

    /// Metadata (XMP) ends first, then the request runs again.
    func endXMPPublication(then repeatRequest: @escaping @MainActor (SessionStore) -> Void) {
        guard !isSessionTransitioning, activeFileOperation == nil, !isPreparingForTermination else { return }
        isSessionTransitioning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.cancelAndAwaitXMPPublication()
            self.isExportPresented = false
            self.isSessionTransitioning = false
            repeatRequest(self)
        }
    }

    var canOpenWholeFolder: Bool { fileSelection != nil && sourceFolder != nil && !isFileOperationRunning }

    /// Everything in the folder of the open files, with the access they have.
    func openWholeFolder() {
        guard canOpenWholeFolder, let folder = fileSelection?.folder else { return }
        openFolder(authorizedURL(forFolder: folder) ?? folder)
    }

    /// Other files of the same folder are a new review: the previous filter
    /// or position must not hide or skip any of them.
    private func beginOpening(_ url: URL, selection: FileSelection?, expectedPinnedIdentity: PinnedFolderIdentity?) {
        let changesFiles = fileSelection != selection
        fileSelection = selection
        beginOpeningFolder(url, expectedPinnedIdentity: expectedPinnedIdentity, changesFiles: changesFiles)
    }

    func beginOpeningFolder(
        _ url: URL,
        preservesReviewPreferences: Bool = false,
        expectedPinnedIdentity: PinnedFolderIdentity? = nil,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization? = nil,
        replaceSavedSession: Bool = false,
        changesFiles: Bool = false
    ) {
        sourceOpenRequestGeneration &+= 1
        activePinnedOpeningIdentity = expectedPinnedIdentity
        let standardizedURL = url.standardizedFileURL
        if sourceFolder?.standardizedFileURL != standardizedURL { retireSessionSheets() }
        if let batch = photosBatch, batch.folder.standardizedFileURL != standardizedURL {
            photosBatch = nil
            Task { await self.photosLibrary.remove(batch) }
        }
        if photosBatch != nil || fileSelection?.folder.path != standardizedURL.path { fileSelection = nil }
        // A new bookmark or picker URL may renew access at the same path, so never
        // compare grants by path.
        let nextAccess = SecurityScopedFolderAccess(url: url, resourceAccess: sourceResourceAccess)
        sourceFolderAccess?.stop()
        sourceFolderAccess = nextAccess
        videoPlayback.sourceAccess = nextAccess.makeReadAuthority()
        #if APP_STORE
        // The sandbox can't repair a journal before access to its folder is granted.
        if !isRecoveringInterruptedOperations,
           !recoveryNeedsAttention,
           FileOperationJournal.hasPendingOperations(
            directory: operationJournalDirectory
           ) {
            deferredOpen = DeferredOpen(url: url, pinnedIdentity: expectedPinnedIdentity,
                                        selection: fileSelection, generation: sourceOpenRequestGeneration)
            beginInterruptedOperationRecovery()
            return
        }
        #endif
        resetSessionRecovery()
        cancelScheduledSave()
        persistenceGenerationAccessID = nil
        durableSessionChangeGeneration = nil
        sessionChangeGeneration = 0
        legacyMigration = nil
        pendingLegacySidecarRelocationAuthorization = nil
        canOpenMismatchedSessionAnyway = false
        canOpenIdentityConflictAsNewSession = false
        videoPlayback.resetRememberedPositions()
        let isSameFolder = !changesFiles
            && sourceFolder?.standardizedFileURL == standardizedURL
        let navigationResume = isSameFolder ? currentArchiveMemory() : nil
        let navigationResumeRoot = isSameFolder ? archiveNavigationRootIdentity : nil
        if !isSameFolder {
            actualSizeViewport.reset()
            photoZoomScale = 1
            showClippingWarnings = false
            showFocusPeaking = false
        }
        let preservesCurrentFilter = isSameFolder && !items.isEmpty
        if let override = nextScanResumeIdentityOverride,
            override.folder == standardizedURL {
            scanResumeIdentity = override
            nextScanResumeIdentityOverride = nil
        } else if preservesCurrentFilter {
            nextScanResumeIdentityOverride = nil
            scanResumeIdentity = ScanResumeIdentity(
                folder: standardizedURL,
                currentItemID: currentItemID,
                selectedItemIDs: selectionState.itemIDs
            )
        } else {
            nextScanResumeIdentityOverride = nil
            scanResumeIdentity = nil
        }
        // Every scan gets a new access, and a retained Retry belongs to the old one:
        // its result could no longer be applied.
        persistenceWarning = nil
        persistenceRejectedInvalidSnapshot = false
        retrySaveRequest = nil
        retrySaveIsOptionalSidecarRepair = false
        persistenceAccess = nil
        if !isSameFolder {
            retainedMissingSessionEntries = []
            organizationOriginFolderPathBytesByFileID = [:]
            deferredOrganizationUndo = nil
        }
        groupedReview.invalidate(rebuildLayout: false)
        scanTask?.cancel()
        cancelMetadataRechecks()
        scanGeneration &+= 1
        let generation = scanGeneration
        cleanUpGeneration &+= 1
        sourceFolder = standardizedURL
        scanError = nil
        pairingMetadataError = nil
        originalHandoffAlert = nil
        pendingOpenWith = nil
        phase = .scanning(found: 0)
        openingProgress = SessionOpeningProgress(stage: .folderIdentity, completed: 0, total: nil)
        openingMetrics = nil
        openingSession = nil
        openingViewportReceipts = [:]
        pinnedViewportReceipts = [:]
        // Cleared in the same turn as `items`: stale indices crash the first view
        // that renders.
        visibleIndices = []
        filterDebounce?.cancel()
        filterDebounce = nil
        neighbourPrefetch.cancel()
        clearSelection()
        items = []
        emptySessionReason = nil
        mapReview.locationCheck = .settled
        missedLocationIDs = []
        resetDerivedData()
        if !preservesCurrentFilter {
            filter = PhotoFilter()
            mapReview.reset()
            if !preservesReviewPreferences { applyReviewDefaults() }
        }
        undoHistory.removeAll()
        isClearAllRatingsConfirmationPresented = false
        isClearStarsAndLabelsConfirmationPresented = false
        pendingCleanUp = nil
        // Captured before this open can evict an older ancestor from recents.
        let nestedSessions = photosBatch == nil && !replaceSavedSession
            ? nestedSessionEnvironment(recents: SecurityScopedFolderBookmarks.nestedSessionGrants(from: reviewDefaults))
            : nil
        // A recent folder would open everything in it, not these files.
        if photosBatch == nil, camera == nil, fileSelection == nil { recents.add(url) }
        let pairingMode = rawJPEGPairingMode
        let openingSort = sort
        let groupsOpening = isGroupingEnabled
        let openingViewMode = viewMode
        let openingHooks = openingWorkerHooksForTesting
        let readAuthority = sourceFolderAccess?.makeReadAuthority()
        // A rescan's filter and selection may depend on metadata still pending, so
        // it shows no preview.
        let allowsOpeningPreview = !preservesCurrentFilter && scanResumeIdentity == nil && photosBatch == nil
        let openingPhotosBatch = photosBatch
        let openingSelection = fileSelection

        // Discovery starts after the cancelled preparation exits, or after a short
        // bound if one read is slow.
        let preparationExit = pinnedFolderPreparation.cancel()
        // A cancelled worker may outlive this folder, so it has its own scope.
        let workerAccess = sourceFolderAccess?.makeIndependentAccess()
        let recorder = SessionOpeningRecorder()
        let metadataBuffer = SessionOpeningMetadataBuffer()
        let metadataInterest = OpeningMetadataInterest()
        let pins = pinnedFolders
        let navigationPersistence = archiveNavigationPersistence
        let progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                guard let self, self.scanGeneration == generation,
                      self.sourceFolder == standardizedURL,
                      case .scanning = self.phase else { return }
                metadataInterest.setCurrentPhysicalFileID(self.openingSession?.currentItem?.primaryFile.id)
                let metadata = metadataBuffer.take()
                if !metadata.isEmpty { self.openingSession?.applyMetadata(metadata) }
                if let progress = recorder.takeProgress() {
                    self.openingProgress = progress
                    if progress.stage == .discovery {
                        self.phase = .scanning(found: progress.completed)
                    }
                }
            }
        }
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                progressTask.cancel()
                Task { @MainActor in workerAccess?.stop() }
            }
            guard let self else { return }
            if let preparationExit {
                await PinnedFolderPreparation.awaitExit(preparationExit, timeout: .milliseconds(250))
            }
            do {
                let result = try await SessionOpeningWorker.prepare(
                    folder: standardizedURL, pairingMode: pairingMode,
                    expectedPinnedIdentity: expectedPinnedIdentity,
                    persistence: self.persistence, sort: openingSort, isGroupingEnabled: groupsOpening,
                    legacySidecarRelocationAuthorization: legacySidecarRelocationAuthorization,
                    replaceSavedSession: replaceSavedSession, recorder: recorder,
                    allowsPreview: allowsOpeningPreview,
                    photosBatch: openingPhotosBatch, selection: openingSelection,
                    preview: { snapshot in
                        // Folder memory is optional: a failed read or an empty scope shows All Media.
                        let memory = if openingSelection == nil, let root = snapshot.rootIdentity {
                            try? await navigationPersistence.load(for: PinnedFolderIdentity(source: root))
                        } else { ArchiveNavigationMemory?.none }
                        var shown = snapshot
                        var scope: OpeningArchiveScope?
                        // The root path may have been replaced while the memory read
                        // waited; paths below it then name another tree.
                        if let memory, snapshot.rootIdentity?.matches(folder: standardizedURL) == true,
                           let verified = OpeningArchiveScope.verified(memory: memory,
                            root: standardizedURL, isCancelled: { Task.isCancelled }) {
                            let members = snapshot.items.filter(verified.contains)
                            if !members.isEmpty {
                                shown = OpeningSessionSnapshot(items: members, isCached: snapshot.isCached,
                                                               rootIdentity: snapshot.rootIdentity)
                                scope = verified
                            }
                        }
                        // Only a visual starting point: Ready restores it again against fresh
                        // files, folder memory first, then the pin's position. A cached identity
                        // can predate a change, so a cached file also needs a live lstat.
                        func shownAnchor(_ id: String) -> PinnedFolderFileAnchor? {
                            guard let file = shown.items.lazy.flatMap(\.individualFiles).first(where: { $0.id == id }),
                                  let identity = file.scannedIdentity else { return nil }
                            let anchor = PinnedFolderFileAnchor(physicalFileID: id, identity: identity)
                            guard shown.isCached else { return anchor }
                            guard let live = try? FileOperationJournal.captureIdentity(
                                    at: file.url, volumes: FileOperationJournal.VolumeLookup()),
                                  anchor.matches(.init(physicalFileID: id, identity: live)) else { return nil }
                            return anchor
                        }
                        var remembered: [PinnedFolderRestoredPosition] = []
                        if let root = snapshot.rootIdentity.map(PinnedFolderIdentity.init(source:)) {
                            func restore(_ saved: PinnedFolderPosition?) {
                                if let restored = saved?.restored(for: root, expectedFolder: root,
                                    candidates: saved?.anchorIDs.compactMap(shownAnchor) ?? []) { remembered.append(restored) }
                            }
                            restore(memory?.position(for: scope?.folderID ?? ""))
                            // Only a pin's own opening asks for its saved position.
                            if remembered.isEmpty, expectedPinnedIdentity != nil {
                                restore(await pins.position(for: root))
                            }
                        }
                        let initialID = remembered.lazy.compactMap(\.currentPhysicalFileID).first
                        let viewports = [
                            OpeningViewportSurface.browser: remembered.lazy.compactMap(\.browser).first,
                            .grid: remembered.lazy.compactMap(\.grid).first
                        ].compactMapValues { $0 }
                        await MainActor.run {
                            guard !Task.isCancelled,
                                  self.scanGeneration == generation,
                                  self.sourceFolder == standardizedURL,
                                  case .scanning = self.phase else { return }
                            self.openingSession = OpeningSessionState(
                                snapshot: shown, viewMode: openingViewMode,
                                sourceAccess: readAuthority, initialPhysicalFileID: initialID,
                                initialViewports: viewports, scope: scope
                            )
                        }
                    }, metadataReady: { metadataBuffer.append($0) },
                    metadataInterest: metadataInterest, nestedSessions: nestedSessions, leavesFinalBarrier: true, hooks: openingHooks
                )
                try Task.checkCancellation()
                var rememberedPosition: PinnedFolderRestoredPosition?
                if openingPhotosBatch == nil, openingSelection == nil, let sourceIdentity = result.persistenceResult.access?.folderIdentity {
                    let identity = PinnedFolderIdentity(source: sourceIdentity)
                    if let position = await pins.position(for: identity) {
                        let candidates = result.restoration.items.flatMap { item in
                            item.individualFiles.compactMap { file in
                                file.scannedIdentity.map { PinnedFolderFileAnchor(physicalFileID: file.id, identity: $0) }
                            }
                        }
                        rememberedPosition = position.restored(for: identity, expectedFolder: identity, candidates: candidates)
                    }
                }
                let restoredPosition = rememberedPosition
                var restoredNavigation: ArchiveNavigationMemory?
                var navigationWarning: String?
                if openingSelection == nil, let identity = result.persistenceResult.access?.folderIdentity,
                   let index = result.folderIndex {
                    do {
                        let root = PinnedFolderIdentity(source: identity)
                        if navigationResumeRoot == root, let navigationResume {
                            restoredNavigation = navigationResume.reconciled(with: index)
                        } else {
                            restoredNavigation = try await self.archiveNavigationPersistence.load(for: root)?.reconciled(with: index)
                        }
                    } catch {
                        navigationWarning = error.localizedDescription
                    }
                }
                let navigation = restoredNavigation
                let navigationError = navigationWarning
                openingHooks.didLoadOpeningStateForTesting?()
                try Task.checkCancellation()
                // The one complete check comes last, so a file replaced before it can't
                // reach Ready with its predecessor's identity or decision.
                if let finalBarrier = result.finalBarrier {
                    let barrierCancelled = CancelFlag()
                    try await withTaskCancellationHandler {
                        try recorder.measure(.finalIdentityValidation) {
                            try finalBarrier({ barrierCancelled.isSet })
                        }
                    } onCancel: {
                        barrierCancelled.set()
                    }
                    try Task.checkCancellation()
                }
                await MainActor.run {
                    guard !Task.isCancelled,
                          self.scanGeneration == generation,
                          self.sourceFolder == standardizedURL else { return }
                    self.scanTask = nil
                    recorder.measure(.mainPublication) {
                        self.finishScan(
                            url: standardizedURL, generation: generation, recorder: recorder,
                            restoration: result.restoration, physicalPairs: result.physicalPairs,
                            facets: result.facets,
                            openingIndex: result.preparedIndex, openingSort: result.preparedSort,
                            persistenceResult: result.persistenceResult,
                            rememberedPosition: restoredPosition,
                            archiveFolderIndex: result.folderIndex,
                            archiveNavigation: navigation,
                            archiveNavigationWarning: navigationError,
                            leftOut: result.leftOut,
                            legacySidecarRelocationAuthorization:
                                legacySidecarRelocationAuthorization,
                            replaceSavedSession: replaceSavedSession
                        )
                    }
                    self.openingProgress = nil
                    self.openingMetrics = recorder.snapshot()
                    if case .ready = self.phase {
                        recorder.logReadiness()
                        if let commit = result.metadataCommit { self.startMetadataIndexCommit(commit) }
                        recorder.measureUntilNextMainTurn(.readyViewSwap) { [weak self] in
                            guard let self, self.scanGeneration == generation else { return }
                            self.openingMetrics = recorder.snapshot()
                        }
                    }
                }
            } catch {
                let message = FolderScanner.openingFailureMessage(error, folder: standardizedURL)
                await MainActor.run {
                    guard self.scanGeneration == generation,
                          self.sourceFolder == standardizedURL else { return }
                    self.scanTask = nil
                    self.openingProgress = nil
                    self.openingMetrics = recorder.snapshot()
                    self.openingSession = nil
                    self.openingViewportReceipts = [:]
                    guard !(error is CancellationError) else { return }
                    self.scanError = message
                    self.phase = .welcome
                }
            }
        }
    }

    /// `closeSession` advances `scanGeneration`, so late detached work can't apply.
    func cancelScan() {
        guard case .scanning = phase else { return }
        closeSession()
    }

    /// Opens again once the photographer confirms that the legacy sidecar belongs
    /// here. Persistence rejects the authorization if its bytes changed.
    func openMismatchedSessionAnyway() {
        guard case .welcome = phase,
              let folder = sourceFolder,
              let authorization =
                pendingLegacySidecarRelocationAuthorization else { return }
        beginOpeningFolder(
            sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
            expectedPinnedIdentity: activePinnedOpeningIdentity,
            legacySidecarRelocationAuthorization: authorization
        )
    }

    /// The fresh read still fixes the exact sidecar to replace, so an external edit
    /// can't be overwritten unnoticed.
    func openIdentityConflictAsNewSession() {
        guard case .welcome = phase,
              canOpenIdentityConflictAsNewSession,
              let folder = sourceFolder else { return }
        beginOpeningFolder(
            sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
            expectedPinnedIdentity: activePinnedOpeningIdentity,
            legacySidecarRelocationAuthorization:
                pendingLegacySidecarRelocationAuthorization,
            replaceSavedSession: true
        )
    }

    /// The opened folder, with the access and pin it was opened with.
    func scanAgain(_ folder: URL) {
        beginOpeningFolder(sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
                           expectedPinnedIdentity: activePinnedOpeningIdentity)
    }
}
