import Foundation
import ImageIO
import Darwin

enum MetadataExtractor {
    /// Bump when scan/Fuji/movie/audio interpretation changes. Old observations
    /// then rebuild without affecting sidecar or preview cache schemas.
    static let archiveSchemaVersion = 4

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

    /// Reads the metadata used by filtering and sorting in a single pass during
    /// the scan, so interactive changes never have to re-open every file.
    static func scanInfo(for url: URL, isCancelled: () -> Bool = { false }) -> ScanInfo {
        CameraFolder.read(url, .details) { file in
            (ShortJPEGHeader.properties(of: file.url, isWhole: file.isWhole) ?? (file.isWhole ? ShortRAWRead.properties(of: file.url) : nil) ?? fullProperties(of: file.url, isCancelled: isCancelled)).map { scanInfo(for: file.url, properties: $0) }
        } ?? ScanInfo(extractionSucceeded: false)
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
    static func iso(_ exif: [CFString: Any]) -> Double? {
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
