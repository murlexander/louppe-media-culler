import UIKit
import XCTest
@testable import Pocket

/// The grid with one photo in a row.
@MainActor final class FeedTests: XCTestCase {
    /// Upright, square, wide, a panorama, a tall screenshot and one whose size is not known.
    private static let shapes = [(3000, 4000), (4000, 4000), (4000, 3000), (12_000, 2000), (1179, 2556), (6000, 4000), (0, 0)]
    private let photos = (0..<700).map { index in
        let shape = shapes[index % shapes.count]
        return Photo(id: "card:FEED-\(index)", date: Date(timeIntervalSince1970: 1_767_225_600) + Double(index) * 600, width: shape.0, height: shape.1)
    }

    private func open(_ size: CGSize, density: Int, _ check: (GridController, UIWindow, [Scan.Day]) throws -> Void) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), grid = GridController(density: density)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = grid
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let scan = Scan(source: Source(id: "x", kind: .album("x"), title: "", dates: "", photos: photos), decisions: Decisions())
        grid.update(days: scan.days, decisions: Decisions(), focus: nil)
        grid.collectionView.layoutIfNeeded()
        try check(grid, window, scan.days)
    }

    private func all(_ days: [Scan.Day]) -> [IndexPath] { days.indices.flatMap { section in days[section].stacks.indices.map { IndexPath(item: $0, section: section) } } }

    /// A key marks the photo in the frame, so the frame must not stay on one that he has scrolled away from.
    func testTheKeyboardFrameEndsWhenItsPhotoIsOutOfSight() throws {
        try open(CGSize(width: 744, height: 1133), density: 3) { grid, _, days in
            var left = 0
            grid.focusLeft = { left += 1 }
            grid.update(days: days, decisions: Decisions(), focus: days[0].stacks[0].id)
            grid.collectionView.contentOffset.y = 20
            grid.scrollViewDidEndDecelerating(grid.collectionView)
            XCTAssertEqual(left, 0, "a part of it is still there")
            grid.collectionView.contentOffset.y = 3000
            grid.scrollViewDidEndDecelerating(grid.collectionView)
            XCTAssertEqual(left, 1)
            grid.scrollViewDidEndDragging(grid.collectionView, willDecelerate: false)
            XCTAssertEqual(left, 2)
        }
    }

    func testEachPhotoHasItsOwnShapeAndIsWhole() throws {
        for size in [CGSize(width: 402, height: 874), CGSize(width: 874, height: 402), CGSize(width: 744, height: 1133), CGSize(width: 1133, height: 744)] {
            try open(size, density: GridController.feed) { grid, _, days in
                let layout = try XCTUnwrap(grid.collectionView.collectionViewLayout as? GridLayout), width = grid.collectionView.bounds.width, height = grid.collectionView.bounds.height
                var bottom: CGFloat = 0
                for index in all(days) {
                    let frame = layout.frame(at: index), ratio = days[index.section].stacks[index.item].photos[0].aspectRatio
                    XCTAssertGreaterThanOrEqual(frame.minY, bottom, "\(index) lies on the photo above it")
                    bottom = frame.maxY
                    XCTAssertEqual(frame.midX, width / 2, accuracy: 1)
                    XCTAssertEqual(frame.width / frame.height, ratio, accuracy: ratio * 0.02, "\(size) \(index)")
                    XCTAssertLessThanOrEqual(frame.height, height * 0.85 + 1)
                    XCTAssertTrue(abs(frame.width - width) <= 1 || frame.height > height * 0.85 - 1, "as large as it can be")
                }
                XCTAssertLessThanOrEqual(bottom, layout.collectionViewContentSize.height)
                // What the list asks for is found by halving, and must be what lies there.
                for y in stride(from: -200, to: layout.collectionViewContentSize.height + 200, by: 1777) {
                    let rect = CGRect(x: 0, y: y, width: width, height: height)
                    let found = Set((layout.layoutAttributesForElements(in: rect) ?? []).filter { $0.representedElementCategory == .cell }.map(\.indexPath))
                    XCTAssertTrue(found.isSuperset(of: all(days).filter { layout.frame(at: $0).intersects(rect) }), "\(size) at \(y)")
                    XCTAssertLessThan(found.count, 40, "and not the whole day")
                }
            }
        }
    }

    func testStepsAreAllDifferentAndEndAtOnePhoto() {
        for width in [320.0, 375, 402, 440, 744, 874, 1133] {
            var density = GridController.densities.last!, columns = [GridController.columns(density, width: width)]
            while let next = GridController.density(after: density, larger: true, width: width) {
                density = next
                columns.append(GridController.columns(density, width: width))
            }
            XCTAssertEqual(density, GridController.feed)
            XCTAssertEqual(columns, columns.sorted(by: >)); XCTAssertEqual(Set(columns).count, columns.count, "\(width): \(columns)")
            // An iPad on its side goes from three to one.
            XCTAssertTrue(columns.suffix(2) == [2, 1] || width > 1000 && columns.suffix(2) == [3, 1], "\(width): \(columns)")
            XCTAssertNil(GridController.density(after: GridController.feed, larger: true, width: width))
            while let next = GridController.density(after: density, larger: false, width: width) { density = next }
            XCTAssertEqual(GridController.columns(density, width: width), columns[0], "and the whole way back")
        }
    }

    /// Going to one photo in a row and back must not lose his place in a long trip.
    func testThePhotoInTheMiddleStays() throws {
        try open(CGSize(width: 402, height: 874), density: GridController.usualDensity) { grid, window, days in
            UIView.setAnimationsEnabled(false)
            defer { UIView.setAnimationsEnabled(true) }
            let list = try XCTUnwrap(grid.collectionView)
            list.contentOffset.y = list.contentSize.height / 2
            list.layoutIfNeeded()
            let visible = list.indexPathsForVisibleItems.sorted(), index = try XCTUnwrap(visible.isEmpty ? nil : visible[visible.count / 2])
            for density in [GridController.feed, GridController.usualDensity] {
                grid.setDensity(density, around: CGPoint(x: list.layoutAttributesForItem(at: index)!.frame.midX, y: list.layoutAttributesForItem(at: index)!.frame.midY))
                list.layoutIfNeeded()
                XCTAssertTrue(list.indexPathsForVisibleItems.contains(index), "\(density)")
            }
            XCTAssertEqual(grid.density, GridController.usualDensity)
        }
    }

    /// Dragging the lower edge of an iPad window changes how high the photos above may be.
    func testANewWindowHeightKeepsThePlace() throws {
        for (from, to) in [(1100.0, 800.0), (800, 1100)] {
            try open(CGSize(width: 744, height: from), density: GridController.feed) { grid, window, _ in
                let list = try XCTUnwrap(grid.collectionView)
                list.contentOffset.y = list.contentSize.height / 2
                list.layoutIfNeeded()
                let visible = list.indexPathsForVisibleItems.sorted(), index = visible[visible.count / 2]
                window.frame.size.height = to
                window.layoutIfNeeded(); list.layoutIfNeeded()
                XCTAssertEqual(list.bounds.height, to)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains(index), "\(from) to \(to): \(index) is not in \(list.indexPathsForVisibleItems.sorted())")
            }
        }
    }

    /// A mark changes the tile and nothing around it.
    func testAMarkMovesNothing() throws {
        try open(CGSize(width: 402, height: 874), density: GridController.feed) { grid, _, days in
            let list = try XCTUnwrap(grid.collectionView)
            list.contentOffset.y = 5000
            list.layoutIfNeeded()
            let before = list.indexPathsForVisibleItems.sorted().map { list.layoutAttributesForItem(at: $0)!.frame }, offset = list.contentOffset
            var decisions = Decisions()
            decisions.mark([days[0].stacks[8].id], .no)
            grid.update(days: days, decisions: decisions, focus: nil)
            list.layoutIfNeeded()
            XCTAssertEqual(list.contentOffset, offset)
            XCTAssertEqual(list.indexPathsForVisibleItems.sorted().map { list.layoutAttributesForItem(at: $0)!.frame }, before)
        }
    }
}
