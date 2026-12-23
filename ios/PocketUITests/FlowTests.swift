import XCTest

/// Drives the app against the simulator's real Photos library, filled by Tools/make-seed.swift.
@MainActor final class FlowTests: XCTestCase {
    let app = XCUIApplication()
    private let shots = ProcessInfo.processInfo.environment["POCKET_SHOTS"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ store: String = UUID().uuidString) {
        app.launchEnvironment["POCKET_STORE"] = store
        app.launch()
    }

    func shot(_ name: String) {
        guard let shots else { return }
        let folder = URL(fileURLWithPath: shots)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }

    var isPad: Bool { app.windows.firstMatch.frame.width > 700 }
    var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    var stacks: XCUIElementQuery { tiles.matching(NSPredicate(format: "label BEGINSWITH 'Stack'")) }

    func openBansko() {
        let trip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 20))
        trip.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        let grouped = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'scenes'")).firstMatch
        XCTAssertTrue(grouped.waitForExistence(timeout: 240), "grouping finishes")
    }

    /// The value of a tile found again by its label, since cells are reused.
    private func value(_ label: String) -> String? {
        tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String
    }

    private func pull(_ element: XCUIElement, by offset: CGVector, hold: TimeInterval = 0.4, rest: TimeInterval = 0.1) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: hold, thenDragTo: from.withOffset(offset), withVelocity: .default, thenHoldForDuration: rest)
    }

    private func visible(_ query: XCUIElementQuery) -> [XCUIElement] {
        query.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > 170 && $0.frame.maxY < app.frame.maxY - 130 }
    }

    /// Taps the corners of tiles. Their places are taken first, because a marked cell changes its index.
    private func mark(_ tiles: some Sequence<XCUIElement>) {
        for frame in tiles.map(\.frame) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
        }
    }

    // MARK: The flow

    func testPictures() {
        start()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.waitForExistence(timeout: 20))
        sleep(1); shot("01-home")
        openBansko()
        sleep(1); shot("02-grid")
        app.collectionViews["grid"].swipeUp()
        sleep(1)
        let some = visible(stacks)
        some[1].tap()
        sleep(2); shot("03-viewer")
        app.buttons["Two at once"].tap()
        sleep(1)
        let pane = app.images.matching(identifier: "pane").firstMatch
        pane.doubleTap()
        sleep(2); shot("04-two-zoomed")
        app.buttons["Yes"].tap()
        app.buttons["Back to grid"].tap()
        mark(visible(tiles).suffix(4))
        sleep(1); shot("05-grid-picks")
        if !isPad { app.buttons["post"].tap(); sleep(1); shot("06-post") }
        app.buttons["Add to Album"].tap()
        sleep(1); shot("07-album")
    }

    func testMarkingUndoAndRelaunch() {
        let store = UUID().uuidString
        start(store); openBansko()
        let tile = visible(tiles)[1], label = tile.label
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.86)).tap()
        XCTAssertEqual(value(label), "Yes", "the corner marks without opening")
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.86)).tap()
        XCTAssertEqual(value(label), "Unmarked")
        pull(tile, by: CGVector(dx: 0, dy: 110))
        XCTAssertEqual(value(label), tile.label.hasPrefix("Stack") ? "Unmarked" : "No", "down is No, for the shot in view")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertEqual(value(label), "Unmarked")
        pull(tile, by: CGVector(dx: 0, dy: -110))
        XCTAssertEqual(value(label), "Yes")
        app.terminate()
        app.launch(); openBansko()
        XCTAssertEqual(value(label), "Yes", "decisions survive a relaunch")
    }

    func testViewerReturnsToTheSamePlace() {
        start(); openBansko()
        let grid = app.collectionViews["grid"]
        grid.swipeUp(); grid.swipeUp()
        sleep(1)
        let stack = visible(stacks)[2], label = stack.label, before = stack.frame
        stack.tap()
        let position = app.descendants(matching: .any)["position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.hasPrefix("1 of"), position.label)
        // A drag across the photo flips through the shots in place.
        let pane = app.images.matching(identifier: "pane").firstMatch
        pane.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).press(forDuration: 0.01, thenDragTo: pane.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        XCTAssertFalse(position.label.hasPrefix("1 of"), position.label)
        app.buttons["Only This"].tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        let after = tiles.matching(NSPredicate(format: "label CONTAINS %@", String(label.prefix(while: { $0 != "," })))).allElementsBoundByIndex.first { $0.frame == before }
        XCTAssertEqual(after?.value as? String, "Yes", "the same tile is at the same place")
    }

    func testPinchKeepsThePhotoUnderTheFingers() {
        start(); openBansko()
        let grid = app.collectionViews["grid"]
        grid.swipeUp(); sleep(1)
        let before = visible(tiles)[0].frame.width
        // On a tile, so that both fingers land on the grid and not on the bars.
        visible(tiles)[4].pinch(withScale: 3, velocity: 3); sleep(1)
        let large = visible(tiles)[0], width = large.frame.width, label = large.label
        XCTAssertGreaterThan(width, before)
        large.pinch(withScale: 0.4, velocity: -2); sleep(1)
        XCTAssertLessThan(visible(tiles)[0].frame.width, width)
        XCTAssertTrue(tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.isHittable, "the photo stays on screen")
        shot("08-dense")
    }

    func testHiddenPicturesCanBeShown() {
        start(); openBansko()
        app.buttons["Show"].tap()
        let hidden = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '14 screenshots, 7 receipts, and 8 saved pictures hidden'")).firstMatch
        let found = hidden.waitForExistence(timeout: 3)
        shot("09-filter")
        // Before iOS 27 the menu shows the line but leaves it out of the label.
        if #available(iOS 27, *) { XCTAssertTrue(found) }
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Everything'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '541 photos'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testReorder() {
        start(); openBansko()
        mark(visible(tiles).prefix(4))
        if !isPad { app.buttons["post"].tap() }
        let picks = app.descendants(matching: .any).matching(identifier: "pick")
        XCTAssertTrue(picks.element(boundBy: 3).waitForExistence(timeout: 5))
        let first = picks.element(boundBy: 0).screenshot().pngRepresentation.count
        picks.element(boundBy: 0).press(forDuration: 0.4, thenDragTo: picks.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 0.4)
        sleep(1); shot("10-reordered")
        XCTAssertNotEqual(first, picks.element(boundBy: 0).screenshot().pngRepresentation.count, "another photo is first")
        XCTAssertEqual(picks.count, 4)
    }

    /// Held for three seconds so that a picture can be taken from outside.
    func testHoldForPicture() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!
        pull(stack, by: CGVector(dx: stack.frame.midX < app.frame.midX ? 150 : -150, dy: 0), hold: 1.5, rest: 3)
    }

    // MARK: Access

    func testLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        start()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.waitForExistence(timeout: 20))
        sleep(1); shot("11-large-home")
        openBansko(); shot("12-large-grid")
        visible(stacks)[0].tap(); sleep(1); shot("13-large-viewer")
        XCTAssertTrue(app.buttons["Only This"].isHittable)
        app.buttons["Only This"].tap()
        if !isPad { XCTAssertTrue(app.buttons["post"].waitForExistence(timeout: 5)); app.buttons["post"].tap() }
        sleep(1); shot("14-large-post")
        XCTAssertTrue(app.buttons["Add to Album"].isHittable)
    }

    func testAccessibilityAudit() throws {
        start(); openBansko()
        var issues: [String] = []
        let kinds: XCUIAccessibilityAuditType = [.elementDetection, .hitRegion, .sufficientElementDescription, .trait]
        func audit(_ screen: String) throws {
            try app.performAccessibilityAudit(for: kinds) { issue in
                issues.append("\(screen): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(120) ?? "")")
                return true
            }
        }
        try audit("grid")
        visible(stacks)[0].tap(); sleep(1)
        try audit("viewer")
        app.buttons["Only This"].tap(); sleep(1)
        if !isPad { app.buttons["post"].tap(); sleep(1); try audit("post") }
        for issue in issues { print("NOTE audit", issue.replacingOccurrences(of: "\n", with: " ")) }
        XCTAssertEqual(issues.count, 0)
    }

    /// The widest layout, with picks beside the grid.
    func testLandscape() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        start(); openBansko()
        app.collectionViews["grid"].swipeUp(); sleep(1)
        let shown = visible(tiles)
        mark(stride(from: 1, to: shown.count, by: 3).prefix(6).map { shown[$0] })
        sleep(1); shot("17-landscape")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "pick").count, 6)
        visible(stacks)[2].tap(); sleep(1)
        app.buttons["Two at once"].tap(); sleep(1); shot("18-landscape-two")
    }

    func testKeyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start(); openBansko()
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey("f", modifierFlags: [])
        let picks = app.descendants(matching: .any).matching(identifier: "pick")
        XCTAssertTrue(picks.firstMatch.waitForExistence(timeout: 3), "F marks Yes")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey("f", modifierFlags: [])
        XCTAssertEqual(picks.count, 2)
        app.typeKey("z", modifierFlags: [])
        XCTAssertEqual(picks.count, 1, "Z undoes")
        app.typeKey("d", modifierFlags: [])
        XCTAssertTrue(tiles.matching(NSPredicate(format: "value == 'No'")).firstMatch.exists, "D marks No")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.buttons["Back to grid"].waitForExistence(timeout: 3), "Space opens")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey("f", modifierFlags: [])
        sleep(1); shot("15-keys-viewer")
        // Escape is bound too, but the simulator does not pass it on to the app.
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.buttons["Back to grid"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(picks.count, 2)
        sleep(1); shot("16-keys-grid")
    }
}
