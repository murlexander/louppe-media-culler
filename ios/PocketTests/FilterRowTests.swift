import SwiftUI
import XCTest
@testable import Pocket

/// The row above the grid with everything a large trip can hold. It must fit without scrolling, or
/// the button for the hidden pictures stands outside the screen.
@MainActor final class FilterRowTests: XCTestCase {
    private var full: FilterCounts {
        var counts = FilterCounts()
        (counts.total, counts.matching, counts.photos, counts.videos) = (12_480, 12_480, 11_900, 580)
        (counts.hasPhotos, counts.hasVideos) = (true, true)
        let kinds = [FileKind(hasRaw: true, still: "JPEG"), FileKind(hasRaw: true, still: "HEIF"), FileKind(hasRaw: true), FileKind(still: "AVIF"), FileKind(still: "HEIF"), FileKind(still: "JPEG"),
                     FileKind(still: "PNG"), FileKind(still: "TIFF"), FileKind(still: "WEBP"), FileKind(video: "MOV"), FileKind(video: "MP4")]
        for (index, kind) in kinds.enumerated() { counts.kinds[kind] = 1_000 + index }
        counts.allKinds = Set(kinds)
        counts.marks = [.unmarked: 10_000, .yes: 1_240, .no: 1_240]
        counts.hidden = [.screenshot: 1_028]
        return counts
    }

    func testEverythingFitsWithoutScrolling() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var chosen = full
        chosen.chosen = FileKind(hasRaw: true, still: "JPEG")
        for (name, counts, filter) in [("all", full, GridFilter()), ("chosen", chosen, GridFilter(what: .kind(chosen.chosen!), mark: .yes)), ("hidden", full, GridFilter(what: .everything))] {
            for width in [375.0, 390, 402, 440, 744, 1133] {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: width, height: 120)
                window.rootViewController = UIHostingController(rootView: FilterRow(counts: counts, filter: .constant(filter)).ignoresSafeArea())
                window.overrideUserInterfaceStyle = .dark
                window.isHidden = false
                window.layoutIfNeeded()
                func scrolls(_ view: UIView) -> Bool { view is UIScrollView || view.subviews.contains(where: scrolls) }
                XCTAssertFalse(scrolls(window), "\(name) at \(width)")
                if let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                    try picture.pngData()?.write(to: URL(filePath: folder).appending(path: "row-\(name)-\(Int(width)).png"))
                }
                window.isHidden = true
            }
        }
    }
}
