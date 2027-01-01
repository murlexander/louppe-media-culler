import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// An Apple Photos item in Gallery. X and P draw on the displayed pixels
/// without a download, and only a zoom asks for the photo's file.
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

    func testANewDecodeOfTheSameSizeNeverReusesTheEarlierXAndPLayers() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 2)
        store.viewMode = .gallery
        XCTAssertTrue(store.toggleClippingWarnings(announce: false))
        XCTAssertTrue(store.toggleFocusPeaking(announce: false))
        // The same asset and pixel size, decoded twice with different content
        // (as after a Photos revision): marks must follow the second pixels.
        for mirrored in [false, true] {
            let provider = PreviewOnlyProvider(image: try XCTUnwrap(Self.previewImage(mirrored: mirrored)))
            let (host, window) = try mount(store: store, provider: provider, fixture: fixture)
            defer { window.close() }
            try await waitUntil(host) {
                let counts = try self.pixels(in: host)
                return counts.red > 1_000 && counts.strokes > 200
            }
            try await Task.sleep(for: .milliseconds(200))
            let left = try pixels(in: host, half: .left), right = try pixels(in: host, half: .right)
            let (marked, clear) = mirrored ? (right, left) : (left, right)
            XCTAssertGreaterThan(marked.red, 1_000, "mirrored \(mirrored)")
            XCTAssertEqual(clear.red, 0, "mirrored \(mirrored): the earlier decode's tint")
            XCTAssertGreaterThan(clear.strokes, 200, "mirrored \(mirrored)")
            XCTAssertLessThan(marked.strokes, clear.strokes / 4, "mirrored \(mirrored): the earlier decode's edges")
        }
    }

    /// Gallery's current Photos item, as it follows the review.
    private struct CurrentPhoto: View {
        @ObservedObject var store: SessionStore
        var body: some View {
            if let item = store.currentItem, let reference = item.primaryFile.photosMedia {
                PhotosGalleryView(store: store, item: item, reference: reference)
            }
        }
    }

    private func openReview(_ fixture: LazyPhotosFixture, at index: Int) async throws -> (SessionStore, NSView, NSWindow) {
        let store = fixture.store()
        await store.photosBrowser.load()
        store.openPhotosSelection()
        let size = CGSize(width: 480, height: 420)
        let host = NSHostingView(rootView: CurrentPhoto(store: store).frame(width: size.width, height: size.height))
        try await waitUntil(host) { store.items.count == 2_003 && !store.isFileOperationRunning }
        store.viewMode = .gallery
        store.setIndex(index)
        return (store, host, SelectionInteractionFixture.mount(host, size: size))
    }

    func testZoomingInAsksICloudOnlyAfterThePermission() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        // Every second item of this library is only in iCloud.
        let (store, host, window) = try await openReview(fixture, at: 1)
        defer { window.close() }
        store.zoomToActual(at: .center)
        try await waitFor { await fixture.provider.requests.originals == ["asset-1"] }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        var requests = await fixture.provider.requests
        XCTAssertEqual(requests.originalNetwork, [false], "No retry, and no download, without the permission")
        XCTAssertFalse(requests.imageNetwork.contains(true))

        store.allowPhotosDownloads()
        try await waitFor { await fixture.provider.requests.originals.count == 2 }
        requests = await fixture.provider.requests
        XCTAssertEqual(requests.originals, ["asset-1", "asset-1"])
        XCTAssertEqual(requests.originalNetwork.last, true)
        await store.photosBatch?.mediaSession?.stop()
    }

    func testMovingOnWhileZoomedCancelsTheDownloadAndKeepsNoFile() async throws {
        let fixture = try LazyPhotosFixture()
        defer { fixture.remove() }
        await fixture.provider.setSlowOriginals(true)
        let (store, _, window) = try await openReview(fixture, at: 0)
        defer { window.close() }
        store.zoomToActual(at: .center)
        try await waitFor { await fixture.provider.requests.originals == ["asset-0"] }
        // A held arrow key passes photos without asking for their files.
        for index in [2, 4, 6, 8] { store.setIndex(index); try await Task.sleep(for: .milliseconds(5)) }
        try await waitFor { await fixture.provider.requests.originals.last == "asset-8" }
        let requests = await fixture.provider.requests
        XCTAssertEqual(requests.maximumConcurrentOriginals, 1)
        XCTAssertLessThan(requests.originals.count, 5)

        store.zoomToFit()
        let batch = try XCTUnwrap(store.photosBatch), session = try XCTUnwrap(batch.mediaSession)
        try await waitFor { await session.inFlightRequestCountForTesting == 0 }
        let originals = batch.folder.appendingPathComponent("Originals")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: originals.path)) ?? []
        XCTAssertEqual(left, [], "A cancelled download leaves no file")
        await session.stop()
    }

    private func waitFor(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func mount(store: SessionStore, provider: PreviewOnlyProvider, fixture: SelectionInteractionFixture) throws -> (NSView, NSWindow) {
        let session = PhotosMediaSession(provider: provider, folder: fixture.root)
        let reference = PhotosMediaReference(assetID: "preview", session: session)
        let item = PhotoItem(primaryFile: PhotoFile(id: reference.assetID,
            url: fixture.root.appendingPathComponent("Review.jpg"), captureDate: nil,
            cameraModel: nil, lensModel: nil, fileSize: 0, photosMedia: reference))
        let size = CGSize(width: 480, height: 420)
        let host = NSHostingView(rootView: PhotosGalleryView(store: store, item: item, reference: reference)
            .frame(width: size.width, height: size.height)
            .background(Color.appBackground))
        return (host, SelectionInteractionFixture.mount(host, size: size))
    }

    /// Mid-grey with sharp black lines (peaking) and a pure-white block
    /// (clipping); mirrored swaps their sides.
    private static func previewImage(mirrored: Bool = false) -> CGImage? {
        let width = 800, height = 600
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(gray: 0.45, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if mirrored {
            context.translateBy(x: CGFloat(width), y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 40, y: 40, width: 200, height: 200))
        context.setFillColor(gray: 0.12, alpha: 1)
        // Lines stay in the right half, the white block in the left.
        for index in 0..<24 {
            context.fill(CGRect(x: 470 + index * 12, y: 120, width: 3, height: 360))
        }
        return context.makeImage()
    }

    private struct Counts {
        var gray = 0, red = 0, strokes = 0
    }

    private enum Half { case left, right }

    private func pixels(in host: NSView, half: Half? = nil) throws -> Counts {
        host.layoutSubtreeIfNeeded()
        var bounds = host.bounds
        if let half {
            bounds.size.width /= 2
            if half == .right { bounds.origin.x = bounds.width }
        }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: rep)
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
                  progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        originalRequests += 1
        throw PhotosLibraryError.iCloudDownloadRequired
    }

    func preheat(assetIDs: [String]) {}
    func stop() {}
}
