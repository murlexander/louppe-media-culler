import Foundation
import OSLog

struct SessionOpeningPreparation: Sendable {
    let restoration: SessionOpeningRestoration
    let physicalPairs: [(raw: PhotoFile, jpeg: PhotoFile)]
    let facets: SessionOpeningFacets
    let persistenceResult: SessionPersistence.ReadResult
    let preparedIndex: PreparedSessionIndex
    let preparedSort: PhotoSort
    let folderIndex: ArchiveFolderIndex?
    /// Optional metadata-cache update, run after Ready. Nil for Photos.
    var metadataCommit: SessionOpeningMetadataCommit? = nil
    /// The final file, folder and root barrier. A caller that awaits any other
    /// work after `prepare` returns must run it immediately before publication.
    /// Nil for Photos, which has no physical files.
    var finalBarrier: (@Sendable (_ isCancelled: @Sendable () -> Bool) throws -> Void)? = nil
    /// `FolderScanner.Inventory.leftOut`, for the review's notice.
    var leftOut = LeftOutItems()
}

/// The optional `ArchiveMetadataIndex` update from one validated opening.
/// Its entries carry the identities the final barrier verified, so a file
/// replaced afterwards can never hit them; no source barrier follows. Run it
/// off the main actor after Ready: it compares, encodes and writes the cache,
/// and never affects decisions, saving or file operations.
struct SessionOpeningMetadataCommit: Sendable {
    let index: ArchiveMetadataIndex
    let items: [PhotoItem]
    var recheck: SessionOpeningMetadataRecheck? = nil
    var willCommitForTesting: (@Sendable () -> Void)? = nil
    /// The folder was remembered by a schema that may lack locations.
    var checksLocations: Bool { recheck != nil && index.snapshotReason == .priorSchema }

    /// Returns true when cache I/O was attempted.
    @discardableResult
    func run(isCancelled: @Sendable () -> Bool) -> Bool {
        guard recheck == nil, !isCancelled() else { return false }
        willCommitForTesting?()
        var notedUse = false
        let prepared = index.prepareCommit(items, isCancelled: isCancelled, onUnchanged: {
            notedUse = index.noteUsed(isCancelled: isCancelled)
        })
        return prepared?.commit(isCancelled: isCancelled) ?? notedUse
    }
}

/// Only an OS-only snapshot mismatch opts into this job. Results stay private
/// until every reused observation has been reread and the source barrier passes.
struct SessionOpeningMetadataRecheck: Sendable {
    let inventory: FolderScanner.Inventory
    let folderIdentity: SessionPersistence.SourceFolderIdentity
    let metadataReader: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?
    let foregroundWork: ForegroundWorkCoordinator

    struct Result: Sendable {
        let items: [PhotoItem]
        let changedFiles: [String: PhotoFile]
        /// The changed files where something besides the location differs.
        let otherwiseChangedIDs: Set<String>
        /// Files that were gone or changing, so what they hold now wasn't learned.
        let missedIDs: Set<String>
    }

