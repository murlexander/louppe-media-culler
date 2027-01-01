import Foundation

/// From a prepared opening to a Ready session.
extension SessionStore {
    func finishScan(
        url: URL,
        generation: UInt64,
        recorder: SessionOpeningRecorder,
        restoration: SessionOpeningRestoration,
        physicalPairs: [(raw: PhotoFile, jpeg: PhotoFile)],
        facets: SessionOpeningFacets,
        openingIndex: PreparedSessionIndex,
        openingSort: PhotoSort,
        persistenceResult: SessionPersistence.ReadResult,
        rememberedPosition: PinnedFolderRestoredPosition?,
        archiveFolderIndex: ArchiveFolderIndex?,
        archiveNavigation: ArchiveNavigationMemory?,
        archiveNavigationWarning: String?,
        leftOut: LeftOutItems,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization?,
        replaceSavedSession: Bool
    ) {
        guard sourceFolder == url, scanGeneration == generation else { return }
        let openingHandoff = recorder.measure(.readyHandoff) {
            openingSession?.handoff(validatedItems: restoration.items,
                                    validatedIndexByID: openingIndex.itemIndexByID)
        }
        openingSession = nil
        if let blockingMessage = persistenceResult.blockingMessage {
            pendingLegacySidecarRelocationAuthorization =
                persistenceResult.legacySidecarRelocationAuthorization
            canOpenMismatchedSessionAnyway =
                pendingLegacySidecarRelocationAuthorization != nil
            scanResumeIdentity = nil
            retainedMissingSessionEntries = []
            items = []
            resetDerivedData()
            visibleIndices = []
            phase = .welcome
            scanError = blockingMessage
            return
        }
        pendingLegacySidecarRelocationAuthorization = nil
        canOpenMismatchedSessionAnyway = false
        let resumeIdentity = scanResumeIdentity.flatMap {
            $0.folder == url.standardizedFileURL ? $0 : nil
        }
        scanResumeIdentity = nil
        nextScanResumeIdentityOverride = nil
        organizationOriginFolderPathBytesByFileID = [:]
        organizationGeneration &+= 1
        organizationProgress = nil
        persistenceRejectedInvalidSnapshot = false
        guard let access = persistenceResult.access else {
            items = []
            resetDerivedData()
            visibleIndices = []
            phase = .welcome
            scanError = L10n.text("Couldn't prepare safe saving for this folder. Nothing was saved; open it again.")
            return
        }
        persistenceAccess = access
        persistenceGenerationAccessID = access.id
        // What was just read is the discard-safe baseline; creating or repairing
        // its sidecar is optional until something changes.
        durableSessionChangeGeneration = 0
        sessionChangeGeneration = 0
        let loaded = restoration.items
        objectWillChange.send()
        sessionRecoveryEntryStorage = restoration.sessionRecoveryEntries
        sessionContentProofs = restoration.sessionContentProofs
        retainedMissingSessionEntries = restoration.retainedMissingSessionEntries
        // The folder that holds the saved files may have lost its readable name
        // since the choice was offered, so check it again.
        let wouldDiscardLeftOutDecisions = !leftOut.folders.isEmpty
            && (restoration.relocatedLegacySessionHasNoFilenameMatch || replaceSavedSession)
        if restoration.relocatedLegacySessionHasNoFilenameMatch || wouldDiscardLeftOutDecisions {
            items = []
            resetDerivedData()
            visibleIndices = []
            phase = .welcome
            if wouldDiscardLeftOutDecisions {
                scanError = LeftOutText.savedDecisionsMessage(for: leftOut.folders)
                return
            }
            pendingLegacySidecarRelocationAuthorization =
                legacySidecarRelocationAuthorization
            canOpenIdentityConflictAsNewSession = true
            scanError = L10n.text("No saved filenames match this folder. Saved decisions remain untouched. Open as New Session replaces them and opens the current files as Unmarked.")
            return
        }
        resetArchiveNavigation()
        self.archiveFolderIndex = archiveFolderIndex
        // Without a root identity nothing is written over the folder's remembered place.
        self.archiveNavigationRootIdentity = fileSelection == nil
            ? persistenceResult.access.map { PinnedFolderIdentity(source: $0.folderIdentity) } : nil
        self.archiveNavigationCanReset = archiveNavigationWarning != nil
        self.archiveNavigationWarning = archiveNavigationWarning
        self.archiveNavigationMemory = archiveNavigation
        self.archiveSelectedFolderID = archiveNavigation?.selectedFolderID ?? ""
        var includesDescendants = archiveNavigation?.includesDescendants ?? true
        let browsedDuringOpening = openingHandoff?.currentPhysicalFileID != nil
            || openingHandoff?.viewportReceipts.isEmpty == false
        if let scope = openingHandoff?.scope {
            // The folder shown during opening stays only while the scan has that
            // exact directory, renamed or not; otherwise All Media, which holds
            // every item. Folder memory can't follow a rename.
            if let folderID = archiveFolderIndex?.folderID(of: scope.directoryIdentity, expected: scope.folderID) {
                if browsedDuringOpening || folderID != scope.folderID {
                    self.archiveSelectedFolderID = folderID
                    includesDescendants = scope.includesDescendants
                }
            } else {
                self.archiveSelectedFolderID = ""
            }
        } else if browsedDuringOpening {
            // Browsing All Media during opening keeps All Media.
            self.archiveSelectedFolderID = ""
        }
        self.archiveIncludesDescendants = self.archiveSelectedFolderID.isEmpty ? true : includesDescendants
        self.archiveExpandedFolderIDs = archiveNavigation?.expandedFolderIDs ?? [""]
        if !self.archiveSelectedFolderID.isEmpty { archiveLeadingPane = .folders }
        items = loaded
        refreshArchiveScope()
        organizationOriginFolderPathBytesByFileID =
            restoration.restoredOrganizationOrigins
        emptySessionReason = nil
        rebuildDerivedData(physicalPairs: physicalPairs, openingFacets: facets,
                           openingIndex: openingIndex, openingSort: openingSort)
        let firstUndecided =
            loaded.firstIndex(where: { $0.rating == .undecided }) ?? 0
        restoreCurrentItem(
            itemID: resumeIdentity?.currentItemID,
            fallbackIndex: firstUndecided
        )
        applyFilterToAvailableData()
        // Handed-off anchors count only when Ready shows them: a pair split at
        // Ready can leave its surviving file outside the folder shown before.
        func isVisible(_ physicalID: String) -> Bool {
            itemIndexByFileID[physicalID].map { preparedIndex.location(forItemIndex: $0) != nil } ?? false
        }
        let readyHandoff = openingHandoff.map { handoff in
            OpeningSessionHandoff(
                currentPhysicalFileID: handoff.currentPhysicalFileID.flatMap { isVisible($0) ? $0 : nil },
                selectedPhysicalFileIDs: handoff.selectedPhysicalFileIDs, viewMode: handoff.viewMode,
                viewportReceipts: handoff.viewportReceipts.filter { isVisible($0.value.physicalFileID) },
                viewBeforeMap: handoff.viewBeforeMap,
                scope: handoff.scope)
        }
        // A selection from the opening outranks a remembered current item, even
        // when the handed-off current is hidden.
        var handedOffSelection = false
        let items = items
        if let readyHandoff {
            func itemID(_ physicalID: String) -> String? { itemIndexByFileID[physicalID].map { items[$0].id } }
            restoreCurrentItem(
                itemID: readyHandoff.currentPhysicalFileID.flatMap(itemID),
                fallbackIndex: visibleIndices.first(where: { items[$0].rating == .undecided })
                    ?? visibleIndices.first ?? firstUndecided
            )
            restoreSelection(itemIDs: Set(readyHandoff.selectedPhysicalFileIDs.compactMap(itemID)))
            viewMode = readyHandoff.viewMode
            if viewMode == .map { mapReview.previousView = readyHandoff.viewBeforeMap }
            openingViewportReceipts = readyHandoff.viewportReceipts
            handedOffSelection = !selectedIndices.isEmpty
        } else if let resumeIdentity {
            restoreSelection(itemIDs: resumeIdentity.selectedItemIDs)
            prefetchAroundCurrent()
        } else if let first = visibleIndices.first(where: {
            items[$0].rating == .undecided
        }) ?? visibleIndices.first {
            // The first pending item in the chosen order, not the scanner's.
            currentIndex = first
            prefetchAroundCurrent()
        }
        if resumeIdentity == nil, let rememberedPosition {
            // Current and each surface have independent intent/precedence.
            if readyHandoff?.currentPhysicalFileID == nil, !handedOffSelection,
               let physicalID = rememberedPosition.currentPhysicalFileID,
               let index = itemIndexByFileID[physicalID], visibleIndices.contains(index) {
                currentIndex = index
            }
            for (surface, receipt) in [(OpeningViewportSurface.browser, rememberedPosition.browser),
                                       (.grid, rememberedPosition.grid)] {
                if readyHandoff?.viewportReceipts[surface] == nil,
                   let receipt, itemIndexByFileID[receipt.physicalFileID] != nil {
                    openingViewportReceipts[surface] = OpeningViewportReceipt(
                        surface: surface, physicalFileID: receipt.physicalFileID, topOffset: receipt.topOffset)
                }
            }
        }
        // Later navigation expires only the one-shot viewport receipts, never
        // these remembered anchors.
        for surface in [OpeningViewportSurface.browser, .grid] {
            pinnedViewportReceipts[surface] = pendingPinnedViewport(for: surface)
        }
        // The remembered current still applies when nothing was chosen.
        if resumeIdentity == nil, readyHandoff?.currentPhysicalFileID == nil {
            restoreArchivePosition(restoresCurrent: !handedOffSelection,
                                   keepingSurfaces: readyHandoff.map { Set($0.viewportReceipts.keys) } ?? [])
        }
        if self.leftOut != leftOut { self.leftOut = leftOut }
        phase = loaded.isEmpty ? .welcome : .ready
        if let file = items.first?.primaryURL, UsageCountsCard.holds(file) { usageCounts.recordFirst(\.firstCamera) }
        startSessionContentChecks()
        if !loaded.isEmpty, let organizationUndo = deferredOrganizationUndo {
            deferredOrganizationUndo = nil
            undoHistory.push(.organization(organizationUndo))
        }
        if loaded.isEmpty {
            scanError = camera.map { $0.unusableNotice ?? CameraSession.emptyNotice($0.name) } ?? (fileSelection == nil
                ? L10n.text("No recognised media was found in “\(url.lastPathComponent)”. Choose another folder or check Supported Formats.")
                : L10n.text("The files you selected are no longer in “\(url.lastPathComponent)”."))
        } else if replaceSavedSession {
            // Replacing the old snapshot is the user's change, not maintenance.
            persistenceWarning = nil
            markSessionChanged()
            saveSession()
        } else if restoration.legacySessionNeedsConfirmation {
            persistenceWarning = persistenceResult.recoveryMessage
            legacyMigration = LegacyMigration(missingFileCount: restoration.unmatchedLegacyPhysicalFileCount,
                                              usesUnownedBackup: persistenceResult.requiresPhysicalIdentityProof)
        } else {
            persistenceWarning = persistenceResult.recoveryMessage
            let merge = restoration.nestedSessionMerge
            if merge.changedFiles > 0 {
                nestedSessionMergeSummary = merge
                // Merged values are a session change. Stay clean once Quit begins or
                // when the folder can't be written: the other sidecars are untouched,
                // so the next opening merges them again, and this one must not warn
                // or block Quit.
                if merge.rootIsWritable, !isPreparingForTermination { markSessionChanged() }
            }
            saveSession()
        }
    }
}
