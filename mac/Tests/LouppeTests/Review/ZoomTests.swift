import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ZoomTests: XCTestCase {
    /// Another app saves a photo under the same name, and keeps its date.
    func testActualScrollViewReloadsSameIDPhysicalReplacement() async throws {
        let url = try temporaryFolder("Zoom").appendingPathComponent("SAME.JPG")
        let window = SelectionInteractionFixture.mount(NSView(), size: CGSize(width: 320, height: 240))
        let scrollView = ActualSizeScrollView(frame: window.contentView!.bounds)
        window.contentView = scrollView
        defer { scrollView.prepareForRemoval(); window.close() }
        let viewport = ActualSizeViewport()
        for size in [CGSize(width: 1600, height: 1200), CGSize(width: 1200, height: 1800)] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])).write(to: url, options: .atomic)
            let date = Date(timeIntervalSince1970: 1_650_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let photo = PhotoItem(primaryFile: PhotoFile(id: "SAME.JPG", url: url, captureDate: nil, cameraModel: nil, lensModel: nil,
                fileSize: 1, scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
            scrollView.configure(item: photo, preview: nil, showsClippingWarnings: false, viewport: viewport, onLoading: { _ in })
            try await waitUntil("the photo's own shape") {
                scrollView.layoutSubtreeIfNeeded()
                let document = scrollView.documentView?.frame.size ?? .zero
                return document.width > scrollView.contentSize.width
                    && abs(document.width / document.height - size.width / size.height) < 0.01
            }
        }
    }
}
