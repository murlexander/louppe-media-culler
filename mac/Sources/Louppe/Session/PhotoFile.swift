import Foundation

enum MediaKind: String, Hashable, Sendable {
    case photo
    case video
    case audio
    case text

    var label: String {
        switch self {
        case .photo: return "Photos"
        case .video: return "Videos"
        case .audio: return "Audio"
        case .text: return "Text"
        }
    }

    var localizedLabel: String { L10n.label(label) }

    var singularLabel: String {
        switch self {
        case .photo: return "photo"
        case .video: return "video"
        case .audio: return "audio"
        case .text: return "text file"
        }
    }

    var sortOrder: Int {
        switch self {
        case .photo: return 0
        case .video: return 1
        case .audio: return 2
        case .text: return 3
        }
    }
}

/// The only part of a physical file that changes often. Shared storage lets a
/// mark update one file without copying the whole session; the lock makes
/// complete snapshots safe for detached workers.
private final class PhotoFileMetadataStorage: Equatable, @unchecked Sendable {
    static func == (lhs: PhotoFileMetadataStorage, rhs: PhotoFileMetadataStorage) -> Bool { lhs === rhs }

    private let lock = NSLock()
    private var value: PhotoFileMetadataSnapshot

    init(_ value: PhotoFileMetadataSnapshot) { self.value = value }

    var snapshot: PhotoFileMetadataSnapshot { lock.withLock { value } }
    /// Lists read these two for every item, so they leave out the file's ID:
    /// copying that string costs more than the rest of the read.
    var rating: Rating {
        lock.lock()
        defer { lock.unlock() }
        return value.rating
    }
    var marks: PhotoFileMarks {
        lock.lock()
        defer { lock.unlock() }
        return PhotoFileMarks(rating: value.rating, starRating: value.starRating, colorLabel: value.colorLabel)
    }

    func update(_ change: (inout PhotoFileMetadataSnapshot) -> Void) { lock.withLock { change(&value) } }
}

/// A file operation may rename an original and put it back, which changes its
/// status timestamp but not the photo. This shared cell lets a rollback refresh
/// the identity without rebuilding every PhotoItem.
private final class PhotoFileIdentityStorage: Equatable, @unchecked Sendable {
    static func == (lhs: PhotoFileIdentityStorage, rhs: PhotoFileIdentityStorage) -> Bool { lhs === rhs }

    private let lock = NSLock()
    private var value: FileOperationJournal.FileIdentity?

    init(_ value: FileOperationJournal.FileIdentity?) {
        self.value = value
    }

    func snapshot() -> FileOperationJournal.FileIdentity? { lock.withLock { value } }

    func set(_ value: FileOperationJournal.FileIdentity) { lock.withLock { self.value = value } }
}

/// A file creation date helps ordering but never proves when a photo was taken.
struct CaptureDateEvidence: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case exifOriginal
        case exifDigitized
        case tiff
        case fileCreation
        case photosLibrary
        case unspecified
    }

    let date: Date
    let source: Source
    let rawDateTime: String?
    let subsecondDigits: String?
    let utcOffset: String?

    init(
        date: Date,
        source: Source,
        rawDateTime: String? = nil,
        subsecondDigits: String? = nil,
        utcOffset: String? = nil
    ) {
        self.date = date
        self.source = source
        self.rawDateTime = rawDateTime
        self.subsecondDigits = subsecondDigits
        self.utcOffset = utcOffset
    }

    var isInferred: Bool {
        source == .fileCreation || source == .unspecified
    }

    var timeZoneDescription: String? { utcOffset.map { "UTC\($0)" } }
}

