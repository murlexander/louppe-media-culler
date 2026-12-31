import Foundation

enum SessionConstants {
    static let sidecarName = ".louppe_session.json"
    static let currentSchemaVersion = 7
    static let supportedSchemaVersions = 1...currentSchemaVersion
}

enum Rating: String, Codable, Sendable {
    case undecided
    case yes
    case no

    /// A fixed Yes or No intent toggles: it clears when every target already
    /// has that decision, and otherwise marks them all. Any opposite,
    /// Unmarked or Mixed target means mark. `.undecided` is always a clear.
    func resolvingDecisionToggle(for states: some Sequence<PhotoItemRatingState>) -> Rating {
        let requested: PhotoItemRatingState
        switch self {
        case .undecided: return .undecided
        case .yes: requested = .yes
        case .no: requested = .no
        }
        var sawTarget = false
        for state in states {
            guard state == requested else { return self }
            sawTarget = true
        }
        return sawTarget ? .undecided : self
    }
}

/// Portable XMP-style star value. Absence is deliberately distinct from one
/// star: `nil` means the photographer has not assigned stars yet.
enum StarRating: UInt8, Codable, CaseIterable, Hashable, Sendable {
    case one = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5

    var count: Int { Int(rawValue) }
}

/// Louppe's five interoperable color labels. XMP stores the corresponding
/// English label text at the file boundary; the in-session value stays typed.
enum PhotoColorLabel: String, Codable, CaseIterable, Hashable, Sendable {
    case red
    case yellow
    case green
    case blue
    case purple

    var displayName: String { rawValue.capitalized }
    var localizedDisplayName: String { L10n.label(displayName) }
}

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

enum RawJPEGPairingMode: String, Hashable, Sendable {
    case together
    case separate

    static let togetherControlTitle = L10n.text("Treat matching RAW + JPEG as one photo")
}

struct PhotoFileMetadataSnapshot: Equatable, Sendable {
    let fileID: String
    let rating: Rating
    let ratedAt: Date?
    let starRating: StarRating?
    let starsChangedAt: Date?
    let colorLabel: PhotoColorLabel?
    let colorChangedAt: Date?

    init(
        fileID: String,
        rating: Rating,
        ratedAt: Date?,
        starRating: StarRating? = nil,
        starsChangedAt: Date? = nil,
        colorLabel: PhotoColorLabel? = nil,
        colorChangedAt: Date? = nil
    ) {
        self.fileID = fileID
        self.rating = rating
        self.ratedAt = ratedAt
        self.starRating = starRating
        self.starsChangedAt = starsChangedAt
        self.colorLabel = colorLabel
        self.colorChangedAt = colorChangedAt
    }
}

/// The only frequently changing part of a physical file. `PhotoItem` values
/// contain substantially more immutable scan metadata, so keeping this small
/// review-metadata value behind shared storage lets culling update one file
/// without copying the entire `@Published [PhotoItem]` session. A lock makes
/// complete snapshots safe for detached persistence and pairing workers.
private final class PhotoFileMetadataStorage: Equatable, @unchecked Sendable {
    static func == (lhs: PhotoFileMetadataStorage, rhs: PhotoFileMetadataStorage) -> Bool { lhs === rhs }

    private struct Value {
        var rating: Rating
        var ratedAt: Date?
        var starRating: StarRating?
        var starsChangedAt: Date?
        var colorLabel: PhotoColorLabel?
        var colorChangedAt: Date?
    }

    private let lock = NSLock()
    private var value: Value

    init(
        rating: Rating,
        ratedAt: Date?,
        starRating: StarRating?,
        starsChangedAt: Date?,
        colorLabel: PhotoColorLabel?,
        colorChangedAt: Date?
    ) {
        value = Value(
            rating: rating,
            ratedAt: ratedAt,
            starRating: starRating,
            starsChangedAt: starsChangedAt,
            colorLabel: colorLabel,
            colorChangedAt: colorChangedAt
        )
    }

    func snapshot(fileID: String) -> PhotoFileMetadataSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return PhotoFileMetadataSnapshot(
            fileID: fileID,
            rating: value.rating,
            ratedAt: value.ratedAt,
            starRating: value.starRating,
            starsChangedAt: value.starsChangedAt,
            colorLabel: value.colorLabel,
            colorChangedAt: value.colorChangedAt
        )
    }

    /// The decision alone, for callers that need neither dates nor stars
    /// and color: one lock, no snapshot.
    var rating: Rating {
        lock.lock()
        defer { lock.unlock() }
        return value.rating
    }

    func set(rating: Rating, ratedAt: Date?) {
        lock.lock()
        value.rating = rating
        value.ratedAt = ratedAt
        lock.unlock()
    }

    func restore(_ snapshot: PhotoFileMetadataSnapshot) {
        lock.lock()
        value = Value(
            rating: snapshot.rating,
            ratedAt: snapshot.ratedAt,
            starRating: snapshot.starRating,
            starsChangedAt: snapshot.starsChangedAt,
            colorLabel: snapshot.colorLabel,
            colorChangedAt: snapshot.colorChangedAt
        )
        lock.unlock()
    }

    func setRating(_ rating: Rating) {
        lock.lock()
        value.rating = rating
        lock.unlock()
    }

    func setRatedAt(_ ratedAt: Date?) {
        lock.lock()
        value.ratedAt = ratedAt
        lock.unlock()
    }

    func setStars(_ starRating: StarRating?, changedAt: Date?) {
        lock.lock()
        value.starRating = starRating
        value.starsChangedAt = changedAt
        lock.unlock()
    }

    func setColor(_ colorLabel: PhotoColorLabel?, changedAt: Date?) {
        lock.lock()
        value.colorLabel = colorLabel
        value.colorChangedAt = changedAt
        lock.unlock()
    }
}

/// File operations may temporarily rename an original and then put it back.
/// That changes its filesystem status timestamp without changing the photo.
/// Sharing this tiny, locked identity cell lets a background rollback refresh
/// the live session's safety checkpoint without rebuilding every PhotoItem.
private final class PhotoFileIdentityStorage: Equatable, @unchecked Sendable {
    static func == (lhs: PhotoFileIdentityStorage, rhs: PhotoFileIdentityStorage) -> Bool { lhs === rhs }

    private let lock = NSLock()
    private var value: FileOperationJournal.FileIdentity?

    init(_ value: FileOperationJournal.FileIdentity?) {
        self.value = value
    }

    func snapshot() -> FileOperationJournal.FileIdentity? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: FileOperationJournal.FileIdentity) {
        lock.lock()
        self.value = value
        lock.unlock()
    }
}

/// Evidence retained from the scan. A file creation date can be useful for
/// ordering, but never proves when a photograph was captured.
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

/// A calendar year with its era, so repeated era years such as Heisei 6 and
/// Reiwa 6 in the Japanese calendar stay distinct. Eras ascend chronologically.
struct CaptureYear: Hashable, Comparable, Sendable {
    let era: Int32
    let year: Int32

    init(era: Int, year: Int) {
        self.era = Int32(clamping: era)
        self.year = Int32(clamping: year)
    }

    init(_ date: Date, calendar: Calendar) {
        let components = calendar.dateComponents([.era, .year], from: date)
        self.init(era: components.era ?? 0, year: components.year ?? 0)
    }

    static func < (lhs: CaptureYear, rhs: CaptureYear) -> Bool {
        (lhs.era, lhs.year) < (rhs.era, rhs.year)
    }

    /// A noon inside this era-year for labels. An era that begins mid-year
    /// (Reiwa 1) does not contain January 1, so December 31 is tried next.
    func representativeDate(in calendar: Calendar) -> Date? {
        for (month, day) in [(1, 1), (12, 31)] {
            let components = DateComponents(era: Int(era), year: Int(year), month: month, day: day, hour: 12)
            if let date = calendar.date(from: components), CaptureYear(date, calendar: calendar) == self {
                return date
            }
        }
        return nil
    }
}

/// Each capture day's start, year and label, worked out once for a pass that
/// builds many files.
final class CaptureDays: @unchecked Sendable {
    struct Day { let start: Date, end: Date, year: CaptureYear, label: String? }

    private let calendar = Calendar.current
    private let labelsShareDays = AppDateFormat.dayTimeZone == TimeZone.current
    private let lock = NSLock()
    /// By UTC day, which can hold parts of several local days.
    private var days: [Int: [Day]] = [:]

    func day(of date: Date) -> Day? {
        let seconds = date.timeIntervalSinceReferenceDate
        guard abs(seconds) < 1e11 else { return nil }
        let key = Int((seconds / 86_400).rounded(.down))
        lock.lock()
        defer { lock.unlock() }
        if let known = days[key]?.first(where: { $0.start <= date && date < $0.end }) { return known }
        guard let interval = calendar.dateInterval(of: .day, for: date),
              interval.start == calendar.startOfDay(for: date) else { return nil }
        let day = Day(start: interval.start, end: interval.end, year: CaptureYear(date, calendar: calendar),
                      label: labelsShareDays ? AppDateFormat.day(date) : nil)
        days[key, default: []].append(day)
        return day
    }
}

/// One physical media file and everything Louppe learned about it.
///
/// RAW+JPEG pairing is a presentation choice, so the individual files retain
/// their own metadata and ratings even while `PhotoItem` exposes them as one
/// review item. A JPEG partner discovered during a paired scan starts as a
/// lightweight record and is enriched only if separate review is requested.
/// Equal files are the same scanned record. Copies share their decision, stars,
/// color and scanned identity, so equality can't see any of those change:
/// compare `metadataState` and `contentRevision` too.
struct PhotoFile: Identifiable, Equatable, Sendable {
    let id: String
    /// Previous human-readable sidecars used the decoded relative path. Keep
    /// that alias for one-way migration to the byte-exact percent-encoded ID.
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
    /// Era and year of `captureDate`, cached for the Year filter.
    let captureYear: CaptureYear?
    let cameraModel: String?
    let lensModel: String?
    let filmSimulation: FujiFilmSimulation?
    let subfolder: String?
    let aperture: Double?
    let shutterSpeed: Double?
    let iso: Double?
    /// Where the camera or phone recorded this file, read with the rest of its
    /// header. Only the map view and its place filter use it.
    var location: PhotoGPSCoordinate?
    let modificationDate: Date?
    let fileSize: Int64
    /// Physical identity captured during folder scanning. File operations and
    /// schema-4 rating restore refuse to adopt a same-path replacement.
    private let identityStorage: PhotoFileIdentityStorage
    var scannedIdentity: FileOperationJournal.FileIdentity? {
        identityStorage.snapshot()
    }
    let searchableText: String
    /// False for an inventory file awaiting metadata or a hidden JPEG partner
    /// whose EXIF is deferred until separate review. Filesystem identity and
    /// media kind are already authoritative in either case.
    let metadataIsLoaded: Bool
    let photosMedia: PhotosMediaReference?
    private let metadataStorage: PhotoFileMetadataStorage

    var rating: Rating {
        get { metadataStorage.rating }
        nonmutating set { metadataStorage.setRating(newValue) }
    }

    var ratedAt: Date? {
        get { metadataSnapshot.ratedAt }
        nonmutating set { metadataStorage.setRatedAt(newValue) }
    }

    var starRating: StarRating? { metadataSnapshot.starRating }
    var starsChangedAt: Date? { metadataSnapshot.starsChangedAt }
    var colorLabel: PhotoColorLabel? { metadataSnapshot.colorLabel }
    var colorChangedAt: Date? { metadataSnapshot.colorChangedAt }

    var metadataSnapshot: PhotoFileMetadataSnapshot {
        metadataStorage.snapshot(fileID: id)
    }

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
        calendar: Calendar = .current,
        days: CaptureDays? = nil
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
        let day = self.captureDate.flatMap { days?.day(of: $0) }
        self.captureDay = day?.start ?? self.captureDate.map { calendar.startOfDay(for: $0) }
        self.captureYear = day?.year ?? self.captureDate.map { CaptureYear($0, calendar: calendar) }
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
        self.metadataStorage = PhotoFileMetadataStorage(
            rating: rating,
            ratedAt: ratedAt,
            starRating: starRating,
            starsChangedAt: starsChangedAt,
            colorLabel: colorLabel,
            colorChangedAt: colorChangedAt
        )

