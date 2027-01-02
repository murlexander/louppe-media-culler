import Foundation

/// The Apple Photos chooser and opening a review of Photos.
extension SessionStore {
    var photosDownloadsFromICloud: Bool { photosDownloadPermission == .allowed }

    /// Turns iCloud downloads on for good and for the open review.
    func allowPhotosDownloads() { setPhotosDownloads(allowed: true) }

    func setPhotosDownloads(allowed: Bool) {
        let permission: PhotosDownloadPermission = allowed ? .allowed : .off
        guard photosDownloadPermission != permission else { return }
        photosDownloadPermission = permission
        PhotosDownloadPermission.save(allowed, to: reviewDefaults)
        updatePhotosNetworkSettings()
    }

    private func updatePhotosNetworkSettings() {
        photosNetworkSettingsRevision &+= 1
        guard let session = photosBatch?.mediaSession else { return }
        let revision = photosNetworkSettingsRevision
        let allowed = photosDownloadsFromICloud
        let previous = photosNetworkSettingsTask
        // Serialize actor hops and capture both the value and destination. A
        // late toggle cannot borrow a newer batch or overtake its replacement.
        photosNetworkSettingsTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.photosNetworkSettingsRevision == revision,
                  self.photosBatch?.mediaSession === session else { return }
            await session.setNetwork(allowed)
            guard self.photosNetworkSettingsRevision == revision,
                  self.photosBatch?.mediaSession === session else { return }
            self.photosReviewGeneration &+= 1
        }
    }

    func requestPhotosLibraryFromFilter() {
        guard isFilterPresented, photosBatch != nil, !isFileOperationRunning else { return }
        photosChooserAfterFilter = true
        isFilterPresented = false
    }

    func finishFilterDismissal() {
        guard !isFilterPresented, photosChooserAfterFilter else { return }
        photosChooserAfterFilter = false
        // Let the popover's removal transaction finish before presenting a sheet.
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.presentPhotosLibrary()
        }
    }

    func presentPhotosLibrary() {
        guard !isFileOperationRunning, !isSessionCommandPresentationActive else { return }
        sourceOpenRequestGeneration &+= 1
        photosBrowser.reviewEntireSelection()
        isPhotosLibraryPresented = true
    }

    func cancelPhotosOpening() {
        sourceOpenRequestGeneration &+= 1
        photosOpeningTask?.cancel()
    }

    /// The window stays locked until the chooser attaches, as with the album result.
    func presentPendingPhotosChooser() {
        guard isPhotosChooserReturnPending, !isPhotosLibraryPresented else { return }
        isPhotosLibraryPresented = true
    }

    func openPhotosBatch(page: Int, continuing: Bool = false) {
        let snapshot = continuing ? photosBatch?.snapshot : photosBrowser.snapshot
        let size = continuing ? (photosBatch?.range.size ?? photosBrowser.batchSize) : photosBrowser.batchSize
        guard let snapshot else { return }
        // Rescan comes here too: a full review keeps its whole selection.
        let selection: PhotosReviewSelection = continuing && photosBatch?.range.isEntireSelection == true
            ? .entireSelection : .batch(page: page, size: size)
        openPhotos(snapshot: snapshot, selection: selection, continuing: continuing)
    }

    func openPhotosSelection() {
        guard let snapshot = photosBrowser.snapshot, snapshot.query == photosBrowser.query else { return }
        openPhotos(snapshot: snapshot, selection: .entireSelection)
    }

    private func openPhotos(snapshot: PhotosLibrarySnapshot, selection: PhotosReviewSelection, continuing: Bool = false) {
        sourceOpenRequestGeneration &+= 1
        pinnedFolderPreparation.cancel()
        guard !isFileOperationRunning,
              continuing || !photosBrowser.isLoading else { return }
        photosOpeningTask?.cancel()
        let generation = UUID()
        photosOpeningGeneration = generation
        photosBrowser.isOpening = true
        photosBrowser.failure = nil
        photosBrowser.progress = nil
        photosBrowser.stageOpening(snapshot: snapshot, selection: selection)
        // Saving decisions and preparing items both report in the panel.
        beginProgressFlow(.photosOpen, origin: isPhotosLibraryPresented ? .sheet : .command)
        isPhotosLibraryPresented = false
        isPhotosChooserReturnPending = false
        isSessionTransitioning = true
        let recorder = PhotosBatchProgressRecorder()
        photosOpeningTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var snapshot = snapshot
            var adopted = false
            let progressTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, self.photosOpeningGeneration == generation else { return }
                    if let value = recorder.take() { self.photosBrowser.progress = value }
                }
            }
            defer {
                progressTask.cancel()
                self.endProgressFlow()
                if self.photosOpeningGeneration == generation {
                    self.photosBrowser.isOpening = false
                    self.photosBrowser.progress = nil
                    self.isSessionTransitioning = false
                    self.photosOpeningTask = nil
                    // Cancel or a failure goes back to the chooser.
                    if !adopted {
                        self.photosBrowser.keepsChooserStateOnce = true
                        self.isPhotosChooserReturnPending = true
                    }
                }
            }
            do {
                await self.cancelAndAwaitXMPPublication()
                let result = await self.persistCurrentSessionIfNeededBeforeDiscard()
                try Task.checkCancellation()
                guard self.photosOpeningGeneration == generation else { return }
                guard result?.canDiscardInMemoryState != false else {
                    self.photosBrowser.failure = .preparation(self.persistenceWarning ?? L10n.text("Your latest ratings are not saved. Retry before closing Louppe."))
                    return
                }
                try Task.checkCancellation()
                if continuing, self.photosBatch?.hasDeletedItems == true {
                    snapshot = try await self.photosLibrary.select(snapshot.query)
                    self.photosBrowser.stageOpening(snapshot: snapshot, selection: selection)
                }
                let allowNetwork = self.photosDownloadsFromICloud
                let batch: PhotosReviewBatch
                switch selection {
                case .entireSelection:
                    batch = try await self.photosLibrary.prepareSelection(
                        snapshot: snapshot, allowNetwork: allowNetwork, recorder: recorder)
                case .batch(let page, let size):
                    batch = try await self.photosLibrary.prepare(
                        snapshot: snapshot, page: page, size: size, allowNetwork: allowNetwork, recorder: recorder)
                }
                guard !Task.isCancelled, self.photosOpeningGeneration == generation else {
                    await self.photosLibrary.remove(batch)
                    return
                }
                // A full selection is exactly the snapshot's membership, never a first page.
                if selection == .entireSelection {
                    guard batch.snapshot.id == snapshot.id, batch.range.isEntireSelection,
                          batch.range.total == snapshot.count, batch.range.indices.count == snapshot.count,
                          batch.reviewItems?.count == snapshot.count,
                          batch.assetIDsByPath.count == snapshot.count else {
                        await self.photosLibrary.remove(batch)
                        throw PhotosLibraryError.staleSelection
                    }
                }
                // Consent may have changed while the provider was preparing.
                do {
                    try await self.adoptPhotosBatch(batch, openingGeneration: generation, continuing: continuing)
                    adopted = true
                    self.usageCounts.recordFirst(\.firstPhotos)
                } catch {
                    await self.photosLibrary.remove(batch)
                    throw error
                }
            } catch is CancellationError {
                if self.photosOpeningGeneration == generation { self.photosBrowser.failure = nil }
            } catch PhotosLibraryError.permissionDenied {
                if self.photosOpeningGeneration == generation { self.photosBrowser.failure = .noAccess }
            } catch {
                if self.photosOpeningGeneration == generation, !Task.isCancelled {
                    self.photosBrowser.failure = .preparation(error.localizedDescription)
                }
            }
        }
    }

    private func adoptPhotosBatch(_ batch: PhotosReviewBatch, openingGeneration: UUID, continuing: Bool) async throws {
        if let session = batch.mediaSession {
            while true {
                let revision = photosNetworkSettingsRevision
                await session.setNetwork(photosDownloadsFromICloud)
                try Task.checkCancellation()
                guard photosOpeningGeneration == openingGeneration else { throw CancellationError() }
                if photosNetworkSettingsRevision == revision { break }
            }
        }
        try Task.checkCancellation()
        guard photosOpeningGeneration == openingGeneration else { throw CancellationError() }
        sourceOpenRequestGeneration &+= 1
        let previous = photosBatch
        photosBatch = batch
        photosBrowser.query = batch.snapshot.query
        if !batch.range.isEntireSelection {
            photosBrowser.batchSize = batch.range.size
            photosBrowser.page = batch.range.page
        }
        photosBrowser.remember()
        isPhotosLibraryPresented = false
        if previous?.snapshot.id != batch.snapshot.id, !continuing {
            sort = PhotoSort(key: .captureDate, ascending: !batch.snapshot.query.newestFirst)
        }
        beginOpeningFolder(batch.folder, preservesReviewPreferences: true)
        if let previous { Task { await self.photosLibrary.remove(previous) } }
    }
}
