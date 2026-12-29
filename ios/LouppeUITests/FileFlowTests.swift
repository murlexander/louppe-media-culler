import UIKit
import XCTest

/// RAW and JPEG as one photo or as two, on the test card: 42 pairs, 2 shots
/// with a JPEG alone, 1 with a RAW alone and a video.
@MainActor final class FileFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func testCard() throws -> URL {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        return URL(fileURLWithPath: folder)
    }

    /// Goes to the oldest photo and returns the line under the title from before that, with the count.
    @discardableResult private func start(_ more: [String: String] = [:]) throws -> String {
        app.launchEnvironment = more.merging(["POCKET_CARD": try testCard().path]) { $1 }
        if app.launchEnvironment["POCKET_STORE"] == nil { app.launchEnvironment["POCKET_STORE"] = UUID().uuidString }
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'card' OR label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 20))
        let whole = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ (photos|RAW|JPEG).*' AND NOT label ENDSWITH 'so far'")).firstMatch
        XCTAssertTrue(whole.waitForExistence(timeout: 60), "the list is complete")
        let count = whole.label
        app.toTheOldest()
        return count
    }

    private var tiles: XCUIElementQuery { app.cells.matching(identifier: "tile") }
    /// On a narrow phone a long choice, such as RAW + JPEG, leaves room only for one menu that holds everything.
    private var types: XCUIElement { app.buttons["filter type"].exists ? app.buttons["filter type"] : app.buttons["filter menu"] }
    private func choose(_ start: String) {
        types.tap()
        // iOS 26 leaves the second line, the count, out of the label.
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR label == %@", start, start.replacingOccurrences(of: ",", with: ""))).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(start) in the menu")
        sleep(1); item.tap()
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

    func test3AMarkOnOneFile() throws {
        XCTAssertTrue(try start().hasPrefix("87 photos"))
        XCTAssertTrue(label(0).hasPrefix("JPEG photo") && label(1).hasPrefix("RAW photo"), "side by side, the JPEG first")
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

    /// Only the JPEG comes. The RAW follows once it is marked, as a photo of its own.
    func test5ImportOfAMixedPair() throws {
        let store = UUID().uuidString
        try start(["POCKET_STORE": store])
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

    /// The sign over a stroke says what lifting does: Yes for the other file of a mixed pair, Unmark once both are Yes.
    func test7TheSignSaysWhatLiftingDoes() throws {
        try start()
        tapCircle(0); together()
        let position = app.descendants(matching: .any)["position"].firstMatch, rail = app.descendants(matching: .any).matching(identifier: "rail").firstMatch
        for isWhole in [false, true] {
            let frame = app.tilesInView()[0].frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            XCTAssertTrue(rail.waitForExistence(timeout: 5)); sleep(1)
            XCTAssertEqual(position.label.contains("Only the JPEG is marked Yes"), !isWhole, position.label)
            let from = CGPoint(x: rail.frame.midX, y: rail.frame.midY), to = CGPoint(x: from.x + 6, y: from.y - 90), column = app.frame.midX + 30
            Fingers.play([Fingers.line(from, to, from: 0, to: 0.18) + [(to, 3)]], background: true)
            Thread.sleep(forTimeInterval: 1.5)
            let picture = XCUIScreen.main.screenshot().image
            shot(isWhole ? "sign-both" : "sign-mixed")
            Thread.sleep(forTimeInterval: 2)
            // The disc of the sign is 84 points tall.
            XCTAssertEqual(longest(0x1F7F3A, in: picture, at: column) > 40, !isWhole, "green")
            XCTAssertEqual(longest(0x737373, in: picture, at: column) > 40, isWhole, "grey")
            app.leaveViewer(); sleep(1)
            XCTAssertEqual(value(0).hasPrefix("Yes"), !isWhole, value(0))
            XCTAssertFalse(value(0).contains("only"))
        }
    }

    /// The longest run of this colour, in points, from the top down in one column of a picture of the screen.
    private func longest(_ color: Int, in picture: UIImage, at x: CGFloat) -> CGFloat {
        let height = Int(picture.size.height)
        var pixels = [UInt8](repeating: 0, count: height * 4)
        let context = CGContext(data: &pixels, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(picture.cgImage!, in: CGRect(x: -x, y: 0, width: picture.size.width, height: picture.size.height))
        var run = 0, best = 0
        for row in 0..<height {
            let isIt = (0..<3).allSatisfy { abs(Int(pixels[row * 4 + $0]) - (color >> (16 - 8 * $0)) & 0xFF) < 14 }
            run = isIt ? run + 1 : 0
            best = max(best, run)
        }
        return CGFloat(best)
    }
}
