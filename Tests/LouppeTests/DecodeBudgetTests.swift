import AppKit
import CoreImage
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Source decodes per visited photo, counted by the pipelines themselves.
/// JPEG bytes named `.jxl` exercise the whole-image extension rule.
@MainActor
final class DecodeBudgetTests: XCTestCase {
    // MARK: Whole budget

    func testVisitedWholeImagePhotoDecodesItsSourceTwice() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = try jpegItem(in: root, name: "visited.jxl")
        let pipeline = ImagePipeline(testingDiskCacheRoot: root.appendingPathComponent("cache"))
        let histograms = HistogramPipeline(imagePipeline: pipeline)
        // The mounted view dwells on the shared recipe pipeline.
        let recipes = HighResolutionImagePipeline.shared
        recipes.forgetWholeImageZoomForTesting()
        let recipesBefore = recipes.recipeBuildsForTesting
        let tile = Task { await pipeline.thumbnail(for: photo) }
        var representations: [PhotoRepresentation] = []
        let host = NSHostingView(rootView: FullImageView(
            item: photo, zoomMode: .constant(.fit), actualSizeViewport: ActualSizeViewport(),
            onZoomToActual: { _ in }, onZoomToFit: {},
            onRepresentation: { representation, _ in representations.append(representation) }, imagePipeline: pipeline))
        let window = mount(host)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return representations.last == .preview
        }
        // Info asks once the photo has settled.
        let histogram = await histograms.analysis(for: photo)
        XCTAssertNotNil(histogram)
        _ = await tile.value
        // Stay well past the 500 ms recipe dwell.
        try await Task.sleep(for: .milliseconds(900))
        await recipes.waitForSourceWorkForTesting()
        await pipeline.waitForPendingDiskWrites()
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 1)
        XCTAssertEqual(pipeline.sourceDecodesForTesting.full, 1)
        XCTAssertEqual(histograms.sourceDecodesForTesting, 0, "Info must measure the Fit preview")
        XCTAssertEqual(recipes.recipeBuildsForTesting - recipesBefore, 0, "no 100% recipe before 100% is used")
    }

    // MARK: 100% recipe dwell

    // MARK: Fit request debounce

    func testKeyRepeatStartsAtMostTwoFitDecodes() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
        // Stretched so slow steps on a busy machine still count as key repeat.
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 1_000_000_000, isolatedStepInterval: .seconds(60))
        defer { FullImageView.fitRequestTimingForTesting = nil }
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = FitDecodeGate()
        defer { gate.releaseAll() }
        let pipeline = gatedPipeline(root: root, gate: gate)
        let photos = (1...5).map { item("step-\($0).jxl") }
        // The first step is isolated: it decodes at once and keeps its lane.
        let host = NSHostingView(rootView: view(photos[0], pipeline: pipeline))
        let window = mount(host)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return gate.started == ["step-1.jxl"]
        }
        for photo in photos.dropFirst() {
            try await Task.sleep(for: .milliseconds(20))
            host.rootView = view(photo, pipeline: pipeline)
            host.layoutSubtreeIfNeeded()
        }
        // Of the repeated steps only the last outlives its debounce.
        try await waitUntil { gate.started.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(gate.started, ["step-1.jxl", "step-5.jxl"])
        XCTAssertEqual(pipeline.sourceDecodesForTesting.full, 2)
    }

    // MARK: Helpers

    private func view(_ photo: PhotoItem, pipeline: ImagePipeline) -> FullImageView {
        FullImageView(item: photo, zoomMode: .constant(.fit), actualSizeViewport: ActualSizeViewport(),
                      onZoomToActual: { _ in }, onZoomToFit: {}, imagePipeline: pipeline)
    }

    private func gatedPipeline(root: URL, gate: FitDecodeGate) -> ImagePipeline {
        ImagePipeline(testingDiskCacheRoot: root, fullConcurrency: 2) { url, bound in
            bound == ImagePipeline.fullPixelSize ? gate.decode(url) : decodeBudgetImage()
        }
    }

    private func item(_ name: String, url: URL? = nil) -> PhotoItem {
        PhotoItem(id: name, primaryURL: url ?? URL(fileURLWithPath: "/private/tmp/louppe-decode-budget-synthetic/\(name)"),
                  pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
    }

    private func jpegItem(in root: URL, name: String) throws -> PhotoItem {
        let source = root.appendingPathComponent(name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(decodeBudgetImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return item(name, url: source)
    }

    private func mount(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        return window
    }

    private func temporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/louppe-decode-budget-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Decode condition did not settle before deadline")
                throw NSError(domain: "DecodeBudgetTests", code: 1)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Each Fit decode records its file and blocks until the test ends.
private final class FitDecodeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [String] = []
    private var released = false
    var started: [String] { lock.withLock { order } }

    func decode(_ url: URL) -> CGImage? {
        lock.withLock { order.append(url.lastPathComponent) }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !lock.withLock({ released }) { usleep(500) }
        return decodeBudgetImage()
    }

    func releaseAll() { lock.withLock { released = true } }
}

private func decodeBudgetImage() -> CGImage? {
    guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    return context.makeImage()
}
