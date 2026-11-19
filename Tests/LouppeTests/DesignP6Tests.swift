import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class DesignP6Tests: XCTestCase {
    func testGroupHeaderKeepsPreviousMeasuredHeight() {
        _ = NSApplication.shared
        for (style, width) in [(ReviewCollectionStyle.browser, ReviewCollectionMetrics.browserTileWidth),
                               (.grid(thumbnailSize: 140), CGFloat(660))] {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                for scale in [CGFloat(1), 2] {
                    let previousTitle = Text("Ag")
                        .font(style == .browser ? .caption : .caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.vertical, style == .browser ? 3 : 4)
                    let previousHeight = measuredHeight(previousTitle, width: width, direction: direction, scale: scale)
                    for title in ["Ag", "A section title that is too long to fit in the Browser column"] {
                        XCTAssertEqual(
                            measuredHeight(ReviewGroupHeader(title: title, style: style),
                                           width: width, direction: direction, scale: scale),
                            previousHeight,
                            "\(style), \(direction), \(scale)×, \(title)"
                        )
                    }
                }
            }
        }
    }

    func testActualSizeRawFailureKeepsRemediesInTheViewportAndUsePreviewReturnsToFit() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        fixture.defaults.set(RawDisplayMode.raw.rawValue, forKey: RawDisplayMode.preferenceKey)
        if AppleRawDecoder.supportsRAW9 {
            fixture.defaults.set(AppleRawDecoder.raw9.rawValue, forKey: AppleRawDecoder.preferenceKey)
        }

        // Use a real, unreadable RAW so the production viewport reports failure.
        let url = fixture.root.appendingPathComponent("broken.RAF")
        let bytes = Data("invalid RAW".utf8)
        try bytes.write(to: url)
        let photo = PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
                              cameraModel: nil, lensModel: nil, fileSize: Int64(bytes.count))
        let pipeline = ImagePipeline(testingDiskCacheRoot: fixture.root.appendingPathComponent("cache"))
        let store = fixture.store()
        store.zoomMode = .actual
        let size = CGSize(width: 300, height: 400)
        let host = NSHostingView(rootView: FullImageView(
            item: photo, zoomMode: Binding(get: { store.zoomMode }, set: { store.zoomMode = $0 }),
            actualSizeViewport: ActualSizeViewport(), onZoomToActual: { _ in },
            onZoomToFit: { store.zoomMode = .fit }, imagePipeline: pipeline
        )
        .frame(width: size.width, height: size.height)
        .background(Color.appBackground)
        .defaultAppStorage(fixture.defaults)
        .localizedInterface()
        .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }

        let retry = L10n.text("Retry RAW")
        let appleDefault = L10n.text("Use Apple Default")
        let usePreview = L10n.text("Use Preview")
        try await waitForControl(usePreview, in: host)
        let labels = SelectionInteractionFixture.elements(host).compactMap(SelectionInteractionFixture.label)
        XCTAssertTrue(labels.contains(retry))
        XCTAssertEqual(labels.contains(appleDefault), AppleRawDecoder.supportsRAW9)
        XCTAssertFalse(labels.contains(L10n.text("Show in Finder")))
        let mountedViewport = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .first { $0 is ActualSizeScrollView })
        XCTAssertEqual(mountedViewport.frame.size, size)

        try fixture.capture(host, name: "actual-size-raw-failure-\(L10n.language)")
        try click(retry, in: host, window: window)
        XCTAssertEqual(store.zoomMode, .actual)
        try await waitForControl(usePreview, in: host)
        if AppleRawDecoder.supportsRAW9 {
            try click(appleDefault, in: host, window: window)
            try await waitForControl(usePreview, in: host)
            XCTAssertEqual(AppleRawDecoder.load(from: fixture.defaults), .appleDefault)
            XCTAssertEqual(store.zoomMode, .actual)
            XCTAssertFalse(SelectionInteractionFixture.elements(host).contains {
                SelectionInteractionFixture.label($0) == appleDefault
            })
        }
        try click(usePreview, in: host, window: window)
        XCTAssertEqual(store.zoomMode, .fit)
    }

    /// The 100% RAW failure card is text-heavy: its title and description keep
    /// at least 4.5:1 over a black or a white photo, in light and dark.
    func testActualSizeRawFailureCardTextStaysLegibleOverBlackAndWhitePhotos() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        fixture.defaults.set(RawDisplayMode.raw.rawValue, forKey: RawDisplayMode.preferenceKey)
        let url = fixture.root.appendingPathComponent("broken.RAF")
        let bytes = Data("invalid RAW".utf8)
        try bytes.write(to: url)
        let photo = PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
                              cameraModel: nil, lensModel: nil, fileSize: Int64(bytes.count))
        let decoder = AppleRawDecoder.load(from: fixture.defaults)
        for appearance in OffscreenCapture.Appearance.allCases {
            for (name, backdrop) in [("black", Color.black), ("white", Color.white)] {
                let pipeline = ImagePipeline(testingDiskCacheRoot: fixture.root.appendingPathComponent("cache-\(UUID())"))
                let store = fixture.store()
                store.zoomMode = .actual
                let size = CGSize(width: 320, height: 400)
                let host = NSHostingView(rootView: ZStack {
                    // Stands in for the dark or bright photo around the inspection point.
                    backdrop
                    FullImageView(
                        item: photo, zoomMode: Binding(get: { store.zoomMode }, set: { store.zoomMode = $0 }),
                        actualSizeViewport: ActualSizeViewport(), onZoomToActual: { _ in },
                        onZoomToFit: { store.zoomMode = .fit }, imagePipeline: pipeline)
                }
                .frame(width: size.width, height: size.height)
                .defaultAppStorage(fixture.defaults)
                .environment(\.colorScheme, appearance.scheme)
                .environment(\.accessibilityEnabled, true))
                let window = SelectionInteractionFixture.mount(host, size: size)
                window.appearance = appearance.native
                defer { window.contentView = nil; window.close() }
                try await waitForControl(L10n.text("Use Preview"), in: host)
                try await SelectionInteractionFixture.settle(host)
                try fixture.capture(host, name: "raw-failure-card-\(appearance.rawValue)-over-\(name)")
                for text in [L10n.text("RAW unavailable"), decoder.failureMessage] {
                    let ratio = try contrast(of: text, in: host, window: window)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(appearance) over \(name): \(text)")
                }
            }
        }
    }

    /// Contrast between the lightest and darkest pixels inside a text's frame.
    private func contrast(of text: String, in host: NSView, window: NSWindow) throws -> Double {
        let element = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
            [SelectionInteractionFixture.label($0), $0.value(forKey: "accessibilityValue") as? String].contains(text)
        }, "Missing text \(text)")
        let frame = host.convert(window.convertFromScreen(
            try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue), from: nil)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        // Hosting views are flipped: bitmap rows and frame origins both start at the top.
        let rect = frame.insetBy(dx: 1, dy: 1)
        var lowest = 1.0, highest = 0.0
        for y in stride(from: Int(rect.minY * scale), to: Int(rect.maxY * scale), by: 1) {
            for x in stride(from: Int(rect.minX * scale), to: Int(rect.maxX * scale), by: 1) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                func linear(_ value: CGFloat) -> Double {
                    let v = Double(value)
                    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                }
                let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                    + 0.0722 * linear(color.blueComponent)
                lowest = min(lowest, luminance)
                highest = max(highest, luminance)
            }
        }
        return (highest + 0.05) / (lowest + 0.05)
    }

    private func click(_ label: String, in host: NSView, window: NSWindow) throws {
        let button = try XCTUnwrap(SelectionInteractionFixture.elements(host).first {
            SelectionInteractionFixture.label($0) == label
        }, "Missing mounted control: \(label)")
        let screenFrame = try XCTUnwrap(button.value(forKey: "accessibilityFrame") as? NSValue).rectValue
        let frame = window.convertFromScreen(screenFrame)
        let viewport = host.convert(host.bounds, to: nil)
        XCTAssertTrue(viewport.contains(frame), "\(label) frame \(frame) must fit in \(viewport)")
        try SelectionInteractionFixture.click(CGPoint(x: frame.midX, y: frame.midY), window: window)
    }

    private func measuredHeight<V: View>(
        _ view: V, width: CGFloat, direction: LayoutDirection, scale: CGFloat
    ) -> CGFloat {
        let host = NSHostingView(rootView: view
            .environment(\.layoutDirection, direction)
            .environment(\.displayScale, scale)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true))
        return ceil(host.fittingSize.height * scale) / scale
    }

    private func waitForControl(_ label: String, in host: NSView) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if SelectionInteractionFixture.elements(host).contains(where: {
                SelectionInteractionFixture.label($0) == label
            }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(SelectionInteractionFixture.elements(host).contains {
            SelectionInteractionFixture.label($0) == label
        }, "Missing mounted control: \(label)")
    }
}
