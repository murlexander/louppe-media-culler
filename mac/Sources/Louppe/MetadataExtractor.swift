import Foundation
import ImageIO
import Darwin

/// Captured alongside the cache key, so workers cannot read a replacement file
/// and publish its bytes under the folder scan's earlier content revision.
/// Cache hits remain filesystem-free. Only uncached source reads validate.
struct MediaSourceRevision: Sendable {
    let url: URL
    private let identity: FileOperationJournal.FileIdentity?

    init(_ item: PhotoItem) {
        url = item.primaryURL
        identity = item.primaryFile.scannedIdentity
    }

    /// Any physical file (a pair's companion too) with its scanned identity.
    init(url: URL, identity: FileOperationJournal.FileIdentity?) {
        self.url = url
        self.identity = identity
    }

    func matchesCurrentFile() -> Bool {
        // Synthetic/legacy items have no scan identity; preserve their API.
        guard let identity else { return true }
        var current = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.lstat(path, &current)
        }
        guard result == 0,
              current.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              UInt64(current.st_dev) == identity.systemNumber,
              UInt64(current.st_ino) == identity.fileNumber,
              identity.logicalSize.map({ $0 == Int64(current.st_size) }) ?? true
        else { return false }
        func matches(_ expected: FileOperationJournal.FileIdentity.Timestamp?,
                     _ actual: timespec) -> Bool {
            expected.map {
                $0.seconds == Int64(actual.tv_sec)
                    && $0.nanoseconds == Int64(actual.tv_nsec)
            } ?? true
        }
        // The inode change time is deliberately not compared, as in
        // `FileOperationJournal.identitiesMatch(includeStatusChange: false)`:
        // Launch Services writes `com.apple.lastuseddate#PS`/`com.apple.macl`
        // when another app opens the file (Open With), and permission changes
        // bump it too, without changing content. Inode, size, modification and
        // birth time still detect a replacement or rewrite. Cache keys keep the
        // scanned identity, so nothing is invalidated by such a change.
        return matches(identity.modificationTime, current.st_mtimespec)
            && matches(identity.birthTime, current.st_birthtimespec)
    }

    func read<Result>(_ body: () -> Result?) -> Result? {
        guard matchesCurrentFile() else { return nil }
        let result = body()
        guard matchesCurrentFile() else { return nil }
        return result
    }

    static let changedMessage =
        L10n.text("This file changed since the folder was scanned. Rescan the folder to use the current file.")
}


enum MetadataExtractor {
    /// Bump when scan/Fuji/movie/audio interpretation changes. Old observations
    /// then rebuild without affecting sidecar or preview cache schemas.
    static let archiveSchemaVersion = 5

    /// The metadata read once per file during the folder scan.
    struct ScanInfo: Sendable {
        var captureDate: Date? = nil
        var captureDateEvidence: CaptureDateEvidence? = nil
        var cameraModel: String? = nil
        var lensModel: String? = nil
        var aperture: Double? = nil
        var shutterSpeed: Double? = nil
        var iso: Double? = nil
        var filmSimulation: FujiFilmSimulation? = nil
        var location: PhotoGPSCoordinate? = nil
        /// Missing tags after a successful header read are reusable. An I/O or
        /// decoder failure is only an attempted observation and must be retried.
        var extractionSucceeded: Bool = true
    }

