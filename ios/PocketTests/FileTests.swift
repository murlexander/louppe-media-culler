import XCTest
@testable import Pocket

/// RAW and JPEG as one photo or as two: the marks belong to the files, whichever way they are seen.
final class FileMarkTests: XCTestCase {
    private func shot(_ number: Int) -> String { "card:DSCF000\(number):20261204100000.\(number)" }
    private func raw(_ number: Int) -> String { shot(number) + "#raw" }
    private func jpeg(_ number: Int) -> String { shot(number) + "#still" }

    private func file(_ name: String) -> CardFile { CardFile(path: "DCIM/100_FUJI/" + name, size: 10, modified: nil)! }
    private func pair(_ number: Int, raw: Bool = true, still: Bool = true) -> CardPhoto {
        CardPhoto(photo: Photo(id: shot(number), date: Date(timeIntervalSince1970: Double(number) * 1000)),
                  raw: raw ? file("DSCF000\(number).RAF") : nil, still: still ? file("DSCF000\(number).JPG") : nil)
    }

    /// Three pairs. Together and apart are the names they are shown under.
    private func pairs() -> Decisions { var decisions = Decisions(); decisions.list([pair(1), pair(2), pair(3)]); return decisions }
    private var together: Set<String> { [shot(1), shot(2), shot(3)] }
    private var apart: Set<String> { Set((1...3).flatMap { [raw($0), jpeg($0)] }) }

    func testNamesOfFiles() {
        XCTAssertEqual(pair(1).separate.map(\.id), [jpeg(1), raw(1)], "the JPEG first")
        XCTAssertEqual(pair(1).separate.map { $0.listed.files }, [FileKind(still: "JPEG"), FileKind(hasRaw: true)])
        XCTAssertEqual(pair(1).separate.map(\.shown.name), ["DSCF0001.JPG", "DSCF0001.RAF"])
        XCTAssertEqual(pair(1).separate.map(\.sharpest.name), ["DSCF0001.JPG", "DSCF0001.RAF"])
        XCTAssertEqual(pair(1, raw: false).separate.map(\.id), [jpeg(1)])
        let video = CardPhoto(photo: Photo(id: "card:DSCF0009:20261204:video", date: .now), video: file("DSCF0009.MOV"))
        XCTAssertEqual(video.separate, [video])
        XCTAssertEqual([shot(1), raw(1), jpeg(1), "A1B2/L0/001"].map(CardPhoto.shot(of:)), [shot(1), shot(1), shot(1), "A1B2/L0/001"])
        XCTAssertEqual(pair(2).separate.map(\.photo.shot), [pair(2).photo, pair(2).photo])
    }

    // MARK: The mark of a shot and those of its files

    func testAMarkOnAShotIsOnBothFiles() {
        var decisions = pairs()
        decisions.mark([shot(1)], .yes)
        decisions.mark([shot(2)], .no)
        XCTAssertEqual([jpeg(1), raw(1), jpeg(2), raw(2), jpeg(3), raw(3)].map { decisions[$0] }, [.yes, .yes, .no, .no, nil, nil])
        XCTAssertEqual(decisions.picks(in: apart), [jpeg(1), raw(1)])
        XCTAssertNil(decisions.onlyYes(of: shot(1)))
    }

    func testAMarkOnAFileIsOnThatFileAlone() {
        for (one, other, kind) in [(jpeg(1), raw(1), CardFile.Kind.still), (raw(1), jpeg(1), .raw)] {
            var decisions = pairs()
            decisions.mark([one], .yes)
            XCTAssertEqual([one, other, shot(1)].map { decisions[$0] }, [.yes, nil, .yes])
            XCTAssertEqual(decisions.onlyYes(of: shot(1)), kind)
            XCTAssertEqual(decisions.picks(in: together), [shot(1)])
            XCTAssertEqual(decisions.picks(in: apart), [one])
        }
    }

