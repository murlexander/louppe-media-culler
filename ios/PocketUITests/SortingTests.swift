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

    private func open(_ flow: String, _ more: [String: String] = [:], at tile: Int = 0, hints: Bool = false) {
        app.launchEnvironment = more.merging(["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path, "POCKET_FLOW": flow]) { $1 }
        // As on the first day, when every flow still says how it works.
        if hints { app.launchArguments += ["dial", "tap", "swipe", "buttons"].flatMap { ["-flowHint-\($0)", "NO"] } }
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

    /// One flick on or back, the way the flow has it.
    private func flick(_ flow: String, _ by: Int, from start: Double = 0) -> Fingers.Path {
        let at = start
        switch flow {
        case "tap":
            let frame = known?.pane ?? pane.frame
            let point = CGPoint(x: frame.minX + frame.width * (by > 0 ? 0.85 : 0.15), y: frame.midY)
            return [(point, at), (point, at + 0.04)]
        case "swipe":
            let from = known.map { CGPoint(x: $0.pane.midX, y: $0.pane.midY) } ?? middle(pane)
            return Fingers.line(from, CGPoint(x: from.x - CGFloat(by) * 32, y: from.y), from: at, to: at + 0.08)
        default:
            let from = known.map { CGPoint(x: $0.rail.midX, y: $0.rail.midY) } ?? middle(rail)
            return Fingers.line(from, CGPoint(x: from.x + CGFloat(by) * 26, y: from.y), from: at, to: at + 0.08)
        }
    }

    /// A push up or down, held a moment where the sign shows.
    private func push(_ flow: String, up: Bool, by travel: CGFloat = 90, hold: Double = 0.12, from start: Double = 0) -> Fingers.Path {
        let from = flow == "dial" ? middle(rail) : middle(pane), to = CGPoint(x: from.x + 6, y: from.y + (up ? -travel : travel))
        return Fingers.line(from, to, from: start, to: start + 0.18) + [(to, start + 0.18 + hold)]
    }

    private func nothingIsMarked(_ words: String) {
        XCTAssertEqual(mark, "Unmarked", words)
        XCTAssertFalse(undo.isEnabled, words)
    }

    // MARK: Every flow

    /// Twenty flicks on and twenty back show the same photos in the other order, and mark nothing.
    private func flicksAndMarks(_ flow: String) {
        open(flow)
        let first = place
        var seen = [pane.label]
        for _ in 0..<20 {
            Fingers.play([flick(flow, 1)])
            seen.append(pane.label)
        }
        XCTAssertEqual(place, first + 20, "twenty flicks on")
        XCTAssertEqual(Set(seen).count, 21, "every flick shows another photo")
        nothingIsMarked("flicking on")
        for index in (0..<20).reversed() {
            Fingers.play([flick(flow, -1)])
            XCTAssertEqual(pane.label, seen[index], "back at \(index)")
        }
        XCTAssertEqual(place, first)
        nothingIsMarked("flicking back")

        // As fast as a thumb goes: forty flicks in four seconds, on and back in turn.
        Fingers.play((0..<40).map { flick(flow, $0 % 2 == 0 ? 1 : -1, from: Double($0) * 0.1) })
        XCTAssertEqual(pane.label, seen[0], "rapid flicking ends where it began")
        nothingIsMarked("rapid flicking")

        // The start is felt and said, and holds.
        Fingers.play([flick(flow, -1)])
        if first == 1 {
            XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 2))
            XCTAssertEqual(place, 1)
        }

        // Zooming in, flicking while zoomed and zooming out mark nothing either.
        let center = middle(pane)
        Fingers.play([[(center, 0), (center, 0.04)], [(center, 0.16), (center, 0.2)]])
        sleep(1)
        shot("\(flow)-zoomed-a")
        Fingers.play([flow == "swipe" ? flick("dial", 1) : flick(flow, 1)])
        usleep(400_000)
        shot("\(flow)-zoomed-b")
        XCTAssertEqual(place, first + 1, "the flick works while zoomed")
        Fingers.play([flow == "swipe" ? flick("dial", -1) : flick(flow, -1)])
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
        Fingers.play([push(flow, up: true, by: 50)])
        let from = flow == "dial" ? middle(rail) : middle(pane), high = CGPoint(x: from.x, y: from.y - 90)
        Fingers.play([Fingers.line(from, high, from: 0, to: 0.2) + Fingers.line(high, from, from: 0.3, to: 0.5)])
        nothingIsMarked("a push taken back")

        // Yes here, No on the next, and both are still there on the way back.
        Fingers.play([push(flow, up: true)])
        if flow == "swipe" { Fingers.play([flick(flow, -1)]) }
        XCTAssertEqual(place, first)
        XCTAssertEqual(mark, "Yes")
        XCTAssertEqual(pane.value as? String, "Yes")
        Fingers.play([flick(flow, 1)])
        Fingers.play([push(flow, up: false)])
        if flow == "swipe" { XCTAssertEqual(place, first + 2, "a mark goes on to the next unmarked photo"); Fingers.play([flick(flow, -1)]) }
        XCTAssertEqual(place, first + 1)
        XCTAssertEqual(mark, "No")
        Fingers.play([flick(flow, -1)])
        XCTAssertEqual(mark, "Yes")
        Fingers.play([flick(flow, 1)])
        undo.tap()
        XCTAssertEqual(place, first + 1, "undo stays with the photo")
        XCTAssertEqual(mark, "Unmarked")
        undo.tap()
        XCTAssertEqual(place, first)
        nothingIsMarked("after two undos")
    }

    func testDial() { flicksAndMarks("dial") }
    func testTap() { flicksAndMarks("tap") }
    func testSwipe() { flicksAndMarks("swipe") }

    /// The switch keeps the photo, and the choice is there after a relaunch.
    func testTheFlowIsRememberedAndKeepsThePlace() {
        open("kept")
        Fingers.play([flick("dial", 1)]); Fingers.play([flick("dial", 1)])
        let label = pane.label
        app.buttons["flow"].tap()
        app.buttons["Tap"].tap()
        XCTAssertEqual(pane.label, label, "the photo stays")
        Fingers.play([flick("tap", 1)])
        XCTAssertNotEqual(pane.label, label, "and taps flick now")
        app.buttons["flow"].tap()
        app.buttons["Buttons"].tap()
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 3))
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
        Fingers.play([flick("dial", -1)])
        // The video is the last file on the card.
        // A thumb that slides to the end of the strip and rests there lets the photos run on.
        let end = CGPoint(x: rail.frame.maxX - 8, y: rail.frame.midY)
        // Fourteen seconds are twice what 45 photos need, for a Mac that is busy with other things.
        Fingers.play([Fingers.line(middle(rail), end, from: 0, to: 0.4) + [(end, 14)]])
        XCTAssertEqual(place, 46)
        // The end is said each time he asks for more.
        sleep(4)
        Fingers.play([flick("dial", 1)])
        XCTAssertTrue(app.staticTexts["Last photo"].waitForExistence(timeout: 3))
        XCTAssertEqual(place, 46)
        XCTAssertFalse(undo.isEnabled, "running on marks nothing")
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5), "the video has its button")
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
        thumb.press(forDuration: 0.05, thenDragTo: thumb.withOffset(CGVector(dx: -40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertEqual(place, before - 1)
        thumb.press(forDuration: 0.05, thenDragTo: thumb.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(mark, "Yes")
        XCTAssertGreaterThan(pane.frame.height, app.frame.height * 0.75, "the photo keeps most of the height")
        shot("dial-landscape")
        // The grid behind has an Undo of its own.
        for name in ["Back to grid", "Undo", "flow"] {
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
        shot("dial-pad")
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
        Fingers.play([Fingers.line(from, CGPoint(x: from.x - 100, y: from.y), from: 0, to: 0.3) + Fingers.line(CGPoint(x: from.x - 100, y: from.y), CGPoint(x: from.x - 55, y: from.y), from: 0.35, to: 0.5)])
        XCTAssertTrue(app.staticTexts["3 of 46"].exists, "three on and one back in one drag")
        XCTAssertFalse(undo.isEnabled, "dragging marks nothing")
        // The start of the list is said.
        for _ in 0..<3 { buttonsFlick(-1) }
        XCTAssertTrue(app.staticTexts["First photo"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1 of 46"].exists)
        app.buttons["Yes"].tap()
        XCTAssertEqual(pane.value as? String, "Yes")
        buttonsFlick(1)
        app.buttons["No"].tap()
        XCTAssertEqual(pane.value as? String, "No")
        undo.tap()
        XCTAssertEqual(pane.value as? String, "Unmarked")
        buttonsFlick(-1)
        XCTAssertEqual(pane.value as? String, "Yes", "the mark before stays")
    }

    // MARK: For Alex

    /// The same task in every flow, for a screen recording: ten photos, back twice, three Yes, four No.
    /// POCKET_FLOW_SHOWN names the flow, and POCKET_SHOTS the folder that gets the times of the task.
    func testTaskForRecording() throws {
        guard let flow = environment["POCKET_FLOW_SHOWN"], let folder = environment["POCKET_SHOTS"] else { throw XCTSkip("No flow named") }
        open(flow, ["POCKET_TOUCHES": "1"], hints: true)
        shot("\(flow)-1-start")
        // Swipe goes on by itself after a mark, so it needs fewer flicks for the same ten photos.
        let moves = flow == "swipe" ? "> > n y > < < > > n y n n y" : "> > n > y > > < < > n > y > n > > n > y"
        func stamp(_ name: String) { try? "\(Date().timeIntervalSince1970)".write(toFile: "\(folder)/\(flow)-\(name).txt", atomically: true, encoding: .utf8) }
        stamp("from")
        for move in moves.split(separator: " ") {
            switch move {
            case ">": if flow == "buttons" { buttonsFlick(1) } else { Fingers.play([flick(flow, 1)]) }
            case "<": if flow == "buttons" { buttonsFlick(-1) } else { Fingers.play([flick(flow, -1)]) }
            case "y": if flow == "buttons" { app.buttons["Yes"].tap() } else { Fingers.play([push(flow, up: true, hold: 0.25)]) }
            default: if flow == "buttons" { app.buttons["No"].tap() } else { Fingers.play([push(flow, up: false, hold: 0.25)]) }
            }
            usleep(120_000)
        }
        stamp("to")
        sleep(1)
        shot("\(flow)-2-after")
        guard flow != "buttons" else { return XCTAssertTrue(app.staticTexts["10 of 46"].exists, "ten photos on") }
        XCTAssertEqual(place, flow == "swipe" ? 11 : 10)
        // The sign, while the thumb is still down.
        Fingers.play([push(flow, up: false, hold: 2.5)], background: true)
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
        // POCKET_RAPID starts with the fast part, on photos that nothing has read yet.
        if environment["POCKET_RAPID"] == nil {
            for _ in 0..<30 { Fingers.play([flick(flow, 1)]); usleep(300_000) }
            sleep(3)
            for _ in 0..<30 { Fingers.play([flick(flow, -1)]); usleep(300_000) }
            sleep(3)
        }
        Fingers.play((0..<30).map { flick(flow, 1, from: Double($0) * 0.1) })
        // Long enough for a slow card to hand over the photo the thumb stopped on.
        sleep(4)
        Fingers.play((0..<30).map { flick(flow, -1, from: Double($0) * 0.1) })
        sleep(2)
    }
}
