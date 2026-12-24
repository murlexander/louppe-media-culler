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

    func testFitCacheDropsTheLongestUnused() {
        let cache = FitPreviewCache(countLimit: 3, costLimit: 384)
        for key in ["a", "b", "c"] { cache.insert(NSImage(), forKey: key, cost: 43) }
        XCTAssertNotNil(cache.image(forKey: "a"))
        let evicted = cache.insert(NSImage(), forKey: "d", cost: 43)
        XCTAssertEqual(evicted.count, 1)
        XCTAssertNil(cache.image(forKey: "b"))
        // Most wanted first, so the last one named leaves first.
        cache.markUsed(["a", "missing", "c", "d"])
        cache.insert(NSImage(), forKey: "e", cost: 43)
        XCTAssertEqual(["a", "c", "d", "e"].filter { cache.image(forKey: $0) != nil }, ["a", "c", "e"])
    }

    func testFitCacheCountsAReplacedPhotoOnce() {
        let cache = FitPreviewCache(countLimit: 8, costLimit: 384)
        cache.insert(NSImage(), forKey: "other", cost: 100)
        for _ in 0..<4 { cache.insert(NSImage(), forKey: "same", cost: 200) }
        XCTAssertNotNil(cache.image(forKey: "other"))
        cache.insert(NSImage(), forKey: "third", cost: 85)
        XCTAssertNil(cache.image(forKey: "same"), "385 is over the limit")
    }

    func testClearingTheFitCacheFreesItsBytes() {
        let cache = FitPreviewCache(countLimit: 8, costLimit: 384)
        for key in ["a", "b", "c", "d"] { cache.insert(NSImage(), forKey: key, cost: 90) }
        cache.removeAll()
        for key in ["e", "f", "g", "h"] { cache.insert(NSImage(), forKey: key, cost: 90) }
        XCTAssertEqual(["a", "e", "f", "g", "h"].filter { cache.image(forKey: $0) != nil }, ["e", "f", "g", "h"])
    }

    func testFitCacheKeepsOnlyTheLastUsedPhotoUnderMemoryPressure() {
        let cache = FitPreviewCache(countLimit: 8, costLimit: 384)
        for key in ["old", "current", "next"] { cache.insert(NSImage(), forKey: key, cost: 90) }
        cache.markUsed(["current", "next"])
        cache.keepOnlyLastUsed()
        XCTAssertEqual(["old", "current", "next"].filter { cache.image(forKey: $0) != nil }, ["current"])
        for key in ["a", "b", "c"] { cache.insert(NSImage(), forKey: key, cost: 90) }
        XCTAssertNotNil(cache.image(forKey: "current"), "the freed bytes count as free again")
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

    /// vImage spreads a call over all cores unless told not to. That took 27 ms
    /// of CPU for each photo instead of 8.
    func testSurfaceBackedFitCopiesOnTheDecodeLaneOnly() throws {
        try XCTSkipIf(ProcessInfo.processInfo.activeProcessorCount < 4)
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), width = 4096, height = 2731
        let photo = try makeImage([UInt8](repeating: 99, count: width * height * 4), width: width, height: height, bits: 8,
                                  space: sRGB, alpha: .noneSkipLast)
        // The least of several copies: other work in this process only adds.
        let elsewhere = try (0..<12).map { _ in
            let process = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID), thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = try XCTUnwrap(ImagePipeline.surfaceBacked(photo))
            let own = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - thread
            return Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - process) / Double(max(1, own)) - 1
        }.min() ?? 0
        XCTAssertLessThan(elsewhere, 0.5, "CPU on other threads, as a share of the copy's own")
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

    func testLegacyASCIIThumbnailIsReadAndPromotedInIsolatedCache() async throws {
        let folder = try makeTemporaryDirectory(named: "warm-v3")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.JPG")
        let fixedDate = Date(timeIntervalSince1970: 1_650_000_000)
        let item = try makeIdentitylessInvalidSourceItem(
            at: source,
            date: fixedDate
        )
        let cacheRoot = folder.appendingPathComponent("cache", isDirectory: true)
        let pipeline = ImagePipeline(testingDiskCacheRoot: cacheRoot)
        let legacyKey = try XCTUnwrap(
            ImagePipeline.legacyThumbnailCacheKey(for: item)
        )
        let legacyURL = cacheRoot.appendingPathComponent(
            ImagePipeline.diskFileName(for: legacyKey)
        )
        let currentURL = currentCacheURL(
            for: item,
            root: cacheRoot
        )
        try copyFixture(to: legacyURL)

        XCTAssertTrue(
            ImagePipeline.compatibilityThumbnailIsSafe(
                at: legacyURL,
                for: item
            )
        )
        let warmThumbnail = await pipeline.thumbnail(for: item)
        XCTAssertNotNil(
            warmThumbnail,
            "a validated warm thumbnail should avoid decoding invalid source bytes"
        )
        await pipeline.waitForPendingDiskWrites()

        XCTAssertTrue(isDecodableImage(at: currentURL))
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

    func testDiskPruningIsDailyAndRecoversFromClockRollback() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000_000)
        XCTAssertTrue(
            ImagePipeline.shouldPruneDiskCache(
                lastPrunedAt: nil,
                now: now
            )
        )
        XCTAssertFalse(
            ImagePipeline.shouldPruneDiskCache(
                lastPrunedAt: now.addingTimeInterval(-60),
                now: now
            )
        )
        XCTAssertTrue(
            ImagePipeline.shouldPruneDiskCache(
                lastPrunedAt: now.addingTimeInterval(-(24 * 60 * 60)),
                now: now
            )
        )
        XCTAssertTrue(
            ImagePipeline.shouldPruneDiskCache(
                lastPrunedAt: now.addingTimeInterval(60),
                now: now
            )
        )
    }

    func testFailedPruneEnumerationReportsFailure() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-cache-\(UUID().uuidString)")
        XCTAssertFalse(ImagePipeline.pruneDiskCache(at: missing))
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

    private func makeIdentitylessInvalidSourceItem(
        at url: URL,
        date: Date
    ) throws -> PhotoItem {
        try Data("invalid image bytes".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
        return PhotoItem(
            primaryFile: PhotoFile(
                id: url.lastPathComponent,
                url: url,
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                modificationDate: date,
                fileSize: 19,
                scannedIdentity: nil
            )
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
