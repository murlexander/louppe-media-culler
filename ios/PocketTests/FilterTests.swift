import SwiftUI
import XCTest
@testable import Pocket

private let start = Date(timeIntervalSince1970: 1_767_225_600 + 9 * 3600)

private func photo(_ id: String, minutes: Double = 0, _ files: FileKind? = nil, screenshot: Bool = false) -> Photo {
    var photo = Photo(id: id, date: start + minutes * 60, isScreenshot: screenshot, isVideo: files?.video != nil)
    photo.files = files
    return photo
}

private let pair = FileKind(hasRaw: true, still: "JPEG"), raw = FileKind(hasRaw: true), jpeg = FileKind(still: "JPEG"), mov = FileKind(video: "MOV"), mp4 = FileKind(video: "MP4")

final class GridFilterTests: XCTestCase {
    /// Two pairs, a RAW, a JPEG and two videos.
    private let card = [photo("p1", pair), photo("p2", pair), photo("r", raw), photo("j", jpeg), photo("v1", mov), photo("v2", mov)]

    private func result(_ filter: GridFilter, _ marks: [String: Decision] = [:], settled: [String: Decision]? = nil) -> Filtered {
        Filtered(card, filter, marks: marks, settled: settled ?? marks)
    }
    private func ids(_ filter: GridFilter, _ marks: [String: Decision] = [:], settled: [String: Decision]? = nil) -> [String] { result(filter, marks, settled: settled).shown.map(\.id) }

    func testMarks() {
        let marks: [String: Decision] = ["p1": .yes, "r": .no, "v1": .yes]
        XCTAssertEqual(ids(GridFilter(mark: .unmarked), marks), ["p2", "j", "v2"])
        XCTAssertEqual(ids(GridFilter(mark: .yes), marks), ["p1", "v1"])
        XCTAssertEqual(ids(GridFilter(mark: .no), marks), ["r"])
        XCTAssertEqual(ids(GridFilter(what: .videos, mark: .yes), marks), ["v1"])
    }
}

@MainActor final class ScanTests: XCTestCase {
    private func source(_ photos: [Photo], card: String? = nil) -> Source { Source(id: "test", kind: card.map(Source.Kind.card) ?? .album("test"), title: "", dates: "", photos: photos) }
    private func shown(_ scan: Scan) -> [String] { scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.id) }

    func testAPhotoLeavesTheFilterOnlyWhenTheViewerIsLeft() {
        var decisions = Decisions()
        let scan = Scan(source: source((0..<5).map { photo("\($0)", minutes: Double($0)) }), decisions: decisions)
        scan.filter.toggle(.unmarked)
        decisions.mark(["1"], .yes); scan.take(decisions)
        decisions.mark(["2"], .no); scan.take(decisions)
        XCTAssertEqual(shown(scan), ["0", "1", "2", "3", "4"])
        XCTAssertEqual(scan.counts.matching, 3)
        scan.settle()
        XCTAssertEqual(shown(scan), ["0", "3", "4"])
    }

    func testUndoReachesAPhotoTheFilterHides() {
        var decisions = Decisions()
        decisions.mark(["1"], .yes)
        let scan = Scan(source: source((0..<3).map { photo("\($0)", minutes: Double($0)) }), decisions: decisions)
        scan.filter.toggle(.unmarked)
        XCTAssertEqual(shown(scan), ["0", "2"])
        XCTAssertEqual(decisions.undo(in: scan.ids)?.ids, ["1"])
        scan.take(decisions)
        XCTAssertEqual(shown(scan), ["0", "1", "2"], "it is unmarked again")
        decisions.mark(["1"], .no); scan.take(decisions)
        XCTAssertEqual(shown(scan), ["0", "1", "2"], "and stays when it is marked once more")
        scan.filter = GridFilter()
        scan.filter.toggle(.no)
        XCTAssertEqual(shown(scan), ["1"])
    }
}

