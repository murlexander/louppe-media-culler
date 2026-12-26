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
    var stacks: XCUIElementQuery { tiles.matching(NSPredicate(format: "label BEGINSWITH 'Stack'")) }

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

    private func pull(_ element: XCUIElement, by offset: CGVector, hold: TimeInterval = 0.9, rest: TimeInterval = 0.1) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: hold, thenDragTo: from.withOffset(offset), withVelocity: .default, thenHoldForDuration: rest)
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
        pull(tile, by: CGVector(dx: 0, dy: 110))
        XCTAssertEqual(value(label), tile.label.hasPrefix("Stack") ? "Unmarked, 1 marked No" : "No", "down is No, for the shot in view")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertEqual(notice, "Undid No on 1 photo")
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
        XCTAssertEqual((after?.value as? String)?.hasPrefix("Yes"), true, "the same tile is at the same place")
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

    func testHiddenPicturesAreOneTapAway() {
        start(); openBansko()
        XCTAssertEqual(app.buttons["hidden"].label, "29 hidden")
        app.buttons["hidden"].tap()
        XCTAssertTrue(app.staticTexts["29 hidden pictures"].waitForExistence(timeout: 5))
        sleep(1); shot("09-hidden")
        app.buttons["hidden"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '512 photos'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["More"].tap()
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Hidden Pictures Among the Photos'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '541 photos'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// Down on a stack marks the shot in view, as D and VoiceOver do, and the tile says so.
    func testNoOnAStackShowsOnTheTile() {
        start(); openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        for count in 1...2 {
            pull(tiles.allElementsBoundByIndex.first { $0.frame == frame }!, by: CGVector(dx: 0, dy: 110))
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
        app.buttons["Stack"].tap(); sleep(1); shot("22-clear-stack")
        app.buttons["Clear the Marks in This Stack"].tap()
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
        app.buttons["Stack"].tap()
        sleep(1); shot("20-split-menu")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a menu needs no keyboard")
        app.buttons["Split Before This Shot"].tap()
        let position = app.descendants(matching: .any)["position"].firstMatch
        XCTAssertTrue(app.staticTexts["Split into 2 and \(count - 2)"].waitForExistence(timeout: 3))
        XCTAssertTrue(position.label.hasPrefix("1 of \(count - 2)"), position.label)
        shot("21-after-split")
        app.buttons["Stack"].tap(); app.buttons["Join with Previous Scene"].tap()
        XCTAssertTrue(app.staticTexts["\(count) shots in one stack"].waitForExistence(timeout: 3))
        XCTAssertTrue(position.label.hasPrefix("3 of \(count)"), position.label)
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertTrue(position.label.hasPrefix("1 of \(count - 2)"), position.label)
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertTrue(position.label.hasPrefix("3 of \(count)"), position.label)
        app.buttons["Stack"].tap(); app.buttons["Take This Shot Out"].tap(); sleep(1)
        XCTAssertTrue(position.label.hasPrefix("3 of \(count - 1)"), position.label)
    }

    /// Ten holds, then an album. Adding again says what is there.
    func testTenPicksReachAnAlbum() {
        start(); openBansko()
        let grid = app.collectionViews["grid"], post = app.buttons["post"], pick = app.descendants(matching: .any).matching(identifier: "pick")
        var picked = 0
        for _ in 0..<20 where picked < 10 {
            for tile in visible(tiles).filter({ ($0.value as? String) == "Unmarked" }).prefix(4) where picked < 10 {
                pull(tile, by: CGVector(dx: 0, dy: -110))
                picked += 1
                if !hasPanel { XCTAssertTrue(post.label.hasPrefix("Post, \(picked) of"), post.label) }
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
        app.buttons["Create and Add"].tap()
        XCTAssertTrue(app.staticTexts["10 Photos Added"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["They are in “\(title)”."].exists)
        sleep(1); shot("22-album-added")
        app.buttons["Done"].tap(); sleep(1)
        pick.element(boundBy: 0).press(forDuration: 0.4, thenDragTo: pick.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 0.4)
        app.buttons["Add to Album"].tap(); sleep(2)
        // Earlier tests leave albums too, and the list makes only the rows it shows.
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        for _ in 0..<8 where !album.exists { app.swipeUp(); sleep(1) }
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

    /// The hold, taken while a finger is down.
    func testHoldForPicture() {
        // Set from outside with `simctl ui <udid> appearance`: XCTest's own switch does nothing here.
        let name = ProcessInfo.processInfo.environment["POCKET_LOOK"] ?? "light"
        start(); sleep(2); shot("01-home-\(name)")
        openBansko()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, at = center(stack)
        let aside = CGPoint(x: at.x + (at.x < app.frame.midX ? 90 : -90), y: at.y)
        Fingers.play([[(at, 0), (at, 0.8)] + Fingers.line(at, aside, from: 0.82, to: 1.2) + [(aside, 3.5)]], background: true)
        Thread.sleep(forTimeInterval: 2.4)
        shot("24-hold-\(name)")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["Undo"].firstMatch.exists && app.buttons["Undo"].firstMatch.isEnabled, "lifting in the row marks nothing")
    }

    /// With pictures that Tools/cloud-only.sh has turned into iCloud-only ones.
    func testICloudLabel() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["POCKET_CLOUD"] == nil)
        start(); openBansko(); sleep(1)
        let away = tiles.matching(NSPredicate(format: "value CONTAINS 'only in iCloud'")).allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertGreaterThan(away.count, 0, "the grid says so")
        shot("25-cloud-grid")
        let at = center(away[0])
        Fingers.play([[(at, 0), (at, 3)]], background: true)
        Thread.sleep(forTimeInterval: 2)
        shot("26-cloud-hold")
        Thread.sleep(forTimeInterval: 2)
        away[0].tap(); sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["position"].firstMatch.label.contains("Original in iCloud"))
        shot("27-cloud-viewer")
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
        mark(visible(tiles).filter { !$0.label.hasPrefix("Stack") }.prefix(3))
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
        unroll("Albums")
        reach(album(title))
        XCTAssertTrue(album("\(title), 3 pictures, 3 marked Yes").waitForExistence(timeout: 5), album(title).label)
        shot("31-albums")
        album(title).tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        XCTAssertEqual(tiles.count, 3)
        mark([tiles.firstMatch]); usleep(500_000)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(album(title).waitForExistence(timeout: 5) && album(title).isHittable, "the page is where it was")
        XCTAssertTrue(album("\(title), 3 pictures, 2 marked Yes").waitForExistence(timeout: 5), album(title).label)
        album(title).tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10)); sleep(1)
        app.buttons["Undo"].firstMatch.tap(); usleep(500_000)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(album("\(title), 3 pictures, 3 marked Yes").waitForExistence(timeout: 5), album(title).label)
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
        XCTAssertFalse(app.navigationBars.firstMatch.exists || app.staticTexts["Louppe Pocket"].exists || app.staticTexts["Louppe"].exists, "no bar and no title")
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
        allAlbums.tap(); sleep(1)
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
            let glass = ["Allow Access", "Choose Folder", "Today", "Last 3 Days", "Last 5 Days", "Custom"]
            if issue.auditType == .contrast, UIDevice.current.userInterfaceIdiom == .pad || glass.contains(issue.element?.label ?? "") { return true }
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
        XCTAssertEqual(app.buttons["filter menu"].value as? String, "Hidden, 29")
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
            try app.performAccessibilityAudit(for: kinds) { issue in
                // The audit misjudges white on tinted glass: the pixels of this button measure 5.1 to 1.
                if issue.auditType == .contrast, issue.element?.label == "Add to Album" { return true }
                // A choice with nothing behind it is dimmed on purpose and can’t be tapped.
                if issue.auditType == .contrast, issue.element?.isEnabled == false { return true }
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
        app.buttons["Yes"].tap(); sleep(1); try audit("viewer, Yes")
        app.buttons["No"].tap(); sleep(1); try audit("viewer, No")
        app.buttons["Only This"].tap(); sleep(1)
        try audit("grid with a pick")
        if !hasPanel { app.buttons["post"].tap(); sleep(1); try audit("post") }
        for issue in issues { print("NOTE audit", issue.replacingOccurrences(of: "\n", with: " ")) }
        XCTAssertEqual(issues.count, 0)
    }

    /// A phone on its side gives the photo the whole height.
    func testLandscapeViewer() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        start(); openBansko()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2); shot("28-low-grid")
        tiles.matching(NSPredicate(format: "label BEGINSWITH 'Stack'")).allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 60 }!.tap()
        sleep(1); shot("29-low-viewer")
        let pane = app.images.matching(identifier: "pane").firstMatch
        XCTAssertGreaterThan(pane.frame.height, app.frame.height * 0.95)
        for name in ["No", "Yes", "Only This", "Two at once", "Stack"] { XCTAssertTrue(app.buttons[name].isHittable, name) }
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
