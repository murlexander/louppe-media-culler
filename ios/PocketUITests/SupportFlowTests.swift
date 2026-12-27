import XCTest

/// Alex's letter and the tips, with scripted prices.
@MainActor final class SupportFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func start(_ letter: String?, tips: String = "all", card: URL? = nil, question: Bool = false) {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_TIPS": tips]
        app.launchEnvironment["POCKET_LETTER"] = letter
        app.launchEnvironment["POCKET_CARD"] = card?.path
        app.launchEnvironment["POCKET_COUNTS"] = question ? "1" : nil
        app.launch()
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 30))
    }

    private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    func testTheLetterLeadsToTheTips() {
        start("first")
        XCTAssertTrue(app.staticTexts["Hey, Alex here"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Don’t Ask Again"].exists)
        shot("letter-first")
        app.buttons["Leave a Tip"].tap()
        let tip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Medium Tip'")).firstMatch
        XCTAssertTrue(tip.waitForExistence(timeout: 10))
        shot("tips")
        tip.tap()
        XCTAssertTrue(app.staticTexts["Thank you! This helps me keep building Louppe."].waitForExistence(timeout: 5))
        shot("tips-thanks")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 5))
    }

    func testALaterLetterCanBeTheLast() {
        start("again")
        XCTAssertTrue(app.staticTexts["Hey, it’s Alex again"].waitForExistence(timeout: 10))
        shot("letter-again")
        app.buttons["Don’t Ask Again"].tap()
        XCTAssertTrue(app.staticTexts["Hey, it’s Alex again"].waitForNonExistence(timeout: 5))
    }

    /// The question comes without the letter, and its answer can be changed at the end of Home.
    func testTheQuestionComesAloneAndCanBeChangedLater() {
        start("first", question: true)
        XCTAssertTrue(app.staticTexts["Share anonymous stats with Louppe?"].waitForExistence(timeout: 10))
        shot("question")
        app.buttons["Don’t Share"].tap()
        XCTAssertTrue(app.staticTexts["Share anonymous stats with Louppe?"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Hey, Alex here"].waitForExistence(timeout: 4), "the letter waits for the next visit")
        let support = app.buttons["Support Louppe"]
        for _ in 0..<12 where !support.exists || !support.isHittable { app.swipeUp() }
        support.tap()
        let choice = app.switches["Share Anonymous Stats"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        XCTAssertEqual(choice.value as? String, "0")
        choice.switches.firstMatch.tap()
        XCTAssertEqual(choice.value as? String, "1")
        shot("tips-stats")
    }

    /// Home without a letter, the way to the tips at its end, and what they say where nothing is for sale.
    func testTheTipsAreAtTheEndOfHome() {
        start(nil, tips: "none")
        XCTAssertFalse(app.staticTexts["Hey, Alex here"].waitForExistence(timeout: 4))
        let support = app.buttons["Support Louppe"]
        for _ in 0..<12 where !support.exists || !support.isHittable { app.swipeUp() }
        shot("home-end")
        support.tap()
        XCTAssertTrue(app.staticTexts["Tips are unavailable right now. Try again later."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Try Again"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["Privacy Policy"].firstMatch.exists)
        shot("tips-none")
    }

    func testACardThatIsPluggedInComesFirst() throws {
        let card = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("EOS R6")
        try FileManager.default.createDirectory(at: card.appendingPathComponent("DCIM/100CANON"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
        start("first", card: card)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'EOS R6'")).firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Hey, Alex here"].waitForExistence(timeout: 4))
    }
}
