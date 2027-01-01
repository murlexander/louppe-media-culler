import Foundation

/// Measures the photos of the open folder in the background, keeps the evidence
/// and answers which quality warnings a photo has.
@MainActor
final class QualityCueWalk {
    /// The store that owns this. Views follow it, so the next two announce through it.
    unowned var store: SessionStore!
    private(set) var preferences: CameraQualityWarningPreferences { willSet { store.objectWillChange.send() } }
    // Publishes in batches: inserting into a growing @Published dictionary
    // was measured to cost quadratic time.
    private(set) var evidenceByID: [String: QualityCueEvidence] = [:]
    private(set) var checkingIDs: Set<String> = []
    let publication = QualityCuePublication()
    private(set) var isPaused = false { willSet { store.objectWillChange.send() } }
    private let defaults: UserDefaults
    private let usesDefaultMeasurement: Bool
    private let measurement: @Sendable (PhotoItem) async -> QualityCueEvidence
    private var task: Task<Void, Never>?
    private var runID: UUID?
    private var restartRequested = false
    /// Arriving evidence changed what the cue filter matches; `SessionStore` clears
    /// it when it filters.
    var filterIsStale = false
    // One byte per item, in physical item order. The prepared index borrows it
    // only during a synchronous projection: a retained copy would make each
    // accepted evidence edit copy it.
    private var matchCache: [QualityCueMatch]?
    private var isPausedByUser = false
    private var restTask: Task<Void, Never>?
    private var interestGeneration: UInt64 = 0
    private var selectionOrder: [Int]?
    private var selectionCursor = 0
    private let resources: @Sendable () -> QualityCueWorkPolicy.Resources
    private let rest: @Sendable (Duration) async -> Void
    #if LOUPPE_TEST_SEAMS
    private(set) var selectionProbesForTesting = 0
    private(set) var matchBuildsForTesting = 0
    private(set) var matchUpdatesForTesting = 0
    #endif
    private var generation: UInt64 = 0
    private var cursor = 0
    private var photoCount = 0
    private var measuredCount = 0
    private(set) var interestIDs: [String] = []
    /// Tiles on screen register again when this changes.
    private(set) var interestReset: UInt64 = 0
    /// The walk's cheap estimate. Nil uses the thumbnail estimate; with an
    /// injected exact measurement and no estimate, tests walk exactly.
    var approximateMeasurement: (@Sendable (PhotoItem) async -> QualityCueEvidence?)?
    /// Tile interest retries an estimate that returned no source.
    private var deferredIDs: Set<String> = []
    /// One exact measurement per shown photo and session, even when it fails.
    private var exactAttemptIDs: Set<String> = []
    /// The shown photo's exact request in flight, retired when another photo
    /// is shown or none is inspected.
    private var shownRequest: (id: String, task: Task<QualityCueEvidence?, Never>)?
    /// Counts Gallery's published previews. A JPEG XL photo found without a
    /// Fit preview to share waits for the next one instead of decoding.
    private var fitSignal: UInt64 = 0
    private var fitWait: (id: String, signal: UInt64)?
    /// Rebuildable evidence for the open folder, read and written only while
    /// a clipping cue is on. Nil directory: the shared rebuildable cache root.
    private var evidenceCache: QualityCueEvidenceCache?
    private var hasRestoredEvidence = false
    private var flushTask: Task<Void, Never>?
    private var flushID: UUID?
    private var flushDelayTask: Task<Void, Never>?
    var cacheDirectory: URL?
    var flushDelay: Duration = .seconds(10)
    static let approximateBatchSize = 32
    static let restoreBatchSize = 2_048
    static let sweepLimit = 2_048

