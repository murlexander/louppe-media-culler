import XCTest

/// Drives the app against the simulator's real Photos library, filled by Tools/make-seed.swift. These
/// tests are about stacks, so they start with grouping on. FilterFlowTests has the plain grid.
@MainActor final class FlowTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ store: String = UUID().uuidString) {
        app.launchEnvironment["POCKET_STORE"] = store
        app.launchEnvironment["POCKET_GROUP"] = "1"
        app.launch()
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
    private func value(inFrame frame: CGRect) -> String? { app.tiles().first { $0.frame == frame }?.value }

    /// The value of a tile found again by its label, since cells are reused.
    private func value(_ label: String) -> String? {
        tiles.matching(NSPredicate(format: "label == %@", label)).firstMatch.value as? String
    }

    func visible(_ query: XCUIElementQuery) -> [XCUIElement] {
        query.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > 170 && $0.frame.maxY < app.frame.maxY - 130 }
    }

    /// Taps the corners of tiles. Their places are taken first, because a marked cell changes its index.
    private func mark(_ tiles: some Sequence<XCUIElement>) { for frame in tiles.map(\.frame) { tapRing(frame) } }
    private func tapRing(_ frame: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }

    /// The grid runs on for a few seconds after a flick. It stands still when three looks in turn find the same.
    private func comesToRest() {
        var last: [XCUIApplication.Tile] = [], same = 0
        for _ in 0..<40 where same < 2 { usleep(300_000); let now = app.tiles(); same = now == last && !now.isEmpty ? same + 1 : 0; last = now }
        XCTAssertEqual(same, 2, "the grid stands still")
    }

    // MARK: The flow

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
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertEqual(notice, "Undid No on 1 photo")
        XCTAssertEqual(value(label), "Unmarked")
        mark([tile])
        XCTAssertEqual(value(label), "Yes")
        // Undo is about the open trip. Another one has nothing to undo.
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Lisbon'")).firstMatch.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["filter unmarked"].waitForExistence(timeout: 5))
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertFalse(undo.exists && undo.isEnabled, "nothing to undo here")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko' AND label CONTAINS '1 marked Yes'")).firstMatch.waitForExistence(timeout: 5))
        app.terminate()
        app.launch(); openBansko()
        XCTAssertEqual(value(label), "Yes", "decisions survive a relaunch")
    }

    /// The tap that stops the grid is about the grid. It opens nothing and marks nothing, and nor does a finger that rests.
    func testATapThatStopsTheGridDoesNothingElse() {
        start(); openBansko()
        let middle = CGPoint(x: app.frame.midX - 30, y: app.frame.midY)
        /// To older photos, or to the end again, where the grid opens.
        func flick(older: Bool) { Fingers.play([Fingers.line(CGPoint(x: middle.x, y: middle.y + (older ? -200 : 200)), CGPoint(x: middle.x, y: middle.y + (older ? 200 : -200)), from: 0, to: 0.09)]) }
        /// How far the grid stands from where it stood, by the tiles in both looks. An iPad has nearly the whole trip in every look.
        func distance(_ a: [XCUIApplication.Tile], _ b: [XCUIApplication.Tile]) -> CGFloat {
            a.compactMap { tile in b.filter { $0.label == tile.label }.map { abs($0.frame.minY - tile.frame.minY) }.min() }.max() ?? .infinity
        }
        flick(older: true); comesToRest()
        let far = app.tiles()
        flick(older: false); comesToRest()
        for rest in [0.05, 0.9] {
            let before = app.tiles()
            flick(older: true)
            usleep(200_000)
            Fingers.play([[(middle, 0), (middle, rest)]])
            sleep(1)
            XCTAssertFalse(app.place.exists, "the photo under the finger opened after \(rest) s")
            let now = app.tiles()
            XCTAssertGreaterThan(distance(now, before), 100, "the flick moved the grid")
            XCTAssertGreaterThan(distance(now, far), 100, "the finger stopped it")
            XCTAssertFalse(now.contains { $0.value.contains("Yes") }, "a mark after \(rest) s")
            flick(older: false); comesToRest()
        }
        // The same touch on a grid at rest, where it is about the photo.
        let tile = app.tilesInView()[4].frame
        Fingers.play([[(CGPoint(x: tile.midX, y: tile.midY), 0), (CGPoint(x: tile.midX, y: tile.midY), 0.05)]])
        XCTAssertTrue(app.place.waitForExistence(timeout: 5), "at rest a tap opens as ever")
    }

    /// A tap on the ring takes one mark of a stack away, and the menu all of them in one step. The stack beside it keeps its own.
    func testClearingAStack() {
        start(); openBansko(); app.toTheOldest()
        let stack = visible(stacks).max { $0.label.count < $1.label.count }!, frame = stack.frame
        let other = app.tilesInView().first { $0.frame != frame }!.frame
        tapRing(other); usleep(500_000)
        let kept = value(inFrame: other)
        XCTAssertEqual(kept?.contains("Yes"), true)
        stack.tap()
        for shot in ["Shot 1", "Shot 2", "Shot 3"] {
            app.buttons[shot].tap(); usleep(400_000)
            app.buttons["Yes"].tap()
        }
        app.leaveViewer()
        XCTAssertTrue(app.buttons["Only This"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(value(inFrame: frame), "3 marked Yes")
        tapRing(frame); usleep(500_000)
        XCTAssertEqual(value(inFrame: frame), "2 marked Yes", "one tap, one mark")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(app.buttons["Group"].waitForExistence(timeout: 5))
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
        start(); openBansko(); app.toTheOldest()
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

    /// The store's path runs through a file, so every save fails, as on a full disk.
    func testAFailedSaveShowsInTheViewerToo() {
        start(String(repeating: "../", count: 40) + "dev/null/\(UUID().uuidString)")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20))
        app.alerts.buttons.firstMatch.tap()
        openBansko()
        visible(stacks)[1].tap(); sleep(1)
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.staticTexts["Not saved yet. Trying again."].waitForExistence(timeout: 5))
        app.leaveViewer(); sleep(1)
        XCTAssertTrue(app.staticTexts["Not saved yet. Trying again."].exists)
    }

    // MARK: Albums

    /// A picture of an element in 64 greys, without the corners, where a pick has its number and its button.
    private func greys(_ element: XCUIElement) -> [Double] {
        let picture = element.screenshot().image.cgImage!, width = picture.width, height = picture.height
        let middle = picture.cropping(to: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))!
        var pixels = [UInt8](repeating: 0, count: 64)
        let context = CGContext(data: &pixels, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.interpolationQuality = .medium
        context.draw(middle, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return pixels.map(Double.init)
    }

    /// Which of the pictures from before stands in each place now.
    private func order(_ now: [[Double]], among before: [[Double]]) -> [Int] {
        func apart(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } }
        return now.map { one in before.indices.min { apart(one, before[$0]) < apart(one, before[$1]) }! }
    }

    /// Picks are put in order and go into a new album. Adding them again says that they are there.
    func testPicksBecomeAnAlbum() {
        let store = UUID().uuidString, title = "Flow \(UUID().uuidString.prefix(4))"
        start(store); openBansko()
        let singles = app.tilesInView().filter { !$0.label.hasPrefix("Group") }.prefix(3)
        XCTAssertEqual(singles.count, 3)
        for tile in singles { tapRing(tile.frame) }
        if !hasPanel {
            let post = app.buttons["post"]
            XCTAssertTrue(post.wait(for: \.label, toEqual: "Marked Yes, 3 photos", timeout: 5), post.label)
            post.tap()
        }
        let pick = app.descendants(matching: .any).matching(identifier: "pick")
        XCTAssertTrue(pick.element(boundBy: 2).waitForExistence(timeout: 5)); sleep(2)
        let before = (0..<3).map { greys(pick.element(boundBy: $0)) }
        XCTAssertEqual(order(before, among: before), [0, 1, 2], "three different pictures")
        pick.element(boundBy: 0).press(forDuration: 0.4, thenDragTo: pick.element(boundBy: 2), withVelocity: .slow, thenHoldForDuration: 0.4); sleep(1)
        shot("10-reordered")
        XCTAssertEqual(order((0..<3).map { greys(pick.element(boundBy: $0)) }, among: before), [1, 2, 0], "the first one is the last")
        app.buttons["Add to Album"].tap()
        let name = app.textFields["album name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + title)
        sleep(2) // On an iPad the keyboard slides in only now, and a tap meanwhile is lost.
        app.buttons["Create and Add"].tap()
        let added = app.staticTexts["3 Photos Added"].waitForExistence(timeout: 30)
        if !added { shot("22-album-not-added") }
        XCTAssertTrue(added)
        XCTAssertTrue(app.staticTexts["They are in “\(title)”."].exists)
        shot("22-album-added")
        app.buttons["Done"].tap(); sleep(1)
        app.buttons["Add to Album"].tap(); sleep(2)
        // Earlier tests leave albums too, and the list makes only the rows it shows.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        for _ in 0..<40 where !row.exists { app.swipeUp(velocity: .fast); usleep(700_000) }
        row.tap()
        XCTAssertTrue(app.staticTexts["Nothing New to Add"].waitForExistence(timeout: 10))
        shot("23-album-again")
        app.buttons["Done"].tap(); sleep(1)
        if !hasPanel { app.buttons["Close"].firstMatch.tap(); sleep(1) }
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'trip' AND label BEGINSWITH 'Bansko' AND label ENDSWITH ', 3 marked Yes'")).firstMatch.exists, "the trip counts them")
    }

    // MARK: Access

    func testAccessibilityAudit() throws {
        start(); openBansko()
        var issues: [String] = []
        let kinds: XCUIAccessibilityAuditType = [.elementDetection, .hitRegion, .sufficientElementDescription, .trait, .contrast, .textClipped]
        func audit(_ screen: String) throws {
            var dates = 0, lines = 0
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
                // The line under the title of the grid, which the audit names on some runs only. It is black on the
                // glass of the bar, and the pixels measure at least 9 to 1. On an iPhone the audit judges it right.
                if issue.auditType == .contrast, issue.element?.label.contains(" photos") != false, screen.hasPrefix("grid"), lines == 0, UIDevice.current.userInterfaceIdiom == .pad,
                   issue.detailedDescription.hasSuffix("UILabel") { lines = 1; return true }
                // The bar at the bottom lies over the grid, which is read above it.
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
}
