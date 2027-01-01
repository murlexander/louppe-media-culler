import Foundation
import AVFoundation
import CoreMedia
import ImageIO

/// Scan-cached information for a movie. Asset loading happens only from the
/// folder scanner's bounded background workers; views never probe movie files.
struct VideoScanInfo: Sendable {
    let duration: TimeInterval?
    let dimensions: CGSize?
    let codec: String?
    let frameRate: Double?
    let isPlayable: Bool
    var extractionSucceeded: Bool = true
    var location: PhotoGPSCoordinate? = nil
    var captureDateEvidence: CaptureDateEvidence? = nil
}

enum VideoMetadataExtractor {
    /// `isCancelled` lets a closed or replaced scan stop waiting at once
    /// instead of after the 15-second timeout.
    static func scanInfo(
        for url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> VideoScanInfo {
        NativeMediaHeaderRead.run(
            unavailable: unread,
            isCancelled: isCancelled,
            open: { CameraFolder.asset(url) },
            cancel: { $0.cancelLoading() },
            load: { await loadScanInfo(from: $0) }
        )
    }

    /// FolderScanner owns synchronous bounded workers. This async inner load
    /// uses AVFoundation's current APIs, while `NativeMediaHeaderRead` keeps
    /// those workers bounded and prevents main-actor I/O.
    private static func loadScanInfo(from asset: AVURLAsset) async -> VideoScanInfo {
        do {
            async let loadedDuration = asset.load(.duration)
            async let loadedPlayable = asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let durationSeconds = try await loadedDuration.seconds
            let duration = MediaNumeric.duration(durationSeconds)
            let playable = try await loadedPlayable
            guard let track = tracks.first else {
                return VideoScanInfo(
                    duration: duration,
                    dimensions: nil,
                    codec: nil,
                    frameRate: nil,
                    isPlayable: false
                )
            }

            // AVAssetTrack is not Sendable. Loading several properties from
            // the same track through concurrent `async let`s becomes a data
            // race error in Swift 6; these lightweight header reads stay on
            // the scanner's background worker and run sequentially instead.
            try Task.checkCancellation()
            let size = try await track.load(.naturalSize)
            try Task.checkCancellation()
            let preferredTransform = try await track.load(.preferredTransform)
            let transformed = size.applying(preferredTransform)
            let width = abs(transformed.width)
            let height = abs(transformed.height)
            let dimensions = sanitizedDimensions(
                width: width,
                height: height
            )
            try Task.checkCancellation()
            let frameRateValue = try await track.load(.nominalFrameRate)
            let frameRate = MediaNumeric.frameRate(
                Double(frameRateValue)
            )
            try Task.checkCancellation()
            let formatDescriptions = try await track.load(.formatDescriptions)
            let codec = formatDescriptions.first.map(codecLabel)
            try Task.checkCancellation()
            let metadata = (try? await asset.load(.metadata)) ?? []
            let location = await location(of: asset, metadata: metadata)
            let captureDate = await captureDateEvidence(in: metadata)
            try Task.checkCancellation()

            return VideoScanInfo(
                duration: duration,
                dimensions: dimensions,
                codec: codec,
                frameRate: frameRate,
                isPlayable: playable,
                location: location,
                captureDateEvidence: captureDate
            )
        } catch {
            return unavailable
        }
    }

    /// The ISO 6709 tag phones and cameras write. A missing tag never fails
    /// the read.
    private static func location(of asset: AVURLAsset, metadata: [AVMetadataItem]) async -> PhotoGPSCoordinate? {
        for identifier in [AVMetadataIdentifier.quickTimeMetadataLocationISO6709, .commonIdentifierLocation] {
            for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                if let text = try? await item.load(.stringValue),
                   let coordinate = PhotoGPSCoordinate(iso6709: text) { return coordinate }
            }
        }
        return MovieUserDataLocation.read(from: CameraFolder.file(of: asset))
    }

    /// The clock time a phone writes with its UTC offset, such as
    /// 2026-06-28T22:19:40+0300, read like a photo's. Without an offset the
    /// time may be UTC, so the file's own date stays.
    private static func captureDateEvidence(in metadata: [AVMetadataItem]) async -> CaptureDateEvidence? {
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataCreationDate) {
            guard let text = try? await item.load(.stringValue),
                  let match = text.wholeMatch(of: #/(\d{4})-(\d\d)-(\d\d)T(\d\d:\d\d:\d\d)([+-]\d\d):?(\d\d)/#) else { continue }
            return MetadataExtractor.captureDateEvidence(exif: [
                kCGImagePropertyExifDateTimeOriginal: "\(match.1):\(match.2):\(match.3) \(match.4)",
                kCGImagePropertyExifOffsetTimeOriginal: "\(match.5):\(match.6)",
            ], tiff: [:])
        }
        return nil
    }