    init(defaults: UserDefaults, measurement: (@Sendable (PhotoItem) async -> QualityCueEvidence)?,
         resources: @escaping @Sendable () -> QualityCueWorkPolicy.Resources,
         rest: @escaping @Sendable (Duration) async -> Void) {
        self.defaults = defaults
        usesDefaultMeasurement = measurement == nil
        self.measurement = measurement ?? { await QualityCueEvidence.measure($0) }
        self.resources = resources
        self.rest = rest
        preferences = CameraQualityWarningPreferences.load(from: defaults)
    }

    func evidence(for item: PhotoItem) -> QualityCueEvidence? {
        guard let evidence = evidenceByID[item.id],
              evidence.revision == item.contentRevision else { return nil }
        return evidence
    }

    func warnings(for item: PhotoItem) -> [CameraQualityWarning] {
        CameraQualityWarning.warnings(
            for: item, analysis: evidence(for: item)?.analysis,
            preferences: preferences
        )
    }

    private func match(
        for item: PhotoItem,
        preferences: CameraQualityWarningPreferences
    ) -> QualityCueMatch {
        guard preferences.hasEnabledRules, item.mediaKind == .photo else { return [] }
        // The index holds only revision-accepted evidence: replacing items or a
        // changed source clears it and the masks together, so no revision check here.
        return CameraQualityWarning.matchingKinds(
            for: item, analysis: preferences.needsHistogram ? evidenceByID[item.id]?.analysis : nil,
            preferences: preferences
        )
    }

    func matches() -> [QualityCueMatch] {
        if let matchCache { return matchCache }
        // Read observable preferences once, outside the per-photo loop.
        let preferences = preferences
        let matches = store.items.map { match(for: $0, preferences: preferences) }
        matchCache = matches
        #if LOUPPE_TEST_SEAMS
        matchBuildsForTesting += 1
        #endif
        return matches
    }

    var coverageSummary: String {
        return L10n.plural("Image checks: %@ of %lld photos. Some cues may be unavailable.", photoCount, arguments: [L10n.number(measuredCount)])
    }

    func updatePreferences(_ value: CameraQualityWarningPreferences) {
        guard value != preferences else { return }
        matchCache = nil
        preferences = value
        value.save(to: defaults)
        if !store.filter.selectedQualityCues.isEmpty { store.applyFilter() }
        availabilityDidChange()
    }

    func reloadPreferences() {
        let value = CameraQualityWarningPreferences.load(from: defaults)
        guard value != preferences else { return }
        matchCache = nil
        preferences = value
        if !store.filter.selectedQualityCues.isEmpty { store.applyFilter() }
        availabilityDidChange()
    }

    /// Cues off stop the walk and retire pending snapshot writes; cues on write
    /// the evidence kept in memory meanwhile.
    private func availabilityDidChange() {
        if preferences.needsHistogram {
            start()
            flush(immediately: false)
        } else {
            pause()
        }
    }

    /// One priority list, not a task per tile.
    func prioritize(for item: PhotoItem) {
        interestIDs.removeAll { $0 == item.id }
        interestIDs.insert(item.id, at: 0)
        if interestIDs.count > 64 { interestIDs.removeLast() }
        // The tile's thumbnail may have arrived since the walk passed it.
        deferredIDs.remove(item.id)
        if evidence(for: item) == nil { wake() }
    }

    /// The walk estimates from thumbnails unless a test injected only an
    /// exact measurement.
    private var isApproximate: Bool {
        usesDefaultMeasurement || approximateMeasurement != nil
    }

    /// Gallery shows the current photo; in Grid, Info draws a histogram for
    /// one inspected photo only (`MetadataPanel.showsHistogram`).
    private var showsExact: Bool {
        store.viewMode == .gallery || (store.showMetadataPanel && store.selectedIndices.count <= 1)
    }

    /// Once per shown photo: in Gallery, or beside Info, whose histogram asks for
    /// the same result.
    private func wantsExact(at index: Int, evidence: QualityCueEvidence?) -> Bool {
        guard index == store.currentIndex, showsExact, evidence?.isApproximate != false else { return false }
        let id = store.items[index].id
        if let wait = fitWait, wait.id == id, wait.signal == fitSignal { return false }
        return !exactAttemptIDs.contains(id)
    }

