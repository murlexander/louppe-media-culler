import XCTest
@testable import Louppe

final class MovieCameraDetailsTests: XCTestCase {
    /// A header like a Fujifilm camera's, made here. The reader opens every video
    /// in a folder, so a damaged one must never stop the scan.
    func testDamagedMovieHeadersGiveNothingAndNeverCrash() throws {
        func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        func box(_ type: String, _ body: [UInt8]) -> [UInt8] { little(body.count + 8, 4).reversed() + Array(type.utf8) + body }
        // Values longer than four bytes follow their directory.
        func directory(at start: Int, _ entries: [(tag: Int, type: Int, count: Int, value: [UInt8])]) -> [UInt8] {
            var table = little(entries.count, 2), values: [UInt8] = []
            for entry in entries {
                table += little(entry.tag, 2) + little(entry.type, 2) + little(entry.count, 4)
                if entry.value.count <= 4 {
                    table += entry.value + [UInt8](repeating: 0, count: 4 - entry.value.count)
                } else {
                    table += little(start + 6 + entries.count * 12 + values.count, 4)
                    values += entry.value
                }
            }
            return table + [0, 0, 0, 0] + values
        }
        func fraction(_ top: Int, _ bottom: Int) -> [UInt8] { little(top, 4) + little(bottom, 4) }
        let note = Array("FUJIFILM".utf8) + little(12, 4) + directory(at: 12, [
            (0x1002, 3, 1, little(0, 2)), (0x1401, 3, 1, little(0x600, 2)), (0x3803, 4, 1, little(0x30, 4)),
        ])
        let first = directory(at: 0, [(0x0110, 2, 6, Array("X-T50\0".utf8)), (0x8769, 4, 1, little(36, 4))])
        XCTAssertEqual(first.count, 36)
        let exif = first + directory(at: 36, [
            (0x829A, 5, 1, fraction(1, 50)), (0x829D, 5, 1, fraction(1_100, 100)), (0x8827, 3, 1, little(125, 2)),
            (0x9204, 10, 1, fraction(-1, 3)), (0x927C, 7, note.count, note),
            (0xA432, 5, 4, fraction(23, 1) + fraction(23, 1) + fraction(2, 1) + fraction(2, 1)),
        ])
        let movie = box("ftyp", Array("qt  \0\0\0\0qt  ".utf8))
            + box("moov", box("udta", box("MVTG", [UInt8](repeating: 0, count: 16) + exif)))

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).MOV")
        defer { try? FileManager.default.removeItem(at: url) }
        func read(_ bytes: [UInt8]) throws -> MovieCameraDetails? {
            try Data(bytes).write(to: url)
            return try MovieCameraDetailsReader.read(from: url)
        }
        XCTAssertEqual(try read(movie), MovieCameraDetails(
            cameraModel: "X-T50", lensModel: "23mm f/2", aperture: 11, shutterSpeed: 1 / 50, iso: 125, focalLength: 23,
            exposureCompensation: MediaNumeric.exposureCompensation(-1 / 3), isWhiteBalanceAutomatic: true,
            filmSimulation: .classicChrome, pictureProfile: "F-Log2"
        ))
        XCTAssertThrowsError(try MovieCameraDetailsReader.read(from: url, isCancelled: { true }))
        for length in 0..<movie.count { XCTAssertNil(try read(Array(movie.prefix(length))), "cut at \(length)") }
        // Every length and offset in turn points far outside, or nowhere.
        for position in 0...(movie.count - 4) {
            for value: UInt8 in [0xFF, 0x7F, 0] {
                var damaged = movie
                damaged.replaceSubrange(position..<(position + 4), with: [value, value, value, value])
                _ = try read(damaged)
            }
        }
    }
}
