import Foundation

/// Moving between visible photos, the view mode and zoom.
extension SessionStore {
    var currentPhotoRepresentation: PhotoRepresentation? {
        galleryActivity.photoRepresentationRevision == currentItem?.contentRevision
            ? galleryActivity.photoRepresentation : nil
    }

    func reportPhotoRepresentation(_ representation: PhotoRepresentation, revision: PhotoContentRevision) {
        guard currentItem?.contentRevision == revision else { return }
        galleryActivity.setPhotoRepresentation(representation, revision: revision)
        if representation == .preview || representation == .raw {
            qualityCues.fitPreviewDidArrive()
        }
    }

    var canToggleClippingWarnings: Bool {
        guard viewMode == .gallery,
              selectedIndices.count <= 1,
              let currentItem
        else { return false }
        return currentItem.supportsPhotoInspection
    }

    func goNext() { stepVisible(1) }
    func goPrevious() { stepVisible(-1) }

    /// Gallery's video transport takes the horizontal arrow keys; in Grid they keep
    /// moving between tiles.
    var canSeekCurrentVideo: Bool {
        !isFileOperationRunning
            && viewMode == .gallery
            && currentItem?.isVideo == true
            && currentPlayerItem != nil
    }

    func seekCurrentVideo(by offset: TimeInterval) {
        guard canSeekCurrentVideo, let item = currentPlayerItem else { return }
        videoPlayback.seek(item, by: offset)
    }

    /// What the player takes for the current item.
    private var currentPlayerItem: PhotoItem? {
        guard let item = currentItem else { return nil }
        if item.isPlayableMedia { return item }
        guard let file = photosVideoFile, file.id == item.id, file.isPlayableMedia else { return nil }
        return file
    }

    /// An Apple Photos video plays in Gallery only. Grid tiles show its still.
    func playsInView(_ item: PhotoItem?) -> Bool {
        guard let item else { return false }
        return item.isPlayableMedia || (item.isPhotosVideo && viewMode == .gallery)
    }
    var currentItemPlaysInView: Bool { playsInView(currentItem) }

    var canToggleCurrentPlayableMedia: Bool {
        guard !isFileOperationRunning, let item = currentItem else { return false }
        return currentPlayerItem != nil || (item.isPhotosVideo && viewMode != .grid && photosVideoFile == nil)
    }

    var canSetCurrentPlayableMediaPlaybackRate: Bool {
        !isFileOperationRunning
            && currentPlayerItem != nil
    }

    func setCurrentPlayableMediaPlaybackRate(_ rate: Double) {
        guard canSetCurrentPlayableMediaPlaybackRate else { return }
        videoPlayback.setPlaybackRate(rate)
    }

    @discardableResult
    func adjustCurrentPlayableMediaPlaybackRate(forward: Bool) -> Bool {
        guard canSetCurrentPlayableMediaPlaybackRate else { return false }
        return videoPlayback.adjustPlaybackRate(forward: forward)
    }

    @discardableResult
    func toggleCurrentPlayableMedia() -> Bool {
        guard canToggleCurrentPlayableMedia, let item = currentItem else {
            return false
        }
        if let player = currentPlayerItem {
            videoPlayback.toggle(player)
        } else {
            // A second press stops the download.
            photosVideoToPlay = photosVideoToPlay == item.contentRevision ? nil : item.contentRevision
        }
        return true
    }

    /// The same Grid column one row up or down. Each group starts a new grid, so
    /// crossing its edge lands in the nearest column of the next group.
    func goVertical(_ delta: Int) {
        guard !visibleGroups.isEmpty else { return }
        guard let location = preparedIndex.location(forItemIndex: currentIndex) else {
            setIndex(visibleIndices[0])
            return
        }
        let groupIndex = location.groupIndex
        let group = visibleGroups[groupIndex].indices
        let position = location.positionInGroup

        let columns = max(gridColumnCount, 1)
        let row = position / columns
        let column = position % columns
        var target: Int?
        if delta < 0 {
            if row > 0 {
                target = group[min((row - 1) * columns + column, group.count - 1)]
            } else if groupIndex > 0 {
                let previous = visibleGroups[groupIndex - 1].indices
                let lastRowStart = (previous.count - 1) / columns * columns
                target = previous[min(lastRowStart + column, previous.count - 1)]
            }
        } else if delta > 0 {
            let nextRowStart = (row + 1) * columns
            if nextRowStart < group.count {
                target = group[min(nextRowStart + column, group.count - 1)]
            } else if groupIndex + 1 < visibleGroups.count {
                let next = visibleGroups[groupIndex + 1].indices
                target = next[min(column, next.count - 1)]
            }
        }
        if let target { setIndex(target) }
    }

    func setGridColumnCount(_ count: Int) {
        let count = max(count, 1)
        guard gridColumnCount != count else { return }
        gridColumnCount = count
    }