    /// Retires an exact request for a photo no longer shown and points the walk at
    /// the one shown now.
    func shownPhotoDidChange() {
        if let shown = shownRequest,
           !(showsExact && store.items.indices.contains(store.currentIndex) && store.items[store.currentIndex].id == shown.id) {
            shown.task.cancel()
            shownRequest = nil
        }
        fitWait = nil
        // The running batch may hold this photo as an estimate: end it early.
        if needsMeasurement(at: store.currentIndex)
            || (store.items.indices.contains(store.currentIndex) && checkingIDs.contains(store.items[store.currentIndex].id)) {
            wake()
        }
    }

    func selectionDidChange() {
        selectionOrder = nil
        selectionCursor = 0
        // Info inspects one photo only: the count decides its exact measurement.
        shownPhotoDidChange()
        if store.selectedIndices.contains(where: { needsMeasurement(at: $0) }) { wake() }
    }

    /// Gallery's Fit is there to share: a waiting exact cue asks again.
    func fitPreviewDidArrive() {
        fitSignal &+= 1
        if fitWait != nil, needsMeasurement(at: store.currentIndex) { wake() }
    }

    func itemsDidChange() {
        invalidate()
        interestReset &+= 1
    }

    private func needsMeasurement(at index: Int) -> Bool {
        guard store.items.indices.contains(index) else { return false }
        let item = store.items[index]
        guard item.mediaKind == .photo, item.isSupported, !checkingIDs.contains(item.id) else { return false }
        let evidence = evidence(for: item)
        guard isApproximate else { return evidence == nil }
        return wantsExact(at: index, evidence: evidence)
            || (evidence == nil && !deferredIDs.contains(item.id))
    }

    /// Also starts a finished walk again: a shown photo still needs its exact
    /// measurement.
    private func wake() {
        interestGeneration &+= 1
        restTask?.cancel()
        if task == nil, store.sourceFolder != nil { start() }
    }

    /// The user's own Pause stays separate from automatic suspension.
    func pause(userInitiated: Bool = false) {
        if userInitiated { isPausedByUser = true }
        generation &+= 1
        restartRequested = false
        task?.cancel()
        restTask?.cancel()
        // Keep the task and its lease until the group exits: an immediate Resume
        // must not add a pair while cancelled measurements still retire.
        checkingIDs.removeAll(keepingCapacity: true)
        cursor = 0
        selectionOrder = nil
        selectionCursor = 0
        if filterIsStale, case .ready = store.phase, !store.itemStructureNeedsRebuild {
            store.applyFilter(preservingCurrent: true)
        }
        if !isPaused { isPaused = true }
        // Pause, file work, Close and Quit keep what was measured so far.
        flush(immediately: true)
    }

    func resume() {
        isPausedByUser = false
        start()
    }

    func invalidate(keepingPaused: Bool = false) {
        filterIsStale = false
        pause()
        publication.objectWillChange.send()
        evidenceByID.removeAll()
        hasRestoredEvidence = false
        deferredIDs.removeAll()
        exactAttemptIDs.removeAll()
        fitWait = nil
        matchCache = nil
        measuredCount = 0
        photoCount = store.items.reduce(0) { $0 + ($1.mediaKind == .photo ? 1 : 0) }
        interestIDs = []
        isPaused = keepingPaused || isPausedByUser
    }

    /// For replaced items whose content didn't change: a measurement of the same
    /// revision stays valid.
    func keep(_ evidence: [String: QualityCueEvidence]) {
        for item in store.items {
            guard let retained = evidence[item.id], retained.revision == item.contentRevision else { continue }
            evidenceByID[item.id] = retained
            if retained.sampleCount > 0 { measuredCount += 1 }
        }
    }