    func run(index: ArchiveMetadataIndex, items: [PhotoItem],
             isCancelled: @Sendable () -> Bool) throws -> Result {
        var refreshed: [String: PhotoFile] = [:]
        var changed: [String: PhotoFile] = [:]
        var otherwiseChanged: Set<String> = []
        var skipped: Set<String> = []
        var missed: Set<String> = []
        for item in inventory.items {
            for file in item.individualFiles {
                if isCancelled() { throw CancellationError() }
                guard let reused = index.metadata(for: file) else { continue }
                do {
                    let fresh = try FolderScanner.recheckMetadata(for: file, index: index,
                        metadataReader: metadataReader, foregroundWork: foregroundWork, isCancelled: isCancelled)
                    refreshed[file.id] = fresh
                    let metadata = ArchiveMetadataIndex.Metadata(fresh)
                    if metadata != reused {
                        changed[file.id] = fresh
                        if !metadata.differsOnlyInLocation(from: reused) { otherwiseChanged.insert(file.id) }
                    }
                } catch FolderScanner.ScanError.fileChangedDuringMetadataLoad {
                    skipped.insert(file.id)
                }
            }
        }
        // A changed/missing file costs only its own next-opening cache miss.
        // Keep the complete directory and opened-root barriers fatal below.
        let volumes = FileOperationJournal.VolumeLookup()
        func validated(_ file: PhotoFile) throws -> PhotoFile? {
            guard !skipped.contains(file.id) else { return nil }
            let fresh = refreshed[file.id] ?? file
            do {
                try FolderScanner.validateScannedIdentities([PhotoItem(primaryFile: fresh)],
                    isCancelled: isCancelled, volumes: volumes)
                return fresh
            } catch FolderScanner.ScanError.filesChangedDuringScan {
                if changed.removeValue(forKey: file.id) != nil { missed.insert(file.id) }
                return nil
            }
        }
        let ready = try items.compactMap { item -> PhotoItem? in
            let primary = try validated(item.primaryFile)
            let paired = try item.pairedFile.flatMap { try validated($0) }
            if let primary { return PhotoItem(primaryFile: primary, pairedFile: paired) }
            return paired.map { PhotoItem(primaryFile: $0) }
        }
        try FolderScanner.validateDirectories(in: inventory, isCancelled: isCancelled)
        guard !isCancelled() else { throw CancellationError() }
        guard folderIdentity.matches(folder: inventory.root) else {
            throw FolderScanner.ScanError.filesChangedDuringScan
        }
        return Result(items: ready, changedFiles: changed, otherwiseChangedIDs: otherwiseChanged,
                      missedIDs: missed.union(skipped))
    }
}

/// One part of the derived stage fills each field.
private final class DerivedResults: @unchecked Sendable {
    var pairs: [(raw: PhotoFile, jpeg: PhotoFile)] = []
    var facets: SessionOpeningFacets?
    var index = PreparedSessionIndex()
    var folders: ArchiveFolderIndex?
}

/// Whole-opening I/O boundary, also used for fault injection and profiling.
/// Only its complete result may enter the session's save/mutation authority.
enum SessionOpeningWorker {
    struct Hooks: Sendable {
        var willBeginStage: @Sendable (SessionOpeningStage) throws -> Void = { _ in }
        var beforeEnumeratingURL: (@Sendable (URL) throws -> Void)? = nil
        var metadataReader: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil
        var metadataIndex: ArchiveMetadataIndex? = nil
        var foregroundWork: ForegroundWorkCoordinator = .shared
        /// Replaces the volume lookup of every identity barrier pass.
        var volumeResolver: FileOperationJournal.VolumeLookup.Resolver? = nil
        /// Runs inside the post-Ready metadata-cache commit, before any work.
        var willCommitMetadataIndex: (@Sendable () -> Void)? = nil
        /// SessionStore runs this after loading pin positions and folder
        /// memory, just before the final barrier.
        var didLoadOpeningStateForTesting: (@Sendable () -> Void)? = nil
        #if LOUPPE_TEST_SEAMS
        /// Replaces live bookmark resolution and scope for ancestor grants.
        var nestedSessionGrantAccess: NestedSessionMerge.GrantAccess? = nil
        /// Runs before each foreign sidecar read; throwing makes it unreadable.
        var willReadNestedSession: (@Sendable (URL) throws -> Void)? = nil
        #endif
    }

