import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class AccessibilityStructureTests: XCTestCase {
    func testGridAccessibilityOrderFollowsRTLColumnsAfterReuse() async throws {
        try await checkCollection(style: .grid(thumbnailSize: 170), rightToLeft: true)
    }

    private func checkCollection(style: ReviewCollectionStyle, rightToLeft: Bool) async throws {
        _ = NSApplication.shared
        let entries = (0..<100).map {
            ReviewCollectionEntry(id: "item-\($0)", index: $0, physicalFileIDs: ["file-\($0)"])
        }
        let projection = ReviewCollectionProjection(sections: [
            ReviewCollectionSection(id: "all", title: nil, entries: entries)
        ])
        let controller = ReviewCollectionController()
        let host = NSHostingView(rootView: ReviewCollection(
            projection: projection, style: style, controller: controller
        ) { entry in
            AnyView(Text(entry.id).accessibilityLabel(entry.id).accessibilityIdentifier(entry.id)
                .frame(width: 102, height: 102))
        }.environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .environment(\.accessibilityEnabled, false))
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000,
                                                 width: style == .browser ? 140 : 650, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let document = try XCTUnwrap(descendants(host).compactMap { $0 as? ReviewCollectionDocument }.first)
        XCTAssertFalse(window.isKeyWindow)
        let initial = try XCTUnwrap(document.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityElementProtocol })
        XCTAssertFalse(initial.isEmpty, "The native document must expose its hosted SwiftUI content")
        XCTAssertEqual(initial.count, document.realizedItemCount)
        for element in initial {
            XCTAssertTrue(element.accessibilityParent() as? NSView === document)
        }
        controller.follow(id: "item-50")
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        controller.follow(id: "item-48")
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let reusedElements = try XCTUnwrap(document.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityElementProtocol })
        let reused = reusedElements.compactMap { $0.accessibilityIdentifier?() }
        XCTAssertFalse(reused.isEmpty)
        XCTAssertEqual(reused.count, document.realizedItemCount)
        let positions = reused.compactMap { projection.position(ofID: $0) }
        XCTAssertEqual(positions, positions.sorted(), "Reused views must retain logical reading order")
        XCTAssertEqual(document.accessibilityChildrenInNavigationOrder()?.compactMap { $0.accessibilityIdentifier?() }, reused)
        XCTAssertLessThan(document.retainedHostCount, 30)

        let receipt = try XCTUnwrap(controller.snapshotViewport())
        var environment = EnvironmentValues()
        environment.layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        func reconfigure() {
            document.configure(projection: projection, style: style, controller: controller,
                               rubberBand: nil, environment: environment) { entry in
                AnyView(Text(entry.id).frame(width: 102, height: 102))
            }
        }
        reconfigure()
        let initialBindingCount = document.contentBindCount
        environment.accessibilityEnabled = true
        reconfigure()
        XCTAssertGreaterThan(document.contentBindCount, initialBindingCount,
                             "Starting assistive technology must refresh already mounted cells")
        XCTAssertEqual(controller.snapshotViewport()?.physicalFileID, receipt.physicalFileID)
        XCTAssertEqual(controller.snapshotViewport()?.topOffset ?? .nan, receipt.topOffset, accuracy: 0.5)
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}