    func testOneFileLeavesTheMarkOfItsShot() {
        var decisions = pairs()
        decisions.mark([shot(1)], .yes); decisions.mark([shot(2)], .yes); decisions.mark([shot(3)], .yes)
        decisions.mark([raw(2)], .no)
        XCTAssertEqual([jpeg(2), raw(2), shot(2)].map { decisions[$0] }, [.yes, .no, .yes])
        XCTAssertEqual(decisions.onlyYes(of: shot(2)), .still)
        XCTAssertEqual(decisions.picks(in: together), [shot(1), shot(2), shot(3)], "at the same place")
        XCTAssertEqual(decisions.picks(in: apart), [jpeg(1), raw(1), jpeg(2), jpeg(3), raw(3)])
        XCTAssertNil(decisions.marks[shot(2)], "nothing stands for both any more")
        decisions.undo(in: apart)
        XCTAssertEqual(decisions.marks, [shot(1): .yes, shot(2): .yes, shot(3): .yes])
        XCTAssertEqual(decisions.order, [shot(1), shot(2), shot(3)])
    }

    func testAShotIsMarkedOverItsFilesInOneStep() {
        var decisions = pairs()
        decisions.mark([raw(1)], .yes); decisions.mark([shot(2)], .yes); decisions.mark([jpeg(1)], .no)
        let before = decisions
        decisions.mark([shot(1)], .yes)
        XCTAssertEqual(decisions.marks, [shot(1): .yes, shot(2): .yes])
        XCTAssertEqual(decisions.order, [shot(1), shot(2)], "where its file was")
        decisions.undo(in: together)
        XCTAssertEqual(decisions, before)
        decisions.mark([shot(1)], nil)
        XCTAssertEqual(decisions.marks, [shot(2): .yes])
        decisions.undo(in: together)
        XCTAssertEqual(decisions, before)
    }

    /// Yes if one is, No only if both are.
    func testMixedShots() {
        var decisions = pairs()
        decisions.mark([jpeg(1)], .no)
        XCTAssertNil(decisions[shot(1)], "one No, one unmarked")
        decisions.mark([raw(1)], .no)
        XCTAssertEqual(decisions[shot(1)], .no)
        decisions.mark([raw(1)], .yes)
        XCTAssertEqual(decisions[shot(1)], .yes)
        XCTAssertEqual(decisions.onlyYes(of: shot(1)), .raw)
        decisions.mark([jpeg(1)], .yes)
        XCTAssertEqual(decisions[shot(1)], .yes)
        XCTAssertNil(decisions.onlyYes(of: shot(1)))
    }

    /// As in Louppe: a mixed pair gets the mark on both files, and only then does the same key clear it.
    func testTheSameMarkAgain() {
        var decisions = pairs()
        decisions.mark([jpeg(1)], .yes)
        decisions.toggle(shot(1), .yes)
        XCTAssertEqual([jpeg(1), raw(1)].map { decisions[$0] }, [.yes, .yes])
        decisions.toggle(shot(1), .yes)
        XCTAssertEqual(decisions.marks, [:])
        decisions.toggle(raw(1), .yes)
        decisions.toggle(raw(1), .yes)
        XCTAssertEqual(decisions.marks, [:])
        decisions.mark([jpeg(1)], .no)
        XCTAssertFalse(decisions.isWhole(shot(1), .no))
        decisions.mark([shot(1)], nil)
        XCTAssertEqual(decisions.marks, [:], "a clear takes the mark that the shot does not show too")
    }

