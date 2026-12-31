import XCTest
@testable import Louppe

private let start = Date(timeIntervalSince1970: 1_767_225_600 + 12 * 3600)

private func photo(_ id: String, seconds: Double = 0, screenshot: Bool = false) -> Photo {
    Photo(id: id, date: start + seconds, isScreenshot: screenshot)
}

final class StackTests: XCTestCase {
    private let stacker = Stacker(similarity: 1)

    /// Prints on a line: the distance between two photos is the difference of their values.
    private func readings(_ values: [String: Float]) -> [String: PhotoReading] {
        values.mapValues { PhotoReading(kind: .camera, print: [$0] + Array(repeating: 0, count: 15)) }
    }

    private func ids(_ stacks: [Stack]) -> [[String]] { stacks.map { $0.photos.map(\.id) } }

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

    func testAPickIsNeverHidden() {
        XCTAssertEqual(apply(.all, yes: "receipt").shown.map(\.id), ["camera", "receipt", "unread"])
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
        decisions.mark(["b"], .yes)
        XCTAssertEqual(decisions.order, ["b"])
        XCTAssertEqual(decisions.undo(in: all), .init(act: .yes, ids: ["b"]))
        XCTAssertEqual(decisions["b"], .no)
        decisions.undo(in: all)
        XCTAssertEqual(decisions.marks, [:])
        XCTAssertFalse(decisions.canUndo(in: all))
        XCTAssertNil(decisions.undo(in: all))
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
        let model = LouppeModel(file: DecisionFile(url: url), pauses: [.milliseconds(100)])
        XCTAssertTrue(model.isWaitingForFile)
        model.change { $0.mark(["b"], .yes) }
        XCTAssertTrue(model.isUnsaved, "said at once")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "not moved, not overwritten")
        try allow(0o600, url)
        try await eventually("both picks are on disk") { try DecisionFile(url: url).load().decisions.order == ["a", "b"] }
        XCTAssertEqual(model.decisions.order, ["a", "b"])
        try await eventually("and says so") { !model.isUnsaved }
        // A mark before the app has read anything: the file is read first, and nothing in it is lost.
        let early = LouppeModel(file: DecisionFile(url: url), isEarly: true)
        early.change { $0.mark(["c"], .yes) }
        try await eventually("all three are on disk") { try DecisionFile(url: url).load().decisions.order == ["a", "b", "c"] }
    }

    @MainActor func testAFailedSaveIsTriedAgain() async throws {
        let url = temporary(), folder = url.deletingLastPathComponent()
        let model = LouppeModel(file: DecisionFile(url: url), pauses: [.milliseconds(100)])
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

@MainActor final class ViewerTests: XCTestCase {
    private func stack(_ name: String, _ count: Int) -> Stack { Stack(photos: (0..<count).map { photo("\(name)\($0)", seconds: Double($0)) }) }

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
}

/// Home draws what it showed last time before Photos is read. That is a picture and nothing to open by.
final class HomeMemoryTests: XCTestCase {
    private let day = 86_400.0

    /// A trip of Photos over these days, the first of them at midday.
    private func trip(_ id: String, days: ClosedRange<Double>, photos: Int = 12) -> Source {
        let first = start + days.lowerBound * day, last = start + days.upperBound * day
        let all = (0..<photos).map { Photo(id: "\(id)-\($0)", date: first + (last.timeIntervalSince(first)) * Double($0) / Double(photos - 1)) }
        return Source(id: "trip-" + id, kind: .trip(DateInterval(start: first, end: last)), title: id, dates: "", photos: all)
    }

    func testAStaleTripOpensItselfOrNothing() {
        let oslo = trip("oslo", days: 40...44), rome = trip("rome", days: 20...26), bern = trip("bern", days: 1...3)
        let remembered = [oslo, rome, bern].map(HomeMemory.Trip.init)
        // Since then Oslo was deleted, Rome lost its first day and so has another name, and Lyon came, a day after Oslo ended.
        let lyon = trip("lyon", days: 45...50), romeNow = trip("rome-later", days: 21...26, photos: 9)
        let now = [lyon, romeNow, bern]

        XCTAssertNil(remembered[0].now(among: now, isWhole: true), "a deleted trip opens nothing, also not the one in its place on Home")
        XCTAssertEqual(remembered[1].now(among: now, isWhole: true)?.photos, romeNow.photos, "the grid has the photos of Photos, not the remembered number")
        XCTAssertNil(remembered[1].now(among: now, isWhole: false), "known by its days only when no older trip can be the one")
        XCTAssertEqual(remembered[2].now(among: now, isWhole: false)?.id, bern.id)

        // A trip that reaches into the days of a deleted one is another trip, unless it holds half of them.
        XCTAssertNil(remembered[0].now(among: [trip("late", days: 43...60)], isWhole: true))
        XCTAssertEqual(remembered[0].now(among: [trip("late", days: 43...60), trip("early", days: 39...42.5)], isWhole: true)?.id, "trip-early")

        // An album is asked for by the name Photos gave it, whatever was remembered about it.
        let album = PhotoLibrary.Album(id: "album-1", title: "Then", count: 30, cover: "gone", canAdd: true, end: start)
        XCTAssertEqual(HomeMemory.Album(album).album, album)
    }
}