/// One physical media file and everything Louppe learned about it. Each half of
/// a RAW+JPEG pair keeps its own metadata and ratings.
///
/// Equal files are the same scanned record. Copies share their decision, stars,
/// color and scanned identity, so equality can't see any of those change:
/// compare `metadataState` and `contentRevision` too.
struct PhotoFile: Identifiable, Equatable, Sendable {
    let id: String
    /// Earlier sidecars used the decoded relative path. Kept for one-way
    /// migration to the byte-exact percent-encoded ID.
    let legacyPersistenceID: String
    let url: URL
    let displayName: String
    let fileTypeLabel: String
    let mediaKind: MediaKind
    let duration: TimeInterval?
    let videoDimensions: CGSize?
    let videoCodec: String?
    let videoFrameRate: Double?
    let videoIsPlayable: Bool
    let audioCodec: String?
    let audioIsPlayable: Bool
    let captureDate: Date?
    let captureDateEvidence: CaptureDateEvidence?
    let captureDay: Date?
    let captureYear: CaptureYear?
    let cameraModel: String?
    let lensModel: String?
    let filmSimulation: FujiFilmSimulation?
    let subfolder: String?
    let aperture: Double?
    let shutterSpeed: Double?
    let iso: Double?
    /// Only the map view and its place filter use it.
    var location: PhotoGPSCoordinate?
    let modificationDate: Date?
    let fileSize: Int64
    /// Captured during the scan. File operations and the rating restore refuse
    /// to adopt a same-path replacement.
    private let identityStorage: PhotoFileIdentityStorage
    var scannedIdentity: FileOperationJournal.FileIdentity? {
        identityStorage.snapshot()
    }
    let searchableText: String
    /// False for an inventory file awaiting metadata or a hidden JPEG partner,
    /// which is read only when separate review is requested. Filesystem identity
    /// and media kind are authoritative in either case.
    let metadataIsLoaded: Bool
    let photosMedia: PhotosMediaReference?
    private let metadataStorage: PhotoFileMetadataStorage

    var rating: Rating {
        get { metadataStorage.rating }
        nonmutating set { metadataStorage.update { $0.rating = newValue } }
    }

    var ratedAt: Date? {
        get { metadataSnapshot.ratedAt }
        nonmutating set { metadataStorage.update { $0.ratedAt = newValue } }
    }

    var starRating: StarRating? { metadataSnapshot.starRating }
    var starsChangedAt: Date? { metadataSnapshot.starsChangedAt }
    var colorLabel: PhotoColorLabel? { metadataSnapshot.colorLabel }
    var colorChangedAt: Date? { metadataSnapshot.colorChangedAt }

    var metadataSnapshot: PhotoFileMetadataSnapshot { metadataStorage.snapshot }
    var marks: PhotoFileMarks { metadataStorage.marks }

    init(
        id: String,
        url: URL,
        displayRelativePath: String? = nil,
        captureDate: Date?,
        captureDateEvidence: CaptureDateEvidence? = nil,
        cameraModel: String?,
        lensModel: String?,
        filmSimulation: FujiFilmSimulation? = nil,
        aperture: Double? = nil,
        shutterSpeed: Double? = nil,
        iso: Double? = nil,
        mediaKind: MediaKind = .photo,
        duration: TimeInterval? = nil,
        videoDimensions: CGSize? = nil,
        videoCodec: String? = nil,
        videoFrameRate: Double? = nil,
        videoIsPlayable: Bool = false,
        audioCodec: String? = nil,
        audioIsPlayable: Bool = false,
        modificationDate: Date? = nil,
        fileSize: Int64,
        scannedIdentity: FileOperationJournal.FileIdentity? = nil,
        metadataIsLoaded: Bool = true,
        rating: Rating = .undecided,
        ratedAt: Date? = nil,
        starRating: StarRating? = nil,
        starsChangedAt: Date? = nil,
        colorLabel: PhotoColorLabel? = nil,
        colorChangedAt: Date? = nil,
        photosMedia: PhotosMediaReference? = nil,
        location: PhotoGPSCoordinate? = nil,
        calendar: Calendar = .current
    ) {
        let displayName = url.lastPathComponent
        let format = Self.makeFileTypeLabel(url: url, mediaKind: mediaKind)
        let fileTypeLabel = format.isEmpty && photosMedia != nil ? mediaKind.label : format
        let legacyPersistenceID = displayRelativePath ?? id
        let subfolderPath = Self.folderPath(of: legacyPersistenceID)
        let subfolder = subfolderPath.isEmpty ? nil : subfolderPath

        self.id = id
        self.legacyPersistenceID = legacyPersistenceID
        self.url = url
        self.displayName = displayName
        self.fileTypeLabel = fileTypeLabel
        self.mediaKind = mediaKind
        self.duration = duration
        self.videoDimensions = videoDimensions
        self.videoCodec = videoCodec
        self.videoFrameRate = videoFrameRate
        self.videoIsPlayable = videoIsPlayable
        self.audioCodec = audioCodec
        self.audioIsPlayable = audioIsPlayable
        self.captureDate = captureDateEvidence?.date ?? captureDate
        self.captureDateEvidence = captureDateEvidence
            ?? captureDate.map { CaptureDateEvidence(date: $0, source: .unspecified) }
        self.captureDay = self.captureDate.map { calendar.startOfDay(for: $0) }
        self.captureYear = self.captureDate.map { CaptureYear($0, calendar: calendar) }
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.filmSimulation = filmSimulation
        self.subfolder = subfolder
        self.aperture = aperture
        self.shutterSpeed = shutterSpeed
        self.iso = iso
        self.location = location
        self.modificationDate = modificationDate
        self.fileSize = fileSize
        self.identityStorage = PhotoFileIdentityStorage(scannedIdentity)
        self.metadataIsLoaded = metadataIsLoaded
        self.photosMedia = photosMedia
        self.metadataStorage = PhotoFileMetadataStorage(PhotoFileMetadataSnapshot(
            fileID: id,
            rating: rating,
            ratedAt: ratedAt,
            starRating: starRating,
            starsChangedAt: starsChangedAt,
            colorLabel: colorLabel,
            colorChangedAt: colorChangedAt
        ))

        var parts = [displayName, fileTypeLabel, mediaKind.label]
        if let subfolder { parts.append(subfolder) }
        if let cameraModel { parts.append(cameraModel) }
        if let lensModel { parts.append(lensModel) }
        if let filmSimulation { parts.append(filmSimulation.label) }
        if let captureDate { parts.append(AppDateFormat.day(captureDate)) }
        searchableText = PhotoItem.normalizeForSearch(parts.joined(separator: " "))
    }