    /// A pair with one file marked No shows no mark, and is cleared with the others all the same.
    func testClearingReachesAPairMarkedInPart() {
        var decisions = pairs()
        decisions.mark([jpeg(1)], .no); decisions.mark([shot(2)], .yes)
        let before = decisions
        XCTAssertEqual(decisions.marked(in: together).sorted(), [shot(1), shot(2)])
        XCTAssertEqual(decisions.marked(in: apart).sorted(), [jpeg(1), jpeg(2), raw(2)].sorted())
        decisions.mark(decisions.marked(in: together), nil)
        XCTAssertEqual(decisions.marks, [:])
        decisions.undo(in: together)
        XCTAssertEqual(decisions, before)
        decisions.mark(decisions.marked(in: apart), nil)
        XCTAssertEqual(decisions.marks, [:])
        decisions.undo(in: apart)
        XCTAssertEqual(decisions.marks, before.marks)
    }

    func testNothingChangesTwice() {
        var decisions = pairs()
        decisions.mark([shot(1)], .yes)
        XCTAssertFalse(decisions.mark([jpeg(1)], .yes))
        XCTAssertFalse(decisions.mark([shot(1)], .yes))
        XCTAssertEqual(decisions.marks, [shot(1): .yes])
        decisions.mark([jpeg(2)], .yes); decisions.mark([raw(2)], .yes)
        XCTAssertFalse(decisions.mark([shot(2)], .yes))
        XCTAssertEqual(decisions.history.count, 3)
    }

    // MARK: A partner that comes late

    func testAMarkOnAFileDoesNotSpreadToALatePartner() {
        for (first, late, mark, other) in [(pair(1, raw: false), pair(1), jpeg(1), raw(1)), (pair(1, still: false), pair(1), raw(1), jpeg(1))] {
            for decision in [Decision.yes, .no] {
                var decisions = Decisions()
                decisions.list([first])
                decisions.mark([mark], decision)
                XCTAssertEqual(decisions[shot(1)], decision, "it is all there is of the shot")
                XCTAssertNil(decisions.onlyYes(of: shot(1)))
                decisions.list([late])
                XCTAssertNil(decisions[other])
                XCTAssertEqual(decisions[shot(1)], decision == .yes ? .yes : nil)
            }
        }
    }

    /// Seen as one photo, a shot is marked with all it has, whenever the card shows the rest.
    func testAMarkOnAShotHoldsForALatePartner() {
        var decisions = Decisions()
        decisions.list([pair(1, raw: false)])
        decisions.mark([shot(1)], .yes)
        decisions.list([pair(1)])
        XCTAssertEqual([jpeg(1), raw(1)].map { decisions[$0] }, [.yes, .yes])
    }

    /// A shot that has one file is what that file is marked, though the mark once stood for two.
    func testAShotWithOneFile() {
        var decisions = Decisions()
        decisions.list([pair(1, raw: false)])
        decisions.mark([shot(1)], .yes)
        decisions.mark([jpeg(1)], .no)
        XCTAssertEqual(decisions[shot(1)], .no)
        XCTAssertEqual(decisions.picks(in: [jpeg(1)]), [])
        decisions.undo(in: [jpeg(1)])
        XCTAssertEqual(decisions[shot(1)], .yes)
    }

    // MARK: Undo

    func testUndoAcrossASwitch() {
        var decisions = pairs()
        decisions.mark([shot(1), shot(2)], .yes)
        XCTAssertTrue(decisions.canUndo(in: apart))
        XCTAssertEqual(decisions.undo(in: apart), Decisions.Undone(act: .yes, ids: [jpeg(1), raw(1), jpeg(2), raw(2)]))
        XCTAssertEqual(decisions.marks, [:])
        decisions.mark([raw(3)], .no)
        XCTAssertTrue(decisions.canUndo(in: together))
        XCTAssertEqual(decisions.undo(in: together), Decisions.Undone(act: .no, ids: [shot(3)]))
        XCTAssertEqual(decisions.marks, [:])
        XCTAssertFalse(decisions.canUndo(in: together))
    }

