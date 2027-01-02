import Foundation

/// Adding items to an Apple Photos album.
extension SessionStore {
    func presentPhotosOrganization() {
        guard canAddToPhotosAlbum, !isSessionCommandPresentationActive,
              let batch = photosBatch, let media = batch.mediaSession else { return }
        flushPendingFilter()
        photosOrganizationGeneration = UUID()
        photosOrganizationContext = PhotosOrganizationContext(
            source: sourceFolder, snapshotID: batch.snapshot.id, media: media,
            items: items, filtered: visibleIndices, selected: effectiveSelection.sorted())
        photosOrganizationModel.scopeCounts = [
            .all: items.count, .filtered: visibleIndices.count, .selected: effectiveSelection.count]
        photosOrganizationModel.selectionLabel = selectedIndices.isEmpty
            ? L10n.text("Current item") : L10n.text("Selected")
        showPhotosHierarchy([], choices: .empty)
        photosOrganizationModel.canCreateTopLevelAlbum = false
        isPhotosOrganizationPresented = true
        reloadPhotosOrganization()
    }

    private func photosOrganizationContextIsCurrent(_ context: PhotosOrganizationContext) -> Bool {
        sourceFolder == context.source && photosBatch?.snapshot.id == context.snapshotID
            && photosBatch?.mediaSession === context.media
    }

