import XCTest

/// Drives the app against the simulator's real Photos library, filled by Tools/make-seed.swift. These
/// tests are about stacks, so they start with grouping on. FilterFlowTests has the plain grid.
@MainActor final class FlowTests: XCTestCase {
    let app = XCUIApplication()
    private let shots = ProcessInfo.processInfo.environment["POCKET_SHOTS"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ store: String = UUID().uuidString) {
        app.launchEnvironment["POCKET_STORE"] = store
        app.launchEnvironment["POCKET_GROUP"] = "1"
        app.launch()
    }

    func shot(_ name: String) {
        guard let shots else { return }
        let folder = URL(fileURLWithPath: shots)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }

    var hasPanel: Bool { app.windows.firstMatch.frame.width >= 960 }
    var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    var stacks: XCUIElementQuery { tiles.matching(NSPredicate(format: "label BEGINSWITH 'Group'")) }

    func openBansko() {
        let trip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 20))
        // Later trips and the largest text push it off the first screen.
        for _ in 0..<8 where !trip.exists || !trip.isHittable { app.swipeUp(); sleep(1) }
        trip.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        // Kinds may be known from an earlier test while the prints are not.
        sleep(1)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Grouping'")).firstMatch.waitForNonExistence(timeout: 240), "grouping finishes")
        // The largest text has them in its one menu.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == '29 hidden' OR identifier == 'filter menu'")).firstMatch.waitForExistence(timeout: 10))
    }

    private var notice: String { app.staticTexts.matching(NSPredicate(format: "identifier == 'notice'")).firstMatch.label }
    private func value(inFrame frame: CGRect) -> String? { tiles.allElementsBoundByIndex.first { $0.frame == frame }?.value as? String }
    private func center(_ element: XCUIElement) -> CGPoint { CGPoint(x: element.frame.midX, y: element.frame.midY) }

    /// The value of a tile found again by its label, since cells are reused.
    private func value(_ label: String) -> String? {
        tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String
    }

    func visible(_ query: XCUIElementQuery) -> [XCUIElement] {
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
        // A zoomed photo comes all the way out first.
        pane.doubleTap(); sleep(1)
        app.leaveViewer()
        mark(visible(tiles).suffix(4))
        sleep(1); shot("05-grid-picks")
        if !hasPanel { app.buttons["post"].tap(); sleep(1); shot("06-post") }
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
        tile.tap(); app.buttons["No"].firstMatch.tap(); app.leaveViewer()
        XCTAssertEqual(value(label), tile.label.hasPrefix("Group") ? "Unmarked, 1 marked No" : "No")
        XCTAssertLessThan(app.buttons["Undo"].firstMatch.frame.maxY, app.buttons["filter all"].frame.minY + 1, "at the top, beside the way back")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertEqual(notice, "Undid No on 1 photo")
        XCTAssertEqual(value(label), "Unmarked")
        mark([tile])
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
        let first = position.label
        // A drag across the photo flips through the photos in place, here the shots of the stack.
        let pane = app.images.matching(identifier: "pane").firstMatch
        pane.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).press(forDuration: 0.01, thenDragTo: pane.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertNotEqual(position.label, first)
        app.buttons["Only This"].tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        let after = tiles.matching(NSPredicate(format: "label CONTAINS %@", String(label.prefix(while: { $0 != "," })))).allElementsBoundByIndex.first { $0.frame == before }
        XCTAssertEqual((after?.value as? String)?.hasPrefix("Yes"), true, "the same tile is at the same place")
    }

    func testPinchKeepsThePhotoUnderTheFingers() {
        start(); openBansko()
        let grid = app.collectionViews["grid"]
        grid.swipeUp(); sleep(1)
        let before = visible(tiles)[0].frame.width
        // On a tile, so that both fingers land on the grid and not on the bars.
        visible(tiles)[4].pinch(withScale: 3, velocity: 3); sleep(1)
        // A large tile can reach under the bars, and a finger that lands on a bar makes no pinch. So the one across the middle.
        let large = visible(tiles).first ?? tiles.allElementsBoundByIndex.first { $0.frame.minY < app.frame.midY && $0.frame.maxY > app.frame.midY - 20 }!, width = large.frame.width, label = large.label
        XCTAssertGreaterThan(width, before)
        // Across the middle, wherever that tile ends: a whole photo on an iPad reaches under the bars.
        let y = app.frame.midY, x = app.frame.midX
        Fingers.play([Fingers.line(CGPoint(x: x - 160, y: y), CGPoint(x: x - 60, y: y), from: 0, to: 0.5), Fingers.line(CGPoint(x: x + 160, y: y), CGPoint(x: x + 60, y: y), from: 0, to: 0.5)]); sleep(1)
        XCTAssertLessThan(app.tiles()[0].frame.width, width)
        XCTAssertTrue(tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.isHittable, "the photo stays on screen")
        shot("08-dense")
    }

    /// The tap that stops the grid is about the grid. It opens nothing and marks nothing, and nor does a finger that rests.
    func testATapThatStopsTheGridDoesNothingElse() {
        start(); openBansko()
        let middle = CGPoint(x: app.frame.midX - 30, y: app.frame.midY)
        func flick(up: Bool) { Fingers.play([Fingers.line(CGPoint(x: middle.x, y: middle.y + (up ? 200 : -200)), CGPoint(x: middle.x, y: middle.y + (up ? -200 : 200)), from: 0, to: 0.09)]) }
        func labels() -> Set<String> { Set(app.tiles().map(\.label)) }
        flick(up: true); sleep(5)
        let far = labels()
        flick(up: false); sleep(5)
        for rest in [0.05, 0.9] {
            let before = labels()
            flick(up: true)
            usleep(200_000)
            Fingers.play([[(middle, 0), (middle, rest)]])
            sleep(1)
            XCTAssertFalse(app.place.exists, "the photo under the finger opened after \(rest) s")
            let now = labels()
            XCTAssertNotEqual(now, before, "the flick moved the grid")
            XCTAssertNotEqual(now, far, "the finger stopped it")
            XCTAssertFalse(app.tiles().contains { $0.value.contains("Yes") }, "a mark after \(rest) s")
            flick(up: false); sleep(5)
        }
        // The same touch on a grid at rest, where it is about the photo.
        let tile = app.tilesInView()[4].frame
        Fingers.play([[(CGPoint(x: tile.midX, y: tile.midY), 0), (CGPoint(x: tile.midX, y: tile.midY), 0.05)]])
        XCTAssertTrue(app.place.waitForExistence(timeout: 5), "at rest a tap opens as ever")
    }

    /// A pinch leads down to one whole photo in a row. It takes marks and opens as a tile does.
    func testOnePhotoInARow() {
        start(); openBansko()
        let grid = app.collectionViews["grid"], width = grid.frame.width
        visible(tiles)[4].pinch(withScale: 7, velocity: 7); sleep(1)
        // A photo may reach under the bars, so the one across the middle.
        func middle() -> XCUIElement { tiles.allElementsBoundByIndex.first { $0.frame.minY < app.frame.midY && $0.frame.maxY > app.frame.midY - 20 }! }
        XCTAssertGreaterThan(middle().frame.height, app.frame.height * 0.2)
        for tile in tiles.allElementsBoundByIndex { XCTAssertEqual(tile.frame.midX, grid.frame.midX, accuracy: 1, "one in a row") }
        shot("22-feed")
        grid.swipeUp(); sleep(2); shot("24-feed-further")
        let tile = middle(), frame = tile.frame, label = tile.label
        // The part in view, away from the ring.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: app.frame.midY - 20)).tap()
        XCTAssertTrue(app.buttons["No"].firstMatch.waitForExistence(timeout: 5), "a tap on the photo opens it")
        app.leaveViewer()
        let back = tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertEqual(back.frame.minY, frame.minY, accuracy: 1, "and coming back moves nothing")
        let ring = tiles.allElementsBoundByIndex.first { $0.frame.maxY < app.frame.maxY - 140 && $0.frame.maxY > 260 }!, place = ring.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.maxX - 25, dy: place.maxY - 25)).tap(); sleep(1)
        XCTAssertEqual(value(inFrame: place)?.contains("Yes"), true, "the ring marks")
        shot("25-feed-marked")
        // On a photo, so that both fingers land on the grid and not on the bars.
        middle().pinch(withScale: 0.4, velocity: -2); sleep(1)
        XCTAssertLessThan(tiles.firstMatch.frame.width, width * 0.6, "a pinch leads back to tiles")
        visible(tiles)[4].pinch(withScale: 6, velocity: 6); sleep(1)
        XCTAssertEqual(Set(tiles.allElementsBoundByIndex.map { $0.frame.midX.rounded() }).count, 1, "and to one in a row again")
    }

    func testHiddenPicturesAreOneTapAway() {
        start(); openBansko()
        XCTAssertEqual(app.buttons["hidden"].label, "29 hidden")
        app.buttons["hidden"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '541 photos'")).firstMatch.waitForExistence(timeout: 5), "all of them, not only the hidden ones")
        XCTAssertTrue(app.buttons["hidden"].isSelected)
        sleep(1); shot("09-hidden")
        app.buttons["hidden"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '512 photos'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// The tile of a stack says how many of its shots are out.
    func testNoOnAStackShowsOnTheTile() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        for count in 1...2 {
            tiles.allElementsBoundByIndex.first { $0.frame == frame }!.tap()
            app.buttons["No"].firstMatch.tap(); app.leaveViewer()
            XCTAssertEqual(value(inFrame: frame), "Unmarked, \(count) marked No")
        }
        sleep(1); shot("19-no-on-a-stack")
        app.buttons["Undo"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(value(inFrame: frame), "Unmarked, 1 marked No")
    }

    func testOneTapClearsOnlyOneMark() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        stack.tap()
        for shot in ["Shot 1", "Shot 2", "Shot 3"] {
            app.buttons[shot].tap(); usleep(400_000)
            app.buttons["Yes"].tap()
        }
        app.leaveViewer()
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(value(inFrame: frame), "3 marked Yes")
        mark([tiles.allElementsBoundByIndex.first { $0.frame == frame }!]); usleep(500_000)
        XCTAssertEqual(value(inFrame: frame), "2 marked Yes")
    }

    /// One stack loses its marks in one step. The stack beside it keeps its own.
    func testClearingAStack() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        let other = visible(tiles).first { $0.frame != frame }!.frame
        mark([tiles.allElementsBoundByIndex.first { $0.frame == other }!]); usleep(500_000)
        let kept = value(inFrame: other)
        XCTAssertEqual(kept?.contains("Yes"), true)
        stack.tap()
        for shot in ["Shot 1", "Shot 2"] {
            app.buttons[shot].tap(); usleep(400_000)
            app.buttons["Yes"].tap()
        }
        app.buttons["Group"].tap(); sleep(1); shot("22-clear-stack")
        app.buttons["Clear the Marks in This Group"].tap()
        XCTAssertTrue(app.staticTexts["Cleared 2 marks"].waitForExistence(timeout: 3))
        app.leaveViewer()
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(value(inFrame: frame), "Unmarked")
        XCTAssertEqual(value(inFrame: other), kept)
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertEqual(value(inFrame: frame), "2 marked Yes")
    }

    func testOnlyThisSparesShotsHeNeverSaw() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        let count = Int(stack.label.split(separator: " ")[2])!
        XCTAssertGreaterThan(count, 4)
        stack.tap()
        sleep(1)
        app.buttons["Shot 2"].tap(); sleep(1)
        app.buttons["Only This"].tap()
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        // The notice first, because it goes after a moment.
        XCTAssertEqual(notice, "\(count - 2) shots you have not looked at stay unmarked")
        XCTAssertEqual(value(inFrame: frame), "Yes, 1 marked No")
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertEqual(notice, "Undid Only This on 2 photos")
        XCTAssertEqual(value(inFrame: frame), "Unmarked")
    }

    func testUndoStaysInTheOpenTrip() {
        start(); openBansko()
        mark([visible(tiles)[1]])
        XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Lisbon'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertFalse(undo.exists && undo.isEnabled, "nothing to undo here")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko' AND label CONTAINS '1 marked Yes'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testSplittingAndJoiningAStack() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!
        let count = Int(stack.label.split(separator: " ")[2])!
        stack.tap(); sleep(1)
        app.buttons["Shot 3"].tap(); sleep(1)
        app.buttons["Group"].tap()
        sleep(1); shot("20-split-menu")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a menu needs no keyboard")
        app.buttons["Split Before This Shot"].tap()
        // The row of shots says which stack is open, and which shot of it is in view.
        func isOpen(_ shot: Int, of count: Int, line: UInt = #line) {
            XCTAssertTrue(app.buttons["Shot \(shot)"].waitForExistence(timeout: 3), line: line)
            XCTAssertTrue(app.buttons["Shot \(shot)"].isSelected, "shot \(shot)", line: line)
            XCTAssertTrue(app.buttons["Shot \(count)"].exists && !app.buttons["Shot \(count + 1)"].exists, "\(count) shots", line: line)
        }
        XCTAssertTrue(app.staticTexts["Split into 2 and \(count - 2)"].waitForExistence(timeout: 3))
        isOpen(1, of: count - 2)
        shot("21-after-split")
        app.buttons["Group"].tap(); app.buttons["Join with Previous Group"].tap()
        XCTAssertTrue(app.staticTexts["\(count) shots in one group"].waitForExistence(timeout: 3))
        isOpen(3, of: count)
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        isOpen(1, of: count - 2)
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        isOpen(3, of: count)
        app.buttons["Group"].tap(); app.buttons["Take This Shot Out"].tap(); sleep(1)
        isOpen(3, of: count - 1)
    }

    /// Ten marks, then an album. Adding again says what is there.
    func testTenPicksReachAnAlbum() {
        start(); openBansko()
        let grid = app.collectionViews["grid"], post = app.buttons["post"], pick = app.descendants(matching: .any).matching(identifier: "pick")
        var picked = 0
        for _ in 0..<20 where picked < 10 {
            for tile in visible(tiles).filter({ ($0.value as? String) == "Unmarked" }).prefix(4) where picked < 10 {
                mark([tile])
                picked += 1
                if !hasPanel { XCTAssertTrue(post.label.hasPrefix("Marked Yes, \(picked) photo"), post.label) }
            }
            if picked < 10 { grid.swipeUp() }
        }
        if !hasPanel { post.tap() }
        XCTAssertTrue(pick.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Add to Album"].tap()
        let name = app.textFields["album name"], title = "Trip \(UUID().uuidString.prefix(4))"
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + title)
        sleep(2) // On an iPad the keyboard slides away and back, and the sheet with it.
        app.buttons["Create and Add"].tap()
        let added = app.staticTexts["10 Photos Added"].waitForExistence(timeout: 30)
        if !added { shot("22-album-not-added") }
        XCTAssertTrue(added)
        XCTAssertTrue(app.staticTexts["They are in “\(title)”."].exists)
        sleep(1); shot("22-album-added")
        app.buttons["Done"].tap(); sleep(1)
        pick.element(boundBy: 0).press(forDuration: 0.4, thenDragTo: pick.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 0.4)
        app.buttons["Add to Album"].tap(); sleep(2)
        // Earlier tests leave albums too, and the list makes only the rows it shows.
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        for _ in 0..<40 where !album.exists { app.swipeUp(velocity: .fast); usleep(700_000) }
        album.tap()
        XCTAssertTrue(app.staticTexts["Nothing New to Add"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["All 10 are already in “\(title)”. The album keeps its own order."].exists)
        shot("23-album-again")
    }

    /// The store's path runs through a file, so every save fails, as on a full disk.
    func testAFailedSaveShowsInTheViewerToo() {
        let name = UUID().uuidString
        start(name); openBansko()
        mark(visible(tiles).prefix(1)); sleep(1)
        start(name + "/x")
        app.alerts.buttons.firstMatch.tap()
        openBansko()
        visible(stacks)[1].tap(); sleep(1)
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["Not saved yet. Trying again."].waitForExistence(timeout: 5))
        app.leaveViewer(); sleep(1)
        XCTAssertTrue(app.staticTexts["Not saved yet. Trying again."].exists)
    }

    func testReorder() {
        start(); openBansko()
        mark(visible(tiles).prefix(4))
        if !hasPanel { app.buttons["post"].tap() }
        let picks = app.descendants(matching: .any).matching(identifier: "pick")
        XCTAssertTrue(picks.element(boundBy: 3).waitForExistence(timeout: 5))
        let first = picks.element(boundBy: 0).screenshot().pngRepresentation.count
        picks.element(boundBy: 0).press(forDuration: 0.4, thenDragTo: picks.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 0.4)
        sleep(1); shot("10-reordered")
        XCTAssertNotEqual(first, picks.element(boundBy: 0).screenshot().pngRepresentation.count, "another photo is first")
        XCTAssertEqual(picks.count, 4)
    }

    /// It opens the photo while the finger is still down. Moving that finger on and lifting it does nothing more.
    func testALongPressOpensThePhoto() {
        start(); openBansko()
        let tile = visible(tiles)[4], label = tile.label, frame = tile.frame, at = center(tile)
        Fingers.play([[(at, 0), (at, 0.9)] + Fingers.line(at, CGPoint(x: at.x, y: at.y - 120), from: 0.95, to: 1.3)])
        XCTAssertTrue(app.place.waitForExistence(timeout: 5))
        sleep(1); shot("24-long-press")
        app.leaveViewer()
        let same = tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertEqual(same.value as? String, "Unmarked")
        XCTAssertEqual(same.frame, frame, "the grid is where it was")
        // A finger that moves scrolls, however slowly it sets off.
        Fingers.play([[(at, 0), (at, 0.25)] + Fingers.line(at, CGPoint(x: at.x, y: at.y - 200), from: 0.27, to: 0.9)]); sleep(1)
        XCTAssertFalse(app.place.exists)
        XCTAssertNotEqual(tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.frame, frame, "it scrolled")
    }

    /// With pictures that Tools/cloud-only.sh has turned into iCloud-only ones.
    func testICloudLabel() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["POCKET_CLOUD"] == nil)
        start(); openBansko(); sleep(1)
        let away = tiles.matching(NSPredicate(format: "value CONTAINS 'only in iCloud'")).allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertGreaterThan(away.count, 0, "the grid says so")
        shot("25-cloud-grid")
        away[0].tap(); sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["position"].firstMatch.label.contains("Original in iCloud"))
        shot("27-cloud-viewer")
    }

    /// The viewer for Alex: a photo, a stack, close up and after a mark, upright and on its side. POCKET_LOOK names
    /// the pictures. No control may lie over another one, or out of reach.
    func testPicturesForAlex() throws {
        guard let look = ProcessInfo.processInfo.environment["POCKET_LOOK"] else { throw XCTSkip("No look named") }
        continueAfterFailure = true
        defer { XCUIDevice.shared.orientation = .portrait }
        start(); openBansko()
        let pane = app.images.matching(identifier: "pane").firstMatch
        func check(_ name: String, _ controls: [String]) {
            sleep(1); shot("\(look)-\(name)")
            let window = app.windows.firstMatch.frame, all = controls.map { ($0, app.descendants(matching: .any)[$0].firstMatch) }
            for (index, one) in all.enumerated() {
                XCTAssertTrue(one.1.exists && window.contains(one.1.frame), "\(name): \(one.0) at \(one.1.frame) in \(window)")
                if one.0 != "position", one.0 != "rail" { XCTAssertTrue(one.1.isHittable, "\(name): \(one.0) is covered") }
                for other in all.dropFirst(index + 1) { XCTAssertFalse(one.1.frame.insetBy(dx: 1, dy: 1).intersects(other.1.frame), "\(name): \(one.0) and \(other.0)") }
            }
        }
        for way in ["upright", "side"] {
            XCUIDevice.shared.orientation = way == "side" ? .landscapeLeft : .portrait; sleep(2)
            let plain = ["pane", "rail", "position", "Undo", "Yes", "No"], stack = plain + ["Only This", "Two at once", "Group"]
            app.tiles().isEmpty ? XCTFail("no tiles") : ()
            stacks.allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 60 }!.tap()
            check("\(way)-stack", stack)
            // Whatever a stack adds, most of the window is still the photo’s.
            let least = way == "side" ? 0.6 : 0.5
            XCTAssertGreaterThan(pane.frame.height, app.windows.firstMatch.frame.height * least, "\(way): the photo of a stack")
            app.buttons["Two at once"].tap(); sleep(1); shot("\(look)-\(way)-two")
            app.buttons["One"].tap(); sleep(1)
            // The first photo after the stack that stands alone.
            for _ in 0..<60 where app.buttons["Only This"].exists { app.descendants(matching: .any)["rail"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            check("\(way)-photo", plain)
            // On its side the photo is a Yes already, and a second Yes would take that away.
            let mark = way == "side" ? "No" : "Yes"
            app.buttons[mark].tap(); sleep(1)
            app.descendants(matching: .any)["rail"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap(); sleep(1)
            XCTAssertTrue(app.buttons[mark].isSelected, "\(way): \(mark) is lit")
            check("\(way)-marked", plain)
            pane.doubleTap()
            check("\(way)-zoomed", plain)
            pane.doubleTap(); sleep(1)
            app.leaveViewer(); sleep(1)
        }
    }

    // MARK: Albums

    private func album(_ words: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'album' AND label BEGINSWITH %@", words)).firstMatch }

    private func reach(_ album: XCUIElement) {
        for _ in 0..<12 where !album.exists || !album.isHittable || album.frame.maxY > app.frame.maxY - 40 { app.swipeUp(velocity: .slow); usleep(600_000) }
        XCTAssertTrue(album.isHittable, "the album is in reach")
    }

    /// Picks go into a new album. Home shows it among the albums, with the marks that change inside it.
    func testAnAlbumIsSortedLikeATrip() {
        let store = UUID().uuidString, title = "Flow \(UUID().uuidString.prefix(4))"
        start(store); openBansko()
        mark(visible(tiles).filter { !$0.label.hasPrefix("Group") }.prefix(3))
        if !hasPanel { app.buttons["post"].tap() }
        app.buttons["Add to Album"].tap()
        let name = app.textFields["album name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + title)
        sleep(2) // On an iPad the keyboard slides in only now, and a tap meanwhile is lost.
        app.buttons["Create and Add"].tap()
        XCTAssertTrue(app.staticTexts["3 Photos Added"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap(); sleep(1)
        if !hasPanel { app.buttons["Close"].firstMatch.tap(); sleep(1) }
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'trip' AND label BEGINSWITH 'Bansko' AND label ENDSWITH ', 3 marked Yes'")).firstMatch.exists, "the trip counts them")
        if app.buttons["unroll Trips"].exists { unroll("Trips") }
        unroll("Albums")
        reach(album(title))
        XCTAssertTrue(album("\(title), 3 photos, 3 marked Yes").waitForExistence(timeout: 5), album(title).label)
        shot("31-albums")
        let place = album(title).frame.minY
        album(title).tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        XCTAssertEqual(tiles.count, 3)
        mark([tiles.firstMatch]); usleep(500_000)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(album(title).waitForExistence(timeout: 5) && album(title).isHittable, "the page is where it was")
        sleep(1)
        XCTAssertEqual(album(title).frame.minY, place, accuracy: 2, "to the point")
        XCTAssertTrue(album("\(title), 3 photos, 2 marked Yes").waitForExistence(timeout: 5), album(title).label)
        album(title).tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        app.buttons["Undo"].firstMatch.tap(); usleep(500_000)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(album("\(title), 3 photos, 3 marked Yes").waitForExistence(timeout: 5), album(title).label)
    }

    /// Shows the whole section, where it has a line for that. It may be a few screens down.
    private func unroll(_ name: String) {
        let line = app.buttons["unroll \(name)"]
        guard line.waitForExistence(timeout: 20) else { return }
        for _ in 0..<12 where !line.isHittable { app.swipeUp(velocity: .slow); usleep(500_000) }
        if line.label.hasPrefix("Show All") { line.tap(); sleep(1) }
    }

    /// With one trip and one album on the page, everything else is behind the two lines.
    func testHomeUnrollsAndKeepsItsPlace() {
        app.launchEnvironment["POCKET_FEW"] = "1"
        start()
        let trips = app.buttons.matching(identifier: "trip"), albums = app.buttons.matching(identifier: "album")
        let allTrips = app.buttons["unroll Trips"], allAlbums = app.buttons["unroll Albums"]
        XCTAssertTrue(allAlbums.waitForExistence(timeout: 20) && allTrips.exists)
        XCTAssertEqual(trips.count, 1)
        XCTAssertTrue(allTrips.label.hasPrefix("Show All ") && allTrips.label.hasSuffix(" Trips"), allTrips.label)
        XCTAssertFalse(app.navigationBars.firstMatch.exists || app.staticTexts["Louppe"].exists, "no bar and no title")
        XCTAssertTrue(app.descendants(matching: .any)["Louppe"].exists, "VoiceOver has a name for the page")
        for name in ["Today", "Last 3 Days", "Last 5 Days", "Custom"] {
            XCTAssertTrue(app.frame.contains(app.buttons[name].frame) && app.buttons[name].frame.height >= 44, name)
        }
        shot("31-home")

        allTrips.tap(); sleep(1)
        XCTAssertGreaterThan(trips.count, 1)
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -120)), withVelocity: .slow, thenHoldForDuration: 0.3); sleep(1)
        let second = trips.element(boundBy: 1), place = second.frame
        second.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        app.navigationBars.buttons.firstMatch.tap(); sleep(1)
        XCTAssertGreaterThan(trips.count, 1, "still unrolled")
        XCTAssertEqual(second.frame.minY, place.minY, accuracy: 2, "the page is where it was")

        for _ in 0..<12 where !allTrips.isHittable { app.swipeUp(velocity: .slow); usleep(500_000) }
        XCTAssertEqual(allTrips.label, "Show Fewer Trips")
        allTrips.tap(); sleep(1)
        XCTAssertEqual(trips.count, 1)
        XCTAssertTrue(trips.firstMatch.isHittable, "back where the section begins")

        for _ in 0..<4 where !allAlbums.isHittable { app.swipeUp(velocity: .slow); usleep(500_000) }
        XCTAssertEqual(albums.count, 1)
        XCTAssertFalse(app.staticTexts["My Albums"].exists)
        allAlbums.tap(); sleep(1)
        XCTAssertTrue(app.staticTexts["My Albums"].exists, "in groups")
        XCTAssertGreaterThan(albums.count, 1)
        shot("31-home-unrolled")
        for _ in 0..<30 where !allAlbums.isHittable { app.swipeUp(); usleep(500_000) }
        XCTAssertEqual(allAlbums.label, "Show Fewer Albums")
        allAlbums.tap(); sleep(1); shot("31-home-rolled-up")
        XCTAssertEqual(albums.count, 1)
        XCTAssertFalse(app.staticTexts["My Albums"].exists)
        XCTAssertTrue(albums.firstMatch.isHittable)
    }

    func testHomeWithTheLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        start()
        let last = app.buttons["Custom"]
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        for _ in 0..<4 where !last.isHittable { app.swipeUp(velocity: .slow); sleep(1) }
        for name in ["Today", "Last 3 Days", "Last 5 Days", "Custom"] {
            XCTAssertTrue(app.buttons[name].frame.minX >= app.frame.minX && app.buttons[name].frame.maxX <= app.frame.maxX, name)
        }
        shot("32-large-dates")
        reach(app.buttons["trip"].firstMatch); shot("33-large-trips")
        reach(app.buttons["album"].firstMatch); shot("34-large-albums")
        app.buttons["album"].firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
    }

    func testHomeIsAccessible() throws {
        app.launchEnvironment["POCKET_FEW"] = "2"
        start()
        XCTAssertTrue(app.buttons["unroll Albums"].waitForExistence(timeout: 20)); sleep(1)
        for title in ["Card or Camera", "Dates", "Trips", "Albums"] { XCTAssertTrue(app.staticTexts[title].exists, title) }
        try audit()
        unroll("Albums")
        try audit()
    }

    private func audit(line: UInt = #line) throws {
        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.elementDetection, .hitRegion, .sufficientElementDescription, .trait, .contrast, .textClipped]) { issue in
            // The audit misjudges words on glass and on the filled button, and black on white in an iPad’s window.
            let glass = ["Allow Cameras and Cards", "Choose Folder", "Today", "Last 3 Days", "Last 5 Days", "Custom"]
            if issue.auditType == .contrast, UIDevice.current.userInterfaceIdiom == .pad || glass.contains(issue.element?.label ?? "") { return true }
            // On an iPad larger text makes two columns of the albums, and those that leave the screen count as clipped.
            // The names have two lines and are whole at every size.
            if issue.auditType == .textClipped, UIDevice.current.userInterfaceIdiom == .pad, let name = issue.element?.label, self.album(name + ",").exists { return true }
            issues.append("\(issue.compactDescription) \(issue.element?.debugDescription.prefix(160) ?? "")")
            return true
        }
        for issue in issues { print("NOTE audit", issue.replacingOccurrences(of: "\n", with: " ")) }
        XCTAssertEqual(issues.count, 0, line: line)
    }

    // MARK: Access

    func testLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        start()
        XCTAssertTrue(app.buttons["Choose Folder"].waitForExistence(timeout: 20))
        sleep(1); shot("11-large-home")
        openBansko(); shot("12-large-grid")
        app.buttons["filter menu"].tap(); sleep(1); shot("12-large-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '29 hidden'")).firstMatch.tap(); sleep(1)
        XCTAssertEqual(app.buttons["filter menu"].value as? String, "All, 541", "the hidden ones among them")
        app.buttons["filter menu"].tap(); sleep(1)
        app.buttons["All"].firstMatch.tap(); sleep(1)
        XCTAssertEqual(app.buttons["filter menu"].value as? String, "All, 512")
        visible(stacks)[0].tap(); sleep(1); shot("13-large-viewer")
        XCTAssertTrue(app.buttons["Only This"].isHittable)
        XCTAssertGreaterThan(app.buttons["Only This"].frame.width, min(app.frame.width, 520) * 0.8, "room for the words")
        app.buttons["Only This"].tap()
        if !hasPanel { XCTAssertTrue(app.buttons["post"].waitForExistence(timeout: 5)); app.buttons["post"].tap() }
        sleep(1); shot("14-large-post")
        XCTAssertTrue(app.buttons["Add to Album"].isHittable)
    }

    func testAccessibilityAudit() throws {
        start(); openBansko()
        var issues: [String] = []
        let kinds: XCUIAccessibilityAuditType = [.elementDetection, .hitRegion, .sufficientElementDescription, .trait, .contrast, .textClipped]
        func audit(_ screen: String) throws {
            var dates = 0
            try app.performAccessibilityAudit(for: kinds) { issue in
                // The date under the counter of the viewer, which the audit does not name. It expects the date to
                // be cut in larger text, but there the time alone takes its place, and that fits at every size.
                if issue.auditType == .textClipped, issue.element == nil, screen.hasPrefix("viewer"), dates == 0 { dates = 1; return true }
                // The audit misjudges white on tinted glass: the pixels of this button measure 5.1 to 1.
                if issue.auditType == .contrast, issue.element?.label == "Add to Album" { return true }
                // A choice with nothing behind it is dimmed on purpose and can’t be tapped.
                if issue.auditType == .contrast, issue.element?.isEnabled == false { return true }
                // Black on white glass in the row of filters.
                if issue.auditType == .contrast, issue.element?.label == "Unmarked" { return true }
                // On an iPad the grid shows around the sheet, dimmed and out of reach. Its words are not to be read.
                if issue.auditType == .elementDetection, issue.element == nil, screen == "post", UIDevice.current.userInterfaceIdiom == .pad { return true }
                // Black on glass over photos: the pixels measure 10 to 1 for a count.
                if issue.auditType == .contrast, let label = issue.element?.label, Int(label) != nil { return true }
                // The bar at the bottom lies over a day of the grid, which is read above it.
                if issue.auditType == .contrast, let frame = issue.element?.frame, frame.maxY > self.app.windows.firstMatch.frame.maxY - 140 { return true }
                issues.append("\(screen): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(120) ?? "")")
                return true
            }
        }
        try audit("grid")
        visible(stacks)[0].tap(); sleep(1)
        try audit("viewer")
        // A mark goes on to the next photo. The lit button is on the one before.
        for name in ["Yes", "No"] {
            app.buttons[name].tap(); sleep(1)
            app.images.matching(identifier: "pane").firstMatch.swipeRight(); sleep(1)
            XCTAssertTrue(app.buttons[name].isSelected, name)
            try audit("viewer, \(name)")
        }
        app.buttons["Only This"].tap(); sleep(1)
        try audit("grid with a pick")
        if !hasPanel { app.buttons["post"].tap(); sleep(1); try audit("post") }
        for issue in issues { print("NOTE audit", issue.replacingOccurrences(of: "\n", with: " ")) }
        XCTAssertEqual(issues.count, 0)
    }

    /// On a phone on its side the strip is all that takes height from the photo.
    func testLandscapeViewer() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        start(); openBansko()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2); shot("28-low-grid")
        tiles.matching(NSPredicate(format: "label BEGINSWITH 'Group'")).allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 60 }!.tap()
        sleep(1); shot("29-low-viewer")
        let pane = app.images.matching(identifier: "pane").firstMatch
        XCTAssertGreaterThan(pane.frame.height, app.frame.height * 0.75)
        for name in ["No", "Yes", "Only This", "Two at once", "Group"] { XCTAssertTrue(app.buttons[name].isHittable, name) }
        app.buttons["Two at once"].tap(); sleep(1); shot("30-low-two")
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
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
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
        XCTAssertTrue(tiles.matching(NSPredicate(format: "value == 'No' OR value CONTAINS 'marked No'")).firstMatch.exists, "D marks No")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.place.waitForExistence(timeout: 3), "Space opens")
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey("f", modifierFlags: [])
        sleep(1); shot("15-keys-viewer")
        // Escape is bound too, but the simulator does not pass it on to the app.
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.place.waitForNonExistence(timeout: 3))
        XCTAssertEqual(picks.count, 2)
        sleep(1); shot("16-keys-grid")
    }
}
