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

    func testDaysWithoutPlacesBesideATripBelongToIt() {
        let before = batch("before", day: 41, count: 8, at: nil), trip = batch("a", day: 42, count: 14, at: bansko), after = batch("after", day: 43, count: 2, at: nil)
        XCTAssertEqual(finder.trips(in: home + before + trip + after).map(\.photos.count), [24])
    }

    func testAQuietWeekWithoutPlacesDoesNotStretchATrip() {
        let trip = batch("a", day: 41, count: 14, at: bansko), week = (42...52).flatMap { batch("quiet", day: Double($0), count: 1, at: nil) }
        XCTAssertEqual(finder.trips(in: home + trip + week).map(\.photos.count), [16], "two days at most")
    }

    func testFiveDaysWithoutAnyPlaceAreOneTrip() {
        let trip = (41...45).flatMap { batch("lost", day: Double($0), count: 10, at: nil) }
        let trips = finder.trips(in: home.filter { !$0.id.hasPrefix("home-45") } + trip)
        XCTAssertEqual(trips.map(\.photos.count), [50])
        XCTAssertEqual(trips[0].places, [])
    }

    func testPhotographingEveryDayIsNotATrip() {
        XCTAssertEqual(finder.trips(in: (0..<730).flatMap { batch("daily", day: Double($0), count: 3, at: nil) }), [])
    }

    func testATravelDayGivesItsAwayPhotosToTheTrip() {
        let leaving = (0..<10).map { photo("m\($0)", day: 41, seconds: Double($0) * 60 - 14400, at: copenhagen) }
        let arriving = (0..<9).map { photo("e\($0)", day: 41, seconds: 14400 + Double($0) * 60, at: lisbon) } + [photo("dark", day: 41, seconds: 15300)]
        let there = (42...43).flatMap { batch("l", day: Double($0), count: 10, at: lisbon) }
        let back = (0..<4).map { photo("b\($0)", day: 44, seconds: Double($0) * 60 - 14400, at: lisbon) } + batch("home again", day: 44, count: 6, at: copenhagen)
        let trips = finder.trips(in: home + leaving + arriving + there + back)
        XCTAssertEqual(trips.map(\.photos.count), [34], "10 on the first day, 20 there, 4 on the last")
        XCTAssertFalse(trips[0].photos.contains { $0.coordinate == copenhagen })
    }

    func testABurstCountsAsOnePhoto() {
        let burst = (0..<40).map { index in var shot = photo("\(index)", day: 42, seconds: Double(index) / 10, at: lisbon); shot.burst = "b"; return shot }
        XCTAssertEqual(finder.trips(in: home + burst), [])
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

    func testPhotosTakeTheTimeZoneOfTheirPlace() {
        let newYork = Coordinate(latitude: 40.71, longitude: -74.0)
        // 9 in the evening on 1 January in New York is already 2 January in Copenhagen.
        let photos = PlaceNames.bundled.zoned([photo("a", seconds: 14 * 3600, at: newYork), photo("near", seconds: 15 * 3600), photo("later", day: 9), photo("b", day: 9.5, at: copenhagen)])
        XCTAssertEqual(photos.map { $0.zone?.identifier }, ["America/New_York", "America/New_York", "Europe/Copenhagen", "Europe/Copenhagen"])
        XCTAssertEqual(photos[0].when(.dateTime.day().month(.wide).locale(Locale(identifier: "en_US"))), "January 1")
        XCTAssertEqual(photos[0].day, photo("noon").day)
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

    func testTheLongerThePauseTheMoreAlikeTheyMustBe() {
        XCTAssertEqual(stacker.limit(after: 0), 1)
        XCTAssertEqual(stacker.limit(after: 2), 1)
        XCTAssertEqual(stacker.limit(after: 240), stacker.least, accuracy: 0.0001)
        XCTAssertEqual(stacker.limit(after: 900), stacker.least, accuracy: 0.0001)
        func stacks(pause: Double, apart: Float) -> Int { stacker.stacks([photo("a"), photo("b", seconds: pause)], readings: readings(["a": 0, "b": apart])).count }
        XCTAssertEqual(stacks(pause: 2, apart: 0.5), 1, "a turned head")
        XCTAssertEqual(stacks(pause: 90, apart: 0.5), 2, "the next view of the same forest")
        XCTAssertEqual(stacks(pause: 90, apart: 0.1), 1, "a tripod")
    }

    func testAnotherFramingCountsAsADifference() {
        func stacks(_ layout: Float) -> Int {
            let pair = ["a": PhotoReading(kind: .camera, print: [0], layout: [0]), "b": PhotoReading(kind: .camera, print: [0.5], layout: [layout])]
            return stacker.stacks([photo("a"), photo("b", seconds: 2)], readings: pair).count
        }
        XCTAssertEqual(stacks(0.2), 1)
        XCTAssertEqual(stacks(0.5), 2, "the next subject in the same place")
    }

    func testALongSeriesStaysTogether() {
        // Each shot differs as much from the first one as from the one before, four minutes on too.
        let photos = (0..<30).map { photo("\($0)", seconds: Double($0) * 10) }
        let values = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, Float($0 % 2) * 0.5) })
        XCTAssertEqual(stacker.stacks(photos, readings: readings(values)).map(\.count), [30])
    }

    func testOneGlanceAwayDoesNotSplitAScene() {
        let photos = [photo("a"), photo("x", seconds: 5), photo("b", seconds: 10)]
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(["a": 0, "x": 9, "b": 0.2]))), [["a", "b"], ["x"]])
    }

    func testASlowPanDoesNotChainIntoOneStack() {
        let photos = (0..<6).map { photo("\($0)", seconds: Double($0) * 5) }
        let pan = Dictionary(uniqueKeysWithValues: (0..<6).map { ("\($0)", Float($0) * 0.5) })
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(pan))), [["0", "1", "2"], ["3", "4", "5"]])
    }

    func testBeforeReadingOnlyABurstStacks() {
        let photos = [photo("a"), photo("b", seconds: 0.2), photo("c", seconds: 0.4), photo("d", seconds: 8)]
        XCTAssertEqual(ids(stacker.stacks(photos, readings: [:])), [["a", "b", "c"], ["d"]])
    }

    func testABurstIsOneStackWhateverItShows() {
        let photos = (0..<8).map { index in var shot = photo("\(index)", seconds: Double(index) * 0.1); shot.burst = "b"; return shot } + [photo("next", seconds: 3)]
        let apart = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, Float($0) * 9) })
        XCTAssertEqual(stacker.stacks(photos, readings: readings(apart)).map(\.count), [8, 1])
    }

    func testStacksMadeByHandStayAsTheyAre() {
        let photos = (0..<6).map { photo("\($0)", seconds: Double($0) * 5) }
        let alike = readings(Dictionary(uniqueKeysWithValues: photos.map { ($0.id, 0) }))
        XCTAssertEqual(ids(stacker.stacks(photos, readings: alike)), [["0", "1", "2", "3", "4", "5"]])
        // The third shot taken out, then two far apart joined.
        XCTAssertEqual(ids(stacker.stacks(photos, readings: alike, groups: ["0": "a", "1": "a", "2": "b", "3": "a", "4": "a", "5": "a"])), [["0", "1", "3", "4", "5"], ["2"]])
        let different = readings(Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, Float($0) * 9) }))
        XCTAssertEqual(ids(stacker.stacks(photos, readings: different, groups: ["1": "a", "4": "a"])), [["0"], ["1", "4"], ["2"], ["3"], ["5"]])
        // Neither a pause nor a difference takes them apart, and nothing alike slips in.
        let late = [photo("a"), photo("b", seconds: 1), photo("c", seconds: 4000)]
        XCTAssertEqual(ids(stacker.stacks(late, readings: readings(["a": 0, "b": 0, "c": 9]), groups: ["a": "g", "c": "g"])), [["a", "c"], ["b"]])
    }

    func testEveryPhotoIsInExactlyOneStack() {
        var random = SystemRandomNumberGenerator()
        let photos = (0..<300).map { photo("\($0)", seconds: Double($0) * 7) }
        let values = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Float.random(in: 0...4, using: &random)) })
        let stacks = stacker.stacks(photos, readings: readings(values))
        XCTAssertEqual(stacks.flatMap(\.photos).map(\.id).sorted(), photos.map(\.id).sorted())
        XCTAssertEqual(ids(stacker.stacks(photos, readings: readings(values))), ids(stacks), "the same photos give the same stacks")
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

    private func apply(_ what: GridFilter.What, yes: String? = nil) -> Filtered {
        let marks: [String: Decision] = yes.map { [$0: .yes] } ?? [:]
        return Filtered(photos, GridFilter(what: what), marks: marks, settled: marks, readings: readings)
    }

    func testOnlyCameraPhotosByDefault() {
        let result = apply(.all)
        XCTAssertEqual(result.shown.map(\.id), ["camera", "unread"], "a picture not read yet stays visible")
        XCTAssertEqual(result.counts.hidden, [.screenshot: 1, .receipt: 1, .saved: 1])
        XCTAssertEqual(result.counts.total, 2)
    }

    func testOnlyTheHiddenOnes() {
        let result = apply(.hidden, yes: "saved")
        XCTAssertEqual(result.shown.map(\.id), ["shot", "receipt"])
        XCTAssertEqual(result.counts.hiddenCount, 2)
    }

    func testEverything() {
        let result = apply(.everything)
        XCTAssertEqual(result.shown, photos)
        XCTAssertEqual(result.counts.hiddenCount, 3, "still counted, so that they can be hidden again")
    }

    func testAPickIsNeverHidden() {
        XCTAssertEqual(apply(.all, yes: "receipt").shown.map(\.id), ["camera", "receipt", "unread"])
    }

    func testAPickAmongTheHiddenOnesStaysUnderTheFinger() {
        let marked = Filtered(photos, GridFilter(what: .hidden), marks: ["receipt": .yes], settled: [:], readings: readings)
        XCTAssertEqual(marked.shown.map(\.id), ["shot", "receipt", "saved"])
        let cleared = Filtered(photos, GridFilter(), marks: [:], settled: ["receipt": .yes], readings: readings)
        XCTAssertEqual(cleared.shown.map(\.id), ["camera", "receipt", "unread"])
    }
}

