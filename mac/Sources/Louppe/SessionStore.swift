import Foundation
import AppKit
import Combine
import Observation
import OSLog
import os

enum ViewMode: String, CaseIterable, Sendable {
    case gallery
    case grid
    case map

    /// Views a folder can start in. The map shows part of a folder and needs
    /// Apple's map, so it is always the photographer's own step.
    static let startingViews: [ViewMode] = [.gallery, .grid]

    /// Grid shows every thumbnail itself; the others keep the Browser beside them.
    var hasBrowser: Bool { self != .grid }
}

enum AppPhase {
    case welcome
    case scanning(found: Int)
    case ready
}

enum ZoomMode {
    case fit      // fill the pane
    case actual   // 100%, scrollable
    case small    // phone-sized preview
}

enum DuplicateBurstAnalysisState: Equatable, Sendable {
    case idle
    case analyzing
    case ready
}

/// One source of truth for filesystem operations that must not overlap or be
/// interrupted by Quit, folder replacement, or updater installation.
enum FileOperationKind: Equatable, Sendable {
    case cleanUp
    case exportCopy
    case exportMove
    case organizeSource
    case renameSource
    case photosOrganization
    case photosDeletion
}

enum SessionEmptyReason: Equatable, Sendable {
    case trashedUndoable
    case deletedFromPhotos
    case movedOut
    case unavailableAfterFailedRestore
}

enum XMPPublicationLifecycleState: Equatable, Sendable {
    case idle
    case preflighting(done: Int, total: Int)
    case awaitingConfirmation(XMPPublicationPlan)
    case publishing(done: Int, total: Int)
    case cancelling
    case finished(XMPPublicationResult)
    case failed(String)
}

enum XMPConflictResolutionChoice: String, Equatable, Hashable, Sendable {
    case skip
    case useRAW
    case useJPEG
}

/// Freeze mutable file metadata at the save boundary. The heavier entry and
/// retained-file reconciliation can then run without occupying the UI actor.
struct SessionSnapshotCapture: Sendable {
    struct File: Sendable {
        let metadata: PhotoFileMetadataSnapshot
        let identity: FileOperationJournal.FileIdentity?
    }

    let sourcePath: String
    let files: [File]
    let retainedEntries: [SessionEntry]
    let originPaths: [String: Data]
    let contentProofs: [String: SessionContentProof]
    let recoveryEntries: [SessionRecoveryEntry]

    @MainActor init(
        sourcePath: String,
        items: [PhotoItem],
        retainedEntries: [SessionEntry],
        originPaths: [String: Data],
        contentProofs: [String: SessionContentProof] = [:],
        recoveryEntries: [SessionRecoveryEntry] = []
    ) {
        var files = [File]()
        files.reserveCapacity(items.count)
        for item in items {
            files.append(File(
                metadata: item.primaryFile.metadataSnapshot,
                identity: item.primaryFile.scannedIdentity
            ))
            if let paired = item.pairedFile {
                files.append(File(
                    metadata: paired.metadataSnapshot,
                    identity: paired.scannedIdentity
                ))
            }
        }
        self.sourcePath = sourcePath
        self.files = files
        self.retainedEntries = retainedEntries
        self.originPaths = originPaths
        self.contentProofs = contentProofs
        self.recoveryEntries = recoveryEntries
    }

    func makeSession() -> SessionFile {
        var entries = [SessionEntry]()
        entries.reserveCapacity(files.count + retainedEntries.count)
        var currentIDs = Set<String>()
        currentIDs.reserveCapacity(files.count)
        for file in files {
            let metadata = file.metadata
            currentIDs.insert(metadata.fileID)
            entries.append(SessionEntry(
                filename: metadata.fileID,
                pairedFilename: nil,
                rating: metadata.rating.rawValue,
                ratedAt: metadata.ratedAt,
                stars: metadata.starRating,
                starsChangedAt: metadata.starsChangedAt,
                colorLabel: metadata.colorLabel,
                colorChangedAt: metadata.colorChangedAt,
                fileIdentity: file.identity,
                contentSHA256: contentProofs[metadata.fileID].flatMap {
                    $0.identity == file.identity ? $0.sha256 : nil
                },
                organizationOriginFolderPathBytes: originPaths[metadata.fileID]
            ))
        }
        for entry in retainedEntries where !currentIDs.contains(entry.filename) {
            entries.append(entry)
        }
        return SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: sourcePath,
            scannedAt: Date(),
            entries: entries,
            fileIDEncoding: .percentEncodedFileSystemPath,
            recoveryEntries: recoveryEntries.isEmpty ? nil : recoveryEntries
        )
    }
}

struct XMPConflictResolutionRequest: Equatable, Sendable {
    let conflict: XMPSameStemConflictDescriptor
    let choice: XMPConflictResolutionChoice
}

struct XMPConflictResolutionOutcome: Equatable, Sendable {
    let appliedConflictIDs: [String]
    let staleConflictIDs: [String]
    let ineligibleConflictIDs: [String]
    let skippedConflictIDs: [String]

    var appliedCount: Int { appliedConflictIDs.count }
}

/// Gallery-only status that changes several times per step. Only the toolbar
/// spinner and the zoom pill read it, so it publishes here instead of
/// redrawing every `SessionStore` observer. The store keeps the rules and
/// forwards reads and writes.
@MainActor
final class GalleryActivity: ObservableObject {
    /// In-flight big-photo decodes (a count, so overlapping loads during fast
    /// arrow-key navigation can't blank the spinner early). The toolbar shows
    /// a small spinner while it's above zero.
    @Published var fullImageLoads = 0
    @Published private(set) var photoRepresentation: PhotoRepresentation = .preview
    private(set) var photoRepresentationRevision: PhotoContentRevision?
    @Published private(set) var fittedPhotoZoomScale: CGFloat?
    private(set) var fittedPhotoZoomRevision: PhotoContentRevision?
    private(set) var fittedPhotoZoomMode: ZoomMode?
    /// The RAW photo that shows its camera preview after Use Preview.
    var previewFallbackRevision: PhotoContentRevision?

    func setPhotoRepresentation(_ representation: PhotoRepresentation, revision: PhotoContentRevision) {
        let changed = photoRepresentationRevision != revision || photoRepresentation != representation
        photoRepresentationRevision = revision
        if changed { photoRepresentation = representation }
    }

    func setFittedPhotoZoomScale(_ scale: CGFloat, revision: PhotoContentRevision, mode: ZoomMode) {
        if fittedPhotoZoomRevision == revision,
           fittedPhotoZoomMode == mode,
           let fittedPhotoZoomScale,
           abs(fittedPhotoZoomScale - scale) < 0.001 { return }
        fittedPhotoZoomRevision = revision
        fittedPhotoZoomMode = mode
        fittedPhotoZoomScale = scale
    }
}

/// Saves run after most marks; only the toolbar's save text follows each one,
/// so their count publishes here. The store keeps the rules and forwards reads.
@MainActor
final class SaveActivity: ObservableObject {
    @Published fileprivate(set) var activeSaves = 0
}

/// Quality-cue evidence changes publish here, not on `SessionStore`: the
/// background walk measures every photo, and only cue icons, Info's cue rows
/// and Filter's coverage line read the results. It holds no state; observers
/// read the evidence from the store. Cue filter visibility still publishes
/// through the store.
@MainActor
final class QualityCuePublication: ObservableObject {}

/// The current photo, the selection, the marks, the filter and its result, apart
/// from the store: a change redraws only the views whose own `body` reads it.
/// Older systems may not follow a read in a closure, such as a toolbar's.
@MainActor @Observable
final class FollowedState {
    fileprivate(set) var currentIndex = 0
    fileprivate(set) var selectedIndices: Set<Int> = []
    fileprivate(set) var reviewStateRevision: UInt64 = 0
    fileprivate(set) var filter = PhotoFilter()
    fileprivate(set) var visibleIndices: [Int] = []
    fileprivate(set) var visibleGroups: [PhotoGroup] = []
    fileprivate(set) var gridGroups: [PreparedSessionIndex.VisibleGroup] = []
    fileprivate(set) var visibleGroupTitles: [Int: String] = [:]

    /// For a caller that must not follow the current photo or the filter.
    fileprivate var unfollowedIndex: Int { _currentIndex }
    fileprivate var hidesEveryItem: Bool { _visibleIndices.isEmpty }
}

/// The app's single source of truth: the loaded session (photos + ratings),
/// navigation, undo, view state, and persistence to the sidecar file.
@MainActor
final class SessionStore: ObservableObject {
    @Published var phase: AppPhase = .welcome {
        didSet {
            if case .ready = phase { prefetchAroundCurrent() }
            else { cancelNeighbourPrefetch() }
            if sourceFolder != nil { startQualityCueAnalysis() }
            if case .welcome = phase { pinnedFolderPreparation.welcomeDidAppear() }
            else { pinnedFolderPreparation.cancel() }
            // Closing the folder or opening another retires the notice; a
            // Rename or Organize notice stays through its same-folder
            // refresh, an Export notice ends when the session leaves Ready.
            if case .welcome = phase {
                dismissStatusNotice()
                retireSessionSheets()
            } else {
                if case .ready = phase {} else { closeSetupSheetsForRefresh() }
                if let folder = statusNoticeFolder, sourceFolder?.standardizedFileURL != folder {
                    dismissStatusNotice()
                } else if statusNotice?.closesItself == true {
                    if case .ready = phase {} else { dismissStatusNotice() }
                }
            }
        }
    }
    @Published private(set) var openingProgress: SessionOpeningProgress?
    private(set) var openingMetrics: SessionOpeningMetrics?
    /// Read-only browse state while a large folder opens. SessionView renders
    /// it with the Ready toolbar; its changes are forwarded so that toolbar
    /// (view picker, Browser toggle, progress) follows user navigation.
    @Published private(set) var openingSession: OpeningSessionState? {
        didSet {
            guard openingSession !== oldValue else { return }
            oldValue?.releaseItems()
            openingSessionChanges = openingSession?.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }
    private var openingSessionChanges: AnyCancellable?
#if LOUPPE_TEST_SEAMS
    /// Main-queue turns in which the store published. Sends within one turn
    /// coalesce into one SwiftUI update; each turn redraws every observer.
    private(set) var publicationTurnsForTesting = 0
    private var publicationTurnIsOpen = false
    private var publicationTurnObserver: AnyCancellable?
    private static let publicationSignposter = OSSignposter(
        subsystem: "com.alexandermarkin.louppe", category: "Store Publication"
    )

    private func notePublicationTurn() {
        guard !publicationTurnIsOpen else { return }
        publicationTurnIsOpen = true
        publicationTurnsForTesting += 1
        Self.publicationSignposter.emitEvent("store.publish")
        DispatchQueue.main.async { [weak self] in self?.publicationTurnIsOpen = false }
    }
#endif
    var openingWorkerHooksForTesting = SessionOpeningWorker.Hooks()
    /// Optional metadata-cache write after Ready. Close never waits for it;
    /// Quit cancels it. One commit runs at a time; a newer opening replaces
    /// the single waiting one, so stalled writes cannot retain inventories.
    private var metadataIndexCommitTask: Task<Void, Never>?
    private var metadataIndexRecheckIsRunning = false
    private var pendingMetadataIndexCommit: (commit: SessionOpeningMetadataCommit,
                                             access: SecurityScopedFolderAccess?,
                                             generation: UInt64)?

    #if LOUPPE_TEST_SEAMS
    /// Mounts a read-only opening without a worker. Authoritative items stay
    /// as the caller left them; real openings keep them empty.
    func presentOpeningSessionForTesting(_ state: OpeningSessionState, folder: URL? = nil,
                                         progress: SessionOpeningProgress? = nil) {
        if let folder { sourceFolder = folder }
        openingProgress = progress
        phase = .scanning(found: state.items.count)
        openingSession = state
    }

    /// Simulates final publication: the opening state retires in the same
    /// turn as Ready, as in `finishScan`.
    func finishOpeningSessionForTesting() {
        openingSession = nil
        phase = .ready
    }
    #endif

    func waitForMetadataIndexCommitForTesting() async {
        while let task = metadataIndexCommitTask {
            await task.value
            if metadataIndexCommitTask == task { return }
        }
    }
    private var openingViewportReceipts: [OpeningViewportSurface: OpeningViewportReceipt] = [:]

    func pendingOpeningViewportReceipt(for surface: OpeningViewportSurface) -> OpeningViewportReceipt? {
        openingViewportReceipts[surface]
    }

    func consumeOpeningViewportReceipt(for surface: OpeningViewportSurface) {
        openingViewportReceipts.removeValue(forKey: surface)
    }
    /// Advances whenever `items` changes, so the map can tell without comparing.
    private(set) var itemsGeneration: UInt64 = 0
    /// Only the map and its filter read locations, so new ones leave the order,
    /// groups, prefetch and quality evidence alone.
    private var isUpdatingOnlyLocations = false
    /// Files the location check missed, such as one in the Trash meanwhile.
    /// Undo brings it back without its location.
    private var missedLocationIDs: Set<String> = []
    /// The map view's position, consent and located items.
    private(set) lazy var mapReview = MapReviewState(defaults: reviewDefaults)
    @Published var items: [PhotoItem] = [] {
        didSet {
            itemsGeneration &+= 1
            if isUpdatingOnlyLocations { return }
            cancelNeighbourPrefetch()
            cachedSelectionSummary = nil
            cachedSelectionMarks = nil
            resetCleanUpAvailability()
            preparedIndex.invalidateItemOrder()
            itemStructureNeedsRebuild = true
            invalidateQualityCueAnalysis()
            qualityCueInterestReset &+= 1
        }
    }
    private let followed = FollowedState()
    /// Sends when the current photo, the selection, marks or the filter change, for
    /// whatever isn't a view body. `objectWillChange` stays silent then.
    let reviewWillChange = ObservableObjectPublisher()

    var currentIndex: Int {
        get { followed.currentIndex }
        set {
            guard newValue != followed.unfollowedIndex else { return }
            reviewWillChange.send()
            followed.currentIndex = newValue
            redrawWindowFrameIfNeeded()
            currentIndexDidChange()
        }
    }

    /// What the window's frame (toolbar, Info's presence) shows of the current
    /// photo and the marks. Few steps, marks and filters change it, and they
    /// redraw the window. `SessionView` must not read those any other way.
    struct WindowFrame: Equatable {
        let mediaKind: MediaKind?
        let isPlayable, canUndo, hasDecisions: Bool
    }
    private var drawnWindowFrame: WindowFrame?

    private var windowFrame: WindowFrame {
        let item = visibleItem(at: followed.unfollowedIndex), counts = archiveReviewCounts
        return WindowFrame(mediaKind: item?.mediaKind, isPlayable: item?.isPlayableMedia == true,
                           canUndo: hasUndoStep, hasDecisions: counts.yes + counts.no + counts.mixed > 0)
    }

    func drawWindowFrame() -> WindowFrame {
        let frame = windowFrame
        drawnWindowFrame = frame
        return frame
    }

    private func redrawWindowFrameIfNeeded() {
        if let drawnWindowFrame, drawnWindowFrame != windowFrame { objectWillChange.send() }
    }

    private func currentIndexDidChange() {
        if selectedIndices.isEmpty { rebuildSelectedCleanUpAvailability() }
        // A dormant surface's opening anchor must never override
        // navigation performed after the authoritative session mounts.
        if case .ready = phase { openingViewportReceipts.removeAll() }
        ForegroundWorkCoordinator.shared.noteInteraction()
        let now = ContinuousClock.now
        isIsolatedStep = lastStep.map { now - $0 >= FitRequestTiming.current.isolatedStepInterval } ?? true
        lastStep = now
        schedulePinnedPositionSave()
        if !archiveIsRestoringPosition {
            scheduleArchiveNavigationSave()
        }
        cancelNeighbourPrefetch(handingOver: true)
        if case .ready = phase, viewMode == .gallery, items.indices.contains(currentIndex) {
            ImagePipeline.shared.yieldWholeImageThumbnails(
                to: items[currentIndex], mode: prefetchRawDisplayMode, decoder: prefetchRawDecoder)
        }
        videoPlayback.stop()
        qualityCueShownPhotoDidChange()
    }
    @Published var viewMode: ViewMode = .gallery {
        didSet {
            if viewMode != oldValue {
                if viewMode == .map { mapReview.previousView = oldValue }
                prefetchAroundCurrent()
                qualityCueShownPhotoDidChange()
            }
        }
    }
    @Published var showMetadataPanel = true {
        didSet { if showMetadataPanel != oldValue { qualityCueShownPhotoDidChange() } }
    }
    @Published var showBrowser = true
    /// Remembered per Mac: someone who browses archives by folder keeps
    /// Folders after relaunch. Flat shoots still show only the Browser.
    @Published var archiveLeadingPane: ArchiveLeadingPane = .browser {
        didSet {
            guard oldValue != archiveLeadingPane, Self.remembersLeadingPane(in: reviewDefaults) else { return }
            reviewDefaults.set(archiveLeadingPane.rawValue, forKey: Self.archiveLeadingPaneKey)
        }
    }
    static let archiveLeadingPaneKey = "archive.leadingPane"
    /// Folders pane width; Browser keeps its fixed thumbnail column.
    @Published var archiveFolderPaneWidth = ArchiveFolderPaneWidth.standard
    static let archiveFolderPaneWidthKey = "archive.folderPaneWidth"
    func commitArchiveFolderPaneWidth() {
        guard Self.remembersLeadingPane(in: reviewDefaults) else { return }
        reviewDefaults.set(Double(archiveFolderPaneWidth), forKey: Self.archiveFolderPaneWidthKey)
    }
    /// Hidden test stores sharing standard defaults must not change the
    /// person's remembered pane, nor leak a choice into the next test.
    private static func remembersLeadingPane(in reviewDefaults: UserDefaults) -> Bool {
        guard reviewDefaults === UserDefaults.standard else { return true }
#if LOUPPE_TESTING
        return false
#else
        return NSClassFromString("XCTestCase") == nil
#endif
    }
    @Published var archiveFolderIndex: ArchiveFolderIndex? { didSet { archiveExpansionSummaryCache = nil } }
    @Published var archiveSelectedFolderID = "" { didSet { archiveExpansionSummaryCache = nil } }
    @Published var archiveIncludesDescendants = true
    @Published var archiveExpandedFolderIDs: Set<String> = [""] { didSet { archiveExpansionSummaryCache = nil } }
    var archiveExpansionSummaryCache: ArchiveExpansionSummary?
    var archiveFolderProgressStorage: ArchiveFolderProgress?
    /// Next/previous/unfinished targets for menu and palette enablement,
    /// which SwiftUI evaluates on every publication.
    var archiveFolderTargetsCache: ArchiveFolderTargets?
    /// Bumped when a folder's completion may have changed; the outline then
    /// refreshes only its visible rows.
    var archiveFolderProgressRevision = 0
    @Published var archiveNavigationWarning: String?
    var archiveScopeIndices: [Int]? {
        didSet { rebuildArchiveCleanUpAvailability() }
    }
    /// By item index: nil outside the scope, empty without one.
    var archiveScopeReviewStates: [PhotoItemRatingState?] = []
    var archiveScopeReviewCounts = (yes: 0, no: 0, mixed: 0)
    /// Scoped items with stars or a color label, for Clear Stars and Labels.
    var archiveScopeHasStarsOrLabel: [Bool] = []
    var archiveScopeStarsOrLabelCount = 0
    @Published var archiveNavigationCanReset = false
    var archiveNavigationMemory: ArchiveNavigationMemory?
    var archiveNavigationRootIdentity: PinnedFolderIdentity?
    let archiveNavigationPersistence: ArchiveNavigationPersistence
    var archiveNavigationSaveTask: Task<Void, Never>?
    var archiveNavigationWriteTask: Task<Void, Never>?
    var archiveNavigationWriteID: UUID?
    var archiveNavigationSequence: UInt64 = 0
    var archiveViewportGeneration = UUID()
    var archiveIsRestoringPosition = false
    @Published var zoomMode: ZoomMode = .fit {
        // Same neighbours: hand over so a running neighbour decode is kept.
        didSet { if zoomMode != oldValue { prefetchAroundCurrent(handingOver: true) } }
    }
    @Published private(set) var photoZoomScale: CGFloat = 1
    private var lastGestureZoomPublication: CFAbsoluteTime = 0
    @Published var showClippingWarnings = false
    /// Gallery focus-peaking strokes; off with each new folder, like clipping.
    /// Turning them off frees the cached layers; a store that never showed
    /// them never creates the pipeline.
    @Published var showFocusPeaking = false {
        didSet { if oldValue, !showFocusPeaking { FocusPeakingPipeline.shared.removeAll() } }
    }
    /// Speaks a state change that has no focused control to read it, such
    /// as an overlay toggled by its key.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    let actualSizeViewport = ActualSizeViewport()
    @Published var gridThumbSize: CGFloat = 170
    /// Number of adaptive columns currently visible in the Grid view.
    /// GridView updates this from the actual available window width.
    // Navigation reads this value, but no view renders it. Publishing it would
    // force a redundant second grid redraw after every resize/thumbnail zoom.
    private(set) var gridColumnCount = 1
    @Published var isExportPresented = false
    /// A clean Export, Rename, Organize or restore result shown in the
    /// session's status panel after its sheet closes. Reopening one of those
    /// sheets, starting another file operation or leaving the folder
    /// dismisses it; a new notice replaces it.
    @Published private(set) var statusNotice: SessionStatusNotice?
    /// The folder the notice reports on.
    private var statusNoticeFolder: URL?
    /// The notice VoiceOver has heard; each notice is spoken once.
    private var announcedStatusNoticeID: UUID?
    /// A notice is showing; the Store review prompt waits.
    var hasStatusNotice: Bool { statusNotice != nil }
    var exportCompletionNotice: ExportCompletionNotice? {
        if case .export(let notice) = statusNotice { return notice }
        return nil
    }
    var sourceOperationNotice: SourceOperationNotice? {
        if case .sourceOperation(let notice) = statusNotice { return notice }
        return nil
    }
    /// How long the Export notice stays without a hovering pointer; captures
    /// and tests lengthen it. Rename and Organize notices stay until closed.
    var exportCompletionVisibleDuration: Duration = .seconds(6)
    @Published var exportKeepersRequested = false
    /// The running Export flow's owner, from `presentExport` to `endExportFlow`.
    @Published private(set) var exportFlow: ExportFlowOwner?
    /// A Copy, Move or Metadata (XMP) result with problems waits for its
    /// sheet; the window stays locked until it attaches.
    @Published private(set) var isExportResultPending = false
    /// The panel's Copy, Move or XMP job.
    private var exportJobFlow: ProgressFlow?
    /// Fires when the handed-off flow's worker changes, for the panel and
    /// the "Stop copying?" dialog.
    let exportPanelRelay = ObservableRelay()
    private var exportPanelForwarding: AnyCancellable?
    @Published var isOrganizePresented = false
    @Published var isRenamePresented = false
    @Published private(set) var sourceOrganizationLaunchConfiguration:
        SourceOrganizationConfiguration?
    /// The searchable Command Palette. Its modal text field owns normal
    /// typing while the photo session remains unchanged behind it.
    @Published var isActionPalettePresented = false
    /// Alex's letter, while its sheet is up on Welcome.
    @Published var supportLetter: SupportLetter?
    @Published var isFilterPresented = false
    @Published var isSortPresented = false
    @Published var isReviewStatusPresented = false
    private var filterSearchFocusRequestGeneration: UInt64 = 0
    private var fulfilledFilterSearchFocusRequestGeneration: UInt64 = 0
    /// Whether same-named RAW and JPEG files are reviewed and acted on as one
    /// photo item. A fresh store starts with the safer per-file projection;
    /// the photographer can opt into pair-wide actions for this app lifetime.
    @Published private(set) var rawJPEGPairingMode: RawJPEGPairingMode = .separate
    @Published var pairingMetadataError: String?
    /// Open With / Open in Maps failures, shown as one short session alert.
    @Published var originalHandoffAlert: OriginalHandoffAlert?
    /// Open With of more than 50 originals, awaiting confirmation.
    @Published var pendingOpenWith: PendingOpenWith?
    /// The last confirmed request, so one confirmation never opens twice.
    var confirmedOpenWithID: UUID?
    /// The first transition to separate review may read metadata from hidden
    /// JPEG partners. The current session remains visible while this is true.
    @Published private(set) var isChangingRawJPEGPairingMode = false
    /// The "Divide into groups" switch at the end of the sort popover. One
    /// global setting: off hides every divider whatever the sort key is.
    @Published var isGroupingEnabled = true {
        didSet {
            if isGroupingEnabled != oldValue { applyFilter() }
        }
    }
    /// An opt-in review-only projection over the ordinary filtered session.
    /// It is intentionally separate from sort grouping: the photographer can
    /// always leave it and return to the exact normal order in one action.
    @Published private(set) var groupedReviewMode: DuplicateBurstAnalysis.ReviewMode = .off
    @Published private(set) var duplicateBurstAnalysisState: DuplicateBurstAnalysisState = .idle
    /// A perceptual hash distance. Lower values are stricter; a match is
    /// always labelled as likely rather than certain in the interface.
    @Published private(set) var visualSimilarityDistance = 8
    /// Consecutive still-photo capture times at or below this gap form one
    /// burst. Videos can still be found as exact byte duplicates, but are not
    /// inferred as still-photo bursts.
    static let burstGroupingIntervalKey = "review.burstGroupingInterval"
    @Published private(set) var burstGroupingInterval: TimeInterval = 2
    @Published private(set) var qualityCuePreferences = CameraQualityWarningPreferences()
    // Publish coherent batches through objectWillChange, avoiding the measured
    // quadratic insertion cost of a growing @Published evidence dictionary.
    private(set) var qualityCueEvidence: [String: QualityCueEvidence] = [:]
    private(set) var qualityCueCheckingIDs: Set<String> = []
    let qualityCuePublication = QualityCuePublication()
    @Published private(set) var isQualityCueAnalysisPaused = false
    private let usesDefaultQualityCueMeasurement: Bool
    private let qualityCueMeasurement: @Sendable (PhotoItem) async -> QualityCueEvidence
    private var qualityCueTask: Task<Void, Never>?
    private var qualityCueTaskID: UUID?
    private var qualityCueRestartRequested = false
    private var qualityCueFilterNeedsRefresh = false
    // One byte per item, aligned to physical item order rather than sort order.
    // The prepared index borrows this only during a synchronous projection;
    // retaining another copy would make each accepted evidence edit copy it.
    private var qualityCueMatchCache: [QualityCueMatch]?
    private var qualityCueUserPaused = false
    private var qualityCueRestTask: Task<Void, Never>?
    private var qualityCueInterestGeneration: UInt64 = 0
    private var qualityCueSelectionOrder: [Int]?
    private var qualityCueSelectionCursor = 0
    private let qualityCueResources: @Sendable () -> QualityCueWorkPolicy.Resources
    private let qualityCueRest: @Sendable (Duration) async -> Void
    #if LOUPPE_TEST_SEAMS
    private(set) var qualityCueSelectionProbesForTesting = 0
    private(set) var qualityCueMatchBuildsForTesting = 0
    private(set) var qualityCueMatchUpdatesForTesting = 0
    #endif
    private var qualityCueGeneration: UInt64 = 0
    private var qualityCueCursor = 0
    private var qualityCuePhotoCount = 0
    private var qualityCueMeasuredCount = 0
    private(set) var qualityCueInterestIDs: [String] = []
    /// Tiles on screen register again when this changes.
    private(set) var qualityCueInterestReset: UInt64 = 0
    private var qualityCuePreferencesObserver: AnyCancellable?
    /// The walk's cheap estimate. Nil uses the thumbnail estimate; with an
    /// injected exact measurement and no estimate, tests walk exactly.
    var qualityCueApproximateMeasurement: (@Sendable (PhotoItem) async -> QualityCueEvidence?)?
    /// Tile interest retries an estimate that returned no source.
    private var qualityCueDeferredIDs: Set<String> = []
    /// One exact measurement per shown photo and session, even when it fails.
    private var qualityCueExactAttemptIDs: Set<String> = []
    /// The shown photo's exact request in flight, retired when another photo
    /// is shown or none is inspected.
    private var qualityCueShownRequest: (id: String, task: Task<QualityCueEvidence?, Never>)?
    /// Counts Gallery's published previews. A JPEG XL photo found without a
    /// Fit preview to share waits for the next one instead of decoding.
    private var qualityCueFitSignal: UInt64 = 0
    private var qualityCueFitWait: (id: String, signal: UInt64)?
    /// Rebuildable evidence for the open folder, read and written only while
    /// a clipping cue is on. Nil directory: the shared rebuildable cache root.
    private var qualityCueEvidenceCache: QualityCueEvidenceCache?
    private var qualityCueEvidenceRestored = false
    private var qualityCueEvidenceFlushTask: Task<Void, Never>?
    private var qualityCueEvidenceFlushID: UUID?
    private var qualityCueEvidenceFlushDelayTask: Task<Void, Never>?
    var qualityCueEvidenceCacheDirectory: URL?
    var qualityCueEvidenceFlushDelay: Duration = .seconds(10)
    static let qualityCueApproximateBatchSize = 32
    static let qualityCueRestoreBatchSize = 2_048
    static let qualityCueSweepLimit = 2_048

    /// Decode count, fitted detail and fitted scale publish on their own
    /// object: they change several times per Gallery step.
    let galleryActivity = GalleryActivity()
    var fullImageLoads: Int {
        get { galleryActivity.fullImageLoads }
        set { galleryActivity.fullImageLoads = newValue }
    }

    var currentPhotoRepresentation: PhotoRepresentation? {
        galleryActivity.photoRepresentationRevision == currentItem?.contentRevision
            ? galleryActivity.photoRepresentation : nil
    }

    func reportPhotoRepresentation(_ representation: PhotoRepresentation, revision: PhotoContentRevision) {
        guard currentItem?.contentRevision == revision else { return }
        galleryActivity.setPhotoRepresentation(representation, revision: revision)
        if representation == .preview || representation == .raw {
            // Gallery's Fit is there to share: a waiting exact cue asks again.
            qualityCueFitSignal &+= 1
            if qualityCueFitWait != nil, needsQualityCueMeasurement(at: currentIndex) { wakeQualityCueRest() }
        }
    }
    @Published var scanError: String?
    /// A legacy folder-path mismatch can be acknowledged only for the exact
    /// sidecar revision that produced the current welcome-screen message.
    @Published private(set) var canOpenMismatchedSessionAnyway = false
    private var pendingLegacySidecarRelocationAuthorization:
        SessionPersistence.LegacySidecarRelocationAuthorization?
    /// A current-schema session can safely refuse same-path replacement
    /// ratings while still letting the photographer explicitly start over.
    @Published private(set) var canOpenIdentityConflictAsNewSession = false
    @Published private(set) var emptySessionReason: SessionEmptyReason?
    /// A non-blocking warning when ratings are safe only in Louppe's backup,
    /// or are not currently persisted anywhere. A successful sidecar write
    /// clears it automatically.
    /// Every save writes it, so an unchanged value must not redraw the window.
    private(set) var persistenceWarning: String? {
        willSet { if newValue != persistenceWarning { objectWillChange.send() } }
    }
    /// Folders and media files the open review leaves out because macOS can't
    /// read their names. Each scan finds them again; they are never saved.
    @Published private(set) var leftOut = LeftOutItems()
    private var persistenceRejectedInvalidSnapshot = false
    /// Filename-only schema 1–3 ratings migrate automatically when every
    /// saved filename is still present in its original folder. Missing or
    /// unowned legacy entries require an explicit choice before anything is
    /// saved.
    @Published private(set) var isLegacySessionMigrationConfirmationPresented = false
    @Published private(set) var legacySessionMigrationMissingFileCount = 0
    @Published private(set) var legacySessionMigrationUsesUnownedBackup = false
    /// The missing files may be inside a left-out folder, so forgetting their
    /// decisions isn't offered: the folder can only be closed.
    var leftOutFoldersBlockLegacySessionMigration: Bool {
        legacySessionMigrationMissingFileCount > 0 && !leftOut.folders.isEmpty
    }
    /// Schema-4 ratings whose physical files were absent during the latest
    /// scan. They remain in subsequent snapshots until the exact file returns
    /// or Louppe itself explicitly removes that file from a live session.
    /// This prevents a temporarily disconnected/moved original from losing
    /// its decision merely because another photo triggered an automatic save.
    private var retainedMissingSessionEntries: [SessionEntry] = []
    /// Recovery verification resolves one record per file. A `@Published`
    /// array copies the whole history on every element write, which made
    /// batch recovery quadratic, so writes publish explicitly and mutate in place.
    private var sessionRecoveryEntryStorage: [SessionRecoveryEntry] = []
    var sessionRecoveryEntries: [SessionRecoveryEntry] { sessionRecoveryEntryStorage }
    @Published var isSessionRecoveryPresented = false
    @Published private(set) var isSessionRecoveryNoticeDismissed = false
    /// What this Ready session included from other folders' sidecars; nil
    /// when nothing contributed or the notice was dismissed.
    @Published var nestedSessionMergeSummary: NestedSessionMerge.Summary?
    /// Only the recovery banner and sheet show progress. A first-time rating's
    /// fingerprint must not redraw the window when there is nothing to recover.
    private(set) var sessionContentCheck: SessionContentCheckState = .idle {
        willSet { if !sessionRecoveryEntries.isEmpty { objectWillChange.send() } }
    }
    @Published private(set) var automaticallyRestoredSessionFiles = 0
    private var sessionContentProofs: [String: SessionContentProof] = [:]
    private var sessionContentCapturedProofs: [String: SessionContentProof] = [:]
    private var sessionContentFailures = Set<String>()
    private var sessionRecoveryConfirmations = Set<UUID>()
    private var sessionRecoveryAttemptedIDs = Set<UUID>()
    private var sessionRecoveryFileIDs: [UUID: String] = [:]
    private var sessionRecoveryRecordIndicesByFileID: [String: [Int]] = [:]
    private var sessionContentPendingFileIDs = Set<String>()
    private let sessionContentVerification: @Sendable (PhotoFile, SessionContentProof?) async throws -> SessionContentProof
    private var sessionContentTask: Task<Void, Never>?
    private var sessionContentGeneration: UInt64 = 0
    private var sessionContentChecksPaused = false
    var canRetryPersistence: Bool {
        let hasLiveSession: Bool
        if sourceFolder != nil,
           persistenceAccess != nil,
           case .ready = phase,
           !isLegacySessionMigrationConfirmationPresented {
            hasLiveSession = true
        } else {
            hasLiveSession = false
        }
        return persistenceWarning != nil
            && !persistenceRejectedInvalidSnapshot
            && activePersistenceSaveCount == 0
            && (hasLiveSession || retrySaveRequest != nil)
    }
    @Published var recentFolders: [URL] = []
    private let recentFolderOperations: SecurityScopedFolderBookmarks.Operations
    private var recents: SecurityScopedFolderBookmarks.Recents
    private var recentsBeingResolved: [SecurityScopedFolderBookmarks.Entry] = []
    /// Those a drive came or went during.
    private var recentsToResolveAgain: [SecurityScopedFolderBookmarks.Entry] = []
    private var recentsVolumeObserver: AnyCancellable?
    /// Stored folders that haven't resolved yet. Welcome keeps their place.
    @Published private(set) var pendingRecentCount = 0
    let pinnedFolders: PinnedFoldersStore
    /// Background cache warm-up for pinned folders while Welcome is idle.
    let pinnedFolderPreparation: PinnedFolderPreparation
    private var pinnedViewportReceipts: [OpeningViewportSurface: PinnedFolderViewport] = [:]
    private struct PendingPinnedPosition {
        let identity: PinnedFolderIdentity
        let position: PinnedFolderPosition
        let sequence: UInt64
    }
    private var pendingPinnedPositions: [PendingPinnedPosition] = []
    private var pinnedPositionSequence: UInt64 = 0
    private var pinnedPositionTask: Task<Void, Never>?
    private var pinnedPositionFlushTask: Task<Void, Never>?
    private var pinnedPositionFlushID: UUID?
    private var activePinnedOpeningIdentity: PinnedFolderIdentity?
    private(set) var sourceOpenRequestGeneration: UInt64 = 0 {
        // Alex's letter gives way to anyone opening something.
        didSet { postponeSupportLetter() }
    }
    let videoPlayback = VideoPlaybackController()

    /// The toolbar filter. Views only render `visibleIndices`; `items` stays
    /// the full list so ratings and the sidecar are never affected by filtering.
    var filter: PhotoFilter {
        get { followed.filter }
        set {
            let oldValue = followed.filter
            guard newValue != oldValue else { return }
            reviewWillChange.send()
            followed.filter = newValue
            var newNonSearch = newValue
            var oldNonSearch = oldValue
            newNonSearch.searchText = ""
            oldNonSearch.searchText = ""
            if newNonSearch == oldNonSearch {
                scheduleSearchFilter()
            } else {
                filterDebounce?.cancel()
                filterDebounce = nil
                applyFilter()
            }
        }
    }
    /// The toolbar sort menu. Reorders `visibleIndices` only — `items` keeps
    /// its scan order, so undo indices and the sidecar are unaffected.
    @Published var sort = PhotoSort() {
        didSet {
            if sort != oldValue {
                filterDebounce?.cancel()
                filterDebounce = nil
                if itemStructureNeedsRebuild { rebuildStructuralIndices() }
                else { preparedIndex.rebuildPreparedSort(items, sort: sort) }
                applyFilter()
            }
        }
    }
    /// Indices into `items` that pass the current filter, in the chosen sort order.
    private(set) var visibleIndices: [Int] {
        get { followed.visibleIndices }
        set { followed.visibleIndices = newValue }
    }
    /// Advances whenever review metadata or the visible projection changes,
    /// including background recovery. Live scope summaries (the Export sheet)
    /// refresh on it until their inputs freeze.
    /// Every getter that counts or reads marks goes through it, so that a view
    /// follows them; a mark itself changes no published value.
    var reviewStateRevision: UInt64 { followed.reviewStateRevision }

    private func advanceReviewState() {
        reviewWillChange.send()
        redrawWindowFrameIfNeeded()
        followed.reviewStateRevision &+= 1
    }

    /// Yes, No and mixed in the folder scope, not followed.
    private var archiveReviewCounts: (yes: Int, no: Int, mixed: Int) {
        archiveScopeIndices == nil ? (ratingTally.yes, ratingTally.no, mixedRatingCount) : archiveScopeReviewCounts
    }
    var archiveYesCount: Int { _ = reviewStateRevision; return archiveReviewCounts.yes }
    var archiveNoCount: Int { _ = reviewStateRevision; return archiveReviewCounts.no }
    var archiveMixedCount: Int { _ = reviewStateRevision; return archiveReviewCounts.mixed }
    /// Same visible order, split into runs of the active sort key's value
    /// (days, cameras, subfolders…) for the Grid view. Rebuilt only when
    /// filter/sort/session structure changes, not on selection drag.
    private(set) var visibleGroups: [PhotoGroup] {
        get { followed.visibleGroups }
        set { followed.visibleGroups = newValue }
    }
    /// Stable, already-indexed Grid cells; sections borrow Browser entries.
    private(set) var gridGroups: [PreparedSessionIndex.VisibleGroup] {
        get { followed.gridGroups }
        set { followed.gridGroups = newValue }
    }
    /// Item index → header title for the Browser strip, covering every group
    /// start (including the first). Empty when division is off.
    private(set) var visibleGroupTitles: [Int: String] {
        get { followed.visibleGroupTitles }
        set { followed.visibleGroupTitles = newValue }
    }

    /// The multi-selection (absolute indices into `items`). Empty is the
    /// normal single-photo state: the selection is just `currentIndex`.
    /// Selection gestures keep `currentIndex` inside the set as the anchor.
    private(set) var selectedIndices: Set<Int> {
        get { followed.selectedIndices }
        set {
            let oldValue = followed.selectedIndices
            if newValue != oldValue {
                reviewWillChange.send()
                followed.selectedIndices = newValue
            }
            selectedIndicesDidChange(from: oldValue)
        }
    }

    private func selectedIndicesDidChange(from oldValue: Set<Int>) {
        cachedSelectionSummary = nil
        cachedSelectionMarks = nil
        rebuildSelectedCleanUpAvailability()
        if selectedIndices != oldValue {
            qualityCueSelectionOrder = nil
            qualityCueSelectionCursor = 0
            // Info inspects one photo only: the count decides its exact measurement.
            qualityCueShownPhotoDidChange()
            if selectedIndices.contains(where: { needsQualityCueMeasurement(at: $0) }) {
                wakeQualityCueRest()
            }
        }
    }
    /// Scan metadata is immutable between item generations. Rating, playback,
    /// and other UI publications do not change this potentially large summary.
    private var cachedSelectionSummary: PhotoSelectionSummary?
    /// The marks a multi-selection shares. Every mark, Undo, conflict choice
    /// and recovered decision reaches `publishMetadataMutation`, which clears it.
    private var cachedSelectionMarks: PhotoItemMetadataState?
    /// Stable authority for the multi-selection. `selectedIndices` is its
    /// render-facing projection into the current `items` generation.
    private var selectionState = SelectionState()

    private(set) var sourceFolder: URL? {
        didSet { if let camera, camera.folder?.url.standardizedFileURL.path != sourceFolder?.standardizedFileURL.path { closeCamera() } }
    }
    let cameraOpening = CameraOpening()
    /// Set while a camera's photos are open.
    @Published var camera: CameraSession?
    /// Why the open camera can't send photos right now.
    @Published var cameraNotice: String?
    /// Stops the Clean Up that runs on a camera, after the current photo.
    @Published var cameraCleanUpStop: CancelFlag?
    #if LOUPPE_TEST_SEAMS
    var cameraTrashForTesting: (@Sendable (URL) throws -> URL)?
    #endif
    @Published var isRefreshingCamera = false
    /// Plugged in again while a refresh was running.
    var cameraThatCameBack: ConnectedCamera?
    /// The plugged-in camera with this key, as the start screen lists it.
    var listedCamera: ((String) -> ConnectedCamera?)?
    let photosBrowser: PhotosLibraryBrowser
    private let photosLibrary: any PhotosLibraryClient
    private let photosOrganization: any PhotosLibraryOrganizationClient
    let photosDeletion: any PhotosDeletionLibrary
    /// What the Clean Up confirmation of a Photos review names (`SessionStore+PhotosDeletion`).
    @Published var photosDeletionPlan: PhotosDeletionPlan?
    /// Set while Louppe only asks what can be deleted, which Cancel stops.
    @Published var photosDeletionCheck: CancelFlag?
    @Published var isPhotosOrganizationPresented = false
    let photosOrganizationModel = PhotosOrganizationReviewModel()
    private var photosOrganizationContext: PhotosOrganizationContext?
    private var photosOrganizationLoadTask: Task<Void, Never>?
    private var photosOrganizationCancellation: CancelFlag?
    private var photosOrganizationGeneration = UUID()
    /// Cancel was pressed on the album panel: the current update finishes
    /// and is checked first.
    @Published private(set) var isPhotosOrganizationCancelling = false
    /// The album result waits for the window to have no sheet before its
    /// sheet reopens (`RootView`), so it never races the setup sheet closing.
    @Published private(set) var isPhotosOrganizationResultPending = false

    private struct PhotosOrganizationContext: Sendable {
        let source: URL?
        let snapshotID: UUID
        let media: PhotosMediaSession
        let items: [PhotoItem]
        let filtered: [Int]
        let selected: [Int]
        func indices(for scope: SourceOrganizationScope) -> [Int] {
            switch scope {
            case .all: return Array(items.indices)
            case .filtered: return filtered
            case .selected: return selected
            }
        }
    }
    private var photosChooserAfterFilter = false
    @Published var isPhotosLibraryPresented = false
    /// An opening that ended without a review (Cancel or a failure) returns
    /// to the chooser once the window has no sheet (`RootView`).
    @Published private(set) var isPhotosChooserReturnPending = false
    @Published private(set) var photosBatch: PhotosReviewBatch?
    /// Only these files of `sourceFolder` are open; nil reviews the folder.
    @Published private(set) var fileSelection: FileSelection?
    @Published var photosReviewNetwork = false {
        didSet {
            guard photosReviewNetwork != oldValue else { return }
            reviewDefaults.set(photosReviewNetwork, forKey: PhotosNetworkPreferences.Keys.reviewImages)
            updatePhotosNetworkSettings()
        }
    }
    @Published var photosOriginalNetwork = false {
        didSet {
            guard photosOriginalNetwork != oldValue else { return }
            reviewDefaults.set(photosOriginalNetwork, forKey: PhotosNetworkPreferences.Keys.originals)
            updatePhotosNetworkSettings()
        }
    }
    @Published private(set) var photosReviewGeneration: UInt64 = 0
    private var photosNetworkSettingsRevision: UInt64 = 0
    private var photosNetworkSettingsTask: Task<Void, Never>?

    private var photosNetworkSettings: PhotosNetworkPreferences {
        PhotosNetworkPreferences(reviewImages: photosReviewNetwork, originals: photosOriginalNetwork)
    }

    private func updatePhotosNetworkSettings() {
        photosNetworkSettingsRevision &+= 1
        guard let session = photosBatch?.mediaSession else { return }
        let revision = photosNetworkSettingsRevision
        let settings = photosNetworkSettings
        let previous = photosNetworkSettingsTask
        // Serialize actor hops and capture both the value and destination. A
        // late toggle cannot borrow a newer batch or overtake its replacement.
        photosNetworkSettingsTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.photosNetworkSettingsRevision == revision,
                  self.photosBatch?.mediaSession === session else { return }
            await session.setImageNetwork(settings.reviewImages)
            await session.setOriginalNetwork(settings.originals)
            guard self.photosNetworkSettingsRevision == revision,
                  self.photosBatch?.mediaSession === session else { return }
            self.photosReviewGeneration &+= 1
        }
    }

    func waitForPhotosNetworkSettingsForTesting() async {
        await photosNetworkSettingsTask?.value
    }

    private var photosOpeningTask: Task<Void, Never>?
    private var photosOpeningGeneration = UUID()

    private let reviewDefaults: UserDefaults
    #if APP_STORE
    lazy var appStoreReviewPrompt = AppStoreReviewPrompt(defaults: reviewDefaults)
    #endif
    /// Anonymous usage counts: consent, local milestones and sending.
    let usageCounts: UsageCounts
    /// The launch's one ask, and the support letter due.
    let supportAsks: SupportAsks
    @Published private(set) var activeFileOperation: FileOperationKind? {
        didSet {
            updateFileOperationPowerActivity()
            if activeFileOperation != nil {
                dismissStatusNotice()
                let leavesItems = activeFileOperation == .photosOrganization || activeFileOperation == .photosDeletion
                if activeFileOperation == .exportCopy || leavesItems {
                    pauseQualityCueAnalysis()
                } else {
                    // Rollback may refresh shared file identity without an
                    // items assignment. Retire evidence before that mutation.
                    invalidateQualityCueAnalysis(keepingPaused: true)
                    if !filter.selectedQualityCues.isEmpty { applyFilter(preservingCurrent: true) }
                }
                pauseSessionContentChecks()
                if !leavesItems {
                    invalidateDuplicateBurstAnalysis(rebuildLayout: true)
                }
            } else {
                startQualityCueAnalysis()
                startSessionContentChecks()
            }
        }
    }
    @Published private(set) var xmpPublicationState:
        XMPPublicationLifecycleState = .idle {
        didSet { updateFileOperationPowerActivity() }
    }
    @Published private(set) var isSessionTransitioning = false {
        didSet {
            if isSessionTransitioning {
                cancelNeighbourPrefetch()
                pauseQualityCueAnalysis()
                pauseSessionContentChecks()
            } else if sourceFolder != nil {
                prefetchAroundCurrent()
                startQualityCueAnalysis()
                startSessionContentChecks()
            }
        }
    }
    @Published private(set) var isPreparingForTermination = false
    @Published private(set) var isRecoveringInterruptedOperations = false {
        didSet {
            updateFileOperationPowerActivity()
            if isRecoveringInterruptedOperations {
                invalidateQualityCueAnalysis(keepingPaused: true)
                if !filter.selectedQualityCues.isEmpty { applyFilter(preservingCurrent: true) }
                pauseSessionContentChecks()
            } else {
                startQualityCueAnalysis()
                startSessionContentChecks()
            }
        }
    }
    @Published private(set) var operationRecoveryReport:
        FileOperationJournal.RecoveryReport?
    /// The worker's concrete reason for entering recovery. Launch recovery
    /// cannot always know why a previous process stopped, but an in-process
    /// I/O failure must not be reduced to a generic "interrupted" notice.
    @Published private(set) var operationRecoveryCause: String?
    @Published private(set) var recoveryNeedsAttention = false
    /// True only while Louppe is actively changing state or checking an
    /// interrupted operation. A persistent recovery warning is deliberately
    /// not part of this gate: review and session management stay usable.
    var isFileOperationRunning: Bool {
        activeFileOperation != nil
            || isSessionTransitioning
            || isPreparingForTermination
            || isRecoveringInterruptedOperations
    }
    /// An unresolved journal reserves filesystem mutations for Recovery. It
    /// does not reserve ordinary review, ratings, navigation, or persistence.
    var isNewFileOperationBlocked: Bool {
        isFileOperationRunning || isXMPPublicationRunning
            || recoveryNeedsAttention
    }
    /// Successful recovery only needs acknowledgement when it did something
    /// visible. Merely verifying and retiring a stale record is silent.
    var operationRecoveryReportRequiresAcknowledgement: Bool {
        guard let report = operationRecoveryReport,
              !Self.recoveryReportNeedsAttention(report) else { return false }
        return report.preservedCopies > 0
            || report.preservedMoves > 0
            || report.restoredFiles > 0
            || report.removedPartialCopies > 0
    }
    /// One concise explanation for the nonmodal warning. Reconnecting a
    /// drive is suggested only when Recovery actually found an unavailable
    /// volume; identity mismatches and lock contention need different advice.
    var recoveryAttentionMessage: String? {
        guard recoveryNeedsAttention,
              let report = operationRecoveryReport else { return nil }

        if report.operationLockUnavailable {
            return L10n.text("Another Louppe window is recovering files. Close it, then retry recovery. Reviewing remains available.")
        }

        let interruptionPrefix = operationRecoveryCause.map {
            $0.hasSuffix(".") ? "\($0) " : "\($0). "
        } ?? ""
        let completedNotice = report.preservedCopies > 0
                || report.preservedMoves > 0
                || report.restoredFiles > 0
                || report.removedPartialCopies > 0
            ? L10n.text("Other files were handled safely. ")
            : ""
        if !report.unavailableVolumes.isEmpty {
            let driveNames = report.unavailableVolumes.map { path in
                let name = URL(fileURLWithPath: path).lastPathComponent
                return name.isEmpty ? path : name
            }
            let drives = driveNames.count == 1
                ? "“\(driveNames[0])”"
                : driveNames.map { "“\($0)”" }.joined(separator: ", ")
            return interruptionPrefix + completedNotice
                + L10n.plural("recovery-unavailable-drives", driveNames.count)
                + L10n.text("Reconnect \(drives), then retry recovery. Reviewing remains available.")
        }

        let count = max(report.unresolvedFiles, 1)
        let message = interruptionPrefix + completedNotice
            + L10n.plural("Louppe couldn't finish checking %lld interrupted files. ", count)
            + L10n.text("Uncertain files remain untouched. Reviewing stays available; Copy, Move, Rename, Organize, and Clean Up are paused until recovery finishes.")
        return message
    }
    /// A sheet, popover, confirmation, or recovery alert owns keyboard/menu
    /// input until it is dismissed. All session command surfaces share this
    /// definition so one route cannot mutate state behind another.
    var isSessionCommandPresentationActive: Bool {
        isActionPalettePresented || isSessionCommandPresentationActiveExcludingActionPalette
    }

    var isSessionCommandPresentationActiveExcludingActionPalette: Bool {
        isPhotosLibraryPresented
            || isPhotosOrganizationPresented
            || isExportPresented
            || isOrganizePresented
            || isRenamePresented
            || supportLetter != nil
            || isFilterPresented
            || isSortPresented
            || isReviewStatusPresented
            || isClearAllRatingsConfirmationPresented
            || isClearStarsAndLabelsConfirmationPresented
            || isLegacySessionMigrationConfirmationPresented
            || isSessionRecoveryPresented
            || pendingCleanUp != nil
            || cleanUpError != nil
            || pairingMetadataError != nil
            || originalHandoffAlert != nil
            || pendingOpenWith != nil
            || isRecoveringInterruptedOperations
            || operationRecoveryReportRequiresAcknowledgement
            || isProgressFlowLocking
            || sourceRestoreSaveFailure != nil
    }

    /// Opens Filter for Command-F and lets its search field claim focus once.
    /// Keeping the request in the store bridges the toolbar popover's delayed
    /// creation without making ordinary toolbar clicks steal keyboard focus.
    func presentFilterSearch() {
        filterSearchFocusRequestGeneration &+= 1
        isFilterPresented = true
    }

    func takeFilterSearchFocusRequest() -> Bool {
        guard fulfilledFilterSearchFocusRequestGeneration
                != filterSearchFocusRequestGeneration else { return false }
        fulfilledFilterSearchFocusRequestGeneration =
            filterSearchFocusRequestGeneration
        return true
    }
    var isCleaningUp: Bool { activeFileOperation == .cleanUp }
    var isCopyingExport: Bool { activeFileOperation == .exportCopy }
    var isMovingExport: Bool { activeFileOperation == .exportMove }
    var isOrganizingSource: Bool { activeFileOperation == .organizeSource }
    var isRenamingSource: Bool { activeFileOperation == .renameSource }
    var isChangingSourceFiles: Bool {
        isOrganizingSource || isRenamingSource
    }
    var isXMPPublicationRunning: Bool {
        switch xmpPublicationState {
        case .preflighting, .publishing, .cancelling:
            return true
        default:
            return false
        }
    }
    private var hasXMPPublicationSessionState: Bool {
        xmpPublicationState != .idle
    }
    var canRate: Bool {
        return !items.isEmpty
            && !isFileOperationRunning
            && !isLegacySessionMigrationConfirmationPresented
    }
    /// `canRate` for the current photo or selection.
    var canRateSelection: Bool { canRate && (viewMode != .map || mapHasTarget) }
    var canExport: Bool {
        !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    var canCleanUp: Bool {
        if photosBatch != nil { return canAddToPhotosAlbum }
        return camera?.canDelete != false && !isRefreshingCamera && !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    var canOrganizeSource: Bool {
        // Rename and Organize plan against the whole folder.
        photosBatch == nil && camera == nil && fileSelection == nil && !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    /// Why Rename and Organize are off for a reason the photographer can change.
    var wholeFolderToolsUnavailableReason: String? {
        if camera != nil { return CameraSession.unavailable }
        return fileSelection == nil ? nil : L10n.text("Needs the whole folder: choose File → Open Whole Folder")
    }
    var canAddToPhotosAlbum: Bool {
        guard case .ready = phase else { return false }
        return photosBatch?.mediaSession != nil && !items.isEmpty
            && !isNewFileOperationBlocked && !isLegacySessionMigrationConfirmationPresented
    }
    var canRenameSource: Bool { canOrganizeSource }
    /// It reads every byte of every file, which a cable is too slow for.
    var canFindExactDuplicates: Bool { camera == nil }

    /// Retained for the complete filesystem transaction. This prevents idle
    /// system sleep while Copy, Move, Trash, restore, or recovery is active.
    /// macOS still sleeps when a MacBook lid is explicitly closed, so Copy's
    /// worker separately tolerates a removable source remount after wake.
    private var fileOperationPowerActivity: NSObjectProtocol?
    /// Held only after choosing a palette action and before the native sheet
    /// has fully dismissed. The follow-up always invokes an existing,
    /// separately guarded SessionStore action.
    private var actionPaletteFollowUp: (@MainActor () -> Void)?
    var isPreventingIdleSystemSleep: Bool {
        fileOperationPowerActivity != nil
    }

    private func updateFileOperationPowerActivity() {
        let shouldPreventSleep = activeFileOperation != nil
            || isXMPPublicationRunning
            || isRecoveringInterruptedOperations
        if shouldPreventSleep, fileOperationPowerActivity == nil {
            fileOperationPowerActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: L10n.text("Louppe is safely transferring files or writing metadata")
            )
        } else if !shouldPreventSleep,
                  let activity = fileOperationPowerActivity {
            ProcessInfo.processInfo.endActivity(activity)
            fileOperationPowerActivity = nil
        }
    }

    /// One undo step can hold several photo changes (e.g. "clear all"),
    /// so a single ⌘Z restores the whole batch.
    private enum MetadataDimension {
        case decision
        case stars
        case color
        /// Clear Stars and Labels: both fields, decisions untouched.
        case starsAndColor
        case all
    }
    private struct MetadataChange {
        /// A complete before-image keeps every physical file's metadata
        /// coherent, while `dimension` makes undo restore only the attribute
        /// changed by that action.
        let previous: PhotoFileMetadataSnapshot
    }
    /// A photo removed by Clean Up, with everything needed to bring it back:
    /// its former position in `items` and where each file landed in the Trash.
    private struct RemovedPhoto: Sendable {
        let index: Int
        let item: PhotoItem
        let trashedFiles: [TrashedFile]
    }
    private enum UndoStep {
        case metadata(
            MetadataDimension,
            [MetadataChange],
            previousFileID: String?
        )
        case cleanUp(
            [RemovedPhoto],
            previousItemID: String?,
            previousIndex: Int,
            pairComponents: Bool
        )
        case organization(SourceOrganizationUndoRecord)
    }
    private var undoStack: [UndoStep] = []
    static let undoStepLimit = 500
    /// Metadata steps keep complete per-file before-images (72 bytes each).
    /// 500 whole-folder batches of 100k RAW+JPEG pairs would retain 6.7 GiB,
    /// so their history also has a byte budget, charged by reserved capacity.
    /// It scales with physical memory (approved by Alex, 4 November 2026):
    /// 256 MiB up to 16 GB, then about 2% of memory, at most 2 GiB.
    nonisolated static let undoMetadataByteBudgetFloor = 256 << 20
    nonisolated static let undoMetadataByteBudgetCap = 2 << 30
    nonisolated static func undoMetadataByteBudgetLimit(physicalMemory: UInt64) -> Int {
        guard physicalMemory > 16 << 30 else { return undoMetadataByteBudgetFloor }
        let scaled = physicalMemory / 50
        return Int(min(UInt64(undoMetadataByteBudgetCap),
                       max(UInt64(undoMetadataByteBudgetFloor), scaled)))
    }
    static let undoMetadataByteBudgetDefault = undoMetadataByteBudgetLimit(
        physicalMemory: ProcessInfo.processInfo.physicalMemory)
    /// Tests may lower it; production keeps the default.
    var undoMetadataByteBudget = SessionStore.undoMetadataByteBudgetDefault
    private var saveDebounce: DispatchWorkItem?
    private var foregroundDeferredSaveTask: Task<Void, Never>?
    private var saveDeadline: DispatchWorkItem?
    /// Newly proven fingerprints of reviewed files that no captured snapshot
    /// holds yet. Any save within `contentCheckpointDelay` carries them;
    /// otherwise `contentCheckpointWork` schedules one, and every discard
    /// barrier flushes them.
    private var contentCheckpointPending = false
    private var contentCheckpointWork: DispatchWorkItem?
    private var saveTrailingGeneration: UInt64 = 0
    private var saveCycleGeneration: UInt64 = 0
    private var pendingPersistenceTask: Task<SaveOutcome, Never>?
    private var retrySaveRequest: SaveRequest?
    /// A backup-only success stays manually retryable so its folder sidecar
    /// can be repaired later, but it must never turn Close or Quit into a
    /// requirement: the captured ratings are already durable.
    private var retrySaveIsOptionalSidecarRepair = false
    /// Monotonic within one opened-folder access. A completed older save can
    /// advance durability only through the generation it actually captured;
    /// it can never make a newer rating look clean.
    private var sessionChangeGeneration: UInt64 = 0
    private var durableSessionChangeGeneration: UInt64?
    private var persistenceGenerationAccessID: UUID?
    let saveActivity = SaveActivity()
    private(set) var activePersistenceSaveCount: Int {
        get { saveActivity.activeSaves }
        set {
            // The warning banner and problem sheet hide Retry while a save runs.
            if persistenceWarning != nil { objectWillChange.send() }
            saveActivity.activeSaves = newValue
        }
    }
    private var saveRequestedWhilePersistenceBusy = false
    /// Inspectable by focused concurrency tests; production uses the flag only
    /// to coalesce repeated maximum-age checkpoints behind one active write.
    var hasDeferredPersistenceSave: Bool {
        saveRequestedWhilePersistenceBusy
    }

#if LOUPPE_TEST_SEAMS
    /// Signals the actual checkpoint await, after optional navigation flushes.
    var onAwaitingPersistenceCheckpointForTesting: (() -> Void)?
#endif

    /// Deterministic test barrier for completion observers that run separately
    /// from a caller awaiting one specific persistence task.
    @discardableResult
    func waitForPersistenceIdleForTesting(
        timeout: Duration = .seconds(5)
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while activePersistenceSaveCount > 0
            || saveRequestedWhilePersistenceBusy {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return true
    }
    private var filterDebounce: DispatchWorkItem?
    /// Verified recovery results waiting to be applied as one batch. Metadata
    /// and the visible projection change together inside that batch, so no
    /// command, selection, navigation or scope capture can observe one without
    /// the other. Unapplied results are simply not restored yet.
    private struct VerifiedContentResult {
        let file: PhotoFile
        let result: Result<SessionVerifiedFile, any Error>
        let recordIndices: [Int]
    }
    private var pendingContentResults: [VerifiedContentResult] = []
    private var pendingContentResultsOwner: (scan: UInt64, content: UInt64)?
    private var pendingContentResultsWork: DispatchWorkItem?
    private var contentResultsNotBefore = ContinuousClock.now
    private var contentResultsNeedCheckpoint = false
    private var isApplyingContentResults = false
    private var contentResultsNeedProjection = false
    /// Minimum interval between recovery batches; tests lengthen it to hold results.
    var recoveryBatchMinimumInterval: Duration = .milliseconds(100)
#if LOUPPE_TEST_SEAMS
    private(set) var recoveryBatchesAppliedForTesting = 0
    var pendingRecoveryResultCountForTesting: Int { pendingContentResults.count }
    var contentCheckpointIsPendingForTesting: Bool { contentCheckpointPending }
    var contentResultsNeedCheckpointForTesting: Bool { contentResultsNeedCheckpoint }
#endif
    private var prefetchDebounce: DispatchWorkItem?
    private var fullImagePrefetchTask: Task<Void, Never>?
    private var highResolutionPrefetchTask: Task<Void, Never>?
    private var standInPrefetchTask: Task<Void, Never>?
    private var handedOverFullPrefetch: Task<Void, Never>?
    private var handedOverSourcePrefetch: Task<Void, Never>?
    /// The new photo's Fit decode, asked for at the press. Its view joins it.
    private var stepRequest: (revision: PhotoContentRevision, task: Task<Void, Never>)?
    private var lastStep: ContinuousClock.Instant?
    private(set) var isIsolatedStep = true
    private var prefetchGeneration: UInt64 = 0
    /// 1 after a step forward or a mark, -1 after a step back, 0 after a jump.
    private var navigationDirection = 1
    private var prefetchRawDisplayMode = RawDisplayMode(
        rawValue: UserDefaults.standard.string(forKey: RawDisplayMode.preferenceKey) ?? ""
    ) ?? .fast
    private var prefetchRawDecoder = AppleRawDecoder.load()
    private var scanTask: Task<Void, Never>?
    private var duplicateBurstAnalysisTask: Task<Void, Never>?
    private let duplicateBurstGrouping: @Sendable (DuplicateBurstAnalysis.Result, DuplicateBurstAnalysis.ReviewMode, Int, TimeInterval) async throws -> [DuplicateBurstAnalysis.Group]
    private var duplicateBurstAnalysisGeneration: UInt64 = 0
    private var duplicateBurstRequestedMode: DuplicateBurstAnalysis.ReviewMode?
    private var duplicateBurstRequestedCurrentID: String?
    private var duplicateBurstRequestedSelectionIDs: Set<String> = []
    private var duplicateBurstAnalysisResult: DuplicateBurstAnalysis.Result?
    /// Membership depends on analysis and sensitivity, never ratings, sorting,
    /// or the ordinary filter. Keep one layout so those changes only project
    /// existing groups instead of repeating the near-hash search on main.
    private var duplicateBurstGroupCache: (
        mode: DuplicateBurstAnalysis.ReviewMode,
        distance: Int,
        interval: TimeInterval,
        groups: [DuplicateBurstAnalysis.Group]
    )?
    /// Stable content revisions captured when local analysis began. A result
    /// cannot appear after a same-path replacement, rescan, or RAW+JPEG
    /// projection change, even if its detached task reaches completion late.
    private var duplicateBurstAnalysisRevisions: [String: PhotoContentRevision] = [:]
    private let persistence: any SessionPersistenceClient
    private let photosDecisions: PhotosReviewDecisions
    private let saveTrailingDelay: TimeInterval
    private let saveMaximumDelay: TimeInterval
    private let contentCheckpointDelay: TimeInterval
    /// Nil selects the production Application Support journal directory.
    /// Tests can inject a disposable root and must explicitly opt into launch
    /// recovery, so constructing a view-model can never touch live user files.
    private let operationJournalDirectory: URL?
    /// The selected source folder remains accessible for the entire open
    /// session. This is a no-op in the normal unsigned development build and
    /// a balanced security-scope token in the App Store build.
    private var sourceFolderAccess: SecurityScopedFolderAccess?
    private let sourceResourceAccess: SecurityScopedResourceAccess
    var mediaReadAccess: MediaReadAccess? { sourceFolderAccess?.makeReadAuthority() }
    /// Stored export-destination bookmarks are opened only while the durable
    /// recovery worker is reconciling its own operation journal.
    private var recoveryDestinationAccesses: [SecurityScopedFolderAccess] = []
    private var saveSequence: UInt64 = 0
    private var latestReportedSaveSequence: UInt64 = 0
    private var persistenceAccess: SessionPersistence.AccessContext?
    private var scanGeneration: UInt64 = 0
    private(set) var folderOpenGeneration: UInt64 = 0
    private var cleanUpGeneration: UInt64 = 0
    private var xmpPublicationGeneration: UInt64 = 0
    private var xmpPublicationCancelFlag: CancelFlag?
    private var xmpPublicationTask: Task<Void, Never>?
    private struct XMPPublicationSessionToken: Equatable {
        let generation: UInt64
        let scanGeneration: UInt64
        let folder: URL?
    }
    private var xmpPublicationSessionToken: XMPPublicationSessionToken?
    private var deferredFolderOpen: URL?
    private var deferredPinnedFolderIdentity: PinnedFolderIdentity?
    /// The source-request generation that parked `deferredFolderOpen`.
    private var deferredFolderOpenGeneration: UInt64?
    private var deferredFileSelection: FileSelection?
    /// The session affected by an interrupted mutation. Both the exact path
    /// bytes and stable directory identity must still match before a delayed
    /// rescan can touch the current session.
    private struct RecoveryRescanTarget {
        let folder: URL
        let identity: SessionPersistence.SourceFolderIdentity
    }
    private var recoveryRescanTarget: RecoveryRescanTarget?
    private var preparedIndex = PreparedSessionIndex()
    private var itemStructureNeedsRebuild = true
#if LOUPPE_TEST_SEAMS
    private(set) var structuralIndexGenerationForTesting: UInt64 = 0
    var pendingContentFileIDsForTesting: Set<String> { sessionContentPendingFileIDs }
#endif
    private struct ScanResumeIdentity {
        let folder: URL
        let currentItemID: String?
        let selectedItemIDs: Set<String>
    }
    private var scanResumeIdentity: ScanResumeIdentity?
    private var nextScanResumeIdentityOverride: ScanResumeIdentity?
    private var deferredOrganizationUndo: SourceOrganizationUndoRecord?
    /// Current file ID -> byte-exact parent path as it existed before Louppe
    /// first organized that physical file. Identity-based session restore
    /// remaps these keys after every organizer rescan.
    private var organizationOriginFolderPathBytesByFileID: [String: Data] = [:]
    private var organizationGeneration: UInt64 = 0
    @Published private(set) var organizationProgress:
        SourceOrganizationProgress?
    /// The pre-move save for a Rename or Organize started from its sheet is
    /// running: the sheet's actions wait and show "Saving review decisions…".
    @Published private(set) var isSourceChangeSaving = false
    /// Undo's save failed before the restore began; the alert offers Retry.
    @Published private(set) var sourceRestoreSaveFailure: SourceRestoreSaveFailure?
    @Published var organizationError: String?
    /// A Rename, Organize or restore that finished with problems, shown in
    /// its own sheet (`presentableSourceOperationProblem`).
    @Published private(set) var sourceOperationProblem: SourceOperationProblem?
    #if LOUPPE_TEST_SEAMS
    /// Captures show the panel's Undo without a real undo record.
    var treatsNoticeAsNextUndoForTesting = false

    /// Shows a source-operation notice as if its sheet had just closed.
    func presentSourceFileOperationNoticeForTesting(kind: SourceFileChangeKind, outcome: SourceOrganizationOutcome,
                                                    undoRecordID: UUID? = nil) {
        guard let notice = SourceOperationNotice(kind: kind, outcome: outcome, error: nil, undoRecordID: undoRecordID) else { return }
        publishStatusNotice(.sourceOperation(notice))
    }

    /// Shows a count report as if its job had just ended cleanly.
    func presentCountReportForTesting(_ notice: CountReportNotice) {
        publishStatusNotice(.countReport(notice))
    }

    /// Opens Export with a test's worker, as `presentExport` does.
    func presentExportForTesting(exporter: ExportManager, mode: ExportMode = .copy) {
        exportFlow = ExportFlowOwner(store: self, mode: mode, exporter: exporter)
        isExportPresented = true
    }

    func presentXMPPublicationForTesting(_ state: XMPPublicationLifecycleState) {
        xmpPublicationState = state
    }

    /// The last Rename, Organize or restore outcome, for inspection.
    private(set) var lastSourceOperationOutcomeForTesting: SourceOrganizationOutcome?

    func presentSourceFileOperationForTesting(progress: SourceOrganizationProgress? = nil) {
        organizationProgress = progress
    }

    /// Awaited after the recovery worker returns, before its report lands.
    var operationRecoveryWillFinishForTesting: (@MainActor () async -> Void)?

    /// Replaces the Rename and Organize worker: its result arrives in the
    /// same turn the setup sheet hands the job to the panel.
    var sourceOrganizationResultForTesting: SourceOrganizationResult?

    /// A result with problems in its Root sheet, as if its job had just ended.
    func presentSourceOperationProblemForTesting(kind: SourceFileChangeKind, outcome: SourceOrganizationOutcome,
                                                 error: String? = nil) {
        organizationError = error
        sourceOperationProblem = SourceOperationProblem(kind: kind, outcome: outcome)
    }

    /// Clean Up running (or, with nil, finished) without the worker: the flow,
    /// the lock and the panel follow `cleanUpProgress` as in production.
    func presentCleanUpProgressForTesting(_ progress: CleanUpProgress?) {
        activeFileOperation = progress == nil ? nil : .cleanUp
        cleanUpProgress = progress
    }
    #endif
    private var ratingTally = (yes: 0, no: 0, undecided: 0)
    private var mixedRatingCount = 0
    private var starTally: [StarRating: Int] = [:]
    private var unratedStarCountStorage = 0
    private var mixedStarCountStorage = 0
    private var colorTally: [PhotoColorLabel: Int] = [:]
    private var noColorCountStorage = 0
    private var mixedColorCountStorage = 0
    /// Physical ids include hidden JPEG partners, so rating undo remains
    /// stable across an in-memory pairing projection.
    private var itemIndexByFileID: [String: Int] = [:]
    /// Exact unambiguous RAW+JPEG relationships, cached at the same structural
    /// boundary as the item/file index so menu enablement stays O(1).
    private var rawJPEGPairs: [(raw: PhotoFile, jpeg: PhotoFile)] = []
    var rawJPEGPairCount: Int { rawJPEGPairs.count }

    @Published private(set) var availableTypes: [String] = []
    @Published private(set) var availableMediaKinds: [MediaKind] = []
    @Published private(set) var availableCameras: [String] = []
    @Published private(set) var availableLenses: [String] = []
    @Published private(set) var availableFilmSimulations: [FujiFilmSimulation] = []
    @Published private(set) var availableSubfolders: [String] = []
    @Published private(set) var availableCaptureDates: [Date] = []
    @Published private(set) var availableCaptureYears: [CaptureYear] = []
    @Published private(set) var captureDateRange: ClosedRange<Date>?
    @Published private(set) var apertureRange: ClosedRange<Double>?
    @Published private(set) var shutterRange: ClosedRange<Double>?
    @Published private(set) var isoRange: ClosedRange<Double>?
    @Published private(set) var durationRange: ClosedRange<Double>?
    @Published private(set) var videoFrameRateRange: ClosedRange<Double>?
    @Published private(set) var typeCounts: [String: Int] = [:]
    @Published private(set) var mediaKindCounts: [MediaKind: Int] = [:]
    @Published private(set) var cameraCounts: [String: Int] = [:]
    @Published private(set) var lensCounts: [String: Int] = [:]
    @Published private(set) var filmSimulationCounts: [FujiFilmSimulation: Int] = [:]
    @Published private(set) var videoResolutionCounts: [String: Int] = [:]
    @Published private(set) var videoCodecCounts: [String: Int] = [:]
    @Published private(set) var subfolderCounts: [String: Int] = [:]
    @Published private(set) var captureDateCounts: [Date: Int] = [:]
    @Published private(set) var captureYearCounts: [CaptureYear: Int] = [:]
    @Published private(set) var unknownDateCount = 0

    var availableVideoResolutions: [String] {
        videoResolutionCounts.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    var availableVideoCodecs: [String] {
        videoCodecCounts.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    nonisolated static let sidecarName = SessionConstants.sidecarName

    init(
        persistence: any SessionPersistenceClient = SessionPersistence(),
        photosDecisions: PhotosReviewDecisions = .shared,
        photosLibrary: any PhotosLibraryClient = PhotosLibraryService.shared,
        photosOrganization: any PhotosLibraryOrganizationClient = PhotosLibraryOrganizationService.shared,
        photosDeletion: any PhotosDeletionLibrary = NativePhotosDeletionLibrary.shared,
        saveTrailingDelay: TimeInterval = 0.5,
        saveMaximumDelay: TimeInterval = 5,
        contentCheckpointDelay: TimeInterval = 5,
        operationJournalDirectory: URL? = nil,
        automaticallyRecoversInterruptedOperations: Bool = false,
        reviewDefaults: UserDefaults = .standard,
        /// Nil records milestones without sending them.
        usageCountsSender: (any UsageCountsSending)? = UsageCountsTransmission.liveSender(),
        recentFolderOperations: SecurityScopedFolderBookmarks.Operations = .live,
        pinnedFolders: PinnedFoldersStore? = nil,
        /// Nil enables preparation only for the app's standard defaults outside XCTest.
        pinnedFolderPreparationConfiguration: PinnedFolderPreparation.Configuration? = nil,
        archiveNavigationPersistence: ArchiveNavigationPersistence? = nil,
        sourceResourceAccess: SecurityScopedResourceAccess = .live,
        sessionContentVerification: @escaping @Sendable (PhotoFile, SessionContentProof?) async throws -> SessionContentProof = {
            try await SessionContentVerificationLane.shared.verify($0, knownProof: $1)
        },
        qualityCueMeasurement: (@Sendable (PhotoItem) async -> QualityCueEvidence)? = nil,
        qualityCueResources: @escaping @Sendable () -> QualityCueWorkPolicy.Resources = {
            .current
        },
        qualityCueRest: @escaping @Sendable (Duration) async -> Void = {
            try? await Task.sleep(for: $0)
        },
        duplicateBurstGrouping: @escaping @Sendable (DuplicateBurstAnalysis.Result, DuplicateBurstAnalysis.ReviewMode, Int, TimeInterval) async throws -> [DuplicateBurstAnalysis.Group] = {
            try $0.groupsCancellable(for: $1, visualDistance: $2, burstInterval: $3)
        }
    ) {
        self.persistence = persistence
        self.archiveNavigationPersistence = archiveNavigationPersistence ?? ArchiveNavigationPersistence(
            fileURL: reviewDefaults === UserDefaults.standard ? nil
                : FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-TestNavigation-\(UUID()).json"))
        self.sourceResourceAccess = sourceResourceAccess
        self.pinnedFolders = pinnedFolders ?? PinnedFoldersStore(
            storageDirectory: reviewDefaults === UserDefaults.standard
                ? PinnedFoldersStore.defaultStorageDirectory
                : FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-TestPins-\(UUID())"),
            observesSystemChanges: reviewDefaults === UserDefaults.standard)
        self.pinnedFolderPreparation = PinnedFolderPreparation(
            pins: self.pinnedFolders, defaults: reviewDefaults,
            // Test hosts never prepare the real pins, even with standard defaults.
            configuration: pinnedFolderPreparationConfiguration
                ?? (reviewDefaults === UserDefaults.standard && !RebuildableCacheLocation.isTestHost ? .init() : nil),
            resources: qualityCueResources)
        self.photosDecisions = photosDecisions
        self.photosLibrary = photosLibrary
        self.photosOrganization = photosOrganization
        self.photosDeletion = photosDeletion
        self.photosBrowser = PhotosLibraryBrowser(defaults: reviewDefaults, service: photosLibrary)
        self.sessionContentVerification = sessionContentVerification
        self.usesDefaultQualityCueMeasurement = qualityCueMeasurement == nil
        self.qualityCueMeasurement = qualityCueMeasurement ?? { await QualityCueEvidence.measure($0) }
        self.qualityCueResources = qualityCueResources
        self.qualityCueRest = qualityCueRest
        self.duplicateBurstGrouping = duplicateBurstGrouping
        self.reviewDefaults = reviewDefaults
        self.recentFolderOperations = recentFolderOperations
        recents = SecurityScopedFolderBookmarks.Recents(from: reviewDefaults)
        self.usageCounts = UsageCounts(defaults: reviewDefaults, sender: usageCountsSender)
        self.supportAsks = SupportAsks(defaults: reviewDefaults)
        let photosNetworkSettings = PhotosNetworkPreferences.load(from: reviewDefaults)
        photosReviewNetwork = photosNetworkSettings.reviewImages
        photosOriginalNetwork = photosNetworkSettings.originals
        if let saved = reviewDefaults.object(forKey: Self.burstGroupingIntervalKey) as? Double,
           saved.isFinite {
            burstGroupingInterval = min(max(saved, CaptureBurstIntervalInput.range.lowerBound), CaptureBurstIntervalInput.range.upperBound)
        }
        qualityCuePreferences = CameraQualityWarningPreferences.load(from: reviewDefaults)
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        viewMode = preferences.defaultView
        if Self.remembersLeadingPane(in: reviewDefaults),
           let width = reviewDefaults.object(forKey: Self.archiveFolderPaneWidthKey) as? Double, width.isFinite {
            archiveFolderPaneWidth = ArchiveFolderPaneWidth.clamped(CGFloat(width))
        }
        if Self.remembersLeadingPane(in: reviewDefaults),
           let pane = reviewDefaults.string(forKey: Self.archiveLeadingPaneKey).flatMap(ArchiveLeadingPane.init(rawValue:)) {
            archiveLeadingPane = pane
        }
        sort = preferences.defaultSort
        isGroupingEnabled = preferences.isGroupingEnabled
        self.saveTrailingDelay = max(0, saveTrailingDelay)
        // These clocks are independent: production normally uses a longer
        // maximum dirty age, while tests deliberately put the hard deadline
        // first to prove it is not just the trailing debounce firing.
        self.saveMaximumDelay = max(0, saveMaximumDelay)
        self.contentCheckpointDelay = max(0, contentCheckpointDelay)
        self.operationJournalDirectory = operationJournalDirectory
        // ImageIO's RAW reader can register defaults on a metadata worker.
        // Combine does not move notification delivery to the owner's actor.
        qualityCuePreferencesObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reloadQualityCuePreferences()
                    self?.reloadPrefetchPreferences()
                }
            }
        loadRecents()
        pinnedFolderPreparation.isEligible = { [weak self] in self?.isWelcomeIdleForPreparation ?? false }
        pinnedFolderPreparation.pairingMode = { [weak self] in self?.rawJPEGPairingMode ?? .separate }
        pinnedFolderPreparation.recentPaths = { [weak self] in
            self?.recentFolders.map(\.standardizedFileURL.path) ?? []
        }
#if LOUPPE_TEST_SEAMS
        publicationTurnObserver = objectWillChange.sink { [weak self] _ in self?.notePublicationTurn() }
#endif
        if automaticallyRecoversInterruptedOperations,
           FileOperationJournal.hasPendingOperations(
            directory: operationJournalDirectory
           ) {
            beginInterruptedOperationRecovery()
        }
        pinnedFolderPreparation.welcomeDidAppear()
    }

    /// Pinned-folder preparation runs only on an idle Welcome: no session
    /// open or opening, no transition, recovery, file operation or Quit.
    private var isWelcomeIdleForPreparation: Bool {
        guard case .welcome = phase else { return false }
        return scanTask == nil && items.isEmpty && photosBatch == nil && !isFileOperationRunning
    }

    // MARK: - Interrupted file-operation recovery

    /// Retries every still-active journal. Existing files are never
    /// overwritten; an unavailable volume or identity mismatch remains
    /// visible for another retry instead of being guessed around.
    var canRetryInterruptedOperationRecovery: Bool {
        recoveryNeedsAttention && !isFileOperationRunning
    }
    var canKeepInterruptedFilesAsTheyAre: Bool {
        recoveryNeedsAttention && !isFileOperationRunning
    }

    func retryInterruptedOperationRecovery() {
        guard canRetryInterruptedOperationRecovery else { return }
        // The user may have opened the affected folder while the warning was
        // nonmodal. Capture its exact identity so any files restored by this
        // retry become visible through a safe same-folder rescan.
        beginInterruptedOperationRecovery(rescanOnSuccess: sourceFolder != nil)
    }

    /// Explicitly discard only Louppe's recovery bookkeeping. Media stays at
    /// its current paths, so a permanently ambiguous record cannot disable
    /// future Copy, Move, Rename, Organize, or Clean Up actions forever.
    func keepInterruptedFilesAsTheyAre() {
        guard canKeepInterruptedFilesAsTheyAre else { return }
        captureRecoveryRescanTargetForCurrentFolder()
        operationRecoveryReport = nil
        recoveryNeedsAttention = false
        isRecoveringInterruptedOperations = true

        let journalDirectory = operationJournalDirectory
        let worker = Task.detached(priority: .userInitiated) {
            FileOperationJournal.keepFilesAsTheyAreAndForgetPendingOperations(
                directory: journalDirectory
            )
        }
        Task { @MainActor [weak self] in
            let report = await worker.value
            guard let self else { return }
            self.isRecoveringInterruptedOperations = false
            let needsAttention = Self.recoveryReportNeedsAttention(report)
            self.recoveryNeedsAttention = needsAttention
            self.finishRecoveryDestinationAccesses(retaining: needsAttention)
            self.operationRecoveryReport = needsAttention ? report : nil
            let rescanTarget = self.recoveryRescanTarget
            if !needsAttention {
                self.operationRecoveryCause = nil
                self.recoveryRescanTarget = nil
            }

            let deferred = self.takeDeferredFolderOpen()
            if let deferred {
                self.openFolder(deferred.url, expectedPinnedIdentity: deferred.pinnedIdentity,
                                selection: deferred.selection)
            } else if let rescanTarget,
                      self.recoveryRescanTargetMatchesCurrentSession(
                        rescanTarget
                      ) {
                self.rescan()
            }
        }
    }

    func dismissOperationRecoveryReport() {
        operationRecoveryReport = nil
        operationRecoveryCause = nil
    }

    private func beginInterruptedOperationRecovery(
        rescanOnSuccess: Bool = false
    ) {
        guard !isFileOperationRunning else { return }
        if recoveryDestinationAccesses.isEmpty {
            recoveryDestinationAccesses = SecurityScopedFolderBookmarks
                .beginRecoveryDestinationAccesses()
        }
        if rescanOnSuccess {
            captureRecoveryRescanTargetForCurrentFolder()
        }
        operationRecoveryReport = nil
        recoveryNeedsAttention = false
        isRecoveringInterruptedOperations = true

        let journalDirectory = operationJournalDirectory
        let worker = Task.detached(priority: .userInitiated) {
            FileOperationJournal.recoverPendingOperations(
                directory: journalDirectory
            )
        }
        Task { @MainActor [weak self] in
            let report = await worker.value
            #if LOUPPE_TEST_SEAMS
            if let hold = self?.operationRecoveryWillFinishForTesting { await hold() }
            #endif
            guard let self else { return }
            self.isRecoveringInterruptedOperations = false
            let needsAttention = Self.recoveryReportNeedsAttention(report)
            self.recoveryNeedsAttention = needsAttention
            self.finishRecoveryDestinationAccesses(retaining: needsAttention)
            let changedFiles = report.preservedCopies > 0
                || report.preservedMoves > 0
                || report.restoredFiles > 0
                || report.removedPartialCopies > 0
            self.operationRecoveryReport = needsAttention || changedFiles
                ? report
                : nil
            if !needsAttention, !changedFiles {
                self.operationRecoveryCause = nil
            }

            let deferred = self.takeDeferredFolderOpen()
            let rescanTarget = self.recoveryRescanTarget
            if !needsAttention {
                self.recoveryRescanTarget = nil
            }
            if let deferred {
                self.openFolder(deferred.url, expectedPinnedIdentity: deferred.pinnedIdentity,
                                selection: deferred.selection)
            } else if let rescanTarget,
                      self.recoveryRescanTargetMatchesCurrentSession(
                        rescanTarget
                      ) {
                self.rescan()
            }
        }
    }

    private func finishRecoveryDestinationAccesses(retaining needsAttention: Bool) {
        guard !needsAttention else { return }
        recoveryDestinationAccesses.forEach { $0.stop() }
        recoveryDestinationAccesses = []
        SecurityScopedFolderBookmarks.clearRecoveryDestinations()
    }

    private func captureRecoveryRescanTargetForCurrentFolder() {
        // A retry can happen after the user switches folders. Never retain a
        // target captured for an earlier session when the current folder has
        // gone away or can no longer be identified.
        recoveryRescanTarget = nil
        guard let folder = sourceFolder,
           let identity = persistenceAccess?.folderIdentity
                ?? (try? SessionPersistence.SourceFolderIdentity.capture(
                    at: folder
                )) else {
            return
        }
        recoveryRescanTarget = RecoveryRescanTarget(
            folder: folder,
            identity: identity
        )
    }

    private static func recoveryReportNeedsAttention(
        _ report: FileOperationJournal.RecoveryReport
    ) -> Bool {
        report.operationLockUnavailable || report.hasUnresolvedFiles
    }

    private func recoveryRescanTargetMatchesCurrentSession(
        _ target: RecoveryRescanTarget
    ) -> Bool {
        guard let folder = sourceFolder,
              FileOperationJournal.exactPathsEqual(folder, target.folder)
        else { return false }
        return target.identity.matches(folder: folder)
    }

#if LOUPPE_TEST_SEAMS
    var qualityCueCoverageCountsForTesting: (measured: Int, total: Int) {
        (qualityCueMeasuredCount, qualityCuePhotoCount)
    }

    var qualityCueEvidenceCacheForTesting: QualityCueEvidenceCache? { qualityCueEvidenceCache }
    var isQualityCueWalkIdleForTesting: Bool { qualityCueTask == nil }

    /// Writes pending evidence now and waits for the snapshot.
    func flushQualityCueEvidenceForTesting() async {
        flushQualityCueEvidence(immediately: true)
        while let task = qualityCueEvidenceFlushTask {
            await task.value
            if qualityCueEvidenceFlushTask == task { return }
        }
    }

    /// Gives model-focused tests the same derived-data boundary as a completed
    /// folder scan without requiring filesystem setup.
    func rebuildDerivedDataForTesting(sourceFolder: URL? = nil) {
        if let sourceFolder { self.sourceFolder = sourceFolder }
        rebuildDerivedData()
        applyFilter()
    }

    /// Keep worker-backed Store tests inside disposable Trash/journal folders.
    var makeCleanUpFileManagerForTesting: (@Sendable () -> FileManager)?
    var cleanUpJournalDirectoryForTesting: URL?

    /// Apply an already-completed disposable worker outcome without touching
    /// the user's Trash or journal during model-focused regression tests.
    func finishCleanUpForTesting(
        _ result: TrashBatchResult,
        mode: CleanUpMode,
        preparedSurvivors: [PhotoItem],
        survivorMetadataError: String? = nil
    ) {
        activeFileOperation = .cleanUp
        finishCleanUp(
            result,
            mode: mode,
            preparedSurvivors: preparedSurvivors,
            survivorMetadataError: survivorMetadataError,
            previousItemID: currentItemID,
            previousIndex: currentIndex,
            generation: cleanUpGeneration
        )
    }

    /// Deterministic recovery-state setup for command-gating tests. Production
    /// reaches the same state only through the journal worker above.
    func presentOperationRecoveryReportForTesting(
        _ report: FileOperationJournal.RecoveryReport?,
        cause: String? = nil
    ) {
        operationRecoveryReport = report
        operationRecoveryCause = cause
        recoveryNeedsAttention = report.map(Self.recoveryReportNeedsAttention)
            ?? false
    }

    /// Places a Clean Up restore below later rating steps so tests can prove
    /// an unavailable restore is retained instead of accidentally popped.
    func pushCleanUpUndoForTesting() {
        pushUndo(.cleanUp(
            [],
            previousItemID: currentItemID,
            previousIndex: currentIndex,
            pairComponents: false
        ))
    }

    /// The reference behavior for differential tests: every decision under a
    /// decision filter re-projects the whole session.
    var reprojectsEveryDecisionForTesting = false
    private(set) var keptDecisionProjectionsForTesting = 0
    /// The reference for Undo's counts: map and re-read every changed file.
    var undoRereadsDecisionsForTesting = false
    /// Decision publications that mapped and re-read their files.
    private(set) var generalDecisionPublicationsForTesting = 0
    /// Arriving cue evidence changed membership; its projection is paced.
    func markQualityCueFilterStaleForTesting() { qualityCueFilterNeedsRefresh = true }
    /// Saved decision history, indexed as an opening indexes it.
    func replaceSessionRecoveryEntriesForTesting(_ entries: [SessionRecoveryEntry]) {
        sessionRecoveryEntryStorage = entries
        rebuildSessionRecoveryIndex()
    }

    /// Every incrementally maintained decision counter that differs from a
    /// full recount of the current items, by name. Empty means consistent.
    var decisionCounterMismatchesForTesting: [String] {
        var mismatches: [String] = []
        let facets = SessionOpeningFacets(items: items)
        if facets.ratingTally != ratingTally || facets.mixedRatingCount != mixedRatingCount {
            mismatches.append("rating tally")
        }
        if cleanUpFacts.count == items.count {
            var facts = items.map { CleanUpFact.decision($0.ratingState) }
            for pair in pairMemberCleanUpPairs {
                if let index = itemIndexByFileID[pair.jpeg.id] { facts[index] |= CleanUpFact.jpeg }
                if let index = itemIndexByFileID[pair.raw.id] { facts[index] |= CleanUpFact.raw }
            }
            if facts != cleanUpFacts { mismatches.append("Clean Up facts") }
            func availability(_ indices: some Sequence<Int>) -> CleanUpAvailability {
                var result = CleanUpAvailability()
                for index in indices where facts.indices.contains(index) { result.add(facts[index]) }
                return result
            }
            if availability(archiveScopeIndices ?? Array(items.indices)) != archiveCleanUpAvailability {
                mismatches.append("Clean Up All")
            }
            if availability(visibleIndices) != filteredCleanUpAvailability { mismatches.append("Clean Up Filtered") }
            if availability(effectiveSelection) != selectedCleanUpAvailability { mismatches.append("Clean Up Selected") }
        } else if !cleanUpFacts.isEmpty {
            mismatches.append("Clean Up facts size")
        }
        if let scope = archiveScopeIndices {
            var states = [PhotoItemRatingState?](repeating: nil, count: items.count)
            var counts = (yes: 0, no: 0, mixed: 0)
            for index in scope where items.indices.contains(index) {
                let state = items[index].ratingState
                states[index] = state
                if state == .yes { counts.yes += 1 }
                if state == .no { counts.no += 1 }
                if state == .mixed { counts.mixed += 1 }
            }
            if states != archiveScopeReviewStates || counts != archiveScopeReviewCounts {
                mismatches.append("archive review counts")
            }
        }
        if let progress = archiveFolderProgressStorage, let index = archiveFolderIndex,
           progress.generation == index.generation, progress.itemCount == items.count {
            let fresh = ArchiveFolderProgress(index: index) { Self.isReviewed(self.items[$0]) }
            if index.orderedFolderIDs.contains(where: {
                fresh.directReviewedCount(for: $0, index: index) != progress.directReviewedCount(for: $0, index: index)
            }) {
                mismatches.append("archive folder progress")
            }
        }
        return mismatches
    }

    /// Retained Undo history for memory measurements and eviction tests.
    var undoStepCountForTesting: Int { undoStack.count }
    var undoRetainedMetadataChangesForTesting: Int {
        undoStack.reduce(0) { total, step in
            guard case .metadata(_, let changes, _) = step else { return total }
            return total + changes.count
        }
    }
    static var undoMetadataChangeStrideForTesting: Int {
        MemoryLayout<MetadataChange>.stride
    }
    /// Bytes charged against the budget: reserved capacity, not element count.
    var undoRetainedMetadataBytesForTesting: Int {
        undoStack.reduce(0) { $0 + Self.retainedUndoBytes($1) }
    }
#endif

    // MARK: - Counts

    private var followedTally: (yes: Int, no: Int, undecided: Int) { _ = reviewStateRevision; return ratingTally }
    var yesCount: Int { followedTally.yes }
    var noCount: Int { followedTally.no }
    var undecidedCount: Int { followedTally.undecided }
    /// Mixed decisions remain part of the legacy/export Undecided total, but
    /// the normal Filter exposes both buckets independently.
    var plainUndecidedCount: Int { max(0, followedTally.undecided - mixedRatingCount) }
    var mixedCount: Int { _ = reviewStateRevision; return mixedRatingCount }
    var ratedCount: Int { followedTally.yes + ratingTally.no + mixedRatingCount }
    func starCount(_ rating: StarRating) -> Int { _ = reviewStateRevision; return starTally[rating, default: 0] }
    var unratedStarCount: Int { _ = reviewStateRevision; return unratedStarCountStorage }
    var mixedStarCount: Int { _ = reviewStateRevision; return mixedStarCountStorage }
    func colorCount(_ label: PhotoColorLabel) -> Int { _ = reviewStateRevision; return colorTally[label, default: 0] }
    var noColorCount: Int { _ = reviewStateRevision; return noColorCountStorage }
    var mixedColorCount: Int { _ = reviewStateRevision; return mixedColorCountStorage }

    /// Reset remains available when the date UI is in its non-default mode or
    /// retains hidden day/year exclusions, even if those choices currently show
    /// all photos and therefore do not light the toolbar's active-filter glyph.
    var filterCanReset: Bool {
        filter.isActive
            || filter.dateMode != .range
            || !filter.excludedDates.isEmpty
            || filter.excludesUnknownDate
            || !filter.excludedYears.isEmpty
            || filter.excludesUnknownYear
    }

    var currentItem: PhotoItem? {
        // When a filter matches nothing there is deliberately no current
        // photo; returning the previously current hidden item would expose it
        // in the Info panel and make keyboard actions target it invisibly.
        _ = visibleIndices
        return visibleItem(at: currentIndex)
    }

    private func visibleItem(at index: Int) -> PhotoItem? {
        guard !followed.hidesEveryItem, items.indices.contains(index),
              preparedIndex.location(forItemIndex: index) != nil else { return nil }
        return items[index]
    }

    var canToggleClippingWarnings: Bool {
        guard viewMode == .gallery,
              selectedIndices.count <= 1,
              let currentItem
        else { return false }
        return currentItem.supportsPhotoInspection
    }

    private var currentItemID: String? {
        items.indices.contains(currentIndex) ? items[currentIndex].id : nil
    }

    var currentVisiblePosition: Int? {
        _ = visibleIndices
        return preparedIndex.location(forItemIndex: currentIndex)?.position
    }

    var isFilterActive: Bool {
        filter.isActive || groupedReviewMode == .captureBursts
    }

    var isGroupedReviewActive: Bool {
        groupedReviewMode != .off
    }

    /// True when the order differs from the Settings default, or a Sort-panel
    /// review group (duplicates, similar photos) is on. Bursts count as a filter.
    var isSortActive: Bool {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        return sort != preferences.defaultSort
            || isGroupingEnabled != preferences.isGroupingEnabled
            || (isGroupedReviewActive && groupedReviewMode != .captureBursts)
    }

    /// Sort's Reset: the Settings order and grouping, and normal review again.
    /// A burst review stays; it belongs to Filter.
    func resetSort() {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        if isGroupedReviewActive && groupedReviewMode != .captureBursts { exitGroupedReview() }
        sort = preferences.defaultSort
        isGroupingEnabled = preferences.isGroupingEnabled
    }

    var isDuplicateBurstAnalysisRunning: Bool {
        duplicateBurstAnalysisState == .analyzing
    }

    var groupedReviewExplanation: String {
        groupedReviewMode.shortDescription
    }

    var groupedReviewGroupCount: Int {
        visibleGroups.count
    }

    var groupedReviewEmptyTitle: String {
        switch groupedReviewMode {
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

    var groupedReviewEmptyDescription: String {
        let filterNote = filter.isActive
            ? L10n.text(" Try adjusting the normal filter to include more media.")
            : ""
        switch groupedReviewMode {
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

    var captureBurstCoverageSummary: String {
        // Filter reads this on every keystroke, so one pass that copies no item.
        let items = self.items
        var photos = 0, dated = 0, inferred = 0
        for index in items.indices where items[index].mediaKind == .photo {
            photos += 1
            guard items[index].captureDate != nil else { continue }
            dated += 1
            if items[index].captureDateEvidence?.isInferred ?? true { inferred += 1 }
        }
        return L10n.text("Photo dates: \(L10n.number(dated)) of \(L10n.number(photos)); \(L10n.number(inferred)) inferred. Missing dates are excluded.")
    }

    var duplicateBurstAnalysisSummary: String {
        if photosBatch?.mediaSession != nil {
            return L10n.text("Capture grouping uses Photos dates. Exact and similar-file analysis require local originals.")
        }
        guard let result = duplicateBurstAnalysisResult else {
            return L10n.text("Analyze this folder locally to find exact duplicates, likely similar photos, and capture bursts.")
        }
        if result.analysisMode == .captureBursts { return captureBurstCoverageSummary }
        return L10n.plural(
            "Local analysis complete: %lld possible duplicate files checked; %lld photo previews compared.",
            counts: [result.analyzedExactFileCount, result.analyzedVisualPhotoCount]
        )
    }

    /// Stable Browser row identities are rebuilt with the prepared visibility
    /// generation, not on every unrelated `SessionStore` publication.
    var browserEntries: [PreparedSessionIndex.VisibleEntry] {
        _ = visibleIndices
        return preparedIndex.visibleEntries
    }

    private func setSelectionIndices(_ indices: Set<Int>) {
        let changed = selectionState.replace(with: indices, items: items)
        if changed {
            selectedIndices = selectionState.indices
        }
    }

    private func restoreSelection(
        itemIDs: Set<String>
    ) {
        let previousIndices = selectionState.indices
        let replacementCurrent = selectionState.restore(
            itemIDs: itemIDs,
            items: items,
            preparedIndex: preparedIndex,
            currentIndex: currentIndex
        )
        if selectionState.indices != previousIndices {
            selectedIndices = selectionState.indices
        }
        if let replacementCurrent {
            currentIndex = replacementCurrent
        }
    }

    private func restoreCurrentItem(
        itemID: String?,
        fallbackIndex: Int
    ) {
        guard !items.isEmpty else {
            currentIndex = 0
            return
        }
        if let itemID, let index = preparedIndex.itemIndex(forID: itemID) {
            currentIndex = index
        } else {
            currentIndex = min(max(fallbackIndex, 0), items.count - 1)
        }
    }

    private func restoreCurrentFile(
        fileID: String?,
        fallbackIndex: Int
    ) {
        guard !items.isEmpty else {
            currentIndex = 0
            return
        }
        if let fileID, let index = itemIndexByFileID[fileID] {
            currentIndex = index
        } else {
            currentIndex = min(max(fallbackIndex, 0), items.count - 1)
        }
    }

    // MARK: - Quality cues

    func qualityEvidence(for item: PhotoItem) -> QualityCueEvidence? {
        guard let evidence = qualityCueEvidence[item.id],
              evidence.revision == item.contentRevision else { return nil }
        return evidence
    }

    func qualityCues(for item: PhotoItem) -> [CameraQualityWarning] {
        CameraQualityWarning.warnings(
            for: item, analysis: qualityEvidence(for: item)?.analysis,
            preferences: qualityCuePreferences
        )
    }

    private func qualityCueMatch(
        for item: PhotoItem,
        preferences: CameraQualityWarningPreferences
    ) -> QualityCueMatch {
        guard preferences.hasEnabledRules, item.mediaKind == .photo else { return [] }
        // This private index contains only revision-accepted evidence. Item
        // replacement and source-identity changes invalidate it and the masks
        // together; do not reconstruct every file revision on each rebuild.
        return CameraQualityWarning.matchingKinds(
            for: item, analysis: preferences.needsHistogram ? qualityCueEvidence[item.id]?.analysis : nil,
            preferences: preferences
        )
    }

    private func preparedQualityCueMatches() -> [QualityCueMatch] {
        if let qualityCueMatchCache { return qualityCueMatchCache }
        // Read observable preferences once, outside the per-photo loop.
        let preferences = qualityCuePreferences
        let matches = items.map { qualityCueMatch(for: $0, preferences: preferences) }
        qualityCueMatchCache = matches
        #if LOUPPE_TEST_SEAMS
        qualityCueMatchBuildsForTesting += 1
        #endif
        return matches
    }

    var qualityCueCoverageSummary: String {
        if photosBatch?.mediaSession != nil {
            return L10n.text("Original quality checks are unavailable during Photos preview review.")
        }
        return L10n.plural("Image checks: %@ of %lld photos. Some cues may be unavailable.", qualityCuePhotoCount, arguments: [L10n.number(qualityCueMeasuredCount)])
    }

    func updateQualityCuePreferences(_ value: CameraQualityWarningPreferences) {
        guard value != qualityCuePreferences else { return }
        qualityCueMatchCache = nil
        qualityCuePreferences = value
        value.save(to: reviewDefaults)
        if !filter.selectedQualityCues.isEmpty { applyFilter() }
        qualityCueAvailabilityDidChange()
    }

    private func reloadQualityCuePreferences() {
        let value = CameraQualityWarningPreferences.load(from: reviewDefaults)
        guard value != qualityCuePreferences else { return }
        qualityCueMatchCache = nil
        qualityCuePreferences = value
        if !filter.selectedQualityCues.isEmpty { applyFilter() }
        qualityCueAvailabilityDidChange()
    }

    /// Cues off stop the walk and retire pending snapshot writes; cues on
    /// write the evidence kept in memory meanwhile.
    private func qualityCueAvailabilityDidChange() {
        if qualityCuePreferences.needsHistogram {
            startQualityCueAnalysis()
            flushQualityCueEvidence(immediately: false)
        } else {
            pauseQualityCueAnalysis()
        }
    }

    /// Tile appearance changes priority without creating a task per tile.
    func prioritizeQualityCues(for item: PhotoItem) {
        qualityCueInterestIDs.removeAll { $0 == item.id }
        qualityCueInterestIDs.insert(item.id, at: 0)
        if qualityCueInterestIDs.count > 64 { qualityCueInterestIDs.removeLast() }
        // The tile's thumbnail may have arrived since the walk passed it.
        qualityCueDeferredIDs.remove(item.id)
        if qualityEvidence(for: item) == nil { wakeQualityCueRest() }
    }

    /// The walk estimates from thumbnails unless a test injected only an
    /// exact measurement.
    private var qualityCueWalkIsApproximate: Bool {
        usesDefaultQualityCueMeasurement || qualityCueApproximateMeasurement != nil
    }

    /// Gallery shows the current photo; in Grid, Info draws a histogram for
    /// one inspected photo only (`MetadataPanel.showsHistogram`).
    private var showsExactQualityCue: Bool {
        viewMode == .gallery || (showMetadataPanel && selectedIndices.count <= 1)
    }

    /// The full image is measured once for the photo being shown: in Gallery,
    /// or beside Info, whose histogram requests the same result.
    private func wantsExactQualityCue(at index: Int, evidence: QualityCueEvidence?) -> Bool {
        guard index == currentIndex, showsExactQualityCue, evidence?.isApproximate != false else { return false }
        let id = items[index].id
        if let wait = qualityCueFitWait, wait.id == id, wait.signal == qualityCueFitSignal { return false }
        return !qualityCueExactAttemptIDs.contains(id)
    }

    /// Navigation, the view mode, Info or the selection changed what is
    /// shown: an exact request for a photo no longer shown is retired, and
    /// the walk looks at the one shown now.
    private func qualityCueShownPhotoDidChange() {
        if let shown = qualityCueShownRequest,
           !(showsExactQualityCue && items.indices.contains(currentIndex) && items[currentIndex].id == shown.id) {
            shown.task.cancel()
            qualityCueShownRequest = nil
        }
        qualityCueFitWait = nil
        if needsQualityCueMeasurement(at: currentIndex) { wakeQualityCueRest() }
    }

    private func needsQualityCueMeasurement(at index: Int) -> Bool {
        guard items.indices.contains(index) else { return false }
        let item = items[index]
        guard item.mediaKind == .photo, item.isSupported, !qualityCueCheckingIDs.contains(item.id) else { return false }
        let evidence = qualityEvidence(for: item)
        guard qualityCueWalkIsApproximate else { return evidence == nil }
        return wantsExactQualityCue(at: index, evidence: evidence)
            || (evidence == nil && !qualityCueDeferredIDs.contains(item.id))
    }

    /// Interest after the walk has finished starts it again: a shown photo
    /// still needs its exact measurement.
    private func wakeQualityCueRest() {
        qualityCueInterestGeneration &+= 1
        qualityCueRestTask?.cancel()
        if qualityCueTask == nil, sourceFolder != nil { startQualityCueAnalysis() }
    }

    /// Automatic suspension preserves the user's separate Pause choice.
    func pauseQualityCueAnalysis(userInitiated: Bool = false) {
        if userInitiated { qualityCueUserPaused = true }
        qualityCueGeneration &+= 1
        qualityCueRestartRequested = false
        qualityCueTask?.cancel()
        qualityCueRestTask?.cancel()
        // Keep the task/lease until its group exits: immediate Resume cannot
        // admit another pair while cancelled measurements are still retiring.
        // No view shows the checking state, so clearing it publishes nothing.
        qualityCueCheckingIDs.removeAll(keepingCapacity: true)
        qualityCueCursor = 0
        qualityCueSelectionOrder = nil
        qualityCueSelectionCursor = 0
        if qualityCueFilterNeedsRefresh, case .ready = phase, !itemStructureNeedsRebuild {
            applyFilter(preservingCurrent: true)
        }
        if !isQualityCueAnalysisPaused { isQualityCueAnalysisPaused = true }
        // Pause, file work, Close and Quit keep what was measured so far.
        flushQualityCueEvidence(immediately: true)
    }

    func resumeQualityCueAnalysis() {
        qualityCueUserPaused = false
        startQualityCueAnalysis()
    }

    private func invalidateQualityCueAnalysis(keepingPaused: Bool = false) {
        qualityCueFilterNeedsRefresh = false
        pauseQualityCueAnalysis()
        qualityCuePublication.objectWillChange.send()
        qualityCueEvidence.removeAll()
        qualityCueEvidenceRestored = false
        qualityCueDeferredIDs.removeAll()
        qualityCueExactAttemptIDs.removeAll()
        qualityCueFitWait = nil
        qualityCueMatchCache = nil
        qualityCueMeasuredCount = 0
        qualityCuePhotoCount = items.reduce(0) { $0 + ($1.mediaKind == .photo ? 1 : 0) }
        qualityCueInterestIDs = []
        isQualityCueAnalysisPaused = keepingPaused || qualityCueUserPaused
    }

    /// Evidence persisted for this folder first, then the walk: thumbnail
    /// estimates in batches, the shown photo measured exactly, each batch
    /// followed by adaptive rest. Selection priority has a retained frontier;
    /// Select All never restarts an O(N) walk for each batch. New
    /// current/tile/selection interest can interrupt rest.
    func startQualityCueAnalysis() {
        guard photosBatch?.mediaSession == nil, case .ready = phase, !isFileOperationRunning,
              qualityCuePreferences.needsHistogram, !qualityCueUserPaused else { return }
        if let task = qualityCueTask {
            if task.isCancelled { qualityCueRestartRequested = true }
            return
        }
        if isQualityCueAnalysisPaused { isQualityCueAnalysisPaused = false }
        let generation = qualityCueGeneration
        let taskID = UUID()
        qualityCueTaskID = taskID
        let authority = mediaReadAccess
        // Nil: a JPEG XL photo in Gallery whose Fit preview is not there yet.
        let measure: @Sendable (PhotoItem, _ sharesGalleryFit: Bool) async -> QualityCueEvidence?
        if usesDefaultQualityCueMeasurement {
            measure = { item, sharesGalleryFit in
                sharesGalleryFit ? await QualityCueEvidence.measureSharedFit(item, sourceAccess: authority)
                    : await QualityCueEvidence.measure(item, sourceAccess: authority)
            }
        } else {
            let injected = qualityCueMeasurement
            measure = { item, _ in await injected(item) }
        }
        let approximate: @Sendable (PhotoItem, _ buildsThumbnail: Bool) async -> QualityCueEvidence?
        if let injected = qualityCueApproximateMeasurement {
            approximate = { item, _ in await injected(item) }
        } else {
            approximate = { await QualityCueEvidence.approximate($0, sourceAccess: authority, buildsThumbnail: $1) }
        }
        let rest = qualityCueRest
        let lease = sourceFolderAccess?.makeIndependentAccess()
        qualityCueTask = Task { @MainActor [weak self] in
            defer {
                lease?.stop()
                self?.finishQualityCueTask(taskID)
            }
            guard await self?.restoreQualityCueEvidence(generation: generation) == true else { return }
            var lastFilterRefresh = ContinuousClock.now
            while !Task.isCancelled {
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                      !Task.isCancelled else { return }
                guard let self else { break }
                let cursors = (self.qualityCueCursor, self.qualityCueSelectionCursor)
                guard let batch = self.nextQualityCueBatch(generation: generation) else { break }
                if batch.isEmpty {
                    // The bounded sweep passed only measured photos so far.
                    guard self.qualityCueCursor < self.items.count else { break }
                    await Task.yield()
                    continue
                }
                let interestGeneration = self.qualityCueInterestGeneration
                let workStart = ContinuousClock.now
                // The shown photo's exact request has its own handle, so
                // showing another photo can retire it.
                let shown = self.qualityCueWalkIsApproximate ? batch.first(where: \.exact) : nil
                let shownTask = shown.map { request in
                    Task.detached(priority: .utility) { await measure(request.item, request.sharesGalleryFit) }
                }
                if let shown, let shownTask { self.qualityCueShownRequest = (shown.item.id, shownTask) }
                let fitSignal = self.qualityCueFitSignal
                // Two at a time, so the walk gives way after any photo. Estimates
                // wait for the hand to rest, at most five seconds, so endless input
                // still lets two photos through each time. The shown photo's batch
                // has nothing to wait for.
                var waited = Duration.zero
                let results = await withTaskGroup(of: (QualityCueRequest, QualityCueEvidence?).self) { group in
                    var results: [(QualityCueRequest, QualityCueEvidence?)] = []
                    var next = 0
                    repeat {
                        while next < batch.count, next - results.count < 2 {
                            if shown == nil, next != 1 {
                                let waitStart = ContinuousClock.now
                                _ = await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(atMost: .seconds(5))
                                waited += waitStart.duration(to: .now)
                            }
                            // A photo that just came into view goes before the rest.
                            guard !Task.isCancelled, next < 2 || self.qualityCueInterestGeneration == interestGeneration else { break }
                            let request = batch[next]
                            next += 1
                            group.addTask(priority: .utility) {
                                guard request.exact else {
                                    return (request, await approximate(request.item, request.buildsThumbnail))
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
                if results.count < batch.count, self.qualityCueGeneration == generation {
                    // The next batch passes the measured ones again and finds the others.
                    for request in batch { self.qualityCueCheckingIDs.remove(request.item.id) }
                    (self.qualityCueCursor, self.qualityCueSelectionCursor) = cursors
                }
                let retired = shownTask?.isCancelled == true
                if let shownTask, self.qualityCueShownRequest?.task == shownTask { self.qualityCueShownRequest = nil }
                guard !Task.isCancelled, self.qualityCueGeneration == generation else { return }
                var measured: [(String, QualityCueEvidence)] = []
                for (request, evidence) in results {
                    self.qualityCueCheckingIDs.remove(request.item.id)
                    if request.exact, shownTask != nil, evidence == nil || (retired && evidence?.sampleCount == 0) {
                        // Retired, or no Fit preview to share yet: not an
                        // attempt. Gallery's next preview asks again; outside
                        // Gallery the next batch measures without it.
                        if !retired, self.viewMode == .gallery {
                            self.qualityCueFitWait = (request.item.id, fitSignal)
                        }
                        continue
                    }
                    if request.exact, self.qualityCueWalkIsApproximate {
                        self.qualityCueExactAttemptIDs.insert(request.item.id)
                    }
                    if let evidence {
                        measured.append((request.item.id, evidence))
                    } else {
                        self.qualityCueDeferredIDs.insert(request.item.id)
                    }
                }
                if !measured.isEmpty {
                    // Cue readers only; a changed cue filter publishes through applyFilter.
                    self.qualityCuePublication.objectWillChange.send()
                    self.applyQualityCueResults(measured, persisting: true)
                    self.flushQualityCueEvidence(immediately: false)
                }
                // Visibility uses any selected cue. Another cue on an already
                // matching item cannot require a complete filter projection.
                if self.qualityCueFilterNeedsRefresh, lastFilterRefresh.duration(to: .now) >= .milliseconds(100) {
                    self.applyFilter(preservingCurrent: true)
                    lastFilterRefresh = .now
                }
                if self.qualityCueInterestGeneration == interestGeneration {
                    // Publish accepted visibility before a potentially long rest
                    // or next RAW batch; pacing must not delay known matches.
                    if self.qualityCueFilterNeedsRefresh {
                        self.applyFilter(preservingCurrent: true)
                        lastFilterRefresh = .now
                    }
                    let duration = QualityCueWorkPolicy.rest(
                        after: workStart.duration(to: .now) - waited, resources: self.qualityCueResources())
                    let sleeper = Task { await rest(duration) }
                    self.qualityCueRestTask = sleeper
                    await withTaskCancellationHandler {
                        await sleeper.value
                    } onCancel: {
                        sleeper.cancel()
                    }
                    self.qualityCueRestTask = nil
                }
            }
            guard let self, !Task.isCancelled, self.qualityCueGeneration == generation else { return }
            if self.qualityCueFilterNeedsRefresh { self.applyFilter(preservingCurrent: true) }
        }
    }

    private func finishQualityCueTask(_ taskID: UUID) {
        guard qualityCueTaskID == taskID else { return }
        qualityCueTask = nil
        qualityCueTaskID = nil
        qualityCueRestTask = nil
        let restart = qualityCueRestartRequested
        qualityCueRestartRequested = false
        if restart { startQualityCueAnalysis() }
    }

    /// Accepts measured or restored evidence for the current revisions. Exact
    /// evidence always wins: an estimate, or a failed measurement, never
    /// replaces evidence that has samples. The caller publishes.
    private func applyQualityCueResults(_ results: some Sequence<(String, QualityCueEvidence)>, persisting: Bool) {
        // One borrowed value avoids a `@Published` read per result.
        let items = self.items
        let preferences = qualityCuePreferences
        let selectedCues = QualityCueMatch(filter.selectedQualityCues)
        for (id, evidence) in results {
            guard let index = preparedIndex.itemIndex(forID: id),
                  items[index].contentRevision == evidence.revision else { continue }
            let existing = qualityCueEvidence[id]
            if let existing, existing.sampleCount > 0,
               evidence.sampleCount == 0 || (evidence.isApproximate && !existing.isApproximate) { continue }
            let previouslyMatched = !selectedCues.isEmpty
                && !(qualityCueMatchCache?[index] ?? qualityCueMatch(for: items[index], preferences: preferences))
                    .intersection(selectedCues).isEmpty
            let wasMeasured = (existing?.sampleCount ?? 0) > 0
            let isMeasured = evidence.sampleCount > 0
            if items[index].mediaKind == .photo, wasMeasured != isMeasured {
                qualityCueMeasuredCount += isMeasured ? 1 : -1
            }
            qualityCueEvidence[id] = evidence
            if persisting { qualityCueEvidenceCache?.record(evidence, for: items[index]) }
            if qualityCueMatchCache != nil || !selectedCues.isEmpty {
                let matches = qualityCueMatch(for: items[index], preferences: preferences)
                if qualityCueMatchCache != nil {
                    qualityCueMatchCache?[index] = matches
                    #if LOUPPE_TEST_SEAMS
                    qualityCueMatchUpdatesForTesting += 1
                    #endif
                }
                let currentlyMatches = !matches.intersection(selectedCues).isEmpty
                if !selectedCues.isEmpty, previouslyMatched != currentlyMatches {
                    qualityCueFilterNeedsRefresh = true
                }
            }
        }
    }

    /// Applies this folder's persisted evidence before anything is measured,
    /// in a few large publications. The snapshot is read and matched off the
    /// main actor. False: the walk was paused or superseded meanwhile.
    private func restoreQualityCueEvidence(generation: UInt64) async -> Bool {
        guard !qualityCueEvidenceRestored else { return true }
        // A walk paused before it ran reads no snapshot.
        guard !Task.isCancelled, qualityCueGeneration == generation, qualityCuePreferences.needsHistogram
        else { return false }
        guard let folder = sourceFolder else {
            qualityCueEvidenceCache = nil
            qualityCueEvidenceRestored = true
            return true
        }
        let identity = persistenceAccess?.folderIdentity
        let directory = qualityCueEvidenceCacheDirectory
        let existing = qualityCueEvidenceCache
        let items = self.items
        let known = qualityCueEvidence
        let isPartOfFolder = fileSelection != nil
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
        if sourceFolder == folder {
            // Evidence kept in memory while cues were off is written, not dropped.
            if qualityCueEvidenceCache !== cache { flushQualityCueEvidence(immediately: true) }
            qualityCueEvidenceCache = cache
        }
        guard !Task.isCancelled, qualityCueGeneration == generation else { return false }
        var start = 0
        while start < hits.count {
            let end = min(start + Self.qualityCueRestoreBatchSize, hits.count)
            qualityCuePublication.objectWillChange.send()
            applyQualityCueResults(hits[start..<end], persisting: false)
            start = end
            if start < hits.count {
                await Task.yield()
                guard !Task.isCancelled, qualityCueGeneration == generation else { return false }
            }
        }
        qualityCueEvidenceRestored = true
        // A selected cue filter shows restored matches before any measuring.
        if qualityCueFilterNeedsRefresh { applyFilter(preservingCurrent: true) }
        return true
    }

    /// Coalesces snapshot writes; `immediately` also ends a pending delay.
    /// The write itself runs off the main actor at utility priority. With
    /// clipping cues off nothing is written: pending writes are retired and
    /// unsaved evidence stays in memory until cues are on again.
    private func flushQualityCueEvidence(immediately: Bool) {
        guard qualityCuePreferences.needsHistogram else {
            qualityCueEvidenceFlushTask?.cancel()
            qualityCueEvidenceFlushDelayTask?.cancel()
            qualityCueEvidenceFlushTask = nil
            qualityCueEvidenceFlushDelayTask = nil
            qualityCueEvidenceFlushID = nil
            return
        }
        guard let cache = qualityCueEvidenceCache, cache.hasUnsavedChanges else { return }
        let previous = qualityCueEvidenceFlushTask
        if immediately { qualityCueEvidenceFlushDelayTask?.cancel() } else if previous != nil { return }
        let id = UUID()
        qualityCueEvidenceFlushID = id
        let delay = immediately ? nil : Task { [delay = qualityCueEvidenceFlushDelay] in
            _ = try? await Task.sleep(for: delay)
        }
        qualityCueEvidenceFlushDelayTask = delay
        qualityCueEvidenceFlushTask = Task { @MainActor [weak self] in
            // Cancellation retires this write and the ones it waits for.
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            await delay?.value
            // Decided here, right before the write: cues may be off by now.
            if !Task.isCancelled, self?.qualityCuePreferences.needsHistogram != false {
                let write = Task.detached(priority: .utility) {
                    if !Task.isCancelled { _ = cache.flush() }
                }
                await withTaskCancellationHandler { await write.value } onCancel: { write.cancel() }
            }
            guard let self, self.qualityCueEvidenceFlushID == id else { return }
            self.qualityCueEvidenceFlushTask = nil
            self.qualityCueEvidenceFlushDelayTask = nil
            // Evidence recorded while the snapshot was being written.
            self.flushQualityCueEvidence(immediately: false)
        }
    }

    private struct QualityCueRequest: Sendable {
        let item: PhotoItem
        /// The full measurement for the shown photo; otherwise the estimate.
        let exact: Bool
        /// A JPEG XL photo shown in Gallery: measured from Gallery's Fit
        /// preview only, so the photo is not decoded a second time.
        let sharesGalleryFit: Bool
        /// Missing whole-image thumbnails are built once through the tile pipeline.
        let buildsThumbnail: Bool
    }

    /// The shown photo's exact measurement with at most one other photo (a
    /// whole-image photo alone: its source decode shares the full-decode
    /// lanes with Gallery's Fit), else a batch of thumbnail estimates. A
    /// JPEG XL estimate also runs alone: its missing thumbnail decodes whole.
    private func nextQualityCueBatch(generation: UInt64) -> [QualityCueRequest]? {
        guard qualityCueGeneration == generation else { return nil }
        let approximates = qualityCueWalkIsApproximate
        var batch: [QualityCueRequest] = []
        var capacity = 2
        /// False only when a whole-image photo must wait for the next batch,
        /// so a cursor does not step past it.
        @discardableResult func append(_ index: Int) -> Bool {
            guard batch.count < capacity, items.indices.contains(index) else { return true }
            let item = items[index]
            guard item.mediaKind == .photo, item.isSupported,
                  !qualityCueCheckingIDs.contains(item.id),
                  !batch.contains(where: { $0.item.id == item.id }) else { return true }
            let evidence = qualityEvidence(for: item)
            let exact: Bool
            if !approximates {
                guard evidence == nil else { return true }
                exact = true
            } else if wantsExactQualityCue(at: index, evidence: evidence) {
                exact = true
            } else {
                guard evidence == nil, !qualityCueDeferredIDs.contains(item.id) else { return true }
                exact = false
            }
            let wholeImage = ImagePipeline.decodesWholeImage(item)
            if wholeImage {
                guard batch.isEmpty else { return false }
                capacity = 1
            } else if !exact, batch.isEmpty {
                capacity = Self.qualityCueApproximateBatchSize
            }
            batch.append(QualityCueRequest(item: item, exact: exact, sharesGalleryFit:
                exact && viewMode == .gallery && wholeImage,
                buildsThumbnail: approximates && !exact && wholeImage))
            return true
        }
        append(currentIndex)
        if qualityCueSelectionOrder == nil {
            qualityCueSelectionOrder = Array(selectedIndices)
            qualityCueSelectionCursor = 0
        }
        while batch.count < capacity, let order = qualityCueSelectionOrder,
              qualityCueSelectionCursor < order.count {
            let index = order[qualityCueSelectionCursor]
            #if LOUPPE_TEST_SEAMS
            qualityCueSelectionProbesForTesting += 1
            #endif
            guard append(index) else { break }
            qualityCueSelectionCursor += 1
        }
        for id in qualityCueInterestIDs {
            if let index = preparedIndex.itemIndex(forID: id) { append(index) }
            if batch.count == capacity { break }
        }
        for offset in [1, -1, 2, -2, 3] { append(currentIndex + offset) }
        // Bounded per turn: a restored folder has thousands of measured
        // photos to pass, and each probe compares a content revision.
        var probes = 0
        while batch.count < capacity, qualityCueCursor < items.count,
              probes < Self.qualityCueSweepLimit, append(qualityCueCursor) {
            qualityCueCursor += 1
            probes += 1
        }
        // Checking state has no UI reader; the results publish once.
        for request in batch { qualityCueCheckingIDs.insert(request.item.id) }
        return batch
    }

    // MARK: - Filtering

    func applyFilter(preservingCurrent: Bool = false) {
        qualityCueFilterNeedsRefresh = false
        // Date ranges resolve whole days in this calendar (`PreparedPhotoFilter`).
        projectedCalendar = Calendar.current
        let cueMatches = filter.selectedQualityCues.isEmpty ? nil : preparedQualityCueMatches()
        preparedIndex.applyFilter(
            filter,
            to: items,
            sort: sort,
            isGroupingEnabled: isGroupingEnabled,
            qualityCueMatches: cueMatches,
            candidateIndices: archiveScopeIndices
        )
        applyGroupedReviewLayoutIfNeeded()
        publishPreparedVisibility()
        applySelectionAndCurrentRules(preservingCurrent: preservingCurrent)
    }

    /// Selection and current-item rules after the projection is published.
    private func applySelectionAndCurrentRules(preservingCurrent: Bool) {
        // Photos that just got filtered out must leave the selection too —
        // an invisible photo shouldn't silently receive a rating.
        if !selectedIndices.isEmpty {
            let changed = selectionState.retainVisible(
                items: items,
                preparedIndex: preparedIndex
            )
            if changed {
                selectedIndices = selectionState.indices
            }
        }
        if !preservingCurrent, let replacementCurrent = selectionState.replacementCurrentIndex(
            currentIndex: currentIndex,
            preparedIndex: preparedIndex
        ) {
            currentIndex = replacementCurrent
        }
        // Keep the current photo visible: snap to the nearest photo that
        // passes the filter (forward first, else the last visible one).
        if !preservingCurrent, !visibleIndices.isEmpty,
           preparedIndex.location(forItemIndex: currentIndex) == nil {
            // One read: each `@Published` access costs far more than the comparison.
            let current = currentIndex
            currentIndex = visibleIndices.first(where: { $0 >= current }) ?? visibleIndices.last!
        }
        // A mark that hides its photo advances onto a neighbour whose decode
        // may be running with the old window as its only waiter.
        prefetchAroundCurrent(handingOver: true)
    }

    private func scheduleSearchFilter() {
        filterDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.filterDebounce = nil
            self.applyFilter()
        }
        filterDebounce = work
        // The list change must end before the next letter of fast typing. Past
        // this size it can't, so it waits for a pause instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + (items.count > 20_000 ? 0.15 : 0.05), execute: work)
    }

    /// Destructive actions must use the filter text currently on screen, not
    /// the results from before the last letter while search typing is debounced.
    func flushPendingFilter() {
        guard filterDebounce != nil else { return }
        filterDebounce?.cancel()
        filterDebounce = nil
        applyFilter()
    }

    /// Recovery verifies one file per worker result. Applying and projecting
    /// each one rebuilt the whole session under a metadata sort or filter
    /// (quadratic: 5,000 files took 28 s on the main actor). Results instead
    /// apply in batches: at most one per interval (at least 100 ms and four
    /// times the last batch's cost, the latter capped at 1 s), immediately for
    /// an explicitly confirmed restoration, and at completion. Each batch
    /// changes metadata, counts and the projection in one main-actor turn.
    private func enqueueVerifiedContentResult(
        _ result: VerifiedContentResult, scan: UInt64, generation: UInt64, immediately: Bool
    ) {
        if let owner = pendingContentResultsOwner, owner != (scan, generation) {
            discardPendingContentResults()
        }
        pendingContentResults.append(result)
        pendingContentResultsOwner = (scan, generation)
        let now = ContinuousClock.now
        if immediately || now >= contentResultsNotBefore {
            applyVerifiedContentResults()
            return
        }
        guard pendingContentResultsWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingContentResultsWork = nil
            self.applyVerifiedContentResults()
        }
        pendingContentResultsWork = work
        let delay = now.duration(to: contentResultsNotBefore).components
        let milliseconds = Int(delay.seconds) * 1_000 + Int(delay.attoseconds / 1_000_000_000_000_000) + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: work)
    }

    /// Unapplied results stay pending file IDs, so a later check repeats them.
    private func discardPendingContentResults() {
        pendingContentResultsWork?.cancel()
        pendingContentResultsWork = nil
        pendingContentResults = []
        pendingContentResultsOwner = nil
    }

    private func applyVerifiedContentResults() {
        pendingContentResultsWork?.cancel()
        pendingContentResultsWork = nil
        let batch = pendingContentResults
        let owner = pendingContentResultsOwner
        pendingContentResults = []
        pendingContentResultsOwner = nil
        guard !batch.isEmpty, let owner,
              owner.scan == scanGeneration, owner.content == sessionContentGeneration,
              !isFileOperationRunning, !isPreparingForTermination,
              case .ready = phase else { return }
        let start = ContinuousClock.now
        isApplyingContentResults = true
        for entry in batch {
            let file = entry.file
            let recordIndices = entry.recordIndices
            switch entry.result {
            case .success(let verified):
                if let proof = verified.proof { sessionContentProofs[file.id] = proof }
                sessionRecoveryAttemptedIDs.formUnion(recordIndices.map { sessionRecoveryEntries[$0].id })
                applySessionRecovery(to: file, verified: verified, recordIndices: recordIndices)
                sessionRecoveryConfirmations.subtract(recordIndices.map { sessionRecoveryEntries[$0].id })
                if let proof = verified.proof,
                   let current = sessionFile(forID: file.id),
                   !SessionRecoveryPolicy.isUntouched(current.metadataSnapshot),
                   sessionContentCapturedProofs[file.id]?.identity != proof.identity {
                    contentResultsNeedCheckpoint = true
                }
            case .failure:
                sessionContentFailures.insert(file.id)
            }
            sessionContentPendingFileIDs.remove(file.id)
            // Identity-only restoration queues its portable proof afterward.
            if case .success(.identity) = entry.result,
               let current = sessionFile(forID: file.id),
               !SessionRecoveryPolicy.isUntouched(current.metadataSnapshot),
               sessionContentProofs[file.id]?.identity != current.scannedIdentity {
                sessionContentPendingFileIDs.insert(file.id)
            }
        }
        isApplyingContentResults = false
        if contentResultsNeedProjection {
            contentResultsNeedProjection = false
            // A pending structural rebuild re-sorts these values itself.
            if sort.key.isReviewMetadata, !itemStructureNeedsRebuild {
                preparedIndex.rebuildPreparedSort(items, sort: sort)
            }
            applyFilter(preservingCurrent: true)
        }
        // Restored decisions publish through publishMetadataMutation; proofs
        // and failures are shown only beside recovery records.
        if !sessionRecoveryEntries.isEmpty { objectWillChange.send() }
        let cost = start.duration(to: .now)
        contentResultsNotBefore = ContinuousClock.now
            + max(recoveryBatchMinimumInterval, min(.seconds(1), cost * 4))
#if LOUPPE_TEST_SEAMS
        recoveryBatchesAppliedForTesting += 1
#endif
    }

    /// Pass `subfolderGroupIDs` only from a facet pass over the current items.
    private func rebuildStructuralIndices(subfolderGroupIDs: [UInt32]? = nil) {
        preparedIndex.rebuildItems(items, sort: sort, subfolderGroupIDs: subfolderGroupIDs)
        rebuildFileItemIndex()
        itemStructureNeedsRebuild = false
#if LOUPPE_TEST_SEAMS
        structuralIndexGenerationForTesting &+= 1
#endif
    }

    /// Follows `preparedIndex`'s own rebuild: an item's ID is its primary
    /// file's, so only the hidden half of a pair is missing there.
    private func rebuildFileItemIndex() {
        var indexByFileID = preparedIndex.itemIndexByID
        let items = items
        for index in items.indices {
            if let paired = items[index].pairedFile { indexByFileID[paired.id] = index }
        }
        itemIndexByFileID = indexByFileID
        updateMissedLocations()
        rebuildSessionRecoveryIndex()
    }

    /// Resolve history once per structural generation. Prefer a unique exact
    /// physical original; content-only recovery remains at the recorded path.
    private func rebuildSessionRecoveryIndex() {
        var filesByIdentity: [SessionRatingIndex.PersistedIdentityKey: [String]] = [:]
        if !sessionRecoveryEntries.isEmpty {
            for item in items {
                for file in item.individualFiles {
                    if let identity = file.scannedIdentity {
                        filesByIdentity[.init(identity), default: []].append(file.id)
                    }
                }
            }
        }
        sessionRecoveryFileIDs = [:]
        sessionRecoveryRecordIndicesByFileID = [:]
        for (index, record) in sessionRecoveryEntries.enumerated() {
            let physicalIDs = record.entry.fileIdentity.flatMap { filesByIdentity[.init($0)] } ?? []
            // A selection can't tell whether another file now holds the original,
            // so a recorded name alone proves nothing there.
            guard physicalIDs.count == 1 || fileSelection == nil else { continue }
            let fileID = physicalIDs.count == 1 ? physicalIDs[0] : record.entry.filename
            guard itemIndexByFileID[fileID] != nil else { continue }
            sessionRecoveryFileIDs[record.id] = fileID
            sessionRecoveryRecordIndicesByFileID[fileID, default: []].append(index)
            if record.resolvedFileID == nil { sessionContentPendingFileIDs.insert(fileID) }
        }
        for item in items {
            for file in item.individualFiles where !SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
                && sessionContentProofs[file.id]?.identity != file.scannedIdentity {
                sessionContentPendingFileIDs.insert(file.id)
            }
        }
    }

    private func sessionFile(forID id: String) -> PhotoFile? {
        guard let index = itemIndexByFileID[id] else { return nil }
        return Self.physicalFile(id: id, at: index, in: items)
    }

    /// Batch paths pass one borrowed `items` value: each `@Published` read and
    /// `individualFiles` array costs more than the lookup itself at 100k files.
    private static func physicalFile(id: String, at index: Int, in items: [PhotoItem]) -> PhotoFile? {
        guard items.indices.contains(index) else { return nil }
        if items[index].primaryFile.id == id { return items[index].primaryFile }
        if let paired = items[index].pairedFile, paired.id == id { return paired }
        return nil
    }

    private func applyGroupedReviewLayoutIfNeeded() {
        // Membership is computed by the detached analysis owner. While a new
        // sensitivity or mode is pending, retain the completed projection.
        guard groupedReviewMode != .off,
              let cached = duplicateBurstGroupCache,
              cached.mode == groupedReviewMode else { return }
        preparedIndex.applyGroupedReview(cached.groups, to: items)
    }

    private func hasCompletedGroupedReview(_ mode: DuplicateBurstAnalysis.ReviewMode) -> Bool {
        guard let cached = duplicateBurstGroupCache, cached.mode == mode else { return false }
        switch mode {
        case .captureBursts: return cached.interval == burstGroupingInterval
        case .likelySimilarPhotos: return cached.distance == visualSimilarityDistance
        case .exactDuplicates: return true
        case .off: return false
        }
    }

    // MARK: - Duplicate + burst grouped review

    /// Starts one local, cancellable pass without changing the current layout.
    /// A later request for a review mode reuses this in-memory result until the
    /// session structure or a scanned content identity changes.
    func analyzeDuplicateAndBurstGroups() {
        guard case .ready = phase,
              !items.isEmpty,
              !isFileOperationRunning,
              !isXMPPublicationRunning else { return }
        beginDuplicateBurstAnalysis(entering: groupedReviewMode == .off ? nil : groupedReviewMode)
    }

    /// Enters a specific, separately explained grouped layout. Exact-file,
    /// visual, and capture-time evidence intentionally do not mix in one
    /// ambiguous list. If needed, analysis happens first and then applies only
    /// to the unchanged session generation that requested it.
    func enterGroupedReview(_ mode: DuplicateBurstAnalysis.ReviewMode) {
        guard mode != .off else {
            exitGroupedReview()
            return
        }
        guard case .ready = phase,
              !isFileOperationRunning,
              !isXMPPublicationRunning,
              mode != .exactDuplicates || canFindExactDuplicates else { return }
        if let result = duplicateBurstAnalysisResult, result.supports(mode),
           duplicateBurstAnalysisMatchesCurrentItems() {
            if !hasCompletedGroupedReview(mode) {
                beginDuplicateBurstGrouping(result, mode: mode)
                return
            }
            // A cached explicit request supersedes an outstanding request too.
            cancelDuplicateBurstAnalysis()
            groupedReviewMode = mode
            applyFilter()
        } else {
            beginDuplicateBurstAnalysis(entering: mode)
        }
    }

    func exitGroupedReview() {
        cancelDuplicateBurstAnalysis()
        guard groupedReviewMode != .off else { return }
        groupedReviewMode = .off
        applyFilter()
    }

    func cancelDuplicateBurstAnalysis() {
        guard isDuplicateBurstAnalysisRunning else { return }
        duplicateBurstAnalysisGeneration &+= 1
        duplicateBurstAnalysisTask?.cancel()
        duplicateBurstAnalysisTask = nil
        if let cached = duplicateBurstGroupCache, cached.mode == groupedReviewMode {
            if groupedReviewMode == .captureBursts {
                burstGroupingInterval = cached.interval
                reviewDefaults.set(cached.interval, forKey: Self.burstGroupingIntervalKey)
            } else if groupedReviewMode == .likelySimilarPhotos {
                visualSimilarityDistance = cached.distance
            }
        }
        duplicateBurstAnalysisState = duplicateBurstAnalysisResult == nil
            ? .idle
            : .ready
    }

    func setVisualSimilarityDistance(_ distance: Int) {
        let clamped = min(max(distance, 3), 16)
        guard visualSimilarityDistance != clamped else { return }
        visualSimilarityDistance = clamped
        guard groupedReviewMode == .likelySimilarPhotos,
              let result = duplicateBurstAnalysisResult else { return }
        beginDuplicateBurstGrouping(result, mode: .likelySimilarPhotos)
    }

    func setBurstGroupingInterval(_ interval: TimeInterval) {
        guard interval.isFinite else { return }
        let clamped = min(max(interval, CaptureBurstIntervalInput.range.lowerBound), CaptureBurstIntervalInput.range.upperBound)
        guard burstGroupingInterval != clamped else { return }
        burstGroupingInterval = clamped
        reviewDefaults.set(clamped, forKey: Self.burstGroupingIntervalKey)
        guard groupedReviewMode == .captureBursts,
              let result = duplicateBurstAnalysisResult else { return }
        beginDuplicateBurstGrouping(result, mode: .captureBursts)
    }

    private func beginDuplicateBurstGrouping(
        _ result: DuplicateBurstAnalysis.Result,
        mode: DuplicateBurstAnalysis.ReviewMode
    ) {
        duplicateBurstAnalysisTask?.cancel()
        duplicateBurstAnalysisGeneration &+= 1
        let generation = duplicateBurstAnalysisGeneration
        let interval = burstGroupingInterval
        let distance = visualSimilarityDistance
        let revisions = duplicateBurstAnalysisRevisions
        let group = duplicateBurstGrouping
        duplicateBurstRequestedMode = mode
        duplicateBurstRequestedCurrentID = currentItemID
        duplicateBurstRequestedSelectionIDs = selectionState.itemIDs
        duplicateBurstAnalysisState = .analyzing
        duplicateBurstAnalysisTask = Task.detached(priority: .utility) { [weak self] in
            do {
                try Task.checkCancellation()
                let groups = try await group(result, mode, distance, interval)
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    self?.finishDuplicateBurstAnalysis(result, generation: generation,
                        requestedMode: mode, revisions: revisions,
                        groups: groups, distance: distance, interval: interval)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.finishDuplicateBurstAnalysisCancellation(generation: generation)
                }
            }
        }
    }

    private func beginDuplicateBurstAnalysis(
        entering requestedMode: DuplicateBurstAnalysis.ReviewMode?
    ) {
        // Exact/similarity analysis needs original bytes. Capture grouping uses
        // known Photos dates and remains available without a download sweep.
        guard photosBatch?.mediaSession == nil || requestedMode == .captureBursts else { return }
        duplicateBurstAnalysisTask?.cancel()
        duplicateBurstAnalysisGeneration &+= 1
        let generation = duplicateBurstAnalysisGeneration
        let inputs = DuplicateBurstAnalysis.inputs(from: items,
            mode: requestedMode == .captureBursts ? .captureBursts : .all)
        let revisions = Dictionary(
            uniqueKeysWithValues: items.map { ($0.id, $0.contentRevision) }
        )
        duplicateBurstAnalysisRevisions = revisions
        duplicateBurstRequestedMode = requestedMode
        duplicateBurstRequestedCurrentID = currentItemID
        duplicateBurstRequestedSelectionIDs = selectionState.itemIDs
        duplicateBurstAnalysisState = .analyzing
        let interval = burstGroupingInterval
        let distance = visualSimilarityDistance
        let group = duplicateBurstGrouping
        duplicateBurstAnalysisTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let result = try DuplicateBurstAnalysis.analyze(
                    inputs, mode: requestedMode == .captureBursts ? .captureBursts : .all
                )
                try Task.checkCancellation()
                let groups: [DuplicateBurstAnalysis.Group]?
                if let requestedMode {
                    groups = try await group(result, requestedMode, distance, interval)
                } else {
                    groups = nil
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    self?.finishDuplicateBurstAnalysis(
                        result, generation: generation, requestedMode: requestedMode,
                        revisions: revisions, groups: groups, distance: distance, interval: interval
                    )
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.finishDuplicateBurstAnalysisCancellation(generation: generation)
                }
            }
        }
    }

    private func finishDuplicateBurstAnalysis(
        _ result: DuplicateBurstAnalysis.Result,
        generation: UInt64,
        requestedMode: DuplicateBurstAnalysis.ReviewMode?,
        revisions: [String: PhotoContentRevision],
        groups: [DuplicateBurstAnalysis.Group]?,
        distance: Int,
        interval: TimeInterval
    ) {
        guard generation == duplicateBurstAnalysisGeneration else { return }
        guard duplicateBurstAnalysisMatchesCurrentItems(revisions) else {
            invalidateDuplicateBurstAnalysis(rebuildLayout: true)
            return
        }
        duplicateBurstAnalysisTask = nil
        duplicateBurstAnalysisResult = result
        duplicateBurstAnalysisRevisions = revisions
        let selectionUnchanged = duplicateBurstRequestedCurrentID == currentItemID
            && duplicateBurstRequestedSelectionIDs == selectionState.itemIDs
        if let requestedMode, let groups {
            let sensitivityChanged = (requestedMode == .captureBursts && interval != burstGroupingInterval)
                || (requestedMode == .likelySimilarPhotos && distance != visualSimilarityDistance)
            if sensitivityChanged {
                if selectionUnchanged || groupedReviewMode == requestedMode {
                    beginDuplicateBurstGrouping(result, mode: requestedMode)
                } else {
                    duplicateBurstAnalysisState = .ready
                }
                return
            }
            if selectionUnchanged || groupedReviewMode == .off || groupedReviewMode == requestedMode {
                duplicateBurstGroupCache = (requestedMode, distance, interval, groups)
            }
        } else {
            duplicateBurstGroupCache = nil
        }
        duplicateBurstAnalysisState = .ready
        if let requestedMode, selectionUnchanged { groupedReviewMode = requestedMode }
        if groupedReviewMode != .off { applyFilter(preservingCurrent: true) }
    }

    private func finishDuplicateBurstAnalysisCancellation(generation: UInt64) {
        guard generation == duplicateBurstAnalysisGeneration else { return }
        duplicateBurstAnalysisTask = nil
        duplicateBurstAnalysisState = duplicateBurstAnalysisResult == nil
            ? .idle
            : .ready
    }

    private func duplicateBurstAnalysisMatchesCurrentItems(
        _ expected: [String: PhotoContentRevision]? = nil
    ) -> Bool {
        let revisions = expected ?? duplicateBurstAnalysisRevisions
        guard revisions.count == items.count else { return false }
        return items.allSatisfy { revisions[$0.id] == $0.contentRevision }
    }

    /// Structural session changes must not let an old detached read appear as
    /// a current result. This does not touch media and keeps the normal review
    /// layout immediately usable.
    private func invalidateDuplicateBurstAnalysis(rebuildLayout: Bool) {
        duplicateBurstAnalysisGeneration &+= 1
        duplicateBurstAnalysisTask?.cancel()
        duplicateBurstAnalysisTask = nil
        duplicateBurstAnalysisResult = nil
        duplicateBurstGroupCache = nil
        duplicateBurstAnalysisRevisions = [:]
        duplicateBurstAnalysisState = .idle
        let wasGrouped = groupedReviewMode != .off
        groupedReviewMode = .off
        if rebuildLayout, wasGrouped, !items.isEmpty {
            applyFilter()
        }
    }

    /// A header recheck changes dates, never bytes: exact and similar groups
    /// hold, and bursts are grouped again while the finished ones stay shown.
    /// A request that was running starts again.
    private func refreshDuplicateBurstDates() {
        let mode = groupedReviewMode
        let wasRunning = isDuplicateBurstAnalysisRunning
        let requested = wasRunning ? duplicateBurstRequestedMode : nil
        let requestedCurrentID = duplicateBurstRequestedCurrentID
        let requestedSelectionIDs = duplicateBurstRequestedSelectionIDs
        defer {
            // Someone who has moved on since the request isn't pulled into it.
            if wasRunning {
                duplicateBurstRequestedCurrentID = requestedCurrentID
                duplicateBurstRequestedSelectionIDs = requestedSelectionIDs
            }
        }
        // Shown bursts can't wait behind a request for another mode.
        let needsNewAnalysis = requested.map { $0 != mode && mode == .captureBursts
            || duplicateBurstAnalysisResult?.supports($0) != true } ?? false
        guard !needsNewAnalysis,
              let result = duplicateBurstAnalysisResult, duplicateBurstAnalysisMatchesCurrentItems(),
              let dates = try? DuplicateBurstAnalysis.analyze(
                DuplicateBurstAnalysis.inputs(from: items, mode: .captureBursts), mode: .captureBursts) else {
            invalidateDuplicateBurstAnalysis(rebuildLayout: true)
            if wasRunning { beginDuplicateBurstAnalysis(entering: requested) }
            return
        }
        let refreshed = DuplicateBurstAnalysis.Result(
            exactDuplicateItemSets: result.exactDuplicateItemSets, visualFingerprints: result.visualFingerprints,
            burstCandidates: dates.burstCandidates, analyzedExactFileCount: result.analyzedExactFileCount,
            analyzedVisualPhotoCount: result.analyzedVisualPhotoCount, analysisMode: result.analysisMode)
        let regrouped = requested ?? (mode == .captureBursts ? mode : nil)
        if regrouped == nil { cancelDuplicateBurstAnalysis() }
        duplicateBurstAnalysisResult = refreshed
        if mode != .captureBursts, duplicateBurstGroupCache?.mode == .captureBursts { duplicateBurstGroupCache = nil }
        if let regrouped { beginDuplicateBurstGrouping(refreshed, mode: regrouped) }
    }

    /// Distinct displayed items whose new decision is already known, so the
    /// counters need no second ID mapping or re-read: a batch decision wrote
    /// one state to both physical files of each, and Undo read each item back
    /// right after restoring it.
    private struct KnownDecisions {
        let itemIndices: [Int]
        private let uniformState: PhotoItemRatingState?
        private let states: [PhotoItemRatingState]

        init(itemIndices: [Int], state: PhotoItemRatingState) {
            self.itemIndices = itemIndices
            uniformState = state
            states = []
        }

        /// `states[i]` is the current decision of `itemIndices[i]`.
        init(itemIndices: [Int], states: [PhotoItemRatingState]) {
            precondition(itemIndices.count == states.count)
            self.itemIndices = itemIndices
            uniformState = nil
            self.states = states
        }

        func state(at position: Int) -> PhotoItemRatingState {
            uniformState ?? states[position]
        }
    }

    /// Review metadata is lock-backed and therefore does not replace the
    /// `PhotoItem` value. Refresh only a prepared sort/filter that depends on
    /// the changed dimension, then publish the new scalar snapshot to tiles.
    private func publishMetadataMutation(
        _ dimension: MetadataDimension,
        affectedFileIDs: [String],
        preservingCurrent: Bool = false,
        knownDecisions: KnownDecisions? = nil,
        keepsDecisionFilterMembership: Bool = false
    ) {
        cachedSelectionMarks = nil
        sessionContentPendingFileIDs.formUnion(affectedFileIDs)
        // A stale physical-file map keeps the general path, exactly as before.
        let known = itemStructureNeedsRebuild ? nil : knownDecisions
        if dimension == .decision || dimension == .all {
            mapReview.noteMarked(known?.itemIndices ?? affectedFileIDs.compactMap { itemIndexByFileID[$0] })
        }
        if dimension == .decision || dimension == .all {
            if let known {
                updateCleanUpAvailability(known)
            } else {
#if LOUPPE_TEST_SEAMS
                generalDecisionPublicationsForTesting += 1
#endif
                updateCleanUpAvailability(affectedFileIDs: affectedFileIDs)
            }
        }
        if dimension == .decision || dimension == .all, archiveScopeIndices != nil {
            if let known {
                for (position, index) in known.itemIndices.enumerated() where archiveScopeReviewStates[index] != nil {
                    updateArchiveReviewCount(at: index, state: known.state(at: position))
                }
            } else {
                for index in Set(affectedFileIDs.compactMap { itemIndexByFileID[$0] })
                    where archiveScopeReviewStates[index] != nil {
                    updateArchiveReviewCount(at: index)
                }
            }
        }
        if dimension == .decision || dimension == .all, archiveFolderProgressStorage != nil {
            if let known {
                updateArchiveFolderProgress(itemIndices: known.itemIndices) {
                    Self.isReviewed(known.state(at: $0))
                }
            } else {
                updateArchiveFolderProgress(itemIndices: Set(affectedFileIDs.compactMap { itemIndexByFileID[$0] }))
            }
        }
        if dimension != .decision, archiveScopeIndices != nil {
            for index in Set(affectedFileIDs.compactMap { itemIndexByFileID[$0] })
                where archiveScopeReviewStates[index] != nil {
                updateArchiveStarsOrLabel(at: index, in: items)
            }
        }
        let changesSort: Bool
        let changesFilter: Bool
        switch dimension {
        case .decision:
            changesSort = sort.key == .decision
            changesFilter = !filter.excludedDecisionStates.isEmpty
        case .stars:
            changesSort = sort.key == .starRating
            changesFilter = !filter.excludedStarStates.isEmpty
        case .color:
            changesSort = sort.key == .colorLabel
            changesFilter = !filter.excludedColorStates.isEmpty
        case .starsAndColor:
            changesSort = sort.key == .starRating || sort.key == .colorLabel
            changesFilter = !filter.excludedStarStates.isEmpty
                || !filter.excludedColorStates.isEmpty
        case .all:
            changesSort = sort.key == .decision
                || sort.key == .starRating
                || sort.key == .colorLabel
            changesFilter = !filter.excludedDecisionStates.isEmpty
                || !filter.excludedStarStates.isEmpty
                || !filter.excludedColorStates.isEmpty
        }
        if isApplyingContentResults, changesSort || changesFilter {
            // The recovery batch projects once after its last file.
            contentResultsNeedProjection = true
        } else {
            if changesSort {
                preparedIndex.rebuildPreparedSort(items, sort: sort)
            }
            if !changesSort, changesFilter, dimension == .decision, keepsDecisionFilterMembership,
               projectionIsCurrent {
                // Same members in the same order: the projection, its groups
                // and the Clean Up counters (updated above) already hold.
#if LOUPPE_TEST_SEAMS
                keptDecisionProjectionsForTesting += 1
#endif
                applySelectionAndCurrentRules(preservingCurrent: preservingCurrent)
            } else if changesSort || changesFilter {
                applyFilter(preservingCurrent: preservingCurrent)
            }
        }
        advanceReviewState()
    }

    private var undoRereadsDecisions: Bool {
#if LOUPPE_TEST_SEAMS
        undoRereadsDecisionsForTesting
#else
        false
#endif
    }

    /// No structural, search, quality-cue or recovery projection is waiting.
    private var projectionIsCurrent: Bool {
#if LOUPPE_TEST_SEAMS
        if reprojectsEveryDecisionForTesting { return false }
#endif
        return !itemStructureNeedsRebuild && filterDebounce == nil
            && !qualityCueFilterNeedsRefresh && !contentResultsNeedProjection
            && (!filter.dateEnabled || projectedCalendar == Calendar.current)
    }

    /// `Calendar.current` at the last projection; a time zone or calendar
    /// change since then can move date-range bounds.
    private var projectedCalendar: Calendar?

    /// Whether every edited item, moving from `states` to `state`, keeps its
    /// decision-filter membership. Order is unaffected unless sorted by decision.
    private func keepsDecisionFilterMembership(
        from states: some Sequence<PhotoItemRatingState>, to state: PhotoItemRatingState
    ) -> Bool {
        let excluded = filter.excludedDecisionStates
        guard !excluded.isEmpty else { return true }
        let hidden = excluded.contains(state)
        return states.allSatisfy { excluded.contains($0) == hidden }
    }

    private func publishPreparedVisibility() {
        advanceReviewState()
        visibleIndices = preparedIndex.visibleIndices
        visibleGroups = preparedIndex.visibleGroups
        gridGroups = preparedIndex.visibleGridGroups
        visibleGroupTitles = preparedIndex.visibleGroupTitles
        redrawWindowFrameIfNeeded()
        rebuildFilteredCleanUpAvailability()
        rebuildSelectedCleanUpAvailability()
    }

    /// Rebuild all values derived from session structure in one pass. Ratings
    /// use incremental updates during normal culling; structural operations are
    /// rare enough that a single complete rebuild is clearer and safer.
    private func rebuildDerivedData(
        physicalPairs: [(raw: PhotoFile, jpeg: PhotoFile)]? = nil,
        openingFacets: SessionOpeningFacets? = nil,
        openingIndex: PreparedSessionIndex? = nil,
        openingSort: PhotoSort? = nil,
        keepingArchiveViewport: Bool = false
    ) {
        let facets = openingFacets ?? SessionOpeningFacets(items: items)
        ratingTally = facets.ratingTally
        mixedRatingCount = facets.mixedRatingCount
        starTally = facets.starTally
        unratedStarCountStorage = facets.unratedStarCountStorage
        mixedStarCountStorage = facets.mixedStarCountStorage
        colorTally = facets.colorTally
        noColorCountStorage = facets.noColorCountStorage
        mixedColorCountStorage = facets.mixedColorCountStorage
        typeCounts = facets.typeCounts
        mediaKindCounts = facets.mediaKindCounts
        cameraCounts = facets.cameraCounts
        lensCounts = facets.lensCounts
        filmSimulationCounts = facets.filmSimulationCounts
        availableFilmSimulations = facets.availableFilmSimulations
        videoResolutionCounts = facets.videoResolutionCounts
        videoCodecCounts = facets.videoCodecCounts
        subfolderCounts = facets.subfolderCounts
        availableTypes = facets.availableTypes
        availableMediaKinds = facets.availableMediaKinds
        availableCameras = facets.availableCameras
        availableLenses = facets.availableLenses
        availableSubfolders = facets.availableSubfolders
        availableCaptureDates = facets.availableCaptureDates
        captureDateCounts = facets.captureDateCounts
        availableCaptureYears = facets.availableCaptureYears
        captureYearCounts = facets.captureYearCounts
        unknownDateCount = facets.unknownDateCount
        captureDateRange = facets.captureDateRange
        apertureRange = facets.apertureRange
        shutterRange = facets.shutterRange
        isoRange = facets.isoRange
        durationRange = facets.durationRange
        videoFrameRateRange = facets.videoFrameRateRange
        if let activeID = videoPlayback.itemID,
           let activeItem = items.first(where: { $0.id == activeID }) {
            if !videoPlayback.represents(activeItem) {
                videoPlayback.stop()
            }
        } else if videoPlayback.itemID != nil {
            videoPlayback.stop()
        }
        if let openingIndex, openingSort == sort {
            preparedIndex = openingIndex
            rebuildFileItemIndex()
            itemStructureNeedsRebuild = false
#if LOUPPE_TEST_SEAMS
            structuralIndexGenerationForTesting &+= 1
#endif
        } else {
            rebuildStructuralIndices(subfolderGroupIDs: facets.subfolderGroupIDs)
        }
        if openingIndex == nil, let index = archiveFolderIndex {
            replaceArchiveFolderIndex(index.reproject(items: items), keepingViewport: keepingArchiveViewport)
        }
        if sourceFolder != nil { startQualityCueAnalysis() }
        if let physicalPairs {
            rawJPEGPairs = physicalPairs
        } else if let sourceFolder {
            rawJPEGPairs = FolderScanner.rawJPEGPairs(
                from: items,
                root: sourceFolder
            )
        } else {
            rawJPEGPairs = []
        }
        rebuildCleanUpAvailability()
    }

    /// Folder-wide ranges are the neutral filter state. Existing narrowed
    /// ranges survive a re-scan and are clamped to the newly discovered span;
    /// untouched ranges expand to the new full span automatically.
    /// Returns true when assigning the synchronized filter already caused its
    /// `didSet` observer to run `applyFilter()`.
    @discardableResult
    private func synchronizeFilterRangesWithAvailableData() -> Bool {
        var updated = filter
        updated.excludedTypes.formIntersection(availableTypes)
        updated.excludedMediaKinds.formIntersection(availableMediaKinds)
        updated.excludedCameras.formIntersection(availableCameras)
        updated.excludedLenses.formIntersection(availableLenses)
        updated.excludedFilmSimulations.formIntersection(availableFilmSimulations)
        updated.excludedVideoResolutions.formIntersection(availableVideoResolutions)
        updated.excludedVideoCodecs.formIntersection(availableVideoCodecs)
        updated.excludedSubfolders.formIntersection(availableSubfolders)
        updated.excludedDates.formIntersection(availableCaptureDates)
        updated.excludedYears.formIntersection(availableCaptureYears)

        if let available = captureDateRange {
            // A narrowed Range survives refreshes in every mode, clamped to
            // the new span; untouched bounds expand to it.
            if updated.dateRangeIsNarrowed || (updated.dateMode == .range && updated.dateEnabled) {
                updated.dateFrom = Self.clamp(updated.dateFrom, to: available)
                updated.dateTo = Self.clamp(updated.dateTo, to: available)
            } else {
                updated.dateFrom = available.lowerBound
                updated.dateTo = available.upperBound
            }
        }
        normalizeDateFilter(&updated)

        let aperture = Self.synchronizedNumericRange(
            from: updated.apertureFrom,
            to: updated.apertureTo,
            wasActive: updated.apertureEnabled,
            available: apertureRange
        )
        updated.apertureFrom = aperture.from
        updated.apertureTo = aperture.to
        updated.apertureEnabled = aperture.isActive

        let shutter = Self.synchronizedNumericRange(
            from: updated.shutterFrom,
            to: updated.shutterTo,
            wasActive: updated.shutterEnabled,
            available: shutterRange
        )
        updated.shutterFrom = shutter.from
        updated.shutterTo = shutter.to
        updated.shutterEnabled = shutter.isActive

        let iso = Self.synchronizedNumericRange(
            from: updated.isoFrom,
            to: updated.isoTo,
            wasActive: updated.isoEnabled,
            available: isoRange
        )
        updated.isoFrom = iso.from
        updated.isoTo = iso.to
        updated.isoEnabled = iso.isActive

        let duration = Self.synchronizedNumericRange(
            from: updated.durationFrom,
            to: updated.durationTo,
            wasActive: updated.durationEnabled,
            available: durationRange
        )
        updated.durationFrom = duration.from
        updated.durationTo = duration.to
        updated.durationEnabled = duration.isActive

        let videoFrameRate = Self.synchronizedNumericRange(
            from: updated.videoFrameRateFrom,
            to: updated.videoFrameRateTo,
            wasActive: updated.videoFrameRateEnabled,
            available: videoFrameRateRange
        )
        updated.videoFrameRateFrom = videoFrameRate.from
        updated.videoFrameRateTo = videoFrameRate.to
        updated.videoFrameRateEnabled = videoFrameRate.isActive

        guard updated != filter else { return false }
        filter = updated
        return true
    }

    /// Restores the visible controls to their folder-wide defaults. This is
    /// deliberately different from a bare `PhotoFilter()` because DatePicker
    /// selections must already lie inside the current folder's limits.
    func resetFilter(keepersOnly: Bool = false) {
        var reset = PhotoFilter()
        if keepersOnly { reset.excludedDecisionStates = [.no, .undecided, .mixed] }
        if let available = captureDateRange {
            reset.dateFrom = available.lowerBound
            reset.dateTo = available.upperBound
        }
        if let available = apertureRange {
            reset.apertureFrom = available.lowerBound
            reset.apertureTo = available.upperBound
        }
        if let available = shutterRange {
            reset.shutterFrom = available.lowerBound
            reset.shutterTo = available.upperBound
        }
        if let available = isoRange {
            reset.isoFrom = available.lowerBound
            reset.isoTo = available.upperBound
        }
        if let available = durationRange {
            reset.durationFrom = available.lowerBound
            reset.durationTo = available.upperBound
        }
        if let available = videoFrameRateRange {
            reset.videoFrameRateFrom = available.lowerBound
            reset.videoFrameRateTo = available.upperBound
        }
        filter = reset
    }

    /// Shows one media kind. Media kind and file type answer the same question,
    /// so each of these commands replaces the other's choice: "Videos Only"
    /// after "JPEG Only" must not leave an empty view. Every other filter stays.
    func showOnly(_ kind: MediaKind) {
        guard availableMediaKinds.contains(kind) else { return }
        setTypeFilter(excludedKinds: Set(availableMediaKinds).subtracting([kind]))
    }

    /// Shows one file type, using the labels in Filter → File types.
    func showOnly(fileType: String) {
        guard availableTypes.contains(fileType) else { return }
        setTypeFilter(excludedTypes: Set(availableTypes).subtracting([fileType]))
    }

    func showAllTypes() { setTypeFilter() }

    var isFilteringByType: Bool {
        !filter.excludedMediaKinds.isEmpty || !filter.excludedTypes.isEmpty
    }

    private func setTypeFilter(excludedKinds: Set<MediaKind> = [], excludedTypes: Set<String> = []) {
        guard !isFileOperationRunning else { return }
        var updated = filter
        updated.excludedMediaKinds = excludedKinds
        updated.excludedTypes = excludedTypes
        filter = updated
    }

    /// Recompute the Range-narrowed marker and the current mode's effect after
    /// any date edit, mode switch or refresh.
    func normalizeDateFilter(_ filter: inout PhotoFilter) {
        filter.dateRangeIsNarrowed = dateRangeIsNarrowed(filter)
        filter.dateEnabled = dateFilterHasEffect(filter)
    }

    private func dateRangeIsNarrowed(_ candidate: PhotoFilter) -> Bool {
        guard let available = captureDateRange else { return false }
        return candidate.dateFrom != available.lowerBound || candidate.dateTo != available.upperBound
    }

    /// Whether `candidate`'s current date mode narrows this session; the
    /// other modes' retained choices are ignored until selected again.
    func dateFilterHasEffect(_ candidate: PhotoFilter) -> Bool {
        switch candidate.dateMode {
        case .range:
            return dateRangeIsNarrowed(candidate)
        case .specificYears:
            return !candidate.excludedYears.isEmpty
                || (unknownDateCount > 0 && candidate.excludesUnknownYear)
        case .specificDates:
            return !candidate.excludedDates.isEmpty
                || (unknownDateCount > 0 && candidate.excludesUnknownDate)
        }
    }

    private static func synchronizedNumericRange(
        from: Double,
        to: Double,
        wasActive: Bool,
        available: ClosedRange<Double>?
    ) -> (from: Double, to: Double, isActive: Bool) {
        guard let available else { return (0, 0, false) }
        guard wasActive else { return (available.lowerBound, available.upperBound, false) }
        let from = clamp(from, to: available)
        let to = clamp(to, to: available)
        return (
            from,
            to,
            from != available.lowerBound || to != available.upperBound
        )
    }

    private static func clamp<Value: Comparable>(_ value: Value, to range: ClosedRange<Value>) -> Value {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func resetDerivedData() {
        resetCleanUpAvailability()
        preparedIndex.reset()
        publishPreparedVisibility()
        ratingTally = (0, 0, 0)
        mixedRatingCount = 0
        starTally = [:]
        unratedStarCountStorage = 0
        mixedStarCountStorage = 0
        colorTally = [:]
        noColorCountStorage = 0
        mixedColorCountStorage = 0
        itemIndexByFileID = [:]
        rawJPEGPairs = []
        availableTypes = []
        availableMediaKinds = []
        availableCameras = []
        availableLenses = []
        availableFilmSimulations = []
        availableSubfolders = []
        availableCaptureDates = []
        availableCaptureYears = []
        captureDateRange = nil
        apertureRange = nil
        shutterRange = nil
        isoRange = nil
        durationRange = nil
        videoFrameRateRange = nil
        typeCounts = [:]
        mediaKindCounts = [:]
        cameraCounts = [:]
        lensCounts = [:]
        filmSimulationCounts = [:]
        videoResolutionCounts = [:]
        videoCodecCounts = [:]
        subfolderCounts = [:]
        captureDateCounts = [:]
        captureYearCounts = [:]
        unknownDateCount = 0
    }

    // MARK: - Opening a folder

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

    /// Reopens the chooser after an opening that ended without a review,
    /// once the window has no sheet.
    /// Like the album report, the lock holds until the chooser attaches.
    func presentPendingPhotosChooser() {
        guard isPhotosChooserReturnPending, !isPhotosLibraryPresented else { return }
        isPhotosLibraryPresented = true
    }

    func openPhotosBatch(page: Int, continuing: Bool = false) {
        let snapshot = continuing ? photosBatch?.snapshot : photosBrowser.snapshot
        let size = continuing ? (photosBatch?.range.size ?? photosBrowser.batchSize) : photosBrowser.batchSize
        guard let snapshot else { return }
        // The existing Rescan command continues through this compatibility API.
        // A full review must retain its pinned whole selection on that route.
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
        // The chooser hands the job to the panel at once: saving decisions
        // and preparing items both report there. Rescan starts without one.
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
                    // Cancel or a failure goes back to the chooser, keeping its
                    // failure and selection.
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
                let allowNetwork = self.photosReviewNetwork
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
                // A full-selection client must return exactly the chosen
                // snapshot's complete membership, never a clamped first page.
                if selection == .entireSelection {
                    guard batch.snapshot.id == snapshot.id, batch.range.isEntireSelection,
                          batch.range.total == snapshot.count, batch.range.indices.count == snapshot.count,
                          batch.reviewItems?.count == snapshot.count,
                          batch.assetIDsByPath.count == snapshot.count else {
                        await self.photosLibrary.remove(batch)
                        throw PhotosLibraryError.staleSelection
                    }
                }
                // Settings may have changed while the provider was preparing.
                // Apply the latest consent before any new review is published.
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
            } catch PhotosLibraryError.iCloudDownloadRequired {
                if self.photosOpeningGeneration == generation { self.photosBrowser.failure = .iCloudDownloadRequired }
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
                let settings = photosNetworkSettings
                await session.setImageNetwork(settings.reviewImages)
                await session.setOriginalNetwork(settings.originals)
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

    /// External validation and bookmark resolution share request ordering even
    /// before either has a folder ready to hand to `openFolder`.
    func beginExternalFolderRequest() -> UInt64 {
        sourceOpenRequestGeneration &+= 1
        return sourceOpenRequestGeneration
    }

    /// Recovery parks one folder choice until its safe boundary. Like pending
    /// validation or bookmark resolution, a newer source request admitted
    /// meanwhile retires it; `nil` leaves the outcome to that request.
    private func takeDeferredFolderOpen()
        -> (url: URL, pinnedIdentity: PinnedFolderIdentity?, selection: FileSelection?)? {
        defer {
            deferredFileSelection = nil
            deferredFolderOpen = nil
            deferredPinnedFolderIdentity = nil
            deferredFolderOpenGeneration = nil
        }
        guard let url = deferredFolderOpen,
              deferredFolderOpenGeneration == sourceOpenRequestGeneration else { return nil }
        return (url, deferredPinnedFolderIdentity, deferredFileSelection)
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
            deferredFolderOpen = url
            deferredPinnedFolderIdentity = expectedPinnedIdentity
            deferredFileSelection = selection
            deferredFolderOpenGeneration = sourceOpenRequestGeneration
            return
        }
        if hasXMPPublicationSessionState {
            guard !isSessionTransitioning,
                  activeFileOperation == nil,
                  !isPreparingForTermination else { return }
            isSessionTransitioning = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.cancelAndAwaitXMPPublication()
                self.isExportPresented = false
                self.isSessionTransitioning = false
                self.openFolder(url, expectedPinnedIdentity: expectedPinnedIdentity, selection: selection)
            }
            return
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

    private func beginOpeningFolder(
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
        // A new explicit bookmark/picker URL may renew access at the same path.
        // Never equate grant authority by a standardized identity pathname.
        let nextAccess = SecurityScopedFolderAccess(url: url, resourceAccess: sourceResourceAccess)
        sourceFolderAccess?.stop()
        sourceFolderAccess = nextAccess
        videoPlayback.sourceAccess = nextAccess.makeReadAuthority()
        #if APP_STORE
        // App Sandbox cannot safely repair a journal before the photographer
        // grants access to its source folder. Once selected, also reopen only
        // the short-lived destinations recorded for that journaled operation.
        if !isRecoveringInterruptedOperations,
           !recoveryNeedsAttention,
           FileOperationJournal.hasPendingOperations(
            directory: operationJournalDirectory
           ) {
            deferredFolderOpen = url
            deferredPinnedFolderIdentity = expectedPinnedIdentity
            deferredFileSelection = fileSelection
            deferredFolderOpenGeneration = sourceOpenRequestGeneration
            beginInterruptedOperationRecovery()
            return
        }
        #endif
        resetSessionRecovery()
        cancelScheduledSave()
        persistenceGenerationAccessID = nil
        durableSessionChangeGeneration = nil
        sessionChangeGeneration = 0
        isLegacySessionMigrationConfirmationPresented = false
        legacySessionMigrationMissingFileCount = 0
        legacySessionMigrationUsesUnownedBackup = false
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
        // Every scan establishes a fresh identity/revision access. A retained
        // backup-only Retry belongs to the access being replaced; keeping it
        // through a failed same-folder rescan leaves a visible button whose
        // result can no longer be applied. The new scan/save will recreate a
        // current warning and Retry if the sidecar still needs repair.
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
        invalidateDuplicateBurstAnalysis(rebuildLayout: false)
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
        // visibleIndices must be cleared in the same turn items is emptied —
        // stale indices into a shrunk array crash any view that renders first.
        visibleIndices = []
        filterDebounce?.cancel()
        filterDebounce = nil
        cancelNeighbourPrefetch()
        setSelectionIndices([])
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
        undoStack = []
        isClearAllRatingsConfirmationPresented = false
        isClearStarsAndLabelsConfirmationPresented = false
        pendingCleanUp = nil
        // Captured before this open can evict an older ancestor from recents.
        let nestedSessions = photosBatch == nil && !replaceSavedSession
            ? nestedSessionEnvironment(recents: SecurityScopedFolderBookmarks.nestedSessionGrants(from: reviewDefaults))
            : nil
        // A recent folder would open everything in it, not these files.
        if photosBatch == nil, camera == nil, fileSelection == nil { addToRecents(url) }
        let pairingMode = rawJPEGPairingMode
        let openingSort = sort
        let groupsOpening = isGroupingEnabled
        let openingViewMode = viewMode
        let openingHooks = openingWorkerHooksForTesting
        let readAuthority = sourceFolderAccess?.makeReadAuthority()
        // A rescan keeps its filter and selection, which may depend on metadata
        // still pending, so it shows no preview. Opening the same folder again
        // after a failed or cancelled opening keeps neither and previews.
        let allowsOpeningPreview = !preservesCurrentFilter && scanResumeIdentity == nil && photosBatch == nil
        let openingPhotosBatch = photosBatch
        let openingSelection = fileSelection

        // A cancelled preparation job stops between files; discovery starts
        // after it exits, or after a short bound if one read is slow.
        let preparationExit = pinnedFolderPreparation.cancel()
        // The cancelled worker may outlive Close or another folder open.
        // It owns a separate scope until its last persistence/metadata read.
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
                        // Start on the remembered folder when its directory still
                        // has the remembered identity. Folder memory is optional
                        // UI state: a read failure or an empty scope shows All Media.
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
                        // Remembered positioning is only a visual starting point;
                        // Ready restores it again against freshly captured files, in
                        // the same order: folder memory, then the pin's position.
                        // A same-name replacement never becomes the starting point.
                        // Cached identities can predate a change, so a cached file
                        // also needs one live lstat that matches.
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
                            // Only a pin's own opening asks for its saved position,
                            // and only when folder memory has nothing.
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
                // The one complete check comes after the pin position and folder
                // memory, so a file replaced at any point before it cannot
                // reach Ready with its predecessor's identity or rating.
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

    /// Writes the opening's validated metadata observations after Ready, so
    /// cache comparison, encoding and I/O never delay review. The cache is
    /// rebuildable and never decision or file-operation authority. Holds its
    /// own folder lease for the commit's folder identity check.
    private func startMetadataIndexCommit(_ commit: SessionOpeningMetadataCommit) {
        guard !isPreparingForTermination else { return }
        let access = sourceFolderAccess?.makeIndependentAccess()
        // Also while it waits for the previous folder's check to end.
        if commit.checksLocations { mapReview.locationCheck = .running }
        guard metadataIndexCommitTask == nil else {
            // Keep at most one waiting commit; the superseded one releases
            // its lease and inventory now. A skipped write only costs a later
            // cache miss.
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
                            // An operation may own item indices or pairing.
                            // Wait without holding up its completion or Quit.
                            try await Task.sleep(for: .milliseconds(100))
                        }
                    } catch {
                        // Optional cache work: keep the old context and retry on
                        // a later opening; no partial observations are published.
                        // The map says that its locations weren't all read.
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

    /// New locations reach only the map and its filter. Anything else uses the
    /// existing structural replacement/facet/filter path, preserving live
    /// decisions, navigation, grouped review and the viewport. It never saves a
    /// sidecar, advances a decision generation or adds a Quit dependency.
    #if LOUPPE_TEST_SEAMS
    private(set) var metadataRecheckDeferralsForTesting = 0
    #endif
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
        // An operation may have removed/replaced files while publication waited.
        // Such observations must stay out of the new-context snapshot too.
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
        // Hidden partners stay lightweight, as on a cold paired opening;
        // their refreshed observations belong only in the cache until split.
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
            // Apply to the fresh record, so removed EXIF uses the inventory's
            // creation-date fallback rather than the old cached EXIF date.
            let replacement = ArchiveMetadataIndex.Metadata(fresh).applying(to: fresh)
            replacement.restoreMetadata(file.metadataSnapshot)
            return replacement
        }
        cancelNeighbourPrefetch()
        setSelectionIndices([])
        let evidence = qualityCueEvidence
        self.items = FolderScanner.sortItems(items.map {
            PhotoItem(primaryFile: updated($0.primaryFile), pairedFile: $0.pairedFile.map(updated))
        })
        // The refresh changes scan observations, not photo content. Restore
        // revision-matching measurements before rebuilding the cue projection.
        for item in self.items {
            guard let retained = evidence[item.id], retained.revision == item.contentRevision else { continue }
            qualityCueEvidence[item.id] = retained
            if retained.sampleCount > 0 { qualityCueMeasuredCount += 1 }
        }
        rebuildDerivedData(keepingArchiveViewport: true)
        restoreCurrentItem(itemID: currentID, fallbackIndex: fallbackIndex)
        if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
        restoreSelection(itemIDs: selectedIDs)
        refreshDuplicateBurstDates()
        prefetchAroundCurrent()
        return .accepted(snapshot)
    }

    /// While a file whose location wasn't read is in the folder, "no location"
    /// may only mean "not read".
    private func updateMissedLocations() {
        guard !missedLocationIDs.isEmpty, !mapReview.isCheckingLocations else { return }
        let check: MapLocationCheck = missedLocationIDs.contains { itemIndexByFileID[$0] != nil } ? .unfinished : .settled
        if mapReview.locationCheck != check { mapReview.locationCheck = check }
    }

    private func cancelMetadataRechecks() {
        if metadataIndexRecheckIsRunning { metadataIndexCommitTask?.cancel() }
        if pendingMetadataIndexCommit?.commit.recheck != nil {
            pendingMetadataIndexCommit?.access?.stop()
            pendingMetadataIndexCommit = nil
        }
    }

    /// Quit preparation: cancel the running commit and drop the waiting one.
    private func cancelMetadataIndexCommits() {
        metadataIndexCommitTask?.cancel()
        pendingMetadataIndexCommit?.access?.stop()
        pendingMetadataIndexCommit = nil
    }

    func setRawJPEGPairingMode(_ mode: RawJPEGPairingMode) {
        guard mode != rawJPEGPairingMode,
              !isFileOperationRunning,
              !isXMPPublicationRunning else { return }
        if photosBatch?.mediaSession != nil { rawJPEGPairingMode = mode; return }
        invalidateDuplicateBurstAnalysis(rebuildLayout: false)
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
        cancelNeighbourPrefetch()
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

        // Change the type facet only after enrichment succeeds, so a failed
        // split leaves the existing review layout and filter untouched.
        var updatedFilter = filter
        updatedFilter.excludedTypes = []
        filter = updatedFilter
        setSelectionIndices([])
        items = projection.items
        emptySessionReason = nil
        rebuildDerivedData()
        let currentItemID = currentFileID.flatMap {
            projection.itemIDByFileID[$0]
        }
        restoreCurrentItem(itemID: currentItemID, fallbackIndex: currentIndex)
        if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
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

    /// Stops the active folder walk and returns immediately to the welcome
    /// screen. `closeSession` also advances `scanGeneration`, so any detached
    /// work that finishes after cancellation cannot apply partial results.
    func cancelScan() {
        guard case .scanning = phase else { return }
        closeSession()
    }

    /// Re-read and re-scan after the photographer acknowledges that the exact
    /// legacy sidecar shown on the welcome screen belongs with this folder.
    /// SessionPersistence rejects the authorization if those bytes changed.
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

    /// Replace stale decisions only after an explicit welcome-screen choice.
    /// The fresh read still establishes the exact sidecar CAS boundary, so an
    /// external edit cannot be overwritten unnoticed while the folder opens.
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

    private func finishScan(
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
        // The freshly read/scanned state is the discard-safe baseline. Its
        // automatic sidecar creation, repair, or schema refresh is optional;
        // only later user/session changes advance beyond this generation.
        durableSessionChangeGeneration = 0
        sessionChangeGeneration = 0
        let loaded = restoration.items
        objectWillChange.send()
        sessionRecoveryEntryStorage = restoration.sessionRecoveryEntries
        sessionContentProofs = restoration.sessionContentProofs
        retainedMissingSessionEntries = restoration.retainedMissingSessionEntries
        // A new session can also be asked for before the folder that holds the
        // saved files lost its readable name, so the choice is checked again.
        let wouldDiscardLeftOutDecisions = !leftOut.folders.isEmpty
            && (restoration.requiresNewSessionConfirmation || replaceSavedSession)
        if restoration.requiresNewSessionConfirmation || wouldDiscardLeftOutDecisions {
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
            if restoration.relocatedLegacySessionHasNoFilenameMatch {
                scanError = L10n.text("No saved filenames match this folder. Saved decisions remain untouched. Open as New Session replaces them and opens the current files as Unmarked.")
            } else {
                scanError = L10n.text("This session came from another location, and no exact originals could be verified here. Saved decisions remain untouched. Open as New Session replaces them and opens the current files as Unmarked.")
            }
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
            // The folder shown during opening stays only while the validated
            // scan has that exact directory, under its old or a new name, and
            // whether or not any browsed anchor survived; otherwise All Media,
            // which contains every item. Folder memory can't follow a rename.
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
        let filterAlreadyApplied = synchronizeFilterRangesWithAvailableData()
        // Recompute visibility (a re-scan keeps the active filter; it may
        // also snap currentIndex onto a visible photo).
        if !filterAlreadyApplied { applyFilter() }
        // Handed-off current and viewport anchors take precedence only when
        // Ready shows them: a pair split at Ready can leave its surviving
        // file outside the folder the opening showed.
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
        // A selection made during opening that Ready still shows outranks a
        // remembered current item, even when the handed-off current is hidden.
        var handedOffSelection = false
        let items = items
        if let readyHandoff {
            // Physical identities own the handoff even when chronology changes.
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
            // A new folder starts at the first pending item in its chosen
            // default order, rather than the scanner's chronological order.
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
        // Durable remembered anchors are distinct from one-shot UI restore
        // receipts. Later current navigation may expire only the latter.
        for surface in [OpeningViewportSurface.browser, .grid] {
            pinnedViewportReceipts[surface] = pendingPinnedViewport(for: surface)
        }
        // A scroll during opening keeps its own surface; the folder's
        // remembered current still applies when nothing was chosen.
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
            pushUndo(.organization(organizationUndo))
        }
        if loaded.isEmpty {
            scanError = camera.map { $0.unusableNotice ?? CameraSession.emptyNotice($0.name) } ?? (fileSelection == nil
                ? L10n.text("No recognised media was found in “\(url.lastPathComponent)”. Choose another folder or check Supported Formats.")
                : L10n.text("The files you selected are no longer in “\(url.lastPathComponent)”."))
        } else if replaceSavedSession {
            // Replacing the old snapshot is an explicit user change, not
            // optional maintenance of the just-opened baseline.
            persistenceWarning = nil
            markSessionChanged()
            saveSession()
        } else if restoration.legacySessionNeedsConfirmation {
            persistenceWarning = persistenceResult.recoveryMessage
            legacySessionMigrationMissingFileCount =
                restoration.unmatchedLegacyPhysicalFileCount
            legacySessionMigrationUsesUnownedBackup =
                persistenceResult.requiresPhysicalIdentityProof
            isLegacySessionMigrationConfirmationPresented = true
        } else {
            persistenceWarning = persistenceResult.recoveryMessage
            let merge = restoration.nestedSessionMerge
            if merge.changedFiles > 0 {
                nestedSessionMergeSummary = merge
                // Values merged from other folders are a session change, not
                // optional maintenance of the opened baseline. Stay clean after
                // Quit begins or when the opened folder can't be written: the
                // other sidecars are untouched, so the next open merges the
                // same values again, and the open must not warn or block Quit
                // where an open without them would not.
                if merge.rootIsWritable, !isPreparingForTermination { markSessionChanged() }
            }
            saveSession()
        }
    }

    /// Accept the exact filename matches from a legacy snapshot and persist
    /// their first physical-identity-bound schema-4 checkpoint.
    func confirmLegacySessionMigration() {
        guard isLegacySessionMigrationConfirmationPresented,
              !leftOutFoldersBlockLegacySessionMigration,
              case .ready = phase,
              sourceFolder != nil else { return }
        isLegacySessionMigrationConfirmationPresented = false
        legacySessionMigrationMissingFileCount = 0
        legacySessionMigrationUsesUnownedBackup = false
        // Forgetting absent legacy entries is an explicit session change, not
        // optional maintenance of the just-opened baseline.
        markSessionChanged()
        saveSession()
    }

    /// Leave the legacy sidecar and backup byte-for-byte untouched.
    func closeLegacySessionWithoutMigrating() {
        guard isLegacySessionMigrationConfirmationPresented else { return }
        isLegacySessionMigrationConfirmationPresented = false
        legacySessionMigrationMissingFileCount = 0
        legacySessionMigrationUsesUnownedBackup = false
        finishClosingSession()
    }

#if LOUPPE_TEST_SEAMS
    /// Focused key-routing tests use an ordinary in-memory ready session and
    /// need to exercise the same modal command gate as the real scan flow.
    func presentLegacySessionMigrationConfirmationForTesting() {
        guard case .ready = phase else { return }
        isLegacySessionMigrationConfirmationPresented = true
    }
#endif

    /// Re-scan the current folder to pick up newly added photos.
    /// Existing ratings survive: they're saved to the sidecar first,
    /// and the scan restores them by filename.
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
            guard !isSessionTransitioning,
                  activeFileOperation == nil,
                  !isPreparingForTermination else { return }
            isSessionTransitioning = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.cancelAndAwaitXMPPublication()
                self.isExportPresented = false
                self.isSessionTransitioning = false
                self.rescanSource()
            }
            return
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
            // A retired opening has nothing to keep; it must restart rather
            // than leave the window on an opening with no scan behind it.
            guard result?.canDiscardInMemoryState != false || retiredOpening else { return }
            guard self.sourceFolder == folder else { return }
            self.beginOpeningFolder(self.sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
                                    expectedPinnedIdentity: self.activePinnedOpeningIdentity)
        }
    }

    // MARK: - Multi-selection

    /// What a rating (F/D) applies to: the multi-selection when one is
    /// active, otherwise just the current photo.
    var effectiveSelection: Set<Int> {
        _ = selectedIndices // A view follows this, not `selectionState`.
        return selectionState.effectiveSelection(
            currentIndex: currentIndex,
            currentIsVisible: preparedIndex.location(forItemIndex: currentIndex) != nil,
            itemCount: items.count
        )
    }

    /// Position in the prepared visible order, or nil when the item is hidden.
    /// Constant time; drag-out and Open With order their payload with it.
    func visiblePosition(ofItem index: Int) -> Int? {
        preparedIndex.location(forItemIndex: index)?.position
    }

    var effectiveDecisionState: PhotoItemRatingState {
        effectiveMarks.decision
    }

    var effectiveStarRatingState: PhotoItemStarRatingState {
        effectiveMarks.stars
    }

    var effectiveColorLabelState: PhotoItemColorLabelState {
        effectiveMarks.color
    }

    /// Info asks for each value several times per update, so a multi-selection
    /// is read once, without copying a photo's record.
    private var effectiveMarks: PhotoItemMetadataState {
        _ = reviewStateRevision
        let isMultiple = selectedIndices.count > 1
        if isMultiple, let cachedSelectionMarks { return cachedSelectionMarks }
        let items = self.items
        var common: PhotoItemMetadataState?
        for index in effectiveSelection where items.indices.contains(index) {
            let next = items[index].metadataState
            common = common?.common(with: next) ?? next
            if common?.isMixedThroughout == true { break }
        }
        let marks = common ?? .unmarked
        if isMultiple { cachedSelectionMarks = marks }
        return marks
    }

    var multiSelectionSummary: PhotoSelectionSummary? {
        guard selectedIndices.count > 1 else { return nil }
        if let cachedSelectionSummary { return cachedSelectionSummary }
        let items = self.items
        let selected = selectedIndices.filter { items.indices.contains($0) }
        guard selected.count > 1 else { return nil }
        let summary = PhotoSelectionSummary(items: items, selected: selected)
        cachedSelectionSummary = summary
        return summary
    }

    func clearSelection() {
        setSelectionIndices([])
    }

    /// Routes a thumbnail click by modifier key — shared by the Browser and
    /// Grid views so both respond identically. `plainClick` runs when no
    /// modifier is held; both views use it to make the clicked photo current.
    func handleThumbnailClick(
        at index: Int,
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        plainClick: () -> Void
    ) {
        guard !isFileOperationRunning else { return }
        if modifiers.contains(.shift) {
            selectRange(to: index)
        } else if modifiers.contains(.command) {
            toggleSelection(of: index)
        } else {
            plainClick()
        }
    }

    /// ⇧-click: select every visible photo between the current one (the
    /// anchor) and the clicked one, both included. The anchor stays current,
    /// so another ⇧-click re-ranges from the same photo.
    func selectRange(to index: Int) {
        guard !isFileOperationRunning else { return }
        let changed = selectionState.selectRange(
            from: currentIndex,
            to: index,
            visibleIndices: visibleIndices,
            items: items,
            preparedIndex: preparedIndex
        )
        if changed {
            selectedIndices = selectionState.indices
        }
    }

    /// ⌘-click: add or remove a single photo.
    func toggleSelection(of index: Int) {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectOnMap([index], modifiers: .command) }
        let previousIndices = selectionState.indices
        let replacementCurrent = selectionState.toggle(
            index,
            currentIndex: currentIndex,
            currentIsVisible: preparedIndex.location(forItemIndex: currentIndex) != nil,
            items: items
        )
        if selectionState.indices != previousIndices {
            selectedIndices = selectionState.indices
        }
        // Keep the current photo inside the selection so F/D act where expected.
        if let replacementCurrent {
            currentIndex = replacementCurrent
            prefetchAroundCurrent()
        }
    }

    /// ⌘⇧← / ⌘⇧→: select from the current photo to the first or last
    /// visible photo, current one included.
    func selectToEdge(forward: Bool) {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectToEdgeOnMap(forward: forward) }
        let changed = selectionState.selectToEdge(
            from: currentIndex,
            forward: forward,
            visibleIndices: visibleIndices,
            items: items,
            preparedIndex: preparedIndex
        )
        if changed {
            selectedIndices = selectionState.indices
        }
    }

    /// ⌘A: select every photo that passes the current filter, on the map those
    /// that have a pin.
    func selectAllVisible() {
        guard !isFileOperationRunning else { return }
        if viewMode == .map { return selectAllOnMap() }
        let changed = selectionState.selectAllVisible(
            visibleIndices,
            items: items
        )
        if changed {
            selectedIndices = selectionState.indices
        }
    }

    /// Rubber-band drag in the Grid view: the selection follows the
    /// rectangle live. `currentIndex` is deliberately left alone here —
    /// moving it mid-drag would auto-scroll the grid under the cursor.
    func setSelection(_ indices: Set<Int>) {
        guard !isFileOperationRunning else { return }
        // Called on every drag tick; the pure state skips publication (and the
        // grid/toolbar rebuilds it triggers) when the hit-tested set is equal.
        let changed = selectionState.updateRubberBand(indices, items: items)
        if changed {
            selectedIndices = selectionState.indices
        }
    }

    /// After a rubber-band drag ends, park the current photo on a selected
    /// one so the keyboard rates what the user just outlined.
    func commitSelectionAnchor() {
        guard !isFileOperationRunning else { return }
        guard let anchor =
                selectionState.committedAnchor(currentIndex: currentIndex)
        else { return }
        currentIndex = anchor
        prefetchAroundCurrent()
    }

    // MARK: - Rating

    /// Marks the current photo or selection Yes or No as one undoable
    /// decision, or clears it when every target already has that decision
    /// (`Rating.resolvingDecisionToggle`). Only a new mark advances, and only
    /// with the Review preference on; a clear, stars and colors never advance.
    /// `.undecided` is an explicit clear.
    func rate(_ rating: Rating) {
        guard canRateSelection else { return }
        flushPendingFilter()
        guard mapAdmitsAction() else { return }
        // One locked read per physical file serves the toggle, the tallies
        // and Undo; a uniform 100k selection is not read twice.
        guard let before = Self.decisionBeforeImages(for: effectiveSelection.sorted(), in: items) else { return }
        let resolved = rating.resolvingDecisionToggle(for: before.states)
        // Retain the displayed order before a decision can change its filter
        // membership or sort position. Advancing from the post-filter current
        // photo would skip the next item.
        let previousOrder = visibleIndices
        let previousIndex = currentIndex
        let previousPosition = preparedIndex.location(forItemIndex: currentIndex)?.position
        let advances = resolved != .undecided
            && ReviewPreferences.load(from: reviewDefaults).advancesAfterDecision
        // Advance from the last marked target in display order, so a batch
        // is left behind rather than landed in. The current item counts only
        // as a target; marking it alone anchors at itself. A running maximum
        // keeps a whole-folder mark from allocating every position.
        var advanceAnchor: Int?
        if advances {
            for index in before.targets {
                guard let position = preparedIndex.location(forItemIndex: index)?.position else { continue }
                if position > advanceAnchor ?? Int.min { advanceAnchor = position }
            }
        }
        applyRating(resolved, before: before)
        if advances {
            setSelectionIndices([])
            advanceAfterDecision(
                position: advanceAnchor,
                in: previousOrder
            )
        } else if preparedIndex.location(forItemIndex: previousIndex) == nil {
            // Staying cannot retain a hidden photo. Choose the nearest
            // surviving selection, then the nearest item in the old order.
            restoreVisibleCurrentAfterDecision(
                position: previousPosition,
                in: previousOrder
            )
        }
    }

    /// Grid rating-control click: cycle the clicked photo's rating. Using the
    /// control on a photo that's part of a multi-selection gives the whole
    /// selection the clicked photo's next rating in one undoable step; the
    /// selection stays so the user can keep cycling.
    func toggleRating(at index: Int) {
        // The Info panel's decision button also works beside the map.
        guard canRate, mapAdmitsAction() else { return }
        flushPendingFilter()
        guard items.indices.contains(index) else { return }
        let next: Rating
        switch items[index].rating {
        case .undecided: next = .yes
        case .yes: next = .no
        case .no: next = .undecided
        }
        if selectedIndices.count > 1, selectedIndices.contains(index) {
            applyRating(next, to: selectedIndices.sorted())
        } else {
            setIndex(index)
            setRating(next, atIndex: index)
        }
    }

    /// A tile's context-menu or VoiceOver decision. Yes and No toggle like
    /// F/D (`Rating.resolvingDecisionToggle`); `.undecided` is an explicit
    /// clear. Unlike the F/D review flow this does not advance afterward,
    /// because the action belongs to one stable tile. If that tile is part of
    /// a multi-selection, the action covers the whole selection in one
    /// undoable step.
    func rate(_ rating: Rating, at index: Int) {
        guard canRate else { return }
        flushPendingFilter()
        guard items.indices.contains(index) else { return }
        let items = self.items
        if selectedIndices.count > 1, selectedIndices.contains(index) {
            rate(rating, all: selectedIndices.sorted())
        } else {
            setIndex(index)
            setRating(rating.resolvingDecisionToggle(for: CollectionOfOne(items[index].ratingState)),
                      atIndex: index)
        }
    }

    /// The same for exactly these photos: a map pin's menu names its own.
    func rate(_ rating: Rating, all indices: [Int]) {
        guard canRate else { return }
        flushPendingFilter()
        guard let before = Self.decisionBeforeImages(for: indices, in: items) else { return }
        applyRating(rating.resolvingDecisionToggle(for: before.states), before: before)
    }

    /// Applies one rating to several photos as a single undoable step.
    private func applyRating(_ rating: Rating, to targets: [Int]) {
        guard let before = Self.decisionBeforeImages(for: targets, in: items) else { return }
        applyRating(rating, before: before)
    }

    /// `before` must have been read in this main-actor turn: its states are
    /// the tallies' starting point and its changes become the Undo step.
    private func applyRating(_ rating: Rating, before: DecisionBeforeImages) {
        // One borrowed value: metadata lives in shared storage, so this never
        // copies or republishes items, and avoids a `@Published` read per file.
        let items = self.items
        pushUndo(.metadata(.decision, before.changes, previousFileID: currentItemID))
        let now = Date()
        // Both files of a pair receive the same decision, so every target
        // ends in this one state.
        let marked: PhotoItemRatingState = switch rating {
        case .yes: .yes
        case .no: .no
        case .undecided: .undecided
        }
        // Ratings live in shared lock-backed storage whose reference identity
        // does not change. Update it first, then publish once so lazy Browser
        // and Grid rows cannot redraw the old snapshot and miss the mutation.
        for (index, previousState) in zip(before.targets, before.states) {
            items[index].setRating(rating, ratedAt: now)
            transitionRatingCount(from: previousState, to: marked)
        }
        if rating != .undecided { userDidMark() }
        publishMetadataMutation(.decision, affectedFileIDs: before.changes.map { $0.previous.fileID },
                                knownDecisions: KnownDecisions(itemIndices: before.targets, state: marked),
                                keepsDecisionFilterMembership: keepsDecisionFilterMembership(from: before.states, to: marked))
        scheduleSave()
    }

    /// In-range targets with their complete Undo before-images (primary then
    /// paired file, as `metadataChanges`) and each target's decision state
    /// derived from those same images: one locked read per physical file.
    private struct DecisionBeforeImages {
        let targets: [Int]
        let changes: [MetadataChange]
        let states: [PhotoItemRatingState]
    }

    private static func decisionBeforeImages(for targets: [Int], in items: [PhotoItem]) -> DecisionBeforeImages? {
        let valid = targets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return nil }
        // One slot per photo; pairs grow it. Undo charges the actual capacity.
        var changes: [MetadataChange] = []
        changes.reserveCapacity(valid.count)
        var states: [PhotoItemRatingState] = []
        states.reserveCapacity(valid.count)
        for index in valid {
            let primary = items[index].primaryFile.metadataSnapshot
            let paired = items[index].pairedFile?.metadataSnapshot
            changes.append(MetadataChange(previous: primary))
            if let paired { changes.append(MetadataChange(previous: paired)) }
            states.append(PhotoItemMetadataState(primary: primary, paired: paired).decision)
        }
        return DecisionBeforeImages(targets: valid, changes: changes, states: states)
    }

    /// Complete per-physical-file before-images, primary then paired file.
    private static func metadataChanges(for indices: [Int], in items: [PhotoItem]) -> [MetadataChange] {
        // One slot per photo; pairs grow it. Undo charges the actual capacity.
        var changes: [MetadataChange] = []
        changes.reserveCapacity(indices.count)
        for index in indices {
            changes.append(MetadataChange(previous: items[index].primaryFile.metadataSnapshot))
            if let paired = items[index].pairedFile {
                changes.append(MetadataChange(previous: paired.metadataSnapshot))
            }
        }
        return changes
    }

    private func setRating(_ rating: Rating, atIndex index: Int) {
        guard items.indices.contains(index) else { return }
        let changes = items[index].metadataSnapshots.map {
            MetadataChange(previous: $0)
        }
        pushUndo(.metadata(.decision, changes, previousFileID: currentItemID))
        let previousState = items[index].ratingState
        items[index].setRating(rating, ratedAt: Date())
        if rating != .undecided { userDidMark() }
        let newState = items[index].ratingState
        transitionRatingCount(from: previousState, to: newState)
        publishMetadataMutation(.decision, affectedFileIDs: items[index].individualFiles.map(\.id),
                                keepsDecisionFilterMembership: keepsDecisionFilterMembership(
                                    from: CollectionOfOne(previousState), to: newState))
        scheduleSave()
    }

    /// Applies stars independently of the Yes/No decision. Numeric shortcuts
    /// and the Info panel use this batch-aware entry point and never advance.
    func setStarRating(_ rating: StarRating?) {
        guard canRateSelection else { return }
        flushPendingFilter()
        guard mapAdmitsAction() else { return }
        applyStarRating(rating, to: effectiveSelection.sorted())
    }

    func setStarRating(_ rating: StarRating?, at index: Int) {
        guard canRate, items.indices.contains(index) else { return }
        flushPendingFilter()
        let targets = selectedIndices.count > 1 && selectedIndices.contains(index)
            ? selectedIndices.sorted()
            : [index]
        applyStarRating(rating, to: targets)
    }

    private func applyStarRating(_ rating: StarRating?, to targets: [Int]) {
        let items = self.items
        let valid = targets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let changes = Self.metadataChanges(for: valid, in: items)
        pushUndo(.metadata(.stars, changes, previousFileID: currentItemID))
        let now = Date()
        for index in valid {
            let previousState = items[index].starRatingState
            items[index].setStars(rating, changedAt: now)
            transitionStarCount(from: previousState, to: items[index].starRatingState)
        }
        publishMetadataMutation(.stars, affectedFileIDs: changes.map { $0.previous.fileID })
        scheduleSave()
    }

    /// Applies a color label independently of decision and stars.
    func setColorLabel(_ label: PhotoColorLabel?) {
        guard canRateSelection else { return }
        flushPendingFilter()
        guard mapAdmitsAction() else { return }
        applyColorLabel(label, to: effectiveSelection.sorted())
    }

    func setColorLabel(_ label: PhotoColorLabel?, at index: Int) {
        guard canRate, items.indices.contains(index) else { return }
        flushPendingFilter()
        let targets = selectedIndices.count > 1 && selectedIndices.contains(index)
            ? selectedIndices.sorted()
            : [index]
        applyColorLabel(label, to: targets)
    }

    private func applyColorLabel(_ label: PhotoColorLabel?, to targets: [Int]) {
        let items = self.items
        let valid = targets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let changes = Self.metadataChanges(for: valid, in: items)
        pushUndo(.metadata(.color, changes, previousFileID: currentItemID))
        let now = Date()
        for index in valid {
            let previousState = items[index].colorLabelState
            items[index].setColor(label, changedAt: now)
            transitionColorCount(from: previousState, to: items[index].colorLabelState)
        }
        publishMetadataMutation(.color, affectedFileIDs: changes.map { $0.previous.fileID })
        scheduleSave()
    }

    /// Whether clearing every rating is awaiting confirmation in SessionView.
    @Published var isClearAllRatingsConfirmationPresented = false
    /// Items the pending confirmation names; counted once on request.
    private(set) var clearAllRatingsConfirmationCount = 0

    /// Ask before resetting a larger rated set to undecided. Toolbar, menu,
    /// and the bare R shortcut all come through here so the threshold is
    /// consistent: 1–15 ratings clear immediately, while 16+ need approval.
    func requestClearAllRatings() {
        guard !isFileOperationRunning, archiveRatedCount > 0 else { return }
        if archiveRatedCount > 15 {
            clearAllRatingsConfirmationCount = archiveRatedCount
            isClearAllRatingsConfirmationPresented = true
        } else {
            clearAllRatings()
        }
    }

    /// Clear decisions in the current folder scope; one Undo restores the batch.
    func clearAllRatings() {
        guard !isFileOperationRunning else { return }
        isClearAllRatingsConfirmationPresented = false
        let items = self.items
        let scoped = archiveActionIndices.map { items[$0] }
        let changes = scoped.flatMap { item -> [MetadataChange] in
            guard item.hasAnyRating else { return [] }
            return item.metadataSnapshots.compactMap {
                guard $0.rating != .undecided else { return nil }
                return MetadataChange(previous: $0)
            }
        }
        guard !changes.isEmpty else { return }
        pushUndo(.metadata(.decision, changes, previousFileID: currentItemID))
        let now = Date()
        // A deliberate clear is newer review work, including after reopen.
        // Leave already-undecided RAW/JPEG components and their dates alone.
        let isFolderScoped = archiveScopeIndices != nil
        for item in scoped {
            let oldState = isFolderScoped ? item.ratingState : nil
            for file in item.individualFiles where file.rating != .undecided {
                file.setRating(.undecided, ratedAt: now)
            }
            if let oldState { transitionRatingCount(from: oldState, to: item.ratingState) }
        }
        if !isFolderScoped {
            ratingTally = (0, 0, items.count)
            mixedRatingCount = 0
        }
        publishMetadataMutation(.decision, affectedFileIDs: changes.map { $0.previous.fileID })
        scheduleSave()
    }

    /// Whether clearing stars and color labels is awaiting confirmation.
    @Published var isClearStarsAndLabelsConfirmationPresented = false
    /// Items the pending confirmation names; counted once on request.
    private(set) var clearStarsAndLabelsConfirmationCount = 0

    /// Constant-time enablement: global tallies for All Media, the scoped
    /// set otherwise. Menus and the palette read it on every publication.
    var canClearArchiveStarsAndLabels: Bool {
        _ = reviewStateRevision
        guard !isFileOperationRunning else { return false }
        if archiveScopeIndices != nil { return archiveScopeStarsOrLabelCount > 0 }
        return unratedStarCount < items.count || noColorCount < items.count
    }

    /// Same scope and confirmation rule as Clear All Decisions: up to 15
    /// items clear at once, more ask first. Counts only on request.
    func requestClearStarsAndLabels() {
        guard canClearArchiveStarsAndLabels else { return }
        let count = archiveScopeIndices != nil
            ? archiveScopeStarsOrLabelCount
            : items.reduce(0) { $0 + ($1.hasStarsOrColorLabel ? 1 : 0) }
        if count > 15 {
            clearStarsAndLabelsConfirmationCount = count
            isClearStarsAndLabelsConfirmationPresented = true
        } else {
            clearStarsAndLabels()
        }
    }

    /// Clear stars and color labels in the current folder scope, keeping
    /// decisions and their dates. One Undo restores both fields and dates.
    func clearStarsAndLabels() {
        guard !isFileOperationRunning else { return }
        isClearStarsAndLabelsConfirmationPresented = false
        let items = self.items
        var changes: [MetadataChange] = []
        var affected: [Int] = []
        for index in archiveActionIndices where items[index].hasStarsOrColorLabel {
            affected.append(index)
            for snapshot in items[index].metadataSnapshots
                where snapshot.starRating != nil || snapshot.colorLabel != nil {
                changes.append(MetadataChange(previous: snapshot))
            }
        }
        guard !changes.isEmpty else { return }
        pushUndo(.metadata(.starsAndColor, changes, previousFileID: currentItemID))
        let now = Date()
        for index in affected {
            let oldStars = items[index].starRatingState, oldColor = items[index].colorLabelState
            // Stamp only fields that had a value; empty fields keep their dates.
            for file in items[index].individualFiles {
                if file.starRating != nil { file.setStars(nil, changedAt: now) }
                if file.colorLabel != nil { file.setColor(nil, changedAt: now) }
            }
            transitionStarCount(from: oldStars, to: items[index].starRatingState)
            transitionColorCount(from: oldColor, to: items[index].colorLabelState)
        }
        publishMetadataMutation(.starsAndColor, affectedFileIDs: changes.map { $0.previous.fileID })
        scheduleSave()
    }

    private func transitionRatingCount(
        from old: PhotoItemRatingState,
        to new: PhotoItemRatingState
    ) {
        guard old != new else { return }
        switch old {
        case .yes: ratingTally.yes -= 1
        case .no: ratingTally.no -= 1
        case .undecided: ratingTally.undecided -= 1
        case .mixed:
            ratingTally.undecided -= 1
            mixedRatingCount -= 1
        }
        switch new {
        case .yes: ratingTally.yes += 1
        case .no: ratingTally.no += 1
        case .undecided: ratingTally.undecided += 1
        case .mixed:
            ratingTally.undecided += 1
            mixedRatingCount += 1
        }
    }

    private func transitionStarCount(
        from old: PhotoItemStarRatingState,
        to new: PhotoItemStarRatingState
    ) {
        guard old != new else { return }
        adjustStarCount(for: old, by: -1)
        adjustStarCount(for: new, by: 1)
    }

    private func adjustStarCount(for state: PhotoItemStarRatingState, by amount: Int) {
        switch state {
        case .unrated: unratedStarCountStorage += amount
        case .stars(let rating): starTally[rating, default: 0] += amount
        case .mixed: mixedStarCountStorage += amount
        }
    }

    private func transitionColorCount(
        from old: PhotoItemColorLabelState,
        to new: PhotoItemColorLabelState
    ) {
        guard old != new else { return }
        adjustColorCount(for: old, by: -1)
        adjustColorCount(for: new, by: 1)
    }

    private func adjustColorCount(for state: PhotoItemColorLabelState, by amount: Int) {
        switch state {
        case .none: noColorCountStorage += amount
        case .label(let label): colorTally[label, default: 0] += amount
        case .mixed: mixedColorCountStorage += amount
        }
    }

    /// Whether ⌘Z has anything to undo — drives the toolbar button's state.
    /// (Not @Published, but every undo-stack change happens alongside a mark or
    /// a published mutation, so views re-evaluate it at the right moments.)
    var canUndo: Bool {
        _ = reviewStateRevision
        return hasUndoStep
    }

    private var hasUndoStep: Bool {
        guard !isFileOperationRunning,
              let step = undoStack.last else { return false }
        if case .cleanUp = step {
            return !recoveryNeedsAttention
        }
        if case .organization = step {
            return !recoveryNeedsAttention
        }
        return true
    }

    private func pushUndo(_ step: UndoStep) {
        undoStack.append(step)
        if undoStack.count > Self.undoStepLimit { undoStack.removeFirst() }
        // Evict the oldest metadata steps first, keeping metadata history a
        // contiguous newest suffix. The newest step always survives, and file
        // operation steps (Clean Up, Organize, Rename) keep only the step limit.
        var retained = undoStack.reduce(0) { $0 + Self.retainedUndoBytes($1) }
        while retained > undoMetadataByteBudget,
              let oldest = undoStack.indices.dropLast().first(where: {
                  if case .metadata = undoStack[$0] { return true }
                  return false
              }) {
            retained -= Self.retainedUndoBytes(undoStack.remove(at: oldest))
        }
    }

    private static func retainedUndoBytes(_ step: UndoStep) -> Int {
        guard case .metadata(_, let changes, _) = step else { return 0 }
        return changes.capacity * MemoryLayout<MetadataChange>.stride
    }

    func undo() {
        guard canUndo, let step = undoStack.last else { return }
        // Inspect before popping: unresolved recovery blocks only a Clean Up
        // restore. The step must remain available for a later retry, while a
        // newer rating step above it can still be undone immediately.
        if case .cleanUp = step, recoveryNeedsAttention { return }
        if case .organization = step, recoveryNeedsAttention { return }
        _ = undoStack.popLast()
        // Undo moves the session back in time; a live selection would no
        // longer mean what the user built it for.
        setSelectionIndices([])
        switch step {
        case .metadata(let dimension, let changes, let previousFileID):
            let items = self.items
            let indexedChanges: [(index: Int, change: MetadataChange)] =
                changes.compactMap { change in
                    guard let index = itemIndexByFileID[change.previous.fileID],
                          items.indices.contains(index) else { return nil }
                    return (index: index, change: change)
                }
            // Distinct items in first-change order, with their states before
            // this Undo. Dense marks avoid three hashed maps per batch file.
            var isAffected = [Bool](repeating: false, count: items.count)
            var affected: [(index: Int, decision: PhotoItemRatingState,
                            stars: PhotoItemStarRatingState, color: PhotoItemColorLabelState)] = []
            for (index, _) in indexedChanges where !isAffected[index] {
                isAffected[index] = true
                let state = items[index].metadataState
                affected.append((index, state.decision, state.stars, state.color))
            }
            for (index, change) in indexedChanges {
                switch dimension {
                case .decision: items[index].restoreRating(change.previous)
                case .stars: items[index].restoreStars(change.previous)
                case .color: items[index].restoreColor(change.previous)
                case .starsAndColor:
                    items[index].restoreStars(change.previous)
                    items[index].restoreColor(change.previous)
                case .all: items[index].restoreMetadata(change.previous)
                }
            }
            // Each item's decision as just read back; the counts below reuse it.
            var restoredDecisions: [PhotoItemRatingState] = []
            if dimension == .decision || dimension == .all {
                restoredDecisions.reserveCapacity(affected.count)
            }
            for previous in affected {
                let index = previous.index
                switch dimension {
                case .decision:
                    let restored = items[index].ratingState
                    restoredDecisions.append(restored)
                    transitionRatingCount(from: previous.decision, to: restored)
                case .stars:
                    transitionStarCount(from: previous.stars, to: items[index].starRatingState)
                case .color:
                    transitionColorCount(from: previous.color, to: items[index].colorLabelState)
                case .starsAndColor:
                    transitionStarCount(from: previous.stars, to: items[index].starRatingState)
                    transitionColorCount(from: previous.color, to: items[index].colorLabelState)
                case .all:
                    let state = items[index].metadataState
                    restoredDecisions.append(state.decision)
                    transitionRatingCount(from: previous.decision, to: state.decision)
                    transitionStarCount(from: previous.stars, to: state.stars)
                    transitionColorCount(from: previous.color, to: state.color)
                }
            }
            restoreCurrentFile(
                fileID: previousFileID,
                fallbackIndex: currentIndex
            )
            if !indexedChanges.isEmpty {
                let changedIDs = indexedChanges.map { $0.change.previous.fileID }
                for id in changedIDs {
                    // Only files with recovery history need the untouched check.
                    guard let records = sessionRecoveryRecordIndicesByFileID[id],
                          let file = sessionFile(forID: id),
                          SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) else { continue }
                    // Undo intentionally returned this file to an empty current
                    // decision. Retain older decisions as history, rather than
                    // letting a pending check reverse the user's Undo.
                    for index in records
                        where sessionRecoveryEntries[index].resolvedFileID == nil {
                        objectWillChange.send()
                        sessionRecoveryEntryStorage[index].resolvedFileID = id
                        sessionRecoveryConfirmations.remove(sessionRecoveryEntries[index].id)
                    }
                }
                publishMetadataMutation(
                    dimension, affectedFileIDs: changedIDs,
                    knownDecisions: restoredDecisions.isEmpty || undoRereadsDecisions ? nil
                        : KnownDecisions(itemIndices: affected.map(\.index), states: restoredDecisions))
            } else {
                objectWillChange.send() // None of its files is left, but the step is gone.
            }
            scheduleSave()
        case .cleanUp(
            let removed,
            let previousItemID,
            let previousIndex,
            let pairComponents
        ):
            undoCleanUp(
                removed,
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                pairComponents: pairComponents
            )
        case .organization(let record):
            undoSourceOrganization(record)
        }
    }

    // MARK: - Clean up (move rejected files to the Trash)

    /// Which clean-up action is awaiting the user's confirmation (drives the
    /// confirmation dialog in SessionView; set from the toolbar or menu bar).
    @Published var pendingCleanUp: CleanUpMode?
    /// A problem to report after a clean-up or its undo (some file couldn't
    /// be moved). Nil means the last operation went through completely.
    @Published var cleanUpError: String?
    /// A stale scan is safe to recover through the normal save-then-rescan
    /// path. It never retries the destructive action automatically.
    @Published private(set) var cleanUpStalePhotos: [StaleCleanUpPhoto] = []
    /// Which photos the scoped Clean Up actions consider. Filtered is the safe
    /// default; the direct "Move Selected" action ignores this and always
    /// targets the effective selection.
    @Published var cleanUpScope: CleanUpScope = .filtered
    @Published private(set) var cleanUpProgress: CleanUpProgress? {
        didSet {
            // Clean Up and its undo run as one progress flow each.
            switch (oldValue, cleanUpProgress) {
            case (nil, let progress?):
                beginProgressFlow(.cleanUp, origin: progress.action == .restoring ? .undo : .sheet)
            case (.some, nil):
                endProgressFlow()
            default:
                break
            }
        }
    }
    /// The running job that the glass progress panel reports and that locks
    /// the window (`isProgressFlowLocking`). Its `id`, not any sheet flag,
    /// identifies the job across sheet handoffs.
    @Published private(set) var progressFlow: ProgressFlow?
    /// How long a job runs before its panel shows: a quick job (⌘⌫ on one
    /// photo) never flashes a panel, takes VoiceOver focus or announces.
    var progressPanelMountDelay: Duration = .milliseconds(250)

    @discardableResult
    func beginProgressFlow(_ kind: ProgressFlow.Kind, origin: ProgressFlow.Origin) -> ProgressFlow {
        let flow = ProgressFlow(kind: kind, origin: origin)
        progressFlow = flow
        return flow
    }

    func endProgressFlow() {
        progressFlow = nil
    }

    /// The photos a scoped clean-up would consider. The direct selection
    /// action bypasses this property in `cleanUpTargets`.
    private var cleanUpCandidates: [Int] {
        cleanUpScope.candidateIndices(
            all: cleanUpScope == .all ? archiveActionIndices : [],
            filtered: visibleIndices,
            selected: effectiveSelection
        )
    }

    /// Menu-only facts: one byte per displayed item. Pair bits refer to the
    /// physical member's own displayed index; Mixed has neither decision bit.
    /// Never use these facts to construct an operation or confirmation snapshot.
    private enum CleanUpFact {
        static let no: UInt8 = 1
        static let notYes: UInt8 = 2
        static let jpeg: UInt8 = 4
        static let raw: UInt8 = 8

        static func decision(_ state: PhotoItemRatingState) -> UInt8 {
            switch state {
            case .no: return no | notYes
            case .undecided: return notYes
            case .yes, .mixed: return 0
            }
        }
    }

    private struct CleanUpAvailability: Equatable {
        var no = 0
        var notYes = 0
        var jpeg = 0
        var raw = 0

        mutating func add(_ facts: UInt8, by delta: Int = 1) {
            if facts & CleanUpFact.no != 0 { no += delta }
            if facts & CleanUpFact.notYes != 0 { notYes += delta }
            if facts & CleanUpFact.jpeg != 0 { jpeg += delta }
            if facts & CleanUpFact.raw != 0 { raw += delta }
        }

        func contains(_ mode: CleanUpMode) -> Bool {
            switch mode {
            case .trashNo: return no > 0
            case .keepOnlyYes: return notYes > 0
            case .pairedJPEGs: return jpeg > 0
            case .pairedRAWs: return raw > 0
            case .selection: return false // Independent of the action scope.
            }
        }
    }

    private var cleanUpFacts: [UInt8] = []
    private var archiveCleanUpAvailability = CleanUpAvailability()
    private var filteredCleanUpAvailability = CleanUpAvailability()
    private var selectedCleanUpAvailability = CleanUpAvailability()
    private var cleanUpArchiveMembership: [Bool]?

    private func resetCleanUpAvailability() {
        cleanUpFacts = []
        archiveCleanUpAvailability = CleanUpAvailability()
        filteredCleanUpAvailability = CleanUpAvailability()
        selectedCleanUpAvailability = CleanUpAvailability()
        cleanUpArchiveMembership = nil
    }

    /// Structural boundary, after pairing and the physical-file map are ready.
    private func rebuildCleanUpAvailability() {
        cleanUpFacts = items.map { CleanUpFact.decision($0.ratingState) }
        for pair in pairMemberCleanUpPairs {
            if let index = itemIndexByFileID[pair.jpeg.id] { cleanUpFacts[index] |= CleanUpFact.jpeg }
            if let index = itemIndexByFileID[pair.raw.id] { cleanUpFacts[index] |= CleanUpFact.raw }
        }
        rebuildArchiveCleanUpAvailability()
        rebuildFilteredCleanUpAvailability()
        rebuildSelectedCleanUpAvailability()
    }

    private func rebuildArchiveCleanUpAvailability() {
        cleanUpArchiveMembership = archiveScopeIndices.map { scope in
            var isMember = [Bool](repeating: false, count: items.count)
            for index in scope where isMember.indices.contains(index) { isMember[index] = true }
            return isMember
        }
        archiveCleanUpAvailability = CleanUpAvailability()
        if let scope = archiveScopeIndices {
            for index in scope where cleanUpFacts.indices.contains(index) {
                archiveCleanUpAvailability.add(cleanUpFacts[index])
            }
        } else {
            for facts in cleanUpFacts { archiveCleanUpAvailability.add(facts) }
        }
    }

    private func rebuildFilteredCleanUpAvailability() {
        filteredCleanUpAvailability = CleanUpAvailability()
        for index in visibleIndices where cleanUpFacts.indices.contains(index) {
            filteredCleanUpAvailability.add(cleanUpFacts[index])
        }
    }

    private func rebuildSelectedCleanUpAvailability() {
        selectedCleanUpAvailability = CleanUpAvailability()
        for index in effectiveSelection where cleanUpFacts.indices.contains(index) {
            selectedCleanUpAvailability.add(cleanUpFacts[index])
        }
    }

    /// Ratings live in physical-file metadata, outside contentRevision/items'
    /// didSet. Every published decision mutation (including recovery and Undo)
    /// updates only its displayed indices and the scopes containing them.
    private func updateCleanUpAvailability(affectedFileIDs: [String]) {
        let selection = effectiveSelection
        for index in Set(affectedFileIDs.compactMap { itemIndexByFileID[$0] })
            where cleanUpFacts.indices.contains(index) {
            setCleanUpDecision(CleanUpFact.decision(items[index].ratingState), at: index, selection: selection)
        }
    }

    /// Distinct displayed items with their known current decisions.
    private func updateCleanUpAvailability(_ known: KnownDecisions) {
        let selection = effectiveSelection
        for (position, index) in known.itemIndices.enumerated() where cleanUpFacts.indices.contains(index) {
            setCleanUpDecision(CleanUpFact.decision(known.state(at: position)), at: index, selection: selection)
        }
    }

    private func setCleanUpDecision(_ decision: UInt8, at index: Int, selection: Set<Int>) {
        let old = cleanUpFacts[index]
        let new = (old & (CleanUpFact.jpeg | CleanUpFact.raw)) | decision
        guard old != new else { return }
        cleanUpFacts[index] = new
        if cleanUpArchiveMembership?[index] ?? true {
            archiveCleanUpAvailability.add(old, by: -1)
            archiveCleanUpAvailability.add(new)
        }
        if preparedIndex.location(forItemIndex: index) != nil {
            filteredCleanUpAvailability.add(old, by: -1)
            filteredCleanUpAvailability.add(new)
        }
        if selection.contains(index) {
            selectedCleanUpAvailability.add(old, by: -1)
            selectedCleanUpAvailability.add(new)
        }
    }

    /// Live candidate totals shown beside the three inline scope choices.
    func cleanUpScopeCount(for scope: CleanUpScope) -> Int {
        switch scope {
        case .all: return archiveScopeCount
        case .filtered: return visibleIndices.count
        case .selected: return effectiveSelection.count
        }
    }

    /// Exactly which photos a clean-up mode would remove.
    func cleanUpTargets(for mode: CleanUpMode) -> [Int] {
        switch mode {
        case .selection:
            return effectiveSelection.sorted()
        case .trashNo:
            return cleanUpCandidates.filter { items[$0].rating == .no }
        case .keepOnlyYes:
            return cleanUpCandidates.filter {
                !items[$0].hasMixedRatings && items[$0].rating != .yes
            }
        case .pairedJPEGs, .pairedRAWs:
            return []
        }
    }

    /// Trash Paired JPEGs/RAWs name JPEG in their commands and dialogs, so
    /// they act only on pairs whose companion is a JPEG. HEIF and JPEG XL
    /// companions stay paired for review and are never their target.
    private var pairMemberCleanUpPairs: [(raw: PhotoFile, jpeg: PhotoFile)] {
        rawJPEGPairs.filter { FolderScanner.rawCompanionTier($0.jpeg.url.pathExtension) == 0 }
    }

    /// One single-file worker snapshot per qualifying pair. Pair discovery is
    /// independent of whether the review UI currently shows both files as one
    /// item or separately; scope membership follows the member being removed.
    private func pairComponentCleanUpTargets(
        for mode: CleanUpMode
    ) -> [CleanUpPhotoSnapshot] {
        guard mode == .pairedJPEGs || mode == .pairedRAWs else { return [] }
        let candidateIndices = Set(cleanUpCandidates)
        return pairMemberCleanUpPairs.compactMap { pair in
            let target = mode == .pairedJPEGs ? pair.jpeg : pair.raw
            guard let index = itemIndexByFileID[target.id],
                  candidateIndices.contains(index)
            else { return nil }
            return CleanUpPhotoSnapshot(
                index: index,
                item: PhotoItem(primaryFile: target),
                validationFiles: [pair.raw, pair.jpeg]
            )
        }
    }

    private func cleanUpSnapshots(for mode: CleanUpMode) -> [CleanUpPhotoSnapshot] {
        switch mode {
        case .pairedJPEGs, .pairedRAWs:
            return pairComponentCleanUpTargets(for: mode)
        case .selection, .trashNo, .keepOnlyYes:
            return cleanUpTargets(for: mode).compactMap { index in
                items.indices.contains(index)
                    ? CleanUpPhotoSnapshot(index: index, item: items[index])
                    : nil
            }
        }
    }

    /// Constant-time menu availability. Structural, visibility, archive and
    /// selection boundaries rebuild their counters; decisions update them in
    /// place. Confirmation and execution always resolve fresh physical targets.
    func hasCleanUpTargets(for mode: CleanUpMode) -> Bool {
        _ = reviewStateRevision
        if viewMode == .map, takesSelection(mode), !mapHasTarget { return false }
        if mode == .selection { return !effectiveSelection.isEmpty }
        switch cleanUpScope {
        case .all: return archiveCleanUpAvailability.contains(mode)
        case .filtered: return filteredCleanUpAvailability.contains(mode)
        case .selected: return !effectiveSelection.isEmpty && selectedCleanUpAvailability.contains(mode)
        }
    }

    /// Aimed at the current photo or the selection, not at the whole list.
    private func takesSelection(_ mode: CleanUpMode) -> Bool { mode == .selection || cleanUpScope == .selected }

    /// How many photos (and actual files, counting RAW+JPEG pairs as two)
    /// a clean-up mode would move to the Trash, respecting the chosen scope.
    /// Only needed once, when the confirmation dialog opens.
    func cleanUpCounts(for mode: CleanUpMode) -> (photos: Int, files: Int, bytes: Int64) {
        _ = reviewStateRevision
        if mode == .pairedJPEGs || mode == .pairedRAWs {
            let targets = pairComponentCleanUpTargets(for: mode)
            return (
                targets.count,
                targets.count,
                targets.reduce(0) { $0 + $1.item.fileSize }
            )
        }
        let doomed = cleanUpTargets(for: mode).map { items[$0] }
        return (
            doomed.count,
            doomed.reduce(0) { $0 + $1.allURLs.count },
            doomed.reduce(0) { $0 + $1.totalFileSize }
        )
    }

    /// Menu label for trashing the selection, with a live count. Lives on the
    /// store so the toolbar menu and the File menu share one source of truth.
    var selectionCleanUpTitle: String {
        let count = effectiveSelection.count
        return count > 1 ? L10n.plural("Trash %lld Selected…", count) : L10n.text("Trash Selected…")
    }

    func presentExport(keepersOnly: Bool = false) {
        guard canExport else { return }
        dismissStatusNotice()
        exportKeepersRequested = keepersOnly
        exportFlow = ExportFlowOwner(store: self)
        isExportPresented = true
    }

    /// Ends the Export flow: its workers stop, destination access is
    /// released and a standalone XMP result is cleared. The App Store
    /// prompt gets its chance here, not at Quit.
    func endExportFlow() {
        guard let flow = exportFlow else { return }
        flow.end()
        resetXMPPublication()
        exportFlow = nil
        isExportResultPending = false
        exportPanelForwarding = nil
        #if APP_STORE
        appStoreReviewPrompt.jobDidSettle(store: self)
        #endif
    }

    /// Files (or sidecars) start to change: the Export sheet hands its flow
    /// to the panel. Without a sheet (tests) the job still runs on it.
    func beginExportJob(_ kind: ProgressFlow.Kind, owner: ExportFlowOwner?) {
        guard exportJobFlow == nil else { return }
        if let owner {
            owner.isHandedOff = true
            if kind == .xmp { owner.mode = .metadataXMP }
            exportFlow = owner
            exportPanelForwarding = owner.objectWillChange.sink { [relay = exportPanelRelay] _ in
                MainActor.assumeIsolated { relay.objectWillChange.send() }
            }
        }
        exportJobFlow = beginProgressFlow(kind, origin: .sheet)
        isExportPresented = false
    }

    private func endExportJobFlow() {
        if exportJobFlow != nil { endProgressFlow() }
        exportJobFlow = nil
    }

    /// The Export sheet's dismissal callback, the flow's one owner: a sheet
    /// the photographer closed (Cancel, Done) ends the flow; one closed to
    /// hand its job to the panel doesn't.
    func exportSheetDidDismiss() {
        guard !isExportPresented, exportFlow?.isHandedOff == false else { return }
        endExportFlow()
    }

    /// The result sheet can open: the job ended, and recovery and its alert
    /// are done.
    var isExportResultPresentable: Bool {
        isExportResultPending && !isRecoveringInterruptedOperations && !operationRecoveryReportRequiresAcknowledgement
    }

    /// Reopens Export on its result once the window has no sheet; the lock
    /// holds until it attaches (`followUpSheetDidAttach`).
    func presentPendingExportResult() {
        guard isExportResultPresentable, !isExportPresented, let flow = exportFlow else { return }
        flow.isHandedOff = false
        flow.showsHandedOffResult = true
        // Recovery has finished by now; the result says what it did.
        if case .finished(let outcome) = flow.exporter.state, outcome.recoveryRequired {
            flow.recoveryDisposition = recoveryNeedsAttention ? .needsAttention : .finished
        }
        isExportPresented = true
    }

    /// A handed-off job ended: a clean result reports in the status panel,
    /// anything else reopens the sheet.
    private func finishHandedOffExportJob(notice: SessionStatusNotice?) {
        endExportJobFlow()
        guard let notice else {
            isExportResultPending = true
            return
        }
        publishStatusNotice(notice)
        endExportFlow()
    }

    /// Export's finished step. A clean Copy or Move reports in the status
    /// panel. A handed-off job with problems reopens the sheet on its
    /// result; a sheet still showing (no handoff) keeps it.
    func presentExportCompletion(_ outcome: ExportManager.Outcome, owner: ExportFlowOwner? = nil) {
        let notice = ExportCompletionNotice(outcome: outcome).map(SessionStatusNotice.export)
        recordFinishedJob(.export(outcome))
        if owner?.isHandedOff == true {
            finishHandedOffExportJob(notice: notice)
            return
        }
        guard isExportPresented, let notice else { return }
        isExportPresented = false
        publishStatusNotice(notice)
    }

    /// Counts a finished job toward the Store build's rating request and the
    /// first-job usage count; call before the job publishes its result.
    func recordFinishedJob(_ job: ReviewPromptJob) {
        if job.counts { usageCounts.recordFirst(\.firstFinish) }
        #if APP_STORE
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            appStoreReviewPrompt.recordCompletion(job, version: version)
        }
        #endif
    }

    /// Shows the notice as soon as its operation's sheet flag clears,
    /// whether or not a native sheet ever attached. RootView's
    /// `StatusNoticeHosting` speaks it once that window has no sheet.
    private func publishStatusNotice(_ notice: SessionStatusNotice) {
        statusNotice = notice
        statusNoticeFolder = sourceFolder?.standardizedFileURL
    }

    /// Closes the letter, or leaves an unopened one for a later launch.
    func postponeSupportLetter() {
        if supportLetter != nil { supportLetter = nil }
        supportAsks.postponeLetter()
    }

    /// Welcome with nothing to report or ask: the only place Alex's letter
    /// opens, so it never shares the window with a result or a problem.
    var isWelcomeQuiet: Bool {
        guard case .welcome = phase else { return false }
        return statusNotice == nil && scanError == nil && persistenceWarning == nil
            && cameraOpening.notice == nil && pinnedFolders.statusMessage == nil
            && nestedSessionMergeNotice == nil && operationRecoveryReport == nil
            && !recoveryNeedsAttention && !isRecoveringInterruptedOperations
            && !isFileOperationRunning && !isXMPPublicationRunning && !isProgressFlowLocking
            && !isSessionCommandPresentationActive
    }

    /// A Yes or No the photographer applied: today counts as a sorting day.
    private func userDidMark() {
        usageCounts.recordUserMark()
        supportAsks.recordSorting()
    }

    /// Once per launch from the app delegate, before any folder opens:
    /// classifies the install for usage counts, sends anything pending and
    /// picks the support letter, if one is due.
    /// A background smoke launch (`LOUPPE_BACKGROUND_LAUNCH=1`, which
    /// `verify.sh` runs against the real preferences) prepares nothing, so
    /// it never classifies the install or records a Yes or No as a mark.
    func prepareUserAsksForLaunch(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = .now
    ) {
        guard !supportAsks.isActive, !LouppeLaunchEnvironment.isBackgroundLaunch(in: environment) else { return }
        ReviewPromptHistory.dateRequestWithoutDate(in: reviewDefaults, now: now)
        usageCounts.prepareForLaunch {
            UsageCountsInstallSignals.isExistingInstall(defaults: reviewDefaults)
        }
        supportAsks.activate(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            isExistingInstall: usageCounts.state.isExistingInstall == true,
            lastRatingRequest: reviewDefaults.object(forKey: ReviewPromptHistory.lastRequestDateKey) as? Date)
    }

    /// Speaks the current notice once. A Rename or Organize reminder is
    /// spoken only while its Undo is available, as it is shown.
    func announceStatusNoticeIfNeeded() {
        guard let notice = statusNotice, announcedStatusNoticeID != notice.id else { return }
        announcedStatusNoticeID = notice.id
        switch notice {
        case .export(let export):
            announce(export.announcement)
        case .sourceOperation(let source):
            announce(source.announcement(includingReminder: isNextUndo(of: source)))
        case .countReport(let report):
            announce(report.announcement)
        }
    }

    func dismissStatusNotice() {
        statusNotice = nil
        statusNoticeFolder = nil
    }

    /// Root's sheets belong to their folder's session: returning to Welcome
    /// (Close, or a refresh that failed, such as a source that is gone) or
    /// opening another folder retires them and their results, and with them
    /// the lock a requested result holds.
    private func retireSessionSheets() {
        supportLetter = nil
        if !isChangingSourceFiles {
            isRenamePresented = false
            isOrganizePresented = false
            sourceOperationProblem = nil
            organizationError = nil
        }
        if exportJobFlow == nil {
            isExportPresented = false
            endExportFlow()
        }
        isExportResultPending = false
        if activeFileOperation != .photosOrganization {
            isPhotosOrganizationResultPending = false
            if isPhotosOrganizationPresented { dismissPhotosOrganization() }
        }
    }

    /// A same-folder refresh: SessionView gives way to the scanning view.
    /// A setup sheet closes with it, as when SessionView presented it; a
    /// result that reopened after its job (Export, Add to Album) stays up
    /// through the refresh.
    private func closeSetupSheetsForRefresh() {
        if isExportPresented, exportFlow?.showsHandedOffResult != true {
            isExportPresented = false
        }
        if isPhotosOrganizationPresented, activeFileOperation != .photosOrganization {
            if case .finished = photosOrganizationModel.phase {} else { dismissPhotosOrganization() }
        }
    }

    /// Done on the problem sheet.
    func dismissSourceOperationProblem() {
        guard sourceOperationProblem != nil else { return }
        sourceOperationProblem = nil
        guard !isChangingSourceFiles else { return }
        organizationError = nil
    }

    func revealExportCompletion() {
        guard let notice = exportCompletionNotice else { return }
        NSWorkspace.shared.activateFileViewerSelecting([notice.revealURL])
    }

    /// Computed from the same generation authority used by Close and Quit.
    /// A completed older write must never make a newer decision look saved.
    var sessionSaveStatus: String {
        if isLegacySessionMigrationConfirmationPresented { return L10n.text("Not saved") }
        if persistenceWarning != nil {
            if sessionChangeGeneration == 0 { return L10n.text("Check saving") }
            return currentSessionIsDurable ? L10n.text("Saved · see notice") : L10n.text("Not saved")
        }
        if activePersistenceSaveCount > 0 { return L10n.text("Saving…") }
        if sessionChangeGeneration == 0 { return L10n.text("Saved") }
        return currentSessionIsDurable ? L10n.text("Saved") : L10n.text("Saving…")
    }

    /// Resolve counts only when a confirmation is requested, not per tile.
    func cleanUpDecisionBreakdown(for mode: CleanUpMode) -> (no: Int, undecided: Int) {
        let targets = cleanUpTargets(for: mode)
        return (
            targets.reduce(0) { $0 + (items[$1].rating == .no ? 1 : 0) },
            targets.reduce(0) { $0 + (items[$1].rating == .undecided ? 1 : 0) }
        )
    }

    // MARK: - Command Palette

    /// Opens the searchable action panel only from a settled review session.
    /// `SessionView` owns its ⌘K routing, so this intentionally has no menu
    /// key equivalent that could bypass text-focus and window checks.
    func presentActionPalette() {
        guard case .ready = phase,
              !isFileOperationRunning,
              !isSessionCommandPresentationActive else { return }
        isActionPalettePresented = true
    }

    /// Close without running a palette action (Escape or the system Cancel
    /// command).
    func dismissActionPalette() {
        actionPaletteFollowUp = nil
        isActionPalettePresented = false
    }

    /// Native sheets must finish dismissing before they present a Filter
    /// popover, Export sheet, confirmation, or folder picker. Queue the
    /// existing action for the sheet's `onDismiss` rather than overlap two
    /// modal presentations.
    func dismissActionPalette(then action: @escaping @MainActor () -> Void) {
        guard isActionPalettePresented else { return }
        actionPaletteFollowUp = action
        isActionPalettePresented = false
    }

    func finishActionPaletteDismissal() {
        guard !isActionPalettePresented else { return }
        let action = actionPaletteFollowUp
        actionPaletteFollowUp = nil
        action?()
    }

    /// Flushes a pending search debounce before presenting counts, ensuring
    /// the confirmation describes the exact set that will be moved.
    func requestCleanUp(_ mode: CleanUpMode) {
        guard canCleanUp else { return }
        cleanUpStalePhotos = []
        photosDeletionPlan = nil
        flushPendingFilter()
        guard hasCleanUpTargets(for: mode), !takesSelection(mode) || mapAdmitsAction() else { return }
        if photosBatch != nil { return requestPhotosDeletion(mode) }
        pendingCleanUp = mode
    }

    /// Moves every photo the mode rejects within the chosen scope to the
    /// macOS Trash — never a permanent delete. One ⌘Z brings the whole batch
    /// back. A photo is only removed if *all* its files could be trashed; on a
    /// partial failure its already-trashed files are put back. If that
    /// rollback also fails, the app reports the inconsistent pair explicitly.
    func performCleanUp(_ mode: CleanUpMode) {
        if photosBatch != nil { return performPhotosDeletion(mode) }
        guard !isNewFileOperationBlocked, !isRefreshingCamera else { return }
        flushPendingFilter()
        guard !takesSelection(mode) || mapAdmitsAction() else { return }
        // Resolve targets first — .selection reads the live selection —
        // then drop it: indices are about to shift.
        let snapshots = cleanUpSnapshots(for: mode)
        guard !snapshots.isEmpty else { return }
        let previousIndex = currentIndex
        let previousItemID = currentItemID
        cleanUpGeneration &+= 1
        let generation = cleanUpGeneration
        pendingCleanUp = nil
        setSelectionIndices([])
        videoPlayback.stop()
        activeFileOperation = .cleanUp
        let total = snapshots.reduce(0) { $0 + $1.item.allURLs.count }
        cleanUpProgress = CleanUpProgress(action: .movingToTrash, done: 0, total: total)
        let progressReporter = makeCleanUpProgressReporter(action: .movingToTrash, generation: generation)
        let jpegSurvivorByRawID = Dictionary(
            uniqueKeysWithValues: rawJPEGPairs.map { ($0.raw.id, $0.jpeg) }
        )
        let runOnCamera = cameraCleanUp(snapshots, progress: progressReporter)

#if LOUPPE_TEST_SEAMS
        let makeFileManagerForTesting = makeCleanUpFileManagerForTesting
        let journalDirectoryForTesting = cleanUpJournalDirectoryForTesting
#endif
        Task.detached(priority: .userInitiated) { [weak self] in
#if LOUPPE_TEST_SEAMS
            let result = runOnCamera?() ?? CleanUpWorker.moveToTrash(
                snapshots, journalDirectory: journalDirectoryForTesting,
                fileManager: makeFileManagerForTesting?() ?? FileManager(), progress: progressReporter
            )
#else
            let result = runOnCamera?() ?? CleanUpWorker.moveToTrash(snapshots, progress: progressReporter)
#endif
            var preparedSurvivors: [PhotoItem] = []
            var survivorMetadataError: String?
            if mode == .pairedRAWs {
                let removedRAWIDs = Set(
                    result.succeeded.flatMap {
                        $0.item.individualFiles.map(\.id)
                    }
                )
                let jpegFiles = removedRAWIDs.compactMap {
                    jpegSurvivorByRawID[$0]
                }
                do {
                    let prepared = try FolderScanner.prepareStandaloneFiles(jpegFiles)
                    preparedSurvivors = prepared.map { PhotoItem(primaryFile: $0) }
                } catch {
                    // Keep the old physical-file records as identity-bound
                    // placeholders. Never adopt replacement metadata, and do
                    // not undo or hide RAW moves that already completed.
                    preparedSurvivors = jpegFiles.map { PhotoItem(primaryFile: $0) }
                    survivorMetadataError = error.localizedDescription
                }
            }
            await self?.finishCleanUp(
                result,
                mode: mode,
                preparedSurvivors: preparedSurvivors,
                survivorMetadataError: survivorMetadataError,
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                generation: generation
            )
        }
    }

    private func finishCleanUp(
        _ result: TrashBatchResult,
        mode: CleanUpMode,
        preparedSurvivors: [PhotoItem],
        survivorMetadataError: String?,
        previousItemID: String?,
        previousIndex: Int,
        generation: UInt64
    ) {
        guard generation == cleanUpGeneration, isCleaningUp else { return }
        cameraCleanUpStop = nil
        if result.requiresRecovery {
            activeFileOperation = nil
            cleanUpProgress = nil
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            return
        }
        if !result.stalePhotos.isEmpty {
            activeFileOperation = nil
            cleanUpProgress = nil
            cleanUpStalePhotos = result.stalePhotos
            cleanUpError = Self.cleanUpStaleScanMessage(
                for: result.stalePhotos,
                mode: mode
            )
            return
        }
        let removed = result.succeeded.map {
            RemovedPhoto(index: $0.index, item: $0.item, trashedFiles: $0.files)
        }
        if !removed.isEmpty {
            let isPairComponentCleanUp = mode == .pairedJPEGs
                || mode == .pairedRAWs
            let removedIndices = Set(removed.map(\.index))
            if isPairComponentCleanUp {
                let removedFileIDs = Set(
                    removed.flatMap { $0.item.individualFiles.map(\.id) }
                )
                if let projection = reprojectItems(
                    adding: preparedSurvivors,
                    removingFileIDs: removedFileIDs,
                    loadMissingMetadata: survivorMetadataError == nil
                ) {
                    items = projection.items
                }
            } else {
                items = items.enumerated()
                    .filter { !removedIndices.contains($0.offset) }
                    .map(\.element)
            }
            emptySessionReason = items.isEmpty ? .trashedUndoable : nil
            let removedBefore = isPairComponentCleanUp
                ? 0
                : removed.filter { $0.index < previousIndex }.count
            rebuildDerivedData()
            restoreCurrentItem(
                itemID: previousItemID,
                fallbackIndex: previousIndex - removedBefore
            )
            if camera == nil {
                pushUndo(.cleanUp(
                    removed,
                    previousItemID: previousItemID,
                    previousIndex: previousIndex,
                    pairComponents: isPairComponentCleanUp
                ))
            } else { undoStack.removeAll() } // As after Move: nothing goes back to a camera.
            if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
            markSessionChanged()
            saveSession()
        }
        activeFileOperation = nil
        cleanUpProgress = nil
        cleanUpStalePhotos = []
        if let survivorMetadataError {
            pairingMetadataError = L10n.text("The completed moves to Trash were preserved. ")
                + survivorMetadataError
        }
        if result.failedPhotos > 0 {
            var message: String
            if let problem = result.cameraProblem {
                message = L10n.plural("%lld items stayed on the camera.", result.failedPhotos) + " " + problem
            } else if result.inconsistentPhotos > 0 {
                message = L10n.plural("%lld items couldn't be moved completely. ", result.failedPhotos)
                    + L10n.text("For \(L10n.number(result.inconsistentPhotos)), rollback also failed; check both the source folder and Trash.")
            } else {
                message = L10n.plural("%lld items couldn't be moved to the Trash and stayed in the folder.", result.failedPhotos)
            }
            if result.journalFailure {
                message += L10n.text(" Louppe's file-safety checks stopped the operation before another file was touched.")
            }
            cleanUpError = message
        }
        else if let problem = result.cameraProblem { cleanUpError = problem }
        // Clean Up reports no status panel: its progress has just closed.
        if result.leftPartOfAPhoto { rescan() }
        recordFinishedJob(.cleanUp(result, mode: mode, survivorsFailed: survivorMetadataError != nil))
        #if APP_STORE
        appStoreReviewPrompt.jobDidSettle(store: self)
        #endif
    }

    // MARK: What `SessionStore+PhotosDeletion` changes here

    func beginPhotosDeletion(check: CancelFlag? = nil) {
        photosDeletionCheck = check
        activeFileOperation = .photosDeletion
        beginProgressFlow(.photosDeletion, origin: .sheet)
    }

    func endPhotosDeletion() {
        endProgressFlow()
        photosDeletionCheck = nil
        activeFileOperation = nil
    }

    /// The next Rescan asks Photos again: the pinned list still names deleted items.
    func photosReviewIsOutdated() { photosBatch?.hasDeletedItems = true }

    /// Items that Photos no longer has leave the review, as after a folder's Clean Up. Nothing brings them back
    /// here, so there is no Undo step, and earlier steps that were only about them go too. Their saved decisions
    /// stay: a save only adds, so an item recovered in Photos gets its marks back.
    func removeDeletedPhotos(_ assetIDs: Set<String>) async {
        photosReviewIsOutdated()
        let before = items, sort = sort
        // The gate keeps the items as they are while the new lists are prepared, as opening prepares them.
        let (kept, facets, index) = await Task.detached(priority: .userInitiated) {
            let kept = before.filter { !($0.primaryFile.photosMedia.map { assetIDs.contains($0.assetID) } ?? false) }
            let facets = SessionOpeningFacets(items: kept)
            var index = PreparedSessionIndex()
            index.rebuildItems(kept, sort: sort, subfolderGroupIDs: facets.subfolderGroupIDs)
            return (kept, facets, index)
        }.value
        let previousItemID = currentItemID, previousIndex = currentIndex
        let removedBefore = items.prefix(previousIndex).count { $0.primaryFile.photosMedia.map { assetIDs.contains($0.assetID) } ?? false }
        setSelectionIndices([])
        invalidateDuplicateBurstAnalysis(rebuildLayout: false)
        items = kept
        emptySessionReason = items.isEmpty ? .deletedFromPhotos : nil
        rebuildDerivedData(physicalPairs: [], openingFacets: facets, openingIndex: index, openingSort: sort)
        restoreCurrentItem(itemID: previousItemID, fallbackIndex: previousIndex - removedBefore)
        undoStack.removeAll {
            guard case .metadata(_, let changes, _) = $0 else { return false }
            return !changes.contains { itemIndexByFileID[$0.previous.fileID] != nil }
        }
        if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
        markSessionChanged()
        saveSession()
    }

    /// Rebuilds the current together/separate presentation from physical-file
    /// records after one member of a pair leaves or returns. The scanner's
    /// pairing policy remains the single authority for ambiguity and filename
    /// case handling.
    private func reprojectItems(
        adding addedItems: [PhotoItem],
        removingFileIDs: Set<String> = [],
        loadMissingMetadata: Bool = true
    ) -> FolderScanner.PairingProjection? {
        guard let sourceFolder else { return nil }
        let physicalItems = (items + addedItems).flatMap { item in
            item.individualFiles.compactMap { file in
                removingFileIDs.contains(file.id)
                    ? nil
                    : PhotoItem(primaryFile: file)
            }
        }
        return try? FolderScanner.projectPairingMode(
            rawJPEGPairingMode,
            from: physicalItems,
            root: sourceFolder,
            loadMissingMetadata: loadMissingMetadata
        )
    }

    static func cleanUpStaleScanMessage(
        for stalePhotos: [StaleCleanUpPhoto],
        mode: CleanUpMode = .keepOnlyYes
    ) -> String {
        let count = stalePhotos.count
        let examples = stalePhotos.prefix(3).map { "“\($0.displayName)”" }
        let names: String
        switch examples.count {
        case 0:
            names = ""
        case 1:
            names = " (\(examples[0]))"
        case 2:
            names = L10n.text(" (\(examples[0]) and \(examples[1]))")
        default:
            names = L10n.text(" (including \(examples.joined(separator: ", ")))")
        }
        let action: String
        switch mode {
        case .selection: action = L10n.text("Trash Selected")
        case .trashNo: action = L10n.text("Trash No")
        case .keepOnlyYes: action = L10n.text("Trash No + Unmarked")
        case .pairedJPEGs: action = L10n.text("Trash Paired JPEGs")
        case .pairedRAWs: action = L10n.text("Trash Paired RAWs")
        }
        return L10n.plural("%lld items changed after this folder was scanned%@. ", count, arguments: [names])
            + L10n.text("No files were moved. Use Rescan Folder, then choose \(action) and confirm the updated count.")
    }

    /// Dismisses the stale-scan notice and uses the existing save-first
    /// rescan. The photographer must explicitly start Clean Up again later.
    func rescanAfterCleanUpStaleScan() {
        dismissCleanUpError()
        rescan()
    }

    func dismissCleanUpError() {
        cleanUpError = nil
        cleanUpStalePhotos = []
    }

    /// Brings a cleaned-up batch back: moves each file out of the Trash and
    /// reinserts the photos at their original positions (ascending index
    /// order, so every photo lands exactly where it was).
    private func undoCleanUp(
        _ removed: [RemovedPhoto],
        previousItemID: String?,
        previousIndex: Int,
        pairComponents: Bool
    ) {
        guard !isNewFileOperationBlocked else { return }
        let snapshots = removed.map {
            TrashedPhotoSnapshot(index: $0.index, item: $0.item, files: $0.trashedFiles)
        }
        cleanUpGeneration &+= 1
        let generation = cleanUpGeneration
        videoPlayback.stop()
        activeFileOperation = .cleanUp
        let total = snapshots.reduce(0) { $0 + $1.files.count }
        cleanUpProgress = CleanUpProgress(action: .restoring, done: 0, total: total)
        let progressReporter = makeCleanUpProgressReporter(action: .restoring, generation: generation)

#if LOUPPE_TEST_SEAMS
        let journalDirectoryForTesting = cleanUpJournalDirectoryForTesting
#endif
        Task.detached(priority: .userInitiated) { [weak self] in
#if LOUPPE_TEST_SEAMS
            let result = CleanUpWorker.restore(
                snapshots, journalDirectory: journalDirectoryForTesting, progress: progressReporter
            )
#else
            let result = CleanUpWorker.restore(snapshots, progress: progressReporter)
#endif
            await self?.finishUndoCleanUp(
                result,
                allRemovedIndices: Set(removed.map(\.index)),
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                pairComponents: pairComponents,
                generation: generation
            )
        }
    }

    private func makeCleanUpProgressReporter(
        action: CleanUpProgress.Action,
        generation: UInt64
    ) -> CleanUpWorker.Progress {
        { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, self.cleanUpGeneration == generation, self.isCleaningUp else { return }
                self.cleanUpProgress = CleanUpProgress(action: action, done: done, total: total)
            }
        }
    }

    private func finishUndoCleanUp(
        _ result: RestoreBatchResult,
        allRemovedIndices: Set<Int>,
        previousItemID: String?,
        previousIndex: Int,
        pairComponents: Bool,
        generation: UInt64
    ) {
        guard generation == cleanUpGeneration, isCleaningUp else { return }
        if result.requiresRecovery {
            activeFileOperation = nil
            cleanUpProgress = nil
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            return
        }
        if pairComponents,
           let projection = reprojectItems(
               adding: result.restored.map(\.item)
           ) {
            items = projection.items
        } else {
            items = CleanUpWorker.mergeRestoredItems(
                survivors: items,
                allRemovedIndices: allRemovedIndices,
                restored: result.restored
            )
        }
        emptySessionReason = items.isEmpty
            ? .unavailableAfterFailedRestore
            : nil
        if result.lostPhotos > 0 {
            // Some photos are gone for good (Trash emptied?). Older undo steps'
            // indices no longer line up with `items`, so drop them rather than
            // risk restoring a rating onto the wrong photo.
            undoStack.removeAll()
            cleanUpError = L10n.plural("%lld items couldn't be restored from the Trash — they may have been deleted there.", result.lostPhotos)
            if result.inconsistentPhotos > 0 {
                cleanUpError? += L10n.text(" For \(L10n.number(result.inconsistentPhotos)), rollback also failed; check both the source folder and Trash.")
            }
            if result.journalFailure {
                cleanUpError? += L10n.text(" Louppe's file-safety checks stopped the operation before another file was touched.")
            }
        }
        rebuildDerivedData()
        restoreCurrentItem(
            itemID: previousItemID,
            fallbackIndex: previousIndex
        )
        if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
        markSessionChanged()
        saveSession()
        activeFileOperation = nil
        cleanUpProgress = nil
    }

    // MARK: - Apple Photos album organization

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
        photosOrganizationModel.hierarchy = []
        photosOrganizationModel.choices = .empty
        photosOrganizationModel.hierarchyError = nil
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
                self.photosOrganizationModel.hierarchy = hierarchy
                self.photosOrganizationModel.choices = choices
                self.photosOrganizationModel.canCreateTopLevelAlbum = true
                self.photosOrganizationModel.hierarchyError = nil
            } catch {
                guard !Task.isCancelled, self.photosOrganizationGeneration == generation,
                      self.isPhotosOrganizationPresented, self.photosOrganizationContextIsCurrent(context) else { return }
                self.photosOrganizationModel.hierarchy = []
                self.photosOrganizationModel.choices = .empty
                self.photosOrganizationModel.canCreateTopLevelAlbum = false
                self.photosOrganizationModel.hierarchyError = PhotosOrganizationPresentation.error(error)
            }
            self.photosOrganizationModel.phase = .choosing
            self.photosOrganizationLoadTask = nil
        }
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
        // PhotoKit's current transaction and fresh verification must finish before
        // releasing the shared operation gate. Never cancel its callback lifetime.
        guard let cancellation = photosOrganizationCancellation, !isPhotosOrganizationCancelling else { return }
        isPhotosOrganizationCancelling = true
        cancellation.set()
    }

    /// Reopens the album sheet on its result once the window has no sheet.
    /// The pending flag, and the lock with it, stays until the sheet
    /// attaches (`followUpSheetDidAttach`).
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
        guard canAddToPhotosAlbum, let context = photosOrganizationContext,
              photosOrganizationContextIsCurrent(context),
              case .choosing = photosOrganizationModel.phase else {
            photosOrganizationModel.phase = .finished(PhotosOrganizationPresentation.failure(
                requested: count, message: L10n.text("The Photos review changed. Close this window and choose the items again.")))
            return
        }
        let indices = context.indices(for: draft.scope)
        guard !indices.isEmpty, indices.count == count else {
            photosOrganizationModel.phase = .finished(PhotosOrganizationPresentation.failure(
                requested: count, message: L10n.text("No items in this scope.")))
            return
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
        // The review stays up, its buttons disabled, while decisions save and
        // the selection is checked; PhotoKit work then moves to the panel.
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
                self.photosOrganizationModel.phase = .finished(PhotosOrganizationPresentation.failure(
                    requested: count, message: self.persistenceWarning
                        ?? L10n.text("Your latest ratings are not saved. Retry before closing Louppe.")))
                return
            }
            guard self.photosOrganizationContextIsCurrent(context) else {
                self.photosOrganizationModel.phase = .finished(PhotosOrganizationPresentation.failure(
                    requested: count, message: L10n.text("The Photos review changed. Close this window and choose the items again.")))
                return
            }
            // Full-library ID validation remains off the main actor. No images,
            // original resources or filenames are requested for organization.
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
                self.photosOrganizationModel.phase = .finished(PhotosOrganizationPresentation.failure(
                    requested: count, message: L10n.text("The Photos selection could not be validated.")))
                return
            }
            guard self.photosOrganizationGeneration == generation, self.isPhotosOrganizationPresented else { return }
            // PhotoKit work begins: the review sheet hands the job to the panel.
            // Its dismissal callback finds the job running and keeps the context.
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
            // A clean addition reports in the status panel and the flow
            // ends; any other report reopens the album sheet after the panel.
            self.recordFinishedJob(.addToAlbum(report))
            if let notice = CountReportNotice(album: report) {
                self.photosOrganizationContext = nil
                self.publishStatusNotice(.countReport(notice))
            } else {
                self.isPhotosOrganizationResultPending = true
            }
        }
    }

    // MARK: - Source organization

    func organizationScopeCount(for scope: SourceOrganizationScope) -> Int {
        switch scope {
        case .all: return archiveScopeCount
        case .filtered: return visibleIndices.count
        case .selected: return effectiveSelection.count
        }
    }

    var hasMultipleOrganizationTopLevelFolders: Bool {
        var names = Set<String>()
        var hasRootFiles = false
        for file in items.flatMap(\.individualFiles) {
            if let origin = organizationOriginFolderPathBytesByFileID[file.id] {
                let components = origin.split(separator: UInt8(ascii: "/"))
                if let first = components.first {
                    names.insert(String(decoding: first, as: UTF8.self))
                } else {
                    hasRootFiles = true
                }
            } else if file.legacyPersistenceID.contains("/"),
                      let first = file.legacyPersistenceID.split(
                        separator: "/",
                        omittingEmptySubsequences: true
                      ).first {
                names.insert(String(first))
            } else {
                hasRootFiles = true
            }
            if names.count + (hasRootFiles ? 1 : 0) > 1 { return true }
        }
        return false
    }

    func presentSourceOrganization(
        configuration: SourceOrganizationConfiguration? = nil
    ) {
        guard canOrganizeSource else { return }
        flushPendingFilter()
        dismissStatusNotice()
        sourceOrganizationLaunchConfiguration = configuration
        organizationError = nil
        isOrganizePresented = true
    }

    func presentMetadataFileRenaming() {
        guard canRenameSource else { return }
        flushPendingFilter()
        dismissStatusNotice()
        organizationError = nil
        isRenamePresented = true
    }

    func sourceOrganizationPlanningSnapshot(
        scope: SourceOrganizationScope
    ) -> SourceOrganizationPlanningSnapshot? {
        guard let sourceFolder, case .ready = phase else { return nil }
        flushPendingFilter()
        let indices: [Int]
        switch scope {
        case .all: indices = archiveActionIndices
        case .filtered: indices = visibleIndices
        case .selected: indices = effectiveSelection.sorted()
        }
        let selected = indices.compactMap {
            items.indices.contains($0) ? items[$0] : nil
        }
        return SourceOrganizationPlanningSnapshot(
            sourceFolder: sourceFolder,
            selectedItems: selected,
            familyContextItems: items,
            pairedFiles: sourceOrganizationPairedFiles,
            knownOriginFolderPathBytesByFileID:
                organizationOriginFolderPathBytesByFileID
        )
    }

    func sourceFileRenamingPlanningSnapshot(
        scope: SourceOrganizationScope
    ) -> SourceOrganizationPlanningSnapshot? {
        guard case .ready = phase else { return nil }
        flushPendingFilter()
        let indices: [Int]
        switch scope {
        case .all: indices = archiveActionIndices
        case .filtered: indices = visibleIndices
        case .selected: indices = effectiveSelection.sorted()
        }
        return fileRenamingPlanningSnapshot(of: indices.compactMap {
            items.indices.contains($0) ? items[$0] : nil
        })
    }

    /// Inline editing always targets the displayed filename, whatever is
    /// selected elsewhere.
    func sourceFileRenamingPlanningSnapshot(
        itemID: String
    ) -> SourceOrganizationPlanningSnapshot? {
        guard case .ready = phase else { return nil }
        flushPendingFilter()
        guard let target = items.first(where: { $0.id == itemID }) else {
            return nil
        }
        return fileRenamingPlanningSnapshot(of: [target])
    }

    private func fileRenamingPlanningSnapshot(
        of scopedItems: [PhotoItem]
    ) -> SourceOrganizationPlanningSnapshot? {
        guard let sourceFolder else { return nil }
        return SourceOrganizationPlanningSnapshot(
            sourceFolder: sourceFolder,
            selectedItems: expandingRAWJPEGPairMembers(in: scopedItems),
            familyContextItems: items,
            pairedFiles: sourceOrganizationPairedFiles,
            knownOriginFolderPathBytesByFileID:
                organizationOriginFolderPathBytesByFileID
        )
    }

    private var sourceOrganizationPairedFiles:
        [SourceOrganizationPairedFiles] {
        rawJPEGPairs.map {
            SourceOrganizationPairedFiles(
                rawFileID: $0.raw.id,
                jpegFileID: $0.jpeg.id
            )
        }
    }

    /// A file rename always includes the complete physical RAW+JPEG family,
    /// even when filtering or the default review mode exposes just one member.
    private func expandingRAWJPEGPairMembers(
        in scopedItems: [PhotoItem]
    ) -> [PhotoItem] {
        var selectedItemIDs = Set(scopedItems.map(\.id))
        let scopedFileIDs = Set(scopedItems.flatMap(\.individualFiles).map(\.id))
        for pair in rawJPEGPairs
        where scopedFileIDs.contains(pair.raw.id)
            || scopedFileIDs.contains(pair.jpeg.id) {
            if let index = itemIndexByFileID[pair.raw.id],
               items.indices.contains(index) {
                selectedItemIDs.insert(items[index].id)
            }
            if let index = itemIndexByFileID[pair.jpeg.id],
               items.indices.contains(index) {
                selectedItemIDs.insert(items[index].id)
            }
        }
        return items.filter { selectedItemIDs.contains($0.id) }
    }

    func startSourceOrganization(_ plan: SourceOrganizationPlan) {
        guard plan.changeKind == .organization else { return }
        startSourceFileChange(plan)
    }

    func startSourceRename(
        _ plan: SourceOrganizationPlan,
        presentsSheet: Bool = true
    ) {
        guard plan.changeKind == .rename else { return }
        startSourceFileChange(plan, presentsSheet: presentsSheet)
    }

    private func startSourceFileChange(
        _ plan: SourceOrganizationPlan,
        presentsSheet: Bool = true
    ) {
        guard canOrganizeSource,
              plan.canExecute,
              let folder = sourceFolder,
              folder.standardizedFileURL
                == plan.sourceFolder.standardizedFileURL else { return }

        if plan.changeKind == .organization {
            var capturedNewOrigin = false
            for (fileID, origin) in plan.originFolderPathBytesByFileID {
                if organizationOriginFolderPathBytesByFileID[fileID] == nil {
                    organizationOriginFolderPathBytesByFileID[fileID] = origin
                    capturedNewOrigin = true
                }
            }
            if capturedNewOrigin { markSessionChanged() }
        }

        organizationGeneration &+= 1
        let generation = organizationGeneration
        // Organize always runs from its sheet; Rename also from Info's pencil.
        let origin: ProgressFlow.Origin = plan.changeKind == .organization || presentsSheet ? .sheet : .pencil
        sourceOperationProblem = nil
        organizationError = nil
        #if LOUPPE_TEST_SEAMS
        lastSourceOperationOutcomeForTesting = nil
        #endif
        videoPlayback.stop()
        activeFileOperation = plan.changeKind == .rename
            ? .renameSource
            : .organizeSource
        // The sheet's actions wait for the save (no Cancel or Escape midway).
        isSourceChangeSaving = origin == .sheet

        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.persistCurrentSessionIfNeededBeforeDiscard()
            if self.organizationGeneration == generation { self.isSourceChangeSaving = false }
            guard self.organizationGeneration == generation,
                  self.isChangingSourceFiles else { return }
            // A failed save stays in the setup sheet, which shows the error.
            guard self.currentSessionIsDurable else {
                self.activeFileOperation = nil
                self.organizationError = plan.changeKind == .rename
                    ? L10n.text("Louppe could not save the current ratings safely. Retry Saving before renaming files.")
                    : L10n.text("Louppe could not save the current ratings safely. Retry Saving before organizing the source folder.")
                return
            }
            // The files start to move: the sheet hands the job to the panel.
            self.beginProgressFlow(ProgressFlow.Kind(plan.changeKind), origin: origin)
            self.organizationProgress = SourceOrganizationProgress(
                action: .organizing,
                done: 0,
                total: plan.workerPlan.totalFiles
            )
            if origin == .sheet {
                if plan.changeKind == .organization { self.isOrganizePresented = false } else { self.isRenamePresented = false }
            }
            let reporter: SourceOrganizationWorker.Progress = {
                [weak self] done, total in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.organizationGeneration == generation,
                          self.isChangingSourceFiles else { return }
                    self.organizationProgress = SourceOrganizationProgress(
                        action: .organizing,
                        done: done,
                        total: total
                    )
                }
            }
            #if LOUPPE_TEST_SEAMS
            // A worker that reports in the handoff's own turn.
            if let result = self.sourceOrganizationResultForTesting {
                return self.finishSourceOrganization(result, plan: plan, generation: generation, origin: origin)
            }
            #endif
            let journalDirectory = self.operationJournalDirectory
            let task = Task.detached(priority: .userInitiated) {
                SourceOrganizationWorker.organize(
                    plan,
                    journalDirectory: journalDirectory,
                    progress: reporter
                )
            }
            let result = await task.value
            self.finishSourceOrganization(result, plan: plan, generation: generation, origin: origin)
        }
    }

    private func finishSourceOrganization(
        _ result: SourceOrganizationResult,
        plan: SourceOrganizationPlan,
        generation: UInt64,
        origin: ProgressFlow.Origin
    ) {
        // The panel goes first; recovery, a result sheet or the status panel
        // follow in this same turn, so the window stays locked between them.
        endProgressFlow()
        guard organizationGeneration == generation,
              isChangingSourceFiles else { return }
        activeFileOperation = nil
        organizationProgress = nil
        let outcome = SourceOrganizationOutcome(
            movedFiles: result.movedFiles,
            failedItems: result.failedItems,
            message: result.failureMessage,
            wasUndo: false,
            undoRecordID: result.undoRecord?.id
        )
        if result.requiresRecovery {
            organizationError = result.failureMessage
                ?? (plan.changeKind == .rename
                    ? L10n.text("The interrupted rename needs recovery before another file operation.")
                    : L10n.text("The interrupted organization needs recovery before another file operation."))
            operationRecoveryCause = organizationError
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            presentSourceOperationResult(outcome, kind: plan.changeKind, origin: origin)
            return
        }
        defer { presentSourceOperationResult(outcome, kind: plan.changeKind, origin: origin) }
        guard !result.movedItemIDs.isEmpty,
              let folder = sourceFolder else {
            if result.failedItems > 0 {
                organizationError = result.failureMessage
                    ?? (plan.changeKind == .rename
                        ? L10n.text("Some items could not be renamed and kept their previous names.")
                        : L10n.text("Some items could not be organized and stayed in their original folders."))
            }
            return
        }

        let movedItemIDs = Set(result.movedItemIDs)
        let currentDestinationID = currentItemID.flatMap {
            movedItemIDs.contains($0)
                ? (plan.destinationItemIDBySourceItemID[$0] ?? $0)
                : $0
        }
        let selectedDestinationIDs = Set(selectionState.itemIDs.map {
            movedItemIDs.contains($0)
                ? (plan.destinationItemIDBySourceItemID[$0] ?? $0)
                : $0
        })
        nextScanResumeIdentityOverride = ScanResumeIdentity(
            folder: folder.standardizedFileURL,
            currentItemID: currentDestinationID,
            selectedItemIDs: selectedDestinationIDs
        )
        deferredOrganizationUndo = result.undoRecord
        beginOpeningFolder(sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
                           expectedPinnedIdentity: activePinnedOpeningIdentity)
    }

    /// A clean result shows in the status panel; one with problems gets its
    /// own sheet, after any recovery overlay and alert. A rename from Info's
    /// pencil shows neither: Info reports its error in place.
    private func presentSourceOperationResult(_ outcome: SourceOrganizationOutcome, kind: SourceFileChangeKind,
                                              origin: ProgressFlow.Origin) {
        #if LOUPPE_TEST_SEAMS
        lastSourceOperationOutcomeForTesting = outcome
        #endif
        guard origin != .pencil else { return }
        if let notice = SourceOperationNotice(kind: kind, outcome: outcome, error: organizationError) {
            recordFinishedJob(.sourceOperation(outcome))
            publishStatusNotice(.sourceOperation(notice))
        } else {
            sourceOperationProblem = SourceOperationProblem(kind: kind, outcome: outcome)
        }
    }

    /// Retry on the restore's save-failure alert: the same restore, if its
    /// step is still next; the restore saves again first.
    func retrySourceRestore() {
        guard let failure = sourceRestoreSaveFailure else { return }
        sourceRestoreSaveFailure = nil
        guard isNextUndo(recordID: failure.recordID) else { return }
        undo()
    }

    func dismissSourceRestoreSaveFailure() { sourceRestoreSaveFailure = nil }

    /// The Undo of a Rename/Organize result, from its panel or its problem
    /// sheet: restores exactly that change, checked in the same turn, and
    /// does nothing if anything else has become the next undo step.
    func undoSourceChange(recordID: UUID?) {
        guard isNextUndo(recordID: recordID), canUndo else { return }
        undo()
    }

    func isNextUndo(of notice: SourceOperationNotice) -> Bool {
        isNextUndo(recordID: notice.undoRecordID)
    }

    /// Whether ⌘Z would undo exactly this Rename/Organize change.
    func isNextUndo(recordID: UUID?) -> Bool {
        _ = reviewStateRevision
        guard let recordID else { return false }
        #if LOUPPE_TEST_SEAMS
        if treatsNoticeAsNextUndoForTesting { return true }
        #endif
        guard case .organization(let record)? = undoStack.last else { return false }
        return record.id == recordID
    }

    private func undoSourceOrganization(
        _ record: SourceOrganizationUndoRecord
    ) {
        guard !isNewFileOperationBlocked,
              let folder = sourceFolder,
              folder.standardizedFileURL
                == record.sourceFolder.standardizedFileURL else { return }
        organizationGeneration &+= 1
        let generation = organizationGeneration
        // Undo (⌘Z, a panel's or a problem sheet's) has no setup sheet: the
        // panel reports the restore once the save before it is durable.
        sourceOperationProblem = nil
        sourceRestoreSaveFailure = nil
        organizationError = nil
        #if LOUPPE_TEST_SEAMS
        lastSourceOperationOutcomeForTesting = nil
        #endif
        videoPlayback.stop()
        activeFileOperation = record.changeKind == .rename
            ? .renameSource
            : .organizeSource
        let reporter: SourceOrganizationWorker.Progress = {
            [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self,
                      self.organizationGeneration == generation,
                      self.isChangingSourceFiles else { return }
                self.organizationProgress = SourceOrganizationProgress(
                    action: .restoring,
                    done: done,
                    total: total
                )
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Like forward Rename/Organize, land pending decision saves first:
            // the restore rescans and reloads decisions from the sidecar, so an
            // unsaved decision Undo would otherwise come back as the old value.
            _ = await self.persistCurrentSessionIfNeededBeforeDiscard()
            guard self.organizationGeneration == generation,
                  self.isChangingSourceFiles else { return }
            guard self.currentSessionIsDurable else {
                // Nothing moved: the step stays next for ⌘Z, and the alert
                // offers to retry the restore.
                self.activeFileOperation = nil
                self.pushUndo(.organization(record))
                self.sourceRestoreSaveFailure = SourceRestoreSaveFailure(kind: record.changeKind, recordID: record.id)
                return
            }
            self.beginProgressFlow(ProgressFlow.Kind(record.changeKind), origin: .undo)
            self.organizationProgress = SourceOrganizationProgress(
                action: .restoring,
                done: 0,
                total: record.reversePlan.totalFiles
            )
            let currentItems = self.items
            let journalDirectory = self.operationJournalDirectory
            let resumeIdentity = ScanResumeIdentity(
                folder: folder.standardizedFileURL,
                currentItemID: self.currentItemID.map {
                    record.sourceItemIDByDestinationItemID[$0] ?? $0
                },
                selectedItemIDs: Set(self.selectionState.itemIDs.map {
                    record.sourceItemIDByDestinationItemID[$0] ?? $0
                })
            )
            Task.detached(priority: .userInitiated) { [weak self] in
                let result = SourceOrganizationWorker.undo(
                    record,
                    currentItems: currentItems,
                    journalDirectory: journalDirectory,
                    progress: reporter
                )
                await self?.finishUndoSourceOrganization(
                    result,
                    record: record,
                    resumeIdentity: resumeIdentity,
                    generation: generation
                )
            }
        }
    }

    private func finishUndoSourceOrganization(
        _ result: SourceOrganizationResult,
        record: SourceOrganizationUndoRecord,
        resumeIdentity: ScanResumeIdentity,
        generation: UInt64
    ) {
        endProgressFlow()
        guard organizationGeneration == generation,
              isChangingSourceFiles else { return }
        activeFileOperation = nil
        organizationProgress = nil
        let outcome = SourceOrganizationOutcome(
            movedFiles: result.movedFiles,
            failedItems: result.failedItems,
            message: result.failureMessage,
            wasUndo: true
        )
        if result.requiresRecovery {
            organizationError = result.failureMessage
                ?? L10n.text("The interrupted restore needs recovery before another file operation.")
            operationRecoveryCause = organizationError
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            presentSourceOperationResult(outcome, kind: record.changeKind, origin: .undo)
            return
        }
        defer { presentSourceOperationResult(outcome, kind: record.changeKind, origin: .undo) }
        guard result.movedFiles > 0, let folder = sourceFolder else {
            organizationError = result.failureMessage
                ?? (record.changeKind == .rename
                    ? L10n.text("The previous filenames could not be restored.")
                    : L10n.text("The previous folder layout could not be restored."))
            return
        }
        // Session persistence follows each physical file back to its previous
        // ID. A normal same-folder scan is enough; no organizer undo is placed
        // back on the new undo stack.
        nextScanResumeIdentityOverride = resumeIdentity
        beginOpeningFolder(sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder,
                           expectedPinnedIdentity: activePinnedOpeningIdentity)
    }

    // MARK: - Export

    /// Generation captured by XMP preflight descriptors. It changes whenever
    /// a folder scan/session identity changes, but not for ordinary ratings.
    /// Ordinary metadata edits are protected separately by exact snapshots.
    var xmpConflictSessionGeneration: UInt64 { scanGeneration }

    func applyXMPConflictResolutions(
        _ requests: [XMPConflictResolutionRequest]
    ) -> XMPConflictResolutionOutcome {
        struct PendingMutation {
            let conflictID: String
            let itemIndex: Int
            let destination: PhotoFile
            let previous: PhotoFileMetadataSnapshot
            let source: PhotoFileMetadataSnapshot
        }

        guard case .ready = phase,
              !isFileOperationRunning,
              !isXMPPublicationRunning else {
            return XMPConflictResolutionOutcome(
                appliedConflictIDs: [],
                staleConflictIDs: requests.filter { $0.choice != .skip }
                    .map(\.conflict.id),
                ineligibleConflictIDs: [],
                skippedConflictIDs: requests.filter { $0.choice == .skip }
                    .map(\.conflict.id)
            )
        }

        var pending: [PendingMutation] = []
        var stale: [String] = []
        var ineligible: [String] = []
        var skipped: [String] = []

        // A real planner emits one disjoint row per sidecar family. Reject the
        // whole affected row if malformed internal input repeats a conflict or
        // makes two conflict IDs claim either physical file. Prevalidating all
        // requests prevents order-dependent partial application or an
        // opposite-winner pair from swapping metadata.
        let duplicateConflictIDs = Set(
            Dictionary(grouping: requests, by: { $0.conflict.id })
                .compactMap { $0.value.count > 1 ? $0.key : nil }
        )
        var conflictIDsByMemberID: [String: Set<String>] = [:]
        for request in requests where request.choice != .skip
            && request.conflict.isStructurallyResolvable {
            for member in request.conflict.members {
                conflictIDsByMemberID[member.id, default: []]
                    .insert(request.conflict.id)
            }
        }
        let overlappingConflictIDs = Set(
            conflictIDsByMemberID.values
                .filter { $0.count > 1 }
                .flatMap { $0 }
        )
        let ambiguousRequestIDs = duplicateConflictIDs
            .union(overlappingConflictIDs)
        var reportedIneligibleIDs = Set<String>()

        for request in requests {
            let conflict = request.conflict
            if ambiguousRequestIDs.contains(conflict.id) {
                if reportedIneligibleIDs.insert(conflict.id).inserted {
                    ineligible.append(conflict.id)
                }
                continue
            }
            guard request.choice != .skip else {
                skipped.append(conflict.id)
                continue
            }
            guard conflict.isStructurallyResolvable,
                  let raw = conflict.rawMember,
                  let jpeg = conflict.jpegMember else {
                if reportedIneligibleIDs.insert(conflict.id).inserted {
                    ineligible.append(conflict.id)
                }
                continue
            }
            guard conflict.sessionGeneration == scanGeneration else {
                stale.append(conflict.id)
                continue
            }
            let sourceMember = request.choice == .useRAW ? raw : jpeg
            let destinationMember = request.choice == .useRAW ? jpeg : raw
            guard let sourceIndex = itemIndexByFileID[sourceMember.id],
                  let destinationIndex = itemIndexByFileID[destinationMember.id],
                  items.indices.contains(sourceIndex),
                  items.indices.contains(destinationIndex),
                  let sourceFile = items[sourceIndex].individualFiles.first(
                    where: { $0.id == sourceMember.id }
                  ),
                  let destinationFile = items[destinationIndex].individualFiles.first(
                    where: { $0.id == destinationMember.id }
                  ) else {
                stale.append(conflict.id)
                continue
            }
            let currentSource = sourceFile.metadataSnapshot
            let currentDestination = destinationFile.metadataSnapshot
            guard let currentSourcePath = try? XMPExactFileSystemPath(
                    url: sourceFile.url
                  ),
                  let currentDestinationPath = try? XMPExactFileSystemPath(
                    url: destinationFile.url
                  ),
                  currentSourcePath == sourceMember.exactPath,
                  currentDestinationPath == destinationMember.exactPath,
                  currentSource == sourceMember.metadata,
                  currentDestination == destinationMember.metadata,
                  sourceFile.scannedIdentity == sourceMember.scannedIdentity,
                  destinationFile.scannedIdentity
                    == destinationMember.scannedIdentity else {
                stale.append(conflict.id)
                continue
            }
            guard currentSource.rating != currentDestination.rating
                    || currentSource.starRating
                        != currentDestination.starRating
                    || currentSource.colorLabel
                        != currentDestination.colorLabel else {
                stale.append(conflict.id)
                continue
            }
            pending.append(PendingMutation(
                conflictID: conflict.id,
                itemIndex: destinationIndex,
                destination: destinationFile,
                previous: currentDestination,
                source: currentSource
            ))
        }

        guard !pending.isEmpty else {
            return XMPConflictResolutionOutcome(
                appliedConflictIDs: [],
                staleConflictIDs: stale,
                ineligibleConflictIDs: ineligible,
                skippedConflictIDs: skipped
            )
        }

        let previousFileID = currentItemID
        pushUndo(.metadata(
            .all,
            pending.map { MetadataChange(previous: $0.previous) },
            previousFileID: previousFileID
        ))
        let affectedIndices = Set(pending.map(\.itemIndex))
        var oldDecision: [Int: PhotoItemRatingState] = [:]
        var oldStars: [Int: PhotoItemStarRatingState] = [:]
        var oldColors: [Int: PhotoItemColorLabelState] = [:]
        for index in affectedIndices {
            oldDecision[index] = items[index].ratingState
            oldStars[index] = items[index].starRatingState
            oldColors[index] = items[index].colorLabelState
        }

        let changedAt = Date()
        for mutation in pending {
            if mutation.previous.rating != mutation.source.rating {
                mutation.destination.setRating(
                    mutation.source.rating,
                    ratedAt: changedAt
                )
            }
            if mutation.previous.starRating != mutation.source.starRating {
                mutation.destination.setStars(
                    mutation.source.starRating,
                    changedAt: changedAt
                )
            }
            if mutation.previous.colorLabel != mutation.source.colorLabel {
                mutation.destination.setColor(
                    mutation.source.colorLabel,
                    changedAt: changedAt
                )
            }
        }
        for index in affectedIndices {
            if let oldDecision = oldDecision[index] {
                transitionRatingCount(
                    from: oldDecision,
                    to: items[index].ratingState
                )
            }
            if let oldStars = oldStars[index] {
                transitionStarCount(
                    from: oldStars,
                    to: items[index].starRatingState
                )
            }
            if let oldColors = oldColors[index] {
                transitionColorCount(
                    from: oldColors,
                    to: items[index].colorLabelState
                )
            }
        }
        publishMetadataMutation(.all, affectedFileIDs: pending.map { $0.destination.id })
        scheduleSave()

        // A resolution changes the authoritative session. The immutable plan
        // that described the conflict must never remain executable.
        if case .awaitingConfirmation = xmpPublicationState {
            finishXMPPublicationLifecycle()
        }
        return XMPConflictResolutionOutcome(
            appliedConflictIDs: pending.map(\.conflictID),
            staleConflictIDs: stale,
            ineligibleConflictIDs: ineligible,
            skippedConflictIDs: skipped
        )
    }

    func prepareXMPPublication(
        selected: [PhotoItem],
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool = false
    ) {
        guard photosBatch == nil, camera == nil, !selected.isEmpty,
              !isNewFileOperationBlocked,
              case .idle = xmpPublicationState,
              case .ready = phase else { return }
        let input: XMPPublicationInput
        do {
            // Capture every physical file's complete metadata once on the
            // session actor. Later rating changes cannot alter this plan.
            input = try XMPPublicationInput(
                items: selected,
                familyContextItems: items,
                sessionGeneration: scanGeneration,
                sourceFolder: sourceFolder,
                sourceFolderIdentity: persistenceAccess?.folderIdentity,
                profile: profile,
                visibleDecisionKeywords: visibleDecisionKeywords,
                allowExternalLabelReplacement: allowExternalLabelReplacement
            )
        } catch {
            xmpPublicationState = .failed(error.localizedDescription)
            return
        }

        xmpPublicationGeneration &+= 1
        let token = XMPPublicationSessionToken(
            generation: xmpPublicationGeneration,
            scanGeneration: scanGeneration,
            folder: sourceFolder
        )
        let cancelFlag = CancelFlag()
        xmpPublicationSessionToken = token
        xmpPublicationCancelFlag = cancelFlag
        // The planner reports progress in sidecar families, and a RAW+JPEG
        // pair is one family with two paths. Seeding the physical-file count
        // here made the displayed total drop on the first callback.
        xmpPublicationState = .preflighting(done: 0, total: 0)
        let progress: XMPPublicationPlanner.Progress = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self,
                      self.xmpPublicationSessionToken == token,
                      case .preflighting = self.xmpPublicationState else { return }
                self.xmpPublicationState = .preflighting(done: done, total: total)
            }
        }
        let worker = Task.detached(priority: .userInitiated) {
            await XMPPublicationPlanner.preflight(
                input,
                isCancelled: { cancelFlag.isSet },
                progress: progress
            )
        }
        xmpPublicationTask = Task { @MainActor [weak self] in
            let plan = await worker.value
            guard let self,
                  self.xmpPublicationSessionToken == token else { return }
            self.xmpPublicationTask = nil
            self.xmpPublicationCancelFlag = nil
            guard self.matchesCurrentSession(token) else {
                self.finishXMPPublicationLifecycle()
                return
            }
            if let plan {
                self.xmpPublicationState = .awaitingConfirmation(plan)
            } else {
                self.finishXMPPublicationLifecycle()
            }
        }
    }

    func startXMPPublication(planID: UUID) {
        guard !isNewFileOperationBlocked,
              case .awaitingConfirmation(let plan) = xmpPublicationState,
              plan.id == planID,
              case .ready = phase else { return }
        xmpPublicationGeneration &+= 1
        let token = XMPPublicationSessionToken(
            generation: xmpPublicationGeneration,
            scanGeneration: scanGeneration,
            folder: sourceFolder
        )
        let cancelFlag = CancelFlag()
        xmpPublicationSessionToken = token
        xmpPublicationCancelFlag = cancelFlag
        xmpPublicationState = .publishing(done: 0, total: plan.publishableCount)
        beginExportJob(.xmp, owner: exportFlow)
        let progress: XMPPublicationWorker.Progress = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self,
                      self.xmpPublicationSessionToken == token,
                      case .publishing = self.xmpPublicationState else { return }
                self.xmpPublicationState = .publishing(done: done, total: total)
            }
        }
        let worker = Task.detached(priority: .userInitiated) {
            await XMPPublicationWorker.publish(
                plan,
                cancelFlag: cancelFlag,
                progress: progress
            )
        }
        xmpPublicationTask = Task { @MainActor [weak self] in
            let result = await worker.value
            guard let self,
                  self.xmpPublicationSessionToken == token else { return }
            self.xmpPublicationTask = nil
            self.xmpPublicationCancelFlag = nil
            guard self.matchesCurrentSession(token) else {
                self.finishXMPPublicationLifecycle()
                return
            }
            self.xmpPublicationState = .finished(result)
            // A clean run reports in the status panel; any other reopens
            // the sheet on its counts.
            if self.exportJobFlow?.kind == .xmp {
                self.recordFinishedJob(.metadataXMP(result))
                self.finishHandedOffExportJob(notice: CountReportNotice(xmp: result).map(SessionStatusNotice.countReport))
            }
        }
    }

    func cancelXMPPublication() {
        switch xmpPublicationState {
        case .preflighting, .publishing:
            xmpPublicationCancelFlag?.set()
            xmpPublicationState = .cancelling
        case .awaitingConfirmation, .finished, .failed:
            finishXMPPublicationLifecycle()
        case .idle, .cancelling:
            break
        }
    }

    func resetXMPPublication() {
        guard !isXMPPublicationRunning else { return }
        finishXMPPublicationLifecycle()
    }

    /// Folder transitions and Quit call this before changing session
    /// identity. A requested cancellation waits until an in-progress atomic
    /// replacement has either committed or rolled back its private temporary.
    func cancelAndAwaitXMPPublication() async {
        xmpPublicationCancelFlag?.set()
        if isXMPPublicationRunning {
            xmpPublicationState = .cancelling
        }
        let task = xmpPublicationTask
        await task?.value
        finishXMPPublicationLifecycle()
        // A folder change or Quit also drops an XMP report not yet shown.
        if isExportResultPending, exportFlow?.mode == .metadataXMP { endExportFlow() }
    }

    private func matchesCurrentSession(
        _ token: XMPPublicationSessionToken
    ) -> Bool {
        token.scanGeneration == scanGeneration
            && token.folder?.standardizedFileURL
                == sourceFolder?.standardizedFileURL
    }

    private func finishXMPPublicationLifecycle() {
        xmpPublicationGeneration &+= 1
        xmpPublicationCancelFlag = nil
        xmpPublicationTask = nil
        xmpPublicationSessionToken = nil
        xmpPublicationState = .idle
        // Quit or a folder change cancelled the writing: the flow retires
        // with no result.
        if exportJobFlow?.kind == .xmp {
            endExportJobFlow()
            if exportFlow?.isHandedOff == true { endExportFlow() }
        }
    }

    /// The folder the export started from. Completion refuses to apply moved
    /// IDs to a different session even though the active-operation guards
    /// already prevent folder replacement.
    private var activeExportFolder: URL?

    /// Raises the shared file-operation state before Copy or Move touches the
    /// destination. Copy now receives the same Quit/update/folder-switch
    /// protection as operations that move originals.
    func exportWillStart(mode: ExportMode) -> Bool {
        guard photosBatch == nil && camera == nil || mode == .copy else { return false }
        guard !isNewFileOperationBlocked else { return false }
        guard mode != .metadataXMP else { return false }
        videoPlayback.stop()
        operationRecoveryCause = nil
        activeFileOperation = mode == .copy ? .exportCopy : .exportMove
        activeExportFolder = sourceFolder
        return true
    }

    /// Clears the export state and, for Move, drops photos whose files fully
    /// transferred. A Move is not undoable: its files are gone from the
    /// source folder, so the undo stack is cleared.
    func finishExport(
        mode: ExportMode,
        movedIDs: [String],
        requiresRecovery: Bool,
        interruptionMessage: String? = nil
    ) {
        guard mode != .metadataXMP else { return }
        let expectedOperation: FileOperationKind = mode == .copy ? .exportCopy : .exportMove
        guard activeFileOperation == expectedOperation else { return }
        let expectedFolder = activeExportFolder
        activeExportFolder = nil
        activeFileOperation = nil
        if mode == .move, !movedIDs.isEmpty {
            removeCompletedMovedItems(
                movedIDs,
                expectedFolder: expectedFolder
            )
        }
        if requiresRecovery {
            operationRecoveryCause = interruptionMessage
            beginInterruptedOperationRecovery(rescanOnSuccess: true)
            return
        }
    }

    /// Applies only worker-confirmed, pair-complete moves. An interrupted
    /// operation can still need recovery for a later pair or for retiring an
    /// old XMP source packet; those completed media must leave the live
    /// session immediately even when that recovery remains nonblocking.
    private func removeCompletedMovedItems(
        _ movedIDs: [String],
        expectedFolder: URL?
    ) {
        // Belt over braces: the in-flight guards make a mid-move session swap
        // impossible, but never remove ids from an unrelated session.
        if let expectedFolder,
           sourceFolder?.standardizedFileURL != expectedFolder.standardizedFileURL {
            return
        }
        let ids = Set(movedIDs)
        let previousIndex = currentIndex
        let previousItemID = currentItemID
        let removedBefore = items.prefix(min(previousIndex, items.count)).filter { ids.contains($0.id) }.count
        setSelectionIndices([])
        items = items.filter { !ids.contains($0.id) }
        emptySessionReason = items.isEmpty ? .movedOut : nil
        undoStack.removeAll()
        rebuildDerivedData()
        restoreCurrentItem(
            itemID: previousItemID,
            fallbackIndex: previousIndex - removedBefore
        )
        if !synchronizeFilterRangesWithAvailableData() { applyFilter() }
        markSessionChanged()
        saveSession()
    }

    // MARK: - Navigation (moves through *visible* photos only)

    func goNext() { stepVisible(1) }
    func goPrevious() { stepVisible(-1) }

    /// Gallery video transport reserves the horizontal arrow keys for clip
    /// inspection. Grid keeps its ordinary item-navigation behavior so arrow
    /// keys continue to follow the visible thumbnail layout there.
    var canSeekCurrentVideo: Bool {
        !isFileOperationRunning
            && viewMode == .gallery
            && currentItem?.isVideo == true
            && currentItem?.videoIsPlayable == true
    }

    func seekCurrentVideo(by offset: TimeInterval) {
        guard canSeekCurrentVideo, let item = currentItem else { return }
        videoPlayback.seek(item, by: offset)
    }

    var canToggleCurrentPlayableMedia: Bool {
        !isFileOperationRunning && currentItem?.isPlayableMedia == true
    }

    var canSetCurrentPlayableMediaPlaybackRate: Bool {
        !isFileOperationRunning
            && currentItem?.isPlayableMedia == true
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
        videoPlayback.toggle(item)
        return true
    }

    /// Moves to the photo in the same grid column on the row above or below.
    /// Each group starts a new grid, so crossing a group boundary lands in
    /// the nearest matching column of the adjacent group's first/last row.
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
        let target: Int?

        if delta < 0 {
            if row > 0 {
                target = group[min((row - 1) * columns + column, group.count - 1)]
            } else if groupIndex > 0 {
                let previous = visibleGroups[groupIndex - 1].indices
                let lastRowStart = (previous.count - 1) / columns * columns
                target = previous[min(lastRowStart + column, previous.count - 1)]
            } else {
                target = nil
            }
        } else if delta > 0 {
            let nextRowStart = (row + 1) * columns
            if nextRowStart < group.count {
                target = group[min(nextRowStart + column, group.count - 1)]
            } else if groupIndex + 1 < visibleGroups.count {
                let next = visibleGroups[groupIndex + 1].indices
                target = next[min(column, next.count - 1)]
            } else {
                target = nil
            }
        } else {
            target = nil
        }

        if let target {
            setIndex(target)
        }
    }

    /// Receives the number of columns calculated by the rendered Grid view.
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
        setSelectionIndices([])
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

    /// Moves to the first still-visible item after the anchor in the order
    /// the photographer was reviewing, whatever its decision. Decision sorting
    /// or a decision filter may have moved or hidden the marked item. At the
    /// end it stays (never wraps); if a filter hid the anchor and nothing
    /// follows, it falls back to the closest surviving predecessor.
    private func advanceAfterDecision(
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

    private func restoreVisibleCurrentAfterDecision(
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

    /// Starting layout is applied only to a new folder or a closed session;
    /// changing Settings never reorders an in-progress review or its rescan.
    private func applyReviewDefaults() {
        let preferences = ReviewPreferences.load(from: reviewDefaults)
        sort = preferences.defaultSort
        isGroupingEnabled = preferences.isGroupingEnabled
        viewMode = preferences.defaultView
    }

    /// From the map, the Grid key goes to Grid.
    func toggleViewMode() {
        viewMode = (viewMode == .grid) ? .gallery : .grid
    }

    /// The leading pane while a folder opens: Q and the toolbar in Gallery and Map,
    /// or T and the toolbar in a remembered folder's opening, whose reserved
    /// Folders pane shows in every view.
    func toggleOpeningBrowser() {
        // A remembered folder's opening has Ready's Folders pane in every view.
        guard case .scanning = phase,
              openingSession?.viewMode.hasBrowser == true || openingSession?.scope != nil else { return }
        showBrowser.toggle()
    }

    /// The Browser column exists only beside the Gallery and the map, so its
    /// toolbar button and the Q hotkey both come through this guard — the Grid
    /// must not change their layout invisibly.
    func toggleBrowser() {
        guard viewMode.hasBrowser else { return }
        showBrowser.toggle()
    }

    func toggleZoom(_ mode: ZoomMode) {
        if mode == .actual {
            // S defines one inspection run. Enter centered; pressing S again
            // returns to Fit and clears the position carried across photos.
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

    /// The slider follows the currently displayed photo, not the last custom
    /// zoom from a different file. Fit/Phone is unavailable until the current
    /// source dimensions and viewport have been measured.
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

    /// Gallery double-click enters 100% with the clicked image point under the
    /// viewport center. Unlike S, it deliberately does not reset to center.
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

    /// Native AppKit pinch is already smooth; publish only occasional values
    /// for the footer readout so Browser and Info do not redraw at gesture FPS.
    func reportPhotoZoomScaleFromGesture(_ scale: CGFloat, ended: Bool) {
        let scale = ActualSizeGeometry.clampedZoom(scale)
        let now = CFAbsoluteTimeGetCurrent()
        guard ended || now - lastGestureZoomPublication >= 0.05 else { return }
        lastGestureZoomPublication = now
        if abs(photoZoomScale - scale) >= 0.001 { photoZoomScale = scale }
    }

    /// A second Gallery double-click leaves the saved inspection point intact
    /// but returns the presentation to Fit. S remains the centered reset.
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

    /// Same availability as clipping: one supported photo in Gallery.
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

    /// Navigation hands the old window over instead of cancelling it at once:
    /// its waiter may be the only owner of the new current photo's running
    /// decode, whose result would otherwise be discarded and decoded again.
    /// The next window retires it after joining; any other change cancels both.
    private func cancelNeighbourPrefetch(handingOver: Bool = false) {
        prefetchGeneration &+= 1
        prefetchDebounce?.cancel()
        prefetchDebounce = nil
        if !handingOver { prefetchStandIns([]) }
        // A filter or zoom change keeps the request while its photo stays.
        if let request = stepRequest, !handingOver || request.revision != currentItem?.contentRevision {
            request.task.cancel()
            stepRequest = nil
        }
        let full = fullImagePrefetchTask, source = highResolutionPrefetchTask
        fullImagePrefetchTask = nil
        highResolutionPrefetchTask = nil
        guard handingOver else {
            ImagePipeline.shared.cancelWholeImageThumbnailYield()
            for task in [full, source, handedOverFullPrefetch, handedOverSourcePrefetch] { task?.cancel() }
            handedOverFullPrefetch = nil
            handedOverSourcePrefetch = nil
            return
        }
        // Repeated navigation keeps only the latest window alive.
        guard full != nil || source != nil else { return }
        retireHandedOverPrefetch()
        handedOverFullPrefetch = full
        handedOverSourcePrefetch = source
    }

    private func retireHandedOverPrefetch() {
        handedOverFullPrefetch?.cancel()
        handedOverSourcePrefetch?.cancel()
        handedOverFullPrefetch = nil
        handedOverSourcePrefetch = nil
    }

    private func reloadPrefetchPreferences() {
        let mode = RawDisplayMode(rawValue: UserDefaults.standard.string(forKey: RawDisplayMode.preferenceKey) ?? "") ?? .fast
        let decoder = AppleRawDecoder.load()
        guard mode != prefetchRawDisplayMode || decoder != prefetchRawDecoder else { return }
        prefetchRawDisplayMode = mode
        prefetchRawDecoder = decoder
        prefetchAroundCurrent()
    }

    /// Direction of travel first; pipelines decode neighbours in this order.
    /// 0 is a jump: the next photo, then the one before it.
    static func neighbourOffsets(direction: Int) -> [Int] {
        direction == 0 ? [1, -1, 2, 3] : [1, 2, 3, -1].map { $0 * direction }
    }

    /// 100% prepares the photo three away last. It is also the first to make room.
    static func actualSizeOffsets(direction: Int) -> [Int] {
        direction == 0 ? neighbourOffsets(direction: 0) : [1, 2, -1, 3].map { $0 * direction }
    }

    private func prefetchStandIns(_ photos: [PhotoItem], mode: RawDisplayMode = .fast, decoder: AppleRawDecoder = .appleDefault) {
        standInPrefetchTask?.cancel()
        standInPrefetchTask = ImagePipeline.shared.prefetchHeaderPreviews(for: photos, mode: mode, decoder: decoder, sourceAccess: mediaReadAccess)
    }

    /// The decode the photo's view asks for after its redraw, at the same size
    /// (the display's, whatever the panes), RAW mode, decoder and priority. Key
    /// repeat and 100% leave it to the view.
    private func requestStep(to photo: PhotoItem, mode: RawDisplayMode, decoder: AppleRawDecoder) {
        let revision = photo.contentRevision, sourceAccess = mediaReadAccess
        guard zoomMode != .actual, photo.mediaKind == .photo, photo.isSupported,
              galleryActivity.previewFallbackRevision != revision,
              ImagePipeline.shared.cachedFullImage(for: photo, mode: mode, decoder: decoder) == nil else { return }
        stepRequest = (revision, Task.detached(priority: .userInitiated) {
            _ = await ImagePipeline.shared.fullImage(for: photo, mode: mode, decoder: decoder, sourceAccess: sourceAccess)
        })
    }

    private func prefetchAroundCurrent(handingOver: Bool = false, requestsCurrent: Bool = false, inQuickSteps: Bool = false) {
        // Admitted tasks own individual coalesced waiters. Retire those
        // waiters as well as the debounce; foreground requests stay alive.
        cancelNeighbourPrefetch(handingOver: handingOver)
        guard case .ready = phase, viewMode == .gallery,
              !isPreparingForTermination, !isSessionTransitioning,
              !isChangingRawJPEGPairingMode,
              let pos = preparedIndex.location(forItemIndex: currentIndex)?.position else {
            retireHandedOverPrefetch()
            prefetchStandIns([])
            return
        }
        let windowOffsets = Self.neighbourOffsets(direction: navigationDirection)
        if let session = photosBatch?.mediaSession {
            let ids = windowOffsets.compactMap { offset -> String? in
                let position = pos + offset
                guard visibleIndices.indices.contains(position) else { return nil }
                let index = visibleIndices[position]
                guard items.indices.contains(index) else { return nil }
                return items[index].primaryFile.photosMedia?.assetID
            }
            retireHandedOverPrefetch()
            fullImagePrefetchTask = Task { await session.preheat(assetIDs: ids) }
            return
        }
        func photo(at offset: Int) -> PhotoItem? {
            let p = pos + offset
            guard visibleIndices.indices.contains(p), items.indices.contains(visibleIndices[p]) else { return nil }
            let item = items[visibleIndices[p]]
            return item.mediaKind == .photo && item.isSupported ? item : nil
        }
        let photos = windowOffsets.compactMap(photo)
        let current = items.indices.contains(currentIndex) ? items[currentIndex] : nil
        let mode = RawDisplayMode(rawValue: UserDefaults.standard.string(forKey: RawDisplayMode.preferenceKey) ?? "") ?? .fast
        let decoder = AppleRawDecoder.load()
        // Before any pause: key repeat never leaves one. 100% shows no stand-in.
        prefetchStandIns(zoomMode == .actual ? [] : [current].compactMap { $0 } + photos.prefix(2), mode: mode, decoder: decoder)
        if requestsCurrent, let current { requestStep(to: current, mode: mode, decoder: decoder) }
        guard !photos.isEmpty else {
            retireHandedOverPrefetch()
            return
        }
        let generation = prefetchGeneration
        prefetchRawDisplayMode = mode
        prefetchRawDecoder = decoder
        let actualSizePhotos = zoomMode == .actual
            ? Self.actualSizeOffsets(direction: navigationDirection).compactMap(photo) : []
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.prefetchGeneration == generation,
                  case .ready = self.phase, self.viewMode == .gallery,
                  !self.isPreparingForTermination, !self.isSessionTransitioning else { return }
            self.prefetchDebounce = nil
            // The new window cancels the old one once it has joined the
            // current photo's decode. The 100% view joins its own recipe at once.
            let replaced = self.handedOverFullPrefetch
            self.handedOverFullPrefetch = nil
            self.retireHandedOverPrefetch()
            self.fullImagePrefetchTask = ImagePipeline.shared.prefetchFullImages(
                items: photos, after: current, mode: mode, decoder: decoder, sourceAccess: self.mediaReadAccess,
                replacing: replaced, inQuickSteps: inQuickSteps)
            if !actualSizePhotos.isEmpty {
                self.highResolutionPrefetchTask = HighResolutionImagePipeline.shared.prefetchSources(
                    items: actualSizePhotos, around: current, decoder: decoder, sourceAccess: self.mediaReadAccess)
            }
        }
        prefetchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    // MARK: - Saved decision recovery

    var pendingSessionRecoveryEntries: [SessionRecoveryEntry] {
        // Records for files outside a selection wait for the whole folder.
        sessionRecoveryEntries.filter { $0.resolvedFileID == nil && (fileSelection == nil || recoveryFile(for: $0) != nil) }
    }

    var showsSessionRecoveryNotice: Bool {
        !isSessionRecoveryNoticeDismissed
            && (!pendingSessionRecoveryEntries.isEmpty || automaticallyRestoredSessionFiles > 0)
    }

    func dismissSessionRecoveryNotice() {
        isSessionRecoveryNoticeDismissed = true
    }

    var sessionRecoveryNotice: String {
        let count = pendingSessionRecoveryEntries.count
        if count > 0 {
            return L10n.plural("Saved decisions for %lld files need checking. You can keep reviewing; previous decisions are preserved.", count)
        }
        return L10n.plural("Restored saved decisions for %lld identical files.", automaticallyRestoredSessionFiles)
    }

    func recoveryFile(for record: SessionRecoveryEntry) -> PhotoFile? {
        sessionRecoveryFileIDs[record.id].flatMap { sessionFile(forID: $0) }
    }

    func canRestoreSessionRecoveryEntry(_ record: SessionRecoveryEntry) -> Bool {
        guard record.resolvedFileID == nil,
              let file = recoveryFile(for: record),
              file.scannedIdentity != nil else { return false }
        return SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
    }

    func sessionRecoveryStatus(_ record: SessionRecoveryEntry) -> String {
        guard let file = recoveryFile(for: record) else { return L10n.text("File unavailable") }
        guard SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) else {
            return L10n.text("Current decisions kept")
        }
        if sessionContentFailures.contains(file.id) { return L10n.text("Could not check file") }
        guard let oldDigest = record.entry.contentSHA256 else {
            return L10n.text("Older session: confirmation needed")
        }
        guard let proof = sessionContentProofs[file.id] else { return L10n.text("Waiting for content check") }
        return proof.sha256 == oldDigest
            ? L10n.text("Identical contents") : L10n.text("File contents changed")
    }

    /// Confirmation belongs only to the current scanned files and selected
    /// records. A fresh descriptor/identity check still precedes restoration.
    func restoreSessionRecoveryEntries(_ ids: Set<UUID>) {
        guard !isFileOperationRunning, !isPreparingForTermination else { return }
        let eligible = pendingSessionRecoveryEntries.filter {
            ids.contains($0.id) && canRestoreSessionRecoveryEntry($0)
        }
        guard !eligible.isEmpty else { return }
        pauseSessionContentChecks()
        sessionRecoveryConfirmations.formUnion(eligible.map(\.id))
        for record in eligible {
            if let id = sessionRecoveryFileIDs[record.id] {
                sessionContentFailures.remove(id)
                sessionContentPendingFileIDs.insert(id)
            }
        }
        sessionContentChecksPaused = false
        startSessionContentChecks()
    }

    func keepCurrentSessionDecisions(_ ids: Set<UUID>) {
        guard !isFileOperationRunning, !isPreparingForTermination else { return }
        objectWillChange.send()
        for index in sessionRecoveryEntryStorage.indices where ids.contains(sessionRecoveryEntryStorage[index].id) {
            sessionRecoveryEntryStorage[index].resolvedFileID = sessionRecoveryEntryStorage[index].entry.filename
            sessionRecoveryConfirmations.remove(sessionRecoveryEntries[index].id)
        }
        // History remains in the sidecar. This only dismisses pending attention.
        scheduleSave()
    }

    func toggleSessionContentChecks() {
        sessionContentChecksPaused.toggle()
        if sessionContentChecksPaused { pauseSessionContentChecks() }
        else { startSessionContentChecks() }
    }

    private func pauseSessionContentChecks() {
        discardPendingContentResults()
        sessionContentGeneration &+= 1
        sessionContentTask?.cancel()
        sessionContentTask = nil
        if case .checking = sessionContentCheck { sessionContentCheck = .paused }
    }

    private func resetSessionRecovery() {
        pauseSessionContentChecks()
        cancelContentCheckpoint()
        objectWillChange.send()
        sessionRecoveryEntryStorage = []
        isSessionRecoveryPresented = false
        isSessionRecoveryNoticeDismissed = false
        nestedSessionMergeSummary = nil
        if !leftOut.isEmpty { leftOut = LeftOutItems() }
        sessionContentProofs = [:]
        sessionContentCapturedProofs = [:]
        sessionContentFailures = []
        sessionRecoveryConfirmations = []
        sessionRecoveryAttemptedIDs = []
        sessionRecoveryFileIDs = [:]
        sessionRecoveryRecordIndicesByFileID = [:]
        sessionContentPendingFileIDs = []
        sessionContentCheck = .idle
        sessionContentChecksPaused = false
        automaticallyRestoredSessionFiles = 0
    }

    /// Pending IDs checked for proof eligibility per main-actor turn. A cohort
    /// this small is still admitted in the turn that starts the queue.
    private var sessionContentAdmissionTurn = 512
#if LOUPPE_TEST_SEAMS
    func setSessionContentAdmissionTurnForTesting(_ count: Int) { sessionContentAdmissionTurn = count }
    /// Awaited by each large cohort's planner before it orders the IDs.
    var sessionContentPlanningGateForTesting: (@Sendable () async -> Void)?
#endif

    func startSessionContentChecks() {
        // Photos decisions follow asset IDs, not disposable review-file hashes.
        guard photosBatch == nil, case .ready = phase, !isFileOperationRunning,
              !isPreparingForTermination, !sessionContentChecksPaused,
              !isLegacySessionMigrationConfirmationPresented,
              sessionContentTask == nil else { return }
        let generation = sessionContentGeneration
        let scan = scanGeneration
        let pending = sessionContentPendingFileIDs
        var admitted: [PhotoFile] = []
        var planner: Task<[String], Never>?
        if pending.count <= sessionContentAdmissionTurn {
            admitted = admitSessionContentFiles(
                Self.sessionContentCheckOrder(pending, history: sessionRecoveryRecordIndicesByFileID))
            guard !admitted.isEmpty else { sessionContentCheck = .finished; return }
            sessionContentCheck = .checking(done: 0, total: admitted.count)
        } else {
            // A large cohort (Select All, Resume) is ordered off the main
            // actor, then admitted in bounded turns against live state. Until
            // the admitted total is known, progress shows the cohort size,
            // which it cannot exceed; Pause is available throughout.
            let history = sessionRecoveryRecordIndicesByFileID
#if LOUPPE_TEST_SEAMS
            let gate = sessionContentPlanningGateForTesting
#endif
            planner = Task.detached(priority: .userInitiated) {
#if LOUPPE_TEST_SEAMS
                await gate?()
#endif
                return SessionStore.sessionContentCheckOrder(pending, history: history)
            }
            sessionContentCheck = .checking(done: 0, total: pending.count)
        }
        let lease = sourceFolderAccess?.makeIndependentAccess()
        sessionContentTask = Task { @MainActor [weak self, admitted, planner] in
            defer { lease?.stop() }
            var files = admitted
            if let planner {
                let ordered = await withTaskCancellationHandler {
                    await planner.value
                } onCancel: { planner.cancel() }
                // One background admission for the whole cohort: a fresh
                // deferral per turn would stall it under sustained scrolling.
                // Later turns only yield the main actor.
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission() else { return }
                var start = ordered.startIndex
                while start < ordered.endIndex {
                    if start > ordered.startIndex { await Task.yield() }
                    guard let self, self.sessionContentPassIsCurrent(scan: scan, generation: generation)
                    else { return }
                    let end = min(start + self.sessionContentAdmissionTurn, ordered.endIndex)
                    files += self.admitSessionContentFiles(ordered[start..<end])
                    start = end
                }
                guard let self, self.sessionContentPassIsCurrent(scan: scan, generation: generation) else { return }
                guard !files.isEmpty else {
                    self.sessionContentTask = nil
                    self.sessionContentCheck = .finished
                    // IDs marked during preparation, outside this cohort.
                    self.startSessionContentChecks()
                    return
                }
                self.sessionContentCheck = .checking(done: 0, total: files.count)
            }
            for (offset, file) in files.enumerated() {
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                      !Task.isCancelled else { return }
                guard let self, !Task.isCancelled,
                      self.scanGeneration == scan,
                      self.sessionContentGeneration == generation else { return }
                // Undo or a recovery result since admission can make the file
                // ineligible; skipping it still counts toward the total.
                guard !self.admitSessionContentFiles([file.id]).isEmpty else {
                    self.sessionContentCheck = .checking(done: offset + 1, total: files.count)
                    continue
                }
                let cached = self.sessionContentProofs[file.id]
                let verify = self.sessionContentVerification
                let recordIndices = self.sessionRecoveryRecordIndicesByFileID[file.id] ?? []
                let isConfirmed = recordIndices.contains {
                    let record = self.sessionRecoveryEntries[$0]
                    return record.resolvedFileID == nil && self.sessionRecoveryConfirmations.contains(record.id)
                }
                // Only an untouched file takes the old decision on identity alone.
                // One with its own decision still needs a fingerprint.
                let isPhysicalOriginal = SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) && recordIndices.contains {
                    let record = self.sessionRecoveryEntries[$0]
                    return record.resolvedFileID == nil && record.entry.fileIdentity.map {
                        SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: file.scannedIdentity!)
                    } == true
                }
                let isOnCamera = self.camera != nil
                let worker = Task.detached(priority: .utility) {
                    // A stand-in can't be opened, and hashing would bring the whole file over the cable.
                    if isOnCamera {
                        guard let expected = file.scannedIdentity,
                              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
                            throw SessionContentVerifier.VerificationError.changedOrUnavailable
                        }
                        return SessionVerifiedFile.identity(expected)
                    }
                    if isConfirmed || isPhysicalOriginal {
                        return SessionVerifiedFile.identity(
                            try await SessionContentVerificationLane.shared.validateIdentity(file))
                    }
                    return SessionVerifiedFile.content(try await verify(file, cached))
                }
                let result = await withTaskCancellationHandler {
                    await worker.result
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled,
                      self.scanGeneration == scan,
                      self.sessionContentGeneration == generation,
                      !self.isFileOperationRunning,
                      !self.isPreparingForTermination,
                      case .ready = self.phase else { return }
                self.enqueueVerifiedContentResult(
                    VerifiedContentResult(file: file, result: result, recordIndices: recordIndices),
                    scan: scan, generation: generation, immediately: isConfirmed)
                self.sessionContentCheck = .checking(done: offset + 1, total: files.count)
            }
            guard let self, self.sessionContentGeneration == generation else { return }
            self.applyVerifiedContentResults()
            self.sessionContentTask = nil
            self.sessionContentCheck = .finished
            // Unrated fingerprints ride the next real save. Only newly proven
            // reviewed files need a checkpoint; never duplicate an optional
            // initial save or replace the existing coalescing authority.
            if self.contentResultsNeedCheckpoint {
                self.contentResultsNeedCheckpoint = false
                self.scheduleContentCheckpoint()
            }
            // An explicit restoration is immediate; prepare its portable
            // fingerprint afterward, while normal reviewing remains available.
            self.startSessionContentChecks()
        }
    }

    /// Whether a content pass may continue after a suspension: its owner,
    /// scan and the start gates still hold. Pause, file operations, folder
    /// transitions and Quit retire the pass through its generation.
    private func sessionContentPassIsCurrent(scan: UInt64, generation: UInt64) -> Bool {
        guard !Task.isCancelled, scanGeneration == scan, sessionContentGeneration == generation,
              !isFileOperationRunning, !isPreparingForTermination, case .ready = phase else { return false }
        return true
    }

    /// The files among `ids` that need a proof, in order. Ineligible IDs leave
    /// the pending set; IDs marked later stay pending for the next pass.
    private func admitSessionContentFiles(_ ids: some Sequence<String>) -> [PhotoFile] {
        var files: [PhotoFile] = []
        let items = self.items
        for id in ids {
            guard let index = itemIndexByFileID[id],
                  let file = Self.physicalFile(id: id, at: index, in: items), file.scannedIdentity != nil,
                  !sessionContentFailures.contains(id) else {
                sessionContentPendingFileIDs.remove(id)
                continue
            }
            let records = (sessionRecoveryRecordIndicesByFileID[id] ?? []).filter {
                sessionRecoveryEntries[$0].resolvedFileID == nil
            }
            let needsRecovery = records.contains { index in
                let record = sessionRecoveryEntries[index]
                if sessionRecoveryConfirmations.contains(record.id) { return true }
                guard !sessionRecoveryAttemptedIDs.contains(record.id) else { return false }
                return (record.entry.contentSHA256 != nil && camera == nil) || record.entry.fileIdentity.map {
                    SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: file.scannedIdentity!)
                } == true
            }
            if needsRecovery || (camera == nil && !SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
                && sessionContentProofs[id]?.identity != file.scannedIdentity) {
                files.append(file)
            } else {
                sessionContentPendingFileIDs.remove(id)
            }
        }
        return files
    }

    /// Pending IDs in serial proof order: files with recovery history (resolved
    /// or not) first, then ascending exact ID.
    nonisolated static func sessionContentCheckOrder(
        _ pending: Set<String>, history: [String: [Int]]
    ) -> [String] {
        let ids = Array(pending)
        return sessionContentCheckOrder(ids: ids, hasRecoveryHistory: ids.map { history[$0] != nil })
            .map { ids[$0] }
    }

    /// Serial proof order as positions into `ids`: files with recovery
    /// history first, then ascending exact ID. Pending IDs are unique, so the
    /// order is total and independent of the sorting algorithm. Keys are read
    /// once per file; hashing both sides in the comparator and moving whole
    /// `PhotoFile` values took 2.7 s for 200,000 files.
    nonisolated static func sessionContentCheckOrder(ids: [String], hasRecoveryHistory: [Bool]) -> [Int] {
        precondition(ids.count == hasRecoveryHistory.count)
        var order = Array(ids.indices)
        order.sort { left, right in
            hasRecoveryHistory[left] == hasRecoveryHistory[right]
                ? ids[left] < ids[right] : hasRecoveryHistory[left]
        }
        return order
    }

    private func applySessionRecovery(
        to scannedFile: PhotoFile, verified: SessionVerifiedFile, recordIndices: [Int]
    ) {
        guard !sessionRecoveryEntries.isEmpty,
              let itemIndex = itemIndexByFileID[scannedFile.id],
              items.indices.contains(itemIndex),
              let file = items[itemIndex].individualFiles.first(where: { $0.id == scannedFile.id }),
              file.scannedIdentity == verified.identity,
              SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) else { return }
        let candidates = recordIndices.filter { sessionRecoveryEntries[$0].resolvedFileID == nil }
        // Multiple generations at one path require selecting the intended one.
        let confirmed = candidates.filter { sessionRecoveryConfirmations.contains(sessionRecoveryEntries[$0].id) }
        let physical = candidates.filter { index in
            sessionRecoveryEntries[index].entry.fileIdentity.map {
                SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: verified.identity)
            } == true
        }
        let automatic = candidates.filter {
            guard let digest = sessionRecoveryEntries[$0].entry.contentSHA256 else { return false }
            return digest == verified.proof?.sha256
        }
        let choices = !confirmed.isEmpty ? confirmed : (!physical.isEmpty ? physical : automatic)
        guard choices.count == 1, let index = choices.first else { return }
        let entry = sessionRecoveryEntries[index].entry
        let oldDecision = items[itemIndex].ratingState
        let oldStars = items[itemIndex].starRatingState
        let oldColor = items[itemIndex].colorLabelState
        file.restoreMetadata(PhotoFileMetadataSnapshot(
            fileID: file.id, rating: Rating(rawValue: entry.rating) ?? .undecided,
            ratedAt: entry.ratedAt, starRating: entry.stars,
            starsChangedAt: entry.starsChangedAt, colorLabel: entry.colorLabel,
            colorChangedAt: entry.colorChangedAt
        ))
        // Organization origins describe the old physical file's location and
        // are deliberately not inherited by a copied/restored file.
        sessionRecoveryConfirmations.remove(sessionRecoveryEntries[index].id)
        objectWillChange.send()
        sessionRecoveryEntryStorage[index].resolvedFileID = file.id
        if confirmed.isEmpty { automaticallyRestoredSessionFiles += 1 }
        transitionRatingCount(from: oldDecision, to: items[itemIndex].ratingState)
        transitionStarCount(from: oldStars, to: items[itemIndex].starRatingState)
        transitionColorCount(from: oldColor, to: items[itemIndex].colorLabelState)
        publishMetadataMutation(.all, affectedFileIDs: [file.id], preservingCurrent: true)
        scheduleSave()
    }

    // MARK: - Session persistence

    private func markSessionChanged() {
        if sessionChangeGeneration < UInt64.max {
            sessionChangeGeneration += 1
        }
        // A sidecar-repair warning may truthfully describe the previous
        // durable generation, but it becomes misleading the instant the
        // photographer makes a new change. The scheduled save will publish a
        // fresh warning only if that newer snapshot actually fails.
        if retrySaveIsOptionalSidecarRepair {
            persistenceWarning = nil
        }
    }

    private func scheduleSave(markChanged: Bool = true) {
        if markChanged { markSessionChanged() }
        startSessionContentChecks()
        saveDebounce?.cancel()
        foregroundDeferredSaveTask?.cancel()
        foregroundDeferredSaveTask = nil
        saveTrailingGeneration &+= 1
        let trailingGeneration = saveTrailingGeneration
        let trailingWork = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.saveTrailingGeneration == trailingGeneration,
                      self.saveDebounce != nil else { return }
                self.foregroundDeferredSaveTask = Task { @MainActor [weak self] in
                    guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                          !Task.isCancelled, let self,
                          self.saveTrailingGeneration == trailingGeneration,
                          self.saveDebounce != nil else { return }
                    self.foregroundDeferredSaveTask = nil
                    self.performScheduledSave()
                }
            }
        }
        saveDebounce = trailingWork
        DispatchQueue.main.asyncAfter(
            deadline: .now() + saveTrailingDelay,
            execute: trailingWork
        )

        // A trailing debounce alone can postpone persistence forever while a
        // photographer rates continuously. Arm one fixed deadline for this
        // dirty cycle; later ratings replace only the trailing save.
        if saveDeadline == nil {
            saveCycleGeneration &+= 1
            let cycleGeneration = saveCycleGeneration
            let deadlineWork = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self,
                          self.saveCycleGeneration == cycleGeneration,
                          self.saveDeadline != nil else { return }
                    self.performScheduledSave()
                }
            }
            saveDeadline = deadlineWork
            DispatchQueue.main.asyncAfter(
                deadline: .now() + saveMaximumDelay,
                execute: deadlineWork
            )
        }
    }

    /// While culling, the next rating's save usually follows within seconds;
    /// let it carry these fingerprints instead of writing the sidecar twice.
    private func scheduleContentCheckpoint() {
        contentCheckpointPending = true
        // A save that has not captured its snapshot yet carries them already.
        guard saveDebounce == nil, !saveRequestedWhilePersistenceBusy,
              contentCheckpointWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.contentCheckpointWork = nil
            // A transition's barrier flushes the pending fingerprints itself.
            guard self.contentCheckpointPending, !self.isSessionTransitioning,
                  !self.isPreparingForTermination else { return }
            self.scheduleSave(markChanged: false)
        }
        contentCheckpointWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + contentCheckpointDelay, execute: work)
    }

    private func cancelContentCheckpoint() {
        contentCheckpointWork?.cancel()
        contentCheckpointWork = nil
        contentCheckpointPending = false
    }

    private func cancelScheduledSave() {
        foregroundDeferredSaveTask?.cancel()
        foregroundDeferredSaveTask = nil
        saveDebounce?.cancel()
        saveDeadline?.cancel()
        saveDebounce = nil
        saveDeadline = nil
        saveTrailingGeneration &+= 1
        saveCycleGeneration &+= 1
    }

    private func performScheduledSave() {
        cancelScheduledSave()
        guard activePersistenceSaveCount == 0 else {
            // Keep only the fact that a newer snapshot is needed. When slow or
            // removable storage finishes the current write, capture one fresh
            // latest snapshot instead of queueing an unbounded series of
            // intermediate 100,000-item payloads.
            saveRequestedWhilePersistenceBusy = true
            return
        }
        saveSession()
    }

    func saveSession() {
        cancelScheduledSave()
        guard let request = makeSaveRequest() else { return }
        saveRequestedWhilePersistenceBusy = false
        enqueuePersistenceSave(request)
    }

    /// Wait for any active checkpoint, then save only when the live session is
    /// newer than its last durable sidecar/backup snapshot. The app delegate
    /// uses this with AppKit's asynchronous termination handshake, so clean
    /// sessions start no redundant write and a last-second rating still
    /// reaches disk. An already-active checkpoint is always awaited.
    func saveSessionForTermination() async -> SessionPersistence.SaveResult? {
        // Bounded: a preparation job stops between files.
        await pinnedFolderPreparation.cancelAndWait()
        // Quitting while the legacy decision is visible is equivalent to
        // Close Folder: preserve the old snapshot and write nothing.
        guard !isLegacySessionMigrationConfirmationPresented else {
            return nil
        }
        return await persistCurrentSessionIfNeededBeforeDiscard()
    }

    /// Shared Close/Open/Rescan/Quit barrier. The caller first raises either
    /// `isSessionTransitioning` or `isPreparingForTermination`, so no mutation
    /// can arrive after the generation checked here.
    func persistCurrentSessionIfNeededBeforeDiscard() async
        -> SessionPersistence.SaveResult? {
        cancelScheduledSave()
        capturePinnedPosition()
        await flushPinnedPosition()
        await flushArchiveNavigation()

        // A checkpoint already in flight may contain the complete live
        // session. Await it before deciding whether another write is needed;
        // otherwise a transition duplicates slow removable-volume work and can show
        // a false failure after an identical snapshot was already secured.
        var awaitedResult: SessionPersistence.SaveResult?
        if activePersistenceSaveCount > 0,
           let task = pendingPersistenceTask {
            // This transition owns the final coalescing decision from here. The
            // completion observer must not enqueue a third write while this
            // method is suspended awaiting the current one.
            saveRequestedWhilePersistenceBusy = false
#if LOUPPE_TEST_SEAMS
            onAwaitingPersistenceCheckpointForTesting?()
#endif
            let outcome = await task.value
            applyPersistenceResult(outcome.result, request: outcome.request)
            awaitedResult = outcome.result
        }

        if persistenceRejectedInvalidSnapshot {
            return .rejectedInvalidSnapshot
        }

        if currentSessionIsDurable {
            // Decisions are durable; still write fingerprints proven since the
            // last snapshot. Their failure never blocks the transition.
            if contentCheckpointPending || contentResultsNeedCheckpoint, let request = makeSaveRequest() {
                let outcome = await enqueuePersistenceSave(request).value
                applyPersistenceResult(outcome.result, request: outcome.request)
                if outcome.result.canDiscardInMemoryState { return outcome.result }
            }
            return awaitedResult?.canDiscardInMemoryState == true
                ? awaitedResult
                : nil
        }

        if let request = makeSaveRequest() {
            let outcome = await enqueuePersistenceSave(request).value
            applyPersistenceResult(outcome.result, request: outcome.request)
            return outcome.result
        }

        if let awaitedResult {
            if awaitedResult.canDiscardInMemoryState
                || awaitedResult == .rejectedInvalidSnapshot {
                return awaitedResult
            }
        }

        if let request = retrySaveRequest,
           !retrySaveIsOptionalSidecarRepair {
            let retry = refreshedSaveRequest(from: request)
            let outcome = await enqueuePersistenceSave(retry).value
            applyPersistenceResult(outcome.result, request: outcome.request)
            return outcome.result
        }
        return nil
    }

    /// AppKit remains interactive while `.terminateLater` awaits persistence.
    /// Hold this barrier before the final snapshot so no rating can arrive
    /// after the snapshot that authorizes Quit.
    func beginTerminationPreparation() {
        capturePinnedPosition()
        photosOpeningTask?.cancel()
        pauseQualityCueAnalysis()
        pauseSessionContentChecks()
        isPreparingForTermination = true
        cancelNeighbourPrefetch()
        cancelMetadataIndexCommits()
        pinnedFolderPreparation.cancel()
    }

    /// Called only when the photographer cancels Quit after a failed save.
    func cancelTerminationPreparation() {
        isPreparingForTermination = false
        prefetchAroundCurrent()
        startQualityCueAnalysis()
        startSessionContentChecks()
        if case .welcome = phase { pinnedFolderPreparation.welcomeDidAppear() }
    }

    /// Retry the newest live snapshot, or the exact snapshot retained after a
    /// failed Close Folder. Success clears the warning automatically.
    func retryPersistence() {
        guard canRetryPersistence else { return }
        cancelScheduledSave()
        if let request = makeSaveRequest() {
            enqueuePersistenceSave(request)
        } else if let request = retrySaveRequest {
            enqueuePersistenceSave(refreshedSaveRequest(from: request))
        }
    }

    private struct SaveRequest: Sendable {
        let folder: URL
        let payload: SavePayload
        let sequence: UInt64
        let access: SessionPersistence.AccessContext
        let changeGeneration: UInt64
        let photosDecisions: [String: PhotosReviewDecision]?

        func materialized() -> SaveRequest {
            guard case .capture(let capture) = payload else { return self }
            return SaveRequest(
                folder: folder,
                payload: .session(capture.makeSession()),
                sequence: sequence,
                access: access,
                changeGeneration: changeGeneration,
                photosDecisions: photosDecisions
            )
        }
    }

    private enum SavePayload: Sendable {
        case capture(SessionSnapshotCapture)
        case session(SessionFile)
    }

    private struct SaveOutcome: Sendable {
        let request: SaveRequest
        let result: SessionPersistence.SaveResult
    }

    @discardableResult
    private func enqueuePersistenceSave(
        _ request: SaveRequest
    ) -> Task<SaveOutcome, Never> {
        // Any explicitly enqueued snapshot is at least as fresh as the
        // coalesced request from the live store. It therefore satisfies that
        // marker; leaving it set could start an unawaited redundant write
        // after Open, Close, or Quit has already crossed its save barrier.
        saveRequestedWhilePersistenceBusy = false
        activePersistenceSaveCount += 1
        let task = Task.detached { [persistence, photosDecisions] in
            let prepared = request.materialized()
            guard case .session(let session) = prepared.payload else {
                preconditionFailure("materialized save request has no session")
            }
            let result: SessionPersistence.SaveResult
            if let decisions = request.photosDecisions {
                do {
                    let saved = try await photosDecisions.save(decisions,
                        writerID: request.access.id, sequence: request.sequence)
                    result = saved ? .savedToSidecar : .superseded
                } catch {
                    result = .failed(.init(sidecar: .other, backup: .other))
                }
            } else {
                result = await persistence.save(
                    session, for: request.folder, sequence: request.sequence, access: request.access)
            }
            return SaveOutcome(request: prepared, result: result)
        }
        pendingPersistenceTask = task
        Task { @MainActor [weak self] in
            let outcome = await task.value
            self?.persistenceSaveDidComplete(
                outcome.result,
                request: outcome.request
            )
        }
        return task
    }

    private func persistenceSaveDidComplete(
        _ result: SessionPersistence.SaveResult,
        request: SaveRequest
    ) {
        activePersistenceSaveCount = max(0, activePersistenceSaveCount - 1)
        if activePersistenceSaveCount == 0 {
            pendingPersistenceTask = nil
        }
        applyPersistenceResult(result, request: request)
        guard activePersistenceSaveCount == 0,
              saveRequestedWhilePersistenceBusy else { return }
        saveRequestedWhilePersistenceBusy = false
        saveSession()
    }

    private func applyPersistenceResult(
        _ result: SessionPersistence.SaveResult,
        request: SaveRequest
    ) {
        guard request.sequence >= latestReportedSaveSequence else { return }
        if let folder = sourceFolder,
           folder.standardizedFileURL != request.folder.standardizedFileURL {
            return
        }
        let appliesToLiveSession =
            persistenceGenerationAccessID == request.access.id
        let appliesToRetainedRetry = persistenceGenerationAccessID == nil
            && sourceFolder == nil
            && retrySaveRequest?.access.id == request.access.id
        guard appliesToLiveSession || appliesToRetainedRetry else { return }
        guard result != .superseded else { return }
        latestReportedSaveSequence = request.sequence
        let liveRequestWasAlreadyDurable = appliesToLiveSession
            && durableSessionChangeGeneration.map {
                $0 >= request.changeGeneration
            } == true
        let requestWasAlreadyDurable = liveRequestWasAlreadyDurable || (
            appliesToRetainedRetry && retrySaveIsOptionalSidecarRepair
        )
        let liveSessionHasNewerChanges = appliesToLiveSession
            && sessionChangeGeneration > request.changeGeneration

        switch result {
        case .savedToSidecar:
            recordDurableGeneration(for: request)
            retrySaveRequest = nil
            retrySaveIsOptionalSidecarRepair = false
            persistenceWarning = nil
            persistenceRejectedInvalidSnapshot = false
        case .savedToBackup(let sidecarFailure):
            recordDurableGeneration(for: request)
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = true
            persistenceRejectedInvalidSnapshot = false
            guard !liveSessionHasNewerChanges else {
                persistenceWarning = nil
                return
            }
            switch sidecarFailure {
            case .permissionDenied:
                persistenceWarning = L10n.text("This folder is read-only. Your ratings are safe in Louppe's backup, but not beside the photos. Restore write access, then retry.")
            case .outOfSpace:
                persistenceWarning = L10n.text("The media volume is out of space. Your ratings are safe in Louppe's backup, but not beside the photos. Free some space, then retry.")
            case .volumeUnavailable:
                persistenceWarning = L10n.text("The media volume is unavailable. Your ratings are safe in Louppe's backup. Reconnect it, then retry.")
            case .busy:
                persistenceWarning = L10n.text("Another Louppe window is saving this folder. Your ratings are safe in Louppe's backup. Retry in a moment.")
            case .encoding, .snapshotTooLarge, .other:
                persistenceWarning = L10n.text("Your ratings are safe in Louppe's backup, but the folder session file couldn't be updated. Retry when the folder is available.")
            }
        case .failed(let failure):
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = requestWasAlreadyDurable
            persistenceRejectedInvalidSnapshot = false
            if requestWasAlreadyDurable && liveSessionHasNewerChanges {
                persistenceWarning = nil
            } else if requestWasAlreadyDurable {
                persistenceWarning = optionalSidecarRepairWarning(
                    sidecarFailure: failure.sidecar
                )
            } else if failure.sidecar == .snapshotTooLarge
                        || failure.backup == .snapshotTooLarge {
                persistenceWarning = L10n.text("Your latest ratings are not saved: the session is too large to reopen. Both saved copies remain untouched. Keep this session open and contact Alex.")
            } else if failure.sidecar == .busy || failure.backup == .busy {
                persistenceWarning = L10n.text("Another Louppe window is saving this folder. Your latest ratings are not saved yet. Retry in a moment.")
            } else if failure.sidecar == .outOfSpace || failure.backup == .outOfSpace {
                persistenceWarning = L10n.text("Your latest ratings are not saved because the disk is full. Free some space and retry before closing Louppe.")
            } else if failure.sidecar == .permissionDenied
                        && failure.backup == .permissionDenied {
                persistenceWarning = L10n.text("Your latest ratings are not saved because Louppe cannot write to the folder or its backup location. Fix the permissions and retry.")
            } else if failure.sidecar == .volumeUnavailable
                        && failure.backup == .volumeUnavailable {
                persistenceWarning = L10n.text("Your latest ratings are not saved because the storage volume is unavailable. Reconnect it and retry before closing Louppe.")
            } else {
                persistenceWarning = L10n.text("Your latest ratings are not saved. Retry before closing Louppe.")
            }
        case .rejectedInvalidSnapshot:
            retrySaveRequest = nil
            retrySaveIsOptionalSidecarRepair = false
            persistenceRejectedInvalidSnapshot = true
            persistenceWarning = L10n.text("Louppe rejected an inconsistent snapshot before it could replace either saved copy. Keep this session open and report the problem.")
        case .sourceFolderChanged:
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = requestWasAlreadyDurable
            persistenceRejectedInvalidSnapshot = false
            if requestWasAlreadyDurable {
                persistenceWarning = liveSessionHasNewerChanges
                    ? nil
                    : L10n.text("No new ratings are waiting to be saved. The folder or card changed; its session file remains untouched. Reconnect the original to repair it.")
            } else {
                persistenceWarning = L10n.text("The folder or card changed before saving. Both saved copies remain untouched. Reconnect the original, then retry saving.")
            }
        case .sidecarChanged:
            retrySaveRequest = request
            retrySaveIsOptionalSidecarRepair = requestWasAlreadyDurable
            persistenceRejectedInvalidSnapshot = false
            if requestWasAlreadyDurable {
                persistenceWarning = liveSessionHasNewerChanges
                    ? nil
                    : L10n.text("No new ratings are waiting to be saved. The session file changed outside Louppe and remains untouched. Restore the version you want before repair.")
            } else {
                persistenceWarning = L10n.text("The session file changed outside Louppe. Both versions remain untouched. Restore the version you want, then retry saving.")
            }
        case .superseded:
            break
        }
    }

    private func optionalSidecarRepairWarning(
        sidecarFailure: SessionPersistence.FailureReason
    ) -> String {
        switch sidecarFailure {
        case .permissionDenied:
            return L10n.text("No new ratings are waiting to be saved. The folder session file is still read-only; restore write access to repair it.")
        case .outOfSpace:
            return L10n.text("No new ratings are waiting to be saved. The folder session file couldn't be repaired because the media volume is full.")
        case .volumeUnavailable:
            return L10n.text("No new ratings are waiting to be saved. Reconnect the media volume to repair its folder session file.")
        case .busy:
            return L10n.text("No new ratings are waiting to be saved. Another Louppe window is using this folder; retry the sidecar repair in a moment.")
        case .encoding, .snapshotTooLarge, .other:
            return L10n.text("No new ratings are waiting to be saved. The folder session file still couldn't be repaired.")
        }
    }

    private func recordDurableGeneration(for request: SaveRequest) {
        guard persistenceGenerationAccessID == request.access.id else { return }
        durableSessionChangeGeneration = max(
            durableSessionChangeGeneration ?? 0,
            request.changeGeneration
        )
    }

    private var currentSessionIsDurable: Bool {
        guard let access = persistenceAccess,
              persistenceGenerationAccessID == access.id,
              let durableSessionChangeGeneration else { return false }
        return durableSessionChangeGeneration >= sessionChangeGeneration
    }

    private func refreshedSaveRequest(from request: SaveRequest) -> SaveRequest {
        guard case .session(var session) = request.payload else {
            preconditionFailure("retry request has no completed session")
        }
        session.scannedAt = Date()
        saveSequence &+= 1
        return SaveRequest(
            folder: request.folder,
            payload: .session(session),
            sequence: saveSequence,
            access: request.access,
            changeGeneration: request.changeGeneration,
            photosDecisions: request.photosDecisions
        )
    }

    /// Freeze only the shared mutable metadata at the generation boundary.
    /// Entry construction, missing-file reconciliation, encoding, and I/O run
    /// outside the main actor while this exact captured generation is retained
    /// for failures and retry.
    private func makeSaveRequest() -> SaveRequest? {
        guard let folder = sourceFolder,
              let access = persistenceAccess,
              !isLegacySessionMigrationConfirmationPresented,
              case .ready = phase else { return nil }
        let capture = SessionSnapshotCapture(
            sourcePath: folder.path,
            items: items,
            retainedEntries: retainedMissingSessionEntries,
            originPaths: organizationOriginFolderPathBytesByFileID,
            contentProofs: sessionContentProofs,
            recoveryEntries: sessionRecoveryEntries
        )
        sessionContentCapturedProofs = sessionContentProofs
        cancelContentCheckpoint()
        contentResultsNeedCheckpoint = false
        saveSequence &+= 1
        return SaveRequest(
            folder: folder,
            payload: .capture(capture),
            sequence: saveSequence,
            access: access,
            changeGeneration: sessionChangeGeneration,
            photosDecisions: photosBatch.map { batch in
                var decisions: [String: PhotosReviewDecision] = [:]
                for item in items {
                    for file in item.individualFiles {
                        if let id = batch.assetIDsByPath[file.url.path] {
                            decisions[id] = PhotosReviewDecision(file.metadataSnapshot)
                        }
                    }
                }
                return decisions
            }
        )
    }

    // MARK: - Pinned folders and browsing positions

    var currentPinnedFolderID: UUID? {
        guard photosBatch == nil, fileSelection == nil,
              let identity = persistenceAccess?.folderIdentity else { return nil }
        return pinnedFolders.folders.first { $0.identity.matches(identity) }?.id
    }

    var canPinCurrentFolder: Bool {
        guard case .ready = phase else { return false }
        return photosBatch == nil && camera == nil && fileSelection == nil && sourceFolder != nil && persistenceAccess != nil
            && !isFileOperationRunning && !isSessionTransitioning && !isPreparingForTermination
    }

    func toggleCurrentFolderPin() {
        guard canPinCurrentFolder, let folder = sourceFolder,
              let source = persistenceAccess?.folderIdentity else { return }
        let identity = PinnedFolderIdentity(source: source)
        let id = currentPinnedFolderID
        let authorityURL = sourceFolderAccess?.makeReadAuthority().authorizedURL ?? folder
        let lease = sourceFolderAccess?.makeIndependentAccess()
        Task { @MainActor in
            defer { lease?.stop() }
            if let id { _ = await pinnedFolders.unpin(id: id) }
            else if await pinnedFolders.pin(url: authorityURL, expectedIdentity: identity) != nil {
                capturePinnedPosition()
                await flushPinnedPosition()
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

    private func capturePinnedPosition() {
        guard case .ready = phase, !itemStructureNeedsRebuild, photosBatch == nil,
              currentPinnedFolderID != nil, let source = persistenceAccess?.folderIdentity,
              let item = currentItem, let identity = item.primaryFile.scannedIdentity else { return }
        let folderIdentity = PinnedFolderIdentity(source: source)
        let position = PinnedFolderPosition(
            current: PinnedFolderFileAnchor(physicalFileID: item.primaryFile.id, identity: identity),
            browser: pinnedViewportReceipts[.browser] ?? pendingPinnedViewport(for: .browser),
            grid: pinnedViewportReceipts[.grid] ?? pendingPinnedViewport(for: .grid))
        pinnedPositionSequence &+= 1
        let pending = PendingPinnedPosition(identity: folderIdentity, position: position, sequence: pinnedPositionSequence)
        if let index = pendingPinnedPositions.firstIndex(where: { $0.identity == folderIdentity }) {
            pendingPinnedPositions[index] = pending
        } else if pendingPinnedPositions.count < PinnedFoldersPersistence.maximumRecords {
            pendingPinnedPositions.append(pending)
        } else {
            pinnedFolders.reportPositionFailure()
        }
    }

    private func pendingPinnedViewport(for surface: OpeningViewportSurface) -> PinnedFolderViewport? {
        guard let receipt = openingViewportReceipts[surface],
              let index = itemIndexByFileID[receipt.physicalFileID], items.indices.contains(index),
              let file = items[index].individualFiles.first(where: { $0.id == receipt.physicalFileID }),
              let identity = file.scannedIdentity else { return nil }
        return PinnedFolderViewport(anchor: .init(physicalFileID: file.id, identity: identity), topOffset: receipt.topOffset)
    }

    private func schedulePinnedPositionSave() {
        capturePinnedPosition()
        schedulePinnedPositionFlush()
    }

    private func schedulePinnedPositionFlush() {
        guard !pendingPinnedPositions.isEmpty, pinnedPositionTask == nil else { return }
        // One fixed coalescing deadline; continuous scrolling cannot defer forever.
        pinnedPositionTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await self?.flushPinnedPosition()
        }
    }

    private func flushPinnedPosition() async {
        pinnedPositionTask?.cancel()
        pinnedPositionTask = nil
        // A checkpoint owns a finite latest sequence. Joining an older batch
        // must still attempt this captured position before Close/Quit returns.
        let targetSequence = pinnedPositionSequence
        var attempted: Set<UInt64> = []
        while true {
            if let existing = pinnedPositionFlushTask {
                let existingID = pinnedPositionFlushID
                await existing.value
                if pinnedPositionFlushID == existingID {
                    pinnedPositionFlushTask = nil
                    pinnedPositionFlushID = nil
                }
                continue
            }
            let snapshots = pendingPinnedPositions.filter {
                $0.sequence <= targetSequence && !attempted.contains($0.sequence)
            }
            guard !snapshots.isEmpty else { break }
            attempted.formUnion(snapshots.map(\.sequence))
            let id = UUID()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                for snapshot in snapshots {
                    if await self.pinnedFolders.savePosition(snapshot.position, for: snapshot.identity),
                       let index = self.pendingPinnedPositions.firstIndex(where: {
                           $0.identity == snapshot.identity && $0.sequence == snapshot.sequence
                       }) {
                        self.pendingPinnedPositions.remove(at: index)
                    }
                }
            }
            pinnedPositionFlushTask = task
            pinnedPositionFlushID = id
            await task.value
            if pinnedPositionFlushID == id {
                pinnedPositionFlushTask = nil
                pinnedPositionFlushID = nil
            }
        }
        // A persistent failure is attempted only once per finite checkpoint.
        // Later captures keep their normal coalesced deadline.
        if pendingPinnedPositions.contains(where: { $0.sequence > targetSequence }) {
            schedulePinnedPositionFlush()
        }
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

    // MARK: - Recent folders

    /// The list is normally ready before the first window. A sleeping drive or
    /// a server that doesn't answer adds its folders later instead of holding
    /// launch or the other folders.
    private func loadRecents() {
        resolveRecents(recents.unlisted, holdingLaunch: true)
        // A folder on a drive that wasn't connected comes back with the drive.
        recentsVolumeObserver = pinnedFolders.volumeEvents.sink { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // One being looked for now may have missed the change.
                self.recentsToResolveAgain = self.recentsBeingResolved
                if case .unmounted(let volumeURL) = event {
                    if let volumeURL { self.recents.hide(onVolumeAt: volumeURL) }
                    self.recentFolders = self.recents.folders
                    return
                }
                self.resolveRecents(self.recents.unlisted.filter { !self.recentsBeingResolved.contains($0) })
            }
        }
    }

    private func resolveRecents(_ entries: [SecurityScopedFolderBookmarks.Entry], holdingLaunch: Bool = false) {
        guard !entries.isEmpty else { return }
        recentsBeingResolved += entries
        let operations = recentFolderOperations
        // Nil once launch stopped waiting: later results arrive one by one.
        let early = OSAllocatedUnfairLock<[SecurityScopedFolderBookmarks.ResolvedRecent]?>(
            initialState: holdingLaunch ? [] : nil)
        let group = DispatchGroup()
        for entry in entries {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { [weak self] in
                let resolved = SecurityScopedFolderBookmarks.resolve(entry, operations: operations)
                let isLate = early.withLock { results in
                    results?.append(resolved)
                    return results == nil
                }
                if isLate { Task { @MainActor [weak self] in self?.finishResolvingRecents([resolved]) } }
            }
        }
        guard holdingLaunch else { return }
        _ = group.wait(timeout: .now() + .milliseconds(100))
        finishResolvingRecents(early.withLock { results in
            defer { results = nil }
            return results ?? []
        })
        pendingRecentCount = recentsBeingResolved.count
    }

    /// Returns at once unless a stored folder is still slow to resolve, and
    /// gives up on one that doesn't answer.
    func waitForRecents(upTo limit: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + limit
        while !recentsBeingResolved.isEmpty, !Task.isCancelled, .now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func finishResolvingRecents(_ results: [SecurityScopedFolderBookmarks.ResolvedRecent]) {
        var again: [SecurityScopedFolderBookmarks.Entry] = []
        for resolved in results {
            recents.apply(resolved)
            if let index = recentsBeingResolved.firstIndex(of: resolved.stored) { recentsBeingResolved.remove(at: index) }
            if let index = recentsToResolveAgain.firstIndex(of: resolved.stored) {
                recentsToResolveAgain.remove(at: index)
                again.append(resolved.refreshed)
            }
        }
        recents.store(to: reviewDefaults)
        resolveRecents(again)
        let pending = min(pendingRecentCount, recentsBeingResolved.count)
        if pendingRecentCount != pending { pendingRecentCount = pending }
        if recentFolders != recents.folders { recentFolders = recents.folders }
    }

    private func addToRecents(_ url: URL) {
        guard !LouppeLaunchEnvironment.isBackgroundLaunch() else { return }
        recents.open(url, operations: recentFolderOperations)
        recents.store(to: reviewDefaults)
        recentFolders = recents.folders
    }

    // MARK: - Going back to the welcome screen

    func closeSession() {
        sourceOpenRequestGeneration &+= 1
        if hasXMPPublicationSessionState {
            guard !isSessionTransitioning,
                  activeFileOperation == nil,
                  !isPreparingForTermination else { return }
            isSessionTransitioning = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.cancelAndAwaitXMPPublication()
                self.isExportPresented = false
                self.isSessionTransitioning = false
                self.closeSession()
            }
            return
        }
        guard !isFileOperationRunning else { return }
        if case .scanning = phase {
            // No authoritative items or persistence access exist during opening.
            // Retire the generation synchronously so queued preview/final callbacks
            // cannot publish between Cancel/Close and an asynchronous save barrier.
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
        invalidateDuplicateBurstAnalysis(rebuildLayout: false)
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
        cancelNeighbourPrefetch()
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
        isLegacySessionMigrationConfirmationPresented = false
        legacySessionMigrationMissingFileCount = 0
        legacySessionMigrationUsesUnownedBackup = false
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
        undoStack = []
        setSelectionIndices([])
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
