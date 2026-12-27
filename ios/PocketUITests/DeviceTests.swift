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
        if app.state == .runningForeground { fillTheScreen() }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        if card.path != "/" { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
    }

    private func start() {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_CARD": card.path]
        app.launch()
        fillTheScreen()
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
        let whole = XCUIScreen.main.screenshot().image.size
        guard UIDevice.current.userInterfaceIdiom == .pad, window.width < whole.width - 60 else { return }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func drag(_ from: CGPoint, _ to: CGPoint) {
            func point(_ place: CGPoint) -> XCUICoordinate { system.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.x, dy: place.y)) }
            point(from).press(forDuration: 0.3, thenDragTo: point(to), withVelocity: .slow, thenHoldForDuration: 0.3); sleep(2)
        }
        // By its top into the corner of the screen, and from there as large as the screen.
        drag(CGPoint(x: window.midX, y: window.minY + 8), CGPoint(x: window.width / 2 + 4, y: 40))
        drag(CGPoint(x: window.maxX - 10, y: window.maxY - 10), CGPoint(x: whole.width - 4, y: whole.height - 4))
        print("NOTE the window was made larger:", window)
        XCTAssertGreaterThan(window.width, whole.width - 60)
    }

    private func turn(_ way: UIDeviceOrientation) { XCUIDevice.shared.orientation = way; sleep(2) }

    /// A tile that is not marked yet, with its circle and most of its photo between the bars: a phone on
    /// its side has no room for a whole one. By element, because places on the screen
    /// are turned on an open iPhone Duo.
    private func openTile() -> XCUIElement {
        let top = app.descendants(matching: .any)["filter all"].firstMatch.frame.maxY, bar = app.buttons["import picks"].firstMatch
        let bottom = bar.exists && !app.collectionViews["picks"].exists ? bar.frame.minY : window.maxY - 90
        for index in 0..<tiles.count {
            let tile = tiles.element(boundBy: index), frame = tile.frame
            if frame.minY + frame.height * 0.25 > top, frame.minY + frame.height * 0.95 < bottom, tile.value as? String == "Unmarked" { return tile }
        }
        XCTFail("no open tile in view"); return tiles.firstMatch
    }

    private func tapCircle(_ tile: XCUIElement) { tile.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.86)).tap() }

    private func checkGrid(_ way: String) {
        for name in ["filter all", "filter photos", "filter videos", "filter type", "filter unmarked", "filter yes"] { reach(app.descendants(matching: .any)[name].firstMatch, "\(way): \(name)") }
        reach(app.buttons["More"].firstMatch, "\(way): More")
        reach(app.buttons["BackButton"].firstMatch, "\(way): back")
        reach(app.buttons["import picks"].firstMatch, "\(way): import")
        shot("grid-\(way)")
        app.buttons["More"].firstMatch.tap()
        reach(app.buttons["Group Similar"], "\(way): Group Similar")
        reach(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Clear All Marks'")).firstMatch, "\(way): Clear All Marks")
        sleep(1); shot("more-\(way)")
        // On the name of a day, where a tap that comes too late does nothing. In a small window the menu lies over the title.
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'day, '")).firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap(); sleep(1)
        // No circle under More, which stands in the vertical bar of a closed iPhone Duo.
        let bar = app.buttons["More"].firstMatch.frame.insetBy(dx: 4, dy: 4)
        for tile in app.tiles() { XCTAssertFalse(CGRect(x: tile.frame.minX + tile.frame.width * 0.72, y: tile.frame.minY + tile.frame.height * 0.72, width: tile.frame.width * 0.28, height: tile.frame.height * 0.28).intersects(bar) && tile.frame.minY > app.descendants(matching: .any)["filter all"].firstMatch.frame.maxY, "\(way): a circle under More") }
    }

    private func checkViewer(_ way: String) {
        for name in ["Undo", "Yes", "No", "rail"] { reach(app.descendants(matching: .any)[name].firstMatch, "\(way): \(name)") }
        // Held sideways the buttons stand at the right edge, beside the photo.
        let yes = app.buttons["Yes"].frame, no = app.buttons["No"].frame, photo = app.images.matching(identifier: "pane").firstMatch.frame, strip = app.descendants(matching: .any)["rail"].firstMatch.frame
        XCTAssertGreaterThanOrEqual(strip.minY, photo.maxY - 1, "\(way): the strip under the photo")
        XCTAssertFalse(app.buttons["Undo"].firstMatch.frame.intersects(photo), "\(way): Undo over the photo")
        if window.width > window.height, window.width >= 600 {
            XCTAssertGreaterThanOrEqual(yes.minX, photo.maxX, "\(way): beside the photo")
            XCTAssertLessThanOrEqual(yes.maxY, no.minY, "\(way): Yes above No")
        } else {
            XCTAssertGreaterThanOrEqual(yes.minY, strip.maxY, "\(way): below the strip")
            XCTAssertLessThan(no.maxX, yes.minX, "\(way): No at the left")
        }
        shot("viewer-\(way)")
    }

    func test1ChooseAndImport() {
        start()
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
        tapCircle(openTile())
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 5))
        for way in ["upright", "side"] { turn(way == "side" ? .landscapeLeft : .portrait); checkGrid(way) }
        // Into the viewer on its side, and turned there: the photo and its place stay.
        // A turn keeps the photos in view, so any tile between the bars will do.
        openTile().coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap(); sleep(1)
        checkViewer("side")
        let place = app.descendants(matching: .any)["position"].firstMatch, first = Int(place.label.prefix { $0.isNumber }) ?? -9
        app.descendants(matching: .any)["rail"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap(); sleep(1)
        XCTAssertTrue(place.label.hasPrefix("\(first + 1) of"), place.label)
        turn(.portrait)
        XCTAssertTrue(place.label.hasPrefix("\(first + 1) of"), place.label)
        checkViewer("upright")
        let strip = app.descendants(matching: .any)["rail"].firstMatch
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.02, thenDragTo: strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -1)), withVelocity: .default, thenHoldForDuration: 0.1)
        sleep(1)
        app.leaveViewer(); sleep(1)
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

    /// The list of picks is open when the window grows past the width where they stand beside the grid.
    func test3TheListGivesWayToThePanel() throws {
        start()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)); sleep(2)
        tapCircle(openTile())
        // An upright 13-inch iPad has room for the panel already.
        try XCTSkipIf(window.width >= 960)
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
        start()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)); sleep(2)
        tapCircle(openTile())
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 5))
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard"), whole = window
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { system.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        point(whole.maxX - 10, whole.maxY - 10).press(forDuration: 0.3, thenDragTo: point(390, 760), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2); shot("window-small")
        XCTAssertLessThan(window.width, whole.width - 100, "the window did not shrink: \(window)")
        checkGrid("small")
        tiles.firstMatch.tap(); sleep(1)
        checkViewer("small")
        XCTAssertGreaterThan(app.buttons["Undo"].firstMatch.frame.minX, 60, "beside the buttons of the window")
        let small = window
        point(small.maxX - 10, small.maxY - 10).press(forDuration: 0.3, thenDragTo: point(whole.maxX - 10, whole.maxY - 10), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2)
        checkViewer("again")
        XCTAssertTrue(app.descendants(matching: .any)["position"].firstMatch.label.hasPrefix("1 of"))
        app.leaveViewer(); sleep(1)
        checkGrid("again")
    }

    /// Home has no bar, so its first line must keep clear of the buttons of a small window by itself.
    func test4BHomeInASmallWindow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start()
        let heading = app.staticTexts["Card or Camera"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard"), whole = window
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { system.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        point(whole.maxX - 10, whole.maxY - 10).press(forDuration: 0.3, thenDragTo: point(390, 760), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(2); shot("home-small")
        XCTAssertLessThan(window.width, whole.width - 100, "the window did not shrink: \(window)")
        print("NOTE heading \(heading.frame.minY - window.minY) under the top of the window")
        XCTAssertGreaterThan(heading.frame.minY - window.minY, 44, "under the buttons of the window")
        XCTAssertLessThan(heading.frame.minY - window.minY, 100)
        app.swipeUp(); sleep(1); shot("home-small-scrolled")
    }

    /// Stays in the viewer while something outside folds and opens an iPhone Duo. The photo in view
    /// must be the same one all the time, and nothing may be marked.
    func test5AFold() throws {
        guard let seconds = ProcessInfo.processInfo.environment["POCKET_FOLD"].flatMap(Double.init) else { throw XCTSkip("Nobody folds") }
        start()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)); sleep(2)
        tiles.element(boundBy: 5).tap(); sleep(1)
        let place = app.descendants(matching: .any)["position"].firstMatch, first = place.label
        XCTAssertTrue(first.hasPrefix("6 of"), first)
        print("FOLD ready")
        let end = Date.now.addingTimeInterval(seconds)
        var windows: [CGSize] = []
        while Date.now < end {
            sleep(2)
            XCTAssertEqual(place.label, first)
            XCTAssertFalse(app.buttons["Undo"].firstMatch.isEnabled, "a mark by itself")
            if windows.last != window.size { windows.append(window.size); print("FOLD window", window.size) }
            // While the system moves the app to the other display, nothing can be tapped for a moment.
            for name in ["Yes", "No"] {
                let settled = Date.now.addingTimeInterval(10)
                var ready = false
                while !ready, Date.now < settled {
                    let button = app.buttons[name].firstMatch
                    ready = button.isHittable && window.contains(button.frame)
                    if !ready { usleep(300_000) }
                }
                XCTAssertTrue(ready, "\(name) cannot be tapped in \(window)")
            }
        }
        // And the app still takes orders.
        checkViewer("folded")
        app.descendants(matching: .any)["rail"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap(); sleep(1)
        XCTAssertNotEqual(place.label, first)
        app.leaveViewer()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5)); shot("grid-folded")
    }
}