    /// Whatever he does, taking it back step by step leads through the same states, in either view.
    func testUndoLeadsBackThroughEveryState() {
        var random = Seeded(state: 7)
        for round in 0..<200 {
            var decisions = pairs(), states: [(marks: [String: Decision], order: [String])] = []
            for _ in 0..<12 {
                let before = (marks: decisions.marks, order: decisions.order), steps = decisions.history.count
                let number = Int.random(in: 1...3, using: &random), id = [shot(number), raw(number), jpeg(number)].randomElement(using: &random)!
                switch Int.random(in: 0..<6, using: &random) {
                case 0: decisions.mark([id], nil)
                case 1: decisions.mark([id], .no)
                case 2: decisions.reorder(decisions.picks(in: together).shuffled(using: &random))
                case 3: decisions.reorder(decisions.picks(in: apart).shuffled(using: &random))
                default: decisions.mark([id], .yes)
                }
                if decisions.history.count > steps { states.append(before) }
                XCTAssertEqual(Set(decisions.order), Set(decisions.marks.filter { $0.value == .yes }.keys), "round \(round)")
                XCTAssertEqual(decisions.order.count, Set(decisions.order).count)
                for number in 1...3 where decisions.marks[shot(number)] != nil { XCTAssertNil(decisions.marks[raw(number)] ?? decisions.marks[jpeg(number)]) }
            }
            for state in states.reversed() {
                decisions.undo(in: Bool.random(using: &random) ? together : apart)
                XCTAssertEqual(decisions.marks, state.marks, "round \(round)")
                XCTAssertEqual(decisions.order, state.order, "round \(round)")
            }
            XCTAssertTrue(decisions.history.isEmpty)
        }
    }

    // MARK: Order, stacks, Only This

    func testFilesGetPlacesOfTheirOwn() {
        var decisions = pairs()
        for number in 1...3 { decisions.mark([shot(number)], .yes) }
        XCTAssertTrue(decisions.reorder([raw(1), jpeg(2), raw(2), jpeg(3), raw(3), jpeg(1)]))
        XCTAssertEqual(decisions.picks(in: apart), [raw(1), jpeg(2), raw(2), jpeg(3), raw(3), jpeg(1)])
        XCTAssertEqual(decisions.picks(in: together), [shot(1), shot(2), shot(3)])
        XCTAssertTrue(decisions.reorder([shot(3), shot(2), shot(1)]))
        XCTAssertEqual(decisions.picks(in: together), [shot(3), shot(2), shot(1)])
        decisions.undo(in: together); decisions.undo(in: together)
        XCTAssertEqual(decisions.order, [shot(1), shot(2), shot(3)])
        XCTAssertFalse(decisions.reorder([shot(1), "card:unknown"]))
        XCTAssertFalse(decisions.reorder([jpeg(1), raw(1)]), "they lie so already")
        XCTAssertEqual(decisions.marks[shot(1)], .yes, "and nothing was split for it")
    }

    func testFilesStayInOneStack() {
        var decisions = pairs()
        decisions.group([[jpeg(1), raw(1), jpeg(2)], [raw(2), jpeg(3), raw(3)]], as: .split)
        XCTAssertEqual(Set(decisions.groups.keys), together)
        XCTAssertEqual(decisions.groups[shot(1)], decisions.groups[shot(2)])
        XCTAssertNotEqual(decisions.groups[shot(2)], decisions.groups[shot(3)])
        decisions.undo(in: together)
        XCTAssertEqual(decisions.groups, [:])
    }

    func testOnlyThisLeavesAnUnseenFileAlone() {
        var decisions = pairs()
        decisions.keepOnly(jpeg(1), of: [jpeg(1), raw(1), jpeg(2), raw(2)], seen: [jpeg(1), jpeg(2)])
        XCTAssertEqual([jpeg(1), raw(1), jpeg(2), raw(2)].map { decisions[$0] }, [.yes, nil, .no, nil])
    }

    // MARK: Saved marks

