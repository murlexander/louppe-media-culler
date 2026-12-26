import XCTest
@testable import Pocket

/// A finger that reports every sixtieth of a second, for strokes where the time makes no difference.
private struct Stroking {
    var touch: FlowTouch
    private var time: TimeInterval = 0

    init(at start: CGPoint, on place: FlowTouch.Place = .strip, below: CGFloat = .infinity) { touch = FlowTouch(at: start, on: place, below: below) }

    mutating func move(to point: CGPoint, speed: CGFloat? = 0, after: TimeInterval = 1 / 60) -> Int {
        time += after
        return touch.move(to: point, speed: speed, at: time)
    }
    mutating func runOn(width: CGFloat) -> Int { touch.runOn(width: width) }
    mutating func blocked(_ lost: Int) { touch.blocked(lost) }
    var verdict: Decision? { touch.verdict }
    var leaning: Decision? { touch.leaning }
    var offset: Int { touch.offset }
}

/// The stroke on the strip and on the photo, and the line of photos the viewer walks along.
final class FlowTouchTests: XCTestCase {
    private let start = CGPoint(x: 200, y: 700)

    /// Moves in small steps, as a finger does, and adds up the photos gone through.
    private func slide(_ touch: inout Stroking, from: CGPoint, by: CGVector, steps: Int = 30) -> (photos: Int, end: CGPoint) {
        var photos = 0
        for index in 1...steps {
            let part = CGFloat(index) / CGFloat(steps)
            photos += touch.move(to: CGPoint(x: from.x + by.dx * part, y: from.y + by.dy * part))
        }
        return (photos, CGPoint(x: from.x + by.dx, y: from.y + by.dy))
    }

    func testARestingThumbDoesNothing() {
        var touch = Stroking(at: start), random = SplitMix(state: 7)
        for _ in 0..<600 {
            let point = CGPoint(x: start.x + .random(in: -4...4, using: &random), y: start.y + .random(in: -4...4, using: &random))
            XCTAssertEqual(touch.move(to: point), 0)
        }
        XCTAssertTrue(touch.touch.isResting)
        XCTAssertNil(touch.verdict)
    }

    func testSlidingAlongTheStripGoesOnePhotoEveryThirtyPoints() {
        var touch = Stroking(at: start)
        XCTAssertEqual(slide(&touch, from: start, by: CGVector(dx: -150, dy: 0)).photos, 5)
        XCTAssertEqual(touch.offset, 5)
        XCTAssertNil(touch.verdict)
    }

    func testBackIsAsNearAsOn() {
        var on = Stroking(at: start), back = Stroking(at: start)
        XCTAssertEqual(slide(&on, from: start, by: CGVector(dx: -23, dy: 0)).photos, 1)
        XCTAssertEqual(slide(&back, from: start, by: CGVector(dx: 23, dy: 0)).photos, -1)
    }

    func testRockingTheThumbFlipsBetweenTwoPhotos() {
        var touch = Stroking(at: start), point = start, seen: [Int] = []
        for _ in 0..<20 {
            let left = slide(&touch, from: point, by: CGVector(dx: -30, dy: 2), steps: 8)
            seen.append(touch.offset)
            let right = slide(&touch, from: left.end, by: CGVector(dx: 30, dy: -2), steps: 8)
            seen.append(touch.offset)
            point = right.end
        }
        XCTAssertEqual(seen, Array(repeating: [1, 0], count: 20).flatMap(\.self))
        XCTAssertNil(touch.verdict, "flicking marks nothing")
    }