    /// Read-only opening details use already prepared observations. Never
    /// reopen ImageIO/AVAsset here or wait for unrelated metadata workers.
    static func openingFields(for item: PhotoItem) -> [MetadataField] {
        if item.isVideo { return videoFields(for: item, details: nil) }
        if item.isText || item.isAudio { return fields(for: item) }
        var result: [MetadataField] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            result.append(MetadataField(id: label, label: label, value: value))
        }
        add("Filename", item.displayName)
        add("Paired file", item.pairedURL?.lastPathComponent)
        if let date = item.captureDate {
            let formatted = AppDateFormat.dayAndTime(date)
            let estimated = item.captureDateEvidence?.source != .exifOriginal
                && item.captureDateEvidence?.source != .photosLibrary
            add("Captured", estimated ? L10n.text("\(formatted) · estimated") : formatted)
        }
        add("Time zone", item.captureDateEvidence?.timeZoneDescription)
        add("Camera", item.cameraModel)
        add("Lens", item.lensModel)
        add("Film simulation", item.filmSimulation?.label)
        add("Aperture", MediaNumeric.aperture(item.aperture).map { String(format: "f/%.1f", $0) })
        add("Shutter", MediaNumeric.shutterSpeed(item.shutterSpeed).map(formatShutter))
        add("ISO", MediaNumeric.iso(item.iso).map { String(format: "%.0f", $0) })
        if item.pairedURL != nil {
            add("Primary size", formattedFileSize(item.fileSize))
            add("Paired size", formattedFileSize(item.pairedFileSize))
            add("Total size", formattedFileSize(item.totalFileSize))
        } else { add("File size", formattedFileSize(item.fileSize)) }
        add("Type", item.fileTypeLabel)
        return result
    }

    /// Reads the metadata used by filtering and sorting in a single pass during
    /// the scan, so interactive changes never have to re-open every file.
    static func scanInfo(for url: URL, isCancelled: () -> Bool = { false }) -> ScanInfo {
        CameraFolder.read(url, .details) { file in
            (ShortJPEGHeader.properties(of: file.url, isWhole: file.isWhole) ?? (file.isWhole ? ShortRAWRead.properties(of: file.url) : nil) ?? fullProperties(of: file.url, isCancelled: isCancelled)).map { scanInfo(for: file.url, properties: $0) }
        } ?? ScanInfo(extractionSucceeded: false)
    }

    static func fullProperties(of url: URL, isCancelled: () -> Bool = { false }) -> [CFString: Any]? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { RAWEngine.properties(of: $0, isCancelled: isCancelled) }
    }

    static func scanInfo(for url: URL, properties props: [CFString: Any]) -> ScanInfo {
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let dateEvidence = captureDateEvidence(exif: exif ?? [:], tiff: tiff ?? [:])
        let aperture = MediaNumeric.aperture(
            finiteNumericValue(exif?[kCGImagePropertyExifFNumber])
        )
        let shutterSpeed = MediaNumeric.shutterSpeed(
            finiteNumericValue(exif?[kCGImagePropertyExifExposureTime])
        )
        let iso = iso(exif ?? [:])
        return ScanInfo(
            captureDate: dateEvidence?.date,
            captureDateEvidence: dateEvidence,
            cameraModel: tiff?[kCGImagePropertyTIFFModel] as? String,
            lensModel: exif?[kCGImagePropertyExifLensModel] as? String,
            aperture: aperture,
            shutterSpeed: shutterSpeed,
            iso: iso,
            filmSimulation: FujiFilmSimulationReader.read(url: url, properties: props),
            location: location(from: props[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        )
    }

    /// Full field list for the metadata panel.
    static func fields(for item: PhotoItem, isCancelled: () -> Bool = { false }) -> [MetadataField] {
        if item.primaryFile.photosMedia != nil { return photosFields(for: item, details: nil) }
        if item.isText {
            return [
                MetadataField(id: "Filename", label: "Filename", value: item.displayName),
                MetadataField(id: "Format", label: "Format", value: item.fileTypeLabel),
                MetadataField(id: "Size", label: "Size", value: ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)),
            ]
        }
        if item.isVideo {
            let revision = MediaSourceRevision(item)
            guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
            let details = VideoMetadataExtractor.details(for: item.primaryURL, isCancelled: isCancelled)
            guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
            return videoFields(for: item, details: details)
        }
        if item.isAudio { return audioFields(for: item) }
        var fields: [MetadataField] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(MetadataField(id: label, label: label, value: value))
        }

        add("Filename", item.displayName)
        if let paired = item.pairedURL {
            add("Paired file", paired.lastPathComponent)
        }

        let revision = MediaSourceRevision(item)
        guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
        let props = CameraFolder.read(item.primaryURL, .details) { fullProperties(of: $0.url) } ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        if let date = item.captureDate {
            let formattedDate = AppDateFormat.dayAndTime(date)
            let isEstimated = item.captureDateEvidence?.source != .exifOriginal
                && item.captureDateEvidence?.source != .photosLibrary
            add("Captured", isEstimated ? L10n.text("\(formattedDate) · estimated") : formattedDate)
        }
        if let evidence = item.captureDateEvidence {
            add("Time zone", evidence.timeZoneDescription)
        }
        add("Camera", tiff[kCGImagePropertyTIFFModel] as? String)
        add("Lens", exif[kCGImagePropertyExifLensModel] as? String)
        add("Film simulation", item.filmSimulation?.label)

        fields += settingFields(
            focalLength: finiteNumericValue(exif[kCGImagePropertyExifFocalLength]),
            aperture: finiteNumericValue(exif[kCGImagePropertyExifFNumber]),
            shutterSpeed: finiteNumericValue(exif[kCGImagePropertyExifExposureTime]),
            iso: iso(exif),
            exposureCompensation: finiteNumericValue(exif[kCGImagePropertyExifExposureBiasValue]),
            isWhiteBalanceAutomatic: (exif[kCGImagePropertyExifWhiteBalance] as? Int).map { $0 == 0 }
        )
        if let widthValue = finiteNumericValue(
            props[kCGImagePropertyPixelWidth]
        ),
           let heightValue = finiteNumericValue(
               props[kCGImagePropertyPixelHeight]
           ),
           let width = MediaNumeric.pixelDimension(CGFloat(widthValue)),
           let height = MediaNumeric.pixelDimension(CGFloat(heightValue)) {
            add("Dimensions", "\(width) × \(height)")
        }
        if item.pairedURL != nil {
            add("Primary size", formattedFileSize(item.fileSize))
            add("Paired size", formattedFileSize(item.pairedFileSize))
            add("Total size", formattedFileSize(item.totalFileSize))
        } else {
            add("File size", formattedFileSize(item.fileSize))
        }
        add("Type", item.fileTypeLabel)

        if let coordinate = gpsCoordinate(from: gps) {
            // The readout stays; Open in Maps needs a position the camera vouched for.
            fields.append(MetadataField(id: "GPS", label: "GPS", value: coordinate.displayString,
                                        coordinate: mapsCoordinate(coordinate, gps: gps)))
        }
        guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
        return fields
    }

    /// What Apple Photos knows without opening the file. Unknown rows are left out.
    static func photosFields(for item: PhotoItem, details: PhotosItemDetails?) -> [MetadataField] {
        var fields: [MetadataField] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(MetadataField(id: label, label: label, value: value))
        }
        add("Filename", details?.filename ?? item.displayName)
        if let date = item.captureDate { add("Captured", AppDateFormat.dayAndTime(date)) }
        if item.isVideo { add("Duration", MediaDurationFormat.display(item.duration)) }
        if let pixels = details?.pixels,
           let width = MediaNumeric.pixelDimension(pixels.width),
           let height = MediaNumeric.pixelDimension(pixels.height) {
            add("Dimensions", "\(width) × \(height)")
        }
        let type = details.map { PhotoFile.makeFileTypeLabel(url: URL(fileURLWithPath: $0.filename), mediaKind: item.mediaKind) }
        add("Type", type.flatMap { $0.isEmpty ? nil : $0 } ?? item.fileTypeLabel)
        if let location = item.location {
            fields.append(MetadataField(id: "GPS", label: "GPS", value: location.displayString, coordinate: location))
        }
        return fields
    }

    private static func changedFileFields(for item: PhotoItem) -> [MetadataField] {
        [
            MetadataField(id: "Filename", label: "Filename", value: item.displayName),
            MetadataField(id: "File changed", label: "File changed", value: MediaSourceRevision.changedMessage),
        ]
    }

    /// The camera's settings, worded alike for photos and videos.
    private static func settingFields(
        focalLength: Double?, aperture: Double?, shutterSpeed: Double?, iso: Double?,
        exposureCompensation: Double?, isWhiteBalanceAutomatic: Bool?
    ) -> [MetadataField] {
        var fields: [MetadataField] = []
        func add(_ label: String, _ value: String?) {
            guard let value else { return }
            fields.append(MetadataField(id: label, label: label, value: value))
        }
        add("Focal length", MediaNumeric.focalLength(focalLength).map { String(format: "%.0f mm", $0) })
        add("Aperture", MediaNumeric.aperture(aperture).map { String(format: "f/%.1f", $0) })
        add("Shutter", MediaNumeric.shutterSpeed(shutterSpeed).map(formatShutter))
        add("ISO", MediaNumeric.iso(iso).map { String(format: "%.0f", $0) })
        add("Exposure comp.", MediaNumeric.exposureCompensation(exposureCompensation).map {
            $0 == 0 ? "0 EV" : String(format: "%+.1f EV", $0)
        })
        add("White balance", isWhiteBalanceAutomatic.map { $0 ? L10n.text("Auto") : L10n.text("Manual") })
        return fields
    }

    /// `details` come from the file when Info opens. Without them, the rows hold
    /// what the scan already knows.
    private static func videoFields(for item: PhotoItem, details: VideoDetails?) -> [MetadataField] {
        let camera = details?.camera
        var fields: [MetadataField] = [
            MetadataField(id: "Filename", label: "Filename", value: item.displayName),
        ]
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(MetadataField(id: label, label: label, value: value))
        }
        if let date = item.captureDate { add("Captured", AppDateFormat.dayAndTime(date)) }
        add("Camera", camera?.cameraModel ?? item.cameraModel)
        add("Lens", camera?.lensModel ?? item.lensModel)
        if let film = camera?.filmSimulation ?? item.filmSimulation, film != .unknown, film != .notRecorded {
            add("Film simulation", film.label)
        }
        fields += settingFields(
            focalLength: camera?.focalLength,
            aperture: camera?.aperture ?? item.aperture,
            shutterSpeed: camera?.shutterSpeed ?? item.shutterSpeed,
            iso: camera?.iso ?? item.iso,
            exposureCompensation: camera?.exposureCompensation,
            isWhiteBalanceAutomatic: camera?.isWhiteBalanceAutomatic
        )
        add("Duration", MediaNumeric.duration(item.duration).map(MediaDurationFormat.display))
        if let size = item.videoDimensions,
           let width = MediaNumeric.pixelDimension(size.width),
           let height = MediaNumeric.pixelDimension(size.height) {
            add("Dimensions", "\(width) × \(height)")
        }
        add("Codec", item.videoCodec)
        if let frameRate = MediaNumeric.frameRate(
            item.videoFrameRate
        ) {
            add("Frame rate", String(format: "%.2f fps", frameRate).replacingOccurrences(of: ".00 ", with: " "))
        }
        add("Picture profile", camera?.pictureProfile)
        add("Color", details?.color == camera?.pictureProfile ? nil : details?.color) // HLG is both.
        add("Bit rate", details?.bitRate.map { String(format: $0 < 10_000_000 ? "%.1f Mbps" : "%.0f Mbps", $0 / 1_000_000) })
        add("Audio", details?.audio.map(audioLine))
        add("File size", formattedFileSize(item.fileSize))
        add("Type", item.fileTypeLabel)
        if let location = item.location {
            fields.append(MetadataField(id: "GPS", label: "GPS", value: location.displayString, coordinate: location))
        }
        return fields
    }

    private static func audioLine(_ audio: VideoDetails.Audio) -> String {
        var parts = [audio.codec == "Linear PCM" ? "PCM" : audio.codec, String(format: "%g kHz", audio.sampleRate / 1_000)]
        if let depth = audio.bitDepth { parts.append(L10n.text("\(String(depth))-bit")) }
        parts.append(L10n.plural("%lld channels", audio.channels))
        if audio.tracks > 1 { parts.append(L10n.plural("%lld tracks", audio.tracks)) }
        // Each part keeps its own order in an Arabic line.
        return L10n.isRightToLeft ? L10n.paragraph(parts.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · "))
            : parts.joined(separator: " · ")
    }

    private static func audioFields(for item: PhotoItem) -> [MetadataField] {
        var fields: [MetadataField] = [
            MetadataField(id: "Filename", label: "Filename", value: item.displayName),
        ]
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(MetadataField(id: label, label: label, value: value))
        }
        if let date = item.captureDate { add("Recorded", AppDateFormat.dayAndTime(date)) }
        add("Duration", MediaDurationFormat.display(item.duration))
        add("Codec", item.audioCodec)
        add("File size", formattedFileSize(item.fileSize))
        add("Type", item.fileTypeLabel)
        return fields
    }

    private static func formattedFileSize(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    static func formatShutter(_ seconds: Double) -> String {
        guard let seconds = MediaNumeric.shutterSpeed(seconds) else {
            return "—"
        }
        if seconds >= 1 {
            return String(format: "%.1fs", seconds)
        }
        guard let denominator = MediaNumeric.roundedPositiveInt(1 / seconds)
        else { return "—" }
        return "1/\(denominator)s"
    }

    /// The typed and displayed GPS position come from this one reading of
    /// the raw tags; the readout is never parsed back into numbers.
    static func gpsCoordinate(from gps: [CFString: Any]) -> PhotoGPSCoordinate? {
        PhotoGPSCoordinate(
            latitude: finiteNumericValue(gps[kCGImagePropertyGPSLatitude]),
            latitudeRef: gps[kCGImagePropertyGPSLatitudeRef] as? String,
            longitude: finiteNumericValue(gps[kCGImagePropertyGPSLongitude]),
            longitudeRef: gps[kCGImagePropertyGPSLongitudeRef] as? String
        )
    }

    /// Nil when EXIF marks the fix void (`GPSStatus` "V") or both values are
    /// exactly 0, the usual placeholder of cameras without a fix.
    static func mapsCoordinate(_ coordinate: PhotoGPSCoordinate, gps: [CFString: Any]) -> PhotoGPSCoordinate? {
        let status = (gps[kCGImagePropertyGPSStatus] as? String)?
            .trimmingCharacters(in: .whitespaces).uppercased()
        guard status != "V", !(coordinate.latitude == 0 && coordinate.longitude == 0) else { return nil }
        return coordinate
    }

    /// The position the map view may use, from properties already in memory.
    static func location(from gps: [CFString: Any]?) -> PhotoGPSCoordinate? {
        guard let gps, let coordinate = gpsCoordinate(from: gps) else { return nil }
        return mapsCoordinate(coordinate, gps: gps)
    }

    static func finiteNumericValue(_ value: Any?) -> Double? {
        let parsed: Double?
        if let number = value as? NSNumber {
            parsed = number.doubleValue
        } else if let string = value as? String {
            parsed = Double(string)
        } else {
            parsed = nil
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    /// ImageIO gives a CR3's ISO only as the recommended index.
    private static func iso(_ exif: [CFString: Any]) -> Double? {
        MediaNumeric.iso(firstNumericValue(exif[kCGImagePropertyExifISOSpeedRatings])
            ?? finiteNumericValue(exif[kCGImagePropertyExifRecommendedExposureIndex]))
    }

    /// ISO is normally an array in EXIF, but some encoders store a scalar.
    /// Accept both shapes so filtering, sorting, and the Info panel agree.
    private static func firstNumericValue(_ value: Any?) -> Double? {
        if let values = value as? [Any] {
            return values.lazy.compactMap(finiteNumericValue).first
        }
        return finiteNumericValue(value)
    }

    /// ImageIO exposes each date's companion subsecond and offset separately.
    /// Parse only matching companions; a digitized offset cannot qualify an
    /// original capture date. Invalid originals may fall back to another tag.
    ///
    /// The date is the clock time written in the file, wherever the photo was
    /// taken: a RAW and its JPEG agree although ImageIO reports the offset of
    /// the JPEG only.
    static func captureDateEvidence(
        exif: [CFString: Any],
        tiff: [CFString: Any],
        timeZone: TimeZone = .current
    ) -> CaptureDateEvidence? {
        let candidates: [(Any?, Any?, Any?, CaptureDateEvidence.Source)] = [
            (exif[kCGImagePropertyExifDateTimeOriginal],
             exif[kCGImagePropertyExifSubsecTimeOriginal],
             exif[kCGImagePropertyExifOffsetTimeOriginal], .exifOriginal),
            (exif[kCGImagePropertyExifDateTimeDigitized],
             exif[kCGImagePropertyExifSubsecTimeDigitized],
             exif[kCGImagePropertyExifOffsetTimeDigitized], .exifDigitized),
            (tiff[kCGImagePropertyTIFFDateTime],
             exif[kCGImagePropertyExifSubsecTime],
             exif[kCGImagePropertyExifOffsetTime], .tiff),
        ]
        for (rawDate, rawSubsecond, rawOffset, source) in candidates {
            guard let rawDate = rawDate as? String else { continue }
            let dateString = rawDate.trimmingCharacters(in: .whitespacesAndNewlines)
            let bytes = Array(dateString.utf8)
            guard bytes.count == 19,
                  bytes[4] == 58, bytes[7] == 58, bytes[10] == 32,
                  bytes[13] == 58, bytes[16] == 58 else { continue }
            func number(_ range: Range<Int>) -> Int? {
                let digits = bytes[range]
                guard digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return digits.reduce(0) { $0 * 10 + Int($1 - 48) }
            }
            guard let year = number(0..<4), let month = number(5..<7),
                  let day = number(8..<10), let hour = number(11..<13),
                  let minute = number(14..<16), let second = number(17..<19),
                  year > 0, (1...12).contains(month), (1...31).contains(day),
                  (0...23).contains(hour), (0...59).contains(minute),
                  (0...59).contains(second) else { continue }
            let offset = parsedUTCOffset(rawOffset)
            let components = DateComponents(
                year: year, month: month, day: day,
                hour: hour, minute: minute, second: second
            )
            func clock(_ zone: TimeZone, _ date: Date) -> DateComponents {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            }
            func date(in zone: TimeZone) -> Date? {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                return calendar.date(from: components)
            }
            // The offset's own zone has no clock changes, so it tells a real
            // date from one like 30 February.
            let zone = offset?.zone ?? .gmt
            guard let exact = date(in: zone), clock(zone, exact) == components,
                  let local = date(in: timeZone) else { continue }
            // The hour that repeats when clocks go back keeps its order.
            let wholeDate = offset != nil && clock(timeZone, exact) == components ? exact : local
            let subseconds = (rawSubsecond as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = subseconds.flatMap { value -> String? in
                guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) })
                else { return nil }
                return value
            }
            // Double retains finite precision; keep the original digits for
            // evidence even if the final Date cannot represent every digit.
            let fraction = digits.flatMap { Double("0." + String($0.prefix(9))) } ?? 0
            return CaptureDateEvidence(
                date: wholeDate.addingTimeInterval(fraction), source: source,
                rawDateTime: dateString, subsecondDigits: digits,
                utcOffset: offset?.text
            )
        }
        return nil
    }

    private static func parsedUTCOffset(_ raw: Any?) -> (zone: TimeZone, text: String)? {
        guard let raw = raw as? String else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(text.utf8)
        guard bytes.count == 6, bytes[0] == 43 || bytes[0] == 45,
              bytes[3] == 58,
              [bytes[1], bytes[2], bytes[4], bytes[5]].allSatisfy({ (48...57).contains($0) })
        else { return nil }
        let hours = Int(bytes[1] - 48) * 10 + Int(bytes[2] - 48)
        let minutes = Int(bytes[4] - 48) * 10 + Int(bytes[5] - 48)
        guard hours <= 14, minutes < 60, hours < 14 || minutes == 0 else { return nil }
        let seconds = (hours * 3_600 + minutes * 60) * (bytes[0] == 45 ? -1 : 1)
        guard let zone = TimeZone(secondsFromGMT: seconds) else { return nil }
        return (zone, text)
    }

}

