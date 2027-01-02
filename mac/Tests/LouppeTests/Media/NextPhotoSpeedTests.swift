import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import SwiftUI
@testable import Louppe

/// Memory limits of decoded photos, and the zoom readout of a replaced file.
@MainActor
final class NextPhotoSpeedTests: XCTestCase {
    func testHeaderPixelSizeRejectsFileReplacedAfterScan() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("replaced.jpg")
        try writeJPEG(to: url, width: 300, height: 200, orientation: 1)
        let photo = try scannedItem(at: url)
        let replacement = folder.appendingPathComponent("new.jpg")
        try writeJPEG(to: replacement, width: 600, height: 200, orientation: 1)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        let pipeline = HighResolutionImagePipeline(testingSourceConcurrency: 1) { _, _, _ in nil }
        let size = await pipeline.pixelSize(for: photo)
        XCTAssertNil(size)
    }

    /// Four decoded photos are kept whatever their size, a fifth only while
    /// all of them fit in the limit.
    func testLargePhotosKeepFourRecipes() async throws {
        let share = HighResolutionImagePipeline.fifthDecodedByteLimit / 5
        for type in ["jxl", "TIF", "HEIC", "JPG"] {
            // The size of each photo, and of the farthest one, which only its recipe tells.
            for (bytes, farthest, builds) in [(share, share, 5), (share + 1, share + 1, 4), (share, share + 1, 5)] {
                let pipeline = HighResolutionImagePipeline(
                    testingSourceConcurrency: 1, foregroundWork: ForegroundWorkCoordinator(quietInterval: .zero)
                ) { revision, key, decoder in
                    ZoomImageSource(key: key, image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                    pixelSize: CGSize(width: 1, height: 1), sourceRevision: revision, decoder: decoder,
                                    decodedByteCount: revision.url.lastPathComponent == "p13.\(type)" ? farthest : bytes)
                }
                let photos = (0..<20).map { index in
                    PhotoItem(primaryFile: PhotoFile(
                        id: "p\(index)", url: URL(fileURLWithPath: "/private/tmp/louppe-next-photo-synthetic/p\(index).\(type)"),
                        captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: nil))
                }
                let what = "\(type), \(bytes), \(farthest)"
                _ = await pipeline.source(for: photos[10])
                let neighbours = NeighbourPrefetch.actualSizeOffsets(direction: 1).map { photos[10 + $0] }
                // The window restarts on every mark, zoom and filter change.
                for _ in 0..<3 {
                    await pipeline.prefetchSources(items: neighbours, around: photos[10], decoder: .appleDefault).value
                }
                for position in 9...12 {
                    XCTAssertTrue(pipeline.sourceIsCachedForTesting(for: photos[position]), "p\(position), \(what)")
                }
                XCTAssertEqual(pipeline.sourceIsCachedForTesting(for: photos[13]), bytes == share && farthest == share, what)
                XCTAssertEqual(pipeline.recipeBuildsForTesting, builds, "a photo that can't be kept isn't decoded again, \(what)")
            }
        }
    }

    func testClosingTheFolderFreesItsDecodedPhotos() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "louppe-next-photo-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = folder.appendingPathComponent("photo.jpg")
        try writeJPEG(to: url, width: 300, height: 200, orientation: 1)
        let photo = try scannedItem(at: url)
        let store = SessionStore(reviewDefaults: defaults)
        store.items = [photo]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        let preview = await ImagePipeline.shared.fullImage(for: photo)
        let source = await HighResolutionImagePipeline.shared.source(for: photo)
        XCTAssertNotNil(preview)
        XCTAssertNotNil(source)
        XCTAssertTrue(HighResolutionImagePipeline.shared.sourceIsCachedForTesting(for: photo))
        store.closeSession()
        for _ in 0..<4_000 {
            if case .welcome = store.phase { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        guard case .welcome = store.phase else { return XCTFail("the folder did not close") }
        XCTAssertNil(ImagePipeline.shared.cachedFullImage(for: photo))
        XCTAssertFalse(HighResolutionImagePipeline.shared.sourceIsCachedForTesting(for: photo))
    }

    private func scannedItem(at url: URL) throws -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: url.lastPathComponent, url: url, captureDate: nil, cameraModel: nil,
                                        lensModel: nil, fileSize: 1, scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("louppe-next-photo-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeJPEG(to url: URL, width: Int, height: Int, orientation: Int, embedThumbnail: Bool = false) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if embedThumbnail {
            properties[kCGImageDestinationEmbedThumbnail] = true
            properties[kCGImageDestinationImageMaxPixelSize] = max(width, height)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