    func testAPushUpNeedsSixtyFourPointsAndComingBackTakesItAway() {
        var touch = Stroking(at: start)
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
            var touch = Stroking(at: start)
            let row = slide(&touch, from: start, by: CGVector(dx: -60, dy: 0))
            XCTAssertEqual(row.photos, 2)
            let push = slide(&touch, from: row.end, by: CGVector(dx: lean, dy: -90))
            XCTAssertEqual(touch.verdict, .yes, "lean \(lean)")
            XCTAssertEqual(row.photos + push.photos, 2, "lean \(lean): the photo in view when the push began")
        }
    }

    /// A thumb that swings aside as it sets off, up or down at up to 35 degrees, in every mix of arc,
    /// length and speed. The mark is for the photo he saw, and a flick stays a flick.
    func testAThumbThatSwingsAsideMarksThePhotoHeSaw() {
        var random = SplitMix(state: 11)
        func play(_ dx: Double, _ dy: Double, arc: Double, hook: Double, milliseconds: Double) -> FlowTouch {
            var touch = FlowTouch(at: start, on: .strip)
            let count = Int(milliseconds / 1000 * 120), long = hypot(dx, dy)
            for index in 1...count {
                let t = Double(index) / Double(count), s = t * t * (3 - 2 * t)
                let aside = arc * sin(.pi * s) + hook * min(1, s / 0.12) * (1 - max(0, (s - 0.12) / 0.88))
                let point = CGPoint(x: start.x + dx * s - dy / long * aside + .random(in: -0.4...0.4, using: &random), y: start.y + dy * s + dx / long * aside + .random(in: -0.4...0.4, using: &random))
                _ = touch.move(to: point, speed: nil, at: Double(index) / 120)
            }
            return touch
        }
        for angle in [0.0, 15, 25, 35] {
            var pushes = 0, wrong = 0, marks = 0, flicks = 0, gone = 0, mistaken = 0
            let along = cos(angle * .pi / 180), aside = sin(angle * .pi / 180)
            for up in [-1.0, 1] { for side in [-1.0, 1] { for arc in [-20.0, 0, 20] { for milliseconds in [90.0, 160, 300] {
                for hook in [-22.0, -14, 0, 14, 22] { for long in [90.0, 120, 170] {
                    let touch = play(side * aside * long, up * along * long, arc: arc, hook: hook, milliseconds: milliseconds)
                    pushes += 1
                    if touch.verdict != nil { marks += 1; if touch.offset != 0 { wrong += 1 } }
                } }
                for hook in [-8.0, 0, 8] { for long in [40.0, 90, 150] {
                    let touch = play(side * along * long, up * aside * long, arc: arc, hook: hook, milliseconds: milliseconds)
                    flicks += 1
                    if touch.offset != 0 { gone += 1 }
                    if touch.verdict != nil { mistaken += 1 }
                } }
            } } } }
            print("NOTE \(Int(angle)) degrees: \(wrong) of \(pushes) pushes mark a neighbour, \(marks) mark; \(gone) of \(flicks) flicks go on, \(mistaken) mark")
            XCTAssertLessThanOrEqual(Double(wrong) / Double(pushes), angle < 20 ? 0 : 0.03, "\(angle)")
            XCTAssertGreaterThan(Double(marks) / Double(pushes), 0.85, "\(angle)")
            if angle < 20 {
                XCTAssertGreaterThan(Double(gone) / Double(flicks), 0.9, "\(angle)")
                XCTAssertEqual(mistaken, 0, "\(angle)")
            }
        }
    }

    /// One photo on, looked at, and then a push: the mark is for that one. The same without the look is for the one before.
    func testAPhotoHeLookedAtIsTheOneHeMarks() {
        for (look, photos) in [(0.4, 1), (0.02, 0)] {
            var touch = FlowTouch(at: start, on: .strip), time = 0.0
            for step in 1...6 { time += 0.01; _ = touch.move(to: CGPoint(x: start.x - CGFloat(step) * 4, y: start.y), speed: nil, at: time) }
            XCTAssertEqual(touch.offset, 1)
            time += look
            for step in 1...12 { time += 0.008; _ = touch.move(to: CGPoint(x: start.x - 24, y: start.y - CGFloat(step) * 7), speed: nil, at: time) }
            XCTAssertEqual(touch.verdict, .yes)
            XCTAssertEqual(touch.offset, photos, "after \(look) s")
        }
    }

    func testAnArcAlongTheRowStaysARow() {
        var touch = Stroking(at: start), photos = 0
        for index in 1...60 {
            let x = CGFloat(index) * 4
            photos += touch.move(to: CGPoint(x: start.x - x, y: start.y - 45 * sin(.pi * x / 240)))
        }
        XCTAssertEqual(photos, 8)
        XCTAssertNil(touch.verdict)
        XCTAssertNil(touch.leaning)
    }

    func testAfterAVerdictTakenBackHeCanBrowseAgain() {
        var touch = Stroking(at: start)
        var end = slide(&touch, from: start, by: CGVector(dx: 0, dy: -70)).end
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: 66)).end
        XCTAssertNil(touch.verdict)
        XCTAssertEqual(slide(&touch, from: end, by: CGVector(dx: -60, dy: 0)).photos, 2)
    }

    // MARK: From the place where the finger landed

    /// One piece of a stroke, from where the last one ended: so far, in so many milliseconds, with the
    /// middle `arc` points aside, or a rest.
    private struct Piece: Equatable {
        var dx = 0.0, dy = 0.0, ms: Double, arc = 0.0
    }

    /// Plays the pieces with the tremor of a hand. Answers the touch, and the photo in view before the last piece.
    private func play(_ pieces: [Piece], on place: FlowTouch.Place = .strip, room: CGFloat = 200, seed: UInt64 = 5) -> (touch: FlowTouch, seen: Int, armed: Bool) {
        var touch = FlowTouch(at: start, on: place, below: room), random = SplitMix(state: seed), from = start, time = 0.0, seen = 0, armed = false
        for piece in pieces {
            seen = touch.offset
            let count = max(3, Int(piece.ms * 0.12)), long = max(1, hypot(piece.dx, piece.dy))
            for index in 1...count {
                let t = Double(index) / Double(count), s = t * t * (3 - 2 * t), aside = piece.arc * sin(.pi * s)
                time += 1 / 120
                _ = touch.move(to: CGPoint(x: from.x + piece.dx * s - piece.dy / long * aside + .random(in: -0.4...0.4, using: &random),
                                           y: from.y + piece.dy * s + piece.dx / long * aside + .random(in: -0.4...0.4, using: &random)), speed: nil, at: time)
                armed = armed || touch.verdict != nil
            }
            from = CGPoint(x: from.x + piece.dx, y: from.y + piece.dy)
        }
        return (touch, seen, armed)
    }

    /// Yes and No count from the height at which the finger landed, also after it has slid through many photos.
    func testYesAndNoCountFromWhereTheFingerLanded() {
        let look = Piece(ms: 300)
        let strokes: [(name: String, pieces: [Piece], verdict: Decision?)] = [
            ("straight up", [Piece(dy: -72, ms: 180)], .yes),
            ("straight down", [Piece(dy: 56, ms: 180)], .no),
            ("a long slide, then up", [Piece(dx: -300, ms: 700), look, Piece(dy: -72, ms: 180)], .yes),
            ("a long slide, then down", [Piece(dx: 300, ms: 700), look, Piece(dy: 56, ms: 180)], .no),
            ("a slide that rose by 40, then 30 more", [Piece(dx: -240, dy: -40, ms: 600), look, Piece(dy: -32, ms: 180)], .yes),
            ("a slide that sank by 25, then 30 more", [Piece(dx: -240, dy: 25, ms: 600), look, Piece(dy: 32, ms: 180)], .no),
            ("a slide that rose by 40, then back to the landing", [Piece(dx: -240, dy: -40, ms: 600), look, Piece(dy: 40, ms: 180)], nil),
            ("a slide that rose by 40, then 40 below the landing", [Piece(dx: -240, dy: -40, ms: 600), look, Piece(dy: 80, ms: 250)], nil),
            ("a slide that rose by 40, then 56 below the landing", [Piece(dx: -240, dy: -40, ms: 600), look, Piece(dy: 96, ms: 250)], .no),
            ("a slide that sank by 40, then 50 above the landing", [Piece(dx: -240, dy: 40, ms: 600), look, Piece(dy: -90, ms: 250)], nil),
            ("a slide that sank by 40, then 74 above the landing", [Piece(dx: -240, dy: 40, ms: 600), look, Piece(dy: -114, ms: 250)], .yes),
            ("a slide that rose past the reach", [Piece(dx: -300, dy: -80, ms: 700), look], nil),
            ("a slide that sank past the reach, and then up a little", [Piece(dx: -300, dy: 80, ms: 700), look, Piece(dy: -28, ms: 150)], nil),
            ("up and back", [Piece(dy: -90, ms: 180), Piece(dy: 90, ms: 180)], nil),
            ("up, back and down", [Piece(dy: -90, ms: 180), Piece(dy: 146, ms: 300)], .no),
            ("up, with a hook aside at the end", [Piece(dy: -80, ms: 180), Piece(dx: 60, dy: -4, ms: 120)], .yes),
            ("down at a slant", [Piece(dx: 36, dy: 60, ms: 180)], .no),
        ]
        for (name, pieces, verdict) in strokes {
            for seed in 1...8 {
                let played = play(pieces, seed: UInt64(seed))
                XCTAssertEqual(played.touch.verdict, verdict, name)
                if pieces.contains(look), verdict != nil { XCTAssertEqual(played.touch.offset, played.seen, "\(name): the photo he looked at") }
            }
        }
    }

    /// Back at the height of the landing he slides on, and no way that he goes is lost.
    func testFromTheHeightOfTheLandingHeSlidesOn() {
        for up in [-90.0, 75] {
            let played = play([Piece(dx: -150, dy: 20, ms: 400), Piece(ms: 300), Piece(dy: up - 20, ms: 200), Piece(dy: -up, ms: 200), Piece(dx: -90, ms: 300)])
            XCTAssertEqual(played.touch.offset - played.seen, 3, "up \(up)")
            XCTAssertNil(played.touch.verdict)
        }
    }

    // MARK: The review of 440700a

    /// M1. The ticks follow the thumb: sliding left goes on, and a right thumb has the whole strip for it.
    func testOnTheStripSlidingLeftGoesOn() {
        var on = Stroking(at: CGPoint(x: 380, y: 700)), back = Stroking(at: start)
        XCTAssertEqual(slide(&on, from: CGPoint(x: 380, y: 700), by: CGVector(dx: -300, dy: 0), steps: 100).photos, 10, "from near the right edge")
        XCTAssertEqual(slide(&back, from: start, by: CGVector(dx: 60, dy: 0)).photos, -2, "and right goes back")
    }

    /// M2. Down is nearer than up, and where the screen ends under the thumb it is nearer still.
    func testAPushDownIsShorterAndFitsTheRoomUnderTheThumb() {
        var touch = Stroking(at: start)
        var end = slide(&touch, from: start, by: CGVector(dx: 0, dy: 46)).end
        XCTAssertNil(touch.verdict)
        XCTAssertEqual(touch.leaning, .no)
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: 3)).end
        XCTAssertEqual(touch.verdict, .no, "48 points down")
        end = slide(&touch, from: end, by: CGVector(dx: 0, dy: -19)).end
        XCTAssertEqual(touch.verdict, .no, "a little way back keeps it")
        _ = slide(&touch, from: end, by: CGVector(dx: 0, dy: -4))
        XCTAssertNil(touch.verdict, "back at 28 it is gone")
        var up = Stroking(at: start)
        _ = slide(&up, from: start, by: CGVector(dx: 0, dy: -60))
        XCTAssertNil(up.verdict, "up still needs 64")

        // A phone on its side: the middle of the strip is 45 points above the edge of the screen.
        var low = Stroking(at: start, below: 45)
        XCTAssertEqual(low.touch.reachDown, 34)
        XCTAssertLessThan(low.touch.releaseDown, low.touch.reachDown)
        _ = slide(&low, from: start, by: CGVector(dx: 0, dy: 36))
        XCTAssertEqual(low.verdict, .no, "No can be reached before the screen ends")
        for room in stride(from: 0.0, through: 200, by: 5) {
            let touch = FlowTouch(at: start, on: .strip, above: room, below: room)
            for (reach, usual) in [(touch.reachDown, FlowTouch.reachDown), (touch.reachUp, FlowTouch.reachUp)] {
                XCTAssertGreaterThanOrEqual(reach, FlowTouch.leastReach, "never so short that it marks by accident")
                XCTAssertLessThanOrEqual(reach, usual)
                if room >= FlowTouch.leastRoom { XCTAssertLessThanOrEqual(reach, room - 6, "room \(room)") }
            }
            XCTAssertGreaterThan(touch.releaseDown, 8)
        }
        // The lowest place of a strip that stands at the edge of the screen.
        var lowest = Stroking(at: start, below: FlowTouch.leastRoom)
        _ = slide(&lowest, from: start, by: CGVector(dx: 2, dy: FlowTouch.leastRoom - 4))
        XCTAssertEqual(lowest.verdict, .no)
    }

    /// On the photo a push marks once another photo came in the same touch, by the rules of the strip. Before
    /// that, down closes and up does nothing.
    func testOnThePhotoAPushMarksOnlyAfterASlide() {
        let look = Piece(ms: 300), up = Piece(dy: -80, ms: 180), down = Piece(dy: 64, ms: 180), pull = Piece(dy: 160, ms: 300)
        let strokes: [(name: String, pieces: [Piece], verdict: Decision?, closes: Bool)] = [
            ("one on, then up", [Piece(dx: -40, ms: 200), look, up], .yes, false),
            ("one on, then down", [Piece(dx: -40, ms: 200), look, down], .no, false),
            ("a quick swipe, then down", [Piece(dx: -180, ms: 150), look, down], .no, false),
            ("many back, then up", [Piece(dx: 300, ms: 900), look, up], .yes, false),
            ("one on and one back, then down", [Piece(dx: -40, ms: 200), look, Piece(dx: 40, ms: 200), look, down], .no, false),
            ("one on, then up and back", [Piece(dx: -40, ms: 200), look, up, Piece(dy: 80, ms: 180)], nil, false),
            ("one on, then far down and back", [Piece(dx: -40, ms: 200), look, pull, Piece(dy: -160, ms: 300)], nil, false),
            ("down", [pull], nil, true),
            ("down a little", [Piece(dy: 60, ms: 400), look], nil, false),
            ("down, then aside", [pull, Piece(dx: -200, ms: 300)], nil, true),
            ("down, aside and up", [Piece(dy: 120, ms: 250), Piece(dx: -150, ms: 300), look, Piece(dy: -260, ms: 300)], nil, false),
            ("up", [Piece(dy: -200, ms: 250)], nil, false),
            ("up, then down past the landing", [up, Piece(dy: 260, ms: 400)], nil, false),
            // The thumb only swung aside as it set off, and nobody has seen the photo that flashed by.
            ("a hook of one photo, then down at once", [Piece(dx: -26, ms: 50), pull], nil, true),
        ]
        for (name, pieces, verdict, closes) in strokes { for seed in 1...8 {
            let played = play(pieces, on: .photo, seed: UInt64(seed))
            XCTAssertEqual(played.touch.verdict, verdict, name)
            XCTAssertEqual(played.touch.closes(speed: 0), closes, name)
            XCTAssertFalse(played.touch.isClosing && (played.armed || played.touch.offset != 0), "\(name): one or the other")
            if verdict != nil { XCTAssertEqual(played.touch.offset, played.seen, "\(name): the photo he looked at") }
        } }
        // A short pull that is quick closes too.
        XCTAssertTrue(play([Piece(dy: 60, ms: 90)], on: .photo).touch.closes(speed: 700))
        // The photos ran on under a thumb at the edge of the photo, and a swipe from there does not lose them.
        var touch = Stroking(at: CGPoint(x: 220, y: 500), on: .photo)
        XCTAssertEqual(swipe(&touch, from: CGPoint(x: 220, y: 500), by: -200, speed: 1500).photos, 1)
        XCTAssertEqual((1...9).map { _ in touch.runOn(width: 440) }.reduce(0, +), 2)
        XCTAssertEqual(touch.move(to: CGPoint(x: 19, y: 500), speed: nil), 0)
        XCTAssertEqual(slide(&touch, from: CGPoint(x: 19, y: 500), by: CGVector(dx: 0, dy: -70)).photos, 0)
        XCTAssertEqual(touch.verdict, .yes)
    }

    // MARK: Accidents

    /// A finger that lands anywhere on six screens, from a phone to a 13-inch iPad. StrokeSimulation has the strokes.
    func testNoSlideMarksOrClosesByAccident() {
        for place in [FlowTouch.Place.photo, .strip] {
            for degrees in [0.0, 10, 20, 30, 35] {
                let slides = StrokeSimulation.slides(degrees, on: place)
                print("NOTE \(place), slides at \(Int(degrees))°: \(slides.strokes), \(slides.marked) marked, \(slides.closed) closed, \(slides.still) without a photo")
                XCTAssertEqual(slides.shown, 0, "\(place) at \(degrees)")
                if degrees <= 30 { XCTAssertEqual(slides.closed + slides.still, 0, "\(place) at \(degrees)") }
            }
            let swings = StrokeSimulation.swings(on: place)
            print("NOTE \(place), swings: \(swings.strokes), \(swings.marked) marked, \(swings.closed) closed")
            XCTAssertEqual(swings.shown + swings.closed + swings.still, 0, "\(place)")
        }
        for degrees in [0.0, 15, 30, 40] {
            let ups = StrokeSimulation.plain(up: true, degrees, on: .photo), downs = StrokeSimulation.plain(up: false, degrees, on: .photo)
            print("NOTE plain at \(Int(degrees))°: \(ups.strokes) up, \(ups.marked) marked, \(ups.closed) closed; \(downs.strokes) down, \(downs.marked) marked, \(downs.closed) closed")
            XCTAssertEqual(ups.shown + ups.closed + downs.shown, 0, "\(degrees)")
            XCTAssertEqual(downs.closed, downs.strokes, "\(degrees)")
        }
    }

    func testAPushAfterASlideMarksThePhotoInView() {
        for place in [FlowTouch.Place.photo, .strip] { for degrees in [0.0, 15, 35] {
            let pushes = StrokeSimulation.pushes(degrees, drifts: [-45, -25, 0, 25, 45], on: place)
            print("NOTE \(place), pushes at \(Int(degrees))°: \(pushes.strokes), \(pushes.asMeant) as meant, \(pushes.other) the other way, \(pushes.neighbour) a neighbour")
            XCTAssertGreaterThan(Double(pushes.asMeant) / Double(pushes.strokes), 0.94, "\(place) at \(degrees)")
            XCTAssertEqual(pushes.other + pushes.neighbour + pushes.closed, 0, "\(place) at \(degrees)")
        } }
    }

    /// Moves at a steady speed, as a swipe does, with the speed told as the pan tells it.
    private func swipe(_ touch: inout Stroking, from: CGPoint, by dx: CGFloat, speed: CGFloat) -> (photos: Int, end: CGPoint) {
        var photos = 0, x: CGFloat = 0
        let way: CGFloat = dx < 0 ? -1 : 1
        while abs(x) < abs(dx) {
            // A sample every 120th of a second.
            x += way * min(speed / 120, abs(dx) - abs(x))
            photos += touch.move(to: CGPoint(x: from.x + x, y: from.y), speed: way * speed)
        }
        return (photos, CGPoint(x: from.x + dx, y: from.y))
    }

    /// S1. A quick swipe is one photo, however long it is. A slow drag goes through them.
    func testAQuickSwipeIsOnePhotoAndASlowDragGoesThroughThem() {
        for length in [100.0, 160, 220] {
            for speed in [500.0, 900, 2500] {
                var on = Stroking(at: start, on: .photo), back = Stroking(at: start, on: .photo)
                XCTAssertEqual(swipe(&on, from: start, by: -length, speed: speed).photos, 1, "\(length) at \(speed)")
                XCTAssertEqual(swipe(&back, from: start, by: length, speed: speed).photos, -1, "\(length) at \(speed) back")
            }
        }
        var slow = Stroking(at: start, on: .photo)
        XCTAssertEqual(swipe(&slow, from: start, by: -220, speed: 150).photos, 7, "a slow drag, one photo every 30 points")
        // Rocking fast without lifting flips between two photos.
        var rock = Stroking(at: start, on: .photo), point = start, seen: [Int] = []
        for _ in 0..<10 {
            point = swipe(&rock, from: point, by: -120, speed: 1200).end
            seen.append(rock.offset)
            point = swipe(&rock, from: point, by: 120, speed: 1200).end
            seen.append(rock.offset)
        }
        XCTAssertEqual(seen, Array(repeating: [1, 0], count: 10).flatMap(\.self))
        // A swipe that slows down goes on from where the finger is.
        var mixed = Stroking(at: start, on: .photo)
        let fast = swipe(&mixed, from: start, by: -150, speed: 1000)
        XCTAssertEqual(fast.photos, 1)
        XCTAssertEqual(swipe(&mixed, from: fast.end, by: -60, speed: 120).photos, 2)
        // A finger that rests before it swipes: the first move has no speed, and it is still one photo.
        var rested = Stroking(at: start, on: .photo)
        XCTAssertEqual(rested.move(to: CGPoint(x: start.x - 16, y: start.y), speed: nil), 0)
        XCTAssertEqual(rested.move(to: CGPoint(x: start.x - 40, y: start.y), speed: nil), 1)
        XCTAssertEqual(swipe(&rested, from: CGPoint(x: start.x - 40, y: start.y), by: -180, speed: 1500).photos, 0)
        // The strip is a dial at any speed.
        var strip = Stroking(at: start)
        XCTAssertEqual(swipe(&strip, from: start, by: -150, speed: 2000).photos, 5)
    }

    /// S1. The speed comes from moves that follow closely. One move after a pause says nothing,
    /// two in a row are a slow finger whose moves arrive far apart, and its drag is not a swipe.
    func testTheSpeedOfAFingerWhoseMovesArriveFarApart() {
        var meter = PaceMeter(200, time: 10)
        meter.move(to: 190, at: 10.01)
        XCTAssertEqual(meter.speed ?? 0, -1000, accuracy: 1)
        meter.move(to: 180, at: 10.02)
        XCTAssertEqual(meter.speed ?? 0, -1000, accuracy: 1)
        meter.move(to: 179, at: 10.2)
        XCTAssertNil(meter.speed, "it rested, and may set off again at any speed")
        meter.move(to: 160, at: 10.21)
        XCTAssertEqual(meter.speed ?? 0, -1900, accuracy: 1, "a swipe after a rest")
        // Two reports a tenth of a millisecond apart are not a finger at 15000 points a second.
        var even = PaceMeter(200, time: 30)
        even.move(to: 198, at: 30.016)
        even.move(to: 196, at: 30.032)
        even.move(to: 194, at: 30.0321)
        XCTAssertEqual(even.speed ?? 0, -125, accuracy: 1)
        even.move(to: 192, at: 30.048)
        XCTAssertEqual(even.speed ?? 0, -188, accuracy: 1, "four points in 16 ms, counted from the first of the two")
        // A drag at 100 points a second that reports only every 80 ms.
        var slow = PaceMeter(start.x, time: 20), touch = Stroking(at: start, on: .photo), photos = 0
        for index in 1...13 {
            let x = start.x - CGFloat(index) * 8
            slow.move(to: x, at: 20 + Double(index) * 0.08)
            photos += touch.move(to: CGPoint(x: x, y: start.y), speed: slow.speed)
        }
        XCTAssertEqual(slow.speed ?? 0, -100, accuracy: 1)
        XCTAssertEqual(photos, 3, "104 points slowly is three photos")
    }

    /// S2 and S3. At an end of the strip the thumb waits, then the photos come slowly, then faster.
    /// At the end of the list they rest, and go again when the thumb turns to the other end.
    func testAThumbAtTheEndOfTheStripLetsThePhotosRunOn() {
        let width: CGFloat = 440, from = CGPoint(x: 220, y: 700)
        var touch = Stroking(at: from)
        XCTAssertEqual(touch.runOn(width: width), 0, "not before it has moved")
        let slid = slide(&touch, from: from, by: CGVector(dx: -200, dy: 0))
        XCTAssertEqual(slid.photos, 6)
        let steps = (1...40).map { _ in touch.runOn(width: width) }
        let ticks = steps.indices.filter { steps[$0] == 1 }.map { $0 + 1 }
        XCTAssertEqual(ticks.first, 5, "about 400 ms at the edge before the first photo")
        XCTAssertEqual(Array(ticks.prefix(5)), [5, 9, 13, 17, 21], "then one every 300 ms")
        XCTAssertEqual(Array(ticks.dropFirst(5).prefix(4)), [23, 25, 27, 29], "then one every 150 ms")
        XCTAssertEqual(Set(steps), [0, 1], "the left end goes on")
        // Back from the edge it stops, and waits again the next time.
        let back = slide(&touch, from: slid.end, by: CGVector(dx: 50, dy: 0))
        XCTAssertEqual(back.photos, -1)
        XCTAssertEqual(touch.runOn(width: width), 0)
        _ = slide(&touch, from: back.end, by: CGVector(dx: -50, dy: 0))
        XCTAssertEqual((1...4).map { _ in touch.runOn(width: width) }, [0, 0, 0, 0])
        XCTAssertEqual(touch.runOn(width: width), 1)
        // The list ends: it rests for as long as the thumb stays, and does not ask again.
        let before = touch.offset
        for _ in 0..<3 { XCTAssertEqual(touch.runOn(width: width), 0) }
        XCTAssertEqual(touch.runOn(width: width), 1)
        touch.blocked(1)
        XCTAssertEqual(touch.offset, before)
        XCTAssertEqual((1...60).map { _ in touch.runOn(width: width) }, Array(repeating: 0, count: 60))
        // At the other end of the strip it goes back, after the same wait.
        _ = slide(&touch, from: CGPoint(x: 20, y: 700), by: CGVector(dx: 410, dy: 0), steps: 100)
        let other = (1...6).map { _ in touch.runOn(width: width) }
        XCTAssertEqual(other, [0, 0, 0, 0, -1, 0])
        var resting = Stroking(at: CGPoint(x: 10, y: 700))
        _ = resting.move(to: CGPoint(x: 12, y: 701))
        XCTAssertEqual((1...30).map { _ in resting.runOn(width: width) }, Array(repeating: 0, count: 30), "a thumb that came down at the end only rests there")
    }

    /// On the last photo a slide to the edge brings no other, so a slide down from there still leaves.
    func testAThumbThatFoundNoMorePhotosNeverMarks() {
        for left in [0, 1] {
            var touch = Stroking(at: start, on: .photo), rest = 0
            // The viewer says at once when there was no photo to go to.
            func walk(_ by: Int) { if by > rest { touch.blocked(by - rest); rest = 0 } else { rest -= by } }
            for x in stride(from: start.x - 2, through: 26, by: -2) {
                walk(touch.move(to: CGPoint(x: x, y: start.y)))
                walk(touch.runOn(width: 440))
            }
            XCTAssertEqual(touch.offset, 0)
            rest = left
            for _ in 0..<12 { walk(touch.runOn(width: 440)) }
            XCTAssertEqual(touch.offset, left)
            for y in stride(from: start.y, through: start.y + 160, by: 4) { walk(touch.move(to: CGPoint(x: 26, y: y))) }
            XCTAssertEqual(touch.verdict, left == 0 ? nil : .no, "\(left) more")
            XCTAssertEqual(touch.touch.isClosing, left == 0)
        }
    }

    /// A photo that came a moment before the end of the list has not been seen, however long the thumb is at the edge.
    func testTheEndOfTheListLeavesTheGlanceAlone() {
        let start = CGPoint(x: 60, y: 700)
        var touch = Stroking(at: start, on: .photo), x = start.x
        while touch.offset == 0 { x -= 4; _ = touch.move(to: CGPoint(x: x, y: start.y)) }
        XCTAssertLessThan(x, FlowTouch.edge)
        for _ in 0..<5 { let by = touch.runOn(width: 440); if by != 0 { touch.blocked(by) } }
        XCTAssertEqual(touch.offset, 1)
        for step in 1...8 { _ = touch.move(to: CGPoint(x: x, y: start.y + CGFloat(step) * 16)) }
        XCTAssertTrue(touch.touch.isClosing)
        XCTAssertEqual(touch.offset, 0)
    }

    /// Back, on again and against the end, all in a moment: the push is about the photo he was looking at.
    func testTheEndOfTheListForgetsOnlyItsOwnStep() {
        var touch = Stroking(at: start), offsets: [Int] = []
        for x in [20.0, 40, 20, 0, -20, -40] {
            let by = touch.move(to: CGPoint(x: start.x + x, y: start.y))
            if touch.offset > 0 { touch.blocked(by) }
            offsets.append(touch.offset)
        }
        XCTAssertTrue(offsets.contains(-1) && offsets.last == 0, "\(offsets)")
        for step in 1...5 { _ = touch.move(to: CGPoint(x: start.x - 40, y: start.y - CGFloat(step) * 16)) }
        XCTAssertEqual(touch.verdict, .yes)
        XCTAssertEqual(touch.offset, 0)
    }

    /// Any way at all of moving one finger over the photo, in lists that end near by.
    func testATouchThatBroughtNoOtherPhotoNeverMarks() {
        var random = SplitMix(state: 26), marked = 0, closed = 0
        for round in 0..<20_000 {
            let before = Int.random(in: 0...2, using: &random) / 2 * 3, after = Int.random(in: 0...2, using: &random) / 2 * 3
            var at = CGPoint(x: .random(in: 5...435, using: &random), y: .random(in: 60...900, using: &random))
            var touch = Stroking(at: at, on: .photo), photo = 0, moves = 0, wentOn = false
            // The viewer goes as far as the list does, and says what was left over.
            func walk(_ by: Int) {
                let to = max(-before, min(after, photo + by)), left = photo + by - to
                photo = to
                if left != 0 { touch.blocked(left) }
                if photo != 0 { wentOn = true }
            }
            for _ in 0..<Int.random(in: 1...5, using: &random) {
                // Along one of the ways, more or less, slowly or quickly, and at times after a rest.
                let angle = Double(Int.random(in: 0...3, using: &random)) * .pi / 2 + .random(in: -0.6...0.6, using: &random)
                let speed = Double.random(in: 40...1500, using: &random)
                if Bool.random(using: &random) {
                    let rest = Int.random(in: 1...12, using: &random)
                    for _ in 0..<rest { walk(touch.runOn(width: 440)) }
                    walk(touch.move(to: at, speed: nil, after: Double(rest) * 0.075))
                }
                for _ in 0..<Int.random(in: 3...20, using: &random) {
                    at.x = max(0, min(440, at.x + cos(angle) * speed / 60))
                    at.y = max(0, min(956, at.y + sin(angle) * speed / 60))
                    walk(touch.move(to: at, speed: cos(angle) * speed))
                    moves += 1
                    if moves % 5 == 0 { walk(touch.runOn(width: 440)) }
                    guard touch.offset == photo, wentOn || touch.verdict == nil, !touch.touch.isClosing || (photo == 0 && touch.verdict == nil) else {
                        return XCTFail("touch \(round): \(touch.touch), photo \(photo), went on \(wentOn)")
                    }
                }
            }
            if touch.verdict != nil { marked += 1 }
            if touch.touch.isClosing { closed += 1 }
        }
        XCTAssertGreaterThan(marked, 500)
        XCTAssertGreaterThan(closed, 500)
    }

    func testTheEndOfTheListHoldsTheFinger() {
        var touch = Stroking(at: start)
        let end = slide(&touch, from: start, by: CGVector(dx: -90, dy: 0)).end
        // Only one photo was left.
        touch.blocked(2)
        XCTAssertEqual(touch.offset, 1)
        XCTAssertEqual(slide(&touch, from: end, by: CGVector(dx: 23, dy: 0)).photos, -1, "the way back begins where the finger is")
    }

    /// A short quick swipe that ends slowly is one photo, as a long one is.
    func testAShortQuickSwipeThatEndsSlowlyIsOnePhoto() {
        for way in [-1.0, 1.0] {
            // The last three points come in one slow move, or in two.
            var once = Stroking(at: start, on: .photo), twice = Stroking(at: start, on: .photo)
            let fast = swipe(&once, from: start, by: way * 50, speed: 600)
            XCTAssertEqual(fast.photos, Int(-way))
            XCTAssertEqual(once.move(to: CGPoint(x: fast.end.x + way * 3, y: start.y), speed: way * 180), 0, "way \(way)")
            _ = swipe(&twice, from: start, by: way * 50, speed: 600)
            let slow = swipe(&twice, from: fast.end, by: way * 3, speed: 180)
            XCTAssertEqual(slow.photos, 0, "way \(way)")
            // From there the photos follow the finger, one every thirty points.
            XCTAssertEqual(swipe(&twice, from: slow.end, by: way * 60, speed: 120).photos, 2 * Int(-way))
        }
        // A drag that was slow from the start loses nothing.
        var drag = Stroking(at: start, on: .photo)
        XCTAssertEqual(swipe(&drag, from: start, by: -53, speed: 180).photos, 2)
    }

    /// The photos ran on under a thumb that came to the end of the strip at a slant. He watched
    /// them come, so a push from there is about the one in view.
    func testAPushAfterThePhotosRanOnIsAboutThePhotoInView() {
        let from = CGPoint(x: 60, y: 700)
        var touch = Stroking(at: from)
        XCTAssertEqual(slide(&touch, from: from, by: CGVector(dx: -38, dy: 0)).photos, 1)
        XCTAssertEqual(touch.move(to: CGPoint(x: 7, y: 688)), 1, "a step at a slant, which a push would take back")
        XCTAssertEqual((1...5).map { _ in touch.runOn(width: 440) }, [0, 0, 0, 0, 1])
        XCTAssertEqual(touch.move(to: CGPoint(x: 7, y: 640)), 0)
        XCTAssertTrue(touch.touch.isDeciding)
        XCTAssertEqual(touch.offset, 3)
    }
}