/// Info's EXIF detail reads. Each request owns one waiter and one operation.
/// Navigation retires its waiter; a queued read that loses its waiter never
/// starts, and a video's read stops. A running synchronous ImageIO read keeps its lane until it exits,
/// so abandoned readers on slow media stay bounded by the lane width.
/// One lane: on serialized slow media, the former unbounded detached reads
/// filled every cooperative thread and delayed the final photo's fields ~3 s.
final class MetadataDetailPipeline: @unchecked Sendable {
    static let shared = MetadataDetailPipeline()
    static let laneLimit = 1

    private final class Pending {
        let continuation: CheckedContinuation<[MetadataField]?, Never>
        let operation: BlockOperation
        init(continuation: CheckedContinuation<[MetadataField]?, Never>, operation: BlockOperation) {
            self.continuation = continuation
            self.operation = operation
        }
    }

    private let queue = OperationQueue()
    private let lock = NSLock()
    private var pending: [UUID: Pending] = [:]
    private let reader: (@Sendable (PhotoItem) -> [MetadataField])?

    init(
        concurrency: Int = MetadataDetailPipeline.laneLimit,
        reader: (@Sendable (PhotoItem) -> [MetadataField])? = nil
    ) {
        self.reader = reader
        queue.name = "louppe.metadata.detail"
        queue.maxConcurrentOperationCount = max(1, concurrency)
        queue.qualityOfService = .userInitiated
    }

