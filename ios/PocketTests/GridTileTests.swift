import UIKit
import XCTest
@testable import Pocket

@MainActor final class GridTileTests: XCTestCase {
    /// The list makes a tile ready before it scrolls into view. What changes between then and the
    /// moment it is seen must still show on it: that its file can’t be read, and a mark.
    func testATileMadeReadyOutOfViewShowsWhatChangedMeanwhile() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), grid = GridController(density: 4)
        window.rootViewController = grid
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        let photos = (0..<200).map { Photo(id: "card:TILE-\($0)", date: start + Double($0) * 60) }
        let scan = Scan(source: Source(id: "x", kind: .album("x"), title: "", dates: "", photos: photos), decisions: Decisions())
        var decisions = Decisions()
        grid.update(days: scan.days, decisions: decisions, focus: nil)
        grid.collectionView.layoutIfNeeded()

        let section = scan.days.count - 1, last = IndexPath(item: scan.days[section].stacks.count - 1, section: section)
        let id = scan.days[section].stacks[last.item].id
        XCTAssertFalse(grid.collectionView.indexPathsForVisibleItems.contains(last), "the last tile is far below")
        // As the list does it ahead of a scroll: filled in, and not in view yet.
        let cell = try XCTUnwrap(grid.collectionView(grid.collectionView, cellForItemAt: last) as? GridCell)
        XCTAssertEqual(cell.accessibilityValue, "Unmarked")

        grid.update(days: scan.days, decisions: decisions, focus: nil, onCard: { $0 == id ? .unreadable : nil })
        XCTAssertEqual(cell.accessibilityValue, "Unmarked", "out of view, it is not reached")
        grid.collectionView.delegate?.collectionView?(grid.collectionView, willDisplay: cell, forItemAt: last)
        XCTAssertEqual(cell.accessibilityValue, "Unmarked, can’t be read", "as it comes into view")

        XCTAssertTrue(decisions.mark([id], .yes))
        grid.update(days: scan.days, decisions: decisions, focus: nil, onCard: { $0 == id ? .unreadable : nil })
        grid.collectionView.delegate?.collectionView?(grid.collectionView, willDisplay: cell, forItemAt: last)
        XCTAssertEqual(cell.accessibilityValue, "Yes, can’t be read")
    }
}