final class DecisionTests: XCTestCase {
    private let all: Set<String> = ["a", "b", "c", "d", "other"]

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
        decisions.keepOnly("b", of: ["a", "b", "c"], seen: ["a", "c"])
        XCTAssertEqual(decisions.order, ["b"])
        XCTAssertEqual(decisions.undo(in: all), .init(act: .onlyThis, ids: ["b"]), "only b changed in that step")
        XCTAssertEqual(decisions["b"], .no)
        decisions.undo(in: all)
        XCTAssertEqual(decisions.marks, [:])
        XCTAssertFalse(decisions.canUndo(in: all))
        XCTAssertNil(decisions.undo(in: all))
    }

    func testOnlyThisLeavesUnseenShotsAlone() {
        var decisions = Decisions()
        decisions.mark(["d"], .yes)
        decisions.keepOnly("b", of: ["a", "b", "c", "d"], seen: ["b", "c"])
        XCTAssertNil(decisions["a"], "never seen large")
        XCTAssertEqual([decisions["b"], decisions["c"], decisions["d"]], [.yes, .no, .no])
        decisions.undo(in: all)
        XCTAssertEqual(decisions.marks, ["d": .yes])
        XCTAssertEqual(decisions.order, ["d"])
    }

    func testUndoStaysInsideTheOpenTrip() {
        var decisions = Decisions()
        decisions.mark(["a", "b"], .yes)
        decisions.mark(["other"], .yes)
        decisions.mark(["b"], .no)
        let trip: Set<String> = ["a", "b"], elsewhere: Set<String> = ["other"]
        XCTAssertEqual(decisions.undo(in: trip), .init(act: .no, ids: ["b"]))
        XCTAssertEqual(decisions.undo(in: trip), .init(act: .yes, ids: ["a", "b"]))
        XCTAssertFalse(decisions.canUndo(in: trip))
        XCTAssertEqual(decisions.order, ["other"], "the other trip keeps its pick")
        XCTAssertEqual(decisions.undo(in: elsewhere), .init(act: .yes, ids: ["other"]))
        XCTAssertEqual(decisions, Decisions())
    }

    /// All marks of a trip go in one step and come back in one, with the order of the post. Another trip keeps its own.
    func testClearingATripIsOneStep() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c", "other"], .yes)
        decisions.reorder(["c", "a", "b"])
        decisions.mark(["d"], .no)
        let before = decisions, trip: Set<String> = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(decisions.marked(in: trip).sorted(), ["a", "b", "c", "d"])
        XCTAssertTrue(decisions.mark(decisions.marked(in: trip), nil))
        XCTAssertEqual(decisions.marks, ["other": .yes])
        XCTAssertEqual(decisions.marked(in: trip), [])
        let undone = decisions.undo(in: trip)
        XCTAssertEqual(undone?.act, .clear)
        XCTAssertEqual(undone?.ids.count, 4)
        XCTAssertEqual(decisions.marks, before.marks)
        XCTAssertEqual(decisions.picks(in: trip), ["c", "a", "b"])
    }

    func testUndoOfAnOrderLeavesLaterPicksOfAnotherTrip() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c"], .yes)
        decisions.reorder(["c", "b", "a"])
        decisions.mark(["other"], .yes)
        XCTAssertEqual(decisions.undo(in: ["a", "b", "c"])?.act, .order)
        XCTAssertEqual(decisions.order, ["a", "b", "c", "other"])
    }

    func testUndoOfASharedStepTakesBackOnlyThisSide() {
        var decisions = Decisions()
        decisions.mark(["a", "other"], .yes)
        XCTAssertEqual(decisions.undo(in: ["a"])?.ids, ["a"])
        XCTAssertEqual(decisions.order, ["other"])
        XCTAssertEqual(decisions.undo(in: ["other"])?.ids, ["other"])
    }

    func testStacksByHandCanBeUndone() {
        var decisions = Decisions()
        decisions.group([["a", "b"], ["c"]], as: .split)
        XCTAssertEqual(decisions.groups["a"], decisions.groups["b"])
        XCTAssertNotEqual(decisions.groups["a"], decisions.groups["c"])
        XCTAssertEqual(decisions.undo(in: all)?.act, .split)
        XCTAssertEqual(decisions.groups, [:])
    }

    func testAnotherPhoneFindsItsPhotosAgain() {
        var decisions = Decisions()
        decisions.mark(["a", "b"], .yes); decisions.mark(["c"], .no); decisions.group([["a", "c"]], as: .join)
        decisions.name(["a": "cloud-a", "c": "cloud-c"])
        decisions.rename(["a": "new-a", "c": "new-c"])
        XCTAssertEqual(decisions.order, ["new-a", "b"])
        XCTAssertEqual(decisions["new-c"], .no)
        XCTAssertEqual(decisions.groups["new-a"], decisions.groups["new-c"])
        XCTAssertEqual(decisions.cloud, ["new-a": "cloud-a", "new-c": "cloud-c"])
    }

    func testUndoRestoresAPickToItsPlace() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c"], .yes)
        decisions.toggle("b", .no)
        decisions.undo(in: all)
        XCTAssertEqual(decisions.order, ["a", "b", "c"])
    }

    func testAMarkThatChangesNothingIsNotAStep() {
        var decisions = Decisions()
        decisions.mark(["a"], .yes)
        XCTAssertFalse(decisions.mark(["a"], .yes))
        decisions.undo(in: all)
        XCTAssertEqual(decisions.marks, [:])
    }

    func testReorderLeavesOtherTripsAlone() {
        var decisions = Decisions()
        decisions.mark(["a", "other", "b", "c"], .yes)
        XCTAssertTrue(decisions.reorder(["c", "a", "b"]))
        XCTAssertEqual(decisions.order, ["c", "other", "a", "b"])
        decisions.undo(in: all)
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
        XCTAssertEqual(loaded.state, .good)
        XCTAssertEqual(loaded.decisions.marks, decisions.marks)
        XCTAssertEqual(loaded.decisions.order, ["b", "a"])
        XCTAssertFalse(loaded.decisions.canUndo(in: all))
    }

    func testNoFileIsAFreshStart() throws {
        let loaded = try DecisionFile(url: temporary()).load()
        XCTAssertEqual(loaded.state, .good)
        XCTAssertEqual(loaded.decisions, Decisions())
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func kept(beside url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("damaged") }.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    func testOneBadEntryDoesNotCostTheOthers() throws {
        for bad in [#""maybe""#, "7", "null", #"{"x":1}"#] {
            let url = temporary(), text = #"{"version":1,"marks":{"a":"yes","b":\#(bad),"c":"yes"},"order":["c",5,"a"]}"#
            try write(text, to: url)
            let loaded = try DecisionFile(url: url).load()
            XCTAssertEqual(loaded.state, .partial(1), bad)
            XCTAssertEqual(loaded.decisions.marks, ["a": .yes, "c": .yes])
            XCTAssertEqual(loaded.decisions.order, ["c", "a"])
            XCTAssertEqual(try kept(beside: url), [text], "the original is kept")
        }
    }

    func testADamagedFileIsRestoredFromTheSecondCopy() async throws {
        let url = temporary(), file = DecisionFile(url: url)
        var decisions = Decisions()
        decisions.mark(["a", "b"], .yes)
        try await file.save(decisions)
        let whole = try String(contentsOf: url, encoding: .utf8), half = String(whole.prefix(whole.count / 2))
        for damaged in ["not json", "", half] {
            try write(damaged, to: url)
            let loaded = try file.load()
            XCTAssertEqual(loaded.state, .restored)
            XCTAssertEqual(loaded.decisions.order, ["a", "b"])
        }
        XCTAssertEqual(try kept(beside: url).sorted(), ["", half, "not json"].sorted())
        try write("broken", to: file.copy)
        XCTAssertEqual(try file.load().state, .lost)
        XCTAssertTrue(try kept(beside: url).contains("broken"))
    }

    private func allow(_ mode: Int, _ url: URL) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }

    @MainActor private func eventually(_ what: String, _ test: () throws -> Bool) async throws {
        for _ in 0..<60 {
            if try test() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail(what)
    }

    @MainActor func testAFileThatCannotBeReadForAMomentIsReadLater() async throws {
        let url = temporary()
        try write(#"{"version":1,"marks":{"a":"yes"},"order":["a"]}"#, to: url)
        try allow(0, url)
        let model = PocketModel(file: DecisionFile(url: url), pauses: [.milliseconds(100)])
        XCTAssertTrue(model.isWaitingForFile)
        model.change { $0.mark(["b"], .yes) }
        XCTAssertTrue(model.isUnsaved, "said at once")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "not moved, not overwritten")
        try allow(0o600, url)
        try await eventually("both picks are on disk") { try DecisionFile(url: url).load().decisions.order == ["a", "b"] }
        XCTAssertEqual(model.decisions.order, ["a", "b"])
        XCTAssertFalse(model.isUnsaved)
    }

    @MainActor func testAFailedSaveIsTriedAgain() async throws {
        let url = temporary(), folder = url.deletingLastPathComponent()
        let model = PocketModel(file: DecisionFile(url: url), pauses: [.milliseconds(100)])
        model.change { $0.mark(["a"], .yes) }
        try await eventually("first save") { try DecisionFile(url: url).load().decisions.order == ["a"] }
        try allow(0o500, folder)
        model.change { $0.mark(["b"], .yes) }
        try await eventually("the app says it is not saved") { model.isUnsaved }
        try allow(0o700, folder)
        try await eventually("saved without another change") { try DecisionFile(url: url).load().decisions.order == ["a", "b"] }
        try await eventually("and says so") { !model.isUnsaved }
    }

    func testTheOrderNeverContradictsTheMarks() throws {
        let saved = #"{"version":1,"marks":{"a":"yes","b":"no","c":"yes"},"order":["b","c","c","ghost"]}"#
        XCTAssertEqual(try JSONDecoder().decode(Decisions.self, from: Data(saved.utf8)).order, ["c", "a"])
    }
}

