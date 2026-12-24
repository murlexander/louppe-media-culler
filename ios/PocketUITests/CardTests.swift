import XCTest

/// Chooses and imports from a folder that comes and goes as a card would. Tools/make-card.swift
/// makes one; POCKET_CARD_FOLDER says where it is.
@MainActor final class CardFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private var card = URL(fileURLWithPath: "/")
    private var away: URL { card.appendingPathExtension("away") }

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
        if card.path != "/" { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
    }

    private func start(_ store: String = UUID().uuidString, _ more: [String: String] = [:]) {
        app.launchEnvironment = more.merging(["POCKET_STORE": store, "POCKET_CARD": card.path]) { $1 }
        app.launch()
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func pull() throws { try FileManager.default.moveItem(at: card, to: away) }
    private func plugIn() throws { try FileManager.default.moveItem(at: away, to: card) }

    private var row: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch }
    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private var grid: XCUIElement { app.collectionViews["grid"] }
    private var isPad: Bool { app.windows.firstMatch.frame.width > 700 }
    private func text(_ part: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    private func button(_ start: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }

    private func openCard() {
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(text("scenes").waitForExistence(timeout: 60), "grouping finishes")
    }

    private func mark(_ count: Int) {
        let frames = tiles.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > 170 && $0.frame.maxY < app.frame.maxY - 130 }.prefix(count).map(\.frame)
        XCTAssertEqual(frames.count, count)
        for frame in frames { tapCircle(frame) }
    }

    private func tapCircle(_ frame: CGRect) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }

    private func openImport() {
        if !isPad { app.buttons["post"].tap() }
        app.buttons.matching(NSPredicate(format: "label == 'Import'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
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
        sleep(1); shot("03-home-card")
        openCard()
        sleep(1); shot("05-grid")
        mark(3)
        tiles.element(boundBy: 0).tap(); sleep(2)
        shot("06-viewer")
        app.buttons["Back to grid"].tap(); sleep(1)
        openImport()
        sleep(1); shot("08-import")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "3 Imported")
        sleep(1); shot("10-done")
        app.buttons["Done"].tap(); sleep(1)
        if !isPad { button("Close").tap(); sleep(1) }
        XCTAssertGreaterThanOrEqual(tiles.matching(NSPredicate(format: "value CONTAINS 'in Photos'")).count, 3)
        shot("11-imported-tiles")
        app.terminate()
        app.launch(); openCard()
        XCTAssertGreaterThanOrEqual(tiles.matching(NSPredicate(format: "value CONTAINS 'in Photos'")).count, 3, "known after a restart")
    }

    func test2PulledWhileBrowsingAndBack() throws {
        start(); openCard(); mark(2)
        try pull()
        XCTAssertTrue(text("Disconnected. Your marks are kept").waitForExistence(timeout: 10))
        sleep(1); shot("07-disconnected")
        XCTAssertEqual(tiles.matching(NSPredicate(format: "value BEGINSWITH 'Yes' OR value CONTAINS 'marked Yes'")).count, 2)
        openImport()
        XCTAssertFalse(app.buttons["import"].isEnabled)
        shot("12-import-disconnected")
        try plugIn()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 20), "the open sheet goes on when it is back")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
    }

    func test3PulledWhileImporting() throws {
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "150"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        let arrived = app.staticTexts["arrived"]
        XCTAssertTrue(arrived.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 of 5"].waitForExistence(timeout: 30))
        shot("09-importing")
        try pull()
        XCTAssertEqual(ending, "X-T50 Was Disconnected")
        let details = app.staticTexts["ending details"].label
        XCTAssertTrue(details.contains("of 5 are in your library"), details)
        sleep(1); shot("13-pulled")
        try plugIn()
        let more = button("Continue with")
        XCTAssertTrue(more.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        more.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'Imported' AND identifier == 'ending'")).firstMatch.waitForExistence(timeout: 60))
    }

    func test4StopAndRestart() throws {
        let store = UUID().uuidString
        start(store, ["POCKET_CARD_SLOW": "150"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(app.staticTexts["1 of 5"].waitForExistence(timeout: 30))
        app.buttons["Stop"].tap()
        XCTAssertEqual(ending, "Import Stopped")
        sleep(1); shot("14-stopped")
        button("Continue with").tap()
        // Three or four are left, depending on how far the second one was at the tap.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label IN {'1 of 3', '1 of 4'}")).firstMatch.waitForExistence(timeout: 30))
        // Killed in the middle.
        app.terminate()
        app.launchEnvironment["POCKET_CARD_SLOW"] = "0"
        app.launch()
        XCTAssertTrue(text("was cut short").waitForExistence(timeout: 20))
        sleep(2); shot("15-cut-short")
        openCard(); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(ending.hasSuffix("Imported"))
    }

    func test5AFileThatCannotBeRead() throws {
        // Cut off in the middle, as after a camera’s empty battery.
        let folder = card.appendingPathComponent("DCIM/100_FUJI")
        for name in ["DSCF1001.JPG", "DSCF1001.RAF"] { try Data(repeating: 7, count: 4000).write(to: folder.appendingPathComponent(name)) }
        start(); openCard()
        let broken = tiles.matching(NSPredicate(format: "value CONTAINS 'can’t be read'")).firstMatch
        XCTAssertTrue(broken.waitForExistence(timeout: 20))
        sleep(1); shot("16-unreadable")
        mark(2); tapCircle(broken.frame); openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "Partly Imported")
        sleep(1); shot("17-partly")
    }

    func test6Video() {
        start(); openCard()
        for _ in 0..<6 where !tiles.matching(NSPredicate(format: "label BEGINSWITH 'Video'")).firstMatch.exists { grid.swipeUp() }
        let video = tiles.matching(NSPredicate(format: "label BEGINSWITH 'Video'")).firstMatch
        XCTAssertTrue(video.exists)
        sleep(1); shot("18-video-tile")
        video.tap(); sleep(1)
        shot("19-video")
        button("Play").tap(); sleep(2)
        shot("20-video-playing")
        button("Close").tap()
        app.buttons["Yes"].tap()
        app.buttons["Back to grid"].tap(); sleep(1)
        openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "1 Imported")
    }

    // MARK: States

    func test7Permission() throws {
        start(UUID().uuidString, ["POCKET_CARD_ACCESS": "silent"])
        XCTAssertTrue(app.buttons["Allow Access"].waitForExistence(timeout: 20))
        sleep(1); shot("01-home-permission")
        app.buttons["Allow Access"].tap()
        XCTAssertTrue(text("did not answer").waitForExistence(timeout: 10))
        shot("21-no-answer")
        for (answer, words) in [("denied", "Allow Camera in Settings"), ("restricted", "does not allow apps")] {
            start(UUID().uuidString, ["POCKET_CARD_ACCESS": answer])
            XCTAssertTrue(text(words).waitForExistence(timeout: 20))
            sleep(1); shot("22-\(answer)")
        }
        start(UUID().uuidString, ["POCKET_CARD_ACCESS": "unknown"])
        app.buttons["Allow Access"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the card appears at once after Allow")
        try pull()
        XCTAssertTrue(text("Plug in a card reader").waitForExistence(timeout: 10))
        XCTAssertFalse(row.exists)
        sleep(1); shot("02-home-nothing")
        try plugIn()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "without a restart")
    }

    func test8LockedEmptyAndListing() throws {
        start(UUID().uuidString, ["POCKET_CARD_LOCKED": "1"])
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 10))
        sleep(1); shot("23-locked")
        app.terminate()
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "600"])
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(text("so far").exists, "tiles before the list is complete")
        shot("04-listing")
        app.terminate()
        try FileManager.default.removeItem(at: card.appendingPathComponent("DCIM"))
        start()
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(text("holds none").waitForExistence(timeout: 10))
        sleep(1); shot("24-empty")
    }

    func test9TheOtherFileFollows() {
        start(); openCard(); mark(2); openImport()
        button("JPEG only").tap()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
        app.buttons["Done"].tap(); sleep(1)
        if !isPad { button("Close").tap(); sleep(1) }
        // Nothing is left in the tray, so the way back is the menu.
        app.buttons["Show"].tap()
        app.buttons.matching(NSPredicate(format: "label == 'Import'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["import"].isEnabled, "every photo is there")
        button("RAW and JPEG").tap()
        let rest = app.switches["rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 5))
        rest.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        sleep(1); shot("25-other-file")
        app.buttons["import"].tap()
        XCTAssertTrue(ending.hasSuffix("Imported"))
    }
}
