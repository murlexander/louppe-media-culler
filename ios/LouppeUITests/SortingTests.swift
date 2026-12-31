import XCTest

/// Sorting in the viewer, on a folder that stands for a card. Tools/make-card.swift makes
/// one; POCKET_CARD_FOLDER says where it is. Fingers move with exact timing, as a thumb would.
@MainActor final class SortingFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private var card = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        continueAfterFailure = false
        // A test that failed on its side leaves the phone there.
        XCUIDevice.shared.orientation = .portrait
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        card = home.appendingPathComponent("X-T50")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: folder), to: card)
    }

    override func tearDown() async throws {
        app.terminate()
        if card.path != "/" { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
    }

    // MARK: Getting there

    private var pane: XCUIElement { app.images.matching(identifier: "pane").firstMatch }
    private var rail: XCUIElement { app.descendants(matching: .any).matching(identifier: "rail").firstMatch }
    private var undo: XCUIElement { app.buttons["Undo"].firstMatch }
    /// "3 of 46, Yes"
    private var place: Int { Int((rail.value as? String ?? "").prefix { $0.isNumber }) ?? -1 }
    private var mark: String { (rail.value as? String ?? "").components(separatedBy: ", ").last ?? "" }

    private func open(at tile: Int = 0) {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path, "POCKET_SEPARATE": "0"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let tiles = app.cells.matching(identifier: "tile")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 30))
        sleep(3)
        app.toTheOldest()
        let frame = app.tilesInView()[tile].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        sleep(1)
    }

    // MARK: The thumb

    private func middle(_ element: XCUIElement) -> CGPoint { CGPoint(x: element.frame.midX, y: element.frame.midY) }

    /// One flick on or back along the strip.
    private func flick(_ by: Int, from start: Double = 0) -> Fingers.Path {
        // The ticks follow the thumb: sliding left goes on.
        let from = middle(rail)
        return Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 26, y: from.y), from: start, to: start + 0.08)
    }

    /// A push up or down, held a moment where the sign shows.
    private func push(up: Bool, by travel: CGFloat = 90, hold: Double = 0.12, from start: Double = 0) -> Fingers.Path {
        let from = middle(rail), to = CGPoint(x: from.x + 6, y: from.y + (up ? -travel : travel))
        return Fingers.line(from, to, from: start, to: start + 0.18) + [(to, start + 0.18 + hold)]
    }

    /// A straight stroke that takes so long, and then lifts.
    private func stroke(from: CGPoint, by: CGVector, taking time: Double, hold: Double = 0) -> Fingers.Path {
        let to = CGPoint(x: from.x + by.dx, y: from.y + by.dy)
        return Fingers.line(from, to, from: 0, to: time) + (hold > 0 ? [(to, time + hold)] : [])
    }

    /// Slides four photos on, stays a moment, and pushes to this height over or under the landing.
    private func slideThenPush(from landed: CGPoint, to height: CGFloat, drift: CGFloat = 0, hold: Double = 0.15) -> Fingers.Path {
        let slid = CGPoint(x: landed.x - 96, y: landed.y + drift), end = CGPoint(x: slid.x + 4, y: landed.y + height)
        return [(landed, 0)] + Fingers.line(landed, slid, from: 0.1, to: 0.9) + Fingers.line(slid, end, from: 1.3, to: 1.55) + [(end, 1.55 + hold)]
    }

    private func isGone(_ words: String) {
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5), words)
        XCTAssertTrue(app.cells.matching(identifier: "tile").firstMatch.isHittable, "\(words): the grid is back")
    }

    /// The fingers do not turn with the phone: they are told where a place is on the upright screen.
    private func turned(_ path: Fingers.Path, upright: CGSize) -> Fingers.Path { path.map { (CGPoint(x: upright.width - $0.point.y, y: $0.point.x), $0.time) } }

    private func nothingIsMarked(_ words: String) {
        XCTAssertEqual(mark, "Unmarked", words)
        XCTAssertFalse(undo.isEnabled, words)
    }

    // MARK: The strip

    /// Five flicks on and five back show the same photos in the other order, and mark nothing.
    func testTheStrip() {
        open()
        let first = place
        XCTAssertEqual(first, 1, "the first tile is the first photo")
        var seen = [pane.label]
        for _ in 0..<5 {
            Fingers.play([flick(1)])
            seen.append(pane.label)
        }
        XCTAssertEqual(place, first + 5, "five flicks on")
        XCTAssertEqual(Set(seen).count, 6, "every flick shows another photo")
        nothingIsMarked("flicking on")
        for index in (0..<5).reversed() {
            Fingers.play([flick(-1)])
            XCTAssertEqual(pane.label, seen[index], "back at \(index)")
        }
        XCTAssertEqual(place, first)
        nothingIsMarked("flicking back")

        // As fast as a thumb goes: forty flicks in four seconds, on and back in turn.
        Fingers.play((0..<40).map { flick($0 % 2 == 0 ? 1 : -1, from: Double($0) * 0.1) })
        XCTAssertEqual(pane.label, seen[0], "rapid flicking ends where it began")
        nothingIsMarked("rapid flicking")

        // A long flick runs on, and a push that lands on the running wheel only stops it.
        let end = CGPoint(x: rail.frame.maxX - 60, y: rail.frame.midY), wide = CGVector(dx: -120, dy: 0)
        Fingers.play([stroke(from: end, by: wide, taking: 0.2)]); sleep(2)
        let far = place
        XCTAssertGreaterThan(far, first + 12, "a long flick runs on")
        let long = Fingers.line(end, CGPoint(x: end.x + wide.dx, y: end.y), from: 0, to: 0.2), wheel = middle(rail)
        Fingers.play([long, Fingers.line(wheel, CGPoint(x: wheel.x, y: wheel.y - 90), from: 0.35, to: 0.47)]); usleep(600_000)
        let stopped = place
        sleep(1)
        XCTAssertEqual(place, stopped, "the wheel stands still")
        XCTAssertGreaterThan(stopped, far + 5)
        nothingIsMarked("stopping the wheel")
        let start = CGPoint(x: rail.frame.minX + 60, y: rail.frame.midY)
        for _ in 0..<12 where place > first { Fingers.play([stroke(from: start, by: CGVector(dx: 200, dy: 0), taking: 0.15)]); sleep(2) }
        XCTAssertEqual(pane.label, seen[0])

        // A tap beside the middle goes one on or back.
        let strip = rail.frame, right = CGPoint(x: strip.midX + 120, y: strip.midY), left = CGPoint(x: strip.midX - 120, y: strip.midY)
        Fingers.play([[(right, 0), (right, 0.05)]])
        XCTAssertEqual(place, first + 1, "a tap on the right goes on")
        Fingers.play([[(left, 0), (left, 0.05)]])
        XCTAssertEqual(place, first, "a tap on the left goes back")
        nothingIsMarked("tapping")

        // The start is felt and said, and holds.
        Fingers.play([flick(-1)])
        XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 2))
        XCTAssertEqual(place, 1)

        // Zooming in, flicking while zoomed and zooming out mark nothing either.
        let center = middle(pane)
        Fingers.play([[(center, 0), (center, 0.04)], [(center, 0.16), (center, 0.2)]])
        sleep(1)
        shot("strip-zoomed-a")
        Fingers.play([flick(1)])
        usleep(400_000)
        shot("strip-zoomed-b")
        XCTAssertEqual(place, first + 1, "the flick works while zoomed")
        Fingers.play([flick(-1)])
        // Out again by the same double tap, in with two fingers, and out.
        Fingers.play([[(center, 0), (center, 0.04)], [(center, 0.16), (center, 0.2)]])
        sleep(1)
        pane.pinch(withScale: 2.5, velocity: 2)
        sleep(1)
        Fingers.play([[(center, 0), (center, 0.04)], [(center, 0.16), (center, 0.2)]])
        sleep(1)
        XCTAssertEqual(place, first)
        nothingIsMarked("zooming")

        // A push that stops short, or comes back, marks nothing.
        Fingers.play([push(up: true, by: 50)])
        let from = middle(rail), high = CGPoint(x: from.x, y: from.y - 90)
        Fingers.play([Fingers.line(from, high, from: 0, to: 0.2) + Fingers.line(high, from, from: 0.3, to: 0.5)])
        nothingIsMarked("a push taken back")

        // Yes here, No on the next, and both are still there on the way back.
        Fingers.play([push(up: true)])
        XCTAssertEqual(place, first)
        XCTAssertEqual(mark, "Yes")
        XCTAssertEqual(pane.value as? String, "Yes")
        Fingers.play([flick(1)])
        Fingers.play([push(up: false)])
        XCTAssertEqual(place, first + 1)
        XCTAssertEqual(mark, "No")
        Fingers.play([flick(-1)])
        XCTAssertEqual(mark, "Yes")
        Fingers.play([flick(1)])
        undo.tap()
        XCTAssertEqual(place, first + 1, "undo stays with the photo")
        XCTAssertEqual(mark, "Unmarked")
        undo.tap()
        XCTAssertEqual(place, first)
        nothingIsMarked("after two undos")
    }

    // MARK: The photo

    /// From the middle, the top, the black and the side: a slide goes through the photos, and a push at its end
    /// marks the last one seen. A push alone marks nothing.
    func testSlideThePhotoThenPush() {
        open(at: 8)
        let photo = pane.frame, first = place
        for (name, x, y, height, wanted) in [("the middle", 0.6, 0.5, -84.0, "Yes"), ("the top", 0.6, 0.06, 70, "No"), ("the black below", 0.9, 0.95, -84, "Yes"), ("the right side", 0.97, 0.4, 70, "No")] {
            Fingers.play([slideThenPush(from: CGPoint(x: photo.minX + photo.width * x, y: photo.minY + photo.height * y), to: height)]); usleep(300_000)
            XCTAssertEqual(place, first + 4, "\(name): four photos on, and none by the push")
            XCTAssertEqual(mark, wanted, name)
            undo.tap()
            // It rests first. Without that the simulator plays the first half late, and what is left is a flick.
            let left = CGPoint(x: rail.frame.midX - 34, y: rail.frame.midY)
            Fingers.play([[(left, 0)] + Fingers.line(left, CGPoint(x: left.x + 70, y: left.y), from: 0.1, to: 0.7)])
            XCTAssertEqual(place, first)
        }
        // One on and one back is a slide too, and far down after that is No and not the way out.
        let from = middle(pane), aside = CGPoint(x: from.x - 32, y: from.y), low = CGPoint(x: from.x, y: from.y + 220)
        Fingers.play([[(from, 0)] + Fingers.line(from, aside, from: 0.1, to: 0.4) + Fingers.line(aside, from, from: 0.7, to: 1) + Fingers.line(from, low, from: 1.3, to: 1.6) + [(low, 1.7)]])
        XCTAssertEqual(mark, "No")
        XCTAssertEqual(place, first, "and the photo is there")
        undo.tap()
        // A quick swipe is one photo, however long it is, also after a rest.
        for (index, length) in [100.0, 220].enumerated() {
            Fingers.play([[(from, 0)] + Fingers.line(from, CGPoint(x: from.x - length, y: from.y), from: 0.12, to: 0.27)])
            XCTAssertEqual(place, first + index + 1, "a quick swipe of \(length) points")
        }
        for _ in 0..<2 { Fingers.play([stroke(from: from, by: CGVector(dx: 160, dy: 0), taking: 0.15)]) }
        XCTAssertEqual(place, first)
        // Up alone does nothing.
        Fingers.play([stroke(from: from, by: CGVector(dx: 4, dy: -200), taking: 0.25)])
        XCTAssertEqual(place, first)
        nothingIsMarked("a slide up")
    }

    /// Yes and No go on. The lit one stays, two quick presses mark only what was on the screen, and Undo goes back one photo at a time.
    func testYesAndNoGoOn() {
        open()
        func counter(_ number: Int, _ words: String) { XCTAssertTrue(app.staticTexts["\(number) of 46"].waitForExistence(timeout: 3), words) }
        let yes = middle(app.buttons["Yes"]), no = middle(app.buttons["No"])
        app.buttons["Yes"].tap(); counter(2, "Yes")
        app.buttons["No"].tap(); counter(3, "No")
        swipe(-1); counter(2, "back")
        XCTAssertEqual(pane.value as? String, "No")
        app.buttons["No"].tap(); usleep(400_000)
        counter(2, "the lit button stays")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        app.buttons["No"].tap(); counter(3, "and marks again")
        // Both thumbs are down before the first one lifts: the second means the photo that has gone.
        Fingers.play([[(yes, 0), (yes, 0.2)], [(no, 0.1), (no, 0.5)]]); usleep(400_000)
        counter(4, "one of two thumbs")
        XCTAssertEqual(pane.value as? String, "Unmarked", "the photo that came has no mark")
        swipe(-1)
        // Which of the two it is depends on the simulator, which lifts and lands both when one goes.
        XCTAssertNotEqual(pane.value as? String, "Unmarked", "the photo that was on the screen has the mark")
        for number in [3, 2, 2, 2, 1] { undo.tap(); counter(number, "undo to \(number)") }
        XCTAssertFalse(undo.isEnabled)
        // Played as one, these come 70 ms apart, before the next photo is drawn: only the first one marks.
        Fingers.play([[(yes, 0), (yes, 0.06)], [(yes, 0.3), (yes, 0.36)], [(yes, 0.6), (yes, 0.66)]]); usleep(600_000)
        counter(2, "a double press marks one photo")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        // One after the other they come as fast as a thumb goes that looks at each photo, and all count.
        for _ in 0..<3 { Fingers.play([[(yes, 0), (yes, 0.06)]]) }
        counter(5, "three quick presses")
        // Marks from the newer to the older photos go on that way, also after Undo, and the first photo stays.
        swipe(-1); swipe(-1); counter(3, "back to a photo before the last mark")
        app.buttons["No"].tap(); counter(2, "on to the older one")
        app.buttons["No"].tap(); counter(1, "and the next")
        undo.tap(); counter(2, "undo")
        app.buttons["No"].tap(); counter(1, "the way is the same after Undo")
        app.buttons["No"].tap()
        XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 2)); counter(1, "the first photo stays")
    }

    // MARK: A stroke that is cut off

    /// M4. A second finger ends the stroke, wherever the two come down. Nothing is marked.
    func testASecondFingerEndsTheStroke() {
        open(at: 8)
        let thumb = middle(rail), photo = middle(pane), aside = CGPoint(x: photo.x - 150, y: photo.y + 40)
        let onStrip = push(up: true, hold: 1.4), onPhoto = slideThenPush(from: CGPoint(x: photo.x + 60, y: photo.y), to: -84, hold: 1.4)
        for (name, path, at, other) in [("the strip, then the photo", onStrip, 0.6, photo), ("the strip, then the strip", onStrip, 0.6, CGPoint(x: thumb.x + 120, y: thumb.y)), ("the photo, then the photo", onPhoto, 2, aside)] {
            // The thumb alone marks. With another finger that taps while it is up, it does not.
            Fingers.play([path])
            XCTAssertEqual(mark, "Yes", "\(name): one finger")
            undo.tap()
            Fingers.play([path, [(other, at), (other, at + 0.2)]])
            nothingIsMarked("\(name): two fingers")
        }
        // Two fingers that close from above and below are a pinch, though each goes far enough for a mark.
        Fingers.play([Fingers.line(CGPoint(x: photo.x, y: photo.y - 180), CGPoint(x: photo.x, y: photo.y - 20), from: 0, to: 0.4), Fingers.line(CGPoint(x: photo.x + 20, y: photo.y + 180), CGPoint(x: photo.x + 20, y: photo.y + 20), from: 0.08, to: 0.4)])
        XCTAssertTrue(rail.exists)
        nothingIsMarked("a pinch")
    }

    /// S4. Turning the phone, or leaving the app, ends the stroke: the mark it was about to give is not given.
    func testATurnEndsTheStroke() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        open(at: 8)
        defer { XCUIDevice.shared.orientation = .portrait }
        let from = CGPoint(x: pane.frame.midX + 60, y: pane.frame.midY), upright = app.frame.size
        Fingers.play([slideThenPush(from: from, to: -84, hold: 1)])
        XCTAssertEqual(mark, "Yes", "the same push marks when nothing gets in its way")
        undo.tap()
        Fingers.play([slideThenPush(from: from, to: -84, hold: 5)], background: true)
        Thread.sleep(forTimeInterval: 2.8)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 5)
        nothingIsMarked("a push that the turn interrupted")

        // From one side to the other the strip stays where it is, and the stroke ends all the same.
        let thumb = middle(rail), high = CGPoint(x: thumb.x + 6, y: thumb.y - 90)
        Fingers.play([turned(Fingers.line(thumb, high, from: 0, to: 0.2) + [(high, 0.4)], upright: upright)])
        XCTAssertEqual(mark, "Yes", "the same push marks on the turned phone when nothing gets in its way")
        app.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        nothingIsMarked("taken back")
        // The strip is as low as it can be there: a push down from its middle has just enough room.
        Fingers.play([turned(Fingers.line(thumb, CGPoint(x: thumb.x + 4, y: app.frame.maxY - 5), from: 0, to: 0.2), upright: upright)])
        XCTAssertEqual(mark, "No", "a push down from the strip at the lower edge")
        app.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        nothingIsMarked("taken back again")
        Fingers.play([turned(Fingers.line(thumb, high, from: 0, to: 0.2) + [(high, 5)], upright: upright)], background: true)
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval: 5)
        nothingIsMarked("a push that the turn from side to side interrupted")

        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        nothingIsMarked("and back upright")
        Fingers.play([push(up: true)])
        XCTAssertEqual(mark, "Yes", "the strip works again")
    }

    /// An iPad held sideways in both hands. A thumb pushes on the strip, or slides on the photo and then pushes,
    /// while the other hand rests on the screen.
    func testThumbsOnASidewaysPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = true
        open(at: 5)
        defer { XCUIDevice.shared.orientation = .portrait }
        let upright = app.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        let photo = pane.frame, strip = rail.frame, first = place
        func thumb(_ from: CGPoint, _ dx: CGFloat, _ dy: CGFloat, _ time: Double = 0.18, at start: Double = 0) -> Fingers.Path {
            turned(Fingers.line(from, CGPoint(x: from.x + dx, y: from.y + dy), from: start, to: start + time), upright: upright)
        }
        func check(_ wanted: String, _ words: String, at photos: ClosedRange<Int> = 0...0) {
            usleep(250_000)
            XCTAssertEqual(mark, wanted, words)
            XCTAssertTrue(photos.contains(place - first), "\(words): \(place - first) photos on")
            if undo.isEnabled { undo.tap() }
        }
        for (spot, x, y) in [("the middle", 0.5, strip.midY), ("the right end", 0.95, strip.minY + 6), ("the lowest part", 0.8, strip.maxY - 3)] {
            let from = CGPoint(x: strip.minX + strip.width * x, y: y)
            for (way, dx, dy, time) in [("up, leaning", -60.0, -100.0, 0.18), ("up, quick", 4, -80, 0.07)] { Fingers.play([thumb(from, dx, dy, time)]); check("Yes", "\(spot), \(way)") }
            // Under the lowest part there is no room for a push down.
            if y < strip.maxY - 10 { Fingers.play([thumb(from, 4, min(55, app.frame.maxY - y - 3))]); check("No", "\(spot), down") }
        }
        let hand = CGPoint(x: 14, y: 400), from = CGPoint(x: strip.maxX - 200, y: strip.midY), edge = CGPoint(x: photo.maxX - 40, y: photo.midY)
        Fingers.play([turned([(hand, 0), (hand, 1.2)], upright: upright), thumb(from, 0, -100, at: 0.5)]); check("Yes", "the strip, with a hand resting on the photo")
        // Two fingers that come down together are a pinch, and mark nothing.
        Fingers.play([turned([(hand, 0), (hand, 0.6)], upright: upright), thumb(from, 0, -100, at: 0.05)]); check("Unmarked", "two fingers together")
        let slide = slideThenPush(from: edge, to: -84).map { (point: $0.point, time: $0.time + 0.5) }
        // A moment without news of the finger, on a busy Mac, costs the wheel one photo.
        Fingers.play([turned([(hand, 0), (hand, 2.6)], upright: upright), turned(slide, upright: upright)]); check("Yes", "the photo, with a hand resting on it", at: 3...4)
        Fingers.play([thumb(CGPoint(x: edge.x, y: photo.minY + photo.height * 0.4), 0, 200, 0.2)])
        isGone("a slide down on the photo")
    }

    /// One photo on or back by a drag of 40 points across the photo.
    private func swipe(_ by: Int) {
        let from = middle(pane)
        Fingers.play([Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 40, y: from.y), from: 0, to: 0.1)])
    }
}