final class HoldTests: XCTestCase {
    private let width = 402.0

    /// Plays a thumb and returns the hold, and the shot in view when the last movement began.
    private func play(_ thumb: Thumb, count: Int, meantAt cut: Int? = nil) -> (hold: HoldGesture, meant: Int) {
        var hold = HoldGesture(count: count, first: 0, start: thumb.samples[0].point, width: width), meant = 0
        for (index, sample) in thumb.samples.enumerated() {
            if index == cut { meant = hold.index }
            hold.move(to: sample.point, at: sample.time)
        }
        return (hold, meant)
    }

    func testAPushSoonAfterTheFingerCameDownScrolls() {
        var tried = 0
        for rest in stride(from: 0.0, through: 0.6, by: 0.05) {
            for speed in [120.0, 300, 800, 2000] {
                for lean in [-60.0, 0, 60] {
                    for up in [-200.0, 200] {
                        var thumb = Thumb(at: CGPoint(x: 200, y: 500), seed: UInt64(rest * 100 + speed))
                        thumb.rest(rest)
                        thumb.go(dx: lean, dy: up, seconds: 200 / speed)
                        // A finger that has not moved yet cannot be told from one that rests.
                        let early = thumb.samples.last { $0.time < HoldGesture.settled }!
                        guard abs(early.point.y - 500) > 3.5 else { continue }
                        tried += 1
                        let hold = play(thumb, count: 9).hold
                        XCTAssertEqual(hold.phase, .scrolling, "rest \(rest), \(speed) pt/s, lean \(lean)")
                        XCTAssertNil(hold.verdict)
                    }
                }
            }
        }
        print("NOTE \(tried) of \(13 * 24) pushes had begun to show by \(HoldGesture.settled) s")
        XCTAssertGreaterThan(tried, 240)
    }