    /// Returns nil only when the caller was cancelled before a result.
    func fields(for item: PhotoItem, sourceAccess: MediaReadAccess?) async -> [MetadataField]? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                let readAccess = MediaOperationReadAccess(sourceAccess)
                let operation = BlockOperation()
                // Queued cancellation may skip the execution block entirely.
                operation.completionBlock = { readAccess.finish() }
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else { return }
                    defer { readAccess.finish() }
                    let fields = autoreleasepool {
                        self.reader?(item) ?? MetadataExtractor.fields(for: item, isCancelled: { operation.isCancelled })
                    }
                    self.finish(id, result: fields)
                }
                pending[id] = Pending(continuation: continuation, operation: operation)
                lock.unlock()
                queue.addOperation(operation)
            }
        } onCancel: { [weak self] in
            self?.finish(id, result: nil, cancelling: true)
        }
    }

    private func finish(_ id: UUID, result: [MetadataField]?, cancelling: Bool = false) {
        let request = lock.withLock { pending.removeValue(forKey: id) }
        guard let request else { return }
        if cancelling { request.operation.cancel() }
        request.continuation.resume(returning: result)
    }

    #if LOUPPE_TEST_SEAMS
    func waitForIdleForTesting() async {
        await withCheckedContinuation { continuation in
            let barrier = BlockOperation { continuation.resume() }
            for operation in queue.operations { barrier.addDependency(operation) }
            queue.addOperation(barrier)
        }
    }
    #endif
}

