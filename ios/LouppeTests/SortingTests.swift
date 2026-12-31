import XCTest
@testable import Louppe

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

    /// A thumb that lands on a wheel running on only stops it. Its push marks nothing, and nor does it close the viewer.
    func testAThumbThatCatchesTheWheelDoesNotMark() {
        for way in [-100.0, 100] {
            var caught = FlowTouch(at: start, on: .strip, caughtAt: 10)
            for step in 1...20 { _ = caught.move(to: CGPoint(x: start.x, y: start.y + way * Double(step) / 20), speed: 0, at: 10 + Double(step) * 0.01) }
            XCTAssertNil(caught.verdict)
            XCTAssertFalse(caught.closes(speed: 1000))
            // He looked at the photo first.
            var rested = FlowTouch(at: start, on: .strip, caughtAt: 10)
            for step in 1...20 { _ = rested.move(to: CGPoint(x: start.x, y: start.y + way * Double(step) / 20), speed: 0, at: 10.5 + Double(step) * 0.01) }
            XCTAssertEqual(rested.verdict, way < 0 ? .yes : .no)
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

    // MARK: The review of 440700a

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

    /// A photo that came a moment before the end of the list has not been seen, however long the thumb is at the edge.
    func testTheEndOfTheListLeavesTheGlanceAlone() {
        let start = CGPoint(x: 60, y: 700)
        var touch = Stroking(at: start, on: .photo), x = start.x
        while x > 24 { x -= 4; _ = touch.move(to: CGPoint(x: x, y: start.y)) }
        XCTAssertEqual(touch.offset, 1)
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
            case .ended(let tap, _, _): heard.append("ended \(tap.map(String.init) ?? "no tap")")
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
}

/// M5 and S8. What the pane and the loader do while he looks closely, and when a card comes back.
final class CloseUpTests: XCTestCase {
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
}

final class PreloaderTests: XCTestCase {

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
}