/// Two thumbs that tap the strip in turn, each coming down before the other is up. The touches
/// are made up here: the simulator lifts and lands its fingers again whenever another one comes or goes.
@MainActor final class StripTapTests: XCTestCase {
    private final class Finger: UITouch {
        var at = CGPoint.zero, time: TimeInterval = 0, state = UITouch.Phase.began
        weak var on: UIView?
        override func location(in view: UIView?) -> CGPoint { at }
        override var timestamp: TimeInterval { time }
        override var phase: UITouch.Phase { state }
        override var view: UIView? { on }
    }

    private final class Hand: UIEvent {
        var fingers: Set<UITouch> = []
        override var allTouches: Set<UITouch>? { fingers }
    }

    private let thumb = ThumbTouch(fingers: FingerCount()), hand = Hand(), pad = AreaView(place: .strip), photo = AreaView(place: .photo)
    private var heard: [String] = []

    override func setUp() async throws {
        pad.frame = CGRect(x: 0, y: 0, width: 440, height: 60)
        photo.frame = CGRect(x: 0, y: 0, width: 440, height: 600)
        thumb.stroke = { [unowned self] event in
            switch event {
            case .began: heard.append("began")
            case .moved: heard.append("moved")
            case .ended(let tap, _): heard.append("ended \(tap.map(String.init) ?? "no tap")")
            case .cancelled: heard.append("cancelled")
            case .tapped(let side): heard.append("tapped \(side)")
            }
        }
    }

