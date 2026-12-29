import XCTest

/// Marks in the plain grid and the filters above it, on the test card of 45 shots and one video. Tools/make-card.swift makes it; POCKET_CARD_FOLDER says where it is.
@MainActor final class FilterFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func testCard() throws -> URL {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        return URL(fileURLWithPath: folder)
    }

    private func start() throws {
        app.launchEnvironment = ["POCKET_CARD": try testCard().path, "POCKET_STORE": UUID().uuidString, "POCKET_SEPARATE": "0"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'card' OR label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        let whole = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos.*' AND NOT label ENDSWITH 'so far'")).firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 60), "the list is complete")
    }

    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private var grid: XCUIElement { app.collectionViews["grid"] }
    private func filter(_ name: String) -> XCUIElement { app.buttons["filter \(name)"] }
    private func count(_ name: String) -> String? { filter(name).value as? String }

    private func shown() -> [XCUIApplication.Tile] { app.tilesInView() }
    private func tapCircle(_ frame: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }
    /// The row is longer than a small screen.
    private func tap(_ name: String) {
        let button = filter(name)
        let line = app.coordinate(withNormalizedOffset: .zero), width = grid.frame.width
        for _ in 0..<4 where button.frame.minX < 0 || button.frame.maxX > width {
            let y = button.frame.midY, back = button.frame.minX < 0
            line.withOffset(CGVector(dx: width * (back ? 0.3 : 0.7), dy: y)).press(forDuration: 0.05, thenDragTo: line.withOffset(CGVector(dx: width * (back ? 0.8 : 0.2), dy: y)))
        }
        button.tap()
    }

    /// Every mark goes at once, also those the filter hides, and one Undo brings them all back.
    func test3ClearAllMarks() throws {
        try start()
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Group Similar"].waitForExistence(timeout: 3))
        let clear = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Clear All Marks'")).firstMatch
        XCTAssertFalse(clear.exists, "nothing to clear")
        // Well away from the menu, which on a phone reaches over the title.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7)).tap(); sleep(1)
        for frame in shown().prefix(3).map(\.frame) { tapCircle(frame) }
        shown()[4].frame.tapped(in: app)
        XCTAssertTrue(app.place.waitForExistence(timeout: 5))
        app.buttons["No"].firstMatch.tap()
        app.leaveViewer()
        XCTAssertTrue(app.place.waitForNonExistence(timeout: 5))
        XCTAssertEqual(count("yes"), "3"); XCTAssertEqual(count("no"), "1")
        tap("no")
        app.buttons["More"].tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        XCTAssertTrue(clear.label.contains("3 Yes, 1 No"), clear.label)
        sleep(1); shot("09-clear-menu")
        clear.tap()
        XCTAssertTrue(app.staticTexts["Cleared 4 marks"].waitForExistence(timeout: 3))
        tap("no"); sleep(1)
        XCTAssertFalse(shown().contains { $0.value.hasPrefix("Yes") || $0.value.hasPrefix("No") })
        shot("10-cleared")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Put back the marks on 4 photos"].waitForExistence(timeout: 3))
        XCTAssertEqual(count("yes"), "3"); XCTAssertEqual(count("no"), "1")
    }

    /// The import brings every Yes, whatever the filter shows, and says so.
    func test4TheImportSaysWhatTheFilterHides() throws {
        try start()
        for place in shown().prefix(2) { tapCircle(place.frame) }
        // “All” lies over the marks of the row, and their glass once took its taps.
        for (what, value) in [("Videos", "Videos, 1"), ("All", "All, 46"), ("Videos", "Videos, 1")] {
            tap("type"); sleep(1)
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", what)).firstMatch.tap(); sleep(1)
            XCTAssertEqual(count("type"), value)
        }
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 2")
        app.buttons["import picks"].firstMatch.tap()
        let summary = app.descendants(matching: .any)["import summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("2 photos"), summary.label)
        XCTAssertTrue(summary.label.contains("The filter hides all of them in the grid."), summary.label)
        shot("10-import-under-a-filter")
    }

    /// The keys mark the photo in the frame, in the grid and in the viewer.
    func test9Keyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try start()
        // The first key starts at the newest photo.
        app.typeKey(.leftArrow, modifierFlags: []); app.typeKey("f", modifierFlags: [])
        app.typeKey(.leftArrow, modifierFlags: []); app.typeKey("d", modifierFlags: [])
        func counts(_ yes: String, _ no: String, _ words: String) { usleep(400_000); XCTAssertEqual([count("yes"), count("no")], [yes, no], words) }
        counts("1", "1", "F marks Yes and D marks No")
        app.typeKey("z", modifierFlags: []); counts("1", "0", "Z undoes")
        app.typeKey("d", modifierFlags: []); counts("1", "1", "the frame is where it was")
        app.typeKey(.upArrow, modifierFlags: []); app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.place.waitForExistence(timeout: 3), "Space opens")
        app.typeKey(.downArrow, modifierFlags: []); usleep(400_000)
        app.typeKey("f", modifierFlags: [])
        shot("15-keys-viewer")
        // Escape is bound too, but the simulator does not pass it on to the app.
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.place.waitForNonExistence(timeout: 3))
        counts("2", "1", "a mark given in the viewer, on the photo after it")
    }
}

private extension CGRect {
    @MainActor func tapped(in app: XCUIApplication) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: midX, dy: minY + height * 0.3)).tap() }
}
