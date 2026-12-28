import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import Louppe

/// AUD-12: the routing Copy confirmation lists every planned file and every
/// unmatched item. These tests mount the real preview offscreen (never ordered
/// front or made key) and check that large plans realize only nearby rows
/// while every exact path, role suffix, and duplicate unmatched name remains
/// reachable as its own accessible text row.
@MainActor
final class ExportRoutingPreviewTests: XCTestCase {
    func testPreviewRowsKeepExactPathsRolesAndDuplicateUnmatchedNames() async throws {
        let plan = Self.plan(routeFiles: [3], unmatched: 0, roles: [.media, .preparedXMP, .applicationXMP])
        let duplicateNames = MultiDestinationExportPlan(
            routes: plan.routes,
            unmatchedNames: ["IMG_0001.JPG", "IMG_0001.JPG", "Ünicode name.JPG"],
            workerPlan: plan.workerPlan,
            xmpPlan: nil
        )
        let mounted = try await Self.mount(MultiDestinationPlanPreviewList(plan: duplicateNames))
        defer { mounted.close() }
        let texts = Self.selectableRowTexts(in: mounted.host)
        for file in duplicateNames.routes[0].files {
            let expected = MultiDestinationPlanPreviewList.filePreviewText(file)
            XCTAssertTrue(texts.contains(expected), "Missing exact preview row: \(expected)")
            XCTAssertTrue(expected.contains(file.sourcePath))
            XCTAssertTrue(expected.contains(file.destinationPath))
        }
        XCTAssertTrue(texts.contains { $0.hasSuffix("(prepared XMP sidecar)") })
        XCTAssertTrue(texts.contains { $0.hasSuffix("(XMP application packet)") })
        XCTAssertEqual(texts.filter { $0 == "IMG_0001.JPG" }.count, 2,
                       "Same-named unmatched items in different folders each need a row")
        XCTAssertTrue(texts.contains("Ünicode name.JPG"))
        XCTAssertFalse(mounted.window.isVisible)
        XCTAssertFalse(mounted.window.isKeyWindow)
    }

    func testPreviewIdentifiesSameSourceAndDestinationPathOnce() {
        let file = MultiDestinationExportPlan.RoutePreview.FilePreview(
            id: "/a/B.JPG", sourceName: "B.JPG", destinationName: "B.JPG",
            sourcePath: "/a/B.JPG", destinationPath: "/a/B.JPG", role: .media
        )
        XCTAssertEqual(MultiDestinationPlanPreviewList.filePreviewText(file), "/a/B.JPG")
        let renamed = MultiDestinationExportPlan.RoutePreview.FilePreview(
            id: "/d/B-1.JPG", sourceName: "B.JPG", destinationName: "B-1.JPG",
            sourcePath: "/s/B.JPG", destinationPath: "/d/B-1.JPG", role: .retiredXMPSource
        )
        XCTAssertEqual(MultiDestinationPlanPreviewList.filePreviewText(renamed),
                       "/s/B.JPG → /d/B-1.JPG (XMP safety record)")
    }

    /// A single 10k-file route and 10k unmatched names must not realize every
    /// row. The eager layout this replaces realized all ~20k texts on open.
    func testLargeSingleRouteAndUnmatchedPreviewRealizesOnlyNearbyRows() async throws {
        let plan = Self.plan(routeFiles: [10_000], unmatched: 10_000)
        let mounted = try await Self.mount(Self.sheet(MultiDestinationPlanPreviewList(plan: plan)))
        defer { mounted.close() }
        let realized = Self.selectableRowTexts(in: mounted.host).count
        XCTAssertLessThan(realized, 400, "Opening realized \(realized) rows")
        let scroll = try XCTUnwrap(Self.scrollView(in: mounted.host))
        let height = scroll.documentView?.frame.height ?? 0
        XCTAssertGreaterThan(height, 10_000, "Estimated document must still span every row")
        Self.scroll(scroll, toFraction: 0.75)
        mounted.host.layoutSubtreeIfNeeded()
        XCTAssertLessThan(Self.selectableRowTexts(in: mounted.host).count, 400)
        Self.scroll(scroll, toFraction: 1)
        mounted.host.layoutSubtreeIfNeeded()
        let tail = Self.selectableRowTexts(in: mounted.host)
        XCTAssertTrue(tail.contains("UNMATCHED_09999.JPG"), "The last unmatched item must stay reachable")
    }

    // MARK: - Fixtures

    struct Mounted {
        let host: NSView
        let window: NSWindow
        func close() { window.contentView = nil; window.close() }
    }

    static func plan(
        routeFiles: [Int],
        unmatched: Int,
        roles: [FileOperationJournal.PlannedFileRole] = [.media]
    ) -> MultiDestinationExportPlan {
        let routes = routeFiles.enumerated().map { routeIndex, count in
            let destination = URL(fileURLWithPath: "/private/tmp/route-\(routeIndex)", isDirectory: true)
            let files = (0..<count).map { index in
                let name = String(format: "IMG_%05d.JPG", index)
                return MultiDestinationExportPlan.RoutePreview.FilePreview(
                    id: "\(destination.path)/\(name)", sourceName: name, destinationName: name,
                    sourcePath: "/private/tmp/source/day-\(index % 31)/\(name)",
                    destinationPath: "\(destination.path)/\(name)",
                    role: roles[index % roles.count]
                )
            }
            return MultiDestinationExportPlan.RoutePreview(
                route: MultiDestinationExportRoute(predicate: .decision(.yes), destination: destination),
                destination: destination, itemCount: count, mediaFileCount: count, files: files
            )
        }
        return MultiDestinationExportPlan(
            routes: routes,
            unmatchedNames: (0..<unmatched).map { String(format: "UNMATCHED_%05d.JPG", $0) },
            workerPlan: ExportWorker.Plan(items: []),
            xmpPlan: nil
        )
    }

    static func sheet<Content: View>(_ content: Content) -> some View {
        SheetForm(title: "Review Copy Plan") {
            Text("Files will be copied. Originals stay in place.")
            content
            Text("Completed copies stay at their destinations after interruption.")
        } actions: {
            SheetActions {
                Button("Start Copy") {}
            }
        }
        .frame(width: 640, height: 620)
    }

    static func mount<V: View>(_ view: V) async throws -> Mounted {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
        return Mounted(host: host, window: window)
    }

    static func scroll(_ scroll: NSScrollView, toFraction fraction: Double) {
        guard let document = scroll.documentView else { return }
        let maxY = max(0, document.frame.height - scroll.contentView.bounds.height)
        let y = document.isFlipped ? maxY * fraction : maxY * (1 - fraction)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    /// Selectable SwiftUI texts are backed by one native static-text view per
    /// realized row, exposing its exact string to accessibility. Lazy rows
    /// that were never realized have no view. (XCTest hosts expose no
    /// in-process SwiftUI accessibility tree, so the views are walked directly.)
    static func selectableRowTexts(in view: NSView) -> [String] {
        var texts: [String] = []
        func visit(_ view: NSView) {
            if view.accessibilityRole() == .staticText,
               let value = view.accessibilityValue() as? String {
                texts.append(value)
            }
            view.subviews.forEach(visit)
        }
        visit(view)
        return texts
    }
}