    func testAnOlderFileReadsAsBefore() throws {
        let old = #"{"version":1,"marks":{"\#(shot(1))":"yes","\#(shot(2))":"no","A/L0/001":"yes"},"order":["A/L0/001","\#(shot(1))"],"groups":{"\#(shot(1))":"g"},"cloud":{"A/L0/001":"c"}}"#
        var decisions = try JSONDecoder().decode(Decisions.self, from: Data(old.utf8))
        XCTAssertEqual(decisions.marks, [shot(1): .yes, shot(2): .no, "A/L0/001": .yes])
        XCTAssertEqual(decisions.order, ["A/L0/001", shot(1)])
        decisions.list([pair(1), pair(2)])
        XCTAssertEqual([jpeg(1), raw(1), jpeg(2), raw(2)].map { decisions[$0] }, [.yes, .yes, .no, .no])
        let again = try JSONDecoder().decode(Decisions.self, from: JSONEncoder().encode(decisions))
        XCTAssertEqual(again.marks, decisions.marks)
        XCTAssertEqual(again.order, decisions.order)
        XCTAssertEqual(again.groups, decisions.groups)
        XCTAssertEqual(again.cloud, decisions.cloud)
    }

    /// He went back to an older version, which marks shots and keeps what it does not know. Its marks are the newer ones.
    func testAMarkOnAShotFromAnOlderVersionWins() throws {
        let saved = #"{"version":1,"marks":{"\#(raw(1))":"yes","\#(jpeg(1))":"no","\#(shot(1))":"no","\#(raw(2))":"no","\#(shot(2))":"yes","\#(raw(3))":"yes"},"order":["\#(raw(1))","\#(raw(3))","\#(shot(2))"]}"#
        var decisions = try JSONDecoder().decode(Decisions.self, from: Data(saved.utf8))
        decisions.list([pair(1), pair(2), pair(3)])
        XCTAssertEqual([jpeg(1), raw(1), jpeg(2), raw(2), jpeg(3), raw(3)].map { decisions[$0] }, [.no, .no, .yes, .yes, nil, .yes])
        XCTAssertEqual(decisions.order, [raw(3), shot(2)])
        XCTAssertEqual(decisions.picks(in: together), [shot(3), shot(2)])
    }

    /// The camera deleted the RAW: what counts is what the card has now.
    func testAFileThatIsGoneCountsNoLonger() {
        var decisions = pairs()
        decisions.mark([raw(1)], .yes)
        XCTAssertEqual(decisions.onlyYes(of: shot(1)), .raw)
        decisions.list([pair(1, raw: false)])
        XCTAssertNil(decisions[shot(1)])
        XCTAssertNil(decisions.onlyYes(of: shot(1)))
        XCTAssertEqual(decisions.picks(in: together), [])
        decisions.list([pair(1)])
        XCTAssertEqual(decisions.onlyYes(of: shot(1)), .raw)
    }

    func testMarksOfFilesAreSaved() throws {
        var decisions = pairs()
        decisions.mark([shot(1)], .yes); decisions.mark([raw(1)], .no); decisions.mark([raw(2)], .yes)
        var again = try JSONDecoder().decode(Decisions.self, from: JSONEncoder().encode(decisions))
        again.list([pair(1), pair(2)])
        XCTAssertEqual(again.picks(in: apart), [jpeg(1), raw(2)])
        XCTAssertEqual(again[raw(1)], .no)
        XCTAssertEqual(again.onlyYes(of: shot(1)), .still)
    }

    /// Marks made while the saved ones could not be read win, file by file.
    func testLateSavedMarksGiveWayToThoseOfFiles() {
        var saved = Decisions()
        saved.mark([shot(1)], .yes); saved.mark([jpeg(2)], .yes); saved.mark([raw(3)], .no); saved.mark(["A"], .yes)
        var now = pairs()
        now.mark([raw(1)], .no); now.mark([shot(2)], .no)
        now.adopt(saved)
        XCTAssertEqual([jpeg(1), raw(1), jpeg(2), raw(2), jpeg(3), raw(3), "A"].map { now[$0] }, [.yes, .no, .no, .no, nil, .no, .yes])
        XCTAssertEqual(now.order, [jpeg(1), "A"])
        XCTAssertTrue(now.canUndo(in: together))
    }

