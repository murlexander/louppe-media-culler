import Foundation

/// Equality is that of `PhotoFile`: it can't see a changed decision, star
/// rating, color label or scanned identity.
struct PhotoItem: Identifiable, Equatable, Sendable {
    /// The primary file represents a RAW+JPEG pair. `pairedFile` keeps the JPEG's
    /// own rating and metadata, so regrouping loses nothing.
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
    var filmSimulation: FujiFilmSimulation? { primaryFile.filmSimulation }
    var filmSimulationFacet: FujiFilmSimulation { filmSimulation ?? .notRecorded }
    var subfolder: String? { primaryFile.subfolder }
    var aperture: Double? { primaryFile.aperture }
    var shutterSpeed: Double? { primaryFile.shutterSpeed }
    var iso: Double? { primaryFile.iso }
    /// A pair is one moment: a RAW without a position uses its loaded JPEG's.
    var location: PhotoGPSCoordinate? { primaryFile.location ?? pairedFile?.location }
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

    /// One narrow locked read per physical file, without dates, stars or color.
    var ratingState: PhotoItemRatingState {
        PhotoItemRatingState(primary: primaryFile.rating, paired: pairedFile?.rating)
    }

    /// A mixed pair counts as unresolved until the user rates it together.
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

    /// A video in the Photos library plays from a file that Gallery loads first.
    var isPhotosVideo: Bool { isVideo && primaryFile.photosMedia != nil }

    var hasVisualPreview: Bool {
        switch mediaKind {
        case .photo: return isSupported
        case .video: return videoIsPlayable
        case .audio, .text: return false
        }
    }

    /// Unsupported visual files still appear, as a placeholder tile.
    var isSupported: Bool {
        if isText { return true }
        if isVideo || isAudio { return isPlayableMedia }
        return FolderScanner.supportedExtensions.contains(primaryURL.pathExtension.lowercased())
    }

    /// Photos can request an original before its format is known. This enables
    /// inspection controls, not local decoding or quality analysis.
    var supportsPhotoInspection: Bool {
        mediaKind == .photo && (primaryFile.photosMedia != nil || isSupported)
    }

    /// Filter labels. Files without EXIF collect under "Unknown".
    var cameraLabel: String { cameraModel ?? "Unknown" }
    var lensLabel: String { lensModel ?? "Unknown" }
    /// Files directly in the source folder collect under "None".
    var subfolderLabel: String { subfolder ?? "None" }

    var allURLs: [URL] { individualFiles.map(\.url) }

    var totalFileSize: Int64 {
        let (total, overflowed) = fileSize.addingReportingOverflow(pairedFileSize)
        return overflowed ? Int64.max : total
    }

    func restoreMetadata(_ snapshot: PhotoFileMetadataSnapshot, _ dimension: MetadataDimension) {
        if primaryFile.id == snapshot.fileID {
            primaryFile.restoreMetadata(snapshot, dimension)
        } else if pairedFile?.id == snapshot.fileID {
            pairedFile?.restoreMetadata(snapshot, dimension)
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