    static func sanitizedDimensions(
        width: CGFloat,
        height: CGFloat
    ) -> CGSize? {
        guard MediaNumeric.pixelDimension(width) != nil,
              MediaNumeric.pixelDimension(height) != nil else { return nil }
        return CGSize(width: width, height: height)
    }

    private static let unavailable = VideoScanInfo(
        duration: nil,
        dimensions: nil,
        codec: nil,
        frameRate: nil,
        isPlayable: false,
        extractionSucceeded: false
    )

    /// A read refused at the abandoned-read limit, timed out or cancelled says
    /// nothing about the format: the player may still try the file, and the
    /// unsucceeded extraction isn't cached, so the next open reads it again.
    private static let unread = VideoScanInfo(
        duration: nil,
        dimensions: nil,
        codec: nil,
        frameRate: nil,
        isPlayable: true,
        extractionSucceeded: false
    )

    private static func codecLabel(_ description: CMFormatDescription) -> String {
        let fourCC = fourCCName(description)
        switch fourCC.lowercased() {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "apch": return "Apple ProRes 422 HQ"
        case "apcn": return "Apple ProRes 422"
        case "apcs": return "Apple ProRes 422 LT"
        case "apco": return "Apple ProRes 422 Proxy"
        case "ap4h": return "Apple ProRes 4444"
        default: return fourCC.uppercased()
        }
    }
}

/// Scan-cached information for a standalone audio file. Like movie metadata,
/// this is loaded only by FolderScanner's bounded background workers.
struct AudioScanInfo: Sendable {
    let duration: TimeInterval?
    let codec: String?
    let isPlayable: Bool
    var extractionSucceeded: Bool = true
}

enum AudioMetadataExtractor {
    static func scanInfo(
        for url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> AudioScanInfo {
        NativeMediaHeaderRead.run(
            unavailable: unread,
            isCancelled: isCancelled,
            open: { CameraFolder.asset(url) },
            cancel: { $0.cancelLoading() },
            load: { await loadScanInfo(from: $0) }
        )
    }

    private static func loadScanInfo(from asset: AVURLAsset) async -> AudioScanInfo {
        do {
            async let loadedDuration = asset.load(.duration)
            async let loadedPlayable = asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let durationSeconds = try await loadedDuration.seconds
            let duration = MediaNumeric.duration(durationSeconds)
            let playable = try await loadedPlayable
            guard let track = tracks.first else {
                // A completed inspection without an audio track is a stable
                // unsupported result, unlike a throwing/timed-out asset load.
                return AudioScanInfo(duration: duration, codec: nil, isPlayable: false)
            }
            try Task.checkCancellation()
            let formatDescriptions = try await track.load(.formatDescriptions)
            return AudioScanInfo(
                duration: duration,
                codec: formatDescriptions.first.map(codecLabel),
                isPlayable: playable
            )
        } catch {
            return unavailable
        }
    }

    private static let unavailable = AudioScanInfo(
        duration: nil,
        codec: nil,
        isPlayable: false,
        extractionSucceeded: false
    )

    /// See `VideoMetadataExtractor.unread`.
    private static let unread = AudioScanInfo(
        duration: nil,
        codec: nil,
        isPlayable: true,
        extractionSucceeded: false
    )

    private static func codecLabel(_ description: CMFormatDescription) -> String {
        let fourCC = fourCCName(description)
        switch fourCC.lowercased() {
        case "aac": return "AAC"
        case "alac": return "Apple Lossless"
        case "flac": return "FLAC"
        case "lpcm": return "Linear PCM"
        case "mp3": return "MP3"
        case "opus": return "Opus"
        default: return fourCC.uppercased()
        }
    }
}

/// The format's four-character code as text, or in hexadecimal when it isn't text.
private func fourCCName(_ description: CMFormatDescription) -> String {
    let code = CMFormatDescriptionGetMediaSubType(description)
    let bytes: [UInt8] = [
        UInt8((code >> 24) & 0xff),
        UInt8((code >> 16) & 0xff),
        UInt8((code >> 8) & 0xff),
        UInt8(code & 0xff),
    ]
    let fourCC = String(bytes: bytes, encoding: .macOSRoman)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let fourCC, !fourCC.isEmpty else { return String(format: "0x%08X", code) }
    return fourCC
}
