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

    func testLook() {
        start()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.waitForExistence(timeout: 20))
        sleep(1); shot("01-home")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.tap()
        sleep(1); shot("02-grid-reading")
        app.navigationBars.buttons.firstMatch.tap()
        openBansko()
        sleep(1); shot("03-grid")
        stacks.element(boundBy: 2).tap()
        sleep(1); shot("04-viewer")
        app.buttons["Two at once"].tap()
        sleep(1); shot("05-pair")
        app.buttons["Yes"].tap()
        app.buttons["Back to grid"].tap()
        sleep(1); shot("06-back")
    }
}
