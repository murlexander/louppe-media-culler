import XCTest
@testable import Pocket

private let copenhagen = Coordinate(latitude: 55.676, longitude: 12.568)
private let malmo = Coordinate(latitude: 55.605, longitude: 13.004)
private let bansko = Coordinate(latitude: 41.838, longitude: 23.489)
private let sofia = Coordinate(latitude: 42.698, longitude: 23.322)
private let lisbon = Coordinate(latitude: 38.722, longitude: -9.139)

private let start = Date(timeIntervalSince1970: 1_767_225_600 + 12 * 3600) // 1 January 2026, noon UTC

private func photo(_ id: String, day: Double = 0, seconds: Double = 0, at place: Coordinate? = nil, screenshot: Bool = false) -> Photo {
    Photo(id: id, date: start + day * 86400 + seconds, coordinate: place, isScreenshot: screenshot)
}

private func batch(_ name: String, day: Double, count: Int, at place: Coordinate?) -> [Photo] {
    (0..<count).map { photo("\(name)-\(day)-\($0)", day: day, seconds: Double($0) * 60, at: place) }
}

final class TripTests: XCTestCase {
    private var finder: TripFinder {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return TripFinder(calendar: calendar)
    }

    private let home = stride(from: 0.0, to: 90, by: 5).flatMap { batch("home", day: $0, count: 2, at: copenhagen) }

    func testDaysAwayFromHomeAreATrip() {
        let away = (41...43).flatMap { batch("ski", day: Double($0), count: 10, at: bansko) }
        let trips = finder.trips(in: home + away)
        XCTAssertEqual(trips.map(\.photos.count), [30])
        XCTAssertEqual(trips[0].photos, away)
    }

    func testANearbyDayIsNotATrip() {
        XCTAssertEqual(finder.trips(in: home + batch("bridge", day: 42, count: 40, at: malmo)), [])
    }

    func testAFewPhotosAwayAreNotATrip() {
        XCTAssertEqual(finder.trips(in: home + batch("stop", day: 42, count: 5, at: lisbon)), [])
    }

    func testPhotosWithoutAPlaceStayInTheTrip() {
        let trip = batch("a", day: 41, count: 8, at: bansko) + batch("b", day: 42, count: 8, at: nil) + batch("c", day: 43, count: 8, at: bansko)
        XCTAssertEqual(finder.trips(in: home + trip).map(\.photos.count), [24])
    }

    func testADayWithoutAPlaceAfterTheTripIsLeftOut() {
        let trip = batch("a", day: 41, count: 14, at: bansko)
        XCTAssertEqual(finder.trips(in: home + trip + batch("later", day: 42, count: 8, at: nil)).map(\.photos.count), [14])
    }

    func testGoingHomeEndsATrip() {
        let trips = finder.trips(in: home + batch("one", day: 41, count: 14, at: bansko) + batch("back", day: 42, count: 3, at: copenhagen)
                                 + batch("two", day: 43, count: 14, at: lisbon))
        XCTAssertEqual(trips.map(\.photos.count), [14, 14])
        XCTAssertEqual(trips.map { $0.photos[0].coordinate }, [lisbon, bansko], "newest first")
    }

    func testAMoveMakesTheNewCityHome() {
        // Half a year in Copenhagen, then half a year in Lisbon.
        let first = stride(from: 0.0, to: 180, by: 3).flatMap { batch("cph", day: $0, count: 2, at: copenhagen) }
        let second = stride(from: 180.0, to: 420, by: 3).flatMap { batch("lis", day: $0, count: 2, at: lisbon) }
        let trips = finder.trips(in: first + second + batch("ski", day: 301, count: 20, at: bansko))
        XCTAssertTrue(trips.contains { $0.photos.count == 20 })
        // The weeks around the move may be read either way, but months at the new home may not be a trip.
        XCTAssertFalse(trips.contains { $0.start > start + 250 * 86400 && $0.photos.count > 20 })
    }

    func testALibraryThatIsOneTripShowsIt() {
        XCTAssertEqual(finder.trips(in: batch("a", day: 0, count: 20, at: bansko) + batch("b", day: 1, count: 20, at: bansko)).count, 1)
    }