/// The scan's read of a JPEG that carries XMP or an IPTC block (APP13), as many
/// cameras' files and most exports do. ImageIO parses both behind process-wide
/// locks, so parallel readers queue for them. Without IPTC, as from a camera, the
/// XMP names no field the scan keeps, and the fields come from Exif itself. With
/// IPTC, ImageIO gets the header without both blocks, and only when they cannot
/// have changed the answer: it takes a field from XMP when Exif lacks it, so every
/// such field is in Exif or nowhere, and every IPTC or XMP date names Exif's moment.
///
/// A RAF's embedded JPEG and a JPEG XL's box hold the camera's Exif too. ImageIO
/// would hand the RAF to the system's RAW engine and open the JPEG XL's picture.
enum ShortJPEGHeader {
    /// Nil means "read the whole file", never "no metadata". A photo still on a camera isn't whole.
    static func properties(of url: URL, isWhole: Bool = true) -> [CFString: Any]? {
        let format = url.pathExtension.lowercased(), isJPEG = ["jpg", "jpeg", "jpe"].contains(format)
        guard isJPEG || isWhole && ["raf", "jxl"].contains(format) else { return nil }
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        func read(_ start: Int, _ count: Int) -> Data? {
            var data = Data(count: count)
            return data.withUnsafeMutableBytes { pread(file, $0.baseAddress, count, off_t(start)) } == count ? data : nil
        }
        switch format {
        case "jxl":
            guard let boxes = JPEGXLHeaderPreview.metadata(file: file), let own = ExifValues(tiff: boxes.exif),
                  own.xmp?.isEmpty == true, Header.namesNoField(boxes.xmp, besides: own) else { return nil }
            // ImageIO has no maker note here.
            return own.properties(zone: true, makerNote: false)
        case "raf":
            // Reading ahead would fetch the photo.
            _ = fcntl(file, F_RDAHEAD, 0)
            var status = stat()
            guard let start = read(0, 108), start.starts(with: Data("FUJIFILMCCD-RAW".utf8)), fstat(file, &status) == 0 else { return nil }
            func number(_ offset: Int) -> Int { start[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) } }
            // The RAW data comes last, so a file cut short lacks some of it.
            let jpeg = number(84), raw = number(100)
            guard raw > jpeg, raw + number(104) <= Int(status.st_size),
                  let header = Header(isEmbedded: true, read: { read(jpeg + $0, $1) }), !header.hasIPTC,
                  let own = header.exif, own.xmp?.isEmpty == true, own.make?.uppercased().hasPrefix("FUJI") == true else { return nil }
            // ImageIO leaves the zone out.
            return own.properties(zone: false, makerNote: true, needsLens: false)
        default:
            guard let header = Header(read: read) else { return nil }
            if isWhole, !header.hasIPTC, let own = header.exif, own.xmp?.isEmpty == true,
               let fields = own.properties(zone: true, makerNote: true) { return fields }
            return properties(from: header)
        }
    }

    /// How a RAF's photo is turned, from its preview's Exif. ImageIO takes the thumbnail's turn, and a
    /// camera writes the same one for both. Nil when they differ or one is missing.
    static func turn(ofPreview jpeg: Data) -> Int? {
        let start = [UInt8](jpeg.prefix(65_537))
        guard start.count > 12, start[..<4].elementsEqual([0xff, 0xd8, 0xff, 0xe1]), start[6..<12].elementsEqual("Exif\0\0".utf8) else { return nil }
        let exif = start[12..<max(12, min(start.count, 4 + Int(start[4]) << 8 + Int(start[5])))]
        guard let photo = Directory(bytes: { at, count in
            at >= 0 && count >= 0 && at + count <= exif.count ? exif[(12 + at)..<(12 + at + count)] : nil
        }), let thumbnail = photo.second, photo.type(0x0112) == 3, thumbnail.type(0x0112) == 3,
              let turn = photo.value(0x0112), turn == thumbnail.value(0x0112), 1...8 ~= turn else { return nil }
        return Int(turn)
    }

    private static func properties(from header: Header) -> [CFString: Any]? {
        guard let own = header.exif, own.hasScanFields,
              !header.xmpAddsText(to: own), header.everyDateMatches(own),
              let source = CGImageSourceCreateWithData(
                header.shortened as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              own.givesScanFields(of: props),
              // A date no calendar has makes the scan look further, where XMP may fill in.
              MetadataExtractor.captureDateEvidence(
                exif: props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff: [:])?.source == .exifOriginal
        else { return nil }
        return props
    }

    /// What Exif itself says. Whether ImageIO fills a gap from XMP depends on the
    /// IPTC block and its digest, so a field counts only when it comes from here.
    fileprivate struct ExifValues {
        private let main: Directory
        private let exif: Directory
        private var gps: Directory?

        /// `segment` is a whole APP1: marker, length, "Exif" and two zeros, then TIFF.
        init?(segment: Data) {
            self.init(tiff: segment.dropFirst(10))
        }

        init?(tiff: Data) {
            let bytes = Array(tiff)
            self.init { start, count in
                start >= 0 && count >= 0 && start + count <= bytes.count ? bytes[start..<(start + count)] : nil
            }
        }

        init?(bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) {
            guard let main = Directory(bytes: bytes), let exif = main.directory(0x8769) else { return nil }
            (self.main, self.exif) = (main, exif)
            if main[0x8825] != nil { gps = main.directory(0x8825) ?? main.empty }
        }

        /// The three lists where each is a TIFF file of its own.
        init(main: Directory, exif: Directory, gps: Directory?) {
            (self.main, self.exif, self.gps) = (main, exif, gps)
        }

        var date: String? { exif.text(0x9003) }
        var subsecond: String? { exif.text(0x9291) }
        var offset: String? { exif.text(0x9011) }
        var lens: String? { exif.text(0xa434) }
        var make: String? { main.text(0x010f) }
        var camera: String? { main.text(0x0110) }
        var values: [(CFString, Double?)] {
            [(kCGImagePropertyExifFNumber, exif.value(0x829d)),
             (kCGImagePropertyExifExposureTime, exif.value(0x829a)),
             (kCGImagePropertyExifISOSpeedRatings, exif.value(0x8827))]
        }

        var hasScanFields: Bool { date != nil && camera != nil && values.allSatisfy { $0.1 != nil } }

        func givesScanFields(of props: [CFString: Any]) -> Bool {
            let merged = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            func isOwn(_ field: Any?, _ own: String?) -> Bool {
                (field as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == own
            }
            return isOwn(merged[kCGImagePropertyExifDateTimeOriginal], date)
                && isOwn(merged[kCGImagePropertyExifSubsecTimeOriginal], subsecond)
                && isOwn(merged[kCGImagePropertyExifOffsetTimeOriginal], offset)
                && isOwn(merged[kCGImagePropertyExifLensModel], lens)
                && isOwn(tiff[kCGImagePropertyTIFFMake], make)
                && isOwn(tiff[kCGImagePropertyTIFFModel], camera)
                && values.allSatisfy { key, own in
                    guard let own, let field = (merged[key] as? [NSNumber])?.first ?? merged[key] as? NSNumber
                    else { return false }
                    return abs(field.doubleValue - own) <= own * 1e-6
                }
        }

        /// Spaces around the camera or lens name, which ImageIO keeps in a RAW's.
        var hasPaddedNames: Bool {
            main.text(0x0110, trimmed: false) != camera || exif.text(0xa434, trimmed: false) != lens
        }

        /// The scan's fields under ImageIO's names, for a file where only Exif holds them.
        /// Nil unless all are there and plain. Without `needsLens`, a camera that names no lens is fine.
        func properties(zone: Bool, makerNote: Bool, needsLens: Bool = true, isCR3: Bool = false) -> [CFString: Any]? {
            guard let make, let camera, let date, let position, !hasPaddedNames, main[0x83bb] == nil,
                  lens != nil || !needsLens && namesNoLens else { return nil }
            var fields: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: date]
            // ImageIO gives an empty name in a CR3 only.
            fields[kCGImagePropertyExifLensModel] = lens ?? (isCR3 && exif[0xa434] != nil ? "" : nil)
            fields[kCGImagePropertyExifSubsecTimeOriginal] = subsecond
            if zone { fields[kCGImagePropertyExifOffsetTimeOriginal] = offset }
            if makerNote, make.uppercased().hasPrefix("FUJI") {
                guard let note = exif.block(0x927c) else { return nil }
                fields[kCGImagePropertyExifMakerNote] = note
            }
            // ImageIO passes over an ISO of another type than Exif's.
            for (tag, type) in [(0x829d, 5), (0x829a, 5), (0x8827, 3)] {
                guard exif.type(tag) == type else { return nil }
            }
            for (key, value) in values {
                // Exif has no room for a higher ISO here and says 65535. Canon then puts it in the recommended index.
                if isCR3, value == 65_535 { fields[key] = exif.value(0x8832); continue }
                guard let value, value < 65_535 else { return nil }
                fields[key] = value
            }
            // A date no calendar has makes the scan look further.
            guard MetadataExtractor.captureDateEvidence(exif: fields, tiff: [:])?.source == .exifOriginal else { return nil }
            return [kCGImagePropertyExifDictionary: fields, kCGImagePropertyGPSDictionary: position,
                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: make, kCGImagePropertyTIFFModel: camera] as [CFString: Any]]
        }

        /// No lens tag, or one of zeros.
        private var namesNoLens: Bool {
            guard let entry = exif[0xa434] else { return true }
            guard exif.type(0xa434) == 2, let count = exif.count(0xa434),
                  let start = count <= 4 ? entry.lowerBound + 8 : exif.offset(0xa434) else { return false }
            return exif.bytes(start, count)?.allSatisfy { $0 == 0 } ?? false
        }

        /// Whether the first list repeats what the Exif list says.
        var isRepeatedInMain: Bool { [0x829a, 0x829d, 0x8827, 0x9003, 0xa434].contains { main[$0] != nil } }

        /// The XMP inside Exif, empty when there is none.
        var xmp: Data? { main.block(0x02bc) }

        /// ImageIO's names and values for the position. Empty without a GPS block, nil for one that isn't plain.
        var position: [CFString: Any]? {
            guard let gps else { return [:] }
            func degrees(_ tag: Int) -> Double? {
                guard gps.type(tag) == 5, gps.count(tag) == 3, let start = gps.offset(tag) else { return nil }
                var parts: [Double] = []
                for index in 0..<3 {
                    guard let top = gps.number(at: start + index * 8, size: 4),
                          let bottom = gps.number(at: start + index * 8 + 4, size: 4), bottom > 0 else { return nil }
                    parts.append(Double(top) / Double(bottom))
                }
                return parts[0] + (parts[1] + parts[2] / 60) / 60
            }
            // The camera had no fix.
            if !gps.entries.isEmpty, (1...4).allSatisfy({ gps[$0] == nil }) { return [:] }
            guard let latitude = degrees(2), let north = gps.text(1), ["N", "S"].contains(north),
                  let longitude = degrees(4), let east = gps.text(3), ["E", "W"].contains(east) else { return nil }
            var found: [CFString: Any] = [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: north,
                                          kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: east]
            if gps[9] != nil {
                guard let status = gps.text(9) else { return nil }
                found[kCGImagePropertyGPSStatus] = status
            }
            return found
        }
    }

    /// One list of tags in a TIFF, whose offsets count from the TIFF's start.
    fileprivate struct Directory {
        /// The bytes from an offset, as many as asked for, or nil.
        let bytes: (Int, Int) -> ArraySlice<UInt8>?
        private let isLittleEndian: Bool
        /// Where each tag's 12 bytes are.
        private(set) var entries: [Int: Range<Int>] = [:]

        /// The first list.
        init?(bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) {
            guard let order = bytes(0, 8)?.first, bytes(1, 1)?.first == order, order == 0x49 || order == 0x4d else { return nil }
            (self.bytes, isLittleEndian) = (bytes, order == 0x49)
            guard let start = number(at: 4, size: 4), let entries = entries(at: start) else { return nil }
            self.entries = entries
        }

        /// The list a tag of this one points to.
        func directory(_ tag: Int) -> Directory? {
            var other = self
            guard let start = offset(tag), let entries = entries(at: start) else { return nil }
            other.entries = entries
            return other
        }

        /// The list after the first one, which describes the thumbnail.
        var second: Directory? {
            var other = self
            guard let first = number(at: 4, size: 4), let count = number(at: first, size: 2),
                  let start = number(at: first + 2 + count * 12, size: 4), start > 0, let entries = entries(at: start) else { return nil }
            other.entries = entries
            return other
        }

        var empty: Directory {
            var other = self
            other.entries = [:]
            return other
        }

        subscript(_ tag: Int) -> Range<Int>? { entries[tag] }
        func type(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 2, size: 2) } }
        func count(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 4, size: 4) } }
        func offset(_ tag: Int) -> Int? { entries[tag].flatMap { number(at: $0.lowerBound + 8, size: 4) } }

        func number(at offset: Int, size: Int) -> Int? {
            guard let part = bytes(offset, size) else { return nil }
            return (isLittleEndian ? Array(part.reversed()) : Array(part)).reduce(0) { $0 << 8 | Int($1) }
        }

        /// The 12-byte entries of one directory by tag.
        private func entries(at start: Int) -> [Int: Range<Int>]? {
            guard let count = number(at: start, size: 2), bytes(start, 2 + count * 12) != nil else { return nil }
            var found: [Int: Range<Int>] = [:]
            for index in 0..<count {
                let entry = start + 2 + index * 12
                guard let tag = number(at: entry, size: 2) else { return nil }
                guard found.updateValue(entry..<(entry + 12), forKey: tag) == nil else { return nil }
            }
            return found
        }

        /// The bytes of a block, empty when there is none.
        func block(_ tag: Int) -> Data? {
            guard entries[tag] != nil else { return Data() }
            guard let type = type(tag), [1, 2, 7].contains(type), let count = count(tag), (5...(1 << 20)).contains(count),
                  let start = offset(tag) else { return nil }
            return bytes(start, count).map { Data($0) }
        }

        /// Nil when blank.
        func text(_ tag: Int, trimmed: Bool = true) -> String? {
            guard let entry = entries[tag], type(tag) == 2, let count = count(tag),
                  let start = count <= 4 ? entry.lowerBound + 8 : offset(tag),
                  let part = bytes(start, count), let text = String(bytes: part.prefix { $0 != 0 }, encoding: .utf8)
            else { return nil }
            let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? nil : trimmed ? plain : text
        }

        /// One positive short, long or rational. For any other count ImageIO prefers XMP's value.
        func value(_ tag: Int) -> Double? {
            guard let entry = entries[tag], let type = type(tag), count(tag) == 1 else { return nil }
            var value: Double?
            switch type {
            case 3: value = number(at: entry.lowerBound + 8, size: 2).map(Double.init)
            case 4: value = offset(tag).map(Double.init)
            case 5:
                guard let start = offset(tag), let top = number(at: start, size: 4),
                      let bottom = number(at: start + 4, size: 4), bottom > 0
                else { return nil }
                value = Double(top) / Double(bottom)
            default: break
            }
            return value.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    private struct Header {
        private static let xmpSignature = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        /// Parts of every name a field of the scan has in XMP, in lower case.
        private static let scanNames = ["date", "time", "make", "model", "lens", "fnumber", "aperture", "exposure", "shutter",
                                        "iso", "sensitivity", "gps", "latitude", "longitude"].map { Data($0.utf8) }

        private(set) var shortened = Data([0xff, 0xd8])
        private var iptc = Data()
        private var xmp = Data()
        private(set) var exif: ExifValues?
        private(set) var hasIPTC = false

        /// `read` gives the bytes from an offset, or nil without all of them. Nil for anything
        /// unusual, and for a whole JPEG with nothing to leave out before the scan.
        init?(isEmbedded: Bool = false, read: (Int, Int) -> Data?) {
            var segments: [(marker: UInt8, range: Range<Int>)] = []
            var position = 2
            guard read(0, 2) == Data([0xff, 0xd8]) else { return nil }
            repeat {
                guard segments.count < 256, let bytes = read(position, 4).map(Array.init), bytes[0] == 0xff, (0xc0...0xfe).contains(bytes[1]), !(0xd0...0xd9).contains(bytes[1])
                else { return nil }
                let end = position + 2 + Int(bytes[2]) << 8 + Int(bytes[3])
                segments.append((bytes[1], position..<end))
                position = end
            } while segments.last?.marker != 0xda
            guard segments.count(where: { $0.marker == 0xed }) <= 1 else { return nil }
            guard let data = read(0, position) else { return nil }
            var xmpBlocks = Set<Int>()
            for (marker, range) in segments {
                let segment = data[range], body = segment.dropFirst(4)
                if marker == 0xed { iptc = segment }
                guard marker == 0xe1 else { continue }
                if body.starts(with: Array("Exif\0".utf8)) {
                    guard exif == nil, let values = ExifValues(segment: segment) else { return nil }
                    exif = values
                } else if body.starts(with: Self.xmpSignature) {
                    let packet = body.dropFirst(Self.xmpSignature.count)
                    // The checks below look for names in the bytes. UTF-16, where a zero
                    // follows "<", and a declared entity can both hide one from them,
                    // not from ImageIO. Zeros alone pad a camera's artist name.
                    guard packet.range(of: Data([0x3c, 0])) == nil, packet.range(of: Data("<!".utf8)) == nil else { return nil }
                    xmp.append(packet)
                    xmpBlocks.insert(range.lowerBound)
                } else if !body.allSatisfy({ $0 == 0 }) {
                    // An X-T2 adds one of zeros. ImageIO reads some others as XMP, and extended XMP can split a name between two.
                    return nil
                }
            }
            // Which of Exif and XMP wins is known only for the ImageIO versions the tests
            // ran on. Exports accept that; other files take it only when XMP has no say.
            hasIPTC = iptc.range(of: Data("8BIM".utf8) + [4, 4]) != nil
            if !hasIPTC {
                guard let exif, Self.namesNoField(xmp, besides: exif) else { return nil }
            }
            // ImageIO adds a position in XMP to Exif's the same way without the
            // IPTC block, so XMP that has one stays.
            if xmpMentions("GPS") { xmpBlocks = [] }
            guard isEmbedded || !iptc.isEmpty || !xmpBlocks.isEmpty else { return nil }
            for (marker, range) in segments where marker != 0xed && !xmpBlocks.contains(range.lowerBound) {
                shortened.append(data[range])
            }
            shortened.append(contentsOf: [0xff, 0xd9])
        }

        /// Whether the packet has no say in any field of the scan. ImageIO's own JPEGs repeat Exif's
        /// moment and lens in it; those very values change nothing, and another one stays and is refused.
        static func namesNoField(_ xmp: Data, besides exif: ExifValues) -> Bool {
            guard !xmp.isEmpty else { return true }
            var rest = xmp
            if let date = exif.date?.split(separator: " "), date.count == 2 {
                let moment = date[0].replacingOccurrences(of: ":", with: "-") + "T" + date[1]
                for name in ["photoshop:DateCreated", "xmp:CreateDate", "xmp:ModifyDate"] {
                    if let same = rest.range(of: Data(" \(name)=\"\(moment)\"".utf8)) { rest.removeSubrange(same) }
                }
            }
            if let lens = exif.lens, let same = rest.range(of: Data(" aux:Lens=\"\(lens)\"".utf8)) { rest.removeSubrange(same) }
            // The scan reads neither.
            for name in ["aux:LensInfo", "aux:LensSerialNumber"] {
                if let start = rest.range(of: Data(" \(name)=\"".utf8)), let end = rest[start.upperBound...].firstIndex(of: 0x22) {
                    rest.removeSubrange(start.lowerBound...end)
                }
            }
            let lowercased = Data(rest.map { $0 | 0x20 })
            return scanNames.allSatisfy { lowercased.range(of: $0) == nil }
        }

        private func xmpMentions(_ name: String) -> Bool { xmp.range(of: Data(name.utf8)) != nil }

        /// ImageIO may take a text that Exif lacks from XMP. `everyDateMatches` covers a date's fraction.
        func xmpAddsText(to exif: ExifValues) -> Bool {
            exif.lens == nil && xmpMentions("Lens") || exif.make == nil && xmpMentions("Make")
                || exif.subsecond == nil && xmpMentions("SubsecTimeOriginal")
                || exif.offset == nil && xmpMentions("OffsetTimeOriginal")
        }

        /// Exif's date is "2026:06:28 22:19:40".
        func everyDateMatches(_ exif: ExifValues) -> Bool {
            let parts = exif.date?.split(separator: " ") ?? []
            guard exif.date?.utf8.count == 19, parts.count == 2 else { return false }
            let day = Data(parts[0].replacingOccurrences(of: ":", with: "").utf8)
            let time = Data(parts[1].replacingOccurrences(of: ":", with: "").utf8)
            // Date Created 2:55 and 2:60, Digital Creation 2:62 and 2:63. ImageIO reads a time
            // it can't use, a missing one or one with other bytes than ASCII, as midnight.
            func count(_ dataset: UInt8, where matches: (Data) -> Bool) -> Int? {
                let found = Self.values(after: Data([0x1c, 0x02, dataset]), in: iptc).map { rest in
                    rest.dropFirst(2).prefix(rest.prefix(2).reduce(0) { $0 << 8 | Int($1) })
                }
                return found.allSatisfy(matches) ? found.count : nil
            }
            func isDay(_ value: Data) -> Bool { value == day }
            func isTime(_ value: Data) -> Bool { value.starts(with: time) && value.allSatisfy { $0 < 0x80 } }
            guard let days = count(55, where: isDay), count(60, where: isTime) == days,
                  let digitalDays = count(62, where: isDay), count(63, where: isTime) == digitalDays else { return false }

            let moment = Data((parts[0].replacingOccurrences(of: ":", with: "-") + "T" + parts[1]).utf8)
            let fraction = exif.subsecond.map { Data(".\($0)".utf8) }
            return ["DateCreated", "DateTimeOriginal"].allSatisfy { name in
                Self.values(after: Data(name.utf8), in: xmp).allSatisfy { rest in
                    // `name="value"`, `<name>value</name>`; a closing tag has no value.
                    let value = rest.drop { $0 == 0x3d || $0 == 0x22 || $0 == 0x27 || $0 == 0x3e }
                    if rest.first == 0x3e, value.first.map({ $0 == 0x3c || $0 <= 0x20 }) ?? true {
                        return Self.isClosingTag(name, before: rest.startIndex, in: xmp)
                    }
                    guard value.starts(with: moment) else { return false }
                    var tail = value.dropFirst(moment.count)
                    if let fraction, tail.starts(with: fraction) { tail = tail.dropFirst(fraction.count) }
                    // Its end or its zone. "&#46;" would be another fraction.
                    return tail.first.map(Array("\"'<Z+-".utf8).contains) ?? false
                }
            }
        }

        private static func values(after name: Data, in data: Data) -> [Data] {
            var found: [Data] = [], start = data.startIndex
            while let range = data.range(of: name, in: start..<data.endIndex) {
                found.append(data[range.upperBound...])
                start = range.upperBound
            }
            return found
        }

        private static func isClosingTag(_ name: String, before end: Data.Index, in xmp: Data) -> Bool {
            let tag = xmp[..<(end - name.utf8.count)].suffix(40)
            guard let open = tag.lastIndex(of: 0x3c) else { return false }
            return tag[(open + 1)...].first == 0x2f
        }
    }
}

