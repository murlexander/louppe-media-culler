import Foundation
import Photos
import UniformTypeIdentifiers
import Darwin
import OSLog

struct PhotosLibraryQuery: Codable, Equatable, Sendable {
    var albumID: String?
    var startDate: Date?
    /// Exclusive upper bound, so a calendar day's final fraction is included.
    var endDate: Date?
    var newestFirst = true
}

enum PhotosRecentDateRange: CaseIterable, Hashable {
    case lastWeek
    case lastSevenDays

    var title: String {
        switch self {
        case .lastWeek: return L10n.text("Last Week")
        case .lastSevenDays: return L10n.text("Last 7 Days")
        }
    }

    func interval() -> DateInterval? {
        let date = Date(), calendar = Calendar.current
        switch self {
        case .lastWeek:
            guard let currentWeek = calendar.dateInterval(of: .weekOfYear, for: date),
                  let previousDay = calendar.date(byAdding: .day, value: -1, to: currentWeek.start) else { return nil }
            return calendar.dateInterval(of: .weekOfYear, for: previousDay)
        case .lastSevenDays:
            let today = calendar.startOfDay(for: date)
            guard let start = calendar.date(byAdding: .day, value: -6, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
            return DateInterval(start: start, end: end)
        }
    }
}

struct PhotosLibraryAlbum: Identifiable, Sendable {
    let id: String
    let title: String
}

struct PhotosLibrarySnapshot: Sendable {
    let id: UUID
    let count: Int
    let title: String
    let query: PhotosLibraryQuery
}

struct PhotosBatchProgress: Sendable {
    let completed: Int
    let total: Int
    let downloadFraction: Double
}

/// Small coalesced slot: Photos callbacks never queue a UI task per data chunk.
final class PhotosBatchProgressRecorder: Sendable {
    private let state = NSLock()
    nonisolated(unsafe) private var value: PhotosBatchProgress?
    func update(_ value: PhotosBatchProgress) { state.withLock { self.value = value } }
    func take() -> PhotosBatchProgress? { state.withLock { defer { value = nil }; return value } }
}

struct PhotosReviewBatch: Sendable {
    /// Why an action that needs files in a folder is off.
    static var unavailable: String { L10n.text("Not possible with photos in Apple Photos. Copy your picks to a folder first.") }

    let folder: URL
    let snapshot: PhotosLibrarySnapshot
    /// Exact exported path -> Photos local identifier. Filenames never own decisions.
    let assetIDsByPath: [String: String]
    let decisions: [String: PhotosReviewDecision]
    let captureDatesByPath: [String: Date]
    /// Complete membership, with no original or representation files required.
    var reviewItems: [PhotoItem]? = nil
    var mediaSession: PhotosMediaSession? = nil
    /// Louppe deleted items of this review, so its pinned selection names some that are gone.
    var hasDeletedItems = false
}

enum PhotosLibraryError: LocalizedError {
    case permissionDenied, staleSelection, empty, noResource(String), batchTooLarge, iCloudDownloadRequired
    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return L10n.text("Allow Louppe to access Photos in System Settings → Privacy & Security → Photos, then retry.")
        case .staleSelection:
            return L10n.text("The Photos selection changed. Choose the library or album again.")
        case .empty:
            return L10n.text("No photos or videos match this selection.")
        case .noResource(let name):
            return L10n.text("Photos couldn't provide a file for “\(name)”. Check it in Photos, then retry.")
        case .iCloudDownloadRequired:
            return L10n.text("This item is in iCloud. Turn on Download from iCloud in Settings → Permissions, then try again.")
        case .batchTooLarge:
            return L10n.text("This file is too large. Louppe can copy files of up to 5 GB from Apple Photos.")
        }
    }
}

/// What macOS lets Louppe see of the Photos library.
enum PhotosLibraryAccess: Equatable, Sendable {
    case allPhotos, selectedPhotos, notAllowed, notAsked
}

