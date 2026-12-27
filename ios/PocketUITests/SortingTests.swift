import XCTest

/// Sorting in the viewer, on a folder that stands for a card. Tools/make-card.swift makes
/// one; POCKET_CARD_FOLDER says where it is. Fingers move with exact timing, as a thumb would.
@MainActor final class SortingFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private var card = URL(fileURLWithPath: "/")
    private let environment = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        continueAfterFailure = false
        // A test that failed on its side leaves the phone there.
        XCUIDevice.shared.orientation = .portrait
        guard let folder = environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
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

    private func open(_ more: [String: String] = [:], at tile: Int = 0) {
        app.launchEnvironment = more.merging(["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path]) { $1 }
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let tiles = app.cells.matching(identifier: "tile")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 30))
        // POCKET_EARLY goes in before the grid has read its tiles from the card.
        let isEarly = environment["POCKET_EARLY"] != nil
        if !isEarly { sleep(3) }
        tiles.element(boundBy: tile).tap()
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        if !isEarly { sleep(1) }
    }

    private func shot(_ name: String) {
        guard let folder = environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    // MARK: The thumb

    private func middle(_ element: XCUIElement) -> CGPoint { CGPoint(x: element.frame.midX, y: element.frame.midY) }

    /// Where the photo and the strip are, asked once. Asking the app where something is keeps its
    /// main thread busy, which the timing test must not do while it measures.
    private var known: (pane: CGRect, rail: CGRect)?

    /// One flick on or back along the strip.
    private func flick(_ by: Int, from start: Double = 0) -> Fingers.Path {
        // The ticks follow the thumb: sliding left goes on.
        let from = known.map { CGPoint(x: $0.rail.midX, y: $0.rail.midY) } ?? middle(rail)
        return Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 26, y: from.y), from: start, to: start + 0.08)
    }

    /// A push up or down, held a moment where the sign shows.
    private func push(up: Bool, by travel: CGFloat = 90, hold: Double = 0.12, from start: Double = 0) -> Fingers.Path {
        let from = middle(rail), to = CGPoint(x: from.x + 6, y: from.y + (up ? -travel : travel))
        return Fingers.line(from, to, from: start, to: start + 0.18) + [(to, start + 0.18 + hold)]
    }

    private func doubleTap(_ point: CGPoint) {
        Fingers.play([[(point, 0), (point, 0.04)], [(point, 0.16), (point, 0.2)]])
    }

    /// A straight stroke that takes so long, and then lifts.
    private func stroke(from: CGPoint, by: CGVector, taking time: Double, hold: Double = 0) -> Fingers.Path {
        let to = CGPoint(x: from.x + by.dx, y: from.y + by.dy)
        return Fingers.line(from, to, from: 0, to: time) + (hold > 0 ? [(to, time + hold)] : [])
    }

    /// Slides four photos on, stays a moment, and pushes to this height over or under the landing.
    private func slideThenPush(from landed: CGPoint, to height: CGFloat, drift: CGFloat = 0, hold: Double = 0.15) -> Fingers.Path {
        let slid = CGPoint(x: landed.x - 120, y: landed.y + drift), end = CGPoint(x: slid.x + 4, y: landed.y + height)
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

    /// Twenty flicks on and twenty back show the same photos in the other order, and mark nothing.
    func testTheStrip() {
        open()
        let first = place
        var seen = [pane.label]
        for _ in 0..<20 {
            Fingers.play([flick(1)])
            seen.append(pane.label)
        }
        XCTAssertEqual(place, first + 20, "twenty flicks on")
        XCTAssertEqual(Set(seen).count, 21, "every flick shows another photo")
        nothingIsMarked("flicking on")
        for index in (0..<20).reversed() {
            Fingers.play([flick(-1)])
            XCTAssertEqual(pane.label, seen[index], "back at \(index)")
        }
        XCTAssertEqual(place, first)
        nothingIsMarked("flicking back")

        // As fast as a thumb goes: forty flicks in four seconds, on and back in turn.
        Fingers.play((0..<40).map { flick($0 % 2 == 0 ? 1 : -1, from: Double($0) * 0.1) })
        XCTAssertEqual(pane.label, seen[0], "rapid flicking ends where it began")
        nothingIsMarked("rapid flicking")

        // The start is felt and said, and holds.
        Fingers.play([flick(-1)])
        if first == 1 {
            XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 2))
            XCTAssertEqual(place, 1)
        }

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
            Fingers.play([stroke(from: CGPoint(x: rail.frame.midX - 60, y: rail.frame.midY), by: CGVector(dx: 120, dy: 0), taking: 0.5)])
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

    /// Straight down goes back to the grid, however it drifts, and marks nothing.
    func testSlideDownCloses() {
        open()
        let from = middle(pane), low = CGPoint(x: from.x + 4, y: from.y + 200)
        Fingers.play([stroke(from: from, by: CGVector(dx: 2, dy: 45), taking: 0.4, hold: 0.3)])
        XCTAssertTrue(rail.exists, "a little way down springs back")
        nothingIsMarked("a short pull")
        Fingers.play([Fingers.line(from, low, from: 0, to: 0.25) + Fingers.line(low, CGPoint(x: low.x - 160, y: low.y), from: 0.25, to: 0.6)])
        isGone("a slide down that drifts")
        XCTAssertFalse(app.tiles().contains { $0.value.hasPrefix("Yes") || $0.value.hasPrefix("No") }, "nothing is marked")
        // Zoomed in, a finger moves the photo about. The strip and the buttons work.
        app.cells.matching(identifier: "tile").element(boundBy: 0).tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 5)); sleep(1)
        doubleTap(from); sleep(1)
        Fingers.play([slideThenPush(from: from, to: 90)]); Fingers.play([stroke(from: from, by: CGVector(dx: 0, dy: 200), taking: 0.25)]); sleep(1)
        XCTAssertEqual(place, 1)
        nothingIsMarked("moving a zoomed photo")
        Fingers.play([flick(1)]); Fingers.play([push(up: true)])
        XCTAssertEqual(rail.value as? String, "2 of 46, Yes")
        app.buttons["No"].tap(); usleep(400_000)
        XCTAssertEqual(rail.value as? String, "3 of 46, Unmarked", "No goes on")
    }

    /// Videos still play, the last photo stays when it is marked, and a phone on its side has everything too.
    func testVideoAndLandscape() throws {
        open()
        Fingers.play([flick(-1)])
        // The video is the last file on the card.
        // A thumb that slides to the end of the strip and rests there lets the photos run on.
        let end = CGPoint(x: rail.frame.minX + 8, y: rail.frame.midY)
        // Sixteen seconds are twice what 45 photos need, for a Mac that is busy with other things.
        Fingers.play([Fingers.line(middle(rail), end, from: 0, to: 0.4) + [(end, 16)]])
        XCTAssertEqual(place, 46)
        // The end is said each time he asks for more.
        sleep(4)
        Fingers.play([flick(1)])
        XCTAssertTrue(app.staticTexts["Last photo"].waitForExistence(timeout: 3))
        XCTAssertEqual(place, 46)
        XCTAssertFalse(undo.isEnabled, "running on marks nothing")
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5), "the video has its button")
        // Play stands in a lower corner, so that a swipe can begin in the middle of the photo.
        XCTAssertGreaterThan(play.frame.minY, pane.frame.midY + 40, "below the middle")
        XCTAssertLessThan(play.frame.maxX, pane.frame.midX, "and to the left of it")
        Fingers.play([stroke(from: middle(pane), by: CGVector(dx: 160, dy: 0), taking: 0.15)])
        XCTAssertEqual(place, 45, "a swipe from the middle of the video goes back")
        Fingers.play([stroke(from: middle(pane), by: CGVector(dx: -160, dy: 0), taking: 0.15)])
        XCTAssertEqual(place, 46)
        XCTAssertFalse(undo.isEnabled, "swiping the photo marks nothing")
        sleep(4)
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["Last photo"].waitForExistence(timeout: 3))
        XCTAssertEqual(rail.value as? String, "46 of 46, Yes", "the last one stays, with its mark")
        undo.tap()
        play.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10))
        app.buttons["Close"].tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let upright = app.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        // XCTest's own drags here: the fingers above do not turn with the phone.
        let before = place, thumb = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        thumb.press(forDuration: 0.05, thenDragTo: thumb.withOffset(CGVector(dx: 40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertEqual(place, before - 1, "sliding right goes back")
        thumb.press(forDuration: 0.05, thenDragTo: thumb.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(mark, "Yes")
        // The strip stands right above the bar of the system. No is still within reach, from its lowest part too.
        XCTAssertGreaterThanOrEqual(app.frame.maxY - rail.frame.maxY, 28, "room for the shortest push down")
        XCTAssertLessThanOrEqual(app.frame.maxY - rail.frame.maxY, 29, "and no more than that")
        thumb.press(forDuration: 0.05, thenDragTo: thumb.withOffset(CGVector(dx: 0, dy: 50)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(mark, "No", "a push down on a phone on its side")
        app.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertEqual(mark, "Yes")
        let low = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        low.press(forDuration: 0.05, thenDragTo: low.withOffset(CGVector(dx: 0, dy: 27)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(mark, "No", "from the lowest part of the strip")
        XCTAssertGreaterThan(pane.frame.height, app.frame.height * 0.75, "the photo keeps most of the height")
        // On the photo a slide goes first, and the buttons go on.
        let here = place, from = CGPoint(x: pane.frame.midX - 60, y: pane.frame.midY), slid = CGPoint(x: from.x + 120, y: from.y), high = CGPoint(x: slid.x, y: slid.y - 90)
        Fingers.play([turned([(from, 0)] + Fingers.line(from, slid, from: 0.1, to: 0.9) + Fingers.line(slid, high, from: 1.3, to: 1.5) + [(high, 1.6)], upright: upright)])
        XCTAssertEqual(rail.value as? String, "\(here - 4) of 46, Yes", "a slide and a push on the photo")
        app.buttons["No"].tap()
        XCTAssertEqual(place, here - 3, "No goes on")
    }

    /// F and D go on as the buttons do, and the arrows and Z go through the photos.
    func testKeys() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        open()
        func now(_ wanted: String, _ words: String) { usleep(400_000); XCTAssertEqual(rail.value as? String, wanted, words) }
        app.typeKey(.rightArrow, modifierFlags: []); app.typeKey(.rightArrow, modifierFlags: []); app.typeKey(.leftArrow, modifierFlags: [])
        now("2 of 46, Unmarked", "two on and one back")
        app.typeKey("f", modifierFlags: []); now("3 of 46, Unmarked", "F goes on")
        app.typeKey("d", modifierFlags: []); now("4 of 46, Unmarked", "and so does D")
        app.typeKey(.leftArrow, modifierFlags: []); now("3 of 46, No", "back")
        app.typeKey("d", modifierFlags: []); now("3 of 46, Unmarked", "taking a mark away stays")
        app.typeKey("z", modifierFlags: []); app.typeKey("z", modifierFlags: []); app.typeKey("z", modifierFlags: [])
        now("2 of 46, Unmarked", "Undo goes back to the first of them")
        // The touch takes the whole width, and the ticks stay in the middle.
        XCTAssertEqual(rail.frame.width, app.frame.width, accuracy: 1)
        Fingers.play([stroke(from: CGPoint(x: rail.frame.maxX - 40, y: rail.frame.midY), by: CGVector(dx: -60, dy: 0), taking: 0.3)])
        now("4 of 46, Unmarked", "a slide at the far end of the strip")
        app.typeKey(" ", modifierFlags: [])
        isGone("Space closes")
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
    }

    /// Yes and No count from the place where the thumb landed, also after it slid through photos and drifted.
    /// FlowTouchTests has the whole table.
    func testAPushCountsFromWhereTheThumbLanded() {
        open(at: 8)
        let strip = rail.frame, first = place
        for (name, y, drift, height, wanted) in [("rose 30, up", strip.minY + 3, -30.0, -74.0, "Yes"), ("sank 20, down", strip.maxY - 3, 20, 56, "No"), ("rose 30, back", strip.midY, -30, 0, "Unmarked")] {
            Fingers.play([slideThenPush(from: CGPoint(x: strip.midX + 60, y: y), to: height, drift: drift)]); usleep(250_000)
            XCTAssertEqual(mark, wanted, name)
            XCTAssertEqual(place, first + 4, "\(name): four photos on, and none by the push")
            if undo.isEnabled { undo.tap() }
            Fingers.play([stroke(from: CGPoint(x: strip.midX - 60, y: strip.midY), by: CGVector(dx: 120, dy: 0), taking: 0.5)])
            XCTAssertEqual(place, first)
        }
    }

    // MARK: The review of 440700a

    /// M1 and M2 upright. The ticks follow the thumb, taps keep their sides, and down is nearer than up.
    func testTheStripFollowsTheThumb() {
        open()
        let strip = rail.frame, first = place
        // A right thumb near the edge has the whole strip to go on.
        let thumb = CGPoint(x: strip.maxX - 60, y: strip.midY)
        Fingers.play([stroke(from: thumb, by: CGVector(dx: -150, dy: 0), taking: 0.5)])
        XCTAssertEqual(place, first + 5, "sliding left goes on, a photo every 30 points")
        Fingers.play([stroke(from: CGPoint(x: strip.midX, y: strip.midY), by: CGVector(dx: 60, dy: 0), taking: 0.3)])
        XCTAssertEqual(place, first + 3, "and right goes back")
        let right = CGPoint(x: strip.midX + 120, y: strip.midY), left = CGPoint(x: strip.midX - 120, y: strip.midY)
        Fingers.play([[(right, 0), (right, 0.05)]])
        XCTAssertEqual(place, first + 4, "a tap on the right goes on")
        Fingers.play([[(left, 0), (left, 0.05)]])
        XCTAssertEqual(place, first + 3, "a tap on the left goes back")
        nothingIsMarked("sliding and tapping")
        // 52 points: enough down, not enough up.
        Fingers.play([push(up: true, by: 52)])
        nothingIsMarked("52 points up")
        Fingers.play([push(up: false, by: 52)])
        XCTAssertEqual(mark, "No", "52 points down")
        undo.tap()
    }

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

    /// M5. Close up, flicking between two photos shows the large picture at once, three are kept
    /// at most, and zooming out lets go of them. The app writes what it showed to a log.
    func testCloseUpFlicksStaySharp() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log").path
        defer { try? FileManager.default.removeItem(atPath: log) }
        open(["POCKET_FLICK_LOG": log])
        func lines(_ kinds: String...) -> [String] {
            ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { line in kinds.contains { line.hasPrefix($0) } }
        }
        // Every picture put in view, in the order it happened, by what it was.
        let shows = { lines("zoomed", "preview", "tile", "blank").map { String($0.prefix { $0 != " " }) } }
        known = (pane.frame, rail.frame)
        let center = CGPoint(x: known!.pane.midX, y: known!.pane.midY)
        doubleTap(center)
        sleep(4)
        Fingers.play([flick(1)])
        sleep(3)
        let before = shows().count
        for index in 0..<8 { Fingers.play([flick(index % 2 == 0 ? -1 : 1)]); usleep(400_000) }
        sleep(1)
        XCTAssertEqual(shows().count, before + 8)
        XCTAssertEqual(shows().suffix(8), Array(repeating: "zoomed", count: 8)[...], "back and forth between two photos, each time the large picture at once")
        let kept = lines("kept").compactMap { Int($0.dropFirst(5)) }
        XCTAssertEqual(kept.max(), 3, "the photo in view and the two beside it, nothing more")
        doubleTap(center)
        sleep(2)
        XCTAssertEqual(lines("kept").last, "kept=0", "zooming out lets go of them")
        nothingIsMarked("looking closely")
        print("NOTE \(lines("motion").first ?? "motion unknown")")
    }

    /// S2. At the end of the strip the thumb waits before the photos run on, and they begin slowly.
    func testRunOnWaitsAndStartsSlowly() {
        open()
        let strip = rail.frame, from = CGPoint(x: strip.midX, y: strip.midY), end = CGPoint(x: strip.minX + 8, y: strip.midY)
        Fingers.play([Fingers.line(from, end, from: 0, to: 0.4) + [(end, 0.65)]])
        let slid = place
        XCTAssertGreaterThan(slid, 5, "the slide itself goes through the photos")
        Fingers.play([stroke(from: end, by: CGVector(dx: from.x - end.x, dy: 0), taking: 0.4)])
        // On a busy Mac the counter is still on its way when the finger is up.
        for _ in 0..<20 where place != 1 { usleep(100_000) }
        XCTAssertEqual(place, 1, "and back")
        // A quarter of a second at the end is not yet a wish for more. A full second is two or three photos.
        Fingers.play([Fingers.line(from, end, from: 0, to: 0.4) + [(end, 1.4)]])
        XCTAssertTrue((1...3).contains(place - slid), "\(place - slid) photos ran on in a second")
        nothingIsMarked("running on")
    }

    /// S4. Turning the phone ends the stroke: the mark it was about to give is not given.
    func testTurningThePhoneEndsTheStroke() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        open(at: 8)
        defer { XCUIDevice.shared.orientation = .portrait }
        let from = CGPoint(x: pane.frame.midX + 60, y: pane.frame.midY)
        Fingers.play([slideThenPush(from: from, to: -84, hold: 1)])
        XCTAssertEqual(mark, "Yes", "the same push marks when nothing gets in its way")
        undo.tap()
        Fingers.play([slideThenPush(from: from, to: -84, hold: 5)], background: true)
        Thread.sleep(forTimeInterval: 2.8)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 5)
        nothingIsMarked("a push that the turn interrupted")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        nothingIsMarked("and back upright")
        Fingers.play([push(up: true)])
        XCTAssertEqual(mark, "Yes", "the strip works again")
    }

    /// From one side to the other the strip stays where it is, and the stroke ends all the same.
    func testTurningThePhoneOverEndsTheStroke() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        open()
        defer { XCUIDevice.shared.orientation = .portrait }
        let upright = app.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        let thumb = middle(rail), high = CGPoint(x: thumb.x + 6, y: thumb.y - 90)
        Fingers.play([turned(Fingers.line(thumb, high, from: 0, to: 0.2) + [(high, 0.4)], upright: upright)])
        try XCTSkipUnless(mark == "Yes", "the fingers did not find the strip of the turned phone")
        app.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        nothingIsMarked("taken back")
        Fingers.play([turned(Fingers.line(thumb, high, from: 0, to: 0.2) + [(high, 5)], upright: upright)], background: true)
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval: 5)
        nothingIsMarked("a push that the turn interrupted")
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
        XCTAssertGreaterThanOrEqual(app.frame.maxY - strip.maxY, 27, "room for the shortest push down")
        func thumb(_ from: CGPoint, _ dx: CGFloat, _ dy: CGFloat, _ time: Double = 0.18, at start: Double = 0) -> Fingers.Path {
            turned(Fingers.line(from, CGPoint(x: from.x + dx, y: from.y + dy), from: start, to: start + time), upright: upright)
        }
        func check(_ wanted: String, _ words: String, at photo: Int = 0) {
            usleep(250_000)
            XCTAssertEqual(mark, wanted, words)
            XCTAssertEqual(place, first + photo, words)
            if undo.isEnabled { undo.tap() }
        }
        for (spot, x, y) in [("the middle", 0.5, strip.midY), ("the right end", 0.95, strip.minY + 6), ("the lowest part", 0.8, strip.maxY - 3)] {
            let from = CGPoint(x: strip.minX + strip.width * x, y: y)
            for (way, dx, dy, time) in [("up, leaning", -60.0, -100.0, 0.18), ("up, quick", 4, -80, 0.07)] { Fingers.play([thumb(from, dx, dy, time)]); check("Yes", "\(spot), \(way)") }
            Fingers.play([thumb(from, 4, min(55, app.frame.maxY - y - 3))]); check("No", "\(spot), down")
        }
        let hand = CGPoint(x: 14, y: 400), from = CGPoint(x: strip.maxX - 200, y: strip.midY), edge = CGPoint(x: photo.maxX - 40, y: photo.midY)
        Fingers.play([turned([(hand, 0), (hand, 1.2)], upright: upright), thumb(from, 0, -100, at: 0.5)]); check("Yes", "the strip, with a hand resting on the photo")
        // Two fingers that come down together are a pinch, and mark nothing.
        Fingers.play([turned([(hand, 0), (hand, 0.6)], upright: upright), thumb(from, 0, -100, at: 0.05)]); check("Unmarked", "two fingers together")
        let slide = slideThenPush(from: edge, to: -84).map { (point: $0.point, time: $0.time + 0.5) }
        Fingers.play([turned([(hand, 0), (hand, 2.6)], upright: upright), turned(slide, upright: upright)]); check("Yes", "the photo, with a hand resting on it", at: 4)
        Fingers.play([thumb(CGPoint(x: edge.x, y: photo.minY + photo.height * 0.4), 0, 200, 0.2)])
        isGone("a slide down on the photo")
    }

    /// One photo on or back by a drag of 40 points across the photo.
    private func swipe(_ by: Int) {
        let from = middle(pane)
        Fingers.play([Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 40, y: from.y), from: 0, to: 0.1)])
    }

    /// Times from the touch to the picture, written by the app to POCKET_FLICK_LOG: thirty flicks
    /// on, thirty back, then sixty as fast as a thumb goes. POCKET_SLOW holds every read back.
    func testFlickTimes() throws {
        guard let log = environment["POCKET_FLICK_LOG"] else { throw XCTSkip("No log named") }
        open(["POCKET_FLICK_LOG": log, "POCKET_CARD_SLOW": environment["POCKET_SLOW"] ?? "0"])
        known = (pane.frame, rail.frame)
        // POCKET_ZOOMED looks closely first: the same flicks at three times the size, then
        // back and forth between two photos, as he does with near-duplicates.
        if environment["POCKET_ZOOMED"] != nil {
            doubleTap(CGPoint(x: known!.pane.midX, y: known!.pane.midY))
            sleep(5)
            for _ in 0..<20 { Fingers.play([flick(1)]); usleep(500_000) }
            sleep(4)
            for _ in 0..<20 { Fingers.play([flick(-1)]); usleep(500_000) }
            sleep(4)
            for index in 0..<20 { Fingers.play([flick(index % 2 == 0 ? 1 : -1)]); usleep(300_000) }
            sleep(4)
            Fingers.play((0..<20).map { flick(1, from: Double($0) * 0.1) })
            sleep(8)
            return
        }
        // POCKET_ROCK outruns the card, then goes back and forth between two photos that it has
        // not given out yet. A card that begins a photo again each time never gets them sharp.
        if environment["POCKET_ROCK"] != nil {
            let ahead: [Fingers.Path] = (0..<14).map { flick(1, from: Double($0) * 0.1) }
            let rocking: [Fingers.Path] = (0..<24).map { flick($0 % 2 == 0 ? 1 : -1, from: 1.4 + Double($0) * 0.3) }
            Fingers.play(ahead + rocking)
            sleep(4)
            return
        }
        // POCKET_RAPID starts with the fast part, on photos that nothing has read yet.
        if environment["POCKET_RAPID"] == nil {
            for _ in 0..<30 { Fingers.play([flick(1)]); usleep(300_000) }
            sleep(3)
            for _ in 0..<30 { Fingers.play([flick(-1)]); usleep(300_000) }
            sleep(3)
        }
        Fingers.play((0..<30).map { flick(1, from: Double($0) * 0.1) })
        // Long enough for a slow card to hand over the photo the thumb stopped on.
        sleep(4)
        Fingers.play((0..<30).map { flick(-1, from: Double($0) * 0.1) })
        sleep(2)
    }
}
