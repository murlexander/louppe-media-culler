import XCTest

/// The plain grid, the row of filters above it, and the hold among neighbours, on the test card of 45
/// shots and one video. Tools/make-card.swift makes it; POCKET_CARD_FOLDER says where it is.
@MainActor final class FilterFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func testCard() throws -> URL {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        return URL(fileURLWithPath: folder)
    }

    private func start(_ more: [String: String] = [:], on card: URL? = nil, waits: Bool = true) throws {
        app.launchEnvironment = more.merging(["POCKET_CARD": try (card ?? testCard()).path]) { $1 }
        if app.launchEnvironment["POCKET_STORE"] == nil { app.launchEnvironment["POCKET_STORE"] = UUID().uuidString }
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'card' OR label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        guard waits else { return }
        // The largest text has no line under the title, and says the count in the menu.
        let whole = app.descendants(matching: .any).matching(NSPredicate(format: "(label MATCHES '[0-9]+ (photos|RAW|JPEG).*' AND NOT label ENDSWITH 'so far') OR (identifier == 'filter menu' AND value == 'All, 46')")).firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 60), "the list is complete")
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private var grid: XCUIElement { app.collectionViews["grid"] }
    private var hasPanel: Bool { app.windows.firstMatch.frame.width >= 960 }
    private func title(_ text: String) -> Bool { app.staticTexts[text].waitForExistence(timeout: 5) }
    private func filter(_ name: String) -> XCUIElement { app.buttons["filter \(name)"] }
    private func count(_ name: String) -> String? { filter(name).value as? String }

    private func shown() -> [XCUIApplication.Tile] { app.tilesInView() }
    private func value(at frame: CGRect) -> String? { shown().first { $0.frame == frame }?.value }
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
    private func choose(type: String) {
        // A tap while the menu still opens is lost.
        tap("type"); sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", type)).firstMatch.tap()
    }

    func test1AFreshCardIsPlainTiles() throws {
        try start()
        XCTAssertTrue(title("45 photos and 1 video"))
        XCTAssertEqual(tiles.matching(NSPredicate(format: "label BEGINSWITH 'Stack'")).count, 0)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Grouping'")).firstMatch.exists)
        XCTAssertTrue(filter("all").isSelected)
        XCTAssertEqual(["photos", "videos", "unmarked", "yes", "no"].map(count), ["45", "1", "46", "0", "0"])
        XCTAssertFalse(filter("yes").isEnabled, "nothing is marked yet")
        everythingIsOnScreen(["all", "photos", "videos", "type", "unmarked", "yes", "no"])
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'day, '")).allElementsBoundByIndex.first { $0.frame.minY > filter("all").frame.maxY - 8 && $0.frame.maxY <= shown()[0].frame.minY }
        XCTAssertNotNil(heading, "the first day has its heading below the row")
        shot("01-fresh")
    }

    func test2PhotosVideosAndTypes() throws {
        try start()
        tap("videos")
        XCTAssertTrue(title("Videos, 1 of 46"))
        XCTAssertEqual(tiles.count, 1)
        XCTAssertFalse(filter("all").isSelected)
        shot("02-videos")
        tap("photos")
        XCTAssertTrue(title("Photos, 45 of 46"))
        shot("03-photos")
        tap("type"); sleep(1); shot("04-type-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'RAW only'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'RAW only, '")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(filter("photos").isSelected, "one kind at a time")
        shot("05-raw-only")
        choose(type: "RAW + JPEG"); shot("06-pairs")
        // The longest name is lit, and the way out of it is still in view on a wide phone.
        if app.frame.width >= 430 { everythingIsOnScreen(["all", "photos", "videos", "type", "unmarked", "yes", "no"]) }
        tap("all")
        XCTAssertTrue(title("45 photos and 1 video"))
    }

    /// The grid has the whole height until something is marked. The bar that comes then moves no tile.
    func test2TheBarComesWithTheFirstMark() throws {
        try start()
        try XCTSkipIf(hasPanel)
        XCTAssertFalse(app.buttons["post"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Hold a photo'")).firstMatch.exists)
        grid.swipeUp(velocity: .slow); sleep(1)
        let before = shown(), frame = before[before.count / 2].frame
        shot("06-no-bar")
        tapCircle(frame)
        XCTAssertTrue(app.buttons["post"].waitForExistence(timeout: 5))
        XCTAssertEqual(value(at: frame)?.contains("Yes"), true)
        shot("06-bar")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["post"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(shown().map(\.frame), before.map(\.frame), "no tile moved")
    }

    func test3MarksAndUndo() throws {
        try start()
        let places = shown().prefix(6).map(\.frame)
        for frame in places.prefix(3) { tapCircle(frame) }
        XCTAssertEqual(count("yes"), "3")
        tap("yes")
        XCTAssertTrue(title("Marked Yes, 3 of 46"))
        XCTAssertEqual(tiles.count, 3)
        shot("07-yes")
        tap("unmarked")
        XCTAssertTrue(title("Unmarked, 43 of 46"))
        shot("08-unmarked")
        // A mark leaves the photo where it is.
        let first = shown()[0].frame
        tapCircle(first)
        XCTAssertEqual(value(at: first), "Yes")
        XCTAssertTrue(title("Unmarked, 42 of 46"))
        // The viewer goes, and with it what was marked.
        shown()[1].frame.tapped(in: app)
        XCTAssertTrue(app.place.waitForExistence(timeout: 5))
        app.buttons["No"].firstMatch.tap()
        app.leaveViewer()
        XCTAssertTrue(app.place.waitForNonExistence(timeout: 5))
        XCTAssertTrue(title("Unmarked, 41 of 46"))
        XCTAssertFalse(shown().contains { $0.value.hasPrefix("Yes") || $0.value.hasPrefix("No") })
        // Undo brings it back into the unmarked ones.
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(title("Unmarked, 42 of 46"))
        // Undo of what this filter hides says so.
        tap("all"); tap("videos")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Undid Yes on 1 photo. The filter hides it."].waitForExistence(timeout: 3))
    }

    /// Every mark goes at once, also those the filter hides, and one Undo brings them all back.
    func test3ClearAllMarks() throws {
        try start()
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Smaller Tiles"].waitForExistence(timeout: 3))
        let clear = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Clear All Marks'")).firstMatch
        XCTAssertFalse(clear.exists, "nothing to clear")
        // On the title, which closes the menu and does nothing else.
        app.navigationBars.firstMatch.staticTexts.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap(); sleep(1)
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
        tap("no"); tap("all"); sleep(1)
        XCTAssertFalse(shown().contains { $0.value.hasPrefix("Yes") || $0.value.hasPrefix("No") })
        shot("10-cleared")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Put back the marks on 4 photos"].waitForExistence(timeout: 3))
        XCTAssertEqual(count("yes"), "3"); XCTAssertEqual(count("no"), "1")
    }

    func test4NothingLeft() throws {
        try start()
        tap("videos")
        tapCircle(shown()[0].frame)
        tap("yes")
        XCTAssertTrue(title("Videos marked Yes, 1 of 46"))
        tapCircle(shown()[0].frame)
        XCTAssertEqual(tiles.count, 1, "it stays under the finger")
        shown()[0].frame.tapped(in: app)
        XCTAssertTrue(app.place.waitForExistence(timeout: 5))
        app.leaveViewer()
        XCTAssertTrue(app.buttons["show all"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nothing Marked Yes"].exists)
        shot("09-nothing")
        app.buttons["show all"].tap()
        XCTAssertTrue(title("45 photos and 1 video"))
    }

    /// The import brings every Yes, whatever the filter shows, and says so.
    func test5TheImportCountsWhatTheFilterHides() throws {
        try start()
        for place in shown().prefix(2) { tapCircle(place.frame) }
        tap("videos")
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 2")
        app.buttons["import picks"].firstMatch.tap()
        let summary = app.descendants(matching: .any)["import summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("2 photos"), summary.label)
        XCTAssertTrue(summary.label.contains("The filter hides all of them in the grid."), summary.label)
        shot("10-import-under-a-filter")
    }

    func test6GroupingIsRemembered() throws {
        try start()
        app.switches["group"].firstMatch.exists ? app.switches["group"].firstMatch.tap() : app.buttons["Group Similar"].firstMatch.tap()
        let scenes = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' scenes'")).firstMatch
        XCTAssertTrue(scenes.waitForExistence(timeout: 60))
        XCTAssertGreaterThan(tiles.matching(NSPredicate(format: "label BEGINSWITH 'Stack'")).count, 2)
        shot("11-grouped")
        tap("photos")
        XCTAssertTrue(title("Photos, 45 of 46"), "how many match, not how many tiles")
        app.terminate()
        try start(["POCKET_GROUP": "keep"])
        XCTAssertTrue(scenes.waitForExistence(timeout: 60), "as he left it")
    }

    /// Hold, slide to the photo beside, stroke. Back works as forward does.
    func test7AHoldReachesTheNeighbours() throws {
        try start()
        let places = shown().map(\.frame)
        // The second row begins on the left edge, where there is the least room to go back.
        let columns = places.filter { $0.minY == places[0].minY }.count
        for (from, side, up) in [(columns + 1, 1, true), (columns + 1, -1, false), (columns * 2, -1, true), (columns * 2 - 1, 1, false)] {
            let frame = places[from], at = CGPoint(x: frame.midX, y: frame.midY), beside = CGPoint(x: at.x + 21 * Double(side), y: at.y)
            let end = CGPoint(x: beside.x, y: beside.y + (up ? -110 : 110))
            Fingers.play([[(at, 0), (at, 0.85)] + Fingers.line(at, beside, from: 0.87, to: 1.05) + [(beside, 1.5)] + Fingers.line(beside, end, from: 1.52, to: 1.8)])
            sleep(1)
            XCTAssertEqual(value(at: places[from + side]), up ? "Yes" : "No", "from \(from) by \(side)")
            XCTAssertEqual(value(at: frame), "Unmarked")
            app.buttons["Undo"].firstMatch.tap(); sleep(1)
        }
        let frame = places[columns + 1], at = CGPoint(x: frame.midX, y: frame.midY), beside = CGPoint(x: at.x + 45, y: at.y)
        Fingers.play([[(at, 0), (at, 0.85)] + Fingers.line(at, beside, from: 0.87, to: 1.1) + [(beside, 4)]], background: true)
        Thread.sleep(forTimeInterval: 1.6)
        shot("12-hold")
        Thread.sleep(forTimeInterval: 2)
    }

    /// While the list of a card or its grouping goes on, the title still names the filter.
    func testTheTitleNamesTheFilterWhileReading() throws {
        try start(["POCKET_CARD_SLOW": "400"], waits: false)
        filter("unmarked").tap()
        let reading = app.staticTexts.matching(NSPredicate(format: "label MATCHES 'Unmarked, [0-9]+( of [0-9]+)?, (still reading|grouping)'")).firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        shot("14-filter-while-reading")
    }

    /// Nothing moves under a thumb while a card is read: what is not there yet is dimmed in its place.
    func testARowKeepsItsPlacesWhileListing() throws {
        try start(["POCKET_CARD_SLOW": "400"], waits: false)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'so far'")).firstMatch.exists, "the list is still going on")
        XCTAssertTrue(filter("photos").exists && filter("videos").exists)
        XCTAssertTrue(filter("type").exists, "dimmed or not, it is where it will be")
        shot("16-while-listing")
    }

    /// The card he has: its menu names the one type and offers the files apart. 215 pairs and 8 videos, copied from the test card.
    func testACardOfPairs() throws {
        let card = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("X-T50"), folder = card.appendingPathComponent("DCIM/100_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
        let files = FileManager.default.enumerator(at: try testCard(), includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        let raw = Set(files.filter { $0.pathExtension == "RAF" }.map { $0.deletingPathExtension() })
        let pairs = files.filter { $0.pathExtension == "JPG" }.map { $0.deletingPathExtension() }.filter(raw.contains).sorted { $0.path < $1.path }
        let video = try XCTUnwrap(files.first { $0.pathExtension == "MOV" })
        for number in 0..<215 {
            for kind in ["RAF", "JPG"] { try FileManager.default.copyItem(at: pairs[number % pairs.count].appendingPathExtension(kind), to: folder.appendingPathComponent("DSCF\(1000 + number).\(kind)")) }
        }
        for number in 0..<8 { try FileManager.default.copyItem(at: video, to: folder.appendingPathComponent("DSCF\(2000 + number).MOV")) }
        try start(on: card)
        let names = ["all", "photos", "videos", "type", "unmarked", "yes", "no"]
        everythingIsOnScreen(names)
        for name in names { XCTAssertGreaterThanOrEqual(filter(name).frame.width.rounded(), app.frame.width >= 400 ? 44 : 36, name) }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label IN {'215 photos, RAW + JPEG, and 8 videos', '215 RAW + JPEG and 8 videos'}")).firstMatch.exists)
        shot("15-pairs")
        choose(type: "RAW and JPEG Separately"); sleep(1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '430 photos'")).firstMatch.exists)
        everythingIsOnScreen(names)
        choose(type: "JPEG"); sleep(1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'JPEG, 215'")).firstMatch.exists)
        shot("15-pairs-jpeg")
    }

    /// By place: after its menu was open, an iPad reports the choices beside it as not hittable, while taps on them work.
    private func everythingIsOnScreen(_ names: [String]) {
        for name in names { XCTAssertTrue(filter(name).exists && filter(name).frame.minX >= 0 && filter(name).frame.maxX <= app.frame.width, name) }
    }

    func test8ThePlaceSurvivesAFilter() throws {
        try start()
        grid.swipeUp(velocity: .slow); sleep(1)
        let before = shown().map(\.frame)
        XCTAssertTrue(app.buttons["filter all"].isHittable, "the row stays")
        shot("13-scrolled")
        tap("videos"); XCTAssertEqual(tiles.count, 1)
        tap("all"); sleep(1)
        XCTAssertEqual(shown().map(\.frame), before)
    }

    func test9Keyboard() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try start()
        shot("20-pad")
        app.typeKey("v", modifierFlags: [])
        XCTAssertTrue(title("Videos, 1 of 46"))
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(title("45 photos and 1 video"))
        app.typeKey(.rightArrow, modifierFlags: []); app.typeKey("f", modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: []); app.typeKey("d", modifierFlags: [])
        app.typeKey("u", modifierFlags: [])
        XCTAssertTrue(title("Unmarked, 44 of 46"))
        app.typeKey(.rightArrow, modifierFlags: []); app.typeKey("f", modifierFlags: [])
        XCTAssertTrue(title("Unmarked, 43 of 46"), "the arrows go on among the photos shown")
        shot("21-pad-unmarked")
        // With a filter the title counts photos, not scenes.
        app.typeKey("a", modifierFlags: []); app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' scenes'")).firstMatch.waitForExistence(timeout: 60))
        shot("22-pad-grouped")
    }

    /// 3,000 shots, in the folder POCKET_LONG_CARD. The clock starts before the tap and stops at what shows.
    func testLongCard() throws {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_LONG_CARD"] else { throw XCTSkip("No long card") }
        app.launchEnvironment = ["POCKET_CARD": folder, "POCKET_STORE": UUID().uuidString]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '2,9' OR label CONTAINS '3,0' OR label CONTAINS '29' OR label CONTAINS '30'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        func time(_ name: String, _ work: () -> Void) { let start = Date(); work(); print("NOTE long card: \(name)", String(format: "%.2f s", Date().timeIntervalSince(start))) }
        time("tiles") { row.tap(); XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20)) }
        XCTAssertTrue(filter("videos").waitForExistence(timeout: 90))
        time("videos") { tap("videos"); XCTAssertTrue(filter("videos").isSelected) }
        time("all") { tap("all"); XCTAssertTrue(filter("all").isSelected) }
        for _ in 0..<6 { grid.swipeUp(velocity: .fast) }
        sleep(1)
        // Into the edge, where the photos run on, and back out of it to the other edge.
        let from = shown()[5].frame, at = CGPoint(x: from.midX, y: from.midY), right = CGPoint(x: app.frame.maxX - 6, y: at.y), left = CGPoint(x: 6, y: at.y)
        let still = { (point: CGPoint, start: Double, end: Double) -> Fingers.Path in stride(from: start, to: end, by: 0.1).map { (CGPoint(x: point.x - Double(Int($0 * 10) % 2), y: point.y), $0) } }
        Fingers.play([[(at, 0), (at, 0.85)] + Fingers.line(at, right, from: 0.87, to: 1.2) + still(right, 1.3, 15) + Fingers.line(right, left, from: 15.1, to: 15.5) + still(left, 15.6, 29)])
        XCTAssertEqual(count("yes"), "0", "looking marks nothing")
        let places = shown().map(\.frame)
        for number in 1...6 { time("mark \(number)") { tapCircle(places[number]); XCTAssertEqual(count("yes"), "\(number)") } }
    }

    /// The row in another appearance or text size, set from outside with `simctl ui`. POCKET_LOOK names
    /// the pictures.
    func testLook() throws {
        guard let look = ProcessInfo.processInfo.environment["POCKET_LOOK"] else { throw XCTSkip("No look named") }
        try start()
        shot("\(look)-1-fresh")
        for place in shown().prefix(2) { tapCircle(place.frame) }
        tap("unmarked"); shot("\(look)-2-unmarked")
        grid.swipeUp(velocity: .slow); shot("\(look)-3-scrolled")
        tap("yes"); shot("\(look)-4-yes")
        tap("all"); tap("videos"); shot("\(look)-5-videos")
        tap("type"); sleep(1); shot("\(look)-6-types")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'RAW + JPEG'")).firstMatch.tap(); shot("\(look)-7-pairs")
        var notes: [String] = []
        // Contrast is measured on the pictures, since the audit misjudges text on glass. See FlowTests.
        try app.performAccessibilityAudit(for: [.elementDetection, .hitRegion, .sufficientElementDescription, .trait, .textClipped]) { issue in
            // At the largest sizes before the one menu, the row scrolls while a long type is lit, and the last mark is cut.
            if issue.auditType == .textClipped, issue.element == nil { return true }
            notes.append("\(issue.compactDescription) \(issue.detailedDescription) \(issue.element?.debugDescription.prefix(160) ?? "")".replacingOccurrences(of: "\n", with: " "))
            return true
        }
        for note in notes { print("NOTE audit \(look):", note) }
        XCTAssertEqual(notes.count, 0)
    }
}

private extension CGRect {
    @MainActor func tapped(in app: XCUIApplication) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: midX, dy: minY + height * 0.3)).tap() }
}
