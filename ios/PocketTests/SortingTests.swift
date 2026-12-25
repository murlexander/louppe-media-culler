import XCTest
@testable import Pocket

/// The stroke that every flow shares, and the line of photos the viewer walks along.
final class FlowTouchTests: XCTestCase {
    private let start = CGPoint(x: 200, y: 700)

    /// Moves in small steps, as a finger does, and adds up the photos gone through.
    private func slide(_ touch: inout FlowTouch, from: CGPoint, by: CGVector, steps: Int = 30) -> (photos: Int, end: CGPoint) {
        var photos = 0
        for index in 1...steps {
            let part = CGFloat(index) / CGFloat(steps)
            photos += touch.move(to: CGPoint(x: from.x + by.dx * part, y: from.y + by.dy * part))
        }
        return (photos, CGPoint(x: from.x + by.dx, y: from.y + by.dy))
    }

    func testARestingThumbDoesNothing() {
        var touch = FlowTouch(start: start, direction: 1, steps: true), random = SplitMix(state: 7)
        for _ in 0..<600 {
            let point = CGPoint(x: start.x + .random(in: -4...4, using: &random), y: start.y + .random(in: -4...4, using: &random))
            XCTAssertEqual(touch.move(to: point), 0)
        }
        XCTAssertTrue(touch.isResting)
        XCTAssertNil(touch.verdict)
    }

    func testSlidingAlongTheStripGoesOnePhotoEveryThirtyPoints() {
        var touch = FlowTouch(start: start, direction: 1, steps: true)
        XCTAssertEqual(slide(&touch, from: start, by: CGVector(dx: 150, dy: 0)).photos, 5)
        XCTAssertEqual(touch.offset, 5)
        XCTAssertNil(touch.verdict)
    }

    func testBackIsAsNearAsOn() {
        var on = FlowTouch(start: start, direction: 1, steps: true), back = FlowTouch(start: start, direction: 1, steps: true)
        XCTAssertEqual(slide(&on, from: start, by: CGVector(dx: 23, dy: 0)).photos, 1)
        XCTAssertEqual(slide(&back, from: start, by: CGVector(dx: -23, dy: 0)).photos, -1)
    }

    func testRockingTheThumbFlipsBetweenTwoPhotos() {
        var touch = FlowTouch(start: start, direction: 1, steps: true), point = start, seen: [Int] = []
        for _ in 0..<20 {
            let right = slide(&touch, from: point, by: CGVector(dx: 30, dy: 2), steps: 8)
            seen.append(touch.offset)
            let left = slide(&touch, from: right.end, by: CGVector(dx: -30, dy: -2), steps: 8)
            seen.append(touch.offset)
            point = left.end
        }
        XCTAssertEqual(seen, Array(repeating: [1, 0], count: 20).flatMap(\.self))
        XCTAssertNil(touch.verdict, "flicking marks nothing")
    }

    func testThePhotoFollowsTheFingerTheOtherWay() {
        var touch = FlowTouch(start: start, direction: -1, steps: true)
        XCTAssertEqual(slide(&touch, from: start, by: CGVector(dx: -60, dy: 0)).photos, 2, "a swipe to the left goes on")
    }