    private func stepVisible(_ delta: Int) {
        guard !visibleIndices.isEmpty else { return }
        if viewMode == .map {
            if let next = nextOnMap(delta) { setIndex(next) }
            return
        }
        guard let pos = preparedIndex.location(forItemIndex: currentIndex)?.position else {
            setIndex(visibleIndices[0])
            return
        }
        let newPos = min(max(pos + delta, 0), visibleIndices.count - 1)
        setIndex(visibleIndices[newPos])
    }

    func setIndex(_ index: Int) {
        guard !isFileOperationRunning, !items.isEmpty else { return }
        // Plain navigation (click, arrow key) collapses any multi-selection.
        clearSelection()
        let clamped = min(max(index, 0), items.count - 1)
        guard clamped != currentIndex else { return }
        if let from = preparedIndex.location(forItemIndex: currentIndex)?.position,
           let to = preparedIndex.location(forItemIndex: clamped)?.position {
            // A step says where the next one goes; a jump doesn't.
            navigationDirection = abs(to - from) == 1 ? to - from : 0
        }
        currentIndex = clamped
        // Entering a folder moves the photo as a filter does.
        prefetchAroundCurrent(handingOver: true, requestsCurrent: isIsolatedStep && !archiveIsRestoringPosition, inQuickSteps: !isIsolatedStep)
    }

    /// To the first still-visible item after the anchor in the order under review,
    /// whatever its decision. Never wraps: at the end it stays, or falls back to
    /// the closest surviving predecessor when a filter hid the anchor.
    func advanceAfterDecision(
        position: Int?,
        in previousOrder: [Int]
    ) {
        guard !visibleIndices.isEmpty, !previousOrder.isEmpty else { return }
        let position = min(position ?? 0, previousOrder.count - 1)
        func isVisible(_ index: Int) -> Bool { preparedIndex.location(forItemIndex: index) != nil }
        // The map steps only to photos it can show.
        func isReachable(_ index: Int) -> Bool { viewMode == .map ? isOnMap(index) : isVisible(index) }
        let next = previousOrder.dropFirst(position + 1).first(where: isReachable)
            ?? (isVisible(previousOrder[position]) ? previousOrder[position] : nil)
            ?? previousOrder.prefix(position).last(where: isReachable)
            ?? visibleIndices.first
        if let next {
            currentIndex = next
            navigationDirection = 1
            prefetchAroundCurrent(handingOver: true)
        }
    }

    func restoreVisibleCurrentAfterDecision(
        position: Int?,
        in previousOrder: [Int]
    ) {
        guard !visibleIndices.isEmpty else { return }
        let position = position ?? 0
        let start = min(position, previousOrder.count)
        func eligible(_ index: Int) -> Bool {
            preparedIndex.location(forItemIndex: index) != nil
                && (selectedIndices.isEmpty || selectedIndices.contains(index))
        }
        func onMap(_ index: Int) -> Bool { eligible(index) && isOnMap(index) }
        let shown = viewMode == .map
            ? previousOrder.dropFirst(start).first(where: onMap) ?? previousOrder.prefix(start).last(where: onMap) : nil
        let next = shown ?? previousOrder.dropFirst(start).first(where: eligible)
            ?? previousOrder.prefix(start).last(where: eligible)
            ?? visibleIndices.first
        if let next {
            currentIndex = next
            prefetchAroundCurrent(handingOver: true)
        }
    }

    /// Only for a new folder or a closed session: changing Settings never reorders
    /// a review in progress or its rescan.
    func applyReviewDefaults() {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        sort = preferences.defaultSort
        isGroupingEnabled = preferences.isGroupingEnabled
        viewMode = preferences.defaultView
    }

    /// From the map, the Grid key goes to Grid.
    func toggleViewMode() {
        viewMode = (viewMode == .grid) ? .gallery : .grid
    }

    /// Q or T and the toolbar while a folder opens. A remembered folder reserves
    /// its Folders pane in every view.
    func toggleOpeningBrowser() {
        guard case .scanning = phase,
              openingSession?.viewMode.hasBrowser == true || openingSession?.scope != nil else { return }
        showBrowser.toggle()
    }

    /// The Grid must not change the other views' layout invisibly.
    func toggleBrowser() {
        guard viewMode.hasBrowser else { return }
        showBrowser.toggle()
    }

    func toggleZoom(_ mode: ZoomMode) {
        if mode == .actual {
            // S starts one inspection run, centered. Pressing it again returns to Fit
            // and clears the position carried across photos.
            let returnsToFit = isAtActualSize
            actualSizeViewport.reset()
            photoZoomScale = 1
            zoomMode = returnsToFit ? .fit : .actual
            return
        }
        zoomMode = (zoomMode == mode) ? .fit : mode
    }

    var isAtActualSize: Bool {
        zoomMode == .actual && abs(photoZoomScale - 1) < 0.001
    }

    /// Follows the photo on screen. Nil until Fit or Phone has been measured.
    var displayedPhotoZoomScale: CGFloat? {
        if zoomMode == .actual { return photoZoomScale }
        guard galleryActivity.fittedPhotoZoomRevision == currentItem?.contentRevision,
              galleryActivity.fittedPhotoZoomMode == zoomMode else { return nil }
        return galleryActivity.fittedPhotoZoomScale
    }

