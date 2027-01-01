import AppKit
import Compression
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// The camera preview in a JPEG XL header: Gallery's stand-in until a thumbnail or Fit arrives.
@MainActor
final class JPEGXLHeaderPreviewTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/private/tmp/louppe-jxl-header-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Reading

    func testEveryShapeAndOrientationKeepsThePhotosShapeAndCorners() throws {
        // Top left, top right, bottom left, bottom right as displayed, per Exif orientation.
        let displayed = ["RGBY", "GRYB", "YBGR", "BYRG", "RBGY", "BRYG", "YGBR", "GYRB"]
        for (width, height) in [(6000, 4000), (4000, 3000), (6000, 3375), (4000, 4000), (4000, 6000), (3000, 4000), (7728, 5152)] {
            for orientation in 1...8 {
                var file = Synthetic(width: width, height: height)
                file.orientation = orientation
                let name = "\(width) × \(height), orientation \(orientation)"
                let preview = try XCTUnwrap(read(file), name)
                let shape = Double(width) / Double(height)
                XCTAssertEqual(preview.size.width / preview.size.height, orientation >= 5 ? 1 / shape : shape, accuracy: 1e-9, name)
                XCTAssertEqual(try corners(preview), displayed[orientation - 1], name)
            }
        }
    }

    func testShowsNothingWhenTheHeaderDoesNotSettleShapeOrOrientation() throws {
        let cases: [(String, (inout Synthetic) -> Void)] = [
            ("cropped by an editor", { $0.exifWidth = 6000; $0.width = 5000 }),
            ("turned by an editor", { $0.exifOrientation = 6 }),
            ("a picture where the bars belong", { $0.preview = Synthetic.preview(width: 4000, height: 3000) }),
            ("unknown colors", { $0.colorSpace = 65535 }),
            ("no preview", { $0.preview = nil }),
            ("half a preview", { $0.preview = $0.preview!.prefix($0.preview!.count / 2) }),
            ("not a JPEG", { $0.preview = Data(repeating: 7, count: 900) }),
            ("a preview past the end", { $0.previewLength = 4_000_000_000 }),
            ("a huge preview", { $0.preview = Synthetic.preview(width: 6000, height: 4000, canvas: (5000, 3750)) }),
        ]
        XCTAssertNotNil(try read(Synthetic(width: 6000, height: 4000)))
        for (name, change) in cases {
            var file = Synthetic(width: 6000, height: 4000)
            change(&file)
            XCTAssertNil(try read(file), name)
        }
        let whole = Synthetic(width: 6000, height: 4000).data
        for data in [Data(), Data([0xff, 0x0a]), whole.dropFirst(12), Synthetic.preview(width: 4, height: 3)] {
            XCTAssertNil(try read(data))
        }
    }

    func testDamagedHeadersNeverCrash() throws {
        var random = SeededGenerator(state: 24)
        for compressed in [false, true] {
            var file = Synthetic(width: 6000, height: 4000)
            file.compressesExif = compressed
            let whole = file.data
            for _ in 0..<400 {
                var bytes = [UInt8](whole)
                // Mostly in the boxes, the codestream header and the directories.
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    bytes[Int.random(in: 0..<(Bool.random(using: &random) ? 260 : bytes.count), using: &random)] = .random(in: 0...255, using: &random)
                }
                if Bool.random(using: &random) { bytes.removeLast(Int.random(in: 0..<bytes.count, using: &random)) }
                if let image = try read(Data(bytes)) { XCTAssertGreaterThan(image.size.width * image.size.height, 0) }
            }
        }
    }

    // MARK: Helpers

    private func read(_ file: Synthetic) throws -> NSImage? { try read(file.data) }

    private func read(_ data: Data) throws -> NSImage? {
        let url = root.appendingPathComponent("header.jxl")
        try data.write(to: url)
        return JPEGXLHeaderPreview.image(url: url)
    }

    /// The colors of the four quarters, top left to bottom right.
    private func corners(_ image: NSImage) throws -> String {
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        let (right, bottom) = (bitmap.pixelsWide - 3, bitmap.pixelsHigh - 3)
        return try [(2, 2), (right, 2), (2, bottom), (right, bottom)].map { x, y in
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
            return switch (color.redComponent > 0.5, color.greenComponent > 0.4, color.blueComponent > 0.5) {
            case (true, false, false): "R"
            case (false, true, false): "G"
            case (false, false, true): "B"
            case (true, true, false): "Y"
            default: "?"
            }
        }.joined()
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ state >> 29
    }
}

