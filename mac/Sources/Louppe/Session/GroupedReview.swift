import Foundation

/// Duplicates, similar photos and bursts as groups of the filtered session. It
/// stands apart from sort grouping, so leaving it restores the exact normal order.
@MainActor
final class GroupedReview {
    typealias Mode = DuplicateBurstAnalysis.ReviewMode
    typealias Grouping = @Sendable (DuplicateBurstAnalysis.Result, Mode, Int, TimeInterval) async throws -> [DuplicateBurstAnalysis.Group]

    enum AnalysisState: Equatable {
        case idle, analyzing, ready
    }

    /// The store that owns this. Views follow it, so the next four announce through it.
    unowned var store: SessionStore!
    private(set) var mode: Mode = .off { willSet { store.objectWillChange.send() } }
    private(set) var state: AnalysisState = .idle { willSet { store.objectWillChange.send() } }
    /// A perceptual hash distance; lower is stricter.
    private(set) var visualDistance = 8 { willSet { store.objectWillChange.send() } }
    /// Still photos at most this far apart form one burst; videos never do.
    private(set) var burstInterval: TimeInterval = 2 { willSet { store.objectWillChange.send() } }

    private static let burstIntervalKey = "review.burstGroupingInterval"
    private let defaults: UserDefaults
    private let group: Grouping
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var requestedMode: Mode?
    private var requestAnchor: Anchor?
    private var result: DuplicateBurstAnalysis.Result?
    /// Membership depends on analysis and sensitivity, never on marks, sorting or
    /// the filter, so those only project it instead of searching hashes again.
    private var finished: (mode: Mode, distance: Int, interval: TimeInterval, groups: [DuplicateBurstAnalysis.Group])?
    /// Revisions when analysis began. A late result can't land after a same-path
    /// replacement, a rescan or another pairing projection.
    private var revisions: [String: PhotoContentRevision] = [:]

    /// Where the photographer was. Someone who has moved on since a request isn't
    /// pulled into it.
    private struct Anchor: Equatable {
        let currentItemID: String?
        let selectedItemIDs: Set<String>
    }

    private var anchor: Anchor {
        Anchor(currentItemID: store.currentItemID, selectedItemIDs: store.selectionState.itemIDs)
    }

    init(defaults: UserDefaults, grouping: @escaping Grouping) {
        self.defaults = defaults
        group = grouping
        if let saved = defaults.object(forKey: Self.burstIntervalKey) as? Double, saved.isFinite {
            burstInterval = Self.clamped(saved)
        }
    }

    private static func clamped(_ interval: TimeInterval) -> TimeInterval {
        min(max(interval, CaptureBurstIntervalInput.range.lowerBound), CaptureBurstIntervalInput.range.upperBound)
    }

    var isActive: Bool { mode != .off }
    var isAnalyzing: Bool { state == .analyzing }

    /// While another sensitivity or mode is pending, the finished groups stay.
    var shownGroups: [DuplicateBurstAnalysis.Group]? {
        guard isActive, let finished, finished.mode == mode else { return nil }
        return finished.groups
    }

    // MARK: - Commands

    private var canStart: Bool {
        guard case .ready = store.phase else { return false }
        return !store.isFileOperationRunning && !store.isXMPPublicationRunning
    }

    /// One local, cancellable pass that leaves the layout alone. Its result serves
    /// every review mode until the items or a file's content change.
    func analyze() {
        guard canStart, !store.items.isEmpty else { return }
        begin(isActive ? mode : nil)
    }

    /// Exact, visual and capture-time evidence never mix in one list. A missing
    /// analysis runs first and applies only to the session that asked for it.
    func enter(_ mode: Mode) {
        guard mode != .off else { return exit() }
        guard canStart, mode != .exactDuplicates || store.canFindExactDuplicates else { return }
        guard let result, result.supports(mode), matchesItems(revisions) else { return begin(mode) }
        guard hasFinished(mode) else { return begin(mode, reusing: result) }
        cancelAnalysis()
        self.mode = mode
        store.applyFilter()
    }

    func exit() {
        cancelAnalysis()
        guard isActive else { return }
        mode = .off
        store.applyFilter()
    }

