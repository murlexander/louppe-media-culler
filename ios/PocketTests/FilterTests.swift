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

    private func result(_ filter: GridFilter, _ marks: [String: Decision] = [:], settled: [String: Decision]? = nil, of photos: [Photo]? = nil) -> Filtered {
        Filtered(photos ?? card, filter, marks: marks, settled: settled ?? marks)
    }
    private func ids(_ filter: GridFilter, _ marks: [String: Decision] = [:], settled: [String: Decision]? = nil) -> [String] { result(filter, marks, settled: settled).shown.map(\.id) }

    func testNothingChosenIsEverythingInItsOrder() {
        XCTAssertEqual(ids(GridFilter(), ["p1": .no]), ["p1", "p2", "r", "j", "v1", "v2"])
        XCTAssertFalse(GridFilter().isOn)
    }

    func testPhotosAndVideos() {
        XCTAssertEqual(ids(GridFilter(what: .photos)), ["p1", "p2", "r", "j"])
        XCTAssertEqual(ids(GridFilter(what: .videos)), ["v1", "v2"])
    }

    /// A pair is one photo and counts once, as a pair. The three types add up to all photos.
    func testAPairIsNeitherRAWOnlyNorJPEGOnly() {
        XCTAssertEqual(ids(GridFilter(what: .kind(pair))), ["p1", "p2"])
        XCTAssertEqual(ids(GridFilter(what: .kind(raw))), ["r"])
        XCTAssertEqual(ids(GridFilter(what: .kind(jpeg))), ["j"])
        let counts = result(GridFilter()).counts
        XCTAssertEqual(counts.kinds, [pair: 2, raw: 1, jpeg: 1, mov: 2])
        XCTAssertEqual(counts.photos, 4, "2 and 1 and 1")
        XCTAssertEqual([pair, raw, jpeg].map { $0.name(besidePairs: true) }, ["RAW + JPEG", "RAW only", "JPEG only"])
        XCTAssertEqual([raw, jpeg].map { $0.name(besidePairs: false) }, ["RAW", "JPEG"], "without pairs there is nothing to tell apart")
    }

    func testMarks() {
        let marks: [String: Decision] = ["p1": .yes, "r": .no, "v1": .yes]
        XCTAssertEqual(ids(GridFilter(mark: .unmarked), marks), ["p2", "j", "v2"])
        XCTAssertEqual(ids(GridFilter(mark: .yes), marks), ["p1", "v1"])
        XCTAssertEqual(ids(GridFilter(mark: .no), marks), ["r"])
        XCTAssertEqual(ids(GridFilter(what: .videos, mark: .yes), marks), ["v1"])
    }

    /// The number at a choice is what a tap on it shows, whatever else is chosen.
    func testEveryCountIsWhatATapShows() {
        let marks: [String: Decision] = ["p1": .yes, "r": .no, "v1": .yes, "j": .no]
        let whats: [GridFilter.What] = [.all, .photos, .videos, .kind(pair), .kind(raw), .kind(jpeg), .kind(mov)]
        for what in whats {
            for mark in [nil] + GridFilter.Mark.allCases.map(Optional.some) {
                let counts = result(GridFilter(what: what, mark: mark), marks).counts
                XCTAssertEqual(counts.matching, ids(GridFilter(what: what, mark: mark), marks).count)
                XCTAssertEqual(counts.total, 6)
                XCTAssertEqual(counts.photos, ids(GridFilter(what: .photos, mark: mark), marks).count)
                XCTAssertEqual(counts.videos, ids(GridFilter(what: .videos, mark: mark), marks).count)
                for kind in [pair, raw, jpeg, mov] { XCTAssertEqual(counts.kinds[kind, default: 0], ids(GridFilter(what: .kind(kind), mark: mark), marks).count) }
                for other in GridFilter.Mark.allCases { XCTAssertEqual(counts.marks[other, default: 0], ids(GridFilter(what: what, mark: other), marks).count) }
            }
        }
    }

    func testOnlyWhatIsThereIsOffered() {
        func counts(_ kinds: FileKind...) -> FilterCounts { result(GridFilter(), of: kinds.enumerated().map { photo("\($0.offset)", $0.element) }).counts }
        XCTAssertFalse(counts(jpeg, jpeg).offersMedia)
        XCTAssertEqual(counts(jpeg, jpeg).offeredKinds, [], "one type is no choice")
        XCTAssertTrue(counts(pair, mov).offersMedia)
        XCTAssertEqual(counts(pair, mov).offeredKinds, [], "his card: a menu of one type would change nothing")
        XCTAssertEqual(counts(mp4, jpeg, raw, mov, pair).offeredKinds, [pair, raw, jpeg, mov, mp4])
        XCTAssertEqual(result(GridFilter(mark: .no)).counts.offeredKinds, [pair, raw, jpeg], "a choice stays in place at a count of 0")
        XCTAssertTrue(result(GridFilter(mark: .no)).counts.offersMedia)
    }

    func testAMarkTakesNoPhotoAway() {
        let after: [String: Decision] = ["p2": .yes]
        let new = result(GridFilter(mark: .unmarked), after, settled: [:])
        XCTAssertEqual(new.shown.count, 6, "it stays where it is")
        XCTAssertEqual(new.counts.matching, 5, "and is not counted as unmarked")
        XCTAssertEqual(ids(GridFilter(mark: .yes), [:], settled: ["p1": .yes]), ["p1"], "a Yes taken back stays as well")
    }

    func testASecondTapGoesBack() {
        var filter = GridFilter()
        filter.toggle(.videos); filter.toggle(.yes)
        XCTAssertEqual(filter, GridFilter(what: .videos, mark: .yes))
        filter.toggle(.kind(pair))
        XCTAssertEqual(filter.what, .kind(pair), "one kind at a time")
        filter.toggle(.kind(pair)); filter.toggle(.yes)
        XCTAssertFalse(filter.isOn)
    }

    func testNames() {
        XCTAssertEqual(GridFilter(what: .videos).name(besidePairs: true), "Videos")
        XCTAssertEqual(GridFilter(mark: .yes).name(besidePairs: true), "Marked Yes")
        XCTAssertEqual(GridFilter(what: .videos, mark: .unmarked).name(besidePairs: true), "Unmarked videos")
        XCTAssertEqual(GridFilter(what: .kind(raw), mark: .no).name(besidePairs: true), "RAW only marked No")
        for (type, name) in ["jpg": "JPEG", "JPEG": "JPEG", "hif": "HEIF", "heic": "HEIF", "png": "PNG", "mov": "MOV", "mp4": "MP4"] { XCTAssertEqual(FileKind.name(ofType: type), name) }
    }

    @MainActor func testTheImportSaysWhatTheFilterHides() {
        XCTAssertNil(ImportSheet.hidden(0, of: 4))
        XCTAssertEqual(ImportSheet.hidden(3, of: 4), "The filter hides 3 of them in the grid.")
        XCTAssertEqual(ImportSheet.hidden(4, of: 4), "The filter hides all of them in the grid.")
    }
}