/// A JPEG XL file with a real header and no image data.
private struct Synthetic {
    var width: Int, height: Int
    var orientation = 1
    var exifOrientation: Int?
    var exifWidth: Int?
    var colorSpace = 1
    var preview: Data?
    var previewLength: Int?
    var compressesExif = false, usesLongSizes = false, exifFollowsCodestream = false, splitsCodestream = false

    init(width: Int, height: Int, solid: NSColor? = nil) {
        self.width = width
        self.height = height
        preview = Self.preview(width: width, height: height, solid: solid)
    }

    var data: Data {
        var data = box("JXL ", Data([0x0d, 0x0a, 0x87, 0x0a])) + box("ftyp", Data("jxl \0\0\0\0jxl ".utf8))
        let codestream = splitsCodestream
            ? box("jxlp", Data([0, 0, 0, 0]) + codestreamHeader) + box("jxlp", Data([0x80, 0, 0, 1]) + Data(repeating: 0, count: 400))
            : box("jxlc", codestreamHeader + Data(repeating: 0, count: 400))
        let exif = compressesExif ? box("brob", Data("Exif".utf8) + Self.compressed(exifBox)) : box("Exif", exifBox)
        data += exifFollowsCodestream ? codestream + exif : exif + codestream
        return data
    }

    private func box(_ kind: String, _ content: Data) -> Data {
        usesLongSizes
            ? big(1, 4) + Data(kind.utf8) + big(content.count + 16, 8) + content
            : big(content.count + 8, 4) + Data(kind.utf8) + content
    }

    private func big(_ value: Int, _ count: Int) -> Data {
        Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    private var codestreamHeader: Data {
        var bits: [Int] = []
        func put(_ value: Int, _ count: Int) { bits += (0..<count).map { value >> $0 & 1 } }
        put(0, 1)
        put(1, 2); put(height - 1, 13); put(0, 3)
        put(1, 2); put(width - 1, 13)
        put(0, 1); put(1, 1); put(orientation - 1, 3); put(0, 16)
        return Data([0xff, 0x0a]) + Data(stride(from: 0, to: bits.count - 7, by: 8).map { start in
            UInt8((0..<8).reduce(0) { $0 | bits[start + $1] << $1 })
        })
    }

    private var exifBox: Data {
        func entry(_ tag: Int, _ type: Int, _ value: Int) -> Data {
            big(tag, 2) + big(type, 2) + big(1, 4) + (type == 3 ? big(value, 2) + big(0, 2) : big(value, 4))
        }
        let exifStart = 8 + 2 + 24 + 4, previewStart = exifStart + 2 + 36 + 4
        let pixels = previewStart + 2 + 36 + 4
        var tiff = Data("MM".utf8) + big(42, 2) + big(8, 4)
        tiff += big(2, 2) + entry(0x0112, 3, exifOrientation ?? orientation) + entry(0x8769, 4, exifStart)
        tiff += big(preview == nil ? 0 : previewStart, 4)
        tiff += big(3, 2) + entry(0xa001, 3, colorSpace) + entry(0xa002, 4, exifWidth ?? width) + entry(0xa003, 4, height) + big(0, 4)
        if let preview {
            tiff += big(3, 2) + entry(0x0103, 3, 6) + entry(0x0201, 4, pixels) + entry(0x0202, 4, previewLength ?? preview.count) + big(0, 4)
            tiff += preview
        }
        return big(0, 4) + tiff
    }

    private static func compressed(_ data: Data) -> Data {
        var output = Data(count: data.count + 1024)
        let capacity = output.count
        let count = output.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_BROTLI)
            }
        }
        return output.prefix(count)
    }

    /// As a camera stores it: the photo fitted into 4:3 between black bars,
    /// with red, green, blue and yellow quarters or one color.
    static func preview(width: Int, height: Int, solid: NSColor? = nil, canvas: (Int, Int) = (160, 120)) -> Data {
        let context = context(canvas.0, canvas.1)
        let scale = min(Double(canvas.0) / Double(width), Double(canvas.1) / Double(height))
        let photo = CGRect(x: 0, y: 0, width: canvas.0, height: canvas.1)
            .insetBy(dx: (Double(canvas.0) - Double(width) * scale) / 2, dy: (Double(canvas.1) - Double(height) * scale) / 2)
        for (x, y, color) in [(0.0, 1.0, NSColor.red), (1, 1, .green), (0, 0, .blue), (1, 0, .yellow)] {
            context.setFillColor(rgb(solid ?? color))
            context.fill(CGRect(x: photo.minX + x * photo.width / 2, y: photo.minY + y * photo.height / 2,
                                width: photo.width / 2, height: photo.height / 2))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private static func rgb(_ color: NSColor) -> CGColor { color.usingColorSpace(.sRGB)!.cgColor }

    private static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }
}
