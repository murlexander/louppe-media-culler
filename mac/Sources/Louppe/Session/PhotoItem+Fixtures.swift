#if LOUPPE_TEST_SEAMS
import Foundation

extension PhotoItem {
    /// An item from loose values, for tests only.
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
        let primaryFile = PhotoFile(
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
        var pairedFile: PhotoFile?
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
        }
        self.init(primaryFile: primaryFile, pairedFile: pairedFile)
    }
}
#endif
