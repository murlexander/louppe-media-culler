import UIKit
import XCTest
@testable import Pocket

@MainActor final class GridTileTests: XCTestCase {
    /// The list makes a tile ready before it scrolls into view. What changes between then and the
    /// moment it is seen must still show on it: that its file can’t be read, and a mark.
    func testATileMadeReadyOutOfViewShowsWhatChangedMeanwhile() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), grid = GridController(density: 3)
        window.rootViewController = grid
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        let photos = (0..<200).map { Photo(id: "card:TILE-\($0)", date: start + Double($0) * 60) }
        let scan = Scan(source: Source(id: "x", kind: .album("x"), title: "", dates: "", photos: photos), decisions: Decisions())
        var decisions = Decisions()
        grid.update(stacks: scan.stacks, decisions: decisions, focus: nil)
        grid.collectionView.layoutIfNeeded()

        let first = IndexPath(item: 0, section: 0), id = scan.stacks[0].id
        XCTAssertFalse(grid.collectionView.indexPathsForVisibleItems.contains(first), "the grid opens at its end, far below the first tile")
        // As the list does it ahead of a scroll: filled in, and not in view yet.
        let cell = try XCTUnwrap(grid.collectionView(grid.collectionView, cellForItemAt: first) as? GridCell)
        XCTAssertEqual(cell.accessibilityValue, "Unmarked")

        grid.update(stacks: scan.stacks, decisions: decisions, focus: nil, onCard: { $0 == id ? .unreadable : nil })
        XCTAssertEqual(cell.accessibilityValue, "Unmarked", "out of view, it is not reached")
        grid.collectionView.delegate?.collectionView?(grid.collectionView, willDisplay: cell, forItemAt: first)
        XCTAssertEqual(cell.accessibilityValue, "Unmarked, can’t be read", "as it comes into view")

        XCTAssertTrue(decisions.mark([id], .yes))
        grid.update(stacks: scan.stacks, decisions: decisions, focus: nil, onCard: { $0 == id ? .unreadable : nil })
        grid.collectionView.delegate?.collectionView?(grid.collectionView, willDisplay: cell, forItemAt: first)
        XCTAssertEqual(cell.accessibilityValue, "Yes, can’t be read")
    }

    /// A key marks the photo in the frame, so the frame must not stay on one that he has scrolled away from.
    func testTheKeyboardFrameEndsWhenItsPhotoIsOutOfSight() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), grid = GridController(density: 3)
        window.frame = CGRect(x: 0, y: 0, width: 744, height: 1133)
        window.rootViewController = grid
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let photos = (0..<700).map { Photo(id: "card:FRAME-\($0)", date: Date(timeIntervalSince1970: 1_767_225_600) + Double($0) * 600) }
        func stacks(from first: Int) -> [Stack] { photos[first...].map { Stack(photos: [$0]) } }
        // A camera gives its newest photos first. Older ones arrive above and must not move a tile, or a tap would mark another photo.
        grid.update(stacks: stacks(from: 403), decisions: Decisions(), focus: nil)
        for place in [nil, 500] {
            if let place { grid.reveal(photos[place].id, animated: false); grid.collectionView.layoutIfNeeded() }
            let tile = try XCTUnwrap(grid.collectionView.indexPathsForVisibleItems.max()), id = grid.stacks[tile.item].id, frame = try XCTUnwrap(grid.frameOnScreen(of: id))
            for first in place == nil ? [402, 311] : [310, 0] {
                grid.update(stacks: stacks(from: first), decisions: Decisions(), focus: nil)
                let now = try XCTUnwrap(grid.frameOnScreen(of: id))
                XCTAssertEqual(now.minX, frame.minX, accuracy: 0.5, "with the photos from \(first) on")
                XCTAssertEqual(now.minY, frame.minY, accuracy: 0.5, "with the photos from \(first) on")
            }
        }
        // A filter whose few photos all fit starts them at the top, so there an older one does move them. For a moment a tap marks nothing.
        var acts = 0
        let tap = Tap()
        grid.act = { _, _ in acts += 1 }
        grid.update(stacks: stacks(from: 698), choice: .init(isGrouped: true), decisions: Decisions(), focus: nil)
        RunLoop.main.run(until: .now + 0.4)
        tap.place = CGPoint(x: 60, y: grid.collectionView.adjustedContentInset.top + 40)
        tap.grid = grid.collectionView
        grid.perform(Selector(("tapped:")), with: tap)
        XCTAssertEqual(acts, 1)
        grid.update(stacks: stacks(from: 697), choice: .init(isGrouped: true), decisions: Decisions(), focus: nil)
        grid.perform(Selector(("tapped:")), with: tap)
        XCTAssertEqual(acts, 1, "this tap was aimed at another photo")
        RunLoop.main.run(until: .now + 0.4)
        grid.perform(Selector(("tapped:")), with: tap)
        XCTAssertEqual(acts, 2)
        var left = 0, touches: [Bool] = []
        grid.focusLeft = { left += 1 }
        grid.touched = { touches.append($0) }
        grid.update(stacks: stacks(from: 0), decisions: Decisions(), focus: photos[0].id)
        grid.collectionView.layoutIfNeeded()
        grid.scrollViewWillBeginDragging(grid.collectionView)
        XCTAssertEqual(touches.last, true, "from here on no tile may move")
        grid.collectionView.contentOffset.y = 20
        grid.scrollViewDidEndDecelerating(grid.collectionView)
        XCTAssertEqual(touches.last, false, "at rest the tiles may move again")
        XCTAssertEqual(left, 0, "a part of it is still there")
        grid.collectionView.contentOffset.y = 3000
        grid.scrollViewDidEndDecelerating(grid.collectionView)
        XCTAssertEqual(left, 1)
        grid.scrollViewDidEndDragging(grid.collectionView, willDecelerate: false)
        XCTAssertEqual(left, 2)
    }
}

/// A tap at a place between the bars.
private final class Tap: UITapGestureRecognizer {
    var place = CGPoint.zero
    weak var grid: UIView?
    override func location(in view: UIView?) -> CGPoint { grid!.convert(CGPoint(x: place.x, y: place.y + (grid as! UIScrollView).contentOffset.y), to: view) }
}