    private func down(_ x: CGFloat, at time: TimeInterval, on view: UIView? = nil) -> Finger {
        let finger = Finger()
        (finger.at, finger.time, finger.on) = (CGPoint(x: x, y: 30), time, view ?? pad)
        for other in hand.fingers { (other as! Finger).state = .stationary }
        hand.fingers.insert(finger)
        thumb.landed([finger], hand)
        return finger
    }

    private func up(_ finger: Finger, at time: TimeInterval) {
        (finger.time, finger.state) = (time, .ended)
        thumb.lifted([finger])
        hand.fingers.remove(finger)
    }

    func testEveryTapOfTwoThumbsInTurnCountsAndNoneCanMark() {
        let first = down(390, at: 0)
        let second = down(320, at: 0.1)
        up(first, at: 0.16)
        let third = down(390, at: 0.2)
        up(second, at: 0.26)
        let fourth = down(60, at: 0.3)
        up(third, at: 0.36)
        up(fourth, at: 0.46)
        // The first thumb began a stroke, which the second ended. After that nothing is heard
        // but taps, and a tap only goes on or back.
        XCTAssertEqual(heard, ["began", "cancelled", "tapped 1", "tapped 1", "tapped 1", "tapped -1"])
        // One thumb alone is a stroke as before.
        heard = []
        up(down(390, at: 1), at: 1.1)
        XCTAssertEqual(heard, ["began", "ended 1"])
    }

