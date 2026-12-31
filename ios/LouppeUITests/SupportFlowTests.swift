import XCTest

/// Alex's letter and the tips, with scripted prices.
@MainActor final class SupportFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func start(question: Bool = false) {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_TIPS": "all", "POCKET_LETTER": "first"]
        app.launchEnvironment["POCKET_COUNTS"] = question ? "1" : nil
        app.launch()
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 30))
    }

    func testTheLetterLeadsToTheTips() {
        start()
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
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 5))
    }

    /// The question comes without the letter, and its answer can be changed at the end of Home.
    func testTheQuestionComesAloneAndCanBeChangedLater() {
        start(question: true)
        XCTAssertTrue(app.staticTexts["Share anonymous stats with Louppe?"].waitForExistence(timeout: 10))
        shot("question")
        app.buttons["Don’t Share"].tap()
        XCTAssertTrue(app.staticTexts["Share anonymous stats with Louppe?"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Hey, Alex here"].waitForExistence(timeout: 4), "the letter waits for the next visit")
        let support = app.buttons["About and Support"]
        for _ in 0..<12 where !support.exists || !support.isHittable { app.swipeUp() }
        support.tap()
        let choice = app.switches["Share Anonymous Stats"].firstMatch
        XCTAssertTrue(app.navigationBars["About and Support"].waitForExistence(timeout: 5))
        shot("about")
        let list = app.collectionViews.firstMatch
        for _ in 0..<5 where !choice.exists || !choice.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertEqual(choice.value as? String, "0")
        choice.switches.firstMatch.tap()
        XCTAssertEqual(choice.value as? String, "1")
        list.swipeUp()
        XCTAssertTrue(app.links["Louppe on GitHub"].waitForExistence(timeout: 5))
        shot("about-end")
    }
}