    /// Persisted evidence first, then thumbnail estimates in batches and the shown
    /// photo measured exactly, with adaptive rest between batches. The selection
    /// keeps its cursor, so Select All never restarts an O(n) walk.
    func start() {
        guard store.photosBatch?.mediaSession == nil, case .ready = store.phase, !store.isFileOperationRunning,
              preferences.needsHistogram, !isPausedByUser else { return }
        if let task {
            if task.isCancelled { restartRequested = true }
            return
        }
        if isPaused { isPaused = false }
        let generation = generation
        let runID = UUID()
        self.runID = runID
        let authority = store.mediaReadAccess
        // Nil: a JPEG XL photo in Gallery whose Fit preview is not there yet.
        let measure: @Sendable (PhotoItem, _ sharesGalleryFit: Bool) async -> QualityCueEvidence?
        if usesDefaultMeasurement {
            measure = { item, sharesGalleryFit in
                sharesGalleryFit ? await QualityCueEvidence.measureSharedFit(item, sourceAccess: authority)
                    : await QualityCueEvidence.measure(item, sourceAccess: authority)
            }
        } else {
            let injected = measurement
            measure = { item, _ in await injected(item) }
        }
        let approximate: @Sendable (PhotoItem) async -> QualityCueEvidence?
        if let injected = approximateMeasurement {
            approximate = injected
        } else {
            approximate = { await QualityCueEvidence.approximate($0, sourceAccess: authority) }
        }
        let rest = rest
        let lease = store.sourceFolderAccess?.makeIndependentAccess()
        task = Task { @MainActor [weak self] in
            defer {
                lease?.stop()
                self?.finishRun(runID)
            }
            guard await self?.restoreEvidence(generation: generation) == true else { return }
            var lastFilterRefresh = ContinuousClock.now
            while !Task.isCancelled {
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                      !Task.isCancelled else { return }
                guard let self else { break }
                // Nobody else may hold the store while this batch is measured.
                let store = self.store!
                defer { withExtendedLifetime(store) {} }
                let cursors = (self.cursor, self.selectionCursor)
                guard let batch = self.nextBatch(generation: generation) else { break }
                if batch.isEmpty {
                    // The bounded sweep passed only measured photos so far.
                    guard self.cursor < store.items.count else { break }
                    await Task.yield()
                    continue
                }
                let interestGeneration = self.interestGeneration
                let workStart = ContinuousClock.now
                let shown = self.isApproximate ? batch.first(where: \.exact) : nil
                let shownTask = shown.map { request in
                    Task.detached(priority: .utility) { await measure(request.item, request.sharesGalleryFit) }
                }
                if let shown, let shownTask { self.shownRequest = (shown.item.id, shownTask) }
                let fitSignal = self.fitSignal
                // Two at a time. The batch ends as soon as the hand moves or a photo
                // comes into view, so what it measured shows at once and the shown
                // photo goes next. Two photos always get through.
                let results = await withTaskGroup(of: (Request, QualityCueEvidence?).self) { group in
                    var results: [(Request, QualityCueEvidence?)] = []
                    var next = 0
                    repeat {
                        while next < batch.count, next - results.count < 2, !Task.isCancelled,
                              next < 2 || (self.interestGeneration == interestGeneration
                                && ForegroundWorkCoordinator.shared.shouldAdmitBackgroundWork(deferredSince: .now)) {
                            let request = batch[next]
                            next += 1
                            group.addTask(priority: .utility) {
                                guard request.exact else {
                                    return (request, await approximate(request.item))
                                }
                                guard let shownTask else { return (request, await measure(request.item, false)) }
                                return (request, await withTaskCancellationHandler { await shownTask.value }
                                    onCancel: { shownTask.cancel() })
                            }
                        }
                        if let result = await group.next() { results.append(result) }
                    } while results.count < next
                    return results
                }
                if results.count < batch.count, self.generation == generation {
                    // The next batch passes the measured ones again and finds the others.
                    for request in batch { self.checkingIDs.remove(request.item.id) }
                    (self.cursor, self.selectionCursor) = cursors
                }
                let retired = shownTask?.isCancelled == true
                if let shownTask, self.shownRequest?.task == shownTask { self.shownRequest = nil }
                guard !Task.isCancelled, self.generation == generation else { return }
                var measured: [(String, QualityCueEvidence)] = []
                for (request, evidence) in results {
                    self.checkingIDs.remove(request.item.id)
                    if request.exact, shownTask != nil, evidence == nil || (retired && evidence?.sampleCount == 0) {
                        // Retired, or no Fit preview to share yet: not an
                        // attempt. Gallery's next preview asks again; outside
                        // Gallery the next batch measures without it.
                        if !retired, store.viewMode == .gallery {
                            self.fitWait = (request.item.id, fitSignal)
                        }
                        continue
                    }
                    if request.exact, self.isApproximate {
                        self.exactAttemptIDs.insert(request.item.id)
                    }
                    if let evidence {
                        measured.append((request.item.id, evidence))
                    } else {
                        self.deferredIDs.insert(request.item.id)
                    }
                }
                if !measured.isEmpty {
                    self.publication.objectWillChange.send()
                    self.apply(measured, persisting: true)
                    self.flush(immediately: false)
                }
                if self.filterIsStale, lastFilterRefresh.duration(to: .now) >= .milliseconds(100) {
                    store.applyFilter(preservingCurrent: true)
                    lastFilterRefresh = .now
                }
                if self.interestGeneration == interestGeneration {
                    // Known matches show before a long rest or the next RAW batch.
                    if self.filterIsStale {
                        store.applyFilter(preservingCurrent: true)
                        lastFilterRefresh = .now
                    }
                    let duration = QualityCueWorkPolicy.rest(
                        after: workStart.duration(to: .now), resources: self.resources())
                    let sleeper = Task { await rest(duration) }
                    self.restTask = sleeper
                    await withTaskCancellationHandler {
                        await sleeper.value
                    } onCancel: {
                        sleeper.cancel()
                    }
                    self.restTask = nil
                }
            }
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            if self.filterIsStale { store.applyFilter(preservingCurrent: true) }
        }
    }