protocol PhotosLibraryClient: Sendable {
    /// Reads the current access and never asks for it.
    func access() async -> PhotosLibraryAccess
    func authorize() async throws
    func albums() async throws -> [PhotosLibraryAlbum]
    func select(_ query: PhotosLibraryQuery) async throws -> PhotosLibrarySnapshot
    /// Every item of the snapshot, or an error; never a part of it.
    func prepareSelection(snapshot: PhotosLibrarySnapshot, allowNetwork: Bool,
                          recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch
    func remove(_ batch: PhotosReviewBatch) async
}

extension PhotosLibraryClient {
    /// Fixtures that don't cover access.
    func access() async -> PhotosLibraryAccess { .notAsked }
}

/// Retain lazy PhotoKit snapshots and lightweight review membership. Never
/// retain a Swift array/dictionary of every PHAsset or inspect every resource.
actor PhotosLibraryService: PhotosLibraryClient {
    static let shared = PhotosLibraryService()
    static let maximumBatchBytes: Int64 = 5_000_000_000
    private static let logger = Logger(subsystem: "com.alexandermarkin.louppe", category: "PhotosOpening")
    private var result: PHFetchResult<PHAsset>?
    private var snapshotID: UUID?
    // Cache-folder ownership pins both the active and preparing snapshots.
    // A cancelled new selection cannot evict the outgoing review's snapshot.
    private var retainedSnapshots: [URL: (id: UUID, result: PHFetchResult<PHAsset>)] = [:]
    private let cacheRoot: URL
    private let operationJournalDirectory: URL?
    private let decisionsStore: PhotosReviewDecisions
    private var retainedFolders: Set<URL> = []

    init(cacheRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.alexandermarkin.louppe/PhotosReview", isDirectory: true),
         decisionsStore: PhotosReviewDecisions = .shared,
         operationJournalDirectory: URL? = nil) {
        self.cacheRoot = cacheRoot
        self.decisionsStore = decisionsStore
        self.operationJournalDirectory = operationJournalDirectory
    }

    nonisolated func access() async -> PhotosLibraryAccess {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return .allPhotos
        case .limited: return .selectedPhotos
        case .notDetermined: return .notAsked
        default: return .notAllowed
        }
    }

    func authorize() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { throw PhotosLibraryError.permissionDenied }
    }

    func albums() throws -> [PhotosLibraryAlbum] {
        try requireAuthorization()
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var values: [PhotosLibraryAlbum] = []
        albums.enumerateObjects { collection, _, _ in
            values.append(PhotosLibraryAlbum(id: collection.localIdentifier,
                                            title: collection.localizedTitle ?? L10n.text("Album")))
        }
        return values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func select(_ query: PhotosLibraryQuery) throws -> PhotosLibrarySnapshot {
        try requireAuthorization()
        let options = PHFetchOptions()
        var predicates = [NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                      PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)]
        if let date = query.startDate { predicates.append(NSPredicate(format: "creationDate >= %@", date as NSDate)) }
        if let date = query.endDate { predicates.append(NSPredicate(format: "creationDate < %@", date as NSDate)) }
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !query.newestFirst)]
        options.wantsIncrementalChangeDetails = false
        var title = L10n.text("Apple Photos")
        if let id = query.albumID {
            guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
                throw PhotosLibraryError.staleSelection
            }
            result = PHAsset.fetchAssets(in: album, options: options)
            title = album.localizedTitle ?? title
        } else {
            result = PHAsset.fetchAssets(with: options)
        }
        let id = UUID()
        snapshotID = id
        return PhotosLibrarySnapshot(id: id, count: result?.count ?? 0, title: title, query: query)
    }

    func prepareSelection(snapshot: PhotosLibrarySnapshot, allowNetwork: Bool,
                          recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        let preparationStart = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        try requireAuthorization()
        let selectedResult = snapshotID == snapshot.id ? result
            : retainedSnapshots.values.first(where: { $0.id == snapshot.id })?.result
        guard let result = selectedResult, result.count == snapshot.count else { throw PhotosLibraryError.staleSelection }
        guard result.count > 0 else { throw PhotosLibraryError.empty }
        recorder.update(PhotosBatchProgress(completed: 0, total: result.count, downloadFraction: 0))
        let decisionsStart = ProcessInfo.processInfo.systemUptime
        let saved = try await decisionsStore.load()
        let decisionsMilliseconds = (ProcessInfo.processInfo.systemUptime - decisionsStart) * 1_000
        try Task.checkCancellation()
        try pruneAbandonedBatches()
        let folder = cacheRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: folder) } }
        try Data("louppe-photos-review-v1".utf8).write(to: folder.appendingPathComponent(".louppe-photos-batch"))
        let inventory = ApplePhotosReviewInventory(result: result)
        let membershipStart = ProcessInfo.processInfo.systemUptime
        let membership = try PhotosReviewMembership.read(inventory: inventory, count: result.count, recorder: recorder)
        let membershipMilliseconds = (ProcessInfo.processInfo.systemUptime - membershipStart) * 1_000
        let mediaSession = PhotosMediaSession(provider: ApplePhotosMediaProvider(
            inventory: inventory, indicesByAssetID: membership.indicesByAssetID), folder: folder, allowNetwork: allowNetwork)
        let itemsStart = ProcessInfo.processInfo.systemUptime
        let batch = try PhotosReviewBatch.prepared(folder: folder, snapshot: snapshot,
            assets: membership.assets, decisions: saved, mediaSession: mediaSession)
        let itemsMilliseconds = (ProcessInfo.processInfo.systemUptime - itemsStart) * 1_000
        try Task.checkCancellation()
        try requireAuthorization()
        retainedSnapshots[folder] = (snapshot.id, result)
        retainedFolders.insert(folder)
        recorder.update(PhotosBatchProgress(completed: membership.assets.count,
                                           total: membership.assets.count, downloadFraction: 0))
        let totalMilliseconds = (ProcessInfo.processInfo.systemUptime - preparationStart) * 1_000
        Self.logger.notice("Photos preparation: membership=\(membership.assets.count, privacy: .public) decisionsReadMs=\(decisionsMilliseconds, privacy: .public) membershipMs=\(membershipMilliseconds, privacy: .public) reviewItemsMs=\(itemsMilliseconds, privacy: .public) totalPreparationMs=\(totalMilliseconds, privacy: .public)")
        completed = true
        return batch
    }

    func remove(_ batch: PhotosReviewBatch) async {
        await batch.mediaSession?.stopAndDrainOriginalRequests()
        // Retire membership even when a journal or I/O failure defers deletion.
        retainedFolders.remove(batch.folder)
        retainedSnapshots[batch.folder] = nil
        cleanupBatches([batch.folder])
    }

    func pruneAbandonedBatches() throws {
        try Task.checkCancellation()
        guard let folders = try? FileManager.default.contentsOfDirectory(at: cacheRoot,
            includingPropertiesForKeys: nil) else { return }
        // Directory listings may resolve an ancestor alias (for example /var).
        // Rebind UUID leaves to the exact cache spelling used by membership.
        let candidates = folders.compactMap {
            try? FileOperationJournal.appendingPathComponentExactly($0.lastPathComponent, to: cacheRoot)
        }
        cleanupBatches(candidates.filter { !retainedFolders.contains($0) })
    }

    private func cleanupBatches(_ folders: [URL]) {
        PhotosBatchCleanup.remove(folders, cacheRoot: cacheRoot,
                                  operationJournalDirectory: operationJournalDirectory)
    }

    static func safeFilename(_ name: String, type: String) -> String {
        let leaf = (name as NSString).lastPathComponent
        if !leaf.isEmpty, !leaf.hasPrefix("."), !leaf.contains("\0"),
           leaf.utf8.count < 240, FolderScanner.recognizedExtensions.contains((leaf as NSString).pathExtension.lowercased()) { return leaf }
        let ext = UTType(type)?.preferredFilenameExtension ?? "dat"
        return "Photo.\(ext)"
    }

    private func requireAuthorization() throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw PhotosLibraryError.permissionDenied }
    }
}