    func testAPushNeedsSixtyFourPointsAndComingBackTakesItAway() {
        var touch = FlowTouch(start: start, direction: 1, steps: true)
        var end = slide(&touch, from: start, by: CGVector(dx: 0, dy: -60)).end
        XCTAssertNil(touch.verdict)
        XCTAssertEqual(touch.leaning, .yes, "the sign shows where it points")
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: -6)).end
        XCTAssertEqual(touch.verdict, .yes)
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: 20)).end
        XCTAssertEqual(touch.verdict, .yes, "a little way back keeps it")
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: 10)).end
        XCTAssertNil(touch.verdict)
        _ = slide(&touch, from: end, by: CGVector(dx: 0, dy: 110))
        XCTAssertEqual(touch.verdict, .no, "and down from there is No")
        XCTAssertEqual(touch.offset, 0)
    }

    func testAStrokeThatLeansDecidesAboutThePhotoHeSaw() {
        for lean in stride(from: -40.0, through: 40, by: 8) {
            var touch = FlowTouch(start: start, direction: 1, steps: true)
            let row = slide(&touch, from: start, by: CGVector(dx: 60, dy: 0))
            XCTAssertEqual(row.photos, 2)
            let push = slide(&touch, from: row.end, by: CGVector(dx: lean, dy: -90))
            XCTAssertEqual(touch.verdict, .yes, "lean \(lean)")
            XCTAssertEqual(row.photos + push.photos, 2, "lean \(lean): the photo in view when the push began")
        }
    }

    func testAnArcAlongTheRowStaysARow() {
        var touch = FlowTouch(start: start, direction: 1, steps: true), photos = 0
        for index in 1...60 {
            let x = CGFloat(index) * 4
            photos += touch.move(to: CGPoint(x: start.x + x, y: start.y - 45 * sin(.pi * x / 240)))
        }
        XCTAssertEqual(photos, 8)
        XCTAssertNil(touch.verdict)
        XCTAssertNil(touch.leaning)
    }

    func testAPhotoThatOnlyTakesPushesNeverSteps() {
        var touch = FlowTouch(start: start, direction: -1, steps: false)
        let aside = slide(&touch, from: start, by: CGVector(dx: -200, dy: 6))
        XCTAssertEqual(aside.photos, 0)
        XCTAssertNil(touch.verdict)
        var push = FlowTouch(start: start, direction: -1, steps: false)
        XCTAssertEqual(slide(&push, from: start, by: CGVector(dx: 12, dy: 80)).photos, 0)
        XCTAssertEqual(push.verdict, .no)
    }

    func testAfterAVerdictTakenBackHeCanBrowseAgain() {
        var touch = FlowTouch(start: start, direction: 1, steps: true)
        var end = slide(&touch, from: start, by: CGVector(dx: 0, dy: -70)).end
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: 66)).end
        XCTAssertNil(touch.verdict)
        XCTAssertEqual(slide(&touch, from: end, by: CGVector(dx: 60, dy: 0)).photos, 2)
    }

    func testAThumbAtTheEndOfTheStripLetsThePhotosRunOn() {
        let width: CGFloat = 440
        var touch = FlowTouch(start: CGPoint(x: 220, y: 700), direction: 1, steps: true)
        XCTAssertEqual(touch.runOn(width: width), 0, "not before it has moved")
        let slid = slide(&touch, from: CGPoint(x: 220, y: 700), by: CGVector(dx: 200, dy: 0))
        XCTAssertEqual(slid.photos, 6)
        XCTAssertEqual((0..<5).map { _ in touch.runOn(width: width) }, [1, 1, 1, 1, 1])
        XCTAssertEqual(touch.offset, 11)
        // Back from the edge it stops, and the way back begins there.
        let back = slide(&touch, from: slid.end, by: CGVector(dx: -50, dy: 0))
        XCTAssertEqual(back.photos, -1)
        XCTAssertEqual(touch.runOn(width: width), 0)
        var resting = FlowTouch(start: CGPoint(x: 430, y: 700), direction: 1, steps: true)
        _ = resting.move(to: CGPoint(x: 432, y: 701))
        XCTAssertEqual(resting.runOn(width: width), 0, "a thumb that came down at the end only rests there")
    }

    func testTheEndOfTheListHoldsTheFinger() {
        var touch = FlowTouch(start: start, direction: 1, steps: true)
        let end = slide(&touch, from: start, by: CGVector(dx: 90, dy: 0)).end
        // Only one photo was left.
        touch.blocked(2)
        XCTAssertEqual(touch.offset, 1)
        XCTAssertEqual(slide(&touch, from: end, by: CGVector(dx: -23, dy: 0)).photos, -1, "the way back begins where the finger is")
    }
}

final class ViewerLineTests: XCTestCase {
    private func stacks(_ sizes: [Int]) -> [Stack] {
        var number = 0
        return sizes.map { size in
            Stack(photos: (0..<size).map { _ in defer { number += 1 }; return Photo(id: "p\(number)", date: Date(timeIntervalSince1970: Double(number))) })
        }
    }