    func reloadPhotosOrganization() {
        guard isPhotosOrganizationPresented, activeFileOperation == nil,
              let context = photosOrganizationContext, photosOrganizationContextIsCurrent(context) else { return }
        photosOrganizationLoadTask?.cancel()
        let generation = UUID()
        photosOrganizationGeneration = generation
        photosOrganizationModel.phase = .loading
        photosOrganizationLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let hierarchy = try await self.photosOrganization.hierarchy()
                let preparation = Task.detached(priority: .userInitiated) {
                    try PhotosOrganizationChoices.prepare(hierarchy)
                }
                let choices = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
                guard !Task.isCancelled, self.photosOrganizationGeneration == generation,
                      self.isPhotosOrganizationPresented, self.photosOrganizationContextIsCurrent(context) else { return }
                self.showPhotosHierarchy(hierarchy, choices: choices)
            } catch {
                guard !Task.isCancelled, self.photosOrganizationGeneration == generation,
                      self.isPhotosOrganizationPresented, self.photosOrganizationContextIsCurrent(context) else { return }
                self.showPhotosHierarchy([], choices: .empty, error: PhotosOrganizationPresentation.error(error))
            }
            self.photosOrganizationModel.phase = .choosing
            self.photosOrganizationLoadTask = nil
        }
    }

    private func showPhotosHierarchy(
        _ hierarchy: [PhotosOrganizationCollection], choices: PhotosOrganizationChoices, error: String? = nil
    ) {
        photosOrganizationModel.hierarchy = hierarchy
        photosOrganizationModel.choices = choices
        photosOrganizationModel.canCreateTopLevelAlbum = error == nil
        photosOrganizationModel.hierarchyError = error
    }

    func dismissPhotosOrganization() {
        guard activeFileOperation != .photosOrganization else { return }
        photosOrganizationLoadTask?.cancel()
        photosOrganizationLoadTask = nil
        photosOrganizationGeneration = UUID()
        photosOrganizationContext = nil
        isPhotosOrganizationPresented = false
    }

    func cancelPhotosOrganization() {
        // PhotoKit's transaction and its verification must finish before the
        // operation gate opens, so never cancel its callback.
        guard let cancellation = photosOrganizationCancellation, !isPhotosOrganizationCancelling else { return }
        isPhotosOrganizationCancelling = true
        cancellation.set()
    }

    /// Once the window has no sheet; the lock stays until it attaches
    /// (`followUpSheetDidAttach`).
    func presentPendingPhotosOrganizationResult() {
        guard isPhotosOrganizationResultPending, !isPhotosOrganizationPresented else { return }
        isPhotosOrganizationPresented = true
    }

    /// A follow-up sheet attached to the window: the lock hands over to it.
    func followUpSheetDidAttach() {
        if isExportResultPending, isExportPresented {
            isExportResultPending = false
        }
        if isPhotosOrganizationResultPending, isPhotosOrganizationPresented {
            isPhotosOrganizationResultPending = false
        }
        if isPhotosChooserReturnPending, isPhotosLibraryPresented {
            isPhotosChooserReturnPending = false
        }
    }

    func confirmPhotosOrganization(_ draft: PhotosOrganizationDraft) {
        guard isPhotosOrganizationPresented else { return }
        let count = photosOrganizationModel.scopeCounts[draft.scope] ?? 0
        let model = photosOrganizationModel
        func fail(_ message: String) {
            model.phase = .finished(PhotosOrganizationPresentation.failure(requested: count, message: message))
        }
        let reviewChanged = L10n.text("The Photos review changed. Close this window and choose the items again.")
        guard canAddToPhotosAlbum, let context = photosOrganizationContext,
              photosOrganizationContextIsCurrent(context),
              case .choosing = photosOrganizationModel.phase else {
            return fail(reviewChanged)
        }
        let indices = context.indices(for: draft.scope)
        guard !indices.isEmpty, indices.count == count else {
            return fail(L10n.text("No items in this scope."))
        }
        let destination: PhotosOrganizationDestination
        switch draft.destination {
        case .existingAlbum(let id): destination = .existingAlbum(localIdentifier: id)
        case .newAlbum(let title, let parent): destination = .newAlbum(title: title, parentFolderIdentifier: parent)
        }
        let destinationPath = PhotosOrganizationPresentation.destinationPath(
            destination, choices: photosOrganizationModel.choices)
        photosOrganizationLoadTask?.cancel()
        let generation = UUID()
        photosOrganizationGeneration = generation
        let cancellation = CancelFlag()
        photosOrganizationCancellation = cancellation
        // The review stays up, its buttons disabled, until PhotoKit work starts.
        isPhotosOrganizationCancelling = false
        activeFileOperation = .photosOrganization
        let recorder = PhotosOrganizationProgressRecorder()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let progressTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, self.photosOrganizationGeneration == generation else { return }
                    if let progress = recorder.take() {
                        self.photosOrganizationModel.phase = .working(
                            message: PhotosOrganizationPresentation.progressMessage(progress.phase),
                            completed: progress.processedCount, total: progress.requestedCount)
                    }
                }
            }
            defer {
                progressTask.cancel()
                self.endProgressFlow()
                if self.photosOrganizationGeneration == generation {
                    self.photosOrganizationCancellation = nil
                    self.isPhotosOrganizationCancelling = false
                    self.activeFileOperation = nil
                }
            }
            let saved = await self.persistCurrentSessionIfNeededBeforeDiscard()
            guard saved?.canDiscardInMemoryState != false else {
                return fail(self.persistenceWarning
                    ?? L10n.text("Your latest ratings are not saved. Retry before closing Louppe."))
            }
            guard self.photosOrganizationContextIsCurrent(context) else { return fail(reviewChanged) }
            // Identifiers only: no images, originals or filenames are requested.
            let identifiers = await Task.detached(priority: .userInitiated) { () -> [String]? in
                var result: [String] = []
                result.reserveCapacity(indices.count)
                for index in indices {
                    guard context.items.indices.contains(index),
                          let reference = context.items[index].primaryFile.photosMedia,
                          reference.session === context.media else { return nil }
                    result.append(reference.assetID)
                }
                return result
            }.value
            guard let identifiers else {
                return fail(L10n.text("The Photos selection could not be validated."))
            }
            guard self.photosOrganizationGeneration == generation, self.isPhotosOrganizationPresented else { return }
            // The sheet hands the job to the panel. Its dismissal finds the job
            // running and keeps the context.
            self.beginProgressFlow(.addToAlbum, origin: .sheet)
            self.photosOrganizationModel.phase = .working(
                message: PhotosOrganizationPresentation.progressMessage(.preparing), completed: 0, total: count)
            self.isPhotosOrganizationPresented = false
            let result = await self.photosOrganization.execute(
                PhotosOrganizationPlan(assetIdentifiers: identifiers, destination: destination),
                cancellation: cancellation, progress: { recorder.record($0) })
            guard self.photosOrganizationGeneration == generation else { return }
            let report = PhotosOrganizationPresentation.report(result, destinationPath: destinationPath)
            self.photosOrganizationModel.phase = .finished(report)
            self.recordFinishedJob(.addToAlbum(report))
            if let notice = CountReportNotice(album: report) {
                self.photosOrganizationContext = nil
                self.publishStatusNotice(.countReport(notice))
            } else {
                self.isPhotosOrganizationResultPending = true
            }
        }
    }
}