    func testAYesOnOneFileGoesAlongToTheLibrary() {
        var decisions = pairs()
        decisions.mark([jpeg(1)], .yes); decisions.mark([shot(2)], .yes); decisions.mark([jpeg(3)], .no)
        decisions.carry(shot(1), to: "asset1"); decisions.carry(shot(3), to: "asset3")
        XCTAssertEqual(decisions.order, [jpeg(1), "asset1", shot(2)])
        XCTAssertNil(decisions["asset3"])
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

/// Holds a card back until the test lets it go on.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    func open() { lock.withLock { isOpen = true } }
    func wait() async { while !lock.withLock({ isOpen }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) } }
}

@MainActor final class SeparateFilesTests: XCTestCase {
    private func session(_ files: [(path: String, data: Data)]) async -> CardSession {
        let session = CardSession(ScriptedCard(files), pictures: CardPictures(folder: URL.temporaryDirectory.appending(path: UUID().uuidString)))
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        return session
    }

    private let jpegOnly = FileKind(still: "JPEG"), rawOnly = FileKind(hasRaw: true), both = FileKind(hasRaw: true, still: "JPEG")

    func testACardShowsShotsOrTheirFiles() async {
        let session = await session(Shots.pairs(3) + [("DCIM/100_FUJI/DSCF0009.MOV", Shots.movie(seconds: 3))])
        XCTAssertEqual(session.photos.count, 4)
        XCTAssertEqual(session.pairedWith, "JPEG")
        let before = session.photos, revision = session.revision, together = session.source
        session.isSeparate = true
        XCTAssertGreaterThan(session.revision, revision)
        XCTAssertEqual(session.photos.filter { !$0.isVideo }.map(\.files), [jpegOnly, rawOnly, jpegOnly, rawOnly, jpegOnly, rawOnly])
        let first = before.first { !$0.isVideo }!.id
        XCTAssertEqual(session.photos.filter { !$0.isVideo }.prefix(2).map(\.shot.id), [first, first], "side by side")
        XCTAssertEqual(session.videoCount, 1)
        XCTAssertNotEqual(session.source, together)
        session.isSeparate = false
        XCTAssertEqual(session.photos, before)
    }

    /// The cable was out for a moment, and the card names its JPEGs first. No tile goes, and none takes the place of another.
    func testATileStaysWhileItsCardComesBack() async {
        let files = Shots.pairs(3), jpegs = files.filter { $0.path.hasSuffix("JPG") }, raws = files.filter { $0.path.hasSuffix("RAF") }
        enum After: CaseIterable { case whole, pulled, broken, deleted }
        for after in After.allCases {
            let session = await session(files)
            session.isSeparate = true
            let before = session.photos
            XCTAssertEqual(before.count, 6)
            session.disconnect()
            let card = ScriptedCard("X-T50", jpegs + (after == .deleted ? [] : raws), portion: 3), gate = Gate()
            card.before = { moment, card in
                guard moment == .list(1) else { return }
                await gate.wait()
                if after == .pulled { card.pull() }
                if after == .broken { throw CardError.partly("A folder can’t be read.") }
            }
            session.reconnect(card)
            let isRead = await waitUntil { Set(card.reads.map(\.name)).count >= 3 }
            XCTAssertTrue(isRead)
            try? await Task.sleep(for: .milliseconds(1200))
            XCTAssertEqual(session.photos, before, "\(after), while the RAWs are still to come")
            gate.open()
            let isOver = await waitUntil { session.state == (after == .pulled ? .disconnected : .open) }
            XCTAssertTrue(isOver)
            XCTAssertEqual(session.photos, after == .deleted ? before.filter { $0.files == jpegOnly } : before, "\(after)")
        }
    }