    func reportFittedPhotoZoomScale(
        _ scale: CGFloat,
        revision: PhotoContentRevision,
        mode: ZoomMode
    ) {
        guard mode != .actual,
              zoomMode == mode,
              currentItem?.contentRevision == revision,
              scale.isFinite, scale > 0 else { return }
        galleryActivity.setFittedPhotoZoomScale(
            ActualSizeGeometry.clampedZoom(scale), revision: revision, mode: mode)
    }

    /// Centers the clicked point. Unlike S, it doesn't reset to the center.
    func zoomToActual(at position: NormalizedImagePosition) {
        actualSizeViewport.request(position: position)
        photoZoomScale = 1
        zoomMode = .actual
    }

    func setPhotoZoomScale(
        _ scale: CGFloat,
        at position: NormalizedImagePosition? = nil,
        viewportAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
    ) {
        let scale = ActualSizeGeometry.clampedZoom(scale)
        if let position {
            actualSizeViewport.request(
                position: position,
                viewportAnchor: viewportAnchor
            )
        }
        photoZoomScale = scale
        zoomMode = .actual
    }

    /// AppKit's pinch is already smooth, so publish only for the footer readout:
    /// Browser and Info must not redraw at the gesture's rate.
    func reportPhotoZoomScaleFromGesture(_ scale: CGFloat, ended: Bool) {
        let scale = ActualSizeGeometry.clampedZoom(scale)
        let now = CFAbsoluteTimeGetCurrent()
        guard ended || now - lastGestureZoomPublication >= 0.05 else { return }
        lastGestureZoomPublication = now
        if abs(photoZoomScale - scale) >= 0.001 { photoZoomScale = scale }
    }

    /// Keeps the inspection point; S is the centered reset.
    func zoomToFit() {
        zoomMode = .fit
    }

    /// `announce: false` for a control that reads its own new value.
    @discardableResult
    func toggleClippingWarnings(announce speaks: Bool = true) -> Bool {
        guard canToggleClippingWarnings else { return false }
        showClippingWarnings.toggle()
        if speaks {
            announce(showClippingWarnings ? L10n.text("Clipping overlay on") : L10n.text("Clipping overlay off"))
        }
        return true
    }

    var canToggleFocusPeaking: Bool { canToggleClippingWarnings }

    /// `announce: false` for a control that reads its own new value.
    @discardableResult
    func toggleFocusPeaking(announce speaks: Bool = true) -> Bool {
        guard canToggleFocusPeaking else { return false }
        showFocusPeaking.toggle()
        if speaks {
            announce(showFocusPeaking ? L10n.text("Focus peaking on") : L10n.text("Focus peaking off"))
        }
        return true
    }

    /// ⌘+ / ⌘− in the Grid view: bigger thumbnails mean fewer per row.
    func zoomGrid(larger: Bool) {
        let next = larger ? gridThumbSize * 1.25 : gridThumbSize / 1.25
        gridThumbSize = min(max(next, 90), 400)
    }

    func prefetchAroundCurrent(handingOver: Bool = false, requestsCurrent: Bool = false, inQuickSteps: Bool = false) {
        if handingOver { neighbourPrefetch.handOver(to: currentItem?.contentRevision) } else { neighbourPrefetch.cancel() }
        guard case .ready = phase, viewMode == .gallery,
              !isPreparingForTermination, !isSessionTransitioning,
              !isChangingRawJPEGPairingMode,
              let position = preparedIndex.location(forItemIndex: currentIndex)?.position else {
            return neighbourPrefetch.retireWindow()
        }
        func neighbours(at offsets: [Int]) -> [PhotoItem] {
            offsets.compactMap { offset in
                let position = position + offset
                guard visibleIndices.indices.contains(position),
                      items.indices.contains(visibleIndices[position]) else { return nil }
                return items[visibleIndices[position]]
            }
        }
        func photos(at offsets: [Int]) -> [PhotoItem] {
            neighbours(at: offsets).filter { $0.mediaKind == .photo && $0.isSupported }
        }
        let offsets = NeighbourPrefetch.offsets(direction: navigationDirection)
        if let session = photosBatch?.mediaSession {
            return neighbourPrefetch.preheat(
                session, assetIDs: neighbours(at: offsets).compactMap { $0.primaryFile.photosMedia?.assetID })
        }
        let current = items.indices.contains(currentIndex) ? items[currentIndex] : nil
        neighbourPrefetch.start(
            .init(current: current, neighbours: photos(at: offsets),
                  actualSizeNeighbours: zoomMode == .actual
                      ? photos(at: NeighbourPrefetch.actualSizeOffsets(direction: navigationDirection)) : nil,
                  sourceAccess: mediaReadAccess),
            requestsCurrent: requestsCurrent && galleryActivity.previewFallbackRevision != current?.contentRevision,
            inQuickSteps: inQuickSteps)
    }
}
