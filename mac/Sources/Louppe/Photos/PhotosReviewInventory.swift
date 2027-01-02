import AppKit
import Photos

/// Values available without image, original, EXIF, or resource inspection.
struct PhotosReviewAsset: Sendable {
    let id: String
    let filename: String
    let captureDate: Date?
    var modificationDate: Date? = nil
    var mediaKind: MediaKind = .photo
    var duration: TimeInterval? = nil
    var location: PhotoGPSCoordinate? = nil
}

/// Synchronous metadata access keeps preparation serial and cancellable without
/// creating one task per asset. The service invokes it off the main actor.
protocol PhotosReviewInventory: Sendable {
    var count: Int { get }
    func reviewAsset(at index: Int) throws -> PhotosReviewAsset
}

final class ApplePhotosReviewInventory: PhotosReviewInventory, @unchecked Sendable {
    private let result: PHFetchResult<PHAsset>
    private let photoLabel = L10n.text("Photo")
    private let videoLabel = L10n.text("Video")
    var count: Int { result.count }
    init(result: PHFetchResult<PHAsset>) { self.result = result }

    func asset(at index: Int, expectedID: String) throws -> PHAsset {
        guard (0..<count).contains(index) else { throw PhotosLibraryError.staleSelection }
        let asset = result.object(at: index)
        guard asset.localIdentifier == expectedID else { throw PhotosLibraryError.staleSelection }
        return asset
    }

    func reviewAsset(at index: Int) throws -> PhotosReviewAsset {
        guard (0..<count).contains(index) else { throw PhotosLibraryError.staleSelection }
        return autoreleasepool {
            let asset = result.object(at: index)
            let video = asset.mediaType == .video
            // PHAsset has no public filename. Do not inspect 80,000 resources
            // just to label review items, or invent a codec/RAW extension. The
            // primary original's real name is resolved for detail/playback/Copy.
            let name = video ? videoLabel : photoLabel
            return PhotosReviewAsset(id: asset.localIdentifier, filename: "\(name) \(index + 1)",
                captureDate: asset.creationDate, modificationDate: asset.modificationDate,
                mediaKind: video ? .video : .photo, duration: video ? asset.duration : nil,
                location: asset.location.flatMap {
                    PhotoGPSCoordinate(latitude: $0.coordinate.latitude, latitudeRef: nil,
                                       longitude: $0.coordinate.longitude, longitudeRef: nil)
                })
        }
    }
}

struct PhotosReviewMembership: Sendable {
    let assets: [PhotosReviewAsset]
    let indicesByAssetID: [String: Int]

    static func read(inventory: any PhotosReviewInventory, count: Int,
                     recorder: PhotosBatchProgressRecorder) throws -> PhotosReviewMembership {
        try Task.checkCancellation()
        guard inventory.count == count else { throw PhotosLibraryError.staleSelection }
        var assets: [PhotosReviewAsset] = []
        var indices: [String: Int] = [:]
        assets.reserveCapacity(count)
        indices.reserveCapacity(count)
        for index in 0..<count {
            try Task.checkCancellation()
            let asset = try inventory.reviewAsset(at: index)
            guard indices.updateValue(index, forKey: asset.id) == nil else { throw PhotosLibraryError.staleSelection }
            assets.append(asset)
            if assets.count.isMultiple(of: 128) {
                recorder.update(PhotosBatchProgress(completed: assets.count, total: count, downloadFraction: 0))
            }
        }
        try Task.checkCancellation()
        return PhotosReviewMembership(assets: assets, indicesByAssetID: indices)
    }
}

extension PhotosReviewBatch {
    /// Production path checks both metadata enumeration and item projection;
    /// cancellation can never publish a partial or late complete inventory.
    static func prepared(folder: URL, snapshot: PhotosLibrarySnapshot,
                         assets: [PhotosReviewAsset], decisions: [String: PhotosReviewDecision],
                         mediaSession: PhotosMediaSession) throws -> PhotosReviewBatch {
        try Task.checkCancellation()
        guard assets.count == snapshot.count else { throw PhotosLibraryError.staleSelection }
        var builder = PhotosReviewBatchBuilder(folder: folder, decisions: decisions, mediaSession: mediaSession, capacity: assets.count)
        for asset in assets {
            try Task.checkCancellation()
            autoreleasepool { builder.append(asset) }
        }
        try Task.checkCancellation()
        return builder.finish(snapshot: snapshot)
    }
}

private struct PhotosReviewBatchBuilder {
    let folder: URL
    let decisions: [String: PhotosReviewDecision]
    let mediaSession: PhotosMediaSession
    private var mapping: [String: String] = [:]
    private var dates: [String: Date] = [:]
    private var selectedDecisions: [String: PhotosReviewDecision] = [:]
    private var items: [PhotoItem] = []

    init(folder: URL, decisions: [String: PhotosReviewDecision], mediaSession: PhotosMediaSession, capacity: Int) {
        self.folder = folder; self.decisions = decisions; self.mediaSession = mediaSession
        items.reserveCapacity(capacity)
        mapping.reserveCapacity(capacity)
        dates.reserveCapacity(capacity)
        selectedDecisions.reserveCapacity(min(capacity, decisions.count))
    }
    mutating func append(_ asset: PhotosReviewAsset) {
        let url = folder.appendingPathComponent(String(items.count + 1)).appendingPathComponent(asset.filename)
        mapping[url.path] = asset.id
        if let date = asset.captureDate { dates[url.path] = date }
        if let decision = decisions[asset.id] { selectedDecisions[asset.id] = decision }
        let metadata = decisions[asset.id]?.metadata(fileID: asset.id)
        let file = PhotoFile(id: "photos:" + asset.id, url: url, displayRelativePath: asset.filename,
            captureDate: asset.captureDate,
            captureDateEvidence: asset.captureDate.map { CaptureDateEvidence(date: $0, source: .photosLibrary) },
            cameraModel: nil, lensModel: nil, mediaKind: asset.mediaKind, duration: asset.duration,
            modificationDate: asset.modificationDate, fileSize: 0, metadataIsLoaded: false,
            rating: metadata?.rating ?? .undecided, ratedAt: metadata?.ratedAt,
            starRating: metadata?.starRating, starsChangedAt: metadata?.starsChangedAt,
            colorLabel: metadata?.colorLabel, colorChangedAt: metadata?.colorChangedAt,
            photosMedia: PhotosMediaReference(assetID: asset.id, session: mediaSession), location: asset.location)
        items.append(PhotoItem(primaryFile: file, pairedFile: nil))
    }
    func finish(snapshot: PhotosLibrarySnapshot) -> PhotosReviewBatch {
        return PhotosReviewBatch(folder: folder, snapshot: snapshot,
            assetIDsByPath: mapping, decisions: selectedDecisions,
            captureDatesByPath: dates, reviewItems: items, mediaSession: mediaSession)
    }
}