/// What a mark, a reading and a change of the source may do to the grid, and when.
@MainActor final class SteadyGridTests: XCTestCase {
    private func source(_ photos: [Photo], card: String? = nil) -> Source { Source(id: "test", kind: card.map(Source.Kind.card) ?? .album("test"), title: "", dates: "", photos: photos) }
    private func shown(_ scan: Scan) -> [String] { scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.id) }
    private let six = (0..<6).map { photo("\($0)", minutes: Double($0)) }

    /// Knows two receipts among the six, as after a reading of the trip.
    private func analyzer() throws -> Analyzer {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let readings = Dictionary(uniqueKeysWithValues: six.map { ($0.id, PhotoReading(kind: ["3", "5"].contains($0.id) ? .receipt : .camera, print: [])) })
        try PropertyListEncoder().encode(readings).write(to: folder.appending(path: "2026-1"))
        return Analyzer(folder: folder)
    }

    func testAMarkInTheViewerRemovesNothingThatWasReadMeanwhile() async throws {
        var decisions = Decisions()
        let scan = Scan(source: source(six), decisions: decisions)
        scan.isTouched = true
        await scan.read(with: try analyzer())
        decisions.mark(["3"], .no); scan.take(decisions)
        XCTAssertEqual(shown(scan), six.map(\.id), "3 and 5 stay while the viewer is open")
        scan.isTouched = false
        let isRead = await waitUntil { self.shown(scan) == ["0", "1", "2", "4"] }
        XCTAssertTrue(isRead, "and leave after it")
    }

    func testASecondQuickTapFindsTheSameTile() async throws {
        var decisions = Decisions()
        let scan = Scan(source: source(six), decisions: decisions)
        decisions.mark(["1"], .yes); scan.take(decisions)
        await scan.read(with: try analyzer())
        XCTAssertEqual(shown(scan), six.map(\.id), "nothing moves right after a mark")
        let isRead = await waitUntil { self.shown(scan) == ["0", "1", "2", "4"] }
        XCTAssertTrue(isRead)
    }

    func testAChangedSourceTakesNoPhotoFromView() async {
        let scan = Scan(source: source([photo("a", raw), photo("b", minutes: 1, raw), photo("c", minutes: 2, pair)], card: "x"), decisions: Decisions())
        scan.filter.toggle(.kind(raw))
        scan.isTouched = true
        // The JPEG of the first one is found.
        scan.update(source([photo("a", pair), photo("b", minutes: 1, raw), photo("c", minutes: 2, pair)], card: "x"))
        XCTAssertEqual(shown(scan), ["a", "b"])
        scan.update(source([photo("a", pair), photo("c", minutes: 2, pair)], card: "x"))
        XCTAssertEqual(shown(scan), ["a"], "but one that is gone from the card is gone")
        scan.isTouched = false
        XCTAssertEqual(shown(scan), [])
    }

    // MARK: One reading at a time

    /// A card of eight, whose first picture is held back until the gate opens. Its names are new each
    /// time, or the pictures would be known from an earlier run.
    private func slowCard() async -> (scan: Scan, analyzer: Analyzer, photos: [Photo], gate: Gate) {
        let name = String(UUID().uuidString.prefix(6)), gate = Gate()
        let card = ScriptedCard((0..<8).map { ("DCIM/\(name)\($0).JPG", Shots.jpeg(0.1 * Double($0), width: 900, height: 600, date: "2026:12:04 12:4\($0):06")) }), session = CardSession(card)
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        // After the list, which reads the dates.
        card.before = { moment, _ in if case .read = moment { await gate.wait() } }
        let scan = Scan(source: session.source, decisions: Decisions(), isGrouped: true)
        session.isShown = true
        sessions.append(session)
        return (scan, Analyzer(folder: URL.temporaryDirectory.appending(path: UUID().uuidString)), session.photos, gate)
    }
    private var sessions: [CardSession] = []

    func testGroupingSwitchedOffReadsNoFurther() async {
        let (scan, analyzer, photos, gate) = await slowCard()
        // As after a change of the card: no task of the screen owns this one.
        let reading = Task { await scan.read(with: analyzer) }
        await gate.reached()
        XCTAssertNotNil(scan.progress)
        scan.isGrouped = false
        await gate.open()
        await reading.value
        let known = await waitForQuiet(analyzer, photos)
        XCTAssertLessThan(known, 8)
        XCTAssertNil(scan.progress)
    }

    func testACancelledRequestLeavesTheReadingAlone() async {
        let (scan, analyzer, photos, gate) = await slowCard()
        let reading = Task { await scan.read(with: analyzer) }
        await gate.reached()
        let late = Task { withUnsafeCurrentTask { $0?.cancel() }; await scan.read(with: analyzer) }
        await late.value
        XCTAssertNotNil(scan.progress, "it still goes on")
        await gate.open()
        await reading.value
        let known = await waitForQuiet(analyzer, photos)
        XCTAssertEqual(known, 8)
        XCTAssertNil(scan.progress)
    }

    /// How many are known once no more come.
    private func waitForQuiet(_ analyzer: Analyzer, _ photos: [Photo]) async -> Int {
        var last = -1
        while true {
            let now = await analyzer.known(photos).count
            if now == last { return now }
            last = now
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}

/// Holds back whoever waits until it is opened.
private actor Gate {
    private var isOpen = false, waiting: [CheckedContinuation<Void, Never>] = [], arrivals: [CheckedContinuation<Void, Never>] = [], hasArrived = false
    func wait() async {
        hasArrived = true
        for arrival in arrivals { arrival.resume() }
        arrivals = []
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
    func reached() async { if !hasArrived { await withCheckedContinuation { arrivals.append($0) } } }
    func open() { isOpen = true; for one in waiting { one.resume() }; waiting = [] }
}
