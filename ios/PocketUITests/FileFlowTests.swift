import XCTest

/// RAW and JPEG as one photo or as two, and the filter by file type, on the test card: 42 pairs, 2 shots
/// with a JPEG alone, 1 with a RAW alone and a video.
@MainActor final class FileFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func testCard() throws -> URL {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        return URL(fileURLWithPath: folder)
    }

    private func start(_ more: [String: String] = [:], on card: URL? = nil) throws {
        app.launchEnvironment = more.merging(["POCKET_CARD": try (card ?? testCard()).path]) { $1 }
        if app.launchEnvironment["POCKET_STORE"] == nil { app.launchEnvironment["POCKET_STORE"] = UUID().uuidString }
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'card' OR label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        let whole = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ (photos|RAW|JPEG).*' AND NOT label ENDSWITH 'so far'")).firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 60), "the list is complete")
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    private func title(_ start: String) -> Bool { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch.waitForExistence(timeout: 5) }
    private func count(_ name: String) -> String? { app.buttons["filter \(name)"].value as? String }
    private func choose(_ start: String) {
        app.buttons["filter type"].tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch.tap()
        sleep(1)
    }
    private func apart() { choose("RAW and JPEG Separately") }
    private func together() { choose("RAW + JPEG as One Photo") }
    private func tapCircle(_ index: Int) {
        let frame = app.tilesInView()[index].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
        sleep(1)
    }
    private func value(_ index: Int) -> String { app.tilesInView()[index].value }
    private func label(_ index: Int) -> String { app.tilesInView()[index].label }

    func test1FilterByFile() throws {
        try start()
        XCTAssertTrue(title("45 photos and 1 video"))
        apart()
        XCTAssertTrue(title("87 photos"))
        XCTAssertEqual(["photos", "videos", "unmarked"].map(count), ["87", "1", "88"])
        XCTAssertTrue(label(0).hasPrefix("JPEG photo") && label(1).hasPrefix("RAW photo"), "side by side, the JPEG first")
        choose("JPEG")
        XCTAssertTrue(title("JPEG, 44 of 88"))
        XCTAssertTrue(app.tilesInView().allSatisfy { $0.label.hasPrefix("JPEG photo") })
        choose("RAW,")
        XCTAssertTrue(title("RAW, 43 of 88"))
        XCTAssertTrue(app.tilesInView().allSatisfy { $0.label.hasPrefix("RAW photo") })
        together()
        XCTAssertTrue(title("RAW only, 1 of 46"), "one shot has no JPEG, so the filter still makes sense")
    }

    /// The choice is for all cards and stays.
    func test2TheChoiceIsRemembered() throws {
        try start(); apart()
        app.terminate()
        try start(["POCKET_SEPARATE": "keep"])
        XCTAssertTrue(title("87 photos"))
        together()
        app.terminate()
        try start(["POCKET_SEPARATE": "keep"])
        XCTAssertTrue(title("45 photos"))
    }

    func test3AMarkOnOneFile() throws {
        try start(); apart()
        tapCircle(0)
        XCTAssertTrue(value(0).hasPrefix("Yes") && !value(1).hasPrefix("Yes"), value(0) + " / " + value(1))
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 1")
        together()
        XCTAssertTrue(value(0).contains("only the JPEG"), value(0))
        // Taken back in the other view.
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertFalse(value(0).contains("Yes"), value(0))
        // A mark on the shot is on both files, and one of them can leave it.
        tapCircle(0); apart()
        XCTAssertTrue(value(0).hasPrefix("Yes") && value(1).hasPrefix("Yes"))
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 1", "two files, one photo")
        tapCircle(0); together()
        XCTAssertTrue(value(0).contains("only the RAW"), value(0))
        tapCircle(0)
        XCTAssertTrue(value(0).hasPrefix("Yes") && !value(0).contains("only"), "a tap marks both first")
        tapCircle(0)
        XCTAssertFalse(value(0).contains("Yes"), "and the next one clears them")
    }

    func test4TheViewerShowsEachFile() throws {
        try start(); apart()
        tiles.element(boundBy: 0).tap(); sleep(2)
        let position = app.descendants(matching: .any)["position"].firstMatch
        XCTAssertTrue(position.label.contains("1 of 88") && position.label.contains("JPEG"), position.label)
        app.buttons["Yes"].firstMatch.tap(); sleep(1)
        shot("viewer-jpeg")
        if position.label.contains("1 of 88") { app.swipeLeft(); sleep(1) }
        XCTAssertTrue(position.label.contains("2 of 88") && position.label.contains("RAW"), position.label)
        shot("viewer-raw")
        app.buttons["Back to grid"].tap(); sleep(1)
        XCTAssertTrue(value(0).hasPrefix("Yes") && !value(1).hasPrefix("Yes"))
        together()
        tiles.element(boundBy: 0).tap(); sleep(2)
        XCTAssertTrue(position.label.contains("Only the JPEG is marked Yes"), position.label)
        shot("viewer-mixed")
    }

    /// Only the JPEG comes. The RAW follows once it is marked, as a photo of its own.
    func test5ImportOfAMixedPair() throws {
        let store = UUID().uuidString
        try start(["POCKET_STORE": store]); apart()
        tapCircle(0); together(); tapCircle(1)
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 2")
        app.buttons["import picks"].firstMatch.tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        let summary = app.descendants(matching: .any)["import summary"].firstMatch
        XCTAssertTrue(summary.label.contains("1 of them with only the JPEG"), summary.label)
        app.buttons["import"].tap()
        XCTAssertTrue(app.staticTexts["ending"].waitForExistence(timeout: 60))
        XCTAssertEqual(app.staticTexts["ending"].label, "2 Imported")
        app.buttons["Done"].tap(); sleep(1)
        XCTAssertFalse(app.buttons["import picks"].exists)
        apart()
        XCTAssertTrue(value(0).contains("in Photos") && !value(1).contains("in Photos"), "the RAW stayed on the card")
        XCTAssertTrue(value(2).contains("in Photos") && value(3).contains("in Photos"), "both files are in one photo")
        app.terminate()
        try start(["POCKET_STORE": store, "POCKET_SEPARATE": "keep"])
        XCTAssertTrue(value(0).contains("in Photos") && !value(1).contains("in Photos"), "known after a restart")
        tapCircle(1)
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 1")
        app.buttons["import picks"].firstMatch.tap()
        XCTAssertTrue(app.buttons["import"].waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("becomes a second photo"), summary.label)
        app.buttons["import"].tap()
        XCTAssertTrue(app.staticTexts["ending"].waitForExistence(timeout: 60))
        app.buttons["Done"].tap(); sleep(1)
        XCTAssertTrue(value(1).contains("in Photos"))
    }

    func test6SwitchingKeepsThePlaceAndTheMarkFilter() throws {
        try start()
        app.collectionViews["grid"].swipeUp(velocity: .slow); sleep(1)
        let middle = app.tilesInView().map(\.label)[6]
        apart()
        XCTAssertTrue(app.tilesInView().contains { $0.label.hasSuffix(middle.replacingOccurrences(of: "Photo, ", with: "photo, ")) }, "\(middle) is still in view")
        together()
        XCTAssertTrue(app.tilesInView().contains { $0.label == middle })
        app.buttons["filter unmarked"].tap()
        choose("RAW + JPEG,"); apart()
        XCTAssertTrue(app.buttons["filter unmarked"].isSelected)
        XCTAssertEqual(app.buttons["filter type"].value as? String, "All")
    }
}
