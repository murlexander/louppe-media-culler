import XCTest

/// The ways to sort in the viewer, on a folder that stands for a card. Tools/make-card.swift makes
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

    private func open(_ flow: String, _ more: [String: String] = [:], at tile: Int = 0) {
        app.launchEnvironment = more.merging(["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path, "POCKET_FLOW": flow]) { $1 }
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
        if flow != "buttons" { XCTAssertTrue(rail.waitForExistence(timeout: 5)) }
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

    private func nothingIsMarked(_ words: String) {
        XCTAssertEqual(mark, "Unmarked", words)
        XCTAssertFalse(undo.isEnabled, words)
    }

    // MARK: Dial

    /// Twenty flicks on and twenty back show the same photos in the other order, and mark nothing.
    func testDial() {
        open("dial")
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
        shot("dial-zoomed-a")
        Fingers.play([flick(1)])
        usleep(400_000)
        shot("dial-zoomed-b")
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

    /// The switch keeps the photo, and the choice is there after a relaunch.
    func testTheFlowIsRememberedAndKeepsThePlace() {
        open("kept")
        Fingers.play([flick(1)]); Fingers.play([flick(1)])
        let label = pane.label
        app.buttons["flow"].tap()
        XCTAssertFalse(app.buttons["Tap"].exists || app.buttons["Swipe"].exists)
        app.buttons["Buttons"].tap()
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 3))
        XCTAssertEqual(pane.label, label, "the photo stays")
        app.terminate()
        app.launchEnvironment["POCKET_FLOW"] = "kept"
        app.launch()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        let tiles = app.cells.matching(identifier: "tile")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 30))
        sleep(2)
        tiles.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 5), "Buttons was the last choice")
        app.buttons["flow"].tap()
        app.buttons["Dial"].tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
    }

    /// Videos still play, and a phone on its side keeps the strip.
    func testVideoAndLandscape() throws {
        open("dial")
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
        play.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10))
        app.buttons["Close"].tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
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
        shot("dial-landscape")
        // The grid behind has an Undo of its own.
        for name in ["Undo", "flow"] {
            XCTAssertTrue(app.buttons.matching(identifier: name).allElementsBoundByIndex.contains { $0.isHittable }, name)
        }
    }

    /// F, D, the arrows and Z, with the strip in view.
    func testKeys() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        open("dial")
        let first = place
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertEqual(place, first + 1)
        app.typeKey("f", modifierFlags: [])
        XCTAssertEqual(mark, "Yes")
        app.typeKey("d", modifierFlags: [])
        XCTAssertEqual(mark, "No")
        app.typeKey("z", modifierFlags: [])
        XCTAssertEqual(mark, "Yes")
        // The touch takes the whole width, and the ticks stay in the middle.
        XCTAssertEqual(rail.frame.width, app.frame.width, accuracy: 1)
        let far = CGPoint(x: rail.frame.maxX - 40, y: rail.frame.midY)
        Fingers.play([stroke(from: far, by: CGVector(dx: -60, dy: 0), taking: 0.3)])
        XCTAssertEqual(place, first + 3, "a slide at the far end of the strip")
        shot("dial-pad")
    }

    /// F and D go on as the buttons do. Zoomed in on an iPad held sideways, the strip has nothing under it.
    func testKeysAndTheStripWithButtonsOnAPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        open("buttons")
        func counter(_ number: Int, _ words: String) { XCTAssertTrue(app.staticTexts["\(number) of 46"].waitForExistence(timeout: 3), words) }
        app.typeKey("f", modifierFlags: []); counter(2, "F goes on")
        app.typeKey("d", modifierFlags: []); counter(3, "and so does D")
        app.typeKey(.leftArrow, modifierFlags: []); counter(2, "back")
        XCTAssertEqual(pane.value as? String, "No")
        app.typeKey("d", modifierFlags: []); usleep(400_000)
        counter(2, "taking a mark away stays")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        app.typeKey("z", modifierFlags: []); app.typeKey("z", modifierFlags: []); app.typeKey("z", modifierFlags: [])
        counter(1, "Undo goes back to the first photo")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        pane.doubleTap()
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(app.frame.maxY - rail.frame.maxY, 27, "room for the shortest push down")
        shot("buttons-side-zoomed")
    }

    /// Buttons on a grid without stacks: a drag goes through all the photos, and only the buttons mark.
    func testButtons() {
        open("buttons")
        XCTAssertTrue(app.staticTexts["1 of 46"].waitForExistence(timeout: 5))
        var seen = [pane.label]
        for _ in 0..<20 {
            buttonsFlick(1)
            seen.append(pane.label)
        }
        XCTAssertTrue(app.staticTexts["21 of 46"].exists, "twenty flicks on")
        XCTAssertEqual(Set(seen).count, 21, "every flick shows another photo")
        for index in (0..<20).reversed() {
            buttonsFlick(-1)
            XCTAssertEqual(pane.label, seen[index], "back at \(index)")
        }
        XCTAssertFalse(undo.isEnabled, "flicking marks nothing")
        // A long drag goes several photos on while the finger moves, and back again.
        let from = middle(pane)
        Fingers.play([Fingers.line(from, CGPoint(x: from.x - 100, y: from.y), from: 0, to: 0.8) + Fingers.line(CGPoint(x: from.x - 100, y: from.y), CGPoint(x: from.x - 55, y: from.y), from: 0.9, to: 1.3)])
        XCTAssertTrue(app.staticTexts["3 of 46"].exists, "three on and one back in one slow drag")
        Fingers.play([stroke(from: from, by: CGVector(dx: 220, dy: 0), taking: 0.15)])
        XCTAssertTrue(app.staticTexts["2 of 46"].exists, "a quick swipe is one photo, however long")
        Fingers.play([stroke(from: from, by: CGVector(dx: -220, dy: 0), taking: 0.15)])
        XCTAssertTrue(app.staticTexts["3 of 46"].exists)
        XCTAssertFalse(undo.isEnabled, "dragging marks nothing")
        // The start of the list is said.
        for _ in 0..<3 { buttonsFlick(-1) }
        XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1 of 46"].exists)
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["2 of 46"].waitForExistence(timeout: 3), "Yes goes on")
        XCTAssertEqual(pane.label, seen[1])
        XCTAssertEqual(pane.value as? String, "Unmarked")
        app.buttons["No"].tap()
        XCTAssertTrue(app.staticTexts["3 of 46"].waitForExistence(timeout: 3), "and so does No")
        undo.tap()
        XCTAssertTrue(app.staticTexts["2 of 46"].waitForExistence(timeout: 3), "Undo comes back to the photo")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        buttonsFlick(-1)
        XCTAssertEqual(pane.value as? String, "Yes", "the mark before stays")
        // Zoomed in, the photo takes the drags. The strip comes, and goes again with the zoom.
        XCTAssertFalse(rail.exists)
        doubleTap(middle(pane))
        XCTAssertTrue(rail.waitForExistence(timeout: 3), "the strip while zoomed in")
        Fingers.play([flick(1)])
        XCTAssertEqual(place, 2)
        XCTAssertEqual(pane.value as? String, "Unmarked")
        Fingers.play([flick(-1)])
        XCTAssertEqual(place, 1)
        doubleTap(middle(pane))
        sleep(1)
        XCTAssertFalse(rail.exists, "and none when he is out again")
    }

    /// Yes and No go on. The lit one stays, the last photo stays and says so, two quick presses mark only
    /// what was on the screen, and Undo goes back one photo at a time.
    func testYesAndNoGoOn() {
        open("buttons")
        func counter(_ number: Int, _ words: String) { XCTAssertTrue(app.staticTexts["\(number) of 46"].waitForExistence(timeout: 3), words) }
        let yes = middle(app.buttons["Yes"]), no = middle(app.buttons["No"])
        app.buttons["Yes"].tap(); counter(2, "Yes")
        app.buttons["No"].tap(); counter(3, "No")
        buttonsFlick(-1); counter(2, "back")
        XCTAssertEqual(pane.value as? String, "No")
        app.buttons["No"].tap(); usleep(400_000)
        counter(2, "the lit button stays")
        XCTAssertEqual(pane.value as? String, "Unmarked")
        app.buttons["No"].tap(); counter(3, "and marks again")
        // Both thumbs are down before the first one lifts: the second means the photo that has gone.
        Fingers.play([[(yes, 0), (yes, 0.2)], [(no, 0.1), (no, 0.5)]]); usleep(400_000)
        counter(4, "one of two thumbs")
        XCTAssertEqual(pane.value as? String, "Unmarked", "the photo that came has no mark")
        buttonsFlick(-1)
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
        // The video is the last file on the card.
        doubleTap(middle(pane))
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        let end = CGPoint(x: rail.frame.minX + 8, y: rail.frame.midY)
        Fingers.play([Fingers.line(middle(rail), end, from: 0, to: 0.4) + [(end, 16)]])
        XCTAssertEqual(place, 46)
        doubleTap(CGPoint(x: pane.frame.midX, y: pane.frame.minY + pane.frame.height * 0.3)); sleep(5)
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["Last photo"].waitForExistence(timeout: 3))
        counter(46, "the last one stays")
        XCTAssertEqual(pane.value as? String, "Yes", "with its mark")
    }

    /// Yes and No count from the place where the thumb landed, wherever on the strip that was, also after
    /// it slid through photos and drifted.
    func testAPushCountsFromWhereTheThumbLanded() {
        continueAfterFailure = true
        open("dial", at: 8)
        let strip = rail.frame, from = CGPoint(x: strip.midX + 60, y: strip.midY)
        func slideThenPush(_ drift: CGFloat, _ height: CGFloat, at y: CGFloat) -> Fingers.Path {
            let landed = CGPoint(x: from.x, y: y), slid = CGPoint(x: landed.x - 120, y: y + drift), end = CGPoint(x: slid.x + 4, y: y + height)
            return Fingers.line(landed, slid, from: 0, to: 0.5) + Fingers.line(slid, end, from: 0.9, to: 1.15) + [(end, 1.3)]
        }
        for y in [strip.minY + 3, strip.midY, strip.maxY - 3] {
            for (name, drift, height, wanted) in [("rose 30, up", -30.0, -74.0, "Yes"), ("sank 25, up", 25, -74, "Yes"), ("rose 30, down", -30, 56, "No"), ("sank 20, down", 20, 56, "No"), ("rose 30, back", -30, 0, "Unmarked"), ("sank 25, 50 up", 25, -50, "Unmarked")] {
                let before = place
                Fingers.play([slideThenPush(drift, height, at: y)]); usleep(250_000)
                XCTAssertEqual(mark, wanted, "\(name), landed at \(y - strip.minY)")
                XCTAssertEqual(place, before + 4, "\(name): four photos on, and none by the push")
                if undo.isEnabled { undo.tap() }
                Fingers.play([stroke(from: CGPoint(x: strip.midX - 60, y: strip.midY), by: CGVector(dx: 120, dy: 0), taking: 0.5)])
                XCTAssertEqual(place, before)
            }
        }
    }

    // MARK: The review of 440700a

    /// M1 and M2 upright. The ticks follow the thumb, taps keep their sides, and down is nearer than up.
    func testTheStripFollowsTheThumb() {
        open("dial")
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
        // Undo is under the right thumb, and the counter under the middle of the strip.
        XCTAssertGreaterThan(undo.frame.midX, app.frame.width * 0.75)
        let counter = app.descendants(matching: .any).matching(identifier: "position").firstMatch
        XCTAssertEqual(counter.frame.midX, strip.midX, accuracy: 2)
    }

    /// M3 and S1. On the photo, Dial flicks: a quick swipe is one photo, a slow drag goes through
    /// them. That never marks, and a pull down still closes.
    func testSwipesOnThePhoto() {
        open("dial")
        let from = middle(pane), first = place
        // A finger that rests a moment before it swipes is still a swipe.
        Fingers.play([[(from, 0)] + Fingers.line(from, CGPoint(x: from.x - 180, y: from.y), from: 0.12, to: 0.27)])
        XCTAssertEqual(place, first + 1, "a swipe after a rest is one photo")
        Fingers.play([[(from, 0)] + Fingers.line(from, CGPoint(x: from.x + 180, y: from.y), from: 0.12, to: 0.27)])
        XCTAssertEqual(place, first)
        for (index, length) in [100.0, 160, 220].enumerated() {
            Fingers.play([stroke(from: from, by: CGVector(dx: -length, dy: 0), taking: 0.15)])
            XCTAssertEqual(place, first + index + 1, "a quick swipe of \(length) points is one photo")
        }
        for (index, length) in [100.0, 160, 220].enumerated() {
            Fingers.play([stroke(from: from, by: CGVector(dx: length, dy: 0), taking: 0.15)])
            XCTAssertEqual(place, first + 2 - index, "and one back")
        }
        // The finger comes down and then drags, as a thumb does. Played without the rest, the
        // first moves of a drag arrive in a bunch, which is a quick start and not a slow drag.
        Fingers.play([[(from, 0)] + Fingers.line(from, CGPoint(x: from.x - 100, y: from.y), from: 0.3, to: 1.3)])
        XCTAssertEqual(place, first + 3, "a slow drag of 100 points goes through three")
        Fingers.play([[(from, 0)] + Fingers.line(from, CGPoint(x: from.x + 100, y: from.y), from: 0.3, to: 1.3)])
        XCTAssertEqual(place, first, "and back through three")
        nothingIsMarked("swiping the photo")
        // A swipe that turns upwards marks nothing there.
        let aside = CGPoint(x: from.x - 40, y: from.y)
        Fingers.play([Fingers.line(from, aside, from: 0, to: 0.3) + Fingers.line(aside, CGPoint(x: aside.x, y: aside.y - 150), from: 0.3, to: 0.7)])
        nothingIsMarked("a swipe on the photo that turns upwards")
        Fingers.play([stroke(from: from, by: CGVector(dx: 4, dy: 260), taking: 0.25)])
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: rail)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "a pull down on the photo closes the viewer")
        XCTAssertTrue(app.cells.matching(identifier: "tile").firstMatch.isHittable, "and the grid is back")
    }

    /// M4. A second finger ends the stroke, wherever it comes down. Nothing is marked.
    func testASecondFingerEndsTheStroke() {
        open("dial")
        let thumb = middle(rail), up = CGPoint(x: thumb.x + 6, y: thumb.y - 90), photo = middle(pane)
        // The thumb pushes up for a Yes and stays. Another finger taps the photo or the strip. Then the thumb lifts.
        for (other, name) in [(photo, "the photo"), (CGPoint(x: thumb.x + 120, y: thumb.y), "the strip")] {
            Fingers.play([Fingers.line(thumb, up, from: 0, to: 0.2) + [(up, 1.2)], [(other, 0.6), (other, 0.8)]])
            nothingIsMarked("a second finger on \(name)")
        }
        // The thumb alone still marks.
        Fingers.play([push(up: true)])
        XCTAssertTrue(undo.isEnabled, "one finger marks")
        XCTAssertEqual(mark, "Yes")
    }

    /// M5. Close up, flicking between two photos shows the large picture at once, three are kept
    /// at most, and zooming out lets go of them. The app writes what it showed to a log.
    func testCloseUpFlicksStaySharp() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log").path
        defer { try? FileManager.default.removeItem(atPath: log) }
        open("dial", ["POCKET_FLICK_LOG": log])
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
        open("dial")
        let strip = rail.frame, from = CGPoint(x: strip.midX, y: strip.midY), end = CGPoint(x: strip.minX + 8, y: strip.midY)
        Fingers.play([Fingers.line(from, end, from: 0, to: 0.4) + [(end, 0.65)]])
        let slid = place
        XCTAssertGreaterThan(slid, 5, "the slide itself goes through the photos")
        Fingers.play([stroke(from: end, by: CGVector(dx: from.x - end.x, dy: 0), taking: 0.4)])
        XCTAssertEqual(place, 1, "and back")
        // A quarter of a second at the end is not yet a wish for more. A full second is two or three photos.
        Fingers.play([Fingers.line(from, end, from: 0, to: 0.4) + [(end, 1.4)]])
        XCTAssertTrue((1...3).contains(place - slid), "\(place - slid) photos ran on in a second")
        nothingIsMarked("running on")
    }

    /// S4. Turning the phone ends the stroke: the mark it was about to give is not given.
    func testTurningThePhoneEndsTheStroke() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        open("dial")
        defer { XCUIDevice.shared.orientation = .portrait }
        Fingers.play([push(up: true, hold: 5)], background: true)
        Thread.sleep(forTimeInterval: 1.5)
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
        open("dial")
        defer { XCUIDevice.shared.orientation = .portrait }
        let upright = app.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        // The fingers do not turn with the phone: they are told where the strip is on the upright screen.
        let thumb = middle(rail), high = CGPoint(x: thumb.x + 6, y: thumb.y - 90)
        func turned(_ point: CGPoint) -> CGPoint { CGPoint(x: upright.width - point.y, y: point.x) }
        Fingers.play([Fingers.line(turned(thumb), turned(high), from: 0, to: 0.2) + [(turned(high), 0.4)]])
        try XCTSkipUnless(mark == "Yes", "the fingers did not find the strip of the turned phone")
        app.buttons.matching(identifier: "Undo").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        nothingIsMarked("taken back")
        Fingers.play([Fingers.line(turned(thumb), turned(high), from: 0, to: 0.2) + [(turned(high), 5)]], background: true)
        Thread.sleep(forTimeInterval: 1.5)
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval: 5)
        nothingIsMarked("a push that the turn interrupted")
    }

    /// Buttons on a phone on its side. Dial is in testVideoAndLandscape.
    func testLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        defer { XCUIDevice.shared.orientation = .portrait }
        // Buttons, zoomed in: the strip comes over the photo, clear of the lower edge of the screen.
        XCUIDevice.shared.orientation = .portrait
        open("buttons")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        pane.doubleTap()
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(app.frame.maxY - rail.frame.maxY, 27, "above the bar at the edge")
        let strip = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        strip.press(forDuration: 0.05, thenDragTo: strip.withOffset(CGVector(dx: -40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertEqual(place, 2)
        strip.press(forDuration: 0.05, thenDragTo: strip.withOffset(CGVector(dx: 0, dy: 44)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(mark, "No")
        shot("buttons-landscape-zoomed")
    }

    /// An iPad held sideways in both hands. The thumb lands on the strip, a little above or below it, and
    /// leans or flicks, while the other hand rests on the screen. Higher up on the photo a slide down closes.
    func testThumbsOnASidewaysPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = true
        open("dial", at: 5)
        defer { XCUIDevice.shared.orientation = .portrait }
        let upright = app.frame.size
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        let photo = pane.frame, strip = rail.frame, first = place
        XCTAssertLessThanOrEqual(app.frame.maxY - strip.maxY, 76, "only the row of controls is under the strip")
        func turned(_ path: Fingers.Path) -> Fingers.Path { path.map { (CGPoint(x: upright.width - $0.point.y, y: $0.point.x), $0.time) } }
        func thumb(_ from: CGPoint, _ dx: CGFloat, _ dy: CGFloat, _ time: Double = 0.18, at start: Double = 0) -> Fingers.Path {
            turned(Fingers.line(from, CGPoint(x: from.x + dx, y: from.y + dy), from: start, to: start + time))
        }
        func check(_ wanted: String, _ words: String) {
            usleep(250_000)
            XCTAssertEqual(mark, wanted, words)
            XCTAssertEqual(place, first, "\(words): the photo stays")
            if undo.isEnabled { undo.tap() }
        }
        for (spot, x, y) in [("on the strip", 0.5, strip.midY), ("at its right end", 0.95, strip.midY), ("above it", 0.8, strip.minY - 14), ("well above it", 0.8, strip.minY - 90), ("below it", 0.8, strip.maxY + 14)] {
            let from = CGPoint(x: strip.minX + strip.width * x, y: y)
            for (way, dx, dy, time) in [("up", 4.0, -100.0, 0.18), ("up, leaning", -60, -100, 0.18), ("up, quick", 4, -80, 0.07)] {
                Fingers.play([thumb(from, dx, dy, time)]); check("Yes", "\(spot), \(way)")
            }
            for (way, dx, dy, time) in [("down", 4.0, 55.0, 0.18), ("down, leaning", 30, 55, 0.18), ("down, quick", 4, 55, 0.07)] {
                Fingers.play([thumb(from, dx, dy, time)]); check("No", "\(spot), \(way)")
            }
        }
        // It slides through three photos and drifts, and then pushes from there: the height of the landing counts.
        for (height, wanted) in [(-76.0, "Yes"), (56.0, "No")] {
            let landed = CGPoint(x: strip.maxX - 60, y: strip.maxY - 4), slid = CGPoint(x: landed.x - 90, y: landed.y - 20)
            Fingers.play([turned(Fingers.line(landed, slid, from: 0, to: 0.4) + Fingers.line(slid, CGPoint(x: slid.x, y: landed.y + height), from: 0.8, to: 1.05))])
            usleep(250_000)
            XCTAssertEqual(mark, wanted, "after a slide")
            XCTAssertEqual(place, first + 3)
            if undo.isEnabled { undo.tap() }
            Fingers.play([thumb(CGPoint(x: strip.midX, y: strip.midY), 90, 0, 0.4)])
            XCTAssertEqual(place, first)
        }
        let hand = CGPoint(x: 14, y: 400), from = CGPoint(x: strip.maxX - 200, y: strip.midY)
        Fingers.play([turned([(hand, 0), (hand, 1.2)]), thumb(from, 0, -100, at: 0.5)]); check("Yes", "with a hand resting on the photo")
        // Two fingers that come down together are a pinch, and mark nothing.
        Fingers.play([turned([(hand, 0), (hand, 0.6)]), thumb(from, 0, -100, at: 0.05)]); check("Unmarked", "two fingers together")
        // Sideways just above the strip is a swipe on the photo.
        Fingers.play([thumb(CGPoint(x: from.x, y: strip.minY - 60), -180, 0, 0.15)])
        XCTAssertEqual(place, first + 1)
        Fingers.play([thumb(CGPoint(x: from.x, y: photo.minY + photo.height * 0.4), 0, 200, 0.2)])
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5), "a slide down from higher up closes the viewer")
    }

    /// Pictures of one flow for Alex: upright with the largest text, and on its side. A few
    /// marks first, so that the strip shows them. POCKET_FLOW_SHOWN names the flow.
    func testPicturesForAlex() throws {
        guard let flow = environment["POCKET_FLOW_SHOWN"], environment["POCKET_SHOTS"] != nil else { throw XCTSkip("No flow named") }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        open(flow)
        for move in "> y > n > > y > n > > < <".split(separator: " ") {
            switch move {
            case ">": if flow == "buttons" { buttonsFlick(1) } else { Fingers.play([flick(1)]) }
            case "<": if flow == "buttons" { buttonsFlick(-1) } else { Fingers.play([flick(-1)]) }
            case "y": if flow == "buttons" { app.buttons["Yes"].tap() } else { Fingers.play([push(up: true)]) }
            default: if flow == "buttons" { app.buttons["No"].tap() } else { Fingers.play([push(up: false)]) }
            }
        }
        sleep(1)
        shot("\(flow)-largest-text")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("\(flow)-largest-text-landscape")
    }

    // MARK: For Alex

    /// The same task in both flows, for a screen recording: ten photos, back twice, three Yes, four No.
    /// POCKET_FLOW_SHOWN names the flow, and POCKET_SHOTS the folder that gets the times of the task.
    func testTaskForRecording() throws {
        guard let flow = environment["POCKET_FLOW_SHOWN"], let folder = environment["POCKET_SHOTS"] else { throw XCTSkip("No flow named") }
        open(flow, ["POCKET_TOUCHES": "1"])
        shot("\(flow)-1-start")
        let moves = "> > n > y > > < < > n > y > n > > n > y"
        func stamp(_ name: String) { try? "\(Date().timeIntervalSince1970)".write(toFile: "\(folder)/\(flow)-\(name).txt", atomically: true, encoding: .utf8) }
        stamp("from")
        for move in moves.split(separator: " ") {
            switch move {
            case ">": if flow == "buttons" { buttonsFlick(1) } else { Fingers.play([flick(1)]) }
            case "<": if flow == "buttons" { buttonsFlick(-1) } else { Fingers.play([flick(-1)]) }
            case "y": if flow == "buttons" { app.buttons["Yes"].tap() } else { Fingers.play([push(up: true, hold: 0.25)]) }
            default: if flow == "buttons" { app.buttons["No"].tap() } else { Fingers.play([push(up: false, hold: 0.25)]) }
            }
            usleep(120_000)
        }
        stamp("to")
        sleep(1)
        shot("\(flow)-2-after")
        guard flow != "buttons" else { return XCTAssertTrue(app.staticTexts["10 of 46"].exists, "ten photos on") }
        XCTAssertEqual(place, 10)
        // The sign, while the thumb is still down.
        Fingers.play([push(up: false, hold: 2.5)], background: true)
        Thread.sleep(forTimeInterval: 1.2)
        shot("\(flow)-3-push")
        Thread.sleep(forTimeInterval: 2)
    }

    /// One photo on or back with Buttons: a drag of 40 points across the photo.
    private func buttonsFlick(_ by: Int) {
        let from = middle(pane)
        Fingers.play([Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 40, y: from.y), from: 0, to: 0.1)])
    }

    /// Times from the touch to the picture, written by the app to POCKET_FLICK_LOG: thirty flicks
    /// on, thirty back, then sixty as fast as a thumb goes. POCKET_SLOW holds every read back.
    func testFlickTimes() throws {
        guard let log = environment["POCKET_FLICK_LOG"] else { throw XCTSkip("No log named") }
        let flow = environment["POCKET_FLOW_SHOWN"] ?? "dial"
        open(flow, ["POCKET_FLICK_LOG": log, "POCKET_CARD_SLOW": environment["POCKET_SLOW"] ?? "0"])
        known = (pane.frame, flow == "buttons" ? .zero : rail.frame)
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
