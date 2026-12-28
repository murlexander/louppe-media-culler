import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ZoomTransitionTests: XCTestCase {
    func testLiveFittedPinchDoesNotPaintOverBrowser() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let store = SessionStore()
        store.items = [fixture.item]
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        store.showBrowser = true
        store.zoomMode = .fit
        let host = NSHostingView(rootView: GalleryView(store: store))
        fixture.window.setContentSize(CGSize(width: 600, height: 320))
        fixture.window.contentView = host
        fixture.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        fixture.window.orderBack(nil)
        defer { fixture.window.contentView = nil }

        func fittedSurface(in view: NSView) -> FittedImageDoubleClickView? {
            if let fitted = view as? FittedImageDoubleClickView { return fitted }
            return view.subviews.lazy.compactMap { fittedSurface(in: $0) }.first
        }
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            if fittedSurface(in: host) != nil, store.fullImageLoads == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let fitted = try XCTUnwrap(fittedSurface(in: host))
        func browserPixel() throws -> NSColor {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            // Below the only thumbnail and clear of the native scroller.
            let x = Int((BrowserView.width - 25) / host.bounds.width * CGFloat(bitmap.pixelsWide))
            return try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        }
        let before = try browserPixel()
        fitted.beginPinch()
        fitted.updatePinch(factor: 2.5,
                           at: CGPoint(x: fitted.bounds.midX, y: fitted.bounds.midY),
                           backingScale: fixture.window.backingScaleFactor)
        try await Task.sleep(for: .milliseconds(100))
        let during = try browserPixel()
        XCTAssertEqual(during.redComponent, before.redComponent, accuracy: 0.02)
        XCTAssertEqual(during.greenComponent, before.greenComponent, accuracy: 0.02)
        XCTAssertEqual(during.blueComponent, before.blueComponent, accuracy: 0.02)
        XCTAssertEqual(store.zoomMode, .fit, "Check the live preview before the pinch hands off")
    }

    @MainActor
    private final class Fixture {
        let folder: URL
        let item: PhotoItem
        let window: NSWindow
        let scroll: ActualSizeScrollView
        let viewport = ActualSizeViewport()
        var reportedScale: CGFloat?
        var loadingReports: [Bool] = []

        init() throws {
            _ = NSApplication.shared
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("LouppeZoomTransition-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("photo.jpg")
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 1600,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let bytes = try XCTUnwrap(bitmap.bitmapData)
            memset(bytes, 127, bitmap.bytesPerRow * bitmap.pixelsHigh)
            try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])).write(to: url)
            item = PhotoItem(primaryFile: PhotoFile(
                id: UUID().uuidString, url: url, captureDate: nil,
                cameraModel: nil, lensModel: nil, fileSize: 1
            ))
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
            scroll = ActualSizeScrollView(frame: window.contentView!.bounds)
            window.contentView = scroll
        }

        func configure(scale: CGFloat) {
            scroll.configure(item: item, preview: nil, showsClippingWarnings: false,
                             viewport: viewport, onLoading: { [weak self] active in
                                 self?.loadingReports.append(active)
                             }, zoomScale: scale,
                             onZoomScaleChanged: { [weak self] scale, _ in
                                 self?.reportedScale = scale
                             })
            scroll.layoutSubtreeIfNeeded()
        }

        func waitForSource() async throws {
            let width = 2000 / window.backingScaleFactor
            for _ in 0..<200 {
                if abs((scroll.documentView?.frame.width ?? 0) - width) < 1 { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("The source-backed document did not load")
        }

        func waitForTiles() async throws {
            for _ in 0..<200 {
                if loadingReports.contains(true), loadingReports.last == false { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Source tiles did not finish loading")
        }

        func close() {
            scroll.prepareForRemoval()
            window.orderOut(nil)
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
