import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// These mounted checks use native geometry and hosted cells without raising a
/// window or taking keyboard focus. Parent serializes them with other UI checks.
@MainActor
final class BrowsingInteractionTests: XCTestCase {
    func testAShorterProjectionLeavesNoRetiredTileOnScreen() async throws {
        let fixture = mount(projection: projection(count: 1_000), style: .grid(thumbnailSize: 170))
        defer { fixture.window.close() }
        try await settle(fixture)
        let document = fixture.document
        try await buildOverscan(document)
        let others = document.subviews.count - document.realizedItemCount
        for count in [3, 1_000, 0] {
            document.configure(projection: projection(count: count), style: .grid(thumbnailSize: 170),
                               controller: fixture.controller, rubberBand: nil,
                               environment: EnvironmentValues(), cell: cell)
            let shown = document.subviews.filter { $0 is NSHostingView<AnyView> && $0.frame.intersects(fixture.scroll.contentView.bounds) }
            let expected = document.geometry!.elements(in: fixture.scroll.contentView.bounds, projection: document.projection!)
                .filter { $0.frame.intersects(fixture.scroll.contentView.bounds) }
            XCTAssertEqual(Set(shown.map { "\($0.frame)" }), Set(expected.map { "\($0.frame)" }), "Tiles on screen never wait")
            XCTAssertEqual(shown.count, expected.count)
            try await buildOverscan(document)
            XCTAssertEqual(document.subviews.count - others, document.realizedItemCount)
            XCTAssertEqual(document.realizedItemCount, min(count, document.realizedItemCount))
        }
        XCTAssertEqual(document.realizedItemCount, 0)
    }

    private func buildOverscan(_ document: ReviewCollectionDocument) async throws {
        for _ in 0..<200 where document.pendingTileCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(document.pendingTileCount, 0)
    }

    private struct Fixture {
        let window: NSWindow
        let scroll: ReviewCollectionScrollView
        let document: ReviewCollectionDocument
        let controller: ReviewCollectionController
    }

    private func mount(projection: ReviewCollectionProjection, style: ReviewCollectionStyle) -> Fixture {
        _ = NSApplication.shared
        let width: CGFloat = style == .browser ? BrowserView.width : 900
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = ReviewCollectionScrollView(frame: CGRect(x: 0, y: 0, width: width, height: 500))
        scroll.autoresizingMask = [.width, .height]
        let document = ReviewCollectionDocument()
        let controller = ReviewCollectionController()
        scroll.documentView = document
        PersistentVerticalScroller.configure(scroll)
        window.contentView = scroll
        document.configure(projection: projection, style: style, controller: controller,
                           rubberBand: nil, environment: EnvironmentValues(), cell: cell)
        return Fixture(window: window, scroll: scroll, document: document, controller: controller)
    }

    private func projection(count: Int) -> ReviewCollectionProjection {
        ReviewCollectionProjection(sections: [ReviewCollectionSection(id: "all", title: nil,
            entries: (0..<count).map { ReviewCollectionEntry(id: "item-\($0)", index: $0,
                                                          physicalFileIDs: ["file-\($0)"]) })])
    }

    private func cell(_ entry: ReviewCollectionEntry) -> AnyView {
        AnyView(Text(entry.id).frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    private func settle(_ fixture: Fixture) async throws {
        fixture.scroll.layoutSubtreeIfNeeded()
        fixture.document.updateViewport()
        try await Task.sleep(for: .milliseconds(30))
        fixture.scroll.layoutSubtreeIfNeeded()
        fixture.document.updateViewport()
    }
}
