import Foundation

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
    private static func find(_ type: String, in range: Range<UInt64>, bytes: (Range<UInt64>) -> [UInt8]) -> Range<UInt64>? {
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

    private static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }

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