    func setRating(_ rating: Rating, ratedAt: Date?) {
        metadataStorage.update { $0.rating = rating; $0.ratedAt = ratedAt }
    }

    func setStars(_ starRating: StarRating?, changedAt: Date?) {
        metadataStorage.update { $0.starRating = starRating; $0.starsChangedAt = changedAt }
    }

    func setColor(_ colorLabel: PhotoColorLabel?, changedAt: Date?) {
        metadataStorage.update { $0.colorLabel = colorLabel; $0.colorChangedAt = changedAt }
    }

    /// `snapshot` must be of this file.
    func restoreMetadata(_ snapshot: PhotoFileMetadataSnapshot, _ dimension: MetadataDimension = .all) {
        if dimension == .all { return metadataStorage.update { $0 = snapshot } }
        if dimension.contains(.decision) { setRating(snapshot.rating, ratedAt: snapshot.ratedAt) }
        if dimension.contains(.stars) { setStars(snapshot.starRating, changedAt: snapshot.starsChangedAt) }
        if dimension.contains(.color) { setColor(snapshot.colorLabel, changedAt: snapshot.colorChangedAt) }
    }

    /// Call after a verified rename or rollback by Louppe. A failed stat keeps
    /// the last known identity.
    func refreshScannedIdentityFromDisk() throws {
        identityStorage.set(
            try FileOperationJournal.captureIdentity(at: url)
        )
    }

    /// `deletingLastPathComponent` as a native string, which compares and
    /// hashes far faster than a bridged one. Unusual slashes stay with NSString.
    private static func folderPath(of path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 47) else { return "" }
        let folder = path[..<slash]
        guard let last = folder.utf8.last, last != 47, path.utf8.index(after: slash) != path.utf8.endIndex else {
            return (path as NSString).deletingLastPathComponent
        }
        return String(folder)
    }

    static func makeFileTypeLabel(url: URL, mediaKind: MediaKind) -> String {
        let ext = url.pathExtension.lowercased()
        if mediaKind != .photo {
            return ext.isEmpty ? mediaKind.label.uppercased() : ext.uppercased()
        }
        if FolderScanner.rawExtensions.contains(ext) { return "RAW" }
        switch ext {
        case "jpg", "jpeg": return "JPEG"
        case "tif", "tiff": return "TIFF"
        default: return ext.uppercased()
        }
    }
}
