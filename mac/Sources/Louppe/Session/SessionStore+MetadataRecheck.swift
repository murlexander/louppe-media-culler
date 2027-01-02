import Foundation

/// Saving scanned metadata and checking it again after Ready.
extension SessionStore {
    /// Runs after Ready, so cache work never delays review. The cache is
    /// rebuildable and has no authority over decisions or files. Its own folder
    /// lease covers the commit's identity check.
    func startMetadataIndexCommit(_ commit: SessionOpeningMetadataCommit) {
        guard !isPreparingForTermination else { return }
        let access = sourceFolderAccess?.makeIndependentAccess()
        // Also while it waits for the previous folder's check to end.
        if commit.checksLocations { mapReview.locationCheck = .running }
        guard metadataIndexCommitTask == nil else {
            // One waiting commit at most. A skipped write only costs a cache miss.
            pendingMetadataIndexCommit?.access?.stop()
            pendingMetadataIndexCommit = (commit, access, scanGeneration)
            return
        }
        runMetadataIndexCommit(commit, access: access, generation: scanGeneration)
    }

    private func runMetadataIndexCommit(_ commit: SessionOpeningMetadataCommit,
                                        access: SecurityScopedFolderAccess?, generation: UInt64) {
        metadataIndexRecheckIsRunning = commit.recheck != nil
        metadataIndexCommitTask = Task.detached(priority: .utility) { [weak self] in
            let cancelled = CancelFlag()
            var didPublish = false
            await withTaskCancellationHandler {
                if let recheck = commit.recheck {
                    do {
                        try Task.checkCancellation()
                        commit.willCommitForTesting?()
                        let result = try recheck.run(index: commit.index, items: commit.items,
                                                     isCancelled: { cancelled.isSet })
                        try Task.checkCancellation()
                        publication: while !cancelled.isSet {
                            let publication = await MainActor.run { [weak self] in
                                guard let self else { return MetadataRecheckPublication.rejected }
                                return self.applyMetadataRecheck(result, generation: generation)
                            }
                            switch publication {
                            case .accepted(let items):
                                didPublish = true
                                if !cancelled.isSet {
                                    commit.index.prepareCommit(items, isCancelled: { cancelled.isSet },
                                                               recheckedOSBuild: true)?.commit(isCancelled: { cancelled.isSet })
                                }
                                break publication
                            case .rejected: break publication
                            case .deferred: break
                            }
                            // An operation may own item indices or pairing. Wait without
                            // holding up its completion or Quit.
                            try await Task.sleep(for: .milliseconds(100))
                        }
                    } catch {
                        // Optional work: a later opening tries again. The map says that
                        // its locations weren't all read.
                    }
                } else if !Task.isCancelled { commit.run(isCancelled: { cancelled.isSet }) }
            } onCancel: {
                cancelled.set()
            }
            let locationCheck = didPublish ? MapLocationCheck.settled : .unfinished
            await MainActor.run { [weak self] in
                access?.stop()
                guard let self else { return }
                self.metadataIndexCommitTask = nil
                self.metadataIndexRecheckIsRunning = false
                // A folder opened since then has its own check.
                if commit.checksLocations, self.scanGeneration == generation {
                    self.mapReview.locationCheck = locationCheck
                    self.updateMissedLocations()
                }
                guard let next = self.pendingMetadataIndexCommit else { return }
                self.pendingMetadataIndexCommit = nil
                if self.isPreparingForTermination {
                    next.access?.stop()
                } else {
                    self.runMetadataIndexCommit(next.commit, access: next.access, generation: next.generation)
                }
            }
        }
    }
    private enum MetadataRecheckPublication: Sendable {
        case deferred, rejected
        case accepted([PhotoItem])
    }