    @MainActor func testStacksOfOneAreWalkedLikeAnyOthers() {
        for sizes in [Array(repeating: 1, count: 12), [3, 1, 4, 1, 3]] {
            let viewer = Viewer(scenes: stacks(sizes), photo: "p0")
            XCTAssertEqual(viewer.count, 12)
            var seen = [viewer.photo.id]
            for _ in 0..<11 { XCTAssertEqual(viewer.walk(1), 1); seen.append(viewer.photo.id) }
            XCTAssertEqual(seen, (0..<12).map { "p\($0)" })
            XCTAssertEqual(viewer.walk(1), 0, "the last photo is the end")
            XCTAssertEqual(viewer.walk(-20), -11)
            XCTAssertEqual(viewer.photo.id, "p0")
            XCTAssertEqual(viewer.walk(-1), 0, "and the first one too")
            for place in 0..<12 {
                viewer.go(to: place)
                XCTAssertEqual(viewer.place, place)
                XCTAssertEqual(viewer.photo.id, viewer.id(at: place))
            }
        }
    }

    @MainActor func testTwentyFlicksOnAndBackEndWhereTheyBegan() {
        let viewer = Viewer(scenes: stacks([2, 1, 1, 5, 1]), photo: "p4")
        for _ in 0..<20 { viewer.walk(1); XCTAssertEqual(viewer.photo.id, "p5"); viewer.walk(-1); XCTAssertEqual(viewer.photo.id, "p4") }
    }

    @MainActor func testTheNextUnmarkedPhotoIsFoundAfterTheOneInView() {
        let viewer = Viewer(scenes: stacks([1, 1, 1, 1, 1]), photo: "p1")
        let marked: Set = ["p2", "p3"]
        XCTAssertEqual(viewer.place(after: viewer.place) { !marked.contains($0) }, 4)
        XCTAssertNil(viewer.place(after: 4) { _ in true })
    }

    @MainActor func testALineThatChangesKeepsThePhoto() {
        let viewer = Viewer(scenes: stacks([1, 1, 1, 1]), photo: "p2")
        // The same photos, now grouped.
        let all = stacks([1, 1, 1, 1]).flatMap(\.photos)
        viewer.update([Stack(photos: Array(all[0...2])), Stack(photos: [all[3]])])
        XCTAssertEqual(viewer.photo.id, "p2")
        XCTAssertEqual(viewer.place, 2)
        XCTAssertEqual(viewer.count, 4)
    }
}

final class PreloaderTests: XCTestCase {
    func testNearestFirstAndMoreInTheDirectionHeMoves() {
        XCTAssertEqual(Preloader.order(around: 10, count: 100, heading: 1), [11, 9, 12, 8, 13, 14, 15])
        XCTAssertEqual(Preloader.order(around: 10, count: 100, heading: -1), [9, 11, 8, 12, 7, 6, 5])
    }

    func testNothingIsReadBeyondTheEnds() {
        XCTAssertEqual(Preloader.order(around: 0, count: 3, heading: 1), [1, 2])
        XCTAssertEqual(Preloader.order(around: 2, count: 3, heading: 1), [1, 0])
        XCTAssertEqual(Preloader.order(around: 0, count: 1, heading: -1), [])
    }

    func testTheWindowStaysSmall() {
        for place in 0..<50 {
            XCTAssertLessThanOrEqual(Preloader.order(around: place, count: 50, heading: place % 2 == 0 ? 1 : -1).count, Preloader.ahead + Preloader.behind)
        }
    }
}

final class FlowNameTests: XCTestCase {
    func testEveryFlowHasAPlainNameAndOneHint() {
        XCTAssertEqual(Flow.allCases.map(\.name), ["Dial", "Tap", "Swipe", "Buttons"])
        for flow in Flow.allCases {
            XCTAssertLessThanOrEqual(flow.name.split(separator: " ").count, 2)
            XCTAssertFalse(flow.hint.isEmpty)
            XCTAssertLessThan(flow.hint.count, 90, flow.hint)
        }
        XCTAssertTrue(Flow.swipe.movesOn)
        XCTAssertFalse(Flow.dial.pushesPhoto, "on the dial the photo only zooms")
    }
}