    private func finishRun(_ runID: UUID) {
        guard self.runID == runID else { return }
        task = nil
        self.runID = nil
        restTask = nil
        let restart = restartRequested
        restartRequested = false
        if restart { start() }
    }

    /// Exact evidence always wins: an estimate or a failed measurement never
    /// replaces evidence with samples. The caller publishes.
    private func apply(_ results: some Sequence<(String, QualityCueEvidence)>, persisting: Bool) {
        let items = store.items
        let preferences = preferences
        let selectedCues = QualityCueMatch(store.filter.selectedQualityCues)
        for (id, evidence) in results {
            guard let index = store.preparedIndex.itemIndex(forID: id),
                  items[index].contentRevision == evidence.revision else { continue }
            let existing = evidenceByID[id]
            if let existing, existing.sampleCount > 0,
               evidence.sampleCount == 0 || (evidence.isApproximate && !existing.isApproximate) { continue }
            let previouslyMatched = !selectedCues.isEmpty
                && !(matchCache?[index] ?? match(for: items[index], preferences: preferences))
                    .intersection(selectedCues).isEmpty
            let wasMeasured = (existing?.sampleCount ?? 0) > 0
            let isMeasured = evidence.sampleCount > 0
            if items[index].mediaKind == .photo, wasMeasured != isMeasured {
                measuredCount += isMeasured ? 1 : -1
            }
            evidenceByID[id] = evidence
            if persisting { evidenceCache?.record(evidence, for: items[index]) }
            if matchCache != nil || !selectedCues.isEmpty {
                let matches = match(for: items[index], preferences: preferences)
                if matchCache != nil {
                    matchCache?[index] = matches
                    #if LOUPPE_TEST_SEAMS
                    matchUpdatesForTesting += 1
                    #endif
                }
                let currentlyMatches = !matches.intersection(selectedCues).isEmpty
                if !selectedCues.isEmpty, previouslyMatched != currentlyMatches {
                    filterIsStale = true
                }
            }
        }
    }