    func testAThumbThatSlidOrStayedIsNoTapWhenTheOtherComesDown() {
        // It pushed up, far enough for a Yes.
        let pushing = down(390, at: 0)
        (pushing.at, pushing.time, pushing.state) = (CGPoint(x: 392, y: -50), 0.2, .moved)
        thumb.moved([pushing])
        let other = down(320, at: 0.3)
        up(other, at: 0.4)
        up(pushing, at: 0.5)
        XCTAssertEqual(heard, ["began", "moved", "cancelled"], "the stroke ends without a mark, and the other thumb does nothing")
        // It rested for longer than a tap takes.
        heard = []
        let resting = down(390, at: 1)
        let late = down(320, at: 1.7)
        up(late, at: 1.8)
        up(resting, at: 1.9)
        XCTAssertEqual(heard, ["began", "cancelled"])
    }

    /// A long press in the grid opens the viewer under the finger. That finger landed before there was anything to
    /// land on, so it means nothing until it has left the screen.
    func testAFingerThatWasDownBeforeTheViewerIsNotHeard() {
        let old = Finger()
        (old.at, old.on, old.state) = (CGPoint(x: 200, y: 300), photo, .moved)
        hand.fingers = [old]
        for step in 1...20 { (old.at, old.time) = (CGPoint(x: 200 - Double(step) * 8, y: 300 + Double(step) * 6), Double(step) / 60); thumb.moved([old]) }
        // Another finger beside it is one of two, and does nothing either.
        up(down(300, at: 0.4, on: photo), at: 0.5)
        up(old, at: 0.6)
        XCTAssertEqual(heard, [])
        // Once both are gone the next one is heard.
        up(down(390, at: 1), at: 1.1)
        XCTAssertEqual(heard, ["began", "ended 1"])
    }

    func testTwoFingersAtOnceOrOneOnThePhotoAreNoTaps() {
        let one = Finger(), two = Finger()
        (one.at, one.on, two.at, two.on) = (CGPoint(x: 390, y: 30), pad, CGPoint(x: 320, y: 30), pad)
        hand.fingers = [one, two]
        thumb.landed([one, two], hand)
        up(one, at: 0.1)
        up(two, at: 0.1)
        XCTAssertEqual(heard, [])
        // A finger on the photo, as for a pinch, and then one on the strip or beside it on the photo.
        for ground in [pad, photo] {
            heard = []
            let pinching = down(200, at: 1, on: photo)
            up(down(390, at: 1.1, on: ground), at: 1.2)
            up(pinching, at: 1.3)
            XCTAssertEqual(heard, ["began", "cancelled"])
        }
        // A tap on the photo alone goes nowhere, and a finger on a button is not heard at all.
        heard = []
        up(down(390, at: 2, on: photo), at: 2.1)
        up(down(390, at: 3, on: UIView()), at: 3.1)
        XCTAssertEqual(heard, ["began", "ended no tap"])
    }
}

/// M4. A mark goes only to the photo the stroke decided about.
final class StrokeTargetTests: XCTestCase {
    private func stacks(_ count: Int, without missing: Int? = nil) -> [Stack] {
        (0..<count).filter { $0 != missing }.map { Stack(photos: [Photo(id: "p\($0)", date: Date(timeIntervalSince1970: Double($0)))]) }
    }

    /// A stroke that has gone up far enough for a Yes.
    @MainActor private func armed(_ viewer: Viewer) {
        var touch = Stroking(at: CGPoint(x: 200, y: 700))
        for step in 1...20 { _ = touch.move(to: CGPoint(x: 200, y: 700 - CGFloat(step) * 4)) }
        XCTAssertEqual(touch.verdict, .yes)
        viewer.aim(touch.touch)
    }

    @MainActor func testLiftingMarksThePhotoTheStrokeDecidedAbout() {
        let viewer = Viewer(scenes: stacks(5), photo: "p2")
        armed(viewer)
        XCTAssertEqual(viewer.aimed, "p2")
        XCTAssertEqual(viewer.verdict, .yes)
        XCTAssertEqual(viewer.lift(), .yes)
        XCTAssertNil(viewer.stroke, "and the stroke is over")
        XCTAssertNil(viewer.lift(), "a second lift marks nothing")
    }

