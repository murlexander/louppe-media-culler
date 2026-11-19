import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// X and P on an Apple Photos review preview: drawn from the displayed
/// pixels without an original download, under the single-selection gate.
@MainActor
final class PhotosPreviewInspectionTests: XCTestCase {
    func testReviewPreviewDrawsClippingAndPeakingUnderTheSingleSelectionGate() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 2)
        store.viewMode = .gallery
        let provider = PreviewOnlyProvider(image: try XCTUnwrap(Self.previewImage()))
        let session = PhotosMediaSession(provider: provider, folder: fixture.root)
        let reference = PhotosMediaReference(assetID: "preview", session: session)
        let item = PhotoItem(primaryFile: PhotoFile(id: reference.assetID,
            url: fixture.root.appendingPathComponent("Review.jpg"), captureDate: nil,
            cameraModel: nil, lensModel: nil, fileSize: 0, photosMedia: reference))
        let size = CGSize(width: 480, height: 420)
        let host = NSHostingView(rootView: PhotosGalleryView(store: store, item: item, reference: reference)
            .environment(\.accessibilityEnabled, true)
            .frame(width: size.width, height: size.height)
            .background(Color.appBackground))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.close() }
        try await waitUntil(host) { try self.pixels(in: host).gray > 1_000 }
        XCTAssertEqual(try pixels(in: host).red, 0)
        XCTAssertEqual(try pixels(in: host).strokes, 0)

        XCTAssertTrue(store.toggleClippingWarnings(announce: false))
        try await waitUntil(host) { try self.pixels(in: host).red > 1_000 }
        try fixture.capture(host, name: "photos-preview-clipping")
        XCTAssertTrue(store.toggleClippingWarnings(announce: false))
        try await waitUntil(host) { try self.pixels(in: host).red == 0 }

        XCTAssertTrue(store.toggleFocusPeaking(announce: false))
        try await waitUntil(host) { try self.pixels(in: host).strokes > 200 }
        try fixture.capture(host, name: "photos-preview-peaking")

        // A second selected item closes the gate; both stay toggled on.
        XCTAssertTrue(store.toggleClippingWarnings(announce: false))
        store.toggleSelection(of: 1)
        XCTAssertGreaterThan(store.selectedIndices.count, 1)
        XCTAssertFalse(store.canToggleFocusPeaking)
        XCTAssertTrue(store.showFocusPeaking)
        XCTAssertTrue(store.showClippingWarnings)
        try await waitUntil(host) {
            let counts = try self.pixels(in: host)
            return counts.strokes == 0 && counts.red == 0
        }
        let originals = await provider.originalRequests
        XCTAssertEqual(originals, 0, "X and P must not download the original")
    }

    /// Mid-grey with sharp black lines (peaking) and a pure-white block (clipping).
    private static func previewImage() -> CGImage? {
        let width = 800, height = 600
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(gray: 0.45, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 40, y: 40, width: 200, height: 200))
        context.setFillColor(gray: 0.12, alpha: 1)
        for index in 0..<24 {
            context.fill(CGRect(x: 320 + index * 18, y: 120, width: 3, height: 360))
        }
        return context.makeImage()
    }

    private struct Counts {
        var gray = 0, red = 0, strokes = 0
    }

    private func pixels(in host: NSView) throws -> Counts {
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = try XCTUnwrap(rep.cgImage)
        let bytes = try XCTUnwrap(FocusPeakingFixture.rgba(image))
        var counts = Counts()
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let red = Int(bytes[index]), green = Int(bytes[index + 1]), blue = Int(bytes[index + 2])
            if abs(red - green) < 6, abs(green - blue) < 6, (100...130).contains(red) { counts.gray += 1 }
            if red > 200, green < 90, blue < 90 { counts.red += 1 }
            // The preview is neutral; scaled strokes stay strongly purple.
            if blue - green > 60 { counts.strokes += 1 }
        }
        return counts
    }

    private func waitUntil(_ host: NSView, _ condition: @escaping () throws -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(try condition(), "Timed out", file: file, line: line)
    }
}

private actor PreviewOnlyProvider: PhotosMediaProvider {
    private let preview: CGImage
    private(set) var originalRequests = 0

    init(image: CGImage) { preview = image }

    func image(assetID: String, pixels: Int, network: Bool,
               progress: @escaping @Sendable (Double) -> Void) -> PhotosReviewImage {
        let size = CGSize(width: preview.width, height: preview.height)
        return PhotosReviewImage(image: NSImage(cgImage: preview, size: size), pixels: size)
    }

    func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                  progress: @escaping @Sendable (Double) -> Void) throws -> Int64 {
        originalRequests += 1
        throw PhotosLibraryError.iCloudDownloadRequired
    }

    func preheat(assetIDs: [String]) {}
    func stop() {}
}