    /// The sensitivity goes back to that of the groups still shown.
    func cancelAnalysis() {
        guard isAnalyzing else { return }
        stopTask()
        if let finished, finished.mode == mode {
            if mode == .captureBursts {
                burstInterval = finished.interval
                defaults.set(finished.interval, forKey: Self.burstIntervalKey)
            } else if mode == .likelySimilarPhotos {
                visualDistance = finished.distance
            }
        }
        settle()
    }

    func setVisualDistance(_ distance: Int) {
        let distance = min(max(distance, 3), 16)
        guard visualDistance != distance else { return }
        visualDistance = distance
        if mode == .likelySimilarPhotos, let result { begin(mode, reusing: result) }
    }

    func setBurstInterval(_ interval: TimeInterval) {
        guard interval.isFinite else { return }
        let interval = Self.clamped(interval)
        guard burstInterval != interval else { return }
        burstInterval = interval
        defaults.set(interval, forKey: Self.burstIntervalKey)
        if mode == .captureBursts, let result { begin(mode, reusing: result) }
    }

    // MARK: - Analysis

    private func hasFinished(_ mode: Mode) -> Bool {
        guard let finished, finished.mode == mode else { return false }
        switch mode {
        case .captureBursts: return finished.interval == burstInterval
        case .likelySimilarPhotos: return finished.distance == visualDistance
        case .exactDuplicates: return true
        case .off: return false
        }
    }