    @MainActor func testAPhotoThatTookItsPlaceGetsNoMark() {
        // Another finger, a key or VoiceOver went on meanwhile.
        let walked = Viewer(scenes: stacks(5), photo: "p2")
        armed(walked)
        walked.walk(1)
        XCTAssertNil(walked.lift())
        // The photo was deleted in Photos while the thumb was up.
        let deleted = Viewer(scenes: stacks(5), photo: "p2")
        armed(deleted)
        deleted.update(stacks(5, without: 2))
        XCTAssertEqual(deleted.photo.id, "p3", "the next one stands in its place")
        XCTAssertNil(deleted.lift())
        // A stroke that was ended, as a second finger ends it, marks nothing either.
        let ended = Viewer(scenes: stacks(5), photo: "p2")
        armed(ended)
        ended.aim(nil)
        XCTAssertNil(ended.verdict)
        XCTAssertNil(ended.lift())
    }

    @MainActor func testAStrokeThatBrowsesFirstDecidesAboutThePhotoItStoppedOn() {
        let viewer = Viewer(scenes: stacks(8), photo: "p2")
        var touch = Stroking(at: CGPoint(x: 200, y: 700))
        for step in 1...20 {
            viewer.walk(touch.move(to: CGPoint(x: 200 - CGFloat(step) * 3, y: 700)))
            viewer.aim(touch.touch)
        }
        XCTAssertEqual(viewer.photo.id, "p4")
        XCTAssertNil(viewer.aimed, "browsing aims at nothing")
        for step in 1...20 {
            // He looks at it before he pushes.
            viewer.walk(touch.move(to: CGPoint(x: 140, y: 700 - CGFloat(step) * 4), after: step == 1 ? 0.3 : 1 / 60))
            viewer.aim(touch.touch)
        }
        XCTAssertEqual(viewer.aimed, "p4")
        XCTAssertEqual(viewer.lift(), .yes)
    }

    /// Plays a stroke as the viewer does: it walks, and tells the stroke what the end of the list refused.
    @MainActor private func play(_ touch: inout Stroking, _ offsets: [(x: CGFloat, y: CGFloat)], from: CGPoint, in viewer: Viewer) {
        for offset in offsets {
            let by = touch.move(to: CGPoint(x: from.x + offset.x, y: from.y + offset.y)), moved = viewer.walk(by)
            if moved != by { touch.blocked(by - moved) }
            viewer.aim(touch.touch)
        }
    }

    /// A push that leans, at the first or the last photo, is about that photo. The step the end
    /// of the list refused is not one to go back.
    @MainActor func testASlantedPushAtEitherEndIsAboutThePhotoInView() {
        let from = CGPoint(x: 200, y: 700)
        let lean: [(x: CGFloat, y: CGFloat)] = [(-11, -8), (-18, -16), (-23, -27), (-25, -42), (-26, -82)]
        for (photo, side) in [("p4", 1.0), ("p0", -1.0)] {
            for (up, decision) in [(1.0, Decision.yes), (-1.0, .no)] {
                let viewer = Viewer(scenes: stacks(5), photo: photo)
                var touch = Stroking(at: from)
                play(&touch, lean.map { ($0.x * side, $0.y * up) }, from: from, in: viewer)
                let what = "\(photo) \(decision)"
                XCTAssertEqual(viewer.photo.id, photo, what)
                XCTAssertEqual(viewer.aimed, photo, what)
                XCTAssertEqual(viewer.lift(), decision, what)
            }
        }
        // Away from the ends the same stroke goes back to the photo he saw, as before.
        let middle = Viewer(scenes: stacks(5), photo: "p2")
        var touch = Stroking(at: from)
        play(&touch, lean, from: from, in: middle)
        XCTAssertEqual(middle.photo.id, "p2")
        XCTAssertEqual(middle.lift(), .yes)
    }

    /// A push at exactly 45 degrees is along the row. At an end of the list it moves nothing and
    /// marks nothing. A steeper one marks the photo in view.
    @MainActor func testAPushAtFortyFiveDegreesAtEitherEndMarksNothing() {
        let from = CGPoint(x: 200, y: 700)
        for (photo, side) in [("p4", 1.0), ("p0", -1.0)] {
            for up in [1.0, -1.0] {
                let viewer = Viewer(scenes: stacks(5), photo: photo)
                var touch = Stroking(at: from)
                play(&touch, (1...20).map { (-6 * side * CGFloat($0), -6 * up * CGFloat($0)) }, from: from, in: viewer)
                XCTAssertEqual(viewer.photo.id, photo)
                XCTAssertNil(viewer.aimed)
                XCTAssertNil(viewer.lift())
                let steep = Viewer(scenes: stacks(5), photo: photo)
                touch = Stroking(at: from)
                play(&touch, (1...20).map { (-4.8 * side * CGFloat($0), -6 * up * CGFloat($0)) }, from: from, in: steep)
                XCTAssertEqual(steep.photo.id, photo)
                XCTAssertEqual(steep.aimed, photo)
                XCTAssertEqual(steep.lift(), up > 0 ? .yes : .no)
            }
        }
    }

    /// M5. Close up, three large pictures are kept: the photo in view, the one he heads for, the one behind.
    @MainActor func testCloseUpKeepsThePhotoInViewAndTheTwoBesideIt() {
        let viewer = Viewer(scenes: stacks(6), photo: "p2")
        XCTAssertEqual(viewer.closeUp(heading: 1), ["p2", "p3", "p1"])
        XCTAssertEqual(viewer.closeUp(heading: -1), ["p2", "p1", "p3"])
        viewer.go(to: 0)
        XCTAssertEqual(viewer.closeUp(heading: 1), ["p0", "p1"])
        viewer.go(to: 5)
        XCTAssertEqual(viewer.closeUp(heading: 1), ["p5", "p4"])
        // Two at once: both panes first.
        let pair = Viewer(scenes: [Stack(photos: (0..<5).map { Photo(id: "s\($0)", date: Date(timeIntervalSince1970: Double($0))) })], photo: "s1")
        pair.togglePair()
        XCTAssertEqual(pair.closeUp(heading: 1).count, 3)
        XCTAssertEqual(Set(pair.closeUp(heading: 1).prefix(2)), ["s1", "s2"])
    }
}

/// M5 and S8. What the pane and the loader do while he looks closely, and when a card comes back.
final class CloseUpTests: XCTestCase {
    private let middle = CGPoint(x: 0.5, y: 0.5)

    @MainActor func testCloseUpBeginsPastOnePointThreeAndEndsAllTheWayOut() {
        let zoom = SharedZoom()
        var changes = 0
        zoom.changed = { changes += 1 }
        zoom.set(scale: 1.2, center: middle)
        XCTAssertTrue(zoom.isIn)
        XCTAssertFalse(zoom.isClose, "not yet close enough to need the large picture")
        zoom.set(scale: 1.4, center: middle)
        XCTAssertTrue(zoom.isClose)
        zoom.set(scale: 1.1, center: middle)
        XCTAssertTrue(zoom.isClose, "a pinch around the border does not let go and read again")
        zoom.set(scale: 3, center: middle)
        XCTAssertEqual(changes, 2)
        zoom.set(scale: 1, center: middle)
        XCTAssertFalse(zoom.isClose, "all the way out")
        XCTAssertFalse(zoom.isIn)
        XCTAssertEqual(changes, 3)
    }

    @MainActor func testOnlyThePhotosNamedAreKeptLargeAndNoneWhenHeZoomsOut() {
        let loader = ImageLoader.shared, ids = (1...4).map { "card:CLOSE-\(UUID().uuidString)-\($0)" }
        defer { loader.keepSharp([]) }
        loader.keepSharp(Array(ids[0...2]))
        XCTAssertEqual(loader.sharpKept, Set(ids[0...2]))
        loader.keepSharp(Array(ids[1...3]))
        XCTAssertEqual(loader.sharpKept, Set(ids[1...3]), "the one he left is let go")
        loader.keepSharp([])
        XCTAssertTrue(loader.sharpKept.isEmpty)
    }