    func testBusyDaysCountWhenNothingHasAPlace() {
        let trips = finder.trips(in: batch("a", day: 0, count: 20, at: nil) + batch("b", day: 30, count: 3, at: nil) + batch("c", day: 60, count: 20, at: nil))
        XCTAssertEqual(trips.map(\.photos.count), [20, 20])
    }

    func testEmptyLibrary() { XCTAssertEqual(finder.trips(in: []), []) }

    func testTitlesComeFromTheListInsideTheApp() {
        XCTAssertEqual(PlaceNames.bundled.title(for: [bansko]), "Bansko")
        XCTAssertEqual(PlaceNames.bundled.title(for: [Coordinate(latitude: 41.7905, longitude: 23.4440)]), "Bansko", "from the slopes above it")
        XCTAssertEqual(PlaceNames.bundled.title(for: [copenhagen]), "Copenhagen")
        XCTAssertNil(PlaceNames.bundled.title(for: [Coordinate(latitude: -40, longitude: -120)]), "open sea")
        XCTAssertNil(PlaceNames.bundled.title(for: []))
    }

    func testPlacesAreOrderedByPhotos() {
        let places = TripFinder.places(batch("s", day: 0, count: 3, at: sofia) + batch("b", day: 1, count: 9, at: bansko))
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(places[0].latitude, bansko.latitude, accuracy: 0.001)
        XCTAssertEqual(TripFinder.places(batch("s", day: 0, count: 2, at: sofia) + batch("b", day: 1, count: 9, at: bansko)).count, 1, "a stop on the way")
    }
}

final class StackTests: XCTestCase {
    private let stacker = Stacker(similarity: 1)

    /// Prints on a line: the distance between two photos is the difference of their values.
    private func readings(_ values: [String: Float]) -> [String: PhotoReading] {
        values.mapValues { PhotoReading(kind: .camera, print: [$0] + Array(repeating: 0, count: 15)) }
    }

    private func ids(_ stacks: [Stack]) -> [[String]] { stacks.map { $0.photos.map(\.id) } }

    func testAlikeAndCloseInTimeStack() {
        let photos = [photo("a"), photo("b", seconds: 20), photo("c", seconds: 40)]
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(["a": 0, "b": 0.5, "c": 5]))), [["a", "b"], ["c"]])
    }

    func testAlikeButFarApartInTimeDoNotStack() {
        let photos = [photo("a"), photo("b", seconds: 300)]
        XCTAssertEqual(stacker.stacks(photos, readings: readings(["a": 0, "b": 0])).count, 2)
    }

    func testOneGlanceAwayDoesNotSplitAScene() {
        let photos = [photo("a"), photo("x", seconds: 5), photo("b", seconds: 10)]
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(["a": 0, "x": 9, "b": 0.2]))), [["a", "b"], ["x"]])
    }

    func testASlowPanDoesNotChainIntoOneStack() {
        let photos = (0..<6).map { photo("\($0)", seconds: Double($0) * 5) }
        let pan = Dictionary(uniqueKeysWithValues: (0..<6).map { ("\($0)", Float($0) * 0.6) })
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(pan))), [["0", "1", "2"], ["3", "4", "5"]])
    }

    func testBeforeReadingOnlyABurstStacks() {
        let photos = [photo("a"), photo("b", seconds: 0.2), photo("c", seconds: 0.4), photo("d", seconds: 8)]
        XCTAssertEqual(ids(stacker.stacks(photos, readings: [:])), [["a", "b", "c"], ["d"]])
    }

    func testEveryPhotoIsInExactlyOneStack() {
        var random = SystemRandomNumberGenerator()
        let photos = (0..<300).map { photo("\($0)", seconds: Double($0) * 7) }
        let values = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Float.random(in: 0...4, using: &random)) })
        XCTAssertEqual(stacker.stacks(photos, readings: readings(values)).flatMap(\.photos).map(\.id).sorted(), photos.map(\.id).sorted())
    }

    func testDistance() {
        let a = (0..<19).map(Float.init), b = a.map { $0 + 1 }
        XCTAssertEqual(Stacker.distance(a, b), sqrt(19), accuracy: 0.0001)
        XCTAssertEqual(Stacker.distance(a, [1]), .infinity)
    }
}

