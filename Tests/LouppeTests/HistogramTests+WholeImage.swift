import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Whole-image formats measure the Fit preview. JPEG bytes named `.jxl`
/// exercise the extension rule with a decoder every Mac has.
extension HistogramTests {
    func testWholeImageHistogramPathsAgree() async throws {
        let folder = try wholeImageFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Larger than the Fit bound, so both the bounded decode and the reduction run.
        let item = try wholeImagePhoto(in: folder, name: "agree.jxl", width: 4800, height: 3200)
        // Grid: no Fit is cached or decoding, and the background walk starts none.
        let gridImages = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("grid-cache"))
        let grid = HistogramPipeline(foregroundWork: ForegroundWorkCoordinator(quietInterval: .zero), imagePipeline: gridImages)
        let walked = await grid.analysis(for: item, purpose: .backgroundQuality)
        XCTAssertEqual(grid.sourceDecodesForTesting, 1)
        XCTAssertEqual(gridImages.sourceDecodesForTesting.full, 0)
        XCTAssertNil(gridImages.cachedFullImage(for: item), "the histogram's own decode is not cached")
        // Gallery: Info measures the preview on screen.
        let galleryImages = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("gallery-cache"))
        let fit = await galleryImages.fullImage(for: item)
        XCTAssertEqual(fit?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width, 4096)
        let gallery = HistogramPipeline(imagePipeline: galleryImages)
        let shown = await gallery.analysis(for: item)
        XCTAssertEqual(gallery.sourceDecodesForTesting, 0)
        let analysis = try XCTUnwrap(shown)
        XCTAssertEqual(walked, analysis, "equal bins and counts")
        XCTAssertEqual(analysis.width, 1024)
        XCTAssertEqual(analysis.height, 683)
        XCTAssertEqual(analysis.sampleCount, 1024 * 683)
        XCTAssertGreaterThan(analysis.shadowCount, 0)
        XCTAssertGreaterThan(analysis.highlightCount, 0)
    }
}

private func wholeImageFolder() throws -> URL {
    let folder = URL(fileURLWithPath: "/private/tmp/louppe-whole-image-histogram-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// A diagonal ramp with clipped ends, so every bin and both warning zones are populated.
private func wholeImagePhoto(in folder: URL, name: String, width: Int = 64, height: Int = 64) throws -> PhotoItem {
    let url = folder.appendingPathComponent(name)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray
    let gradient = try XCTUnwrap(CGGradient(colorsSpace: space, colors: colors, locations: [0.1, 0.9]))
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return PhotoItem(id: name, primaryURL: url, pairedURL: nil, captureDate: nil,
                     cameraModel: nil, lensModel: nil, fileSize: 1)
}
