import AppKit

/// Pinned folders and remembered positions.
extension SessionStore {
    var currentPinnedFolderID: UUID? {
        guard photosBatch == nil, fileSelection == nil,
              let identity = durability.access?.folderIdentity else { return nil }
        return pinnedFolders.folders.first { $0.identity.matches(identity) }?.id
    }

    var canPinCurrentFolder: Bool {
        guard case .ready = phase else { return false }
        return photosBatch == nil && camera == nil && fileSelection == nil && sourceFolder != nil && durability.access != nil
            && !isFileOperationRunning && !isSessionTransitioning && !isPreparingForTermination
    }

    func toggleCurrentFolderPin() {
        guard canPinCurrentFolder, let folder = sourceFolder,
              let source = durability.access?.folderIdentity else { return }
        let identity = PinnedFolderIdentity(source: source)
        let id = currentPinnedFolderID
        let authorityURL = sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder
        let lease = sourceFolderAccess?.makeIndependentAccess()
        Task { @MainActor in
            defer { lease?.stop() }
            if let id { _ = await pinnedFolders.unpin(id: id) }
            else if await pinnedFolders.pin(url: authorityURL, expectedIdentity: identity) != nil {
                capturePinnedPosition()
                await pinnedPositions.flush()
            }
        }
    }

    func openPinnedFolder(_ pin: PinnedFolder) {
        preparePinnedFolderOpen(pin, reconnectingWith: nil)
    }

    func reconnectPinnedFolder(_ pin: PinnedFolder) {
        guard !isFileOperationRunning, !isSessionTransitioning, !isPreparingForTermination else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.text("Locate the original pinned folder. Louppe will verify its identity.")
        panel.prompt = L10n.text("Reconnect")
        if panel.runModal() == .OK, let url = panel.url {
            preparePinnedFolderOpen(pin, reconnectingWith: url)
        }
    }

    private func preparePinnedFolderOpen(_ pin: PinnedFolder, reconnectingWith url: URL?) {
        guard !isFileOperationRunning, !isSessionTransitioning, !isPreparingForTermination,
              !isSessionCommandPresentationActive else { return }
        pinnedFolderPreparation.cancel()
        sourceOpenRequestGeneration &+= 1
        let generation = sourceOpenRequestGeneration
        Task { @MainActor [weak self] in
            guard let self, let request = await self.pinnedFolders.prepareOpen(id: pin.id, reconnectingWith: url),
                  self.sourceOpenRequestGeneration == generation,
                  !self.isFileOperationRunning, !self.isSessionTransitioning, !self.isPreparingForTermination,
                  !self.isSessionCommandPresentationActive, NSApplication.shared.modalWindow == nil,
                  NSApplication.shared.mainWindow?.attachedSheet == nil else { return }
            self.openFolder(request.authorityURL, expectedPinnedIdentity: request.expectedIdentity)
        }
    }

    func recordPinnedViewport(physicalFileID: String, topOffset: Double, surface: OpeningViewportSurface, archiveGeneration: UUID? = nil) {
        guard archiveGeneration == nil || archiveGeneration == archiveViewportGeneration,
              case .ready = phase, !itemStructureNeedsRebuild,
              let index = itemIndexByFileID[physicalFileID], items.indices.contains(index),
              preparedIndex.location(forItemIndex: index) != nil,
              let file = items[index].individualFiles.first(where: { $0.id == physicalFileID }),
              let identity = file.scannedIdentity, topOffset.isFinite else { return }
        pinnedViewportReceipts[surface] = PinnedFolderViewport(
            anchor: PinnedFolderFileAnchor(physicalFileID: file.id, identity: identity), topOffset: topOffset)
        schedulePinnedPositionSave()
        scheduleArchiveNavigationSave()
    }

    func capturePinnedPosition() {
        guard case .ready = phase, !itemStructureNeedsRebuild, photosBatch == nil,
              currentPinnedFolderID != nil, let source = durability.access?.folderIdentity,
              let item = currentItem, let identity = item.primaryFile.scannedIdentity else { return }
        let folderIdentity = PinnedFolderIdentity(source: source)
        let position = PinnedFolderPosition(
            current: PinnedFolderFileAnchor(physicalFileID: item.primaryFile.id, identity: identity),
            browser: pinnedViewportReceipts[.browser] ?? pendingPinnedViewport(for: .browser),
            grid: pinnedViewportReceipts[.grid] ?? pendingPinnedViewport(for: .grid))
        pinnedPositions.record(position, for: folderIdentity)
    }

    func pendingPinnedViewport(for surface: OpeningViewportSurface) -> PinnedFolderViewport? {
        guard let receipt = openingViewportReceipts[surface],
              let index = itemIndexByFileID[receipt.physicalFileID], items.indices.contains(index),
              let file = items[index].individualFiles.first(where: { $0.id == receipt.physicalFileID }),
              let identity = file.scannedIdentity else { return nil }
        return PinnedFolderViewport(anchor: .init(physicalFileID: file.id, identity: identity), topOffset: receipt.topOffset)
    }

    func schedulePinnedPositionSave() {
        capturePinnedPosition()
        pinnedPositions.schedule()
    }

    func restoredArchivePosition(_ saved: PinnedFolderPosition) -> PinnedFolderRestoredPosition? {
        guard let root = archiveNavigationRootIdentity else { return nil }
        let candidates = saved.anchorIDs.compactMap { id -> PinnedFolderFileAnchor? in
            guard let index = itemIndexByFileID[id], preparedIndex.location(forItemIndex: index) != nil,
                  let file = items[index].individualFiles.first(where: { $0.id == id }),
                  let identity = file.scannedIdentity else { return nil }
            return PinnedFolderFileAnchor(physicalFileID: id, identity: identity)
        }
        return saved.restored(for: root, expectedFolder: root, candidates: candidates)
    }

    func archiveVisibleIndex(for physicalFileID: String) -> Int? {
        guard let index = itemIndexByFileID[physicalFileID],
              preparedIndex.location(forItemIndex: index) != nil else { return nil }
        return index
    }

    func clearArchiveViewportReceipts() {
        openingViewportReceipts.removeAll()
        pinnedViewportReceipts.removeAll()
    }

    func archiveRecordedViewport(for surface: OpeningViewportSurface) -> PinnedFolderViewport? {
        pinnedViewportReceipts[surface] ?? pendingPinnedViewport(for: surface)
    }

    func installArchiveViewportReceipt(surface: OpeningViewportSurface, physicalFileID: String, topOffset: Double) {
        guard let index = itemIndexByFileID[physicalFileID],
              preparedIndex.location(forItemIndex: index) != nil else { return }
        openingViewportReceipts[surface] = OpeningViewportReceipt(
            surface: surface, physicalFileID: physicalFileID, topOffset: topOffset)
    }
}