    func testALookAndThenAStrokeDecides() {
        for look in [0.75, 0.9, 2] {
            for seconds in [0.1, 0.4, 1.2] {
                for (up, verdict) in [(-100.0, Decision.yes), (100, .no)] {
                    var thumb = Thumb(at: CGPoint(x: 200, y: 500), seed: UInt64(look * 100))
                    thumb.rest(look)
                    thumb.go(dx: 8, dy: up, seconds: seconds)
                    XCTAssertEqual(play(thumb, count: 5).hold.verdict, verdict, "look \(look), stroke \(seconds) s")
                }
            }
        }
    }

    func testABlindSlideSidewaysBrowsesAtOnce() {
        var thumb = Thumb(at: CGPoint(x: 100, y: 500), seed: 3)
        thumb.rest(0.35)
        thumb.go(dx: 120, dy: 4, seconds: 0.2)
        thumb.rest(0.2)
        XCTAssertEqual(play(thumb, count: 4).hold.index, 3)
    }

    /// He slides to a shot, looks, and strokes up or down at an angle.
    func testALeaningStrokeMarksTheShotInView() {
        for (degrees, allowed) in [(0.0, 2.0), (10, 2), (20, 2.5), (30, 3)] {
            for count in [3, 6, 12, 22] {
                var wrong = 0, trials = 0
                for start in [50.0, 201, 350] {
                    for seed in 0..<300 {
                        var random = SplitMix(state: UInt64(seed * 77 + count))
                        let room = max(start, width - start) - 28, step = min(40, max(8, room / Double(count - 1)))
                        var thumb = Thumb(at: CGPoint(x: start, y: 500), seed: UInt64(seed + 1))
                        thumb.rest(0.7)
                        thumb.go(dx: (start > 201 ? -1 : 1) * Double.random(in: 0...min(room, step * Double(count - 1)), using: &random),
                                 dy: Double.random(in: -14...14, using: &random), seconds: Double.random(in: 0.25...0.6, using: &random), arc: Double.random(in: -12...12, using: &random))
                        thumb.rest(Double.random(in: 0.15...0.5, using: &random))
                        let cut = thumb.samples.count, up = Bool.random(using: &random) ? -110.0 : 110
                        thumb.go(dx: (Bool.random(using: &random) ? 1 : -1) * 110 * tan(degrees * .pi / 180), dy: up, seconds: Double.random(in: 0.12...0.8, using: &random))
                        let (hold, meant) = play(thumb, count: count, meantAt: cut)
                        XCTAssertEqual(hold.verdict, up < 0 ? .yes : .no)
                        trials += 1
                        if hold.index != meant { wrong += 1 }
                    }
                }
                let share = Double(wrong) * 100 / Double(trials)
                print(String(format: "NOTE lean %.0f°, %d shots: %.1f%% another shot", degrees, count, share))
                XCTAssertLessThan(share, allowed, "lean \(degrees)°, \(count) shots")
            }
        }
    }