    /// Applies this folder's persisted evidence, read off the main actor, in a few
    /// large publications. False when the walk was paused or superseded meanwhile.
    private func restoreEvidence(generation: UInt64) async -> Bool {
        guard !hasRestoredEvidence else { return true }
        let store = store!
        defer { withExtendedLifetime(store) {} }
        // A walk paused before it ran reads no snapshot.
        guard !Task.isCancelled, self.generation == generation, preferences.needsHistogram
        else { return false }
        guard let folder = store.sourceFolder else {
            evidenceCache = nil
            hasRestoredEvidence = true
            return true
        }
        let identity = store.persistenceAccess?.folderIdentity
        let directory = cacheDirectory
        let existing = evidenceCache
        let items = store.items
        let known = evidenceByID
        let isPartOfFolder = store.fileSelection != nil
        let loading = Task.detached(priority: .utility) { () -> (QualityCueEvidenceCache?, [(String, QualityCueEvidence)])? in
            guard !Task.isCancelled else { return nil }
            // A folder left a moment ago may still hold unsaved evidence:
            // `open` returns that instance instead of an older snapshot.
            let cache = existing.flatMap { $0.serves(folder: folder, folderIdentity: identity, cacheDirectory: directory) ? $0 : nil }
                ?? QualityCueEvidenceCache.open(folder: folder, folderIdentity: identity, cacheDirectory: directory)
            let hits = cache?.evidence(for: items, excluding: known, keepsOtherFiles: isPartOfFolder,
                                       isCancelled: { Task.isCancelled }) ?? []
            if !hits.isEmpty, !Task.isCancelled { cache?.noteUsed() }
            return (cache, hits)
        }
        let loaded = await withTaskCancellationHandler { await loading.value } onCancel: { loading.cancel() }
        guard let (cache, hits) = loaded else { return false }
        // A superseded walk keeps the snapshot it read for the same folder.
        if store.sourceFolder == folder {
            // Evidence kept in memory while cues were off is written, not dropped.
            if evidenceCache !== cache { flush(immediately: true) }
            evidenceCache = cache
        }
        guard !Task.isCancelled, self.generation == generation else { return false }
        var start = 0
        while start < hits.count {
            let end = min(start + Self.restoreBatchSize, hits.count)
            publication.objectWillChange.send()
            apply(hits[start..<end], persisting: false)
            start = end
            if start < hits.count {
                await Task.yield()
                guard !Task.isCancelled, self.generation == generation else { return false }
            }
        }
        hasRestoredEvidence = true
        // A selected cue filter shows restored matches before any measuring.
        if filterIsStale { store.applyFilter(preservingCurrent: true) }
        return true
    }

    /// Coalesces snapshot writes; `immediately` also ends a pending delay. With
    /// clipping cues off, unsaved evidence stays in memory until they are on.
    private func flush(immediately: Bool) {
        guard preferences.needsHistogram else {
            flushTask?.cancel()
            flushDelayTask?.cancel()
            flushTask = nil
            flushDelayTask = nil
            flushID = nil
            return
        }
        guard let cache = evidenceCache, cache.hasUnsavedChanges else { return }
        let previous = flushTask
        if immediately { flushDelayTask?.cancel() } else if previous != nil { return }
        let id = UUID()
        flushID = id
        let delay = immediately ? nil : Task { [delay = flushDelay] in
            _ = try? await Task.sleep(for: delay)
        }
        flushDelayTask = delay
        flushTask = Task { @MainActor [weak self] in
            // Cancellation retires this write and the ones it waits for.
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            await delay?.value
            if !Task.isCancelled, self?.preferences.needsHistogram != false {
                let write = Task.detached(priority: .utility) {
                    if !Task.isCancelled { _ = cache.flush() }
                }
                await withTaskCancellationHandler { await write.value } onCancel: { write.cancel() }
            }
            guard let self, self.flushID == id else { return }
            self.flushTask = nil
            self.flushDelayTask = nil
            // Evidence recorded while the snapshot was being written.
            self.flush(immediately: false)
        }
    }