final class CameraFilterTests: XCTestCase {
    private let photos = [photo("camera"), photo("shot", screenshot: true), photo("receipt"), photo("saved"), photo("unread")]
    private let readings: [String: PhotoReading] = ["camera": .init(kind: .camera, print: []), "receipt": .init(kind: .receipt, print: []), "saved": .init(kind: .saved, print: [])]

    func testOnlyCameraPhotosByDefault() {
        let result = CameraFilter.apply(.cameraOnly, to: photos, readings: readings, keeping: [])
        XCTAssertEqual(result.shown.map(\.id), ["camera", "unread"], "a picture not read yet stays visible")
        XCTAssertEqual(result.hidden, [.screenshot: 1, .receipt: 1, .saved: 1])
    }

    func testEverything() {
        let result = CameraFilter.apply(.everything, to: photos, readings: readings, keeping: [])
        XCTAssertEqual(result.shown, photos)
        XCTAssertEqual(result.hiddenCount, 0)
    }

    func testAPickIsNeverHidden() {
        XCTAssertEqual(CameraFilter.apply(.cameraOnly, to: photos, readings: readings, keeping: ["receipt"]).shown.map(\.id), ["camera", "receipt", "unread"])
    }
}

final class DecisionTests: XCTestCase {
    func testMarksAndOrder() {
        var decisions = Decisions()
        decisions.toggle("b", .yes); decisions.toggle("a", .yes); decisions.toggle("c", .no)
        XCTAssertEqual(decisions.order, ["b", "a"])
        XCTAssertEqual(decisions["c"], .no)
        decisions.toggle("b", .yes)
        XCTAssertNil(decisions["b"], "the same key again makes it Unmarked")
        decisions.toggle("a", .no)
        XCTAssertEqual(decisions.order, [])
    }

    func testUndoTakesBackWholeSteps() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c"], .no)
        decisions.keepOnly("b", of: ["a", "b", "c"])
        XCTAssertEqual(decisions.order, ["b"])
        XCTAssertEqual(decisions.undo(), ["b"], "only b changed in that step")
        XCTAssertEqual(decisions["b"], .no)
        decisions.undo()
        XCTAssertEqual(decisions.marks, [:])
        XCTAssertFalse(decisions.canUndo)
        XCTAssertEqual(decisions.undo(), [])
    }

    func testUndoRestoresAPickToItsPlace() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c"], .yes)
        decisions.toggle("b", .no)
        decisions.undo()
        XCTAssertEqual(decisions.order, ["a", "b", "c"])
    }

    func testAMarkThatChangesNothingIsNotAStep() {
        var decisions = Decisions()
        decisions.mark(["a"], .yes)
        XCTAssertFalse(decisions.mark(["a"], .yes))
        decisions.undo()
        XCTAssertEqual(decisions.marks, [:])
    }

    func testReorderLeavesOtherTripsAlone() {
        var decisions = Decisions()
        decisions.mark(["a", "other", "b", "c"], .yes)
        XCTAssertTrue(decisions.reorder(["c", "a", "b"]))
        XCTAssertEqual(decisions.order, ["c", "other", "a", "b"])
        decisions.undo()
        XCTAssertEqual(decisions.order, ["a", "other", "b", "c"])
        XCTAssertFalse(decisions.reorder(["a", "missing"]))
        XCTAssertFalse(decisions.reorder(["a", "a"]))
    }

    func testUndoDepthIsBounded() {
        var decisions = Decisions()
        for index in 0..<500 { decisions.toggle("\(index)", .yes) }
        XCTAssertEqual(decisions.history.count, Decisions.deepestUndo)
    }

    // MARK: On disk

    private func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/decisions.json") }

    func testDecisionsSurviveARelaunch() async throws {
        let url = temporary()
        var decisions = Decisions()
        decisions.mark(["a", "b"], .yes); decisions.mark(["c"], .no); decisions.reorder(["b", "a"])
        try await DecisionFile(url: url).save(decisions)
        let loaded = try DecisionFile(url: url).load()
        XCTAssertEqual(loaded.marks, decisions.marks)
        XCTAssertEqual(loaded.order, ["b", "a"])
        XCTAssertFalse(loaded.canUndo)
    }

    func testNoFileIsAFreshStart() throws { XCTAssertEqual(try DecisionFile(url: temporary()).load(), Decisions()) }

    func testAnUnreadableFileIsSetAsideNotOverwritten() throws {
        let url = temporary()
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for text in ["not json", #"{"version":2,"marks":{},"order":[]}"#] {
            try Data(text.utf8).write(to: url)
            XCTAssertThrowsError(try DecisionFile(url: url).load())
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            let aside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            XCTAssertEqual(try aside.map { try String(contentsOf: $0, encoding: .utf8) }, [text])
            try aside.forEach(FileManager.default.removeItem)
        }
    }

    func testTheOrderNeverContradictsTheMarks() throws {
        let saved = #"{"version":1,"marks":{"a":"yes","b":"no","c":"yes"},"order":["b","c","c","ghost"]}"#
        XCTAssertEqual(try JSONDecoder().decode(Decisions.self, from: Data(saved.utf8)).order, ["c", "a"])
    }
}

