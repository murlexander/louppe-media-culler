import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import SwiftUI
@testable import Louppe

/// Fit sizing tiers, header-sized zoom readout and ordered, one-lane
/// neighbour prefetch. Workers are fault-injected; decodes use real files.
@MainActor
final class NextPhotoSpeedTests: XCTestCase {
    // MARK: Fit sizing

    // MARK: Zoom readout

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

    // MARK: Ordered, one-lane prefetch

    // MARK: The session's window

    // MARK: A jump asks for its photo at the press

    // MARK: Helpers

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
