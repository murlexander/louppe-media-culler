import XCTest

/// Chooses and imports from a folder that comes and goes as a card would. Tools/make-card.swift
/// makes one; POCKET_CARD_FOLDER says where it is.
@MainActor final class CardFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private var card = URL(fileURLWithPath: "/")
    private var away: URL { card.appendingPathExtension("away") }
    /// Every file of the card with its size and date, as it was before the app saw it.
    private var untouched: [String: String]?

    override func setUp() async throws {
        continueAfterFailure = false
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        // A copy of its own under the name the app will show, so that the test may pull it out.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        card = home.appendingPathComponent("X-T50")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: folder), to: card)
    }

    override func tearDown() async throws {
        app.terminate()
        guard card.path != "/" else { return }
        // A failed check that ends the test here leaves the whole run hanging.
        continueAfterFailure = true
        if let untouched {
            let now = try contents(FileManager.default.fileExists(atPath: card.path) ? card : away)
            XCTAssertEqual(now.filter { untouched[$0.key] != $0.value }, [:], "new or changed on the card")
            XCTAssertEqual(untouched.keys.filter { now[$0] == nil }, [], "gone from the card")
        }
        try? FileManager.default.removeItem(at: card.deletingLastPathComponent())
    }

    private func contents(_ folder: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let facts = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path)
            guard facts[.type] as? FileAttributeType == .typeRegular else { continue }
            found[path] = "\(facts[.size] ?? "") bytes, \((facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        return found
    }

    private func start(_ store: String = UUID().uuidString, _ more: [String: String] = [:]) {
        if untouched == nil { untouched = try? contents(card); XCTAssertNotNil(untouched, "the card can’t be compared") }
        app.launchEnvironment = more.merging(["POCKET_STORE": store, "POCKET_CARD": card.path, "POCKET_SEPARATE": "0"]) { $1 }
        app.launch()
    }

    private func pull() throws { try FileManager.default.moveItem(at: card, to: away) }
    private func plugIn() throws { try FileManager.default.moveItem(at: away, to: card) }

    private var row: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch }
    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private var hasPanel: Bool { app.windows.firstMatch.frame.width >= 960 }
    private func text(_ part: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    private func button(_ start: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }

    private func openCard() {
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos( and 1 video)?'")).firstMatch.waitForExistence(timeout: 60), "the list is complete")
    }

    private func mark(_ count: Int, after skipped: Int = 0) {
        // A tap while the grid still slides in is lost.
        sleep(1)
        let frames = app.tilesInView().dropFirst(skipped).prefix(count).map(\.frame)
        XCTAssertEqual(frames.count, count)
        for frame in frames { tapCircle(frame) }
    }

    private func tapCircle(_ frame: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }

    private func tapPhoto(_ frame: CGRect) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap() }

    /// Straight from the grid, or by way of the list of picks.
    private func openImport(byList: Bool = false) {
        if byList, !hasPanel {
            app.buttons["post"].tap(); XCTAssertTrue(app.collectionViews["picks"].waitForExistence(timeout: 5)); sleep(1)
            // On an iPad the list lies over the grid, and the button of the grid is still there behind it.
            let inReach = app.buttons.matching(identifier: "import picks").allElementsBoundByIndex.first { $0.isHittable }
            XCTAssertNotNil(inReach, "the list has a way to the import"); inReach?.tap()
        } else {
            app.buttons["import picks"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
    }

    /// The count of an import that has brought its first photo. One question, so the count can’t leave between two.
    private var underway: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'arrived' AND NOT label BEGINSWITH '0 '")).firstMatch
    }

    private var ending: String {
        let title = app.staticTexts["ending"]
        XCTAssertTrue(title.waitForExistence(timeout: 60))
        return title.label
    }

    // MARK: The flow

    func test1ChooseAndImport() {
        let store = UUID().uuidString
        start(store)
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertTrue(text("and 1 video").waitForExistence(timeout: 20) || row.label.contains("and 1 video"), row.label)
        shot("03-home-card")
        openCard()
        shot("05-grid")
        mark(3)
        tapPhoto(app.tilesInView()[0].frame); sleep(2)
        shot("06-viewer")
        app.leaveViewer(); sleep(1)
        shot("05-grid-picks")
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 3")
        openImport()
        shot("08-import")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "3 Imported")
        shot("10-done")
        app.buttons["Done"].tap(); sleep(1)
        XCTAssertGreaterThanOrEqual(tiles.matching(NSPredicate(format: "value CONTAINS 'in Photos'")).count, 3)
        shot("11-imported-tiles")
        // Nothing is left to import, and what was imported can go into an album.
        XCTAssertFalse(app.buttons["import picks"].exists)
        app.buttons["imported picks"].firstMatch.tap()
        XCTAssertTrue(app.textFields["album name"].waitForExistence(timeout: 5))
        sleep(1); shot("11-album")
        button("Cancel").tap(); sleep(1)
        app.terminate()
        app.launch(); openCard()
        XCTAssertGreaterThanOrEqual(tiles.matching(NSPredicate(format: "value CONTAINS 'in Photos'")).count, 3, "known after a restart")
        app.terminate()

        // The library has lost them, and nothing is imported twice unasked.
        start(store, ["POCKET_FORGET": "1"]); openCard()
        app.buttons["import picks"].firstMatch.tap()
        let again = app.switches["again"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["import"].exists, "nothing is imported twice unasked")
        shot("32-again-off")
        // On iOS 26 the note under the switch belongs to it. The sheet still slides in.
        sleep(1)
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["import"].isEnabled)
        shot("33-again-on")
    }

    func test2PulledWhileBrowsingAndBack() throws {
        start(); openCard(); mark(2)
        // The viewer says that the card is gone, and no longer when it is back.
        tapPhoto(app.tilesInView()[0].frame)
        XCTAssertTrue(app.place.waitForExistence(timeout: 10))
        let isGone = NSPredicate(format: "label CONTAINS 'Disconnected'"), here = app.descendants(matching: .any).matching(identifier: "position").matching(isGone).firstMatch
        XCTAssertFalse(here.exists)
        try pull()
        XCTAssertTrue(here.waitForExistence(timeout: 10))
        shot("40-viewer-disconnected")
        try plugIn()
        XCTAssertTrue(here.waitForNonExistence(timeout: 20))
        app.leaveViewer()
        try pull()
        XCTAssertTrue(text("Disconnected. Your marks are kept").waitForExistence(timeout: 10))
        shot("07-disconnected")
        XCTAssertEqual(tiles.matching(NSPredicate(format: "value BEGINSWITH 'Yes' OR value CONTAINS 'marked Yes'")).count, 2)
        openImport(byList: true)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        XCTAssertTrue(text("X-T50 is disconnected. Your marks are kept").exists)
        shot("12-import-disconnected")
        try plugIn()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 20), "the open sheet goes on when it is back")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
        app.buttons["Done"].tap(); sleep(1)
        XCTAssertFalse(app.buttons["Done"].exists || app.collectionViews["picks"].exists, "the empty list of picks closes with the import")
    }

    func test3PulledWhileImporting() throws {
        // Slow enough that the photos left take longer than a look at the screen does on a busy Mac.
        start(UUID().uuidString, ["POCKET_CARD_SLOW_COPY": "4000"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(underway.waitForExistence(timeout: 60), "pulled in the middle")
        shot("09-importing")
        try pull()
        XCTAssertEqual(ending, "X-T50 Was Disconnected")
        let details = app.staticTexts["ending details"].label
        XCTAssertTrue(details.contains(details.hasPrefix("1 of") ? "of 5 is in your library" : "of 5 are in your library"), details)
        shot("13-pulled")
        try plugIn()
        let more = button("Continue with")
        XCTAssertTrue(more.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        more.tap()
        let arrived = try XCTUnwrap(details.split(separator: " ").first.flatMap { Int($0) }, details)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@ AND identifier == 'ending'", "\(5 - arrived) Imported")).firstMatch.waitForExistence(timeout: 60), "all that were left arrived")
    }

    func test4StopAndRestart() throws {
        let store = UUID().uuidString
        start(store, ["POCKET_CARD_SLOW_COPY": "1600"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(underway.waitForExistence(timeout: 30))
        app.buttons["Stop"].tap()
        XCTAssertEqual(ending, "Import Stopped")
        shot("14-stopped")
        // Pulled while he reads that, the button that goes on is off, and says why.
        try pull()
        XCTAssertTrue(text("X-T50 is disconnected. Your marks are kept").waitForExistence(timeout: 10))
        XCTAssertFalse(button("Continue with").isEnabled)
        try plugIn()
        XCTAssertTrue(button("Continue with").wait(for: \.isEnabled, toEqual: true, timeout: 60))
        button("Continue with").tap()
        // Three or four are left, depending on how far the second one was at the tap.
        let arrived = app.staticTexts["arrived"]
        XCTAssertTrue(arrived.waitForExistence(timeout: 30))
        XCTAssertTrue(arrived.label.hasSuffix("of 3") || arrived.label.hasSuffix("of 4"), arrived.label)
        // Killed in the middle.
        app.terminate()
        app.launchEnvironment["POCKET_CARD_SLOW_COPY"] = "0"
        app.launch()
        XCTAssertTrue(text("was cut short").waitForExistence(timeout: 20))
        sleep(2); shot("15-cut-short")
        openCard(); openImport()
        let left = app.buttons["import"].label
        XCTAssertTrue(["Import 1", "Import 2", "Import 3", "Import 4"].contains(left), left)
        app.buttons["import"].tap()
        XCTAssertEqual(ending, left.dropFirst("Import ".count) + " Imported", "all that were left arrived")
    }

    func test5AFileThatCannotBeRead() throws {
        // Cut off in the middle, as after a camera’s empty battery.
        let folder = card.appendingPathComponent("DCIM/100_FUJI")
        for name in ["DSCF1001.JPG", "DSCF1001.RAF"] { try Data(repeating: 7, count: 4000).write(to: folder.appendingPathComponent(name)) }
        start(); openCard()
        let broken = tiles.matching(NSPredicate(format: "value CONTAINS 'can’t be read'")).firstMatch
        // Without a date of its own it stands at the end, where the grid opens. Only a tile in view is read.
        XCTAssertTrue(broken.waitForExistence(timeout: 10)); sleep(1)
        shot("16-unreadable")
        // Two sound ones and the broken one, which may be among the first tiles the test is told of.
        let place = broken.frame
        let sound = app.tilesInView().map(\.frame).filter { $0 != place }.prefix(2)
        for frame in sound + [place] { tapCircle(frame) }
        openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "Partly Imported")
        shot("17-partly")
    }

    /// iOS does not say when the drive of a chosen folder is back, so every place that waits for it can choose again.
    func testAChosenFolderThatIsGone() throws {
        let home = card.deletingLastPathComponent(), folder = home.appendingPathComponent("Drive"), files = FileManager.default
        /// The photos up to one number, or those after it.
        func make(_ name: String, _ isKept: (Int) -> Bool) throws -> URL {
            let copy = home.appendingPathComponent(name), photos = copy.appendingPathComponent("DCIM/100_FUJI")
            try files.copyItem(at: card, to: copy)
            for file in try files.contentsOfDirectory(atPath: photos.path) where !isKept(Int(file.filter(\.isNumber).prefix(4)) ?? 0) { try files.removeItem(at: photos.appendingPathComponent(file)) }
            return copy
        }
        let first = try make("first") { $0 <= 1020 }, second = try make("second") { $0 > 1020 }, empty = try make("empty") { _ in false }
        func put(_ copy: URL) throws { try files.moveItem(at: copy, to: folder) }
        func take(_ copy: URL) throws { try files.moveItem(at: folder, to: copy) }
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_SEPARATE": "0", "POCKET_CARD": home.path + "/none", "POCKET_CHOOSE": folder.path]
        let choose = app.buttons["Choose Folder"].firstMatch, isGone = text("Disconnected. Your marks are kept")

        // Gone before it showed a photo.
        try put(empty)
        app.launch()
        XCTAssertTrue(choose.waitForExistence(timeout: 30)); choose.tap()
        XCTAssertTrue(text("Drive holds none").waitForExistence(timeout: 10))
        try take(empty)
        XCTAssertTrue(text("choose the folder again").waitForExistence(timeout: 10))
        shot("41-folder-gone-empty")
        try put(first)
        choose.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        mark(2)

        // The same folder: this grid goes on.
        try take(first)
        XCTAssertTrue(isGone.waitForExistence(timeout: 10))
        shot("42-folder-gone")
        try put(first)
        choose.tap()
        XCTAssertTrue(isGone.waitForNonExistence(timeout: 20))
        XCTAssertEqual(tiles.matching(NSPredicate(format: "value BEGINSWITH 'Yes' OR value CONTAINS 'marked Yes'")).count, 2)

        // Another one, from the import sheet: its own grid opens, without the sheet.
        try take(first)
        XCTAssertTrue(isGone.waitForExistence(timeout: 10))
        openImport()
        XCTAssertTrue(text("Plug it in and choose the folder again").exists)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        shot("43-import-folder-gone")
        try put(second)
        app.buttons.matching(identifier: "Choose Folder").allElementsBoundByIndex.last { $0.isHittable }!.tap()
        XCTAssertTrue(app.buttons["import"].waitForNonExistence(timeout: 20))
        XCTAssertTrue(isGone.waitForNonExistence(timeout: 10))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tiles.matching(NSPredicate(format: "value BEGINSWITH 'Yes' OR value CONTAINS 'marked Yes'")).count, 0)
        shot("44-other-folder")

        // And from the bar above the grid.
        try take(second)
        XCTAssertTrue(isGone.waitForExistence(timeout: 10))
        try put(first)
        choose.tap()
        XCTAssertTrue(isGone.waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 20), "the marks of the first one are kept")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drive'")).count, 1, "none that is gone stays")
    }

    /// Put away in the middle of an import, and with the album sheet open.
    func testPutAway() {
        start(UUID().uuidString, ["POCKET_CARD_SLOW_COPY": "2800"]); openCard(); mark(4); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(underway.waitForExistence(timeout: 60))
        XCUIDevice.shared.press(.home); sleep(15)
        app.activate()
        XCTAssertEqual(ending, "4 Imported")
        button("Add 4 to Album").tap()
        XCTAssertTrue(app.textFields["album name"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home); sleep(5)
        app.activate(); sleep(1)
        // An earlier run may have left an album of this name.
        let second = button("Make a Second One")
        (second.exists ? second : button("Create and Add")).tap()
        XCTAssertTrue(app.staticTexts["4 Photos Added"].waitForExistence(timeout: 20))
        app.buttons["Done"].firstMatch.tap()
    }

    // MARK: What holds an import back

    func testAListThatIsNotCompleteHoldsTheImport() {
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "600"])
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        mark(1); openImport()
        XCTAssertTrue(text("X-T50 is still being read").exists)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        shot("28-import-listing")
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 90), "it can start by itself when the list is complete")
        app.terminate()
        start(UUID().uuidString, ["POCKET_CARD_CUT": "60"]); openCard()
        shot("29-cut-short-grid")
        mark(2)
        openImport()
        XCTAssertTrue(text("It closed the connection").exists)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        shot("30-import-cut-short")
        app.buttons["read again"].tap()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertFalse(app.buttons["read again"].exists)
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
    }

    func test9TheOtherFileFollows() {
        start(); openCard(); mark(2); openImport()
        app.buttons["JPEG"].tap()
        XCTAssertTrue(app.buttons["JPEG"].isSelected)
        XCTAssertTrue(app.staticTexts["parts note"].label.contains("The RAW stays on"))
        shot("25-jpeg-only")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
        XCTAssertTrue(app.staticTexts["left on card"].label.contains("The RAW stays on"))
        app.buttons["Done"].tap(); sleep(1)
        // No Import button is left beside the picks, so the way back is the menu.
        XCTAssertFalse(app.buttons["import picks"].exists)
        app.buttons["More"].tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label == 'Import'")).firstMatch.tap()
        XCTAssertTrue(text("Every photo marked Yes is in your library").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["import"].exists, "every photo is there")
        shot("26-nothing-left")
        app.buttons["RAW + JPEG"].tap()
        let rest = app.switches["rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 5))
        // The sheet grows for the switch, and a tap at its old place is lost.
        sleep(1)
        rest.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(rest.value as? String, "1")
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["import"].isEnabled)
        shot("27-other-file")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
    }
}
