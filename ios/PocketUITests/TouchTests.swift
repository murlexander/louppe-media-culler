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

    /// The least Apple Photos needs, picking from thumbnails alone. Judging a burst there means
    /// opening it, which adds at least two taps and a swipe for every further shot.
    func testApplePhotos() throws {
        let app = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        app.launch()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 20))
        app.buttons["Library"].tap() // Not counted: Photos usually opens here.
        sleep(1)
        touch("Select") { app.buttons["Select"].firstMatch.tap() }
        let trip = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo, February'"))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        var picked = 0, isAtStart = false
        for _ in 0..<80 where !isAtStart {
            let seen = trip.allElementsBoundByIndex.map { ($0.label, $0.frame) }.filter { $0.1.minY > 190 && $0.1.maxY < 780 }
            isAtStart = seen.contains { $0.0.hasPrefix("Photo, February 14, 9:40") }
            // Two rows apart, so not from the same burst.
            for (_, frame) in [seen.first, seen.count > 9 ? seen.last : nil].compactMap(\.self) where picked < 10 {
                touch("tap a photo") { origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap() }
                picked += 1
            }
            if !isAtStart { touch("scroll") { app.swipeDown(velocity: .default) } }
        }
        XCTAssertTrue(isAtStart)
        XCTAssertTrue(app.buttons["Show Selected (10)"].waitForExistence(timeout: 3))
        touch("More") { app.buttons["More"].firstMatch.tap() }
        touch("Add To") { app.buttons["Add To"].firstMatch.tap() }
        touch("New Album") { app.buttons["New Album"].firstMatch.tap() }
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        for letter in "Photos" { touch("type the name") { app.typeText(String(letter)) } }
        touch("Done") { app.buttons["Done"].firstMatch.tap() }
        XCTAssertTrue(app.textFields.firstMatch.waitForNonExistence(timeout: 5))
        report("Apple Photos")
    }
}
