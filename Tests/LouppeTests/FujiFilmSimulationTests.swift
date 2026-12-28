import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

final class FujiFilmSimulationTests: XCTestCase {
    func testColorModesAndEveryMonochromeVariant() {
        let colors: [(UInt16, FujiFilmSimulation)] = [
            (0, .provia), (0x120, .astia), (0x200, .velvia),
            (0x500, .proNegStd), (0x501, .proNegHi), (0x600, .classicChrome),
            (0x700, .eterna), (0x800, .classicNegative), (0x900, .eternaBleachBypass),
            (0xa00, .nostalgicNeg), (0xb00, .realaACE)
        ]
        for (code, expected) in colors {
            XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note(film: code)), expected)
        }
        let monochromes: [(UInt16, FujiFilmSimulation)] = [
            (0x300, .monochrome), (0x301, .monochromeRed), (0x302, .monochromeYellow),
            (0x303, .monochromeGreen), (0x310, .sepia), (0x500, .acros),
            (0x501, .acrosRed), (0x502, .acrosYellow), (0x503, .acrosGreen)
        ]
        for (code, expected) in monochromes {
            // Real X-T5 evidence also has Acros in Saturation without FilmMode.
            XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note(saturation: code)), expected)
            XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note(film: 0, saturation: code)), expected)
        }
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note(film: 0xffff)), .unknown)
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note(film: 0, saturation: 0x504)), .unknown)
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(FujiJPEGFixture.note()), .notRecorded)
    }

    func testMalformedMakerNotesAndTIFFOffsetsAreBounded() {
        let valid = FujiJPEGFixture.note(film: 0x600)
        for length in 0..<valid.count - 4 {
            XCTAssertNotEqual(FujiFilmSimulationReader.makerNote(Data(valid.prefix(length))), .classicChrome)
        }
        var offset = valid
        offset.replaceSubrange(8..<12, with: [255, 255, 255, 255])
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(offset), .unknown)
        var count = valid
        count.replaceSubrange(12..<14, with: [255, 255])
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(count), .unknown)
        var wrongType = valid
        wrongType.replaceSubrange(16..<18, with: [4, 0])
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(wrongType), .unknown)
        var wrongCount = valid
        wrongCount.replaceSubrange(18..<22, with: [255, 255, 255, 255])
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(wrongCount), .unknown)
        XCTAssertEqual(FujiFilmSimulationReader.makerNote(
            FujiJPEGFixture.note(entries: [(0x1401, 0), (0x1401, 0x600)])), .unknown)
        for little in [true, false] {
            let tiff = FujiJPEGFixture.tiff(note: valid, little: little)
            XCTAssertEqual(FujiFilmSimulationReader.exifTIFF(tiff), .classicChrome)
            for length in 0..<tiff.count - 4 {
                XCTAssertNotEqual(FujiFilmSimulationReader.exifTIFF(Data(tiff.prefix(length))), .classicChrome)
            }
            var invalid = tiff
            invalid.replaceSubrange(4..<8, with: [255, 255, 255, 255])
            XCTAssertNil(FujiFilmSimulationReader.exifTIFF(invalid))
        }
        XCTAssertNil(FujiFilmSimulationReader.makerNote(Data("NOTFUJIF".utf8)))
        XCTAssertNil(FujiFilmSimulationReader.exifTIFF(Data(repeating: 0, count: 1_048_577)))
    }

    func testSamePathReplacementCannotRelabelOldInfoOrLazyJPEG() throws {
        let root = try FujiJPEGFixture.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("capture.JPG")
        try FujiJPEGFixture.jpeg(note: FujiJPEGFixture.note(film: 0x600)).write(to: url)
        let old = try XCTUnwrap(FolderScanner.scan(root, progress: { _ in }).first)
        let replacement = root.appendingPathComponent("new.JPG")
        try FujiJPEGFixture.jpeg(note: FujiJPEGFixture.note(saturation: 0x500)).write(to: replacement)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: replacement, to: url)
        XCTAssertEqual(old.filmSimulation, .classicChrome)
        XCTAssertEqual(MetadataExtractor.fields(for: old).last?.label, "File changed")
        let new = try XCTUnwrap(FolderScanner.scan(root, progress: { _ in }).first)
        XCTAssertEqual(new.filmSimulation, .acros)
        XCTAssertNotEqual(new.contentRevision, old.contentRevision)

        let raw = root.appendingPathComponent("capture.RAF")
        try Data("unsupported fixture".utf8).write(to: raw)
        let pair = try FolderScanner.scan(root, pairingMode: .together, progress: { _ in })
        try FileManager.default.removeItem(at: url)
        try FujiJPEGFixture.jpeg(note: FujiJPEGFixture.note(film: 0x200)).write(to: url)
        XCTAssertThrowsError(try FolderScanner.projectPairingMode(.separate, from: pair, root: root))
        XCTAssertNil(pair.first?.pairedFile?.filmSimulation)
    }
}

