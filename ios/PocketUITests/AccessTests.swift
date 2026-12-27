import XCTest

/// Answers the system's question about Photos in each of the three ways. Every test asks afresh.
@MainActor final class AccessTests: XCTestCase {
    private let app = XCUIApplication()
    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws { continueAfterFailure = false }

    private func ask(_ answers: String...) {
        app.resetAuthorizationStatus(for: .photos)
        app.launchEnvironment["POCKET_STORE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 20))
        picture("20-welcome")
        app.buttons["Continue"].tap()
        // The first match, because iOS 27 lists the alert twice.
        let button = system.buttons.matching(NSPredicate(format: "label IN %@", answers)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        // A tap while the sheet still slides in is lost.
        for _ in 0..<4 where button.exists { button.tap(); sleep(2) }
    }

    private func picture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func test1Denied() {
        ask("Don’t Allow")
        XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 10))
        picture("21-denied")
    }

    func test2Limited() {
        ask("Limit Access…", "Select Photos")
        // The system's own picker, in another process.
        let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'"))
        XCTAssertTrue(photos.element(boundBy: 5).waitForExistence(timeout: 30))
        sleep(2)
        // By place: elements of the other process never count as hittable. A second run finds the
        // first run's choice still selected.
        let screen = app.windows.firstMatch.frame
        // The picker of a large iPad has small symbols with the same label beside its photos.
        let shown = photos.allElementsBoundByIndex.filter { !$0.isSelected }.map(\.frame).filter { $0.width > 60 && screen.insetBy(dx: 0, dy: screen.height * 0.3).contains($0) }
        for frame in shown.prefix(6) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap() }
        picture("24-limited-picker")
        app.buttons["Done"].firstMatch.tap()
        let shared = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Louppe can see ' AND label != 'Louppe can see 0 photos'")).firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 20))
        XCTAssertTrue((min(shown.count, 6)..<100).contains(Int(shared.label.filter(\.isNumber)) ?? 0), shared.label)
        XCTAssertTrue(app.buttons["Choose More"].exists)
        picture("22-limited")
        // Photos names only the albums that hold a shared photo, and there may be none.
        if app.staticTexts["Albums"].waitForExistence(timeout: 5) {
            for _ in 0..<4 where !app.buttons["album"].exists { app.swipeUp(); sleep(1) }
            XCTAssertTrue(app.buttons["album"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["From My Mac"].exists, "his own albums stay his own")
            sleep(1); picture("25-limited-albums")
            for _ in 0..<4 where !app.buttons["Custom"].isHittable { app.swipeDown(); sleep(1) }
        }
        app.buttons["Custom"].tap()
        app.buttons["Open"].tap()
        let tile = app.cells.matching(identifier: "tile").firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        sleep(2)
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.86)).tap()
        if app.buttons["post"].waitForExistence(timeout: 2) { app.buttons["post"].tap() }
        app.buttons["Add to Album"].tap()
        XCTAssertTrue(app.staticTexts["Albums Need Full Access"].waitForExistence(timeout: 5))
        picture("23-limited-album")
    }

    /// Last, so that the other suites find full access.
    func test3Full() {
        ask("Allow Full Access")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.waitForExistence(timeout: 30))
    }
}
