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

    /// Straight from the grid, or by way of the list of picks.
    private func openImport(byList: Bool = false) {
        if byList, !hasPanel { app.buttons["post"].tap() }
        app.buttons["import picks"].firstMatch.tap()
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
        sleep(1); shot("03-home-card")
        openCard()
        sleep(1); shot("05-grid")
        mark(3)
        tiles.element(boundBy: 0).tap(); sleep(2)
        shot("06-viewer")
        app.leaveViewer(); sleep(1)
        sleep(1); shot("05-grid-picks")
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 3")
        openImport()
        sleep(1); shot("08-import")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "3 Imported")
        sleep(1); shot("10-done")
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
    }

    func test2PulledWhileBrowsingAndBack() throws {
        start(); openCard(); mark(2)
        try pull()
        XCTAssertTrue(text("Disconnected. Your marks are kept").waitForExistence(timeout: 10))
        sleep(1); shot("07-disconnected")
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
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "1000"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(underway.waitForExistence(timeout: 60), "pulled in the middle")
        shot("09-importing")
        try pull()
        XCTAssertEqual(ending, "X-T50 Was Disconnected")
        let details = app.staticTexts["ending details"].label
        XCTAssertTrue(details.contains(details.hasPrefix("1 of") ? "of 5 is in your library" : "of 5 are in your library"), details)
        sleep(1); shot("13-pulled")
        try plugIn()
        let more = button("Continue with")
        XCTAssertTrue(more.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        more.tap()
        let arrived = try XCTUnwrap(details.split(separator: " ").first.flatMap { Int($0) }, details)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@ AND identifier == 'ending'", "\(5 - arrived) Imported")).firstMatch.waitForExistence(timeout: 60), "all that were left arrived")
    }

    func test4StopAndRestart() throws {
        let store = UUID().uuidString
        start(store, ["POCKET_CARD_SLOW": "400"]); openCard(); mark(5); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(underway.waitForExistence(timeout: 30))
        app.buttons["Stop"].tap()
        XCTAssertEqual(ending, "Import Stopped")
        sleep(1); shot("14-stopped")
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
        app.launchEnvironment["POCKET_CARD_SLOW"] = "0"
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
        // Without a date of its own it stands at the end, and only a tile in view is read.
        for _ in 0..<6 where !broken.waitForExistence(timeout: 2) { grid.swipeUp() }
        XCTAssertTrue(broken.exists)
        grid.swipeUp(); sleep(1)
        sleep(1); shot("16-unreadable")
        // Two sound ones and the broken one, which may be among the first tiles the test is told of.
        let place = broken.frame
        let sound = app.tilesInView().map(\.frame).filter { $0 != place }.prefix(2)
        for frame in sound + [place] { tapCircle(frame) }
        openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "Partly Imported")
        sleep(1); shot("17-partly")
    }

    func test6Video() {
        start(); openCard()
        for _ in 0..<6 where !tiles.matching(NSPredicate(format: "label BEGINSWITH 'Video'")).firstMatch.exists { grid.swipeUp() }
        let video = tiles.matching(NSPredicate(format: "label BEGINSWITH 'Video'")).firstMatch
        XCTAssertTrue(video.exists)
        // On a small phone it comes into view under the edge that belongs to the system.
        if video.frame.maxY > app.windows.firstMatch.frame.maxY - 60 { grid.swipeUp() }
        sleep(1); shot("18-video-tile")
        video.tap(); sleep(1)
        shot("19-video")
        button("Play").tap(); sleep(2)
        shot("20-video-playing")
        button("Close").tap()
        app.buttons["Yes"].tap()
        app.leaveViewer(); sleep(1)
        openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "1 Imported")
    }

    // MARK: States

    func test7Permission() throws {
        start(UUID().uuidString, ["POCKET_CARD_ACCESS": "silent"])
        XCTAssertTrue(app.buttons["Allow Cameras and Cards"].waitForExistence(timeout: 20))
        sleep(1); shot("01-home-permission")
        app.buttons["Allow Cameras and Cards"].tap()
        XCTAssertTrue(text("did not answer").waitForExistence(timeout: 10))
        shot("21-no-answer")
        for (answer, words) in [("denied", "Camera access is off in Settings"), ("restricted", "does not allow apps")] {
            start(UUID().uuidString, ["POCKET_CARD_ACCESS": answer])
            XCTAssertTrue(text(words).waitForExistence(timeout: 20))
            sleep(1); shot("22-\(answer)")
        }
        start(UUID().uuidString, ["POCKET_CARD_ACCESS": "unknown"])
        app.buttons["Allow Cameras and Cards"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the card appears at once after Allow")
        try pull()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Choose Folder"].exists)
        sleep(1); shot("02-home-nothing")
        try plugIn()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "without a restart")
    }

    /// The one place that explains cables and settings. It says nothing until it is opened.
    func test7HelpForACamera() throws {
        start(UUID().uuidString, ["POCKET_CARD_ACCESS": "allowed"])
        let help = app.buttons["Camera Not Showing"]
        XCTAssertTrue(help.waitForExistence(timeout: 20))
        sleep(1); shot("03-home-help")
        help.tap()
        XCTAssertTrue(app.navigationBars["Camera Not Showing"].waitForExistence(timeout: 10))
        sleep(1); shot("04-help")
        let sony = text("USB Connection Mode: Mass Storage")
        for _ in 0..<6 where !sony.exists || !sony.isHittable { app.swipeUp() }
        XCTAssertTrue(sony.isHittable)
        sleep(1); shot("05-help-end")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(help.waitForExistence(timeout: 10))
    }

    /// Every card screen once, for pictures in another appearance, text size or device. Those are set
    /// from outside with `simctl ui`, and POCKET_LOOK names the pictures.
    func test9Look() throws {
        guard let look = ProcessInfo.processInfo.environment["POCKET_LOOK"], ProcessInfo.processInfo.environment["POCKET_SHOTS"] != nil else { throw XCTSkip("No look named") }
        let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"].map { URL(fileURLWithPath: $0) }
        var notes: [String] = []
        /// The picture, what VoiceOver would meet in its order, and what the system's audit says of it.
        func picture(_ name: String) {
            sleep(1); shot("\(look)-\(name)")
            try? app.debugDescription.write(to: folder!.appendingPathComponent("\(look)-\(name).txt"), atomically: true, encoding: .utf8)
            try? app.performAccessibilityAudit(for: [.elementDetection, .hitRegion, .sufficientElementDescription, .trait, .contrast, .textClipped]) { issue in
                notes.append("\(name): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(160) ?? "")".replacingOccurrences(of: "\n", with: " "))
                return true
            }
            try? notes.joined(separator: "\n").write(to: folder!.appendingPathComponent("\(look)-audit.txt"), atomically: true, encoding: .utf8)
        }
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "200"])
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        picture("0-home-listing")
        for _ in 0..<60 where !row.label.contains("and 1 video") || row.label.contains("so far") { sleep(1) }
        XCTAssertFalse(row.label.contains("so far"), row.label)
        picture("1-home")
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        mark(3)
        picture("2-grid-picks")
        openImport()
        picture("3-import")
        app.buttons["import"].tap()
        if app.staticTexts["arrived"].waitForExistence(timeout: 5) { shot("\(look)-4-importing") }
        XCTAssertEqual(ending, "3 Imported")
        picture("5-done")
        app.buttons["Done"].tap()
        picture("6-grid-imported")
        mark(2, after: 3)
        try pull()
        XCTAssertTrue(text("Disconnected. Your marks are kept").waitForExistence(timeout: 10))
        picture("7-disconnected")
        openImport()
        picture("8-import-disconnected")
        try plugIn()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 30))
    }

    /// The viewer says that the card is gone, and no longer when it is back.
    func testPulledWhileLookingAtAPhoto() throws {
        start(); openCard()
        sleep(1); tiles.element(boundBy: 0).tap()
        XCTAssertTrue(app.place.waitForExistence(timeout: 10))
        let isGone = NSPredicate(format: "label CONTAINS 'Disconnected'"), here = app.descendants(matching: .any).matching(identifier: "position").matching(isGone).firstMatch
        XCTAssertFalse(here.exists)
        try pull()
        XCTAssertTrue(here.waitForExistence(timeout: 10))
        sleep(1); shot("40-viewer-disconnected")
        try plugIn()
        XCTAssertTrue(here.waitForNonExistence(timeout: 20))
        app.leaveViewer()
    }

    /// A camera set to another mode and plugged in again shows its photos where it said that it had none.
    func testPluggedInAgainWithPhotos() throws {
        let photos = card.appendingPathComponent("DCIM"), aside = card.deletingLastPathComponent().appendingPathComponent("aside")
        try FileManager.default.moveItem(at: photos, to: aside)
        start(); untouched = nil
        XCTAssertTrue(row.waitForExistence(timeout: 20)); row.tap()
        XCTAssertTrue(text("holds none").waitForExistence(timeout: 10))
        try pull()
        XCTAssertTrue(text("Plug X-T50 in again").waitForExistence(timeout: 10))
        try FileManager.default.moveItem(at: aside, to: away.appendingPathComponent("DCIM"))
        try plugIn()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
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
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_CARD": home.path + "/none", "POCKET_CHOOSE": folder.path]
        let choose = app.buttons["Choose Folder"].firstMatch, isGone = text("Disconnected. Your marks are kept")

        // Gone before it showed a photo.
        try put(empty)
        app.launch()
        XCTAssertTrue(choose.waitForExistence(timeout: 30)); choose.tap()
        XCTAssertTrue(text("Drive holds none").waitForExistence(timeout: 10))
        try take(empty)
        XCTAssertTrue(text("choose the folder again").waitForExistence(timeout: 10))
        sleep(1); shot("41-folder-gone-empty")
        try put(first)
        choose.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        mark(2)

        // The same folder: this grid goes on.
        try take(first)
        XCTAssertTrue(isGone.waitForExistence(timeout: 10))
        sleep(1); shot("42-folder-gone")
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
        sleep(1); shot("43-import-folder-gone")
        try put(second)
        app.buttons.matching(identifier: "Choose Folder").allElementsBoundByIndex.last { $0.isHittable }!.tap()
        XCTAssertTrue(app.buttons["import"].waitForNonExistence(timeout: 20))
        XCTAssertTrue(isGone.waitForNonExistence(timeout: 10))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertEqual(tiles.matching(NSPredicate(format: "value BEGINSWITH 'Yes' OR value CONTAINS 'marked Yes'")).count, 0)
        sleep(1); shot("44-other-folder")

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
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "700"]); openCard(); mark(4); openImport()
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

    func test8LockedEmptyAndListing() throws {
        start(UUID().uuidString, ["POCKET_CARD_LOCKED": "1"])
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 10))
        sleep(1); shot("23-locked")
        app.terminate()
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "600"])
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        shot("04-home-listing")
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(text("so far").exists, "tiles before the list is complete")
        shot("04-listing")
        app.terminate()
        try FileManager.default.removeItem(at: card.appendingPathComponent("DCIM"))
        untouched = nil
        start()
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(text("holds none").waitForExistence(timeout: 10))
        sleep(1); shot("24-empty")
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
        sleep(1); shot("28-import-listing")
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 90), "it can start by itself when the list is complete")
        app.terminate()
        start(UUID().uuidString, ["POCKET_CARD_CUT": "60"]); openCard()
        sleep(1); shot("29-cut-short-grid")
        mark(2)
        openImport()
        XCTAssertTrue(text("It closed the connection").exists)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        sleep(1); shot("30-import-cut-short")
        app.buttons["read again"].tap()
        XCTAssertTrue(app.buttons["import"].wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertFalse(app.buttons["read again"].exists)
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
    }

    func testASecondCardWaitsForTheFirst() throws {
        let second = card.deletingLastPathComponent().appendingPathComponent("Z 6")
        try FileManager.default.copyItem(at: card, to: second)
        start(UUID().uuidString, ["POCKET_CARD_SLOW": "1000", "POCKET_CARD_SECOND": second.path])
        openCard(); mark(6); openImport()
        app.buttons["import"].tap()
        XCTAssertTrue(app.staticTexts["arrived"].waitForExistence(timeout: 30))
        app.buttons["Close"].firstMatch.tap(); sleep(1)
        app.navigationBars.buttons.firstMatch.tap()
        let other = button("Z 6")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        openImport()
        XCTAssertTrue(text("Photos from X-T50 are being imported").exists)
        XCTAssertFalse(app.buttons["import"].isEnabled)
        shot("31-import-busy")
        XCTAssertTrue(app.buttons["import"].wait(for: \.exists, toEqual: false, timeout: 60) || app.buttons["import"].isEnabled, "it can follow")
    }

    func testPhotosThatAreGoneAreAskedFor() {
        let store = UUID().uuidString
        start(store); openCard(); mark(2); openImport()
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
        app.terminate()
        start(store, ["POCKET_FORGET": "1"]); openCard()
        app.buttons["import picks"].firstMatch.tap()
        let again = app.switches["again"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["import"].exists, "nothing is imported twice unasked")
        sleep(1); shot("32-again-off")
        // On iOS 26 the note under the switch belongs to it.
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["import"].isEnabled)
        sleep(1); shot("33-again-on")
    }

    func test9TheOtherFileFollows() {
        start(); openCard(); mark(2); openImport()
        app.buttons["JPEG"].tap()
        XCTAssertTrue(app.buttons["JPEG"].isSelected)
        XCTAssertTrue(app.staticTexts["parts note"].label.contains("The RAW stays on"))
        sleep(1); shot("25-jpeg-only")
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
        sleep(1); shot("26-nothing-left")
        app.buttons["RAW + JPEG"].tap()
        let rest = app.switches["rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 5))
        // The sheet grows for the switch, and a tap at its old place is lost.
        sleep(1)
        rest.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(rest.value as? String, "1")
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["import"].isEnabled)
        sleep(1); shot("27-other-file")
        app.buttons["import"].tap()
        XCTAssertEqual(ending, "2 Imported")
    }
}
