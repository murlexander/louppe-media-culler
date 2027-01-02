import Foundation
import AVFoundation
import CoreMedia
import ImageIO
import os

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
    var camera: MovieCameraDetails? = nil
}

/// What only Info shows of a movie, read when Info opens it and never during a scan.
struct VideoDetails: Equatable, Sendable {
    /// The first sound track, and how many there are.
    struct Audio: Equatable, Sendable {
        let codec: String
        let sampleRate: Double
        /// Nil for compressed sound, which has none.
        let bitDepth: Int?
        let channels: Int
        let tracks: Int
    }

    var camera: MovieCameraDetails? = nil
    var color: String? = nil
    /// The picture's average, in bits per second.
    var bitRate: Double? = nil
    var audio: Audio? = nil
}

enum VideoMetadataExtractor {
    /// `isCancelled` lets a closed or replaced scan stop waiting at once
    /// instead of after the 15-second timeout.
    static func scanInfo(
        for url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> VideoScanInfo {
        var info = NativeMediaHeaderRead.run(
            unavailable: unread,
            isCancelled: isCancelled,
            open: { CameraFolder.asset(url) },
            cancel: { $0.cancelLoading() },
            load: { await loadScanInfo(from: $0) }
        )
        guard info.extractionSucceeded else { return info }
        if let camera = cameraDetails(of: url, isCancelled: isCancelled) {
            info.camera = camera
        } else {
            // The movie opens without them, and the next opening asks again.
            info.extractionSucceeded = false
        }
        return info
    }

    /// For Info, off the main thread. What the file doesn't say stays nil.
    static func details(for url: URL, isCancelled: () -> Bool) -> VideoDetails {
        #if LOUPPE_TEST_SEAMS
        if let details = detailsForTesting.withLock({ $0[url] }) { return details }
        #endif
        let read: VideoDetails? = NativeMediaHeaderRead.run(
            unavailable: nil,
            isCancelled: isCancelled,
            open: { CameraFolder.asset(url) },
            cancel: { $0.cancelLoading() },
            load: { await loadDetails(from: $0) }
        )
        // A file that didn't answer isn't asked a second time.
        guard var details = read else { return VideoDetails() }
        details.camera = cameraDetails(of: url, isCancelled: isCancelled).flatMap { $0 }
        return details
    }

    #if LOUPPE_TEST_SEAMS
    /// Made-up details for the movies of captures.
    static let detailsForTesting = OSAllocatedUnfairLock(initialState: [URL: VideoDetails]())
    #endif

    /// A bounded read of its own, so a file that stops answering here costs only
    /// the camera's facts. The outer nil means that it couldn't be read.
    private static func cameraDetails(of url: URL, isCancelled: () -> Bool) -> MovieCameraDetails?? {
        let isStopped = OSAllocatedUnfairLock(initialState: false)
        return NativeMediaHeaderRead.run(
            unavailable: .none,
            isCancelled: isCancelled,
            open: { url as NSURL },
            cancel: { _ in isStopped.withLock { $0 = true } },
            load: { _ in
                // These reads block, so never on Swift's few shared threads.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let camera = try MovieCameraDetailsReader.read(from: url, isCancelled: { isStopped.withLock { $0 } })
                            continuation.resume(returning: .some(camera))
                        } catch {
                            continuation.resume(returning: .none)
                        }
                    }
                }
            }
        )
    }

    /// These list the size of every frame, so their bit rate is exact. For an AVCHD
    /// movie, which doesn't, AVFoundation gives an eighth of the real one.
    private static let indexedContainers: Set<String> = ["mov", "qt", "mp4", "m4v", "3gp", "3gpp", "3g2"]

    private static func loadDetails(from asset: AVURLAsset) async -> VideoDetails {
        var details = VideoDetails()
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            details.color = (try? await track.load(.formatDescriptions))?.first.flatMap(colorLabel)
            if indexedContainers.contains(CameraFolder.file(of: asset).pathExtension.lowercased()),
               let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                details.bitRate = Double(rate)
            }
        }
        if let tracks = try? await asset.loadTracks(withMediaType: .audio), let track = tracks.first,
           let format = (try? await track.load(.formatDescriptions))?.first,
           let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
           sound.mSampleRate.isFinite, sound.mSampleRate > 0, 1...1_024 ~= sound.mChannelsPerFrame {
            details.audio = .init(codec: AudioMetadataExtractor.codecLabel(format), sampleRate: sound.mSampleRate,
                                  bitDepth: 1...64 ~= sound.mBitsPerChannel ? Int(sound.mBitsPerChannel) : nil,
                                  channels: Int(sound.mChannelsPerFrame), tracks: tracks.count)
        }
        return details
    }

    /// As the file tags its picture. An untagged or rare space has no name here.
    private static func colorLabel(_ description: CMFormatDescription) -> String? {
        func tag(_ key: CFString) -> CFString? {
            CMFormatDescriptionGetExtension(description, extensionKey: key).map { "\($0)" as CFString }
        }
        switch tag(kCMFormatDescriptionExtension_TransferFunction) {
        case kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG: return "HLG"
        case kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ: return "PQ"
        default: break
        }
        switch tag(kCMFormatDescriptionExtension_ColorPrimaries) {
        case kCMFormatDescriptionColorPrimaries_ITU_R_709_2: return "Rec. 709"
        case kCMFormatDescriptionColorPrimaries_ITU_R_2020: return "Rec. 2020"
        case kCMFormatDescriptionColorPrimaries_P3_D65: return "Display P3"
        case kCMFormatDescriptionColorPrimaries_SMPTE_C, kCMFormatDescriptionColorPrimaries_EBU_3213: return "Rec. 601"
        default: return nil
        }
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

/// The location Android phones and many cameras keep in an MP4 or 3GP movie
/// header: `©xyz`, or 3GPP's `loci`. AVFoundation reports neither for these
/// two containers. A few small reads near the header, never the samples.
enum MovieUserDataLocation {
    private static let containers: Set<String> = ["mp4", "m4v", "3gp", "3gpp", "3g2"]

    static func read(from url: URL) -> PhotoGPSCoordinate? {
        guard containers.contains(url.pathExtension.lowercased()),
              let file = CameraFolder.Bytes(url) else { return nil }
        func bytes(_ range: Range<UInt64>) -> [UInt8] { file.read(range).map { [UInt8]($0) } ?? [] }
        guard let end = file.count,
              let movie = find("moov", in: 0..<end, bytes: bytes),
              let userData = find("udta", in: movie, bytes: bytes),
              // Some cameras keep previews here; a location comes to a few bytes.
              userData.count <= 4_194_304 else { return nil }
        let data = bytes(userData)
        func inside(_ range: Range<UInt64>) -> [UInt8] {
            Array(data[min(Int(range.lowerBound), data.count)..<min(Int(range.upperBound), data.count)])
        }
        let whole = 0..<UInt64(data.count)
        if let box = find("\u{A9}xyz", in: whole, bytes: inside), let place = text(inside(box)) { return place }
        return find("loci", in: whole, bytes: inside).flatMap { binary(inside($0)) }
    }

    /// The contents of the first box of that type. A damaged length ends the search.
    static func find(_ type: String, in range: Range<UInt64>, bytes: (Range<UInt64>) -> [UInt8]) -> Range<UInt64>? {
        let name = type.unicodeScalars.map { UInt8($0.value) }
        var start = range.lowerBound
        for _ in 0..<512 where start < range.upperBound && range.upperBound - start >= 8 {
            let header = bytes(start..<min(start + 16, range.upperBound))
            guard header.count >= 8 else { return nil }
            var length = number(header[0..<4]), prefix: UInt64 = 8
            if length == 1, header.count == 16 {
                length = number(header[8..<16])
                prefix = 16
            } else if length == 0 {
                length = range.upperBound - start
            }
            guard length >= prefix, length <= range.upperBound - start else { return nil }
            if header[4..<8].elementsEqual(name) { return (start + prefix)..<(start + length) }
            start += length
        }
        return nil
    }

    static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }

    /// A length, a language and an ISO 6709 text.
    private static func text(_ body: [UInt8]) -> PhotoGPSCoordinate? {
        guard body.count > 4 else { return nil }
        let length = min(Int(number(body[0..<2])), body.count - 4)
        return PhotoGPSCoordinate(iso6709: String(decoding: body[4..<(4 + length)], as: UTF8.self)
            .trimmingCharacters(in: .controlCharacters))
    }

    /// Version, language, a name that ends in zero, a role, then longitude and
    /// latitude as 16.16 numbers.
    private static func binary(_ body: [UInt8]) -> PhotoGPSCoordinate? {
        var index = 6
        let isWide = body.count >= 8 && body[6] == 0xFE && body[7] == 0xFF
        let unit = isWide ? 2 : 1
        while index + unit <= body.count, body[index..<(index + unit)].contains(where: { $0 != 0 }) { index += unit }
        index += unit + 1
        guard index + 8 <= body.count else { return nil }
        func degrees(_ start: Int) -> Double {
            Double(Int32(bitPattern: UInt32(number(body[start..<(start + 4)])))) / 65_536
        }
        let longitude = degrees(index), latitude = degrees(index + 4)
        guard latitude != 0 || longitude != 0 else { return nil }
        return PhotoGPSCoordinate(latitude: latitude, latitudeRef: nil, longitude: longitude, longitudeRef: nil)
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

    static func codecLabel(_ description: CMFormatDescription) -> String {
        let fourCC = fourCCName(description)
        switch fourCC.lowercased() {
        case "aac": return "AAC"
        case "alac": return "Apple Lossless"
        case "flac": return "FLAC"
        case "lpcm": return "Linear PCM"
        case "mp3", ".mp3": return "MP3"
        case "opus": return "Opus"
        default: return fourCC.uppercased()
        }
    }
}

enum MediaDurationFormat {
    static func display(_ seconds: TimeInterval?) -> String {
        guard let rounded = MediaNumeric.roundedNonnegativeInt(seconds)
        else { return "--:--" }
        let hours = rounded / 3600
        let minutes = (rounded % 3600) / 60
        let remaining = rounded % 60
        if hours > 0 {
            return "\(hours):"
                + String(format: "%02d:%02d", minutes, remaining)
        }
        return String(format: "%d:%02d", minutes, remaining)
    }

    static func accessibility(_ seconds: TimeInterval?) -> String {
        guard let rounded = MediaNumeric.roundedNonnegativeInt(seconds)
        else { return L10n.text("Unknown duration") }
        let hours = rounded / 3600
        let minutes = (rounded % 3600) / 60
        let remaining = rounded % 60
        var parts: [String] = []
        if hours > 0 { parts.append(L10n.plural("%lld hours", hours)) }
        if minutes > 0 { parts.append(L10n.plural("%lld minutes", minutes)) }
        if remaining > 0 || parts.isEmpty { parts.append(L10n.plural("%lld seconds", remaining)) }
        return parts.joined(separator: ", ")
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