    /// Analyzes the files unless an earlier result serves `mode`, then groups them.
    private func begin(_ mode: Mode?, reusing known: DuplicateBurstAnalysis.Result? = nil) {
        // Exact and similar groups need original bytes. Bursts use dates Photos
        // already knows, so they need no download.
        guard known != nil || store.canCompareFiles || mode == .captureBursts else { return }
        stopTask()
        let analysisMode: DuplicateBurstAnalysis.AnalysisMode = mode == .captureBursts ? .captureBursts : .all
        var inputs: [DuplicateBurstAnalysis.Input] = []
        if known == nil {
            inputs = DuplicateBurstAnalysis.inputs(from: store.items, mode: analysisMode)
            revisions = Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0.contentRevision) })
        }
        requestedMode = mode
        requestAnchor = anchor
        state = .analyzing
        // Captures the store, not this: this could outlive the store it doesn't own.
        task = Task.detached(priority: .utility) { [weak store, inputs, revisions, generation, group,
                                                    interval = burstInterval, distance = visualDistance] in
            do {
                let result = try known ?? DuplicateBurstAnalysis.analyze(inputs, mode: analysisMode)
                try Task.checkCancellation()
                var groups: [DuplicateBurstAnalysis.Group]?
                if let mode { groups = try await group(result, mode, distance, interval) }
                try Task.checkCancellation()
                await MainActor.run { [weak store, groups] in
                    store?.groupedReview.finish(result, generation: generation, mode: mode, revisions: revisions,
                                                groups: groups, distance: distance, interval: interval)
                }
            } catch {
                await MainActor.run { [weak store] in store?.groupedReview.finishCancellation(generation: generation) }
            }
        }
    }

    private func finish(_ result: DuplicateBurstAnalysis.Result, generation: UInt64, mode requestedMode: Mode?,
                        revisions: [String: PhotoContentRevision], groups: [DuplicateBurstAnalysis.Group]?,
                        distance: Int, interval: TimeInterval) {
        guard generation == self.generation else { return }
        guard matchesItems(revisions) else { return invalidate(rebuildLayout: true) }
        task = nil
        self.result = result
        let hasStayed = requestAnchor == anchor
        if let requestedMode, let groups {
            let sensitivityChanged = (requestedMode == .captureBursts && interval != burstInterval)
                || (requestedMode == .likelySimilarPhotos && distance != visualDistance)
            if sensitivityChanged {
                if hasStayed || mode == requestedMode { begin(requestedMode, reusing: result) }
                else { state = .ready }
                return
            }
            if hasStayed || !isActive || mode == requestedMode {
                finished = (requestedMode, distance, interval, groups)
            }
        } else {
            finished = nil
        }
        state = .ready
        if let requestedMode, hasStayed { mode = requestedMode }
        if isActive { store.applyFilter(preservingCurrent: true) }
    }

    private func finishCancellation(generation: UInt64) {
        guard generation == self.generation else { return }
        task = nil
        settle()
    }

    private func settle() { state = result == nil ? .idle : .ready }

    private func stopTask() {
        generation &+= 1
        task?.cancel()
        task = nil
    }

    private func matchesItems(_ revisions: [String: PhotoContentRevision]) -> Bool {
        guard revisions.count == store.items.count else { return false }
        return store.items.allSatisfy { revisions[$0.id] == $0.contentRevision }
    }

    /// Structural changes must not let an old detached read appear as current.
    func invalidate(rebuildLayout: Bool) {
        stopTask()
        result = nil
        finished = nil
        revisions = [:]
        state = .idle
        let wasActive = isActive
        mode = .off
        if rebuildLayout, wasActive, !store.items.isEmpty { store.applyFilter() }
    }

    /// A header recheck changes dates, never bytes: exact and similar groups
    /// hold, and bursts are grouped again while the finished ones stay shown.
    /// A request that was running starts again.
    func refreshDates() {
        let wasRunning = isAnalyzing
        let requested = wasRunning ? requestedMode : nil
        let previousAnchor = requestAnchor
        defer { if wasRunning { requestAnchor = previousAnchor } }
        // Shown bursts can't wait behind a request for another mode.
        let needsNewAnalysis = requested.map {
            $0 != mode && mode == .captureBursts || result?.supports($0) != true
        } ?? false
        guard !needsNewAnalysis, let result, matchesItems(revisions),
              let dates = try? DuplicateBurstAnalysis.analyze(
                DuplicateBurstAnalysis.inputs(from: store.items, mode: .captureBursts), mode: .captureBursts) else {
            invalidate(rebuildLayout: true)
            if wasRunning { begin(requested) }
            return
        }
        let refreshed = DuplicateBurstAnalysis.Result(
            exactDuplicateItemSets: result.exactDuplicateItemSets, visualFingerprints: result.visualFingerprints,
            burstCandidates: dates.burstCandidates, analyzedExactFileCount: result.analyzedExactFileCount,
            analyzedVisualPhotoCount: result.analyzedVisualPhotoCount, analysisMode: result.analysisMode)
        let regrouped = requested ?? (mode == .captureBursts ? mode : nil)
        if regrouped == nil { cancelAnalysis() }
        self.result = refreshed
        if mode != .captureBursts, finished?.mode == .captureBursts { finished = nil }
        if let regrouped { begin(regrouped, reusing: refreshed) }
    }

    // MARK: - Texts

    var emptyTitle: String {
        switch mode {
        case .exactDuplicates:
            return L10n.text("No exact duplicates in this view")
        case .likelySimilarPhotos:
            return L10n.text("No likely similar photos in this view")
        case .captureBursts:
            return L10n.text("No capture bursts in this view")
        case .off:
            return ""
        }
    }

    var emptyDescription: String {
        let filterNote = store.filter.isActive
            ? L10n.text(" Try adjusting the normal filter to include more media.")
            : ""
        switch mode {
        case .exactDuplicates:
            return L10n.text("Louppe found no verified byte-identical files to group.")
                + filterNote
        case .likelySimilarPhotos:
            return L10n.text("No likely preview matches found. Similarity is a review aid, not proof.")
                + filterNote
        case .captureBursts:
            return L10n.text("No still-photo capture times were within the selected burst interval.")
                + filterNote
        case .off:
            return ""
        }
    }

    var burstCoverageSummary: String {
        // Filter reads this on every keystroke, so one pass that copies no item.
        let items = store.items
        var photos = 0, dated = 0, inferred = 0
        for index in items.indices where items[index].mediaKind == .photo {
            photos += 1
            guard items[index].captureDate != nil else { continue }
            dated += 1
            if items[index].captureDateEvidence?.isInferred ?? true { inferred += 1 }
        }
        return L10n.text("Photo dates: \(L10n.number(dated)) of \(L10n.number(photos)); \(L10n.number(inferred)) inferred. Missing dates are excluded.")
    }

    var analysisSummary: String {
        guard let result else {
            return L10n.text("Analyze this folder locally to find exact duplicates, likely similar photos, and capture bursts.")
        }
        if result.analysisMode == .captureBursts { return burstCoverageSummary }
        return L10n.plural(
            "Local analysis complete: %lld possible duplicate files checked; %lld photo previews compared.",
            counts: [result.analyzedExactFileCount, result.analyzedVisualPhotoCount]
        )
    }
}