    func testEveryShotOfALargeStackIsInReach() {
        for count in [12, 40, 60, 100, 300] {
            for start in [30.0, 201, 372] {
                var seen: Set<Int> = [0]
                var hold = HoldGesture(count: count, first: 0, start: CGPoint(x: start, y: 400), width: width), time = 0.7
                hold.move(to: CGPoint(x: start, y: 400), at: time)
                let far = start > 201 ? 5.0 : width - 5
                for x in stride(from: start, through: far, by: far > start ? 2 : -2) {
                    time += 0.02
                    hold.move(to: CGPoint(x: x, y: 400), at: time)
                    seen.insert(hold.index)
                }
                // Resting at the edge, for as long as it takes.
                var ticks = 0
                while seen.count < count, ticks < count { if hold.runOn() { seen.insert(hold.index) }; ticks += 1 }
                XCTAssertEqual(seen.count, count, "from \(start)")
            }
        }
    }

    func testComingBackIsNeitherAndBrowsesOn() {
        var hold = HoldGesture(count: 3, first: 1, start: CGPoint(x: 200, y: 400), width: 400), time = 0.7
        func go(_ x: Double, _ y: Double) { time += 0.05; hold.move(to: CGPoint(x: x, y: y), at: time) }
        go(200, 400); go(200, 380); go(200, 330)
        XCTAssertEqual(hold.verdict, .yes)
        go(320, 330); XCTAssertEqual(hold.index, 1, "deciding does not flip")
        go(320, 370); XCTAssertNil(hold.verdict, "lifting here marks nothing")
        go(320, 398); XCTAssertEqual(hold.phase, .browsing)
        XCTAssertEqual(hold.index, 1, "the shot stays the same under the finger")
        go(364, 398); XCTAssertEqual(hold.index, 2)
    }