/// Tiny disposable JPEGs with real EXIF IFD structure and Fuji MakerNotes.
/// Pixel bytes are generated locally; no personal photograph is a test asset.
private enum FujiJPEGFixture {
    static func folder() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("LouppeFuji-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func note(film: UInt16? = nil, saturation: UInt16? = nil) -> Data {
        var entries: [(UInt16, UInt16)] = []
        if let saturation { entries.append((0x1003, saturation)) }
        if let film { entries.append((0x1401, film)) }
        return note(entries: entries)
    }

    static func raf(jpeg: Data) -> Data {
        var raf = Data(repeating: 0, count: 160)
        let signature = Array("FUJIFILMCCD-RAW".utf8)
        raf.replaceSubrange(0..<signature.count, with: signature)
        raf.replaceSubrange(84..<88, with: [0, 0, 0, 160])
        let length = UInt32(jpeg.count).bigEndian
        withUnsafeBytes(of: length) { raf.replaceSubrange(88..<92, with: $0) }
        raf.append(jpeg)
        return raf
    }

    static func note(entries: [(UInt16, UInt16)]) -> Data {
        var bytes = Array("FUJIFILM".utf8)
        bytes += number(12, size: 4, little: true)
        bytes += number(entries.count, size: 2, little: true)
        for (tag, value) in entries {
            bytes += number(Int(tag), size: 2, little: true)
            bytes += number(3, size: 2, little: true)
            bytes += number(1, size: 4, little: true)
            bytes += number(Int(value), size: 2, little: true) + [0, 0]
        }
        bytes += [0, 0, 0, 0]
        return Data(bytes)
    }

    static func tiff(note: Data, little: Bool) -> Data {
        let make = Array("FUJIFILM\0".utf8)
        let model = Array("X-T4\0".utf8)
        let makeOffset = 50
        let modelOffset = makeOffset + make.count
        let exifOffset = modelOffset + model.count
        let noteOffset = exifOffset + 18
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) -> [UInt8] {
            number(tag, size: 2, little: little) + number(type, size: 2, little: little)
                + number(count, size: 4, little: little) + number(value, size: 4, little: little)
        }
        var bytes: [UInt8] = little ? [0x49, 0x49] : [0x4d, 0x4d]
        bytes += number(42, size: 2, little: little) + number(8, size: 4, little: little)
        bytes += number(3, size: 2, little: little)
        bytes += entry(0x010f, 2, make.count, makeOffset)
        bytes += entry(0x0110, 2, model.count, modelOffset)
        bytes += entry(0x8769, 4, 1, exifOffset)
        bytes += [0, 0, 0, 0] + make + model
        bytes += number(1, size: 2, little: little)
        bytes += entry(0x927c, 7, note.count, noteOffset)
        bytes += [0, 0, 0, 0]
        bytes += note
        return Data(bytes)
    }

    static func jpeg(note: Data, little: Bool = true) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8,
            bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let pixels = data as Data
        let segment = Data([0x45, 0x78, 0x69, 0x66, 0, 0]) + tiff(note: note, little: little)
        return Data([0xff, 0xd8, 0xff, 0xe1])
            + Data(number(segment.count + 2, size: 2, little: false))
            + segment + pixels.dropFirst(2)
    }

    private static func number(_ value: Int, size: Int, little: Bool) -> [UInt8] {
        (0..<size).map { index in
            UInt8(truncatingIfNeeded: value >> ((little ? index : size - 1 - index) * 8))
        }
    }
}
