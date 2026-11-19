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