/// The scan's read of a RAW from Canon, Nikon, Sony or, as a DNG, a few others. ImageIO
/// hands a RAW to the system's RAW engine, which reads much more than the scan keeps.
/// The same values stand in the file's own Exif, so this reads only the places that hold them.
enum ShortRAWRead {
    /// The makers whose files were compared with ImageIO's read, by format.
    private static let makes = ["nef": ["NIKON"], "arw": ["SONY"], "cr2": ["CANON"], "cr3": ["CANON"],
                                "dng": ["APPLE", "GOOGLE", "LEICA", "SAMSUNG", "SIGMA"]]
    /// Parts of the XMP names whose value could differ from Exif's, in lower case.
    /// A camera's packet holds a rating and picture settings and names none.
    private static let scanNames = ["date", "subsec", "offsettime", "make", "model", "lens", "fnumber", "aperture",
                                    "exposuretime", "shutter", "isospeed", "sensitivity", "gps", "latitude", "longitude"].map { Data($0.utf8) }

    /// Nil means "read the whole file", never "no metadata".
    static func properties(of url: URL) -> [CFString: Any]? {
        let format = url.pathExtension.lowercased()
        guard let makes = makes[format] else { return nil }
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        // The places lie apart; reading ahead would fetch the photo between them.
        _ = fcntl(file, F_RDAHEAD, 0)
        var parts: [(start: Int, bytes: [UInt8])] = []
        func bytes(_ start: Int, _ count: Int) -> ArraySlice<UInt8>? {
            guard start >= 0, (0...(1 << 20)).contains(count) else { return nil }
            for part in parts where start >= part.start && start + count <= part.start + part.bytes.count {
                return part.bytes[(start - part.start)..<(start - part.start + count)]
            }
            guard parts.count < 16 else { return nil }
            let first = start & ~4095
            var read = [UInt8](repeating: 0, count: max(16_384, start - first + count))
            let length = pread(file, &read, read.count, off_t(first))
            guard length >= start - first + count else { return nil }
            read.removeLast(read.count - length)
            parts.append((first, read))
            return read[(start - first)..<(start - first + count)]
        }
        return withoutActuallyEscaping(bytes) { bytes in
            guard let (own, xmp) = format == "cr3" ? canon(file, bytes) : ShortJPEGHeader.ExifValues(bytes: bytes).flatMap({ own in own.xmp.map { (own, $0) } }),
                  let make = own.make?.uppercased(), makes.contains(where: make.hasPrefix), format != "dng" || !own.isRepeatedInMain,
                  let date = own.date, xmp.range(of: Data([0x3c, 0])) == nil, xmp.range(of: Data("<!".utf8)) == nil
            else { return nil }
            // The camera repeats Exif's moment here, some without the fraction. The same one changes nothing; another one stays and is refused.
            let parts = date.split(separator: " ")
            guard parts.count == 2 else { return nil }
            let moment = parts[0].replacingOccurrences(of: ":", with: "-") + "T" + parts[1]
            var names = xmp
            for part in ["", "." + (own.subsecond ?? "")] {
                if let same = names.range(of: Data("<xmp:CreateDate>\(moment)\(part)</xmp:CreateDate>".utf8)) { names.removeSubrange(same) }
            }
            let lowercased = Data(names.map { $0 | 0x20 })
            guard scanNames.allSatisfy({ lowercased.range(of: $0) == nil }) else { return nil }
            // ImageIO leaves out the zone and the maker note.
            return own.properties(zone: false, makerNote: false, needsLens: false, isCR3: format == "cr3")
        }
    }

    /// A CR3 keeps each list of tags as a TIFF file of its own, and its XMP beside them.
    private static func canon(_ file: Int32, _ bytes: @escaping (Int, Int) -> ArraySlice<UInt8>?) -> (ShortJPEGHeader.ExifValues, xmp: Data)? {
        var status = stat()
        guard fstat(file, &status) == 0,
              let places = try? CameraFileLayout.canonDetails(size: status.st_size, read: { bytes(Int($0.lowerBound), $0.count).map { Data($0) } ?? Data() }),
              let xmp = bytes(Int(places.xmp.lowerBound), places.xmp.count) else { return nil }
        func list(_ name: String) -> ShortJPEGHeader.Directory? {
            guard let place = places.lists[name] else { return nil }
            return ShortJPEGHeader.Directory { start, count in
                start >= 0 && count >= 0 && start + count <= place.count ? bytes(Int(place.lowerBound) + start, count) : nil
            }
        }
        guard let main = list("CMT1"), let exif = list("CMT2"), let gps = list("CMT4") else { return nil }
        return (ShortJPEGHeader.ExifValues(main: main, exif: exif, gps: gps), Data(xmp))
    }
}
