import Foundation
import ImageIO
import XCTest
@testable import Louppe

final class ImagePipelineCacheTests: XCTestCase {
    func testContentRevisionDistinguishesSamePathSameMtimeIdentity() throws {
        let folder = try makeTemporaryDirectory(named: "identity")
        defer { try? FileManager.default.removeItem(at: folder) }
        let firstPhysical = folder.appendingPathComponent("first.bin")
        let secondPhysical = folder.appendingPathComponent("second.bin")
        try Data("first".utf8).write(to: firstPhysical)
        try Data("other".utf8).write(to: secondPhysical)
        let firstIdentity = try FileOperationJournal.captureIdentity(
            at: firstPhysical
        )
        let secondIdentity = try FileOperationJournal.captureIdentity(
            at: secondPhysical
        )
        let logicalURL = folder.appendingPathComponent("SAME.JPG")
        let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
        let first = makeItem(
            at: logicalURL,
            modificationDate: modificationDate,
            fileSize: 5,
            scannedIdentity: firstIdentity
        )
        let replacement = makeItem(
            at: logicalURL,
            modificationDate: modificationDate,
            fileSize: 5,
            scannedIdentity: secondIdentity
        )

        XCTAssertEqual(first.id, replacement.id)
        XCTAssertEqual(
            first.primaryModificationDate,
            replacement.primaryModificationDate
        )
        XCTAssertNotEqual(first.contentRevision, replacement.contentRevision)
        XCTAssertNotEqual(
            ImagePipeline.cacheKey(for: first),
            ImagePipeline.cacheKey(for: replacement)
        )
    }