    /// The switch waits for the grid to stop and for the viewer to close, and is not forgotten.
    func testASwitchWaitsUntilTheGridRests() async {
        let session = await session(Shots.pairs(2)), scan = Scan(source: session.source, decisions: Decisions())
        var done: [Int] = []
        scan.whenAtRest { done.append(1) }
        XCTAssertEqual(done, [1])
        scan.isTouched = true
        scan.whenAtRest { done.append(2) }; scan.whenAtRest { done.append(3) }
        XCTAssertEqual(done, [1])
        scan.isTouched = false
        XCTAssertEqual(done, [1, 3], "the last one counts, once")
        scan.isTouched = true; scan.isTouched = false
        XCTAssertEqual(done, [1, 3])
    }

    func testEachFileShowsItself() async throws {
        let pictures = CardPictures(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let files = [("DCIM/100_FUJI/DSCF0001.RAF", Shots.raf(Shots.jpeg(0, width: 600, height: 400, date: Shots.date(0)), sensor: 1000)),
                     ("DCIM/100_FUJI/DSCF0001.JPG", Shots.jpeg(0.5, width: 900, height: 600, date: Shots.date(0)))]
        let session = CardSession(ScriptedCard(files), pictures: pictures)
        session.open()
        _ = await waitUntil { session.state == .open }
        let shot = session.photos[0].id
        let jpeg = try await pictures.preview(CardPhoto.file(.still, of: shot), .inView), raw = try await pictures.preview(CardPhoto.file(.raw, of: shot), .inView)
        XCTAssertEqual([jpeg.width, raw.width], [900, 600])
        let large = try await pictures.original(CardPhoto.file(.raw, of: shot))
        XCTAssertEqual(large.width, 600)
        XCTAssertNil(pictures.origin(CardPhoto.file(.still, of: "card:other")))
        session.disconnect()
        XCTAssertNil(pictures.origin(CardPhoto.file(.raw, of: shot)))
    }

    func testTypesAndTheirCounts() async {
        let session = await session(Shots.pairs(3) + Shots.pairs(1, from: 7, day: "2026:12:05", raw: false) + [("DCIM/100_FUJI/DSCF0009.MOV", Shots.movie(seconds: 3))])
        var decisions = Decisions()
        decisions.list(Array(session.shots.values))
        let scan = Scan(source: session.source, decisions: decisions)
        XCTAssertEqual(scan.counts.kinds, [both: 3, jpegOnly: 1, FileKind(video: "MOV"): 1])
        session.isSeparate = true
        scan.update(session.source)
        XCTAssertEqual(scan.counts.kinds, [jpegOnly: 4, rawOnly: 3, FileKind(video: "MOV"): 1])
        XCTAssertEqual(scan.counts.offeredKinds, [rawOnly, jpegOnly])
        XCTAssertEqual(scan.counts.total, 8)
        scan.filter.what = .kind(jpegOnly)
        XCTAssertEqual(scan.photoCount, 4)
        scan.filter.what = .kind(rawOnly)
        XCTAssertEqual(scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.files), [rawOnly, rawOnly, rawOnly])
    }

