import AppKit
import CoreImage
import XCTest
@testable import Louppe

/// Fault-injected workers reproduce navigation abandonment without relying on
/// decode speed, NSCache's eviction policy, or a particular camera format.
@MainActor
final class NeighbourMediaOwnershipTests: XCTestCase {
    func testDiskCacheWritesLeaveSourceBytesAndIdentityIntact() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("original.JPG")
        let bytes = Data("original source bytes".utf8)
        try bytes.write(to: url)
        let photo = try scannedItem(at: url)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("cache"), decoder: { _, _ in neighbourImage(width: 8) })
        let pixels = await pipeline.thumbnail(for: photo)
        XCTAssertNotNil(pixels)
        await pipeline.waitForPendingDiskWrites()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(MediaSourceRevision(photo).matchesCurrentFile())
        let cacheURL = folder.appendingPathComponent("cache").appendingPathComponent(ImagePipeline.diskFileName(for: ImagePipeline.cacheKey(for: photo)))
        XCTAssertNotNil(ImagePipeline.decodeImage(url: cacheURL, maxPixel: 320))
    }

    func testRetainedThumbnailPixelsSurviveCacheMissOnlyForMatchingRevision() throws {
        let first = item("first.JPG")
        let second = item("second.JPG")
        let pixels = NSImage(size: CGSize(width: 10, height: 10))
        var retained = ThumbnailImageState(revision: first.contentRevision, image: pixels)
        XCTAssertFalse(retained.prepare(revision: first.contentRevision, cached: nil, hasVisualPreview: true))
        XCTAssertTrue(retained.image === pixels, "task re-entry after NSCache eviction must keep displayed pixels")
        XCTAssertTrue(retained.prepare(revision: second.contentRevision, cached: nil, hasVisualPreview: true))
        XCTAssertNil(retained.image, "a new revision must not inherit the previous photo")
        retained.accept(pixels, revision: first.contentRevision)
        XCTAssertNil(retained.image, "late old-revision completion must be ignored")
        retained.accept(pixels, revision: second.contentRevision)
        XCTAssertTrue(retained.image === pixels)
        XCTAssertFalse(retained.prepare(revision: second.contentRevision, cached: nil, hasVisualPreview: false))
        XCTAssertNil(retained.image)
    }

    private func temporaryFolder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("louppe-neighbours-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func item(_ name: String) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: name, url: URL(fileURLWithPath: "/private/tmp/louppe-synthetic/\(name)"),
                                        captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: nil))
    }

    private func scannedItem(at url: URL) throws -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: url.lastPathComponent, url: url, captureDate: nil, cameraModel: nil,
                                        lensModel: nil, fileSize: 1, scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
    }
}

private func neighbourImage(width: Int, height: Int = 1) -> CGImage? {
    let bytes = Data(repeating: 127, count: width * height * 4)
    guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}
