import XCTest

/// The whole way from a card into the library, on whatever device and in whatever shape of window the
/// test runs: upright, on its side, and turned in the middle of things. Nothing may be out of reach.
@MainActor final class DeviceTests: XCTestCase {
    private let app = XCUIApplication()
    private var card = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        continueAfterFailure = false
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        card = home.appendingPathComponent("X-T50")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: folder), to: card)
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        if window.width < XCUIScreen.main.screenshot().image.size.width - 60, UIDevice.current.userInterfaceIdiom == .pad { fillTheScreen() }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        if card.path != "/" { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
    }

    private func start(flow: String) {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path, "POCKET_FLOW": flow]
        app.launch()
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private var window: CGRect { app.windows.firstMatch.frame }

    /// Wholly in the window, large enough for a finger, and nothing lies over it.
    private func reach(_ element: XCUIElement, _ name: String, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(name) is missing", line: line)
        let frame = element.frame
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(frame), "\(name) at \(frame) leaves the window \(window)", line: line)
        XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 30, "\(name) is \(frame.size)", line: line)
        XCTAssertTrue(element.isHittable, "\(name) is covered", line: line)
    }

    /// An iPad keeps the size of a window for the next start.
    private func fillTheScreen() {
        XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.midX, dy: window.minY + 8)).doubleTap(); sleep(2)
    }

    private func turn(_ way: UIDeviceOrientation) { XCUIDevice.shared.orientation = way; sleep(2) }

    private func tapCircle(_ frame: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }

    private func checkGrid(_ way: String) {
        for name in ["filter all", "filter photos", "filter videos", "filter type", "filter unmarked", "filter yes", "group"] { reach(app.descendants(matching: .any)[name].firstMatch, "\(way): \(name)") }
        reach(app.buttons["More"].firstMatch, "\(way): More")
        reach(app.buttons["BackButton"].firstMatch, "\(way): back")
        reach(app.buttons["import picks"].firstMatch, "\(way): import")
        shot("grid-\(way)")
        app.buttons["More"].firstMatch.tap()
        reach(app.buttons["Smaller Tiles"], "\(way): Smaller Tiles")
        sleep(1); shot("more-\(way)")
        // On the title, where a tap that comes too late does nothing.
        app.staticTexts["X-T50"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap(); sleep(1)
        // No circle under a bar.
        let bar = app.buttons["More"].firstMatch.frame.insetBy(dx: 4, dy: 4)
        for tile in app.tiles() { XCTAssertFalse(CGRect(x: tile.frame.minX + tile.frame.width * 0.72, y: tile.frame.minY + tile.frame.height * 0.72, width: tile.frame.width * 0.28, height: tile.frame.height * 0.28).intersects(bar) && tile.frame.minY > app.descendants(matching: .any)["filter all"].firstMatch.frame.maxY, "\(way): a circle under More") }
    }

    private func checkViewer(_ way: String, _ flow: String) {
        reach(app.buttons["Back to grid"], "\(way) \(flow): back")
        reach(app.buttons["Undo"].firstMatch, "\(way) \(flow): undo")
        reach(app.buttons["flow"], "\(way) \(flow): way to sort")
        if flow == "dial" { reach(app.descendants(matching: .any)["rail"].firstMatch, "\(way): strip") } else { reach(app.buttons["Yes"], "\(way): Yes"); reach(app.buttons["No"], "\(way): No") }
        shot("viewer-\(flow)-\(way)")
    }

    private func goThrough(_ flow: String) {
        start(flow: flow)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        for way in ["upright", "side"] {
            turn(way == "side" ? .landscapeLeft : .portrait)
            reach(row, "\(way): the card"); shot("home-\(way)")
        }
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos( and 1 video)?'")).firstMatch.waitForExistence(timeout: 60), "the list is complete")
        turn(.portrait)
        shot("grid-empty")
        tapCircle(app.tilesInView()[0].frame)
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 5))
        for way in ["upright", "side"] { turn(way == "side" ? .landscapeLeft : .portrait); checkGrid(way) }
        // Into the viewer on its side, and turned there: the photo and its place stay.
        // A turn keeps the photos in view, so any tile between the bars will do.
        let top = app.descendants(matching: .any)["filter all"].firstMatch.frame.maxY, bottom = app.buttons["import picks"].firstMatch.frame.minY
        let open = app.tiles().first { $0.frame.minY > top && ($0.frame.maxY < bottom || app.collectionViews["picks"].exists) && $0.value == "Unmarked" }!.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: open.minX + 20, dy: open.minY + 20)).tap(); sleep(1)
        checkViewer("side", flow)
        let place = app.descendants(matching: .any)["position"].firstMatch, first = Int(place.label.prefix { $0.isNumber }) ?? -9
        if flow == "dial" {
            app.descendants(matching: .any)["rail"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap(); sleep(1)
        }
        turn(.portrait)
        if flow == "buttons" {
            let pane = app.images.matching(identifier: "pane").firstMatch.frame
            Fingers.play([Fingers.line(CGPoint(x: pane.midX + 60, y: pane.midY), CGPoint(x: pane.midX - 60, y: pane.midY), from: 0, to: 0.15)]); sleep(1)
        }
        XCTAssertTrue(place.label.hasPrefix("\(first + 1) of"), place.label)
        checkViewer("upright", flow)
        if flow == "dial" {
            let strip = app.descendants(matching: .any)["rail"].firstMatch.frame, from = CGPoint(x: strip.midX, y: strip.midY)
            Fingers.play([Fingers.line(from, CGPoint(x: from.x, y: from.y - 90), from: 0, to: 0.3)])
        } else { app.buttons["Yes"].tap() }
        sleep(1)
        app.buttons["Back to grid"].tap(); sleep(1)
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 2")
        // The import, turned before and after.
        app.buttons["import picks"].firstMatch.tap()
        for way in ["upright", "side"] {
            turn(way == "side" ? .landscapeLeft : .portrait)
            reach(app.buttons["import"], "\(way): Import"); reach(app.buttons["Close"].firstMatch, "\(way): Close"); shot("import-\(way)")
        }
        app.buttons["import"].tap()
        let title = app.staticTexts["ending"]
        XCTAssertTrue(title.waitForExistence(timeout: 60)); XCTAssertEqual(title.label, "2 Imported")
        reach(app.buttons["Done"], "side: Done"); shot("done-side")
        app.buttons["Done"].tap(); sleep(1)
        reach(app.buttons["imported picks"].firstMatch, "side: album")
        app.buttons["imported picks"].firstMatch.tap()
        for way in ["side", "upright"] {
            turn(way == "side" ? .landscapeLeft : .portrait)
            XCTAssertTrue(app.textFields["album name"].waitForExistence(timeout: 5))
            shot("album-\(way)")
        }
    }

    func test1Dial() { goThrough("dial") }
    func test2Buttons() { goThrough("buttons") }

    /// The list of picks is open when the window grows past the width where they stand beside the grid.
    func test3TheListGivesWayToThePanel() throws {
        start(flow: "dial")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)); sleep(2)
        tapCircle(app.tilesInView()[0].frame)
        let bar = app.buttons["post"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5)); bar.tap(); sleep(1)
        shot("list-upright")
        turn(.landscapeLeft)
        shot("list-side")
        // Beside the grid on a wide window, and on a large phone on its side.
        if window.width >= 960 || window.width > 900 && window.height < 500 {
            XCTAssertFalse(app.navigationBars["To Import"].exists)
            XCTAssertTrue(app.collectionViews["picks"].exists)
        } else { XCTAssertTrue(app.navigationBars["To Import"].exists) }
    }

    /// An iPad window drawn smaller by its corner while photos are being marked, and larger again.
    func test4AResizedWindow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start(flow: "dial")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)); sleep(2)
        tapCircle(app.tilesInView()[0].frame)
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 5))
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard"), whole = window
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { system.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        point(whole.maxX - 10, whole.maxY - 10).press(forDuration: 0.3, thenDragTo: point(390, 760), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2); shot("window-small")
        XCTAssertLessThan(window.width, whole.width - 100, "the window did not shrink: \(window)")
        checkGrid("small")
        tiles.firstMatch.tap(); sleep(1)
        checkViewer("small", "dial")
        let small = window
        point(small.maxX - 10, small.maxY - 10).press(forDuration: 0.3, thenDragTo: point(whole.maxX - 10, whole.maxY - 10), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2)
        checkViewer("again", "dial")
        XCTAssertTrue(app.descendants(matching: .any)["position"].firstMatch.label.hasPrefix("1 of"))
        app.buttons["Back to grid"].tap(); sleep(1)
        checkGrid("again")
    }
}