@MainActor final class ScanTests: XCTestCase {
    private func source(_ photos: [Photo], card: String? = nil) -> Source { Source(id: "test", kind: card.map(Source.Kind.card) ?? .album("test"), title: "", dates: "", photos: photos) }
    private func shown(_ scan: Scan) -> [String] { scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.id) }

    func testEveryPhotoStandsAloneInTimeOrder() {
        var decisions = Decisions()
        decisions.group([["0", "1"]], as: .join)
        let photos = (0..<50).map { photo("\($0)", minutes: Double($0) * 60) }
        let scan = Scan(source: source(photos), decisions: decisions)
        XCTAssertEqual(shown(scan), photos.map(\.id))
        XCTAssertTrue(scan.days.flatMap(\.stacks).allSatisfy { $0.count == 1 }, "stacks made by hand wait until grouping is on")
        XCTAssertGreaterThan(scan.days.count, 1)
        scan.isGrouped = true
        XCTAssertEqual(scan.days[0].stacks[0].photos.map(\.id), ["0", "1"])
        scan.isGrouped = false
        XCTAssertEqual(scan.days[0].stacks[0].photos.map(\.id), ["0"])
    }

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

    func testPhotosFoundWhileListingObeyTheFilter() {
        let scan = Scan(source: source([photo("a", pair)], card: "x"), decisions: Decisions())
        scan.filter.toggle(.videos)
        XCTAssertEqual(shown(scan), [])
        scan.update(source([photo("a", pair), photo("b", minutes: 1, mov)], card: "x"))
        XCTAssertEqual(shown(scan), ["b"])
    }

    /// A full card opens straight into tiles.
    func testWithoutGroupingNothingIsReadFromACard() async {
        let card = ScriptedCard(Shots.pairs(8)), session = CardSession(card)
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(session.source.photos.map(\.files), Array(repeating: pair, count: 8), "with both files, though one came later")
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), analyzer = Analyzer(folder: folder), before = card.reads.count
        let scan = Scan(source: session.source, decisions: Decisions())
        await scan.read(with: analyzer)
        XCTAssertEqual(card.reads.count, before)
        XCTAssertNil(scan.progress)
        let known = await analyzer.known(session.photos)
        XCTAssertTrue(known.isEmpty)
        scan.isGrouped = true
        await scan.read(with: analyzer)
        // The pictures may be kept from an earlier run, so the readings tell and not the reads of the card.
        let read = await analyzer.known(session.photos)
        XCTAssertEqual(read.count, 8, "grouping reads them")
        XCTAssertNil(scan.progress)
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

    func testTheChosenTypeCanAlwaysBeLeft() {
        let heif = FileKind(still: "HEIF")
        let scan = Scan(source: source([photo("a", heif), photo("b", minutes: 1, jpeg)]), decisions: Decisions())
        scan.filter.toggle(.kind(heif))
        scan.update(source([photo("b", minutes: 1, jpeg)]))
        XCTAssertEqual(scan.filter.what, .kind(heif))
        XCTAssertTrue(scan.counts.offeredKinds.contains(heif), "the menu that holds it stays")
        scan.filter = GridFilter()
        XCTAssertEqual(scan.counts.offeredKinds, [])
    }

    /// Of two questions to Photos the later one counts, though its answer comes first.
    func testALateAnswerAboutTypesIsDropped() async {
        let scan = Scan(source: source([photo("a"), photo("b", minutes: 1)]), decisions: Decisions()), gate = Gate()
        let first = Task { await scan.readKinds { _ in await gate.wait(); return ["a": jpeg, "b": jpeg] } }
        await gate.reached()
        await scan.readKinds { _ in ["a": raw, "b": jpeg] }
        await gate.open()
        await first.value
        XCTAssertEqual(scan.counts.kinds, [raw: 1, jpeg: 1])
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

/// The hold among photos that stand alone.
final class RowTests: XCTestCase {
    private let width: CGFloat = 440

    private func hold(at x: CGFloat, count: Int = 3000, first: Int = 1500) -> HoldGesture {
        var hold = HoldGesture(count: count, first: first, start: CGPoint(x: x, y: 500), width: width, isRow: true)
        hold.move(to: CGPoint(x: x, y: 500), at: 0.7)
        return hold
    }

    /// The travel to the next photo in one direction, and then back to the first one.
    private func travel(from x: CGFloat, _ direction: CGFloat) -> (out: CGFloat, back: CGFloat) {
        var hold = hold(at: x), way: CGFloat = 0
        while hold.index == 1500, way < 100 { way += 0.5; hold.move(to: CGPoint(x: x + way * direction, y: 500), at: 1) }
        XCTAssertEqual(hold.index, 1500 + Int(direction))
        let out = way
        while hold.index != 1500, way > -50 { way -= 0.5; hold.move(to: CGPoint(x: x + way * direction, y: 500), at: 1.2) }
        return (out, out - way)
    }

    func testBackIsAsNearAsForward() {
        // The middle of every tile, from two columns to nine.
        for columns in [2, 3, 4, 6, 9] {
            for column in 0..<columns {
                let x = width * (CGFloat(column) + 0.5) / CGFloat(columns)
                let back = travel(from: x, -1), on = travel(from: x, 1)
                XCTAssertEqual(back.out, on.out, accuracy: 0.6, "from \(x)")
                XCTAssertEqual(back.back, on.back, accuracy: 0.6)
                XCTAssertLessThan(on.out, 20)
                XCTAssertGreaterThan(on.out, 5, "tremor flips nothing")
                XCTAssertGreaterThan(x - back.out, 0, "within the screen")
            }
        }
    }

    func testTheRowEndsWhereThePhotosEnd() {
        var hold = hold(at: 220, count: 5, first: 3)
        hold.move(to: CGPoint(x: 400, y: 500), at: 1)
        XCTAssertEqual(hold.index, 4)
        for _ in 0..<40 { hold.move(to: CGPoint(x: 435, y: 500), at: 2); _ = hold.runOn() }
        XCTAssertEqual(hold.index, 4, "it does not begin again at the first")
        hold.move(to: CGPoint(x: 435 - 19, y: 500), at: 3)
        XCTAssertEqual(hold.index, 3, "and turns around at once")
    }

    func testTheEdgeRunsOnSlowlyFirst() {
        for (x, direction) in [(5.0, -1), (435, 1)] {
            var hold = hold(at: 220)
            hold.move(to: CGPoint(x: x, y: 500), at: 1)
            let reached = hold.index
            _ = hold.runOn(); _ = hold.runOn()
            XCTAssertEqual(hold.index, reached, "a short touch of the edge brings none")
            _ = hold.runOn()
            XCTAssertEqual(hold.index, reached + direction)
            for _ in 0..<40 { _ = hold.runOn() }
            XCTAssertGreaterThan(abs(hold.index - reached), 25, "a long one goes far")
        }
    }

    func testAStrokeMarksThePhotoInView() {
        for lean in [-10.0, 0, 10] {
            for (up, verdict) in [(-110.0, Decision.yes), (110, .no)] {
                var thumb = Thumb(at: CGPoint(x: 220, y: 500), seed: 9)
                thumb.rest(0.8); thumb.go(dx: 50, dy: 0, seconds: 0.3); thumb.rest(0.4)
                let cut = thumb.samples.count
                thumb.go(dx: lean, dy: up, seconds: 0.3)
                var hold = HoldGesture(count: 200, first: 100, start: CGPoint(x: 220, y: 500), width: width, isRow: true), seen = 0
                for (index, sample) in thumb.samples.enumerated() {
                    if index == cut { seen = hold.index }
                    hold.move(to: sample.point, at: sample.time)
                }
                XCTAssertGreaterThan(seen, 100)
                XCTAssertEqual(hold.index, seen)
                XCTAssertEqual(hold.verdict, verdict)
            }
        }
    }

    func testBothSidesAreMadeReadyAndNothingFar() {
        XCTAssertEqual(HoldPictures.window(around: 1500, count: 3000, reach: 2), [1500, 1501, 1499, 1502, 1498])
        XCTAssertEqual(HoldPictures.window(around: 0, count: 3000, reach: 2), [0, 1, 2])
        XCTAssertEqual(HoldPictures.window(around: 2, count: 3, reach: 2), [2, 1, 0])
        XCTAssertEqual(HoldPictures.window(around: 1500, count: 3000).count, 9)
    }
}

@MainActor final class GridPlaceTests: XCTestCase {
    /// Through a filter with few photos and back, to the very same place.
    func testThePlaceSurvivesTheFilters() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene), grid = GridController(density: 2)
        window.rootViewController = grid
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let photos = (0..<400).map { photo("\($0)", minutes: Double($0), $0 % 50 == 0 ? mov : pair) }
        let scan = Scan(source: Source(id: "x", kind: .album("x"), title: "", dates: "", photos: photos), decisions: Decisions())
        func show() { grid.update(days: scan.days, decisions: Decisions(), focus: nil) }
        func top() -> CGFloat { grid.collectionView.contentOffset.y + grid.collectionView.adjustedContentInset.top }
        show()
        scan.filter.toggle(.videos); show()
        scan.filter = GridFilter(); show()
        XCTAssertEqual(top(), 0, accuracy: 1, "from the top, back to the top")
        grid.reveal("230", animated: false)
        let place = top()
        XCTAssertGreaterThan(place, 500)
        scan.filter.toggle(.videos); show()
        XCTAssertLessThan(top(), place)
        scan.filter.toggle(.photos); show()
        XCTAssertEqual(grid.collectionView.indexPathsForVisibleItems.isEmpty, false)
        scan.filter = GridFilter(); show()
        XCTAssertEqual(top(), place, accuracy: 1)
    }
}