extension PhotoFile {
    /// Photos' capture date (including changes made there) owns chronology.
    /// Hide disposable cache subfolders from the user's metadata and filters.
    func forPhotosReview(in batch: PhotosReviewBatch) -> PhotoFile {
        let assetID = batch.assetIDsByPath[url.path]
        let metadata = assetID.flatMap { batch.decisions[$0] }?.metadata(fileID: id) ?? metadataSnapshot
        let date = batch.captureDatesByPath[url.path] ?? captureDate
        return PhotoFile(id: id, url: url, displayRelativePath: displayName,
            captureDate: date,
            captureDateEvidence: batch.captureDatesByPath[url.path].map { CaptureDateEvidence(date: $0, source: .photosLibrary) }
                ?? captureDateEvidence,
            cameraModel: cameraModel, lensModel: lensModel, filmSimulation: filmSimulation,
            aperture: aperture, shutterSpeed: shutterSpeed, iso: iso, mediaKind: mediaKind,
            duration: duration, videoDimensions: videoDimensions, videoCodec: videoCodec,
            videoFrameRate: videoFrameRate, videoIsPlayable: videoIsPlayable,
            audioCodec: audioCodec, audioIsPlayable: audioIsPlayable,
            modificationDate: modificationDate, fileSize: fileSize, scannedIdentity: scannedIdentity,
            metadataIsLoaded: metadataIsLoaded,
            rating: metadata.rating, ratedAt: metadata.ratedAt, starRating: metadata.starRating,
            starsChangedAt: metadata.starsChangedAt, colorLabel: metadata.colorLabel, colorChangedAt: metadata.colorChangedAt,
            location: location)
    }
}