final class HoldTests: XCTestCase {
    func testSlidingFlipsAndWraps() {
        var hold = HoldGesture(count: 5, first: 0, start: CGPoint(x: 200, y: 400), width: 400)
        hold.move(to: CGPoint(x: 200 + hold.step * 2 + 1, y: 400))
        XCTAssertEqual(hold.index, 2)
        hold.move(to: CGPoint(x: 200 - hold.step - 1, y: 400))
        XCTAssertEqual(hold.index, 4)
    }

    func testEveryShotIsInReachFromAnyColumn() {
        for x in [30.0, 150, 250, 370] {
            let hold = HoldGesture(count: 22, first: 0, start: CGPoint(x: x, y: 400), width: 402)
            XCTAssertLessThanOrEqual(Double(hold.step) * 21, max(x, 402 - x))
        }
    }

    func testUpIsYesDownIsNoAndComingBackIsNeither() {
        var hold = HoldGesture(count: 3, first: 1, start: CGPoint(x: 200, y: 400), width: 400)
        hold.move(to: CGPoint(x: 200, y: 330)); XCTAssertEqual(hold.verdict, .yes)
        hold.move(to: CGPoint(x: 320, y: 330)); XCTAssertEqual(hold.index, 1, "deciding does not flip")
        hold.move(to: CGPoint(x: 200, y: 395)); XCTAssertNil(hold.verdict)
        hold.move(to: CGPoint(x: 200, y: 470)); XCTAssertEqual(hold.verdict, .no)
    }
}

@MainActor final class ViewerTests: XCTestCase {
    private func stack(_ name: String, _ count: Int) -> Stack { Stack(photos: (0..<count).map { photo("\(name)\($0)", seconds: Double($0)) }) }

    func testSteppingRunsIntoTheNextScene() {
        let viewer = Viewer(scenes: [stack("a", 2), stack("b", 1), stack("c", 3)], scene: 0, shot: 0)
        viewer.step(1); XCTAssertEqual(viewer.photo.id, "a1")
        viewer.step(1); XCTAssertEqual(viewer.photo.id, "b0")
        viewer.step(1); viewer.step(1); XCTAssertEqual(viewer.photo.id, "c1")
        viewer.step(-1); viewer.step(-1); XCTAssertEqual(viewer.photo.id, "b0")
        viewer.step(-1); XCTAssertEqual(viewer.photo.id, "a1")
        viewer.step(-1); viewer.step(-1); XCTAssertEqual(viewer.photo.id, "a0", "stops at the start")
    }

    func testTwoPanesNeverShowTheSameShot() {
        let viewer = Viewer(scenes: [stack("a", 4)], scene: 0, shot: 1)
        viewer.togglePair(); XCTAssertEqual(viewer.shots, [1, 2]); XCTAssertEqual(viewer.active, 1)
        viewer.step(-1); XCTAssertEqual(viewer.shots, [1, 0])
        viewer.select(1); XCTAssertEqual(viewer.active, 0); XCTAssertEqual(viewer.shots, [1, 0])
        viewer.step(-1); XCTAssertEqual(viewer.shots, [1, 0], "nothing is left on that side")
        viewer.togglePair(); XCTAssertEqual(viewer.shots, [1])
    }

    func testALonePhotoCannotBeAPair() {
        let viewer = Viewer(scenes: [stack("a", 1)], scene: 0, shot: 0)
        viewer.togglePair(); XCTAssertFalse(viewer.isPair)
    }
}
