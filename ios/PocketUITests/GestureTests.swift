import XCTest

/// The hold against the scroll, with real touches on the real grid.
@MainActor final class GestureTests: XCTestCase {
    private let app = XCUIApplication()
    private var post: XCUIElement { app.buttons["post"] }
    private var isMeasuring: Bool { ProcessInfo.processInfo.environment["POCKET_MEASURE"] != nil }

    override func setUp() async throws {
        continueAfterFailure = true
        app.launchEnvironment["POCKET_STORE"] = UUID().uuidString
        app.launch()
        let trip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 30)); trip.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == '29 hidden'")).firstMatch.waitForExistence(timeout: 240))
        sleep(1)
    }

    /// Photos of the same minute share a label, so a label stands for the first tile that has it.
    private func tile(_ prefix: String) -> (label: String, center: CGPoint, top: CGFloat) {
        let frame = app.frame, all = app.tiles()
        let seen = all.enumerated().filter { index, tile in !all[..<index].contains { $0.label == tile.label } }.map(\.element)
            .filter { $0.label.hasPrefix(prefix) && $0.value == "Unmarked" && $0.frame.minY > frame.height * 0.4 && $0.frame.maxY < frame.maxY - 130 }
        let chosen = seen.min { abs($0.frame.midX - frame.midX) < abs($1.frame.midX - frame.midX) }!
        return (chosen.label, CGPoint(x: chosen.frame.midX, y: chosen.frame.midY), chosen.frame.minY)
    }

    private func value(_ label: String) -> String { app.tiles().first { $0.label == label }?.value ?? "out of view" }
    private func top(_ label: String) -> CGFloat? { app.tiles().first { $0.label == label }?.frame.minY }

    /// Rests, then pushes up as in a scroll, leaning a little as a thumb does.
    func testRestThenPushScrolls() {
        var marked = 0, scrolled = 0, total = 0
        for rest in [0.1, 0.2, 0.25, 0.3, 0.35, 0.4, 0.5, 0.6] {
            var line = "NOTE rest \(rest) s:"
            for speed in [200.0, 500, 1400] {
                let (label, center, top) = tile("Photo")
                let end = CGPoint(x: center.x + 18, y: center.y - 200)
                Fingers.play([[(center, 0), (center, rest)] + Fingers.line(center, end, from: rest + 1 / 60, to: rest + 200 / speed)])
                sleep(2)
                let isMarked = post.exists, moved = self.top(label).map { top - $0 } ?? 999
                total += 1
                if isMarked { marked += 1; app.buttons["Undo"].firstMatch.tap(); sleep(1) }
                if moved > 100 { scrolled += 1 }
                line += " \(Int(speed)) pt/s \(isMarked ? "MARKED" : "no mark") moved \(moved == 999 ? "off screen" : "\(Int(moved))");"
            }
            print(line)
            // Back to the top, or the grid would run out and stand still.
            for _ in 0..<3 { app.collectionViews["grid"].swipeDown(velocity: .fast) }
            sleep(1)
        }
        print("NOTE rest then push: marked \(marked) of \(total), scrolled \(scrolled) of \(total)")
        if !isMeasuring {
            XCTAssertEqual(marked, 0, "a scroll marked a photo")
            XCTAssertEqual(scrolled, total, "a scroll did not move the grid")
        }
    }

    /// A busy phone hears of the push late. It still began before anyone could have looked.
    func testAPushDuringAStallScrolls() {
        for stall in ["0.2", "0.33"] {
            app.launchEnvironment["POCKET_STALL"] = stall
            app.launch()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bansko'")).firstMatch.tap()
            XCTAssertTrue(app.buttons["hidden"].waitForExistence(timeout: 60))
            sleep(1)
            for (rest, speed) in [(0.25, 200.0), (0.35, 200), (0.35, 500), (0.5, 200)] {
                let (label, center, top) = tile("Photo")
                Fingers.play([[(center, 0), (center, rest)] + Fingers.line(center, CGPoint(x: center.x + 18, y: center.y - 200), from: rest + 1 / 60, to: rest + 200 / speed)])
                sleep(2)
                let isMarked = post.exists, moved = self.top(label).map { top - $0 } ?? 999
                print("NOTE stall at \(stall) s, rest \(rest) s, \(Int(speed)) pt/s: \(isMarked ? "MARKED" : "no mark"), moved \(Int(moved))")
                XCTAssertFalse(isMarked, "a scroll marked a photo")
                // An iPad drops most of what the finger did during a stall, even where no hold had begun.
                if UIDevice.current.userInterfaceIdiom == .phone { XCTAssertGreaterThan(moved, 100, "a scroll did not move the grid") }
                if isMarked { app.buttons["Undo"].firstMatch.tap(); sleep(1) }
                for _ in 0..<2 { app.collectionViews["grid"].swipeDown(velocity: .fast) }
                sleep(1)
            }
        }
    }

    /// Looks at the photo, then decides.
    func testHoldOnPurposeMarks() {
        var right = 0, total = 0
        for look in [0.75, 0.9, 1.2] {
            for (distance, wanted) in [(-110.0, "Yes"), (110, "No")] {
                for speed in [150.0, 600] {
                    let (label, center, _) = tile("Photo")
                    let end = CGPoint(x: center.x + 10, y: center.y + distance)
                    Fingers.play([[(center, 0), (center, look)] + Fingers.line(center, end, from: look + 1 / 60, to: look + 110 / speed)])
                    usleep(900_000)
                    let got = value(label)
                    total += 1
                    if got == wanted { right += 1 } else { print("NOTE look \(look) s, \(Int(speed)) pt/s: \(got), not \(wanted)") }
                    // The screen would run out of unmarked photos.
                    let undo = app.buttons["Undo"].firstMatch
                    if undo.exists { undo.tap(); usleep(500_000) }
                }
            }
        }
        print("NOTE hold on purpose: \(right) of \(total) as meant")
        XCTAssertEqual(right, total)
    }

    /// Holds, pushes up far enough for Yes, and rests there with a point of tremor, as a real finger does.
    private func pushForYes(_ center: CGPoint, until end: Double) -> Fingers.Path {
        let top = CGPoint(x: center.x, y: center.y - 110)
        return [(center, 0), (center, 0.9)] + Fingers.line(center, top, from: 0.92, to: 1.3)
            + stride(from: 1.4, through: end, by: 0.1).enumerated().map { (CGPoint(x: top.x + Double($0.offset % 2), y: top.y), $0.element) }
    }

    /// The same push marks when nothing gets in its way. Without this the two tests below could pass for nothing.
    private func checkThatThePushMarks(_ label: String, _ center: CGPoint) {
        Fingers.play([pushForYes(center, until: 2)])
        sleep(1)
        XCTAssertEqual(value(label), "Yes")
        app.buttons["Undo"].firstMatch.tap(); sleep(1)
        XCTAssertEqual(value(label), "Unmarked")
    }

    func testTurningThePhoneCancelsTheHold() {
        let (label, center, _) = tile("Photo")
        checkThatThePushMarks(label, center)
        Fingers.play([pushForYes(center, until: 4.5)], background: true)
        Thread.sleep(forTimeInterval: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 4)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        print("NOTE turned during a hold:", value(label), post.exists ? post.label : "no picks")
        // A wide screen always shows Undo, dimmed while there is nothing to undo.
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertFalse(undo.exists && undo.isEnabled, "something was marked")
    }

    func testASecondFingerCancelsTheHold() {
        let (label, center, _) = tile("Photo")
        checkThatThePushMarks(label, center)
        let other = CGPoint(x: center.x, y: center.y - 220)
        Fingers.play([pushForYes(center, until: 2.4), [(other, 1.7), (CGPoint(x: other.x, y: other.y - 2), 2.2)]])
        sleep(1)
        XCTAssertEqual(value(label), "Unmarked")
    }
}