    func testSwitchingKeepsAFilterThatStillMakesSense() async {
        let pairs = await session(Shots.pairs(3)), mixed = await session(Shots.pairs(3) + Shots.pairs(1, from: 7, day: "2026:12:05", raw: false))
        func filter(_ session: CardSession, _ filter: GridFilter, toSeparate: Bool) -> GridFilter {
            session.isSeparate = !toSeparate
            let scan = Scan(source: session.source, decisions: Decisions())
            scan.filter = filter
            session.isSeparate = toSeparate
            scan.update(session.source)
            return scan.filter
        }
        XCTAssertEqual(filter(pairs, GridFilter(what: .kind(both), mark: .unmarked), toSeparate: true), GridFilter(mark: .unmarked))
        XCTAssertEqual(filter(pairs, GridFilter(what: .kind(jpegOnly)), toSeparate: false), GridFilter())
        XCTAssertEqual(filter(mixed, GridFilter(what: .kind(jpegOnly)), toSeparate: false), GridFilter(what: .kind(jpegOnly)))
        XCTAssertEqual(filter(mixed, GridFilter(what: .kind(rawOnly)), toSeparate: false), GridFilter())
        XCTAssertEqual(filter(pairs, GridFilter(what: .photos), toSeparate: true), GridFilter(what: .photos))
    }

    func testMarksCountForWhatIsShown() async {
        let session = await session(Shots.pairs(3)), shots = session.photos.map(\.id)
        var decisions = Decisions()
        decisions.list(Array(session.shots.values))
        decisions.mark([shots[0]], .yes)
        decisions.mark([CardPhoto.file(.raw, of: shots[0])], .no)
        let scan = Scan(source: session.source, decisions: decisions)
        XCTAssertEqual(scan.counts.marks, [.yes: 1, .unmarked: 2])
        session.isSeparate = true
        scan.update(session.source)
        XCTAssertEqual(scan.counts.marks, [.yes: 1, .no: 1, .unmarked: 4])
        scan.filter.mark = .no
        XCTAssertEqual(scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.id), [CardPhoto.file(.raw, of: shots[0])])
    }

    func testBothFilesLieInOneStack() async {
        let session = await session(Shots.pairs(3))
        session.isSeparate = true
        let scan = Scan(source: session.source, decisions: Decisions(), isGrouped: true)
        XCTAssertEqual(scan.stackCount, 3, "ten seconds apart, and not compared yet")
        XCTAssertEqual(scan.days.flatMap(\.stacks).map { $0.photos.map(\.files) }, Array(repeating: [jpegOnly, rawOnly], count: 3))
        XCTAssertEqual(scan.scenes.count, 3, "each shot is read once")
        scan.filter.what = .kind(rawOnly)
        XCTAssertEqual(scan.days.flatMap(\.stacks).map(\.count), [1, 1, 1])
    }

    func testAPairWhosePartnerIsListedLateStaysInItsFilter() async {
        let first = CardPhoto(photo: Photo(id: "card:DSCF0001:20261204100000", date: .now), still: CardFile(path: "DCIM/100_FUJI/DSCF0001.JPG", size: 1, modified: nil))
        var whole = first
        whole.raw = CardFile(path: "DCIM/100_FUJI/DSCF0001.RAF", size: 1, modified: nil)
        func source(_ shot: CardPhoto) -> Source { Source(id: "card-x", kind: .card("x"), title: "", dates: "", photos: [shot.listed]) }
        var decisions = Decisions()
        decisions.list([first])
        decisions.mark([first.alone(.still).id], .no)
        let scan = Scan(source: source(first), decisions: decisions)
        scan.filter.mark = .no
        XCTAssertEqual(scan.photoCount, 1)
        decisions.list([whole])
        scan.take(decisions)
        scan.update(source(whole))
        XCTAssertEqual(scan.counts.marks, [.unmarked: 1])
        XCTAssertEqual(scan.photoCount, 1, "nothing vanishes by itself")
    }

    func testWhoSawTheShotSawItsFiles() {
        let model = PocketModel(file: DecisionFile(url: URL.temporaryDirectory.appending(path: UUID().uuidString + ".json")))
        model.saw("card:a:1")
        XCTAssertEqual(model.seen, ["card:a:1", "card:a:1#raw", "card:a:1#still"])
        model.saw("card:b:1#raw")
        XCTAssertTrue(model.seen.contains("card:b:1"))
        XCTAssertFalse(model.seen.contains("card:b:1#still"))
    }
}