    /// The photo keeps away from the finger where it can and is never small.
    func testTheFingerIsOffThePhoto() {
        var overlaps = 0, total = 0
        for size in [CGSize(width: 402, height: 778), CGSize(width: 375, height: 647), CGSize(width: 750, height: 382), CGSize(width: 834, height: 1150)] {
            for ratio in [4.0 / 3, 3.0 / 4, 1] {
                for x in stride(from: 0.1, through: 0.9, by: 0.2) {
                    for y in stride(from: 0.25, through: 0.85, by: 0.1) {
                        let finger = CGPoint(x: size.width * x, y: size.height * y)
                        let layout = HoldLayout(size: size, ratio: ratio, finger: finger), screen = CGRect(origin: .zero, size: size)
                        XCTAssertTrue(screen.contains(layout.photo) && screen.contains(layout.caption), "\(size) \(ratio) \(finger)")
                        XCTAssertEqual(layout.photo.width / layout.photo.height, ratio, accuracy: 0.01)
                        total += 1
                        if layout.photo.contains(finger) { overlaps += 1 }
                    }
                }
            }
        }
        print("NOTE the finger is on the photo in \(overlaps) of \(total) places")
        XCTAssertLessThan(Double(overlaps) / Double(total), 0.35)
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

    func testTheViewerStaysOnItsPhotoWhenStacksChange() {
        let whole = stack("a", 4), next = Stack(photos: [photo("b0", seconds: 60), photo("b1", seconds: 61)])
        let viewer = Viewer(scenes: [whole, next], photo: "a2")
        XCTAssertEqual(viewer.shot, 2)
        viewer.update([Stack(photos: Array(whole.photos[..<2])), Stack(photos: Array(whole.photos[2...])), next])
        XCTAssertEqual([viewer.scene, viewer.shot], [1, 0]); XCTAssertEqual(viewer.photo.id, "a2")
        viewer.update([Stack(photos: Array(whole.photos[..<2])), next], showing: nil)
        XCTAssertEqual(viewer.photo.id, "b0", "a photo that is gone gives way to the next one taken")
        viewer.update([whole, next], showing: "b1")
        XCTAssertEqual(viewer.photo.id, "b1")
        XCTAssertFalse(viewer.update([]))
    }

    func testMarksAreAboutTheShotATileShows() {
        let whole = stack("a", 3)
        var decisions = Decisions()
        decisions.mark([whole.cover(decisions).id], .no)
        XCTAssertEqual(whole.cover(decisions).id, "a1", "the next shot comes up")
        XCTAssertNil(whole.decision(decisions))
        decisions.mark(["a2"], .yes)
        XCTAssertEqual(whole.cover(decisions).id, "a2")
        decisions.mark(["a1"], .yes)
        decisions.mark([whole.cover(decisions).id], nil)
        XCTAssertEqual(decisions["a2"], .yes, "one tap clears one shot")
    }

    func testALonePhotoCannotBeAPair() {
        let viewer = Viewer(scenes: [stack("a", 1)], scene: 0, shot: 0)
        viewer.togglePair(); XCTAssertFalse(viewer.isPair)
    }
}
