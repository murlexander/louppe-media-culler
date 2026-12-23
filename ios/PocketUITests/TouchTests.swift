import XCTest

/// Counts every touch the same job takes: ten picks from the 512 Bansko photos into a new album.
@MainActor final class TouchTests: XCTestCase {
    private var touches: [String: Int] = [:]
    private func touch(_ name: String, _ body: () -> Void) { touches[name, default: 0] += 1; body() }
    private func report(_ title: String) {
        print("NOTE \(title): \(touches.values.reduce(0, +)) touches \(touches.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
    }

    override func setUp() async throws { continueAfterFailure = false }

    func testPocket() throws {
        let app = XCUIApplication()
        app.launchEnvironment["POCKET_STORE"] = UUID().uuidString
        app.launch()
        let trip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 20))
        touch("open the trip") { trip.tap() }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'scenes'")).firstMatch.waitForExistence(timeout: 240))

        let grid = app.collectionViews["grid"], tiles = app.cells.matching(identifier: "tile")
        let post = app.buttons["post"]
        var picked = 0
        for _ in 0..<40 where picked < 10 {
            // One or two picks a screen, each by a single hold: slide through the shots, then up.
            let frame = grid.frame
            let open = tiles.allElementsBoundByIndex.filter {
                $0.frame.minY > 180 && $0.frame.maxY < frame.maxY - 130 && ($0.value as? String) == "Unmarked" && $0.label.hasPrefix("Stack")
            }
            for tile in open.prefix(2) where picked < 10 {
                let from = tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let side: CGFloat = tile.frame.midX < frame.midX ? 60 : -60
                touch("hold, slide, lift") {
                    from.press(forDuration: 0.4, thenDragTo: from.withOffset(CGVector(dx: side, dy: -110)), withVelocity: .default, thenHoldForDuration: 0.15)
                }
                picked += 1
                XCTAssertTrue(post.waitForExistence(timeout: 3))
                XCTAssertTrue(post.label.hasPrefix("Post, \(picked) of"), post.label)
            }
            if picked < 10 { touch("scroll") { grid.swipeUp(velocity: .default) } }
        }
        XCTAssertEqual(picked, 10)
        // What is left of the trip still has to be looked over.
        let end = NSPredicate(format: "label BEGINSWITH 'Friday, February 20'")
        for _ in 0..<20 where !app.otherElements.matching(end).firstMatch.isHittable { touch("scroll") { grid.swipeUp(velocity: .default) } }

        touch("open the post") { post.tap() }
        touch("Add to Album") { app.buttons["Add to Album"].tap() }
        XCTAssertEqual(app.textFields["album name"].value as? String, "Bansko")
        touch("Create and Add") { app.buttons["Create and Add"].tap() }
        XCTAssertTrue(app.staticTexts["10 Photos Added"].waitForExistence(timeout: 10))
        report("Louppe Pocket")
    }
}
