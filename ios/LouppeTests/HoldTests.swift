import CoreGraphics
import XCTest
@testable import Louppe

/// A photo held in the grid is marked or deleted by a slide. No mark without intent: these are the touches
/// that must choose nothing, and the plain ones that must choose what they point at.
final class HoldTests: XCTestCase {
    private typealias Path = [(point: CGPoint, time: Double)]

    func testOnlyAPlainSlideChooses() {
        let room = CGRect(x: 10, y: 70, width: 382, height: 762)
        // Tiles in the middle, at both edges, in the top row and as wide as the screen, pressed in their middle and near a corner.
        for tile in [CGRect(x: 134, y: 400, width: 134, height: 134), CGRect(x: 0, y: 170, width: 134, height: 134), CGRect(x: 268, y: 640, width: 134, height: 134), CGRect(x: 0, y: 300, width: 402, height: 268)] {
            for origin in [CGPoint(x: tile.midX, y: tile.midY), CGPoint(x: tile.minX + 12, y: tile.maxY - 12)] {
                let targets = HoldLayout(tile: tile, ratio: 1.5, room: room, bar: 160, choices: HoldChoice.allCases).elements
                // The row stands under a photo at the top, and everything about it is turned upside down.
                let up: CGFloat = targets[0].frame.midY < tile.midY ? 1 : -1
                XCTAssertEqual(up, tile.minY == 170 ? -1 : 1, "the side of the row, tile \(tile.origin)")
                func end(_ path: Path) -> HoldTouch.Outcome {
                    var touch = HoldTouch(origin: origin, targets: targets)
                    for (point, time) in path { touch.move(to: point, after: time) }
                    return touch.lifted
                }
                /// A slide from where the finger was, so far in a direction, in degrees from the right and towards the row.
                func slide(_ degrees: Double, _ length: CGFloat, from start: Double = 0.3, to finish: Double = 0.8) -> Path {
                    (1...24).map { step in
                        let part = CGFloat(step) / 24, way = length * part
                        return (CGPoint(x: origin.x + way * cos(degrees * .pi / 180), y: origin.y - up * way * sin(degrees * .pi / 180)), start + (finish - start) * Double(part))
                    }
                }
                let name = "tile \(tile.origin) pressed at \(origin)"
                for degrees in stride(from: 0.0, to: 360, by: 15) {
                    // A thumb that rests is never still, and stays open for a tap.
                    XCTAssertEqual(end(slide(degrees, 22)), .stay, "a tremble towards \(degrees), \(name)")
                    // To the left is No and to the right is Yes, also at once. The grid does not scroll that way.
                    if abs(cos(degrees * .pi / 180)) > 0.8 {
                        let meant = HoldTouch.Outcome.choose(cos(degrees * .pi / 180) < 0 ? .no : .yes)
                        for path in [slide(degrees, 60, from: 0, to: 0.12), slide(degrees, 160, from: 0, to: 0.19), slide(degrees, 700)] { XCTAssertEqual(end(path), meant, "\(path.last!) towards \(degrees), \(name)") }
                        continue
                    }
                    // Before he has seen them, nothing is his choice.
                    XCTAssertEqual(end(slide(degrees, 160, from: 0, to: 0.19)), .close, "a slide in the first moment towards \(degrees), \(name)")
                    // A thumb that rested and scrolls on was moving before the elements were there.
                    XCTAssertEqual(end(slide(degrees, 160, from: 0.02, to: 0.5)), .close, "a slide that began at once towards \(degrees), \(name)")
                    // A thumb that scrolls goes far.
                    XCTAssertEqual(end(slide(degrees, 700)), .close, "a long slide towards \(degrees), \(name)")
                }
                // Away from the row.
                for degrees in [225.0, 270, 315] { for length in [60.0, 120, 240] { XCTAssertEqual(end(slide(degrees, length)), .close, "\(length) points towards \(degrees), \(name)") } }
                // To an element.
                for target in targets {
                    let path: Path = (1...24).map { (CGPoint(x: origin.x + (target.frame.midX - origin.x) * CGFloat($0) / 24, y: origin.y + (target.frame.midY - origin.y) * CGFloat($0) / 24), 0.3 + Double($0) / 48) }
                    XCTAssertEqual(end(path), .choose(target.choice), "to \(target.choice), \(name)")
                }
                // From under the middle of No and Yes: straight towards them is neither, and a little to a side is that one,
                // long before the finger is there.
                var touch = HoldTouch(origin: CGPoint(x: (targets[0].frame.midX + targets[1].frame.midX) / 2, y: targets[0].frame.midY + up * 140), targets: targets)
                for (side, meant) in [(0.0, HoldTouch.Outcome.close), (-22, .choose(.no)), (22, .choose(.yes))] {
                    for step in 1...24 { touch.move(to: CGPoint(x: touch.origin.x + side * CGFloat(step) / 24, y: touch.origin.y - up * 70 * CGFloat(step) / 24), after: 0.3 + Double(step) / 48) }
                    XCTAssertEqual(touch.lifted, meant, "70 points towards the row and \(side) aside, \(name)")
                }
                // Delete has to be reached. Straight towards it is how a thumb scrolls in the right column.
                touch = HoldTouch(origin: CGPoint(x: targets[2].frame.midX, y: targets[2].frame.midY + up * 140), targets: targets)
                for step in 1...24 { touch.move(to: CGPoint(x: touch.origin.x, y: touch.origin.y - up * 80 * CGFloat(step) / 24), after: 0.3 + Double(step) / 48) }
                XCTAssertEqual(touch.lifted, .close, "80 points towards Delete, \(name)")
            }
        }
    }
}