    private func applyMetadataRecheck(_ result: SessionOpeningMetadataRecheck.Result,
                                      generation: UInt64) -> MetadataRecheckPublication {
        guard !Task.isCancelled, scanGeneration == generation, case .ready = phase,
              !isPreparingForTermination else { return .rejected }
        guard !isFileOperationRunning, !isXMPPublicationRunning, !isChangingRawJPEGPairingMode else {
            #if LOUPPE_TEST_SEAMS
            metadataRecheckDeferralsForTesting += 1
            #endif
            return .deferred
        }
        let items = items
        func live(_ id: String) -> PhotoFile? {
            itemIndexByFileID[id].flatMap { Self.physicalFile(id: id, at: $0, in: items) }
        }
        // Files an operation removed or replaced meanwhile stay out of the cache too.
        func retained(_ file: PhotoFile) -> PhotoFile? {
            guard let live = live(file.id), live.scannedIdentity == file.scannedIdentity else { return nil }
            return file
        }
        let snapshot = result.items.compactMap { item -> PhotoItem? in
            let primary = retained(item.primaryFile)
            let paired = item.pairedFile.flatMap(retained)
            if primary != nil, paired != nil || item.pairedFile == nil { return item }
            if let primary { return PhotoItem(primaryFile: primary, pairedFile: paired) }
            return paired.map { PhotoItem(primaryFile: $0) }
        }
        // Hidden partners stay lightweight; the cache keeps their fresh metadata.
        let changes = result.changedFiles.filter { id, fresh in
            live(id).map { $0.metadataIsLoaded && $0.scannedIdentity == fresh.scannedIdentity } ?? false
        }
        if mapReview.isCheckingLocations {
            missedLocationIDs = result.missedIDs.union(result.changedFiles.compactMap { id, fresh in
                live(id)?.scannedIdentity == fresh.scannedIdentity ? nil : id
            })
        }
        guard !changes.isEmpty else { return .accepted(snapshot) }
        if result.otherwiseChangedIDs.isDisjoint(with: changes.keys) {
            var located = items
            for (id, fresh) in changes {
                if let index = itemIndexByFileID[id] { located[index].setLocation(fresh.location, ofFile: id) }
            }
            isUpdatingOnlyLocations = true
            self.items = located
            isUpdatingOnlyLocations = false
            for index in rawJPEGPairs.indices {
                if let raw = changes[rawJPEGPairs[index].raw.id] { rawJPEGPairs[index].raw.location = raw.location }
                if let jpeg = changes[rawJPEGPairs[index].jpeg.id] { rawJPEGPairs[index].jpeg.location = jpeg.location }
            }
            if filter.place != nil { applyFilter() }
            return .accepted(snapshot)
        }
        let currentID = currentItem?.id
        let selectedIDs = selectionState.itemIDs
        let fallbackIndex = currentIndex
        func updated(_ file: PhotoFile) -> PhotoFile {
            guard let fresh = changes[file.id] else { return file }
            // Start from the fresh record, so that removed Exif falls back to the file's
            // creation date, not the cached Exif date.
            let replacement = ArchiveMetadataIndex.Metadata(fresh).applying(to: fresh)
            replacement.restoreMetadata(file.metadataSnapshot)
            return replacement
        }
        neighbourPrefetch.cancel()
        clearSelection()
        let evidence = qualityCues.evidenceByID
        self.items = FolderScanner.sortItems(items.map {
            PhotoItem(primaryFile: updated($0.primaryFile), pairedFile: $0.pairedFile.map(updated))
        })
        qualityCues.keep(evidence)
        rebuildDerivedData(keepingArchiveViewport: true)
        restoreCurrentItem(itemID: currentID, fallbackIndex: fallbackIndex)
        applyFilterToAvailableData()
        restoreSelection(itemIDs: selectedIDs)
        groupedReview.refreshDates()
        prefetchAroundCurrent()
        return .accepted(snapshot)
    }

    /// While a file whose location wasn't read is in the folder, "no location"
    /// may only mean "not read".
    func updateMissedLocations() {
        guard !missedLocationIDs.isEmpty, !mapReview.isCheckingLocations else { return }
        let check: MapLocationCheck = missedLocationIDs.contains { itemIndexByFileID[$0] != nil } ? .unfinished : .settled
        if mapReview.locationCheck != check { mapReview.locationCheck = check }
    }

    func cancelMetadataRechecks() {
        if metadataIndexRecheckIsRunning { metadataIndexCommitTask?.cancel() }
        if pendingMetadataIndexCommit?.commit.recheck != nil {
            pendingMetadataIndexCommit?.access?.stop()
            pendingMetadataIndexCommit = nil
        }
    }

    func cancelMetadataIndexCommits() {
        metadataIndexCommitTask?.cancel()
        pendingMetadataIndexCommit?.access?.stop()
        pendingMetadataIndexCommit = nil
    }
}