    /// A card that comes back counts as an edit of its photos, and the pane reads the one in view again.
    @MainActor func testThePaneReadsThePhotoAgainWhenItsCardComesBack() {
        let id = "card:PANE-\(UUID().uuidString)", photo = Photo(id: id, date: .now), pane = PaneView(zoom: SharedZoom())
        defer { pane.end() }
        pane.frame = CGRect(x: 0, y: 0, width: 300, height: 400)
        func shown() -> UIImage? { pane.subviews.compactMap { $0 as? UIScrollView }.first?.subviews.compactMap { $0 as? UIImageView }.first?.image }
        pane.show(photo, edits: 0)
        XCTAssertNil(shown(), "the card is gone and nothing was read")
        // The card is back, and a picture of the photo is at hand.
        ImageLoader.shared.roughTile(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }.cgImage!, of: id)
        pane.show(photo, edits: 0)
        XCTAssertNil(shown(), "nothing has changed, so nothing is asked for")
        pane.show(photo, edits: 1)
        XCTAssertNotNil(shown())
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isOn: Bool { lock.withLock { value } }
        func set(_ isOn: Bool) { lock.withLock { value = isOn } }
    }

    /// One shot on a card that the test scripts, known to the app as a card that is plugged in.
    @MainActor private func scripted() -> (card: ScriptedCard, id: String) {
        let card = ScriptedCard([(path: "DCIM/100_FUJI/C\(UUID().uuidString.prefix(7)).JPG", data: Shots.jpeg(0.3, width: 3000, height: 2000, date: nil))])
        let file = card.portions[0][0], id = "card:" + file.path
        CardPictures.shared.add([CardPhoto(photo: Photo(id: id, date: .now), still: file)], on: card, queue: CardQueue(width: 1))
        return (card, id)
    }

    @MainActor private func remove(_ id: String, of card: ScriptedCard) {
        ImageLoader.shared.keepSharp([])
        CardPictures.shared.remove([id], of: card)
        let name = Data(id.utf8).base64EncodedString().replacing("/", with: "_").suffix(200) + ".jpg"
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "card-pictures-1").appending(path: name))
    }

    @MainActor private func wait(until isDone: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !isDone(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A photo that was edited in Photos while he is zoomed in: its large picture is the old
    /// one. It goes, whether it is at hand, being read or had failed, and is read again.
    @MainActor func testAPhotoThatWasEditedLosesItsLargePictureAndIsReadAgain() async throws {
        let (card, id) = scripted(), loader = ImageLoader.shared, held = Flag(), broken = Flag()
        defer { remove(id, of: card) }
        card.before = { moment, _ in
            guard case .read = moment else { return }
            while held.isOn { try await Task.sleep(for: .milliseconds(5)) }
            if broken.isOn { throw CardError.unreadable("broken") }
        }
        loader.keepSharp([id])
        try await wait { loader.sharpPicture(id) != nil }
        let old = try XCTUnwrap(loader.sharpPicture(id)), edits = PhotoEdits.shared.count[id, default: 0]
        XCTAssertEqual(old.size.width, 3000)
        loader.forget(id)
        XCTAssertNil(loader.sharpPicture(id), "the old large picture is gone")
        XCTAssertEqual(PhotoEdits.shared.count[id], edits + 1, "and the views are told")
        // The viewer asks again when an edit is counted. An edit that comes during that reading stops it.
        held.set(true)
        loader.keepSharp([id])
        XCTAssertTrue(loader.sharpKept.contains(id))
        try await Task.sleep(for: .milliseconds(100))
        loader.forget(id)
        XCTAssertFalse(loader.sharpKept.contains(id), "the reading of the old picture is given up")
        held.set(false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(loader.sharpPicture(id), "and what it read is not taken")
        // A large picture that failed is not asked for again, until the photo changes.
        broken.set(true)
        loader.keepSharp([id])
        try await wait { !loader.sharpKept.contains(id) }
        loader.keepSharp([id])
        XCTAssertFalse(loader.sharpKept.contains(id), "a file that cannot be read is left alone")
        broken.set(false)
        loader.forget(id)
        loader.keepSharp([id])
        try await wait { loader.sharpPicture(id) != nil }
        XCTAssertNotNil(loader.sharpPicture(id), "the edited photo is read")
    }

    /// A card that is pulled while the large picture is read says nothing about the file. When
    /// the card is back the picture is read, and he need not zoom out and in again.
    @MainActor func testALargePictureThatFailedBecauseTheCardWasPulledIsReadWhenItIsBack() async throws {
        let (card, id) = scripted(), loader = ImageLoader.shared, pulled = Flag()
        defer { remove(id, of: card) }
        card.before = { moment, _ in if case .read = moment, pulled.isOn { throw CardError.disconnected } }
        _ = try await CardPictures.shared.preview(id, .inView)
        pulled.set(true)
        loader.keepSharp([id])
        try await wait { !loader.sharpKept.contains(id) }
        XCTAssertFalse(loader.sharpKept.contains(id), "the reading ended")
        XCTAssertNil(loader.sharpPicture(id))
        // The card is back, and the viewer asks for what it shows, as it does then.
        pulled.set(false)
        loader.keepSharp([id])
        try await wait { loader.sharpPicture(id) != nil }
        XCTAssertNotNil(loader.sharpPicture(id))
    }

    /// The app left the front while the large picture was read, and the card gave no answer.
    /// It is read again on return, as the smaller picture is.
    @MainActor func testALargePictureThatFailedBecauseTheAppLeftTheFrontIsReadAgain() async throws {
        let (card, id) = scripted(), loader = ImageLoader.shared, away = Flag(), asked = Flag()
        defer {
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            remove(id, of: card)
        }
        _ = try await CardPictures.shared.preview(id, .inView)
        card.before = { moment, _ in
            guard case .read = moment, away.isOn else { return }
            await MainActor.run { NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }
            asked.set(true)
            throw CardError.unreadable("away")
        }
        away.set(true)
        loader.keepSharp([id])
        try await wait { asked.isOn }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(loader.sharpPicture(id))
        away.set(false)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        try await wait { loader.sharpPicture(id) != nil }
        XCTAssertNotNil(loader.sharpPicture(id))
    }

    /// Out of sight the large pictures only take memory. The pane lets go of its own with the
    /// others, shows the smaller one, and takes the large one again on return.
    @MainActor func testOutOfSightThePaneLetsGoOfTheLargePictureAndTakesItAgainOnReturn() async throws {
        let (card, id) = scripted(), loader = ImageLoader.shared, zoom = SharedZoom(), pane = PaneView(zoom: zoom)
        defer { pane.end(); remove(id, of: card) }
        pane.frame = CGRect(x: 0, y: 0, width: 300, height: 400)
        func shown() -> UIImage? { pane.subviews.compactMap { $0 as? UIScrollView }.first?.subviews.compactMap { $0 as? UIImageView }.first?.image }
        zoom.set(scale: 3, center: middle)
        loader.keepSharp([id])
        pane.show(Photo(id: id, date: .now), edits: 0)
        try await wait { shown()?.size.width == 3000 }
        XCTAssertEqual(shown()?.size.width, 3000, "close up he sees the large picture")
        // As the viewer does when the app goes out of sight.
        zoom.isAway = true
        loader.keepSharp([])
        XCTAssertTrue(loader.sharpKept.isEmpty)
        XCTAssertLessThanOrEqual(shown()?.size.width ?? 0, 1400, "the pane holds no large picture either")
        zoom.isAway = false
        loader.keepSharp([id])
        try await wait { shown()?.size.width == 3000 }
        XCTAssertEqual(shown()?.size.width, 3000, "and has it again when he is back")
    }

    /// A camera gives out one file at a time. The pictures that fill the phone, the one in view
    /// first, go before any large one: the large ones wait in the same line, behind them.
    func testOnACameraThePreviewsGoBeforeTheLargePictures() async throws {
        actor Order { var names: [String] = []; func add(_ name: String) { names.append(name) } }
        let queue = CardQueue(width: 1), order = Order(), gate = Order()
        let busy = Task { try await queue.run("busy", .tile) { while await gate.names.isEmpty { try await Task.sleep(for: .milliseconds(5)) } } }
        try await Task.sleep(for: .milliseconds(50))
        // As the viewer asks: the photos beside the one in view, the large pictures, and the one in view itself.
        let asked: [(String, CardQueue.Priority)] = [("preview 11", .near), ("preview 9", .near), ("preview 12", .near), ("sharp 10", .near), ("sharp 11", .near), ("preview 10", .inView)]
        var waiting: [Task<Void, any Error>] = []
        for (name, priority) in asked {
            waiting.append(Task { try await queue.run(name, priority) { await order.add(name) } })
            try await Task.sleep(for: .milliseconds(20))
        }
        await gate.add("go")
        try await busy.value
        for task in waiting { try await task.value }
        let names = await order.names
        XCTAssertEqual(names, ["preview 10", "preview 11", "preview 9", "preview 12", "sharp 10", "sharp 11"])
    }
}

/// Photos he flicked past while they were unread stop waiting for the card, and the one he
/// came back to is read first.
final class CardReadingTests: XCTestCase {
    private actor Gate { var isOpen = false; func open() { isOpen = true } }
    private actor Count { var value = 0; func add() { value += 1 } }

    func testPhotosFlickedPastStopWaitingAndTheOneHeCameBackToIsReadFirst() async throws {
        let card = ScriptedCard(Shots.pairs(6, raw: false)), files = card.portions.flatMap(\.self), ids = files.map { "card:" + $0.path }
        let place = URL.temporaryDirectory.appending(path: UUID().uuidString), store = await CardPictures(folder: place)
        defer { try? FileManager.default.removeItem(at: place) }
        let queue = CardQueue(width: 1), gate = Gate(), given = Count()
        await store.add(files.map { CardPhoto(photo: Photo(id: "card:" + $0.path, date: .now), still: $0) }, on: card, queue: queue)
        // The camera is busy with something else, so every photo waits in line.
        let busy = Task { try await queue.run("busy", .inView) { while await !gate.isOpen { try await Task.sleep(for: .milliseconds(5)) } } }
        try await Task.sleep(for: .milliseconds(50))
        // He flicks through all six. For each one the reading ahead waits, and then the photo in view.
        var ahead: [Task<CGImage, any Error>] = [], panes: [Task<CGImage, any Error>] = []
        for id in ids {
            ahead.append(Task { try await store.preview(id, .near) })
            try await Task.sleep(for: .milliseconds(10))
            panes.append(Task { try await store.preview(id, .inView) })
            try await Task.sleep(for: .milliseconds(10))
        }
        // None is in view any more, and the first four are out of reach of the reading ahead.
        let left = panes.prefix(4) + ahead.prefix(4)
        for task in panes + ahead.prefix(4) { task.cancel() }
        for task in left { Task { if case .failure(let error) = await task.result, error is CancellationError { await given.add() } } }
        try await Task.sleep(for: .milliseconds(300))
        let givenUp = await given.value
        XCTAssertEqual(givenUp, 8, "they give up at once, while the camera is still busy")
        // He comes back to the fifth, which still waits.
        let back = Task { try await store.preview(ids[4], .inView) }
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()
        try await busy.value
        _ = try await back.value
        _ = try await ahead[5].value
        try await Task.sleep(for: .milliseconds(100))
        var read: [String] = []
        for name in card.reads.map(\.name) where !read.contains(name) { read.append(name) }
        XCTAssertEqual(read, [files[4].name, files[5].name], "the one in view first, and nothing that nobody waits for")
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
    func testThePhotoInViewFirstThenNearestAndMoreInTheDirectionHeMoves() {
        XCTAssertEqual(Preloader.order(around: 10, count: 100, heading: 1), [10, 11, 9, 12, 8, 13, 14, 15])
        XCTAssertEqual(Preloader.order(around: 10, count: 100, heading: -1), [10, 9, 11, 8, 12, 7, 6, 5])
    }

    func testNothingIsReadBeyondTheEnds() {
        XCTAssertEqual(Preloader.order(around: 0, count: 3, heading: 1), [0, 1, 2])
        XCTAssertEqual(Preloader.order(around: 2, count: 3, heading: 1), [2, 1, 0])
        XCTAssertEqual(Preloader.order(around: 0, count: 1, heading: -1), [0])
        XCTAssertEqual(Preloader.kept(around: 0, count: 1), 0...0)
        XCTAssertEqual(Preloader.kept(around: 3, count: 100), 0...9)
    }

    func testTheWindowStaysSmall() {
        for place in 0..<50 {
            XCTAssertLessThanOrEqual(Preloader.order(around: place, count: 50, heading: place % 2 == 0 ? 1 : -1).count, Preloader.ahead + Preloader.behind + 1)
        }
    }

    /// A card that answers when the test says so.
    @MainActor private final class SlowCard {
        var started: [String] = [], cancelled = 0, has: Set<String> = []
        private var waiting: [String: @MainActor () -> Void] = [:]
        private(set) lazy var loader = Preloader(has: { self.has.contains($0) }, load: { id, _, finished in
            self.started.append(id)
            self.waiting[id] = finished
            return .card(Task {})
        }, cancel: { _ in self.cancelled += 1 })

        func answer(_ id: String, well: Bool) {
            if well { has.insert(id) }
            waiting.removeValue(forKey: id)?()
        }
    }

    /// S7. Rocking between two photos that a slow card has not given out yet begins no read over.
    @MainActor func testRockingBetweenTwoUnreadPhotosStopsNothing() {
        let card = SlowCard(), ids = (0..<40).map { "p\($0)" }
        card.loader.aim(at: 10, in: ids, heading: 1)
        XCTAssertEqual(card.started.first, "p10", "the photo in view is read by the viewer too")
        for _ in 0..<20 {
            card.loader.aim(at: 11, in: ids, heading: 1)
            card.loader.aim(at: 10, in: ids, heading: -1)
        }
        XCTAssertEqual(card.cancelled, 0)
        XCTAssertEqual(card.started.count { $0 == "p10" }, 1)
        XCTAssertEqual(card.started.count { $0 == "p11" }, 1)
        XCTAssertEqual(card.started.count, Set(card.started).count, "nothing was begun twice")
        XCTAssertLessThanOrEqual(card.started.count, 2 * Preloader.ahead + 2)
        // Going far away lets go of what is out of reach.
        card.loader.aim(at: 30, in: ids, heading: 1)
        XCTAssertGreaterThan(card.cancelled, 0)
        XCTAssertFalse(card.loader.reading.contains("p10"))
    }

    /// S8. A reading that ended is forgotten, and one that failed is asked for again.
    @MainActor func testFinishedAndFailedReadingsLeaveAndAFailedOneIsAskedAgain() {
        let card = SlowCard(), ids = (0..<10).map { "p\($0)" }
        card.loader.aim(at: 4, in: ids, heading: 1)
        XCTAssertTrue(card.loader.reading.contains("p4"))
        card.answer("p4", well: true)
        card.answer("p5", well: false)
        XCTAssertFalse(card.loader.reading.contains("p4"))
        XCTAssertFalse(card.loader.reading.contains("p5"))
        // The card is back: the same aim asks for the one that failed, and not for the one at hand.
        card.loader.aim(at: 4, in: ids, heading: 1)
        XCTAssertEqual(card.started.count { $0 == "p5" }, 2)
        XCTAssertEqual(card.started.count { $0 == "p4" }, 1)
        card.loader.stop()
        XCTAssertTrue(card.loader.reading.isEmpty)
    }
}

/// The Yes and No buttons go on to the next photo, and never mark one that he has not seen.
@MainActor final class PressTests: XCTestCase {
    private let yes = CGRect(x: 200, y: 700, width: 160, height: 54), no = CGRect(x: 28, y: 700, width: 160, height: 54)
    private var onYes: CGPoint { CGPoint(x: yes.midX, y: yes.midY) }
    private var onNo: CGPoint { CGPoint(x: no.midX, y: no.midY) }

    func testAPressIsAboutThePhotoOnTheScreenWhenTheFingerCameDown() {
        let presses = Presses()
        presses.show("a", at: 10)
        XCTAssertTrue(presses.isAbout("a", at: yes), "pressed without a finger")
        presses.land(onYes, at: 11)
        XCTAssertTrue(presses.isAbout("a", at: yes))
        // It went on. The next press comes before the frame that shows the photo, and is not about it.
        presses.show("b", at: 11.1)
        presses.land(onYes, at: 11.12)
        XCTAssertFalse(presses.isAbout("b", at: yes))
        presses.land(onYes, at: 11.3)
        XCTAssertTrue(presses.isAbout("b", at: yes), "he has it before his eyes")
        // The app was busy: a finger that came down before the photo changed is heard after it.
        presses.show("c", at: 12)
        presses.land(onYes, at: 11.9)
        XCTAssertFalse(presses.isAbout("c", at: yes))
    }

    func testTheSecondOfTwoThumbsMarksNothingOnThePhotoThatCame() {
        let presses = Presses()
        presses.show("a", at: 10)
        presses.land(onYes, at: 11)
        presses.land(onNo, at: 11.05)
        XCTAssertTrue(presses.isAbout("a", at: yes))
        presses.show("b", at: 11.2)
        XCTAssertFalse(presses.isAbout("b", at: no), "the other thumb came down on the photo before")
    }

    /// The next shot of the stack, then the next stack, and at the last photo no further.
    func testTheNextPhotoIsTheNextShotAndThenTheNextStack() {
        let photos = (0..<4).map { Photo(id: "p\($0)", date: Date(timeIntervalSince1970: Double($0))) }
        let viewer = Viewer(scenes: [Stack(photos: Array(photos[0...1])), Stack(photos: Array(photos[2...3]))], photo: "p0")
        var seen: [String] = []
        for _ in 0..<4 { seen.append("\(viewer.scene) \(viewer.photo.id)"); viewer.walk(1) }
        XCTAssertEqual(seen, ["0 p0", "0 p1", "1 p2", "1 p3"])
        XCTAssertEqual(viewer.photo.id, "p3")
    }
}

final class RailTests: XCTestCase {
    /// S10. Yes and No differ by where they stand, not only by colour.
    func testOnTheStripYesStandsAboveTheLineAndNoBelow() {
        for isHere in [false, true] {
            let yes = Rail.tick(.yes, isHere: isHere, x: 100, y: 30), no = Rail.tick(.no, isHere: isHere, x: 100, y: 30), open = Rail.tick(nil, isHere: isHere, x: 100, y: 30)
            XCTAssertEqual(yes.maxY, 30)
            XCTAssertEqual(no.minY, 30)
            XCTAssertEqual(open.midY, 30)
            XCTAssertEqual(yes.height, no.height)
            for tick in [yes, no, open] { XCTAssertEqual(tick.midX, 100) }
            XCTAssertGreaterThanOrEqual(yes.minY, 30 - 24, "inside a strip 48 points high")
        }
    }
}