        var parts = [displayName, fileTypeLabel, mediaKind.label]
        if let subfolder { parts.append(subfolder) }
        if let cameraModel { parts.append(cameraModel) }
        if let lensModel { parts.append(lensModel) }
        if let filmSimulation { parts.append(filmSimulation.label) }
        if let captureDate {
            parts.append(captureDate == self.captureDate ? day?.label ?? AppDateFormat.day(captureDate)
                : AppDateFormat.day(captureDate))
        }
        searchableText = PhotoItem.normalizeForSearch(parts.joined(separator: " "))
    }

    func setRating(_ rating: Rating, ratedAt: Date?) {
        metadataStorage.set(rating: rating, ratedAt: ratedAt)
    }

    func setStars(_ starRating: StarRating?, changedAt: Date?) {
        metadataStorage.setStars(starRating, changedAt: changedAt)
    }

    func setColor(_ colorLabel: PhotoColorLabel?, changedAt: Date?) {
        metadataStorage.setColor(colorLabel, changedAt: changedAt)
    }

    func restoreMetadata(_ snapshot: PhotoFileMetadataSnapshot) {
        metadataStorage.restore(snapshot)
    }

    /// Refreshes the scan-time checkpoint after a verified Louppe-owned
    /// rename/rollback. Callers capture first and publish second, so a failed
    /// stat never erases the last known identity.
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

    private static func makeFileTypeLabel(url: URL, mediaKind: MediaKind) -> String {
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

enum PhotoItemRatingState: Equatable, Hashable, Sendable {
    case yes
    case no
    case undecided
    case mixed

    var effectiveRating: Rating {
        switch self {
        case .yes: return .yes
        case .no: return .no
        case .undecided, .mixed: return .undecided
        }
    }

    /// One distinct bit per state, for prepared filter membership.
    var filterBit: UInt8 {
        switch self {
        case .yes: return 1
        case .no: return 2
        case .undecided: return 4
        case .mixed: return 8
        }
    }

    /// A pair whose files differ is Mixed.
    init(primary: Rating, paired: Rating?) {
        if let paired, paired != primary {
            self = .mixed
            return
        }
        switch primary {
        case .yes: self = .yes
        case .no: self = .no
        case .undecided: self = .undecided
        }
    }
}

enum PhotoItemStarRatingState: Equatable, Hashable, Sendable {
    case unrated
    case stars(StarRating)
    case mixed
}

enum PhotoItemColorLabelState: Equatable, Hashable, Sendable {
    case none
    case label(PhotoColorLabel)
    case mixed
}

/// One coherent read of every mutable metadata dimension represented by a
/// projected item. Each physical file contributes one complete lock-backed
/// snapshot, so filtering and export planning cannot combine fields captured
/// at different moments.
struct PhotoItemMetadataState: Equatable, Sendable {
    let decision: PhotoItemRatingState
    let stars: PhotoItemStarRatingState
    let color: PhotoItemColorLabelState

    init(
        primary: PhotoFileMetadataSnapshot,
        paired: PhotoFileMetadataSnapshot?
    ) {
        decision = PhotoItemRatingState(primary: primary.rating, paired: paired?.rating)

        if let paired, paired.starRating != primary.starRating {
            stars = .mixed
        } else {
            stars = primary.starRating.map(PhotoItemStarRatingState.stars)
                ?? .unrated
        }

        if let paired, paired.colorLabel != primary.colorLabel {
            color = .mixed
        } else {
            color = primary.colorLabel.map(PhotoItemColorLabelState.label)
                ?? .none
        }
    }
}

extension PhotoItemMetadataState {
    static let unmarked = PhotoItemMetadataState(decision: .undecided, stars: .unrated, color: .none)

    init(decision: PhotoItemRatingState, stars: PhotoItemStarRatingState, color: PhotoItemColorLabelState) {
        self.decision = decision
        self.stars = stars
        self.color = color
    }

    /// What a selection shows for both: each value they share, or Mixed.
    func common(with other: Self) -> Self {
        Self(decision: decision == other.decision ? decision : .mixed,
             stars: stars == other.stars ? stars : .mixed,
             color: color == other.color ? color : .mixed)
    }

    var isMixedThroughout: Bool { decision == .mixed && stars == .mixed && color == .mixed }
}

/// Immutable identity of the physical bytes represented by a scanned item.
///
/// Relative item IDs intentionally survive a same-folder rescan, so they are
/// presentation identity rather than content identity. Async media work and
/// caches use this value instead: a same-path replacement receives a different
/// revision even when its filename and modification date were preserved.
struct PhotoContentRevision: Hashable, Sendable {
    struct Timestamp: Hashable, Sendable {
        let seconds: Int64
        let nanoseconds: Int64

        fileprivate init(_ value: FileOperationJournal.FileIdentity.Timestamp) {
            seconds = value.seconds
            nanoseconds = value.nanoseconds
        }

        fileprivate var date: Date {
            Date(
                timeIntervalSince1970:
                    TimeInterval(seconds)
                    + TimeInterval(nanoseconds) / 1_000_000_000
            )
        }

        fileprivate var cacheIdentity: String {
            "\(seconds):\(nanoseconds)"
        }
    }

    struct StableFileIdentity: Hashable, Sendable {
        let volumeRootPath: String
        let volumeUUIDString: String?
        let systemNumber: UInt64
        let fileNumber: UInt64
        let logicalSize: Int64?
        let modificationTime: Timestamp?
        let statusChangeTime: Timestamp?
        let birthTime: Timestamp?

        fileprivate init(_ value: FileOperationJournal.FileIdentity) {
            volumeRootPath = value.volumeRootPath
            volumeUUIDString = value.volumeUUIDString
            systemNumber = value.systemNumber
            fileNumber = value.fileNumber
            logicalSize = value.logicalSize
            modificationTime = value.modificationTime.map(Timestamp.init)
            statusChangeTime = value.statusChangeTime.map(Timestamp.init)
            birthTime = value.birthTime.map(Timestamp.init)
        }

        fileprivate var latestSourceTimestamp: Date? {
            [modificationTime, statusChangeTime, birthTime]
                .compactMap { $0?.date }
                .max()
        }

        /// v6 disk/memory identity. macOS can assign a remounted volume a new
        /// device number or mount point; a stable volume UUID supersedes both,
        /// as in the file-operation and persistence validators. UUID-less
        /// volumes keep requiring the mount root and device number. Inode,
        /// birth, size, mtime and ctime still reject same-path replacements.
        fileprivate var cacheIdentity: String {
            let volume: String
            if let volumeUUIDString {
                volume = "volume=uuid:\(PhotoContentRevision.encode(volumeUUIDString))"
            } else {
                volume = "volume=device:\(systemNumber):\(PhotoContentRevision.encode(volumeRootPath))"
            }
            return [
                volume,
                "file=\(fileNumber)",
                "size=\(logicalSize.map(String.init) ?? "-")",
                "mtime=\(modificationTime?.cacheIdentity ?? "-")",
                "ctime=\(statusChangeTime?.cacheIdentity ?? "-")",
                "birth=\(birthTime?.cacheIdentity ?? "-")",
            ].joined(separator: "|")
        }

        /// Exact v5 identity, including the mount root and device number.
        /// Read only to promote an existing v5 thumbnail; never write it.
        fileprivate var v5CacheIdentity: String {
            [
                "root=\(PhotoContentRevision.encode(volumeRootPath))",
                "uuid=\(PhotoContentRevision.encode(volumeUUIDString))",
                "system=\(systemNumber)",
                "file=\(fileNumber)",
                "size=\(logicalSize.map(String.init) ?? "-")",
                "mtime=\(modificationTime?.cacheIdentity ?? "-")",
                "ctime=\(statusChangeTime?.cacheIdentity ?? "-")",
                "birth=\(birthTime?.cacheIdentity ?? "-")",
            ].joined(separator: "|")
        }
    }

    let pathIdentity: String
    let modificationTimeBits: UInt64?
    let fileSize: Int64
    let mediaKind: MediaKind
    let stableFileIdentity: StableFileIdentity?

    fileprivate init(
        pathIdentity: String,
        modificationDate: Date?,
        fileSize: Int64,
        mediaKind: MediaKind,
        scannedIdentity: FileOperationJournal.FileIdentity?
    ) {
        self.pathIdentity = pathIdentity
        self.modificationTimeBits = modificationDate?
            .timeIntervalSince1970.bitPattern
        self.fileSize = fileSize
        self.mediaKind = mediaKind
        self.stableFileIdentity = scannedIdentity.map(StableFileIdentity.init)
    }

    /// Earliest trustworthy creation time for a compatibility thumbnail. A
    /// cache file older than this scan identity could belong to a replaced file.
    var compatibilityCacheFloorDate: Date? {
        if let identityDate = stableFileIdentity?.latestSourceTimestamp {
            return identityDate
        }
        return modificationTimeBits.map {
            Date(timeIntervalSince1970: TimeInterval(bitPattern: $0))
        }
    }

    /// Stable, unambiguous text form used inside the hashed disk-cache key.
    var cacheIdentity: String {
        cacheIdentity(fileIdentity: stableFileIdentity?.cacheIdentity)
    }

    /// The exact identity text inside v5 disk keys. It is at least as specific
    /// as `cacheIdentity`, so a v5 file may be promoted to the current key.
    var v5CacheIdentity: String {
        cacheIdentity(fileIdentity: stableFileIdentity?.v5CacheIdentity)
    }

    private func cacheIdentity(fileIdentity: String?) -> String {
        [
            "path=\(Self.encode(pathIdentity))",
            "mtime=\(modificationTimeBits.map(String.init) ?? "-")",
            "size=\(fileSize)",
            "kind=\(mediaKind.rawValue)",
            "identity=\(fileIdentity ?? "-")",
        ].joined(separator: "|")
    }

    private static func encode(_ value: String?) -> String {
        guard let value else { return "-" }
        return "\(value.utf8.count):\(value)"
    }
}

/// Equality is that of `PhotoFile`: it can't see a changed decision, star
/// rating, color label or scanned identity.
struct PhotoItem: Identifiable, Equatable, Sendable {
    /// The primary file is the visible authority while a RAW+JPEG pair is
    /// grouped. `pairedFile` still retains the JPEG's independent rating and
    /// metadata so regrouping never loses information.
    private(set) var primaryFile: PhotoFile
    private(set) var pairedFile: PhotoFile?

    var id: String { primaryFile.id }
    var primaryURL: URL { primaryFile.url }
    var pairedURL: URL? { pairedFile?.url }
    var displayName: String { primaryFile.displayName }
    var fileTypeLabel: String {
        pairedFile.map { "RAW + \($0.fileTypeLabel)" } ?? primaryFile.fileTypeLabel
    }
    var mediaKind: MediaKind { primaryFile.mediaKind }
    var duration: TimeInterval? { primaryFile.duration }
    var videoDimensions: CGSize? { primaryFile.videoDimensions }
    var videoCodec: String? { primaryFile.videoCodec }
    var videoFrameRate: Double? { primaryFile.videoFrameRate }
    var videoResolution: VideoResolution? {
        guard isVideo,
              let size = videoDimensions,
              let width = MediaNumeric.pixelDimension(size.width),
              let height = MediaNumeric.pixelDimension(size.height)
        else { return nil }
        return VideoResolution(width: width, height: height)
    }
    var videoResolutionLabel: String? { videoResolution?.displayLabel }
    var videoIsPlayable: Bool { primaryFile.videoIsPlayable }
    var audioCodec: String? { primaryFile.audioCodec }
    var audioIsPlayable: Bool { primaryFile.audioIsPlayable }
    var captureDate: Date? { primaryFile.captureDate }
    var captureDateEvidence: CaptureDateEvidence? { primaryFile.captureDateEvidence }
    var captureDay: Date? { primaryFile.captureDay }
    var captureYear: CaptureYear? { primaryFile.captureYear }
    var cameraModel: String? { primaryFile.cameraModel }
    var lensModel: String? { primaryFile.lensModel }
    /// Pairing keeps the primary file authoritative, just like camera/exposure.
    /// Splitting reveals the JPEG's own separately indexed simulation.
    var filmSimulation: FujiFilmSimulation? { primaryFile.filmSimulation }
    var filmSimulationFacet: FujiFilmSimulation { filmSimulation ?? .notRecorded }
    var subfolder: String? { primaryFile.subfolder }
    var aperture: Double? { primaryFile.aperture }
    var shutterSpeed: Double? { primaryFile.shutterSpeed }
    var iso: Double? { primaryFile.iso }
    /// A pair is one moment: a RAW without a position uses its loaded JPEG's.
    var location: PhotoGPSCoordinate? { primaryFile.location ?? pairedFile?.location }
    /// For a location read after opening; everything else about the file stays.
    mutating func setLocation(_ location: PhotoGPSCoordinate?, ofFile id: String) {
        if primaryFile.id == id { primaryFile.location = location }
        if pairedFile?.id == id { pairedFile?.location = location }
    }
    var primaryModificationDate: Date? { primaryFile.modificationDate }
    var fileSize: Int64 { primaryFile.fileSize }
    var pairedFileSize: Int64 { pairedFile?.fileSize ?? 0 }
    var contentRevision: PhotoContentRevision {
        PhotoContentRevision(
            pathIdentity: primaryURL.path(percentEncoded: true),
            modificationDate: primaryModificationDate,
            fileSize: fileSize,
            mediaKind: mediaKind,
            scannedIdentity: primaryFile.scannedIdentity
        )
    }
    let searchableText: String

    var metadataState: PhotoItemMetadataState {
        PhotoItemMetadataState(
            primary: primaryFile.metadataSnapshot,
            paired: pairedFile?.metadataSnapshot
        )
    }

    /// One narrow locked read per physical file; dates, stars and color
    /// stay unread. Use `metadataState` when other dimensions are needed too.
    var ratingState: PhotoItemRatingState {
        PhotoItemRatingState(primary: primaryFile.rating, paired: pairedFile?.rating)
    }

    /// Existing filtering/export code consumes the three-state rating. A
    /// mixed pair behaves conservatively as unresolved until the user rates
    /// it together, while `ratingState` keeps the UI honest.
    var rating: Rating {
        get { ratingState.effectiveRating }
        nonmutating set {
            primaryFile.rating = newValue
            pairedFile?.rating = newValue
        }
    }

    var ratedAt: Date? {
        get { primaryFile.ratedAt }
        nonmutating set {
            primaryFile.ratedAt = newValue
            pairedFile?.ratedAt = newValue
        }
    }

    var hasMixedRatings: Bool { ratingState == .mixed }
    var hasAnyRating: Bool {
        individualFiles.contains { $0.rating != .undecided }
    }
    var hasStarsOrColorLabel: Bool {
        primaryFile.starRating != nil || primaryFile.colorLabel != nil
            || pairedFile?.starRating != nil || pairedFile?.colorLabel != nil
    }
    var individualFiles: [PhotoFile] {
        var files = [primaryFile]
        if let pairedFile { files.append(pairedFile) }
        return files
    }
    /// Copies no file record, unlike `individualFiles`: lists read it for every item.
    var physicalFileIDs: [String] {
        pairedFile.map { [primaryFile.id, $0.id] } ?? [primaryFile.id]
    }
    var metadataSnapshots: [PhotoFileMetadataSnapshot] {
        individualFiles.map(\.metadataSnapshot)
    }

    var starRatingState: PhotoItemStarRatingState { metadataState.stars }

    var colorLabelState: PhotoItemColorLabelState { metadataState.color }

    /// Update the pair atomically per physical file while keeping PhotoItem's
    /// much larger immutable metadata value untouched.
    func setRating(_ rating: Rating, ratedAt: Date?) {
        primaryFile.setRating(rating, ratedAt: ratedAt)
        pairedFile?.setRating(rating, ratedAt: ratedAt)
    }

    func setStars(_ starRating: StarRating?, changedAt: Date?) {
        primaryFile.setStars(starRating, changedAt: changedAt)
        pairedFile?.setStars(starRating, changedAt: changedAt)
    }

    func setColor(_ colorLabel: PhotoColorLabel?, changedAt: Date?) {
        primaryFile.setColor(colorLabel, changedAt: changedAt)
        pairedFile?.setColor(colorLabel, changedAt: changedAt)
    }

    init(primaryFile: PhotoFile, pairedFile: PhotoFile? = nil) {
        self.primaryFile = primaryFile
        self.pairedFile = pairedFile
        searchableText = Self.makeSearchableText(
            primaryFile: primaryFile,
            pairedFile: pairedFile
        )
    }

    init(
        id: String,
        primaryURL: URL,
        pairedURL: URL?,
        captureDate: Date?,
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
        primaryModificationDate: Date? = nil,
        fileSize: Int64,
        pairedFileSize: Int64 = 0,
        rating: Rating = .undecided,
        ratedAt: Date? = nil,
        starRating: StarRating? = nil,
        starsChangedAt: Date? = nil,
        colorLabel: PhotoColorLabel? = nil,
        colorChangedAt: Date? = nil,
        location: PhotoGPSCoordinate? = nil
    ) {
        primaryFile = PhotoFile(
            id: id,
            url: primaryURL,
            captureDate: captureDate,
            cameraModel: cameraModel,
            lensModel: lensModel,
            filmSimulation: filmSimulation,
            aperture: aperture,
            shutterSpeed: shutterSpeed,
            iso: iso,
            mediaKind: mediaKind,
            duration: duration,
            videoDimensions: videoDimensions,
            videoCodec: videoCodec,
            videoFrameRate: videoFrameRate,
            videoIsPlayable: videoIsPlayable,
            audioCodec: audioCodec,
            audioIsPlayable: audioIsPlayable,
            modificationDate: primaryModificationDate,
            fileSize: fileSize,
            scannedIdentity: try? FileOperationJournal.captureIdentity(
                at: primaryURL
            ),
            rating: rating,
            ratedAt: ratedAt,
            starRating: starRating,
            starsChangedAt: starsChangedAt,
            colorLabel: colorLabel,
            colorChangedAt: colorChangedAt,
            location: location
        )
        if let pairedURL {
            let parent = (id as NSString).deletingLastPathComponent
            let pairedID = parent.isEmpty
                ? pairedURL.lastPathComponent
                : "\(parent)/\(pairedURL.lastPathComponent)"
            pairedFile = PhotoFile(
                id: pairedID,
                url: pairedURL,
                captureDate: captureDate,
                cameraModel: nil,
                lensModel: nil,
                modificationDate: nil,
                fileSize: pairedFileSize,
                scannedIdentity: try? FileOperationJournal.captureIdentity(
                    at: pairedURL
                ),
                metadataIsLoaded: false,
                rating: rating,
                ratedAt: ratedAt,
                starRating: starRating,
                starsChangedAt: starsChangedAt,
                colorLabel: colorLabel,
                colorChangedAt: colorChangedAt
            )
        } else {
            pairedFile = nil
        }
        searchableText = Self.makeSearchableText(
            primaryFile: primaryFile,
            pairedFile: pairedFile
        )
    }

    var isRaw: Bool {
        FolderScanner.rawExtensions.contains(primaryURL.pathExtension.lowercased())
    }

    var isVideo: Bool { mediaKind == .video }
    var isAudio: Bool { mediaKind == .audio }
    var isText: Bool { mediaKind == .text }

    var isPlayableMedia: Bool {
        switch mediaKind {
        case .photo, .text: return false
        case .video: return videoIsPlayable
        case .audio: return audioIsPlayable
        }
    }

    var hasVisualPreview: Bool {
        switch mediaKind {
        case .photo: return isSupported
        case .video: return videoIsPlayable
        case .audio, .text: return false
        }
    }

    /// Whether we can actually decode and preview this file. Unsupported visual
    /// files still appear in the session, just as a placeholder tile.
    var isSupported: Bool {
        if isText { return true }
        if isVideo || isAudio { return isPlayableMedia }
        return FolderScanner.supportedExtensions.contains(primaryURL.pathExtension.lowercased())
    }

    /// Photos can request an original for inspection before its format is known.
    /// This enables inspection controls, not local decoding or quality analysis
    /// of a synthetic review URL. The leased original owns those capabilities.
    var supportsPhotoInspection: Bool {
        mediaKind == .photo && (primaryFile.photosMedia != nil || isSupported)
    }

    /// Labels the camera/lens filter toggles group by. Files without EXIF
    /// (screenshots, videos…) collect under "Unknown" so they stay filterable.
    var cameraLabel: String { cameraModel ?? "Unknown" }
    var lensLabel: String { lensModel ?? "Unknown" }
    /// Root-level files collect under "None", the filter's explicit option
    /// for photos lying directly in the source folder.
    var subfolderLabel: String { subfolder ?? "None" }

    var allURLs: [URL] { individualFiles.map(\.url) }

    var totalFileSize: Int64 {
        let (total, overflowed) = fileSize.addingReportingOverflow(pairedFileSize)
        return overflowed ? Int64.max : total
    }

    func restoreRating(_ snapshot: PhotoFileMetadataSnapshot) {
        if primaryFile.id == snapshot.fileID {
            primaryFile.setRating(
                snapshot.rating,
                ratedAt: snapshot.ratedAt
            )
        } else if pairedFile?.id == snapshot.fileID {
            pairedFile?.setRating(
                snapshot.rating,
                ratedAt: snapshot.ratedAt
            )
        }
    }

    func restoreStars(_ snapshot: PhotoFileMetadataSnapshot) {
        if primaryFile.id == snapshot.fileID {
            primaryFile.setStars(snapshot.starRating, changedAt: snapshot.starsChangedAt)
        } else if pairedFile?.id == snapshot.fileID {
            pairedFile?.setStars(snapshot.starRating, changedAt: snapshot.starsChangedAt)
        }
    }

    func restoreColor(_ snapshot: PhotoFileMetadataSnapshot) {
        if primaryFile.id == snapshot.fileID {
            primaryFile.setColor(snapshot.colorLabel, changedAt: snapshot.colorChangedAt)
        } else if pairedFile?.id == snapshot.fileID {
            pairedFile?.setColor(snapshot.colorLabel, changedAt: snapshot.colorChangedAt)
        }
    }

    func restoreMetadata(_ snapshot: PhotoFileMetadataSnapshot) {
        if primaryFile.id == snapshot.fileID {
            primaryFile.restoreMetadata(snapshot)
        } else if pairedFile?.id == snapshot.fileID {
            pairedFile?.restoreMetadata(snapshot)
        }
    }

    private static func makeSearchableText(
        primaryFile: PhotoFile,
        pairedFile: PhotoFile?
    ) -> String {
        guard let pairedFile else { return primaryFile.searchableText }
        return normalizeForSearch(
            L10n.text("\(primaryFile.searchableText) \(pairedFile.searchableText) RAW + JPEG")
        )
    }

    static func normalizeForSearch(_ text: String) -> String {
        foldsASCIIPlainly ? plainlyFolded(text) ?? folded(text) : folded(text)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    /// False where folding changes ASCII other than by A–Z, as Turkish does.
    private static let foldsASCIIPlainly: Bool = {
        let ascii = String(decoding: (0..<128).map { UInt8($0) }, as: UTF8.self)
        return plainlyFolded(ascii).map { Array($0.utf8) == Array(folded(ascii).utf8) } ?? false
    }()

    /// Nil unless every byte is ASCII.
    private static func plainlyFolded(_ text: String) -> String? {
        var text = text
        return text.withUTF8 { source in
            guard source.allSatisfy({ $0 < 128 }) else { return nil }
            return String(unsafeUninitializedCapacity: source.count) { target in
                for (index, byte) in source.enumerated() {
                    target[index] = (65...90).contains(byte) ? byte | 32 : byte
                }
                return source.count
            }
        }
    }
}

// MARK: - Multi-selection metadata

/// The small, scan-metadata-only summary shown by the Info panel when several
/// photo items are selected. Building it never reopens files, and distinct
/// camera/lens/type values are retained rather than collapsed to “Mixed”.
struct PhotoSelectionSummary: Equatable {
    let count: Int
    let fileCount: Int
    let photoCount: Int
    let videoCount: Int
    let audioCount: Int
    let textCount: Int
    let cameras: [String]
    let lenses: [String]
    let filmSimulations: [String]
    let captureDayRange: ClosedRange<Date>?
    let unknownDateCount: Int
    let totalBytes: Int64
    let fileTypes: [String]

    init(items: [PhotoItem]) {
        self.init(items: items, selected: items.indices)
    }

    /// One pass that copies no photo's record. `selected` holds valid indices.
    init(items: [PhotoItem], selected: some Collection<Int>) {
        var fileCount = 0, unknownDateCount = 0
        var kinds: [MediaKind: Int] = [:]
        var cameras = Set<String?>(), lenses = Set<String?>(), fileTypes = Set<String>()
        var filmSimulations = Set<FujiFilmSimulation>()
        var captureDayRange: ClosedRange<Date>?
        var totalBytes: Int64 = 0
        for index in selected {
            fileCount += items[index].pairedFile == nil ? 1 : 2
            kinds[items[index].mediaKind, default: 0] += 1
            cameras.insert(items[index].cameraModel)
            lenses.insert(items[index].lensModel)
            if let film = items[index].filmSimulation { filmSimulations.insert(film) }
            fileTypes.insert(items[index].fileTypeLabel)
            if let day = items[index].captureDay {
                captureDayRange = captureDayRange.map { min($0.lowerBound, day)...max($0.upperBound, day) } ?? day...day
            } else {
                unknownDateCount += 1
            }
            let (sum, overflowed) = totalBytes.addingReportingOverflow(items[index].totalFileSize)
            totalBytes = overflowed ? Int64.max : sum
        }
        count = selected.count
        self.fileCount = fileCount
        photoCount = kinds[.photo] ?? 0
        videoCount = kinds[.video] ?? 0
        audioCount = kinds[.audio] ?? 0
        textCount = kinds[.text] ?? 0
        self.cameras = Self.distinctMetadataLabels(cameras)
        self.lenses = Self.distinctMetadataLabels(lenses)
        self.filmSimulations = Set(filmSimulations.map(\.label)).sorted(by: Self.localizedOrder)
        self.captureDayRange = captureDayRange
        self.unknownDateCount = unknownDateCount
        self.totalBytes = totalBytes
        self.fileTypes = fileTypes.sorted(by: Self.localizedOrder)
    }

    private static func distinctMetadataLabels(_ values: Set<String?>) -> [String] {
        var known = Set<String>()
        var hasUnknown = false
        for value in values {
            if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                known.insert(value)
            } else {
                hasUnknown = true
            }
        }
        var result = known.sorted(by: localizedOrder)
        if hasUnknown { result.append(L10n.text("Unknown")) }
        return result
    }

    private static func localizedOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}

// MARK: - Clean up

/// Which media items the two rating-based Clean Up actions are allowed to
/// consider. Trashing the selection directly is intentionally independent of
/// this choice.
enum CleanUpScope: Hashable, Sendable {
    case all
    case filtered
    case selected

    func candidateIndices<All: Sequence>(
        all: All,
        filtered: [Int],
        selected: Set<Int>
    ) -> [Int] where All.Element == Int {
        switch self {
        case .all:
            return Array(all)
        case .filtered:
            return filtered
        case .selected:
            return selected.sorted()
        }
    }
}

/// The clean-up actions. All of them move files to the macOS Trash — never a
/// permanent delete — so they're recoverable with ⌘Z or from the Trash itself.
/// Which photos each mode targets is decided in `SessionStore.cleanUpTargets`.
enum CleanUpMode: Equatable, Sendable {
    /// Trash the currently selected photo(s).
    case selection
    /// Trash the photos marked No; Yes and Unmarked photos stay in the folder.
    case trashNo
    /// Keep only the photos marked Yes; everything else is trashed.
    case keepOnlyYes
    /// Trash only the JPEG member of each unambiguous RAW+JPEG pair.
    case pairedJPEGs
    /// Trash only the RAW member of each unambiguous RAW+JPEG pair.
    case pairedRAWs
}

// MARK: - Export

/// What the Export dialog does with the files of the chosen ratings.
enum ExportMode: Equatable, Sendable {
    /// Duplicate the files at the destination; originals stay untouched.
    case copy
    /// Transfer the files to the destination. Moved photos leave the session,
    /// and the move is not undoable in Louppe — the files themselves stay
    /// intact at the destination.
    case move
    /// Merge Louppe's current review metadata into sidecars beside the
    /// originals. No media is copied, moved, or embedded.
    case metadataXMP
}

/// Pure AND predicate shared by Export's count snapshot and execution input.
struct ExportSelectionPredicate: Equatable, Sendable {
    static let allStarStates = Set(
        [PhotoItemStarRatingState.unrated, .mixed]
            + StarRating.allCases.map(PhotoItemStarRatingState.stars)
    )
    static let allColorStates = Set(
        [PhotoItemColorLabelState.none, .mixed]
            + PhotoColorLabel.allCases.map(PhotoItemColorLabelState.label)
    )

    var decisions: Set<Rating> = [.yes]
    var starStates = allStarStates
    var colorStates = allColorStates

    func matches(_ item: PhotoItem) -> Bool {
        matches(item.metadataState)
    }

    func matches(_ metadata: PhotoItemMetadataState) -> Bool {
        guard decisions.contains(metadata.decision.effectiveRating) else {
            return false
        }
        return starStates.contains(metadata.stars)
            && colorStates.contains(metadata.color)
    }
}

/// One prepared pass over the current session. SwiftUI reads these cached
/// totals instead of repeatedly filtering the whole item array while laying
/// out the Export sheet.
struct ExportSelectionSnapshot: Equatable, Sendable {
    static let empty = ExportSelectionSnapshot(
        itemIndices: [],
        physicalFileCount: 0,
        mixedDecisionCount: 0,
        mixedStarsCount: 0,
        mixedColorCount: 0
    )

    let itemIndices: [Int]
    let physicalFileCount: Int
    let mixedDecisionCount: Int
    let mixedStarsCount: Int
    let mixedColorCount: Int

    var itemCount: Int { itemIndices.count }

    init(
        items: [PhotoItem],
        candidateIndices: [Int]? = nil,
        predicate: ExportSelectionPredicate
    ) {
        var indices: [Int] = []
        var files = 0
        var mixedDecisions = 0
        var mixedStars = 0
        var mixedColors = 0
        let candidates = candidateIndices ?? Array(items.indices)
        indices.reserveCapacity(candidates.count)
        for index in candidates where items.indices.contains(index) {
            let item = items[index]
            let metadata = item.metadataState
            guard predicate.matches(metadata) else { continue }
            indices.append(index)
            files += item.allURLs.count
            if metadata.decision == .mixed { mixedDecisions += 1 }
            if metadata.stars == .mixed { mixedStars += 1 }
            if metadata.color == .mixed { mixedColors += 1 }
        }
        self.init(
            itemIndices: indices,
            physicalFileCount: files,
            mixedDecisionCount: mixedDecisions,
            mixedStarsCount: mixedStars,
            mixedColorCount: mixedColors
        )
    }

    private init(
        itemIndices: [Int],
        physicalFileCount: Int,
        mixedDecisionCount: Int,
        mixedStarsCount: Int,
        mixedColorCount: Int
    ) {
        self.itemIndices = itemIndices
        self.physicalFileCount = physicalFileCount
        self.mixedDecisionCount = mixedDecisionCount
        self.mixedStarsCount = mixedStarsCount
        self.mixedColorCount = mixedColorCount
    }

    func selectedItems(from items: [PhotoItem]) -> [PhotoItem] {
        itemIndices.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }
}

// MARK: - Session sort

/// How the toolbar sort menu orders the visible photos.
struct PhotoSort: Hashable, Sendable {
    enum Key: String, CaseIterable, Hashable, Sendable {
        case captureDate
        case name
        case subfolder
        case folderHierarchy
        case fileType
        case mediaKind
        case camera
        case lens
        case aperture
        case shutterSpeed
        case iso
        case duration
        case videoResolution
        case videoFrameRate
        case videoCodec
        case decision
        case starRating
        case colorLabel

        var ascendingLabel: String {
            switch self {
            case .captureDate: return L10n.text("Oldest first")
            case .name, .subfolder, .fileType, .camera, .lens, .videoCodec: return "A–Z"
            case .folderHierarchy: return L10n.text("Folders A–Z")
            case .mediaKind: return L10n.text("Photos first")
            case .aperture: return L10n.text("Widest first")
            case .shutterSpeed: return L10n.text("Fastest first")
            case .iso: return L10n.text("Lowest first")
            case .duration: return L10n.text("Shortest first")
            case .videoResolution: return L10n.text("Smallest first")
            case .videoFrameRate: return L10n.text("Lowest first")
            case .decision: return L10n.text("Yes first")
            case .starRating: return L10n.text("Lowest first")
            case .colorLabel: return L10n.text("Red to Purple")
            }
        }

        var descendingLabel: String {
            switch self {
            case .captureDate: return L10n.text("Newest first")
            case .name, .subfolder, .fileType, .camera, .lens, .videoCodec: return "Z–A"
            case .folderHierarchy: return L10n.text("Folders Z–A")
            case .mediaKind: return L10n.text("Text first")
            case .aperture: return L10n.text("Narrowest first")
            case .shutterSpeed: return L10n.text("Slowest first")
            case .iso: return L10n.text("Highest first")
            case .duration: return L10n.text("Longest first")
            case .videoResolution: return L10n.text("Largest first")
            case .videoFrameRate: return L10n.text("Highest first")
            case .decision: return L10n.text("No first")
            case .starRating: return L10n.text("Highest first")
            case .colorLabel: return L10n.text("Purple to Red")
            }
        }

        /// Whether two adjacent photos in the sorted order belong to the same
        /// group. Name sorting never divides — every file name is unique, so
        /// groups would be meaningless.
        func sameGroup(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
            switch self {
            case .captureDate:
                // Compare the day buckets cached at scan time; fetching
                // Calendar.current per adjacent pair made every group rebuild
                // pay a calendar lookup for each visible photo.
                return a.captureDay == b.captureDay
            case .name:
                return true
            case .subfolder:
                return a.subfolderLabel == b.subfolderLabel
            case .folderHierarchy:
                return FolderPath.identity(for: a) == FolderPath.identity(for: b)
            case .fileType:
                return a.fileTypeLabel == b.fileTypeLabel
            case .mediaKind:
                return a.mediaKind == b.mediaKind
            case .camera:
                return a.cameraLabel == b.cameraLabel
            case .lens:
                return a.lensLabel == b.lensLabel
            case .aperture:
                return groupNumberBits(a.aperture) == groupNumberBits(b.aperture)
            case .shutterSpeed:
                return groupNumberBits(a.shutterSpeed) == groupNumberBits(b.shutterSpeed)
            case .iso:
                return groupNumberBits(a.iso) == groupNumberBits(b.iso)
            case .duration:
                return roundedDurationBucket(a.duration)
                    == roundedDurationBucket(b.duration)
            case .videoResolution:
                return a.videoResolution == b.videoResolution
            case .videoFrameRate:
                return groupNumberBits(a.videoFrameRate)
                    == groupNumberBits(b.videoFrameRate)
            case .videoCodec:
                return a.videoCodec == b.videoCodec
            case .decision:
                return a.ratingState == b.ratingState
            case .starRating:
                return a.starRatingState == b.starRatingState
            case .colorLabel:
                return a.colorLabelState == b.colorLabelState
            }
        }

        /// The header label for the group a photo opens, shown above dividers
        /// in the Grid and the Browser strip.
        func groupTitle(for item: PhotoItem) -> String {
            switch self {
            case .captureDate:
                guard let date = item.captureDate else { return L10n.text("Unknown date") }
                return AppDateFormat.day(date)
            case .name:
                return ""
            case .subfolder:
                return item.subfolder ?? L10n.text("None")
            case .folderHierarchy:
                return item.subfolder ?? L10n.text("Source folder")
            case .fileType:
                return item.fileTypeLabel
            case .mediaKind:
                return item.mediaKind.localizedLabel
            case .camera:
                return item.cameraModel ?? L10n.text("Unknown")
            case .lens:
                return item.lensModel ?? L10n.text("Unknown")
            case .aperture:
                guard let aperture = item.aperture else { return L10n.text("Unknown aperture") }
                return "f/\(MetadataFormat.decimal(aperture))"
            case .shutterSpeed:
                guard let shutter = item.shutterSpeed else { return L10n.text("Unknown shutter speed") }
                return MetadataFormat.shutter(shutter)
            case .iso:
                guard let iso = item.iso else { return L10n.text("Unknown ISO") }
                return "ISO \(MetadataFormat.iso(iso))"
            case .duration:
                return item.duration.map { MediaDurationFormat.display($0) } ?? L10n.text("Unknown duration")
            case .videoResolution:
                return item.videoResolutionLabel ?? L10n.text("Unknown resolution")
            case .videoFrameRate:
                guard let frameRate = item.videoFrameRate else {
                    return L10n.text("Unknown frame rate")
                }
                return VideoMetadataFormat.frameRate(frameRate)
            case .videoCodec:
                return item.videoCodec ?? L10n.text("Unknown video codec")
            case .decision:
                switch item.ratingState {
                case .yes: return L10n.text("Yes")
                case .undecided: return L10n.text("Unmarked")
                case .mixed: return L10n.text("Mixed")
                case .no: return L10n.text("No")
                }
            case .starRating:
                switch item.starRatingState {
                case .unrated: return L10n.text("Unrated")
                case .stars(let rating):
                    return L10n.plural("%lld stars", rating.count)
                case .mixed: return L10n.text("Mixed")
                }
            case .colorLabel:
                switch item.colorLabelState {
                case .none: return L10n.text("None")
                case .label(let label): return label.localizedDisplayName
                case .mixed: return L10n.text("Mixed")
                }
            }
        }

        /// Stable identity for a Grid section. Unlike an enumerated array
        /// offset or the first visible photo, this survives filtering members
        /// in and out of an otherwise unchanged metadata group.
        func groupID(for item: PhotoItem) -> PhotoGroup.ID {
            let value: PhotoGroup.ID.Value
            switch self {
            case .captureDate:
                value = .date(item.captureDay)
            case .name:
                value = .ungrouped
            case .subfolder:
                value = .text(item.subfolderLabel)
            case .folderHierarchy:
                value = .folderPath(FolderPath.identity(for: item))
            case .fileType:
                value = .text(item.fileTypeLabel)
            case .mediaKind:
                value = .mediaKind(item.mediaKind)
            case .camera:
                value = .text(item.cameraLabel)
            case .lens:
                value = .text(item.lensLabel)
            case .aperture:
                value = .numberBits(groupNumberBits(item.aperture))
            case .shutterSpeed:
                value = .numberBits(groupNumberBits(item.shutterSpeed))
            case .iso:
                value = .numberBits(groupNumberBits(item.iso))
            case .duration:
                value = .roundedDuration(roundedDurationBucket(item.duration))
            case .videoResolution:
                value = .text(item.videoResolutionLabel ?? "Unknown resolution")
            case .videoFrameRate:
                value = .numberBits(groupNumberBits(item.videoFrameRate))
            case .videoCodec:
                value = .text(item.videoCodec ?? "Unknown video codec")
            case .decision:
                value = .decision(item.ratingState)
            case .starRating:
                value = .stars(item.starRatingState)
            case .colorLabel:
                value = .color(item.colorLabelState)
            }
            return PhotoGroup.ID(key: self, value: value)
        }

        private func groupNumberBits(_ value: Double?) -> UInt64? {
            guard let value, value.isFinite else { return nil }
            // Swift considers -0 and +0 equal, so keep their group identity
            // equal too even though their raw IEEE bit patterns differ.
            return (value == 0 ? 0.0 : value).bitPattern
        }

        private func roundedDurationBucket(_ value: TimeInterval?) -> Int? {
            MediaNumeric.roundedNonnegativeInt(value)
        }
    }
    /// A relative source directory with lossless identity. Scanned file IDs
    /// already contain percent-encoded filesystem bytes; display strings alone
    /// would merge canonically equivalent Unicode folder names.
    struct FolderPath {
        private struct Component {
            let identity: Data
            let name: String
        }

        let identity: Data
        private let components: [Component]

        static func identity(for item: PhotoItem) -> Data {
            let path = item.primaryFile.id
            guard let separator = path.lastIndex(of: "/") else { return Data() }
            return Data(path[..<separator].utf8)
        }

        init(identity: Data) {
            self.identity = identity
            components = String(decoding: identity, as: UTF8.self)
                .split(separator: "/")
                .map {
                    let encodedName = String($0)
                    return Component(
                        identity: Data(encodedName.utf8),
                        name: encodedName.removingPercentEncoding ?? encodedName
                    )
                }
        }

        /// Depth-first folder order: a folder's own files always precede its
        /// descendants. Reversing changes sibling order, never tree structure.
        func isOrdered(before other: FolderPath, ascending: Bool) -> Bool {
            for (left, right) in zip(components, other.components) {
                guard left.identity != right.identity else { continue }
                let comparison = left.name.localizedStandardCompare(right.name)
                let precedes = comparison == .orderedSame
                    ? left.identity.lexicographicallyPrecedes(right.identity)
                    : comparison == .orderedAscending
                return ascending ? precedes : !precedes
            }
            return components.count < other.components.count
        }
    }

    var key: Key = .captureDate
    var ascending = true

    /// Comparator for the session's visible order. Photos without a capture
    /// date always sort to the end, whichever direction is chosen.
    func areInOrder(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        switch key {
        case .captureDate:
            return optionalValuesInOrder(a.captureDate, b.captureDate, ascending: ascending) {
                namesInOrder(a, b, ascending: true)
            }
        case .name:
            return namesInOrder(a, b, ascending: ascending)
        case .subfolder:
            return optionalStringsInOrder(a.subfolder, b.subfolder, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .folderHierarchy:
            let aFolder = FolderPath(identity: FolderPath.identity(for: a))
            let bFolder = FolderPath(identity: FolderPath.identity(for: b))
            if aFolder.identity != bFolder.identity {
                return aFolder.isOrdered(before: bFolder, ascending: ascending)
            }
            return dateThenNameInOrder(a, b)
        case .fileType:
            return stringsInOrder(a.fileTypeLabel, b.fileTypeLabel, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .mediaKind:
            let aValue = a.mediaKind.sortOrder
            let bValue = b.mediaKind.sortOrder
            if aValue != bValue { return ascending ? aValue < bValue : aValue > bValue }
            return dateThenNameInOrder(a, b)
        case .camera:
            return optionalStringsInOrder(a.cameraModel, b.cameraModel, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .lens:
            return optionalStringsInOrder(a.lensModel, b.lensModel, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .aperture:
            return optionalValuesInOrder(a.aperture, b.aperture, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .shutterSpeed:
            return optionalValuesInOrder(a.shutterSpeed, b.shutterSpeed, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .iso:
            return optionalValuesInOrder(a.iso, b.iso, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .duration:
            return optionalValuesInOrder(a.duration, b.duration, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .videoResolution:
            return optionalValuesInOrder(
                a.videoResolution,
                b.videoResolution,
                ascending: ascending
            ) {
                dateThenNameInOrder(a, b)
            }
        case .videoFrameRate:
            return optionalValuesInOrder(
                a.videoFrameRate,
                b.videoFrameRate,
                ascending: ascending
            ) {
                dateThenNameInOrder(a, b)
            }
        case .videoCodec:
            return optionalStringsInOrder(a.videoCodec, b.videoCodec, ascending: ascending) {
                dateThenNameInOrder(a, b)
            }
        case .decision:
            let aRank = decisionRank(a.ratingState)
            let bRank = decisionRank(b.ratingState)
            if aRank != bRank { return ascending ? aRank < bRank : aRank > bRank }
            return dateThenNameInOrder(a, b)
        case .starRating:
            return metadataValuesInOrder(
                starSortValue(a.starRatingState),
                starSortValue(b.starRatingState),
                ascending: ascending
            ) { dateThenNameInOrder(a, b) }
        case .colorLabel:
            return metadataValuesInOrder(
                colorSortValue(a.colorLabelState),
                colorSortValue(b.colorLabelState),
                ascending: ascending
            ) { dateThenNameInOrder(a, b) }
        }
    }

    /// PreparedSessionIndex captures mutable metadata once per item before a
    /// metadata sort. This overload avoids taking locks again for every
    /// O(N log N) comparison while retaining the same stable tie-breakers.
    func areInOrder(
        _ a: PhotoItem,
        metadata aMetadata: PhotoItemMetadataState,
        _ b: PhotoItem,
        metadata bMetadata: PhotoItemMetadataState
    ) -> Bool {
        switch key {
        case .decision:
            let aRank = decisionRank(aMetadata.decision)
            let bRank = decisionRank(bMetadata.decision)
            if aRank != bRank { return ascending ? aRank < bRank : aRank > bRank }
            return dateThenNameInOrder(a, b)
        case .starRating:
            return metadataValuesInOrder(
                starSortValue(aMetadata.stars),
                starSortValue(bMetadata.stars),
                ascending: ascending
            ) { dateThenNameInOrder(a, b) }
        case .colorLabel:
            return metadataValuesInOrder(
                colorSortValue(aMetadata.color),
                colorSortValue(bMetadata.color),
                ascending: ascending
            ) { dateThenNameInOrder(a, b) }
        default:
            return areInOrder(a, b)
        }
    }

    private func decisionRank(_ state: PhotoItemRatingState) -> Int {
        switch state {
        case .yes: return 0
        case .undecided: return 1
        case .mixed: return 2
        case .no: return 3
        }
    }

    /// The first component distinguishes a meaningful value from a special
    /// missing/Mixed bucket. Only the meaningful rank reverses direction.
    private func starSortValue(_ state: PhotoItemStarRatingState) -> (bucket: Int, rank: Int) {
        switch state {
        case .stars(let rating): return (0, rating.count)
        case .unrated: return (1, 0)
        case .mixed: return (1, 1)
        }
    }

    private func colorSortValue(_ state: PhotoItemColorLabelState) -> (bucket: Int, rank: Int) {
        switch state {
        case .label(let label):
            return (0, PhotoColorLabel.allCases.firstIndex(of: label) ?? 0)
        case .none: return (1, 0)
        case .mixed: return (1, 1)
        }
    }

    private func metadataValuesInOrder(
        _ a: (bucket: Int, rank: Int),
        _ b: (bucket: Int, rank: Int),
        ascending: Bool,
        tie: () -> Bool
    ) -> Bool {
        if a.bucket != b.bucket { return a.bucket < b.bucket }
        if a.rank != b.rank {
            return a.bucket == 0
                ? (ascending ? a.rank < b.rank : a.rank > b.rank)
                : a.rank < b.rank
        }
        return tie()
    }

    /// Finder-style name comparison (numbers compare numerically, so
    /// IMG_9 comes before IMG_10). Ties break on the stable id.
    private func namesInOrder(_ a: PhotoItem, _ b: PhotoItem, ascending: Bool) -> Bool {
        let comparison = a.displayName.localizedStandardCompare(b.displayName)
        if comparison != .orderedSame {
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        return a.id < b.id
    }

    /// Equal metadata values stay chronological, then Finder-name ordered.
    /// This tie-break is deliberately independent of the primary direction,
    /// making repeated sorts stable and predictable.
    private func dateThenNameInOrder(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        optionalValuesInOrder(a.captureDate, b.captureDate, ascending: true) {
            namesInOrder(a, b, ascending: true)
        }
    }

    private func optionalValuesInOrder<Value: Comparable>(
        _ a: Value?,
        _ b: Value?,
        ascending: Bool,
        tie: () -> Bool
    ) -> Bool {
        switch (a, b) {
        case let (a?, b?) where a != b:
            return ascending ? a < b : a > b
        case (.some, .some), (nil, nil):
            return tie()
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        }
    }

    private func stringsInOrder(
        _ a: String,
        _ b: String,
        ascending: Bool,
        tie: () -> Bool
    ) -> Bool {
        let comparison = a.localizedStandardCompare(b)
        guard comparison != .orderedSame else { return tie() }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }

    private func optionalStringsInOrder(
        _ a: String?,
        _ b: String?,
        ascending: Bool,
        tie: () -> Bool
    ) -> Bool {
        switch (a, b) {
        case let (a?, b?):
            return stringsInOrder(a, b, ascending: ascending, tie: tie)
        case (nil, nil):
            return tie()
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        }
    }

}

/// One run of visible photos that share the active sort key's value.
/// `title` is nil when division is off (or the key never divides), which
/// tells the views to draw no header at all.
struct PhotoGroup: Equatable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        enum Value: Hashable, Sendable {
            case ungrouped
            case date(Date?)
            case text(String)
            case folderPath(Data)
            case mediaKind(MediaKind)
            case numberBits(UInt64?)
            case roundedDuration(Int?)
            case decision(PhotoItemRatingState)
            case stars(PhotoItemStarRatingState)
            case color(PhotoItemColorLabelState)
        }

        let key: PhotoSort.Key?
        let value: Value

        static let ungrouped = ID(key: nil, value: .ungrouped)
    }

    let id: ID
    let title: String?
    let indices: [Int]
}

/// Total validation and rounded conversions for untrusted media metadata.
enum MediaNumeric {
    private static func finiteValue(
        _ value: Double?,
        in range: ClosedRange<Double>
    ) -> Double? {
        guard let value, value.isFinite, range.contains(value) else {
            return nil
        }
        return value
    }

    /// A rounded conversion that cannot trap at the floating-point edges.
    ///
    /// `Double(Int.max)` rounds up to 2^63 on 64-bit platforms, so comparing
    /// against that value before calling `Int(...)` is not sufficient.
    static func roundedNonnegativeInt(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return Int(exactly: value.rounded())
    }

    static func roundedPositiveInt(_ value: Double?) -> Int? {
        guard let rounded = roundedNonnegativeInt(value),
              rounded > 0 else { return nil }
        return rounded
    }

    // Deliberately generous physical/display limits. They reject corrupt
    // finite metadata without excluding plausible specialist equipment.
    static func aperture(_ value: Double?) -> Double? {
        finiteValue(value, in: 0.1...1_024).map(simplest)
    }

    static func iso(_ value: Double?) -> Double? {
        finiteValue(value, in: 1...10_000_000)
    }

    static func focalLength(_ value: Double?) -> Double? {
        finiteValue(value, in: 1...100_000)
    }

    static func frameRate(_ value: Double?) -> Double? {
        finiteValue(value, in: 0.01...1_000_000)
    }

    static func exposureCompensation(_ value: Double?) -> Double? {
        finiteValue(value, in: -100...100)
    }

    static func latitude(_ value: Double?) -> Double? {
        finiteValue(value, in: -90...90)
    }

    static func longitude(_ value: Double?) -> Double? {
        finiteValue(value, in: -180...180)
    }

    static func duration(_ value: TimeInterval?) -> TimeInterval? {
        guard let value,
              roundedNonnegativeInt(value) != nil else { return nil }
        return value
    }

    static func shutterSpeed(_ value: Double?) -> Double? {
        guard let value = finiteValue(
            value,
            in: (1.0 / 1_000_000_000)...86_400
        ) else { return nil }
        if value < 1 {
            guard roundedPositiveInt(1 / value) != nil else { return nil }
        }
        return simplest(value)
    }

    /// The simplest fraction equal to the value as a Float. The system gives a RAW's
    /// f/6.3 as 6.300000190736682 and a JPEG's as 6.3; groups and filters need one number.
    private static func simplest(_ value: Double) -> Double {
        let goal = Float(value)
        var rest = Double(goal)
        var (top, lastTop, bottom, lastBottom) = (1.0, 0.0, 0.0, 1.0)
        for _ in 0..<32 {
            let whole = rest.rounded(.down)
            (top, lastTop) = (whole * top + lastTop, top)
            (bottom, lastBottom) = (whole * bottom + lastBottom, bottom)
            if Float(top / bottom) == goal { return top / bottom }
            rest = 1 / (rest - whole)
        }
        return value
    }

    static func pixelDimension(_ value: CGFloat) -> Int? {
        guard let value = finiteValue(
            Double(value),
            in: 1...1_000_000
        ) else { return nil }
        return roundedPositiveInt(value)
    }
}

/// Scan-cached video dimensions in a sort-safe form. The display orientation
/// stays intact: a portrait clip does not collapse into its landscape twin.
struct VideoResolution: Hashable, Sendable, Comparable {
    let width: Int
    let height: Int

    var displayLabel: String { "\(width) × \(height)" }

    private var pixelCount: Int64 { Int64(width) * Int64(height) }

    static func < (lhs: VideoResolution, rhs: VideoResolution) -> Bool {
        if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
        if lhs.width != rhs.width { return lhs.width < rhs.width }
        return lhs.height < rhs.height
    }
}

enum VideoMetadataFormat {
    static func frameRate(_ value: Double) -> String {
        guard let frameRate = MediaNumeric.frameRate(value) else {
            return L10n.text("Unknown frame rate")
        }
        let text = String(format: "%.3f", frameRate)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        return L10n.text("\(text) fps")
    }
}

/// EXIF value formatting shared by the filter fields and group headers.
enum MetadataFormat {
    static func decimal(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        return String(format: "%.2f", value)
            .replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    static func shutter(_ seconds: Double) -> String {
        guard let seconds = MediaNumeric.shutterSpeed(seconds) else {
            return ""
        }
        if seconds >= 1 {
            return "\(decimal(seconds))s"
        }
        guard let denominator = MediaNumeric.roundedPositiveInt(1 / seconds)
        else { return "" }
        // A camera may write 10/1005; "0.01s" would say less than 1/101.
        if abs(seconds * Double(denominator) - 1) < 0.01 {
            return "1/\(denominator)"
        }
        return "\(decimal(seconds))s"
    }

    static func iso(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        return String(format: "%.0f", value)
    }
}

// MARK: - Session filter

enum DateFilterMode: Hashable {
    case range
    case specificYears
    case specificDates
}

enum QualityCueKind: String, CaseIterable, Hashable, Sendable {
    case highISO
    case slowShutter
    case highlightClipping
    case shadowClipping

    var title: String {
        switch self {
        case .highISO: return L10n.text("High ISO")
        case .slowShutter: return L10n.text("Slow shutter")
        case .highlightClipping: return L10n.text("Near-white area")
        case .shadowClipping: return L10n.text("Near-black area")
        }
    }

    var symbol: String {
        switch self {
        case .highISO: return "aqi.medium"
        case .slowShutter: return "timer"
        case .highlightClipping: return "sun.max"
        case .shadowClipping: return "moon"
        }
    }
}


/// What the toolbar filter menu narrows the session down to.
/// An inactive filter shows everything.
struct PhotoFilter: Equatable {
    /// Any selected cue matches; the result intersects every ordinary facet.
    var selectedQualityCues: Set<QualityCueKind> = []
    var searchText = ""
    /// These `Enabled` flags are internal effect flags, not UI toggles. The
    /// controls are always present; a flag becomes true only when the user
    /// narrows that folder-wide range (or unchecks a specific date).
    var dateEnabled = false
    var dateMode: DateFilterMode = .range
    var dateFrom = Date()
    var dateTo = Date()
    /// Exclusion sets make every discovered date visible by default and keep
    /// newly discovered values included after a future structural refresh.
    var excludedDates: Set<Date> = []
    var excludesUnknownDate = false
    /// Year mode keeps its own exclusions, independent of the day list.
    var excludedYears: Set<CaptureYear> = []
    var excludesUnknownYear = false
    /// Whether the stored Range bounds narrow the folder span, kept while
    /// another mode is active so a structural refresh clamps rather than
    /// resets them. `SessionStore.normalizeDateFilter` maintains it.
    var dateRangeIsNarrowed = false
    var apertureEnabled = false
    var apertureFrom = 0.0
    var apertureTo = 0.0
    var shutterEnabled = false
    var shutterFrom = 0.0
    var shutterTo = 0.0
    var isoEnabled = false
    var isoFrom = 0.0
    var isoTo = 0.0
    var durationEnabled = false
    var durationFrom = 0.0
    var durationTo = 0.0
    var videoFrameRateEnabled = false
    var videoFrameRateFrom = 0.0
    var videoFrameRateTo = 0.0
    /// Media categories switched off in a mixed photo/video folder.
    var excludedMediaKinds: Set<MediaKind> = []
    /// File-type labels the user has switched off. Empty = all types shown,
    /// so newly appearing types after a re-scan default to visible.
    var excludedTypes: Set<String> = []
    /// Same exclusion pattern for camera and lens labels.
    var excludedCameras: Set<String> = []
    var excludedLenses: Set<String> = []
    var excludedFilmSimulations: Set<FujiFilmSimulation> = []
    /// Video-specific facets only affect videos once the user narrows one of
    /// these values; photos and audio recordings stay untouched otherwise.
    var excludedVideoResolutions: Set<String> = []
    var excludedVideoCodecs: Set<String> = []
    /// Same exclusion pattern for subfolder labels ("None" = the folder root).
    var excludedSubfolders: Set<String> = []
    /// Review metadata facets use the same all-included-by-default exclusion
    /// convention as the existing file/camera/lens facets.
    var excludedDecisionStates: Set<PhotoItemRatingState> = []
    var excludedStarStates: Set<PhotoItemStarRatingState> = []
    var excludedColorStates: Set<PhotoItemColorLabelState> = []
    /// One area of the map, or everything without a location.
    var place: PlaceFilter?

    var isActive: Bool {
        !selectedQualityCues.isEmpty || !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || dateEnabled
            || apertureEnabled
            || shutterEnabled
            || isoEnabled
            || durationEnabled
            || videoFrameRateEnabled
            || !excludedMediaKinds.isEmpty
            || !excludedTypes.isEmpty
            || !excludedCameras.isEmpty
            || !excludedLenses.isEmpty
            || !excludedFilmSimulations.isEmpty
            || !excludedVideoResolutions.isEmpty
            || !excludedVideoCodecs.isEmpty
            || !excludedSubfolders.isEmpty
            || !excludedDecisionStates.isEmpty
            || !excludedStarStates.isEmpty
            || !excludedColorStates.isEmpty
            || place != nil
    }

}

/// Expensive, filter-wide work (date bounds and query normalization) is done
/// once before walking the photo list.
struct PreparedPhotoFilter {
    let excludedMediaKinds: Set<MediaKind>
    let excludedTypes: Set<String>
    let excludedCameras: Set<String>
    let excludedLenses: Set<String>
    let excludedFilmSimulations: Set<FujiFilmSimulation>
    let excludedVideoResolutions: Set<String>
    let excludedVideoCodecs: Set<String>
    let excludedSubfolders: Set<String>
    let excludedDecisionStates: Set<PhotoItemRatingState>
    /// `excludedDecisionStates` as bits, so the decision-only path skips hashing.
    private let excludedDecisionBits: UInt8
    let excludedStarStates: Set<PhotoItemStarRatingState>
    let excludedColorStates: Set<PhotoItemColorLabelState>
    let place: PlaceFilter?
    let dateRange: Range<Date>?
    let usesSpecificDates: Bool
    let excludedDates: Set<Date>
    let excludesUnknownDate: Bool
    let usesSpecificYears: Bool
    let excludedYears: Set<CaptureYear>
    let excludesUnknownYear: Bool
    let apertureRange: ClosedRange<Double>?
    let shutterRange: ClosedRange<Double>?
    let isoRange: ClosedRange<Double>?
    let durationRange: ClosedRange<Double>?
    let videoFrameRateRange: ClosedRange<Double>?
    let searchTokens: [Substring]
    /// UTF-8 bytes of every search token when all are non-empty printable
    /// ASCII; nil sends every item through the general matcher.
    private let printableASCIISearchTokens: [[UInt8]]?

    init(_ filter: PhotoFilter, calendar: Calendar = .current) {
        excludedMediaKinds = filter.excludedMediaKinds
        excludedTypes = filter.excludedTypes
        excludedCameras = filter.excludedCameras
        excludedLenses = filter.excludedLenses
        excludedFilmSimulations = filter.excludedFilmSimulations
        excludedVideoResolutions = filter.excludedVideoResolutions
        excludedVideoCodecs = filter.excludedVideoCodecs
        excludedSubfolders = filter.excludedSubfolders
        excludedDecisionStates = filter.excludedDecisionStates
        excludedDecisionBits = filter.excludedDecisionStates.reduce(0) { $0 | $1.filterBit }
        excludedStarStates = filter.excludedStarStates
        excludedColorStates = filter.excludedColorStates
        place = filter.place
        usesSpecificDates = filter.dateEnabled && filter.dateMode == .specificDates
        excludedDates = filter.excludedDates
        excludesUnknownDate = filter.excludesUnknownDate
        usesSpecificYears = filter.dateEnabled && filter.dateMode == .specificYears
        excludedYears = filter.excludedYears
        excludesUnknownYear = filter.excludesUnknownYear
        if filter.dateEnabled, filter.dateMode == .range,
           let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: filter.dateTo)) {
            dateRange = calendar.startOfDay(for: filter.dateFrom)..<end
        } else {
            dateRange = nil
        }
        apertureRange = Self.validRange(
            enabled: filter.apertureEnabled,
            from: filter.apertureFrom,
            to: filter.apertureTo
        )
        shutterRange = Self.validRange(
            enabled: filter.shutterEnabled,
            from: filter.shutterFrom,
            to: filter.shutterTo
        )
        isoRange = Self.validRange(
            enabled: filter.isoEnabled,
            from: filter.isoFrom,
            to: filter.isoTo
        )
        durationRange = Self.validRange(
            enabled: filter.durationEnabled,
            from: filter.durationFrom,
            to: filter.durationTo,
            allowsZero: true
        )
        videoFrameRateRange = Self.validRange(
            enabled: filter.videoFrameRateEnabled,
            from: filter.videoFrameRateFrom,
            to: filter.videoFrameRateTo
        )
        let query = PhotoItem.normalizeForSearch(filter.searchText.trimmingCharacters(in: .whitespaces))
        searchTokens = query.split(whereSeparator: \.isWhitespace)
        printableASCIISearchTokens = Self.printableASCIIBytes(of: searchTokens)
    }

    func matches(_ item: PhotoItem) -> Bool {
        // An empty facet excludes nothing; skip deriving its label.
        if !excludedMediaKinds.isEmpty, excludedMediaKinds.contains(item.mediaKind) { return false }
        if !excludedTypes.isEmpty, excludedTypes.contains(item.fileTypeLabel) { return false }
        if !excludedCameras.isEmpty, excludedCameras.contains(item.cameraLabel) { return false }
        if !excludedLenses.isEmpty, excludedLenses.contains(item.lensLabel) { return false }
        if !excludedFilmSimulations.isEmpty,
           excludedFilmSimulations.contains(item.filmSimulationFacet) { return false }
        if !excludedVideoResolutions.isEmpty {
            guard item.isVideo else { return false }
            if excludedVideoResolutions.contains(
                item.videoResolutionLabel ?? "Unknown resolution"
            ) { return false }
        }
        if !excludedVideoCodecs.isEmpty {
            guard item.isVideo else { return false }
            if excludedVideoCodecs.contains(item.videoCodec ?? "Unknown video codec") {
                return false
            }
        }
        if !excludedSubfolders.isEmpty, excludedSubfolders.contains(item.subfolderLabel) { return false }
        if let place, !place.matches(item) { return false }
        if !excludedStarStates.isEmpty || !excludedColorStates.isEmpty {
            // Combined facets read one coherent snapshot per physical file.
            let metadata = item.metadataState
            if excludedDecisionStates.contains(metadata.decision) { return false }
            if excludedStarStates.contains(metadata.stars) { return false }
            if excludedColorStates.contains(metadata.color) { return false }
        } else if excludedDecisionBits != 0,
                  excludedDecisionBits & item.ratingState.filterBit != 0 {
            return false
        }
        if let dateRange {
            guard let date = item.captureDate, dateRange.contains(date) else { return false }
        }
        if usesSpecificDates {
            if let day = item.captureDay {
                if excludedDates.contains(day) { return false }
            } else if excludesUnknownDate {
                return false
            }
        }
        if usesSpecificYears {
            if let year = item.captureYear {
                if excludedYears.contains(year) { return false }
            } else if excludesUnknownYear {
                return false
            }
        }
        if let apertureRange {
            guard let aperture = item.aperture, apertureRange.contains(aperture) else { return false }
        }
        if let shutterRange {
            guard let shutterSpeed = item.shutterSpeed, shutterRange.contains(shutterSpeed) else { return false }
        }
        if let isoRange {
            guard let iso = item.iso, isoRange.contains(iso) else { return false }
        }
        if let durationRange {
            guard let duration = item.duration, durationRange.contains(duration) else { return false }
        }
        if let videoFrameRateRange {
            guard item.isVideo,
                  let frameRate = item.videoFrameRate,
                  videoFrameRateRange.contains(frameRate)
            else { return false }
        }
        return matchesSearch(item.searchableText)
    }

    /// Both sides are already search-folded. When the text and every token are
    /// printable ASCII, each byte is one Character, so a byte-substring search
    /// gives exactly the general matcher's answer; anything else uses it.
    func matchesSearch(_ text: String) -> Bool {
        if searchTokens.isEmpty { return true }
        if let printableASCIISearchTokens,
           let result = Self.printableASCIIMatch(text, tokens: printableASCIISearchTokens) {
            return result
        }
        return Self.generalSearchMatch(text, tokens: searchTokens)
    }

    static func generalSearchMatch(_ text: String, tokens: [Substring]) -> Bool {
        for token in tokens where !text.contains(token) {
            return false
        }
        return true
    }

    static func printableASCIIBytes(of tokens: [Substring]) -> [[UInt8]]? {
        var result: [[UInt8]] = []
        result.reserveCapacity(tokens.count)
        for token in tokens {
            let bytes = Array(token.utf8)
            guard !bytes.isEmpty, bytes.allSatisfy(isPrintableASCII) else { return nil }
            result.append(bytes)
        }
        return result
    }

    /// nil when `text` is not contiguous printable ASCII.
    static func printableASCIIMatch(_ text: String, tokens: [[UInt8]]) -> Bool? {
        text.utf8.withContiguousStorageIfAvailable { haystack -> Bool? in
            guard haystack.allSatisfy(isPrintableASCII) else { return nil }
            for token in tokens {
                guard token.count <= haystack.count,
                      let base = haystack.baseAddress else { return false }
                let found = token.withUnsafeBytes { needle in
                    memmem(base, haystack.count, needle.baseAddress!, needle.count) != nil
                }
                if !found { return false }
            }
            return true
        } ?? nil
    }

    @inline(__always)
    private static func isPrintableASCII(_ byte: UInt8) -> Bool {
        byte &- 0x20 < 0x5F
    }

    private static func validRange(
        enabled: Bool,
        from: Double,
        to: Double,
        allowsZero: Bool = false
    ) -> ClosedRange<Double>? {
        guard enabled, from.isFinite, to.isFinite,
              (allowsZero ? from >= 0 : from > 0),
              from <= to else { return nil }
        return from...to
    }
}

// MARK: - Session sidecar file (.louppe_session.json)

struct SessionEntry: Codable, Equatable, Sendable {
    var filename: String
    var pairedFilename: String?
    var rating: String
    var ratedAt: Date?
    /// Added in schema 5. Missing keys in schema 1–4 decode as nil, preserving
    /// the distinction between an absent value and an explicit one-star mark.
    var stars: StarRating? = nil
    var starsChangedAt: Date? = nil
    var colorLabel: PhotoColorLabel? = nil
    var colorChangedAt: Date? = nil
    /// Required by schema 4. Older sidecars remain readable for one-way
    /// migration, but current ratings are restored only onto this exact
    /// scanned physical file rather than whichever file now owns the path.
    var fileIdentity: FileOperationJournal.FileIdentity? = nil
    /// Schema 7: SHA-256 of all bytes, captured against this exact identity.
    var contentSHA256: String? = nil
    /// Added in schema 6. Exact relative parent-directory bytes captured
    /// before Louppe first organizes this physical file.
    var organizationOriginFolderPathBytes: Data? = nil

    /// Whether both write the same bytes into a session file. `==` alone calls
    /// two Unicode spellings of one name equal.
    func encodesLike(_ other: SessionEntry) -> Bool {
        self == other && namesFileLike(other)
            && Self.sameBytes(rating, other.rating)
            && Self.sameBytes(contentSHA256, other.contentSHA256)
            && Self.sameBytes(fileIdentity?.volumeRootPath, other.fileIdentity?.volumeRootPath)
            && Self.sameBytes(fileIdentity?.volumeUUIDString, other.fileIdentity?.volumeUUIDString)
    }

    func namesFileLike(_ other: SessionEntry) -> Bool {
        Self.sameBytes(filename, other.filename) && Self.sameBytes(pairedFilename, other.pairedFilename)
    }

    private static func sameBytes(_ a: String?, _ b: String?) -> Bool {
        guard var a, var b else { return a == nil && b == nil }
        return a.withUTF8 { a in
            b.withUTF8 { b in
                a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0)
            }
        }
    }
}

/// Retain the old decision even after an explicit or verified restoration.
/// Separate storage permits a new file to own the same path without erasing it.
struct SessionRecoveryEntry: Codable, Sendable, Identifiable {
    var id: UUID = UUID()
    var entry: SessionEntry
    var resolvedFileID: String? = nil
}

struct SessionFile: Codable, Sendable {
    enum FileIDEncoding: String, Codable, Sendable {
        case percentEncodedFileSystemPath
    }

    var version: Int
    var sourcePath: String
    var scannedAt: Date
    var entries: [SessionEntry]
    /// Required by schema 3 and newer. Absent in legacy schema-1/2 snapshots
    /// whose IDs were decoded paths. Keeping the marker optional preserves
    /// legacy reads while making a downgrade fail safely.
    var fileIDEncoding: FileIDEncoding? = nil
    /// Actor-assigned durable ordering for current snapshots. Older sidecars
    /// omit it and remain readable; once present, this counter is authoritative
    /// over wall-clock timestamps when choosing between sidecar and backup.
    var snapshotGeneration: UInt64? = nil
    /// Schema 7: unresolved decisions and resolved history survive every save.
    var recoveryEntries: [SessionRecoveryEntry]? = nil

    /// Positions of the entries that `old` writes differently. Nil when files
    /// were added, removed, renamed or reordered, or the format differs.
    func changedEntries(since old: SessionFile) -> [Int]? {
        guard version == old.version, fileIDEncoding == old.fileIDEncoding,
              entries.count == old.entries.count else { return nil }
        var changed: [Int] = []
        for index in entries.indices where !entries[index].encodesLike(old.entries[index]) {
            guard entries[index].namesFileLike(old.entries[index]) else { return nil }
            changed.append(index)
        }
        return changed
    }
}

/// Resolves sidecar ratings by byte-exact file ID, with a read-only fallback
/// for sidecars written before IDs became percent-encoded. New saves always
/// write the exact ID, so canonically equivalent filenames remain independent.
final class SessionRatingIndex {
    /// A saved name compared and hashed by its exact bytes. Swift String
    /// equality folds NFC/NFD equivalents that can be distinct filesystem names.
    struct ExactName: Hashable {
        let name: String

        init(_ name: String) {
            var name = name
            name.makeContiguousUTF8()
            self.name = name
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8)
        }

        func hash(into hasher: inout Hasher) {
            name.utf8.withContiguousStorageIfAvailable { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    struct Value: Equatable {
        let rating: Rating
        let ratedAt: Date?
        let starRating: StarRating?
        let starsChangedAt: Date?
        let colorLabel: PhotoColorLabel?
        let colorChangedAt: Date?
        let fileIdentity: FileOperationJournal.FileIdentity?
        let organizationOriginFolderPathBytes: Data?
    }

    struct Match: Equatable {
        let value: Value
        /// Exact ID used by the loaded sidecar. It may differ from the live
        /// file ID when the same verified physical file was renamed.
        let persistedFileID: String
        /// Byte spelling used for migration coverage.
        var persistedName: ExactName { ExactName(persistedFileID) }
    }

    /// A missing sidecar entry and a same-path replacement have very
    /// different safety consequences. The former is a new file; the latter
    /// means an existing saved rating belongs to a different physical file
    /// and the current sidecar must not be rewritten automatically.
    enum Lookup: Equatable {
        case absent
        case match(Match)
        case identityConflict(Match)
    }

    struct PersistedIdentityKey: Hashable {
        enum Volume: Hashable {
            case uuid(String)
            case legacy(root: String, systemNumber: UInt64)
        }

        let volume: Volume
        let fileNumber: UInt64
        let logicalSize: Int64?
        let modificationSeconds: Int64?
        let modificationNanoseconds: Int64?
        let birthSeconds: Int64?
        let birthNanoseconds: Int64?

        init(_ identity: FileOperationJournal.FileIdentity) {
            if let uuid = identity.volumeUUIDString {
                volume = .uuid(uuid)
            } else {
                volume = .legacy(
                    root: identity.volumeRootPath,
                    systemNumber: identity.systemNumber
                )
            }
            fileNumber = identity.fileNumber
            logicalSize = identity.logicalSize
            modificationSeconds = identity.modificationTime?.seconds
            modificationNanoseconds = identity.modificationTime?.nanoseconds
            birthSeconds = identity.birthTime?.seconds
            birthNanoseconds = identity.birthTime?.nanoseconds
        }
    }

    private enum IdentityCandidate {
        case unique(Match)
        case ambiguous
    }

    private let exactValuesByFileID: [String: Value]
    private let legacyValuesByName: [ExactName: Value]
    private let session: SessionFile
    /// Only a renamed or replaced file needs these.
    private lazy var valuesByPhysicalIdentity = makeValuesByPhysicalIdentity()
    private let allowsLegacyAliases: Bool
    private let requiresPhysicalIdentity: Bool

    init(session: SessionFile) {
        let usesExactIDs =
            session.fileIDEncoding == .percentEncodedFileSystemPath
        var exactValues: [String: Value] = [:]
        exactValues.reserveCapacity(usesExactIDs ? session.entries.count : 0)
        var legacyValues: [ExactName: Value] = [:]
        for entry in session.entries {
            let value = Self.value(of: entry, version: session.version)
            if usesExactIDs {
                // Exact IDs contain ASCII percent escapes, so Swift's
                // canonical-equivalent String equality cannot merge them.
                exactValues[entry.filename] = value
            } else {
                // Legacy IDs are decoded paths. Preserve their underlying
                // UTF-8 spellings: NFC and NFD filenames can coexist on a
                // normalization-sensitive filesystem and need independent
                // ratings.
                legacyValues[ExactName(entry.filename)] = value
            }
            if let pairedID = Self.pairedID(of: entry) {
                if usesExactIDs {
                    exactValues[pairedID] = value
                } else {
                    legacyValues[ExactName(pairedID)] = value
                }
            }
        }
        exactValuesByFileID = exactValues
        legacyValuesByName = legacyValues
        self.session = session
        allowsLegacyAliases = !usesExactIDs
        requiresPhysicalIdentity = session.version >= 4
    }

    /// Every file the sidecar names, hidden pair partners included.
    var persistedPhysicalNames: Set<ExactName> {
        var names = Set<ExactName>()
        for entry in session.entries {
            names.insert(ExactName(entry.filename))
            if let pairedID = Self.pairedID(of: entry) { names.insert(ExactName(pairedID)) }
        }
        return names
    }

    private static func pairedID(of entry: SessionEntry) -> String? {
        entry.pairedFilename.map { paired in
            entry.filename.lastIndex(of: "/").map { "\(entry.filename[..<$0])/\(paired)" } ?? paired
        }
    }

    private static func value(of entry: SessionEntry, version: Int) -> Value {
        // Schema 5 introduced stars and colors. Keep older schemas
        // decision-only even if a hand-edited or downgraded document
        // contains keys its declared version does not own.
        let supportsNativeMetadata = version >= 5
        return Value(
            rating: Rating(rawValue: entry.rating) ?? .undecided,
            ratedAt: entry.ratedAt,
            starRating: supportsNativeMetadata ? entry.stars : nil,
            starsChangedAt: supportsNativeMetadata ? entry.starsChangedAt : nil,
            colorLabel: supportsNativeMetadata ? entry.colorLabel : nil,
            colorChangedAt: supportsNativeMetadata ? entry.colorChangedAt : nil,
            fileIdentity: entry.fileIdentity,
            organizationOriginFolderPathBytes: version >= 6 ? entry.organizationOriginFolderPathBytes : nil
        )
    }

    private func makeValuesByPhysicalIdentity() -> [PersistedIdentityKey: IdentityCandidate] {
        guard !allowsLegacyAliases, requiresPhysicalIdentity else { return [:] }
        var values: [PersistedIdentityKey: IdentityCandidate] = [:]
        values.reserveCapacity(session.entries.count)
        for entry in session.entries {
            guard let identity = entry.fileIdentity else { continue }
            let key = PersistedIdentityKey(identity)
            // Hard-linked or corrupt duplicate identities are
            // still safe by exact path, but never drive a rename.
            values[key] = values[key] == nil
                ? .unique(Match(value: Self.value(of: entry, version: session.version), persistedFileID: entry.filename))
                : .ambiguous
        }
        return values
    }

    func lookup(for file: PhotoFile) -> Lookup {
        if let exact = exactValuesByFileID[file.id] {
            guard !requiresPhysicalIdentity else {
                guard let expected = exact.fileIdentity,
                      let actual = file.scannedIdentity else {
                    return .identityConflict(Match(
                        value: exact,
                        persistedFileID: file.id
                    ))
                }
                if Self.persistedIdentityMatches(
                        expected: expected,
                        actual: actual
                ) {
                    return .match(Match(
                        value: exact,
                        persistedFileID: file.id
                    ))
                }
                if let renamed = identityMatch(for: actual),
                   renamed.persistedFileID != file.id {
                    return .match(renamed)
                }
                return .identityConflict(Match(
                    value: exact,
                    persistedFileID: file.id
                ))
            }
            return .match(Match(
                value: exact,
                persistedFileID: file.id
            ))
        }
        if requiresPhysicalIdentity,
           let actual = file.scannedIdentity,
           let renamed = identityMatch(for: actual) {
            return .match(renamed)
        }
        guard allowsLegacyAliases,
              let legacy = legacyValuesByName[
                ExactName(file.legacyPersistenceID)
              ] else { return .absent }
        return .match(Match(
            value: legacy,
            persistedFileID: file.legacyPersistenceID
        ))
    }

    func value(for file: PhotoFile) -> Value? {
        guard case .match(let match) = lookup(for: file) else { return nil }
        return match.value
    }

    private func identityMatch(
        for identity: FileOperationJournal.FileIdentity
    ) -> Match? {
        guard case .unique(let match) = valuesByPhysicalIdentity[
            PersistedIdentityKey(identity)
        ] else {
            return nil
        }
        return match
    }

    /// Persistence follows content identity across remounts. A stable volume
    /// UUID supersedes the transient mount path and device number; filesystems
    /// without one retain the conservative legacy volume checks. ctime is
    /// deliberately ignored because moving a file can change it without
    /// changing the photographed content.
    static func persistedIdentityMatches(
        expected: FileOperationJournal.FileIdentity,
        actual: FileOperationJournal.FileIdentity
    ) -> Bool {
        let sameVolume: Bool
        if let expectedUUID = expected.volumeUUIDString {
            sameVolume = actual.volumeUUIDString == expectedUUID
        } else {
            sameVolume = actual.volumeRootPath == expected.volumeRootPath
                && actual.systemNumber == expected.systemNumber
        }
        return sameVolume
            && actual.fileNumber == expected.fileNumber
            && actual.logicalSize == expected.logicalSize
            && actual.modificationTime == expected.modificationTime
            && actual.birthTime == expected.birthTime
    }
}

struct CleanUpProgress: Sendable {
    enum Action: Sendable {
        case movingToTrash
        case restoring
    }
    let action: Action
    let done: Int
    let total: Int

    var title: String {
        switch action {
        case .movingToTrash: return L10n.text("Moving files to the Trash…")
        case .restoring: return L10n.text("Restoring files from the Trash…")
        }
    }
}

// MARK: - Metadata for the info panel

struct MetadataField: Identifiable {
    let id: String
    let label: String
    let value: String
    /// Full-precision position behind the GPS readout. Only Info's explicit
    /// Open in Maps action uses it; it is never logged or sent elsewhere.
    var coordinate: PhotoGPSCoordinate? = nil
}

/// A short, local failure report for Open With and Open in Maps. It never
/// contains GPS coordinates; file names come from the session's own items.
struct OriginalHandoffAlert: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let message: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.message == rhs.message
    }
}

/// A validated, signed WGS-84 position read from a photo's EXIF GPS tags or a
/// video's location tag.
struct PhotoGPSCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    /// Standard EXIF stores magnitudes plus N/S and E/W references. A valid
    /// reference decides the sign (even for an already signed value); a
    /// missing or malformed one keeps the number's own sign. 0,0 is valid
    /// when both numbers are present; out-of-range or non-finite values fail.
    init?(latitude rawLatitude: Double?, latitudeRef: String?,
          longitude rawLongitude: Double?, longitudeRef: String?) {
        guard let latitude = MediaNumeric.latitude(rawLatitude),
              let longitude = MediaNumeric.longitude(rawLongitude) else { return nil }
        self.latitude = Self.signed(latitude, reference: latitudeRef, positive: "N", negative: "S")
        self.longitude = Self.signed(longitude, reference: longitudeRef, positive: "E", negative: "W")
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    private static func signed(_ value: Double, reference: String?, positive: String, negative: String) -> Double {
        let magnitude = abs(value)
        let result: Double
        switch reference?.trimmingCharacters(in: .whitespaces).uppercased() {
        case positive: result = magnitude
        case negative: result = -magnitude
        default: result = value
        }
        return result == 0 ? 0 : result // Normalize -0.
    }

    /// Info's readout: five decimals of magnitude with one compass letter.
    var displayString: String {
        String(format: "%.5f°%@, %.5f°%@",
               abs(latitude), latitude < 0 ? "S" : "N",
               abs(longitude), longitude < 0 ? "W" : "E")
    }
}
