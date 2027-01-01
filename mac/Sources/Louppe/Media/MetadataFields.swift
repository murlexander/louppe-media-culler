import Foundation
import ImageIO

/// The fields Info shows.
extension MetadataExtractor {
    /// Read-only opening details use already prepared observations. Never
    /// reopen ImageIO/AVAsset here or wait for unrelated metadata workers.
    static func openingFields(for item: PhotoItem) -> [MetadataField] {
        if item.isText || item.isVideo || item.isAudio { return fields(for: item) }
        return photoFields(for: item, header: nil)
    }

    /// The rows of a photo, in Info's order. Without a `header` they say what
    /// the scan found; the rows only an open file can fill stay out.
    private static func photoFields(for item: PhotoItem, header: [CFString: Any]?) -> [MetadataField] {
        let exif = header?[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = header?[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = header?[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        let isOpen = header != nil
        func number(_ key: CFString) -> Double? { finiteNumericValue(exif[key]) }

        var fields: [MetadataField] = []
        fields.add("Filename", item.displayName)
        fields.add("Paired file", item.pairedURL?.lastPathComponent)
        if let date = item.captureDate {
            let formatted = AppDateFormat.dayAndTime(date)
            let isEstimated = item.captureDateEvidence?.source != .exifOriginal
                && item.captureDateEvidence?.source != .photosLibrary
            fields.add("Captured", isEstimated ? L10n.text("\(formatted) · estimated") : formatted)
        }
        fields.add("Time zone", item.captureDateEvidence?.timeZoneDescription)
        fields.add("Camera", isOpen ? tiff[kCGImagePropertyTIFFModel] as? String : item.cameraModel)
        fields.add("Lens", isOpen ? exif[kCGImagePropertyExifLensModel] as? String : item.lensModel)
        fields.add("Film simulation", item.filmSimulation?.label)
        fields.add("Focal length", MediaNumeric.focalLength(number(kCGImagePropertyExifFocalLength))
            .map { String(format: "%.0f mm", $0) })
        fields.add("Aperture", MediaNumeric.aperture(isOpen ? number(kCGImagePropertyExifFNumber) : item.aperture)
            .map { String(format: "f/%.1f", $0) })
        fields.add("Shutter", MediaNumeric.shutterSpeed(isOpen ? number(kCGImagePropertyExifExposureTime) : item.shutterSpeed)
            .map(formatShutter))
        fields.add("ISO", (isOpen ? iso(exif) : MediaNumeric.iso(item.iso)).map { String(format: "%.0f", $0) })
        fields.add("Exposure comp.", MediaNumeric.exposureCompensation(number(kCGImagePropertyExifExposureBiasValue))
            .map { $0 == 0 ? "0 EV" : String(format: "%+.1f EV", $0) })
        fields.add("White balance", (exif[kCGImagePropertyExifWhiteBalance] as? Int)
            .map { $0 == 0 ? L10n.text("Auto") : L10n.text("Manual") })
        if let width = finiteNumericValue(header?[kCGImagePropertyPixelWidth]),
           let height = finiteNumericValue(header?[kCGImagePropertyPixelHeight]) {
            fields.add("Dimensions", dimensions(CGSize(width: width, height: height)))
        }
        if item.pairedURL != nil {
            fields.add("Primary size", formattedFileSize(item.fileSize))
            fields.add("Paired size", formattedFileSize(item.pairedFileSize))
            fields.add("Total size", formattedFileSize(item.totalFileSize))
        } else {
            fields.add("File size", formattedFileSize(item.fileSize))
        }
        fields.add("Type", item.fileTypeLabel)
        if let coordinate = gpsCoordinate(from: gps) {
            // The readout stays; Open in Maps needs a position the camera vouched for.
            fields.append(MetadataField(id: "GPS", label: "GPS", value: coordinate.displayString,
                                        coordinate: mapsCoordinate(coordinate, gps: gps)))
        }
        return fields
    }

    static func fullProperties(of url: URL, isCancelled: () -> Bool = { false }) -> [CFString: Any]? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { RAWEngine.properties(of: $0, isCancelled: isCancelled) }
    }

    /// Full field list for the metadata panel.
    static func fields(for item: PhotoItem) -> [MetadataField] {
        if item.primaryFile.photosMedia != nil { return photosFields(for: item, details: nil) }
        if item.isText {
            return [
                MetadataField(id: "Filename", label: "Filename", value: item.displayName),
                MetadataField(id: "Format", label: "Format", value: item.fileTypeLabel),
                MetadataField(id: "Size", label: "Size", value: ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)),
            ]
        }
        if item.isVideo { return videoFields(for: item) }
        if item.isAudio { return audioFields(for: item) }
        let revision = MediaSourceRevision(item)
        guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
        let header = CameraFolder.read(item.primaryURL, .details) { fullProperties(of: $0.url) } ?? [:]
        let fields = photoFields(for: item, header: header)
        guard revision.matchesCurrentFile() else { return changedFileFields(for: item) }
        return fields
    }

    /// What Apple Photos knows without opening the file. Unknown rows are left out.
    static func photosFields(for item: PhotoItem, details: PhotosItemDetails?) -> [MetadataField] {
        var fields: [MetadataField] = []
        fields.add("Filename", details?.filename ?? item.displayName)
        if let date = item.captureDate { fields.add("Captured", AppDateFormat.dayAndTime(date)) }
        if item.isVideo { fields.add("Duration", MediaDurationFormat.display(item.duration)) }
        fields.add("Dimensions", (details?.pixels).flatMap(dimensions))
        let type = details.map { PhotoFile.makeFileTypeLabel(url: URL(fileURLWithPath: $0.filename), mediaKind: item.mediaKind) }
        fields.add("Type", type.flatMap { $0.isEmpty ? nil : $0 } ?? item.fileTypeLabel)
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

    private static func videoFields(for item: PhotoItem) -> [MetadataField] {
        var fields: [MetadataField] = []
        fields.add("Filename", item.displayName)
        if let date = item.captureDate { fields.add("Captured", AppDateFormat.dayAndTime(date)) }
        fields.add("Duration", MediaDurationFormat.display(item.duration))
        fields.add("Dimensions", item.videoDimensions.flatMap(dimensions))
        fields.add("Codec", item.videoCodec)
        fields.add("Frame rate", MediaNumeric.frameRate(item.videoFrameRate)
            .map { String(format: "%.2f fps", $0).replacingOccurrences(of: ".00 ", with: " ") })
        fields.add("File size", formattedFileSize(item.fileSize))
        fields.add("Type", item.fileTypeLabel)
        return fields
    }

    private static func audioFields(for item: PhotoItem) -> [MetadataField] {
        var fields: [MetadataField] = []
        fields.add("Filename", item.displayName)
        if let date = item.captureDate { fields.add("Recorded", AppDateFormat.dayAndTime(date)) }
        fields.add("Duration", MediaDurationFormat.display(item.duration))
        fields.add("Codec", item.audioCodec)
        fields.add("File size", formattedFileSize(item.fileSize))
        fields.add("Type", item.fileTypeLabel)
        return fields
    }

    private static func dimensions(_ size: CGSize) -> String? {
        guard let width = MediaNumeric.pixelDimension(size.width),
              let height = MediaNumeric.pixelDimension(size.height) else { return nil }
        return "\(width) × \(height)"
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
}

private extension [MetadataField] {
    /// Leaves out a row without a value.
    mutating func add(_ label: String, _ value: String?) {
        guard let value, !value.isEmpty else { return }
        append(MetadataField(id: label, label: label, value: value))
    }
}

/// Info's EXIF detail reads. Each request owns one waiter and one operation.
/// Navigation retires its waiter; a queued read that loses its waiter never
/// starts. A running synchronous ImageIO read keeps its lane until it exits,
/// so abandoned readers on slow media stay bounded by the lane width.
/// One lane: unbounded reads on slow media fill every cooperative thread and
/// delay the visible photo's fields by seconds.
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
    private let reader: @Sendable (PhotoItem) -> [MetadataField]

    init(
        concurrency: Int = MetadataDetailPipeline.laneLimit,
        reader: @escaping @Sendable (PhotoItem) -> [MetadataField] = { MetadataExtractor.fields(for: $0) }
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
                    let fields = autoreleasepool { self.reader(item) }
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
