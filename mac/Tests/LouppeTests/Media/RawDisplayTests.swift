import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

@MainActor
final class RawDisplayTests: XCTestCase {
    func testRAWModeCannotReuseOrSilentlyFallbackToAnImageIOPreview() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A readable JPEG masquerading as a RAW exercises a working preview
        // with a failing RAW decoder, rather than an entirely unreadable file.
        let url = folder.appendingPathComponent("unsupported.RAF")
        let image = try XCTUnwrap(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(
            CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)),
            from: CGRect(x: 0, y: 0, width: 64, height: 64)
        ))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let item = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("cache"))
        let fast = await pipeline.fullImage(for: item)
        XCTAssertNotNil(fast)
        XCTAssertNil(pipeline.cachedFullImage(for: item, mode: .raw))
        let raw = await pipeline.fullImage(for: item, mode: .raw)
        XCTAssertNil(raw)
        XCTAssertNil(RawHistogramProcessor.analyze(url: url))
        XCTAssertNotNil(pipeline.cachedFullImage(for: item))
        XCTAssertNotEqual(ImagePipeline.fullCacheKey(for: item, mode: .fast), ImagePipeline.fullCacheKey(for: item, mode: .raw))
        let source = await HighResolutionImagePipeline.shared.source(for: item)
        XCTAssertNil(source, "100% must not disguise ImageIO fallback as RAW")
    }

    func testStoreRejectsARepresentationFromThePreviousPhoto() {
        let store = SessionStore()
        store.items = ["a.RAF", "b.RAF"].map {
            PhotoItem(id: $0, primaryURL: URL(fileURLWithPath: "/tmp/" + $0), pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        let first = store.items[0].contentRevision
        store.reportPhotoRepresentation(.raw, revision: first)
        XCTAssertEqual(store.currentPhotoRepresentation, .raw)
        store.setIndex(1)
        store.reportPhotoRepresentation(.preview, revision: first)
        XCTAssertNil(store.currentPhotoRepresentation)
        store.reportPhotoRepresentation(.loadingPreview, revision: first)
        XCTAssertNil(store.currentPhotoRepresentation)
        store.reportPhotoRepresentation(.unavailable, revision: first)
        XCTAssertNil(store.currentPhotoRepresentation)
        store.reportPhotoRepresentation(.preview, revision: store.items[1].contentRevision)
        XCTAssertEqual(store.currentPhotoRepresentation, .preview)
    }
}