    private struct Request: Sendable {
        let item: PhotoItem
        /// The full measurement for the shown photo; otherwise the estimate.
        let exact: Bool
        /// A JPEG XL photo shown in Gallery: measured from Gallery's Fit
        /// preview only, so the photo is not decoded a second time.
        let sharesGalleryFit: Bool
    }

    /// The shown photo's exact measurement with at most one other photo, else a
    /// batch of thumbnail estimates. A whole-image photo goes alone: its decode
    /// shares lanes with Gallery's Fit, and its missing thumbnail decodes whole.
    private func nextBatch(generation: UInt64) -> [Request]? {
        guard self.generation == generation else { return nil }
        let approximates = isApproximate
        var batch: [Request] = []
        var capacity = 2
        /// False only when a whole-image photo must wait for the next batch,
        /// so a cursor does not step past it.
        @discardableResult func append(_ index: Int) -> Bool {
            guard batch.count < capacity, store.items.indices.contains(index) else { return true }
            let item = store.items[index]
            guard item.mediaKind == .photo, item.isSupported,
                  !checkingIDs.contains(item.id),
                  !batch.contains(where: { $0.item.id == item.id }) else { return true }
            let evidence = evidence(for: item)
            let exact: Bool
            if !approximates {
                guard evidence == nil else { return true }
                exact = true
            } else if wantsExact(at: index, evidence: evidence) {
                exact = true
            } else {
                guard evidence == nil, !deferredIDs.contains(item.id) else { return true }
                exact = false
            }
            let wholeImage = ImagePipeline.decodesWholeImage(item)
            if wholeImage {
                guard batch.isEmpty else { return false }
                capacity = 1
            } else if !exact, batch.isEmpty {
                capacity = Self.approximateBatchSize
            }
            batch.append(Request(item: item, exact: exact, sharesGalleryFit:
                exact && store.viewMode == .gallery && wholeImage))
            return true
        }
        append(store.currentIndex)
        if selectionOrder == nil {
            selectionOrder = Array(store.selectedIndices)
            selectionCursor = 0
        }
        while batch.count < capacity, let order = selectionOrder,
              selectionCursor < order.count {
            let index = order[selectionCursor]
            #if LOUPPE_TEST_SEAMS
            selectionProbesForTesting += 1
            #endif
            guard append(index) else { break }
            selectionCursor += 1
        }
        for id in interestIDs {
            if let index = store.preparedIndex.itemIndex(forID: id) { append(index) }
            if batch.count == capacity { break }
        }
        for offset in [1, -1, 2, -2, 3] { append(store.currentIndex + offset) }
        // Bounded per turn: a restored folder has thousands of measured photos.
        var probes = 0
        while batch.count < capacity, cursor < store.items.count,
              probes < Self.sweepLimit, append(cursor) {
            cursor += 1
            probes += 1
        }
        for request in batch { checkingIDs.insert(request.item.id) }
        return batch
    }

#if LOUPPE_TEST_SEAMS
    var coverageCountsForTesting: (measured: Int, total: Int) {
        (measuredCount, photoCount)
    }

    var evidenceCacheForTesting: QualityCueEvidenceCache? { evidenceCache }
    var isIdleForTesting: Bool { task == nil }

    func flushForTesting() async {
        flush(immediately: true)
        while let task = flushTask {
            await task.value
            if flushTask == task { return }
        }
    }
#endif
}