    /// Videos the scan couldn't read may hang the frame reader for 15 s each.
    /// They must not hold the lane that fills Grid with photos.
    func testHungUnreadVideosLeaveThePhotoThumbnailLaneFree() async throws {
        let folder = try makeTemporaryDirectory(named: "unread-video")
        defer { try? FileManager.default.removeItem(at: folder) }
        let hang = DispatchSemaphore(value: 0)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("cache"), decoder: { url, _ in
            guard url.pathExtension == "mov" else {
                return CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
            }
            _ = hang.wait(timeout: .now() + 15)
            return nil
        })
        func item(_ name: String, _ kind: MediaKind) throws -> PhotoItem {
            let url = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return PhotoItem(primaryFile: PhotoFile(id: url.path, url: url, captureDate: nil, cameraModel: nil,
                lensModel: nil, mediaKind: kind, videoIsPlayable: kind == .video, fileSize: Int64(name.utf8.count)),
                pairedFile: nil)
        }
        let videos = try (0..<ImagePipeline.thumbnailLaneWidth).map { try item("\($0).mov", .video) }
        let requests = videos.map { video in Task { _ = await pipeline.thumbnail(for: video) } }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        let photo = await pipeline.thumbnail(for: try item("photo.jpg", .photo))
        XCTAssertNotNil(photo)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        for _ in videos { hang.signal() }
        for request in requests { await request.value }
    }

    /// Every value in every channel, in the layouts ImageIO hands back.
    func testSurfaceBackedFitKeepsPixelsAndColorSpace() throws {
        let width = 256, height = 48
        for name in [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998] {
            let space = try XCTUnwrap(CGColorSpace(name: name))
            let layouts = [CGImageAlphaInfo.noneSkipFirst, .noneSkipLast, .premultipliedLast, .premultipliedFirst, .last, .first]
                .flatMap { alpha in [CGBitmapInfo.byteOrderDefault, .byteOrder32Big, .byteOrder32Little].map { (alpha, $0) } }
            for (alpha, order) in layouts {
                let alphaLeads = [.noneSkipFirst, .premultipliedFirst, .first].contains(alpha)
                let alphaByte = alphaLeads == (order == .byteOrder32Little) ? 3 : 0
                let bytes = (0..<width * height * 4).map { offset -> UInt8 in
                    let x = offset / 4 % width, y = offset / 4 / width, channel = offset % 4
                    // A skipped byte can hold anything; it must not show.
                    if channel == alphaByte {
                        return [.noneSkipFirst, .noneSkipLast].contains(alpha) ? 7 : 255
                    }
                    return UInt8(truncatingIfNeeded: x + y * (channel + 5))
                }
                let image = try makeImage(bytes, width: width, height: height, bits: 8, space: space, alpha: alpha, order: order)
                let backed = try XCTUnwrap(ImagePipeline.surfaceBacked(image))
                XCTAssertEqual(backed.colorSpace, space)
                XCTAssertEqual(try rgba(backed, space: space), try rgba(image, space: space), "\(alpha) \(order)")
            }
        }
    }

    /// A decode array changes what the bytes mean, so they can't be copied as they are.
    func testSurfaceBackedFitAppliesTheDecodeArray() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bytes = (0..<16 * 16 * 4).map { UInt8(truncatingIfNeeded: $0 % 4 == 3 ? 255 : $0) }
        let plain = try makeImage(bytes, width: 16, height: 16, bits: 8, space: sRGB, alpha: .noneSkipLast)
        let inverted = try makeImage(bytes, width: 16, height: 16, bits: 8, space: sRGB, alpha: .noneSkipLast,
                                     decode: [1, 0, 1, 0, 1, 0])
        let expected = try rgba(inverted, space: sRGB)
        XCTAssertNotEqual(expected, try rgba(plain, space: sRGB))
        XCTAssertEqual(try rgba(try XCTUnwrap(ImagePipeline.surfaceBacked(inverted)), space: sRGB), expected)
    }

    /// The pipeline has to hand out the surface: without it nothing looks
    /// wrong, and the first show stalls the main thread again.
    func testFullImageIsSurfaceBacked() async throws {
        let folder = try makeTemporaryDirectory(named: "surface-fit")
        defer { try? FileManager.default.removeItem(at: folder) }
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let decoded = try makeImage([UInt8](repeating: 255, count: 8 * 8 * 4), width: 8, height: 8, bits: 8,
                                    space: sRGB, alpha: .noneSkipLast)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("cache"),
                                     decoder: { _, _ in decoded })
        let url = folder.appendingPathComponent("photo.jpg")
        try Data("photo".utf8).write(to: url)
        let item = PhotoItem(primaryFile: PhotoFile(id: url.path, url: url, captureDate: nil, cameraModel: nil,
            lensModel: nil, mediaKind: .photo, videoIsPlayable: false, fileSize: 5), pairedFile: nil)
        let shown = await pipeline.fullImage(for: item)
        let image = try XCTUnwrap(shown?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        // The stub is RGBA; only the surface path returns BGRA.
        XCTAssertEqual(decoded.bitmapInfo.intersection(.byteOrderMask), [])
        XCTAssertEqual(image.bitmapInfo.intersection(.byteOrderMask), .byteOrder32Little)
    }

    func testSurfaceBackedFitDeclinesWhatItCannotKeepExactly() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var see = [UInt8](repeating: 255, count: 4 * 4 * 4)
        see[4 * 15 + 3] = 254
        XCTAssertNil(ImagePipeline.surfaceBacked(try makeImage(see, width: 4, height: 4, bits: 8, space: sRGB, alpha: .last)))
        XCTAssertNil(ImagePipeline.surfaceBacked(try makeImage(
            [UInt8](repeating: 255, count: 4 * 4 * 8), width: 4, height: 4, bits: 16, space: sRGB, alpha: .noneSkipLast)))
        XCTAssertNil(ImagePipeline.surfaceBacked(try makeImage(
            [UInt8](repeating: 9, count: 16), width: 4, height: 4, bits: 8, space: CGColorSpaceCreateDeviceGray(), alpha: .none)))
    }

    /// Both decodes turn the photo themselves: a Nikon RAW's JPEG doesn't say how it is turned, and the GPU only shrinks.
    func testTilesOfNikonRAWsAndShrunkFitsAreTheRightWayUp() throws {
        let folder = try makeTemporaryDirectory(named: "turned")
        defer { try? FileManager.default.removeItem(at: folder) }
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        // Red at the top left, the rest gray.
        func jpeg(_ width: Int, turn: Int = 1) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: width * 2 / 3, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: width))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: width / 3, width: width / 2, height: width / 3))
            let data = NSMutableData()
            let file = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: turn] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(file))
            return data as Data
        }
        func number(_ value: Int, _ width: Int) -> Data { Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        func list(_ tags: [(Int, Int)]) -> Data {
            var data = number(tags.count, 2)
            for (tag, value) in tags {
                data += number(tag, 2) + number(4, 2)
                data += number(tag == 0x14a ? 3 : 1, 4) + number(value, 4)
            }
            return data + number(0, 4)
        }
        let small = try jpeg(480), large = try jpeg(1200)
        func nikon(turn: Int) -> Data {
            let start = Data("II*\0".utf8) + number(8, 4)
            let notes = Data("Nikon\0".utf8) + number(0x1102, 4) + start + list([(0x1e, 1)])
            // Where each part starts: 8, 50, 62, 80, 116, 158, 188, 218.
            let parts: [Data] = [
                start, list([(0x112, turn), (0x14a, 50), (0x8769, 62)]), number(158, 4) + number(116, 4) + number(188, 4),
                list([(0x927c, 80)]), notes, list([(0xfe, 0), (0x100, 1200), (0x101, 800)]),
                list([(0x201, 218 + small.count), (0x202, large.count)]), list([(0x201, 218), (0x202, small.count)]), small, large
            ]
            return Data(parts.joined())
        }
        let photo = folder.appendingPathComponent("photo.jpg"), raw = folder.appendingPathComponent("photo.nef")
        for (turn, red) in [(1, "top left"), (3, "bottom right"), (6, "top right"), (8, "bottom left")] {
            try jpeg(4800, turn: turn).write(to: photo)
            try nikon(turn: turn).write(to: raw)
            for (image, long) in [(ImagePipeline.decodeFitImage(url: photo, sizing: .bounded), 4096), (ImagePipeline.decodeImage(url: raw, maxPixel: 320), 320)] {
                let image = try XCTUnwrap(image), pixels = try rgba(image, space: sRGB)
                XCTAssertEqual(turn < 5 ? image.width : image.height, long)
                let corners = ["top left": (1, 1), "top right": (3, 1), "bottom left": (1, 3), "bottom right": (3, 3)].filter { _, place in
                    let offset = (image.height * place.1 / 4 * image.width + image.width * place.0 / 4) * 4
                    return pixels[offset] > 200 && pixels[offset + 1] < 60
                }
                XCTAssertEqual(Array(corners.keys), [red], "turn \(turn), \(long) pixels")
            }
        }
    }

    /// The Mac's JPEG decoder paints gray, RGB-coded and CMYK files in wrong colors and reports no error.
    func testEveryKindOfJPEGKeepsItsColors() throws {
        let folder = try makeTemporaryDirectory(named: "jpeg-kinds")
        defer { try? FileManager.default.removeItem(at: folder) }
        JPEGDecoder.prepare()
        let width = 641, height = 427
        func jpeg(_ space: CGColorSpace, _ alpha: CGImageAlphaInfo, _ colors: [[CGFloat]], properties: [CFString: Any] = [:]) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: space, bitmapInfo: alpha.rawValue))
            for (index, color) in colors.enumerated() {
                context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: color)))
                context.fill(CGRect(x: index * width / colors.count, y: 0, width: width, height: height))
            }
            let data = NSMutableData()
            let file = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(file))
            return data as Data
        }
        let colors: [[CGFloat]] = [[1, 0, 0, 1], [0.1, 0.6, 0.2, 1], [0.2, 0.3, 0.9, 1], [0.9, 0.8, 0.1, 1], [0.5, 0.5, 0.5, 1]]
        func rgb(_ name: CFString, turn: Int = 1, isProgressive: Bool = false) throws -> Data {
            try jpeg(try XCTUnwrap(CGColorSpace(name: name)), .noneSkipLast, colors, properties: [
                kCGImagePropertyOrientation: turn, kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: isProgressive]])
        }
        // ImageIO writes no RGB-coded file. The same file with other names for its three parts, or Adobe's mark, is one.
        let plain = try rgb(CGColorSpace.sRGB)
        let coding = try XCTUnwrap(plain.range(of: Data([0xff, 0xc0, 0, 17]))).upperBound, scan = try XCTUnwrap(plain.range(of: Data([0xff, 0xda, 0, 12]))).upperBound
        var start = 2
        if plain[2...3].elementsEqual([0xff, 0xe0]) { start += 2 + (Int(plain[4]) << 8 | Int(plain[5])) }
        var named = plain
        for (part, name) in "RGB".utf8.enumerated() {
            named[coding + 6 + part * 3] = name
            named[scan + 1 + part * 2] = name
        }
        let adobe = Data([0xff, 0xd8, 0xff, 0xee, 0, 14] + Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, 0])
        let files = [
            "plain": plain, "wide": try rgb(CGColorSpace.displayP3), "turned": try rgb(CGColorSpace.adobeRGB1998, turn: 6),
            "mirrored": try rgb(CGColorSpace.sRGB, turn: 5), "progressive": try rgb(CGColorSpace.sRGB, isProgressive: true),
            // At this quality ImageIO writes 4:4:4, and each column has its own color.
            "full color": try jpeg(try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), .noneSkipLast, (0..<width).map { colors[$0 % 2] },
                                   properties: [kCGImageDestinationLossyCompressionQuality: 1]),
            "gray": try jpeg(CGColorSpaceCreateDeviceGray(), .none, [[0.1, 1], [0.5, 1], [0.9, 1]]),
            "cmyk": try jpeg(CGColorSpaceCreateDeviceCMYK(), .none, [[1, 0, 0, 0, 1], [0, 1, 0, 0, 1], [0, 0, 1, 0, 1]]),
            "named RGB": Data([0xff, 0xd8]) + named.dropFirst(start), "Adobe RGB-coded": adobe + plain.dropFirst(start)
        ]
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        for (name, data) in files {
            let url = folder.appendingPathComponent("photo.jpg")
            try data.write(to: url)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let expected = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096] as CFDictionary), name)
            let photo = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .bounded), name)
            XCTAssertEqual([photo.width, photo.height], [expected.width, expected.height], name)
            XCTAssertEqual(photo.colorSpace, expected.colorSpace, name)
            let difference = zip(try rgba(photo, space: sRGB), try rgba(expected, space: sRGB)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            XCTAssertLessThan(Double(difference) / Double(photo.width * photo.height * 4), 2, name)
        }
    }

    private func makeImage(_ bytes: [UInt8], width: Int, height: Int, bits: Int, space: CGColorSpace,
                           alpha: CGImageAlphaInfo, order: CGBitmapInfo = [], decode: [CGFloat]? = nil) throws -> CGImage {
        let pixel = bytes.count / (width * height)
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: bits, bitsPerPixel: pixel * 8, bytesPerRow: width * pixel,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | order.rawValue),
            provider: try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)),
            decode: decode, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func rgba(_ image: CGImage, space: CGColorSpace) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes {
            let context = try XCTUnwrap(CGContext(
                data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    func testValidSourceAtomicallyHealsCorruptCurrentEntry() async throws {
        let folder = try makeTemporaryDirectory(named: "corrupt-current")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.JPG")
        try copyFixture(to: source)
        let values = try source.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        )
        let item = PhotoItem(
            id: source.lastPathComponent,
            primaryURL: source,
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            primaryModificationDate: values.contentModificationDate,
            fileSize: Int64(values.fileSize ?? 0)
        )
        let cacheRoot = folder.appendingPathComponent("cache", isDirectory: true)
        let pipeline = ImagePipeline(testingDiskCacheRoot: cacheRoot)
        let currentURL = currentCacheURL(for: item, root: cacheRoot)
        try FileManager.default.createDirectory(
            at: cacheRoot,
            withIntermediateDirectories: true
        )
        try Data("not an image".utf8).write(to: currentURL)
        XCTAssertFalse(isDecodableImage(at: currentURL))

        let recoveredThumbnail = await pipeline.thumbnail(for: item)
        XCTAssertNotNil(recoveredThumbnail)
        await pipeline.waitForPendingDiskWrites()

        XCTAssertTrue(
            isDecodableImage(at: currentURL),
            "a fresh source decode must replace, not preserve, a corrupt current entry"
        )
    }

    func testCompatibilityCachesOlderThanReplacementIdentityAreRejected() async throws {
        let folder = try makeTemporaryDirectory(named: "replacement")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.JPG")
        let fixedDate = Date(timeIntervalSince1970: 1_650_000_000)
        let cacheRoot = folder.appendingPathComponent("cache", isDirectory: true)
        let pipeline = ImagePipeline(testingDiskCacheRoot: cacheRoot)

        let initialItem = try makeInvalidSourceItem(
            at: source,
            date: fixedDate
        )
        let v4URL = cacheRoot.appendingPathComponent(
            ImagePipeline.diskFileName(
                for: ImagePipeline.previousThumbnailCacheKey(
                    for: initialItem
                )
            )
        )
        let v3URL = cacheRoot.appendingPathComponent(
            ImagePipeline.diskFileName(
                for: try XCTUnwrap(
                    ImagePipeline.legacyThumbnailCacheKey(for: initialItem)
                )
            )
        )
        try copyFixture(to: v4URL)
        try copyFixture(to: v3URL)
        try await Task.sleep(for: .milliseconds(20))

        try FileManager.default.removeItem(at: source)
        let replacement = try makeInvalidSourceItem(
            at: source,
            date: fixedDate
        )
        XCTAssertEqual(
            ImagePipeline.previousThumbnailCacheKey(for: initialItem),
            ImagePipeline.previousThumbnailCacheKey(for: replacement)
        )
        XCTAssertFalse(
            ImagePipeline.compatibilityThumbnailIsSafe(
                at: v4URL,
                for: replacement
            )
        )
        XCTAssertFalse(
            ImagePipeline.compatibilityThumbnailIsSafe(
                at: v3URL,
                for: replacement
            )
        )

        let rejectedThumbnail = await pipeline.thumbnail(for: replacement)
        XCTAssertNil(
            rejectedThumbnail,
            "a replacement with invalid bytes must not display either older cache generation"
        )
    }

    func testIdentityBoundItemRejectsEvenFutureDatedCompatibilityCache() throws {
        let folder = try makeTemporaryDirectory(named: "identity-bound-legacy")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.JPG")
        try Data("current bytes".utf8).write(to: source)
        let identity = try FileOperationJournal.captureIdentity(at: source)
        let values = try source.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        )
        let item = makeItem(
            at: source,
            modificationDate: try XCTUnwrap(values.contentModificationDate),
            fileSize: Int64(values.fileSize ?? 0),
            scannedIdentity: identity
        )
        let cacheURL = folder.appendingPathComponent("old-v4.jpg")
        try copyFixture(to: cacheURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(24 * 60 * 60)],
            ofItemAtPath: cacheURL.path
        )

        XCTAssertFalse(
            ImagePipeline.compatibilityThumbnailIsSafe(
                at: cacheURL,
                for: item
            ),
            "an identity-less cache cannot be proven to belong to a scanned inode"
        )
    }

    func testLegacyFallbackRefusesUnicodePathAmbiguity() {
        let item = PhotoItem(
            id: "café.JPG",
            primaryURL: URL(fileURLWithPath: "/private/tmp/café.JPG"),
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: 1
        )

        XCTAssertNil(ImagePipeline.legacyThumbnailCacheKey(for: item))
    }

    private func makeTemporaryDirectory(named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-cache-\(name)-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        return folder
    }

    private func makeInvalidSourceItem(
        at url: URL,
        date: Date
    ) throws -> PhotoItem {
        try Data("invalid image bytes".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
        return PhotoItem(
            id: url.lastPathComponent,
            primaryURL: url,
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            primaryModificationDate: date,
            fileSize: 19
        )
    }

    private func makeItem(
        at url: URL,
        modificationDate: Date,
        fileSize: Int64,
        scannedIdentity: FileOperationJournal.FileIdentity
    ) -> PhotoItem {
        PhotoItem(
            primaryFile: PhotoFile(
                id: url.lastPathComponent,
                url: url,
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                modificationDate: modificationDate,
                fileSize: fileSize,
                scannedIdentity: scannedIdentity
            )
        )
    }

    private func copyFixture(to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(at: fixtureURL, to: destination)
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: destination.path
        )
    }

    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Packaging/AppIcon/AppIcon.iconset/icon_128x128.png"
            )
    }

    private func currentCacheURL(for item: PhotoItem, root: URL) -> URL {
        root.appendingPathComponent(
            ImagePipeline.diskFileName(
                for: ImagePipeline.cacheKey(for: item)
            )
        )
    }

    private func isDecodableImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