    static func prepare(
        folder: URL,
        pairingMode: RawJPEGPairingMode,
        expectedPinnedIdentity: PinnedFolderIdentity? = nil,
        persistence: any SessionPersistenceClient,
        sort: PhotoSort = PhotoSort(),
        isGroupingEnabled: Bool = true,
        legacySidecarRelocationAuthorization: SessionPersistence.LegacySidecarRelocationAuthorization? = nil,
        replaceSavedSession: Bool = false,
        recorder: SessionOpeningRecorder,
        allowsPreview: Bool = true,
        photosBatch: PhotosReviewBatch? = nil,
        selection: FileSelection? = nil,
        preview: (@Sendable (OpeningSessionSnapshot) async -> Void)? = nil,
        metadataReady: (@Sendable (OpeningMetadataUpdate) -> Void)? = nil,
        metadataInterest: OpeningMetadataInterest? = nil,
        nestedSessions: NestedSessionMerge.Environment? = NestedSessionMerge.Environment(),
        /// The caller reads more first and then runs `finalBarrier` itself.
        leavesFinalBarrier: Bool = false,
        hooks: Hooks = Hooks()
    ) async throws -> SessionOpeningPreparation {
        let cancelFlag = CancelFlag()
        return try await withTaskCancellationHandler {
            func checkpoint(_ stage: SessionOpeningStage) throws {
                if cancelFlag.isSet { throw CancellationError() }
                try hooks.willBeginStage(stage)
                if cancelFlag.isSet { throw CancellationError() }
                recorder.progress(stage, completed: 0)
            }
            try checkpoint(.folderIdentity)
            let identity = try recorder.measure(.folderIdentity) {
                try SessionPersistence.SourceFolderIdentity.capture(at: folder)
            }
            guard expectedPinnedIdentity?.matches(identity) != false else {
                throw FolderScanner.ScanError.filesChangedDuringScan
            }
            if let reviewItems = photosBatch?.reviewItems {
                recorder.setCounts(physical: 0, items: reviewItems.count)
                // Membership is complete even when every image is cloud-only.
                // No folder scan, EXIF read, physical identity or original request.
                let saved = await persistence.read(for: folder, folderIdentity: identity,
                    legacySidecarRelocationAuthorization: nil)
                let restoration = try SessionOpeningRestoration.prepare(scanned: reviewItems,
                    url: folder, persistenceResult: saved, replaceSavedSession: false,
                    isCancelled: { cancelFlag.isSet })
                let facets = SessionOpeningFacets(items: reviewItems, isCancelled: { cancelFlag.isSet })
                var index = PreparedSessionIndex()
                index.rebuildItems(reviewItems, sort: sort, subfolderGroupIDs: facets.subfolderGroupIDs)
                try Task.checkCancellation()
                guard !cancelFlag.isSet else { throw CancellationError() }
                guard identity.matches(folder: folder) else {
                    throw FolderScanner.ScanError.filesChangedDuringScan
                }
                return SessionOpeningPreparation(restoration: restoration, physicalPairs: [],
                    facets: facets, persistenceResult: saved, preparedIndex: index, preparedSort: sort, folderIndex: nil)
            }
            // Every exit cancels and awaits this child, so its read never
            // outlives the caller's folder lease.
            async let preparedRead = persistence.prepareRead(for: folder)
            let metadataIndex = hooks.metadataIndex ?? (hooks.metadataReader == nil
                ? ArchiveMetadataIndex(folder: folder, folderIdentity: identity, allowsOSBuildReuse: selection == nil, isCancelled: { cancelFlag.isSet }) : nil)
            recorder.recordMetadataSnapshot(metadataIndex?.snapshotReason ?? .none)
            var didPublishCachedPreview = false
            if allowsPreview, expectedPinnedIdentity != nil, let preview, let metadataIndex {
                let cached = try metadataIndex.openingItems(pairingMode: pairingMode, isCancelled: { cancelFlag.isSet })
                if !cached.isEmpty {
                    guard identity.matches(folder: folder) else { throw FolderScanner.ScanError.filesChangedDuringScan }
                    try checkpoint(.previewPublication)
                    let started = ProcessInfo.processInfo.systemUptime
                    await preview(OpeningSessionSnapshot(items: cached, isCached: true,
                                                       rootIdentity: identity))
                    recorder.record(.previewPublication, seconds: ProcessInfo.processInfo.systemUptime - started)
                    didPublishCachedPreview = true
                    if cancelFlag.isSet { throw CancellationError() }
                }
            }
            let inventory = try FolderScanner.discoverInventory(
                folder, pairingMode: pairingMode,
                // The post-Ready recheck needs the bare files' own dates.
                metadataIndex: metadataIndex?.needsOSBuildRecheck == false ? metadataIndex : nil,
                isCancelled: { cancelFlag.isSet },
                recorder: recorder, beforeEnumeratingURLForTesting: hooks.beforeEnumeratingURL,
                stageWillBegin: checkpoint, onlyNames: selection?.names
            )
            /// One complete identity pass: every physical file, every folder
            /// (empty ones included) and a fresh check of the opened folder.
            /// Each pass looks volumes up afresh, once per device number.
            func identityBarrier(_ items: [PhotoItem]) throws {
                let isCancelled: @Sendable () -> Bool = { cancelFlag.isSet }
                try FolderScanner.validateScannedIdentities(items, isCancelled: isCancelled,
                    volumes: .init(resolver: hooks.volumeResolver))
                try FolderScanner.validateDirectories(in: inventory, isCancelled: isCancelled,
                    volumes: .init(resolver: hooks.volumeResolver))
                guard identity.matches(folder: folder) else {
                    throw FolderScanner.ScanError.filesChangedDuringScan
                }
            }
            // Files and folders were captured during discovery; the preview
            // and final barriers recheck them. The opened folder itself is
            // rechecked here, before its sidecar is read.
            guard identity.matches(folder: folder) else {
                throw FolderScanner.ScanError.filesChangedDuringScan
            }
            try checkpoint(.persistenceRead)
            let readStart = ProcessInfo.processInfo.systemUptime
            let saved = await persistence.read(
                for: folder, folderIdentity: identity,
                legacySidecarRelocationAuthorization: legacySidecarRelocationAuthorization,
                prepared: await preparedRead
            )
            recorder.record(.persistenceRead, seconds: ProcessInfo.processInfo.systemUptime - readStart)
            try selection?.validate(saved)
            try checkpoint(.decisionRestoration)
            var pendingRestoration = try recorder.measure(.decisionRestoration) {
                try SessionOpeningRestoration.prepare(
                    scanned: inventory.items, url: folder, persistenceResult: saved,
                    replaceSavedSession: replaceSavedSession, isSelection: selection != nil,
                    isCancelled: { cancelFlag.isSet }
                )
            }
            try selection?.validate(pendingRestoration, saved: saved)
            // Other folders' saved decisions join the worker-owned files
            // before any preview exposes them. Photos and Open as New Session
            // never merge.
            if photosBatch == nil { try checkpoint(.nestedSessionMerge) }
            if photosBatch == nil, !replaceSavedSession, let nestedSessions,
               pendingRestoration.permitsNestedSessionMerge(persistenceResult: saved) {
                let mergeStart = ProcessInfo.processInfo.systemUptime
                pendingRestoration.nestedSessionMerge = try await NestedSessionMerge.apply(
                    to: pendingRestoration.items, rewrittenFileIDs: pendingRestoration.rewrittenFileIDs, root: folder, rootIdentity: identity,
                    descendants: inventory.sessionSidecarFolders, environment: nestedSessions,
                    isCancelled: { cancelFlag.isSet })
                recorder.record(.nestedSessionMerge, seconds: ProcessInfo.processInfo.systemUptime - mergeStart)
            }
            var didPublishPreview = false
            if allowsPreview, !didPublishCachedPreview, let preview,
               pendingRestoration.permitsPreview(persistenceResult: saved) {
                let skipsFreshPreview = inventory.physicalFileCount <= 3_000
                    && metadataIndex.map { index in
                        inventory.items.allSatisfy { index.metadata(for: $0.primaryFile) != nil }
                    } == true
                if skipsFreshPreview {
                    recorder.recordPreviewSkipped()
                } else {
                    // Read-only badges, folders and pixels must match the disk.
                    try checkpoint(.previewIdentityValidation)
                    try recorder.measure(.previewIdentityValidation) {
                        try identityBarrier(pendingRestoration.items)
                    }
                    try checkpoint(.previewPublication)
                    let started = ProcessInfo.processInfo.systemUptime
                    await preview(OpeningSessionSnapshot(items: pendingRestoration.items,
                                                       rootIdentity: identity))
                    didPublishPreview = true
                    recorder.record(.previewPublication, seconds: ProcessInfo.processInfo.systemUptime - started)
                    if cancelFlag.isSet { throw CancellationError() }
                }
            }
            let restoredInventory = FolderScanner.Inventory(
                root: inventory.root, items: pendingRestoration.items,
                rawJPEGFileIDs: inventory.rawJPEGFileIDs, directories: inventory.directories
            )
            // Cache hits do no I/O and misses bracket their reads; the final
            // barrier below covers both, so no complete pass runs here.
            let scanned = try FolderScanner.prepareMetadata(
                in: restoredInventory, isCancelled: { cancelFlag.isSet }, recorder: recorder,
                stageWillBegin: checkpoint, metadataReaderForTesting: hooks.metadataReader,
                metadataIndex: metadataIndex, commitsMetadataIndex: false, validatesIdentities: false,
                metadataReady: didPublishPreview ? metadataReady : nil, metadataInterest: metadataInterest,
                // Two workers keep reading while the user browses.
                admissionFloor: 2, foregroundWork: hooks.foregroundWork
            )
            let reviewItems: [PhotoItem]
            if let photosBatch {
                reviewItems = FolderScanner.sortItems(scanned.map { item in
                    PhotoItem(primaryFile: item.primaryFile.forPhotosReview(in: photosBatch),
                              pairedFile: item.pairedFile?.forPhotosReview(in: photosBatch))
                })
            } else { reviewItems = scanned }
            let restoration = pendingRestoration.replacingItems(reviewItems)
            try checkpoint(.derivedPreparation)
            let (pairs, facets, index, folderIndex) = recorder.measure(.derivedPreparation) {
                let items = restoration.items
                let results = DerivedResults()
                DispatchQueue.concurrentPerform(iterations: 4) { part in
                    switch part {
                    case 0:
                        results.pairs = inventory.physicalPairs(in: items)
                    case 1:
                        results.facets = SessionOpeningFacets(items: items, isCancelled: { cancelFlag.isSet })
                    case 2:
                        guard !cancelFlag.isSet else { return }
                        results.index.rebuildItems(items, sort: sort)
                    default:
                        guard photosBatch == nil else { return }
                        results.folders = ArchiveFolderIndex(root: folder, directories: inventory.directories, items: items)
                    }
                }
                if !cancelFlag.isSet {
                    results.index.adoptSubfolderGroupIDs(results.facets!.subfolderGroupIDs)
                    // Ready's own pass keeps these groups when it shows everything.
                    results.index.applyFilter(PhotoFilter(), to: items, sort: sort,
                                              isGroupingEnabled: isGroupingEnabled)
                }
                return (results.pairs, results.facets!, results.index, results.folders)
            }
            // This is deliberately last: replacements during discovery,
            // metadata, persistence, restoration or derived preparation
            // cannot reach publication. Nothing slow follows it.
            try checkpoint(.finalIdentityValidation)
            if !leavesFinalBarrier {
                try recorder.measure(.finalIdentityValidation) { try identityBarrier(restoration.items) }
            }
            if cancelFlag.isSet { throw CancellationError() }
            try Task.checkCancellation()
            return SessionOpeningPreparation(restoration: restoration, physicalPairs: pairs,
                                             facets: facets, persistenceResult: saved,
                                             preparedIndex: index, preparedSort: sort, folderIndex: folderIndex,
                                             // A commit replaces the folder's whole cache.
                                             metadataCommit: selection != nil ? nil : metadataIndex.map {
                                                 SessionOpeningMetadataCommit(index: $0, items: restoration.items,
                                                     recheck: $0.needsOSBuildRecheck ? SessionOpeningMetadataRecheck(
                                                         inventory: restoredInventory, folderIdentity: identity,
                                                         metadataReader: hooks.metadataReader,
                                                         foregroundWork: hooks.foregroundWork) : nil,
                                                     willCommitForTesting: hooks.willCommitMetadataIndex)
                                             },
                                             finalBarrier: { [inventory, identity, items = restoration.items,
                                                                    resolver = hooks.volumeResolver] isCancelled in
                                                 try FolderScanner.validateScannedIdentities(items, isCancelled: isCancelled,
                                                     volumes: .init(resolver: resolver))
                                                 try FolderScanner.validateDirectories(in: inventory, isCancelled: isCancelled,
                                                     volumes: .init(resolver: resolver))
                                                 guard identity.matches(folder: folder) else {
                                                     throw FolderScanner.ScanError.filesChangedDuringScan
                                                 }
                                             },
                                             leftOut: inventory.leftOut)
        } onCancel: {
            cancelFlag.set()
        }
    }
}

/// A skipped preview is an event, not a stage in the opening progress sequence.
extension SessionOpeningRecorder {
    private static let previewSignposter = OSSignposter(
        subsystem: "com.alexandermarkin.louppe", category: "Folder Opening")

    func recordPreviewSkipped() {
        Self.previewSignposter.emitEvent("previewSkipped")
    }
}
