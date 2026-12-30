import Photos
import XCTest
@testable import Louppe

/// A library that deletes, refuses or changes as a test wants.
private final class ScriptedLibrary: PhotoRemover, @unchecked Sendable {
    var photos: Set<String>
    var locked: Set<String> = []
    /// Bursts, the cover first.
    var bursts: [[String]] = []
    var error: (any Error)?
    /// Photos that stay although Photos reports success.
    var stubborn: Set<String> = []
    /// Runs when the app looks at the library, as if something changed at that moment.
    var meanwhile: (@MainActor () -> Void)?
    private(set) var asked: [Set<String>] = []

    init(_ photos: Set<String>) { self.photos = photos }

    func canDelete(_ ids: [String]) async -> [String: Deletable] {
        if let meanwhile { self.meanwhile = nil; await meanwhile() }
        return Dictionary(uniqueKeysWithValues: ids.filter(photos.contains).map { id in (id, Deletable(isFree: !locked.contains(id), brings: photos.intersection(bursts.first { $0[0] == id }?.dropFirst() ?? []))) })
    }

    func delete(_ ids: [String]) async throws {
        asked.append(Set(ids))
        if let error { throw error }
        // As iOS does it: the cover takes the whole burst with it.
        photos.subtract(Set(ids).union(bursts.filter { ids.contains($0[0]) }.joined()).subtracting(stubborn))
    }
}

@MainActor final class DeletionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_767_225_600 + 9 * 3600)

    /// a is Yes, b and c are No, d and e unmarked, and s is a screenshot marked No.
    private func photos() -> [Photo] {
        ["a", "b", "c", "d", "e", "s"].enumerated().map { Photo(id: $1, date: start + Double($0) * 600, isScreenshot: $1 == "s") }
    }

    private func model() -> LouppeModel {
        let model = LouppeModel(file: DecisionFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/d.json")))
        model.change { $0.mark(["a"], .yes); $0.mark(["b", "c", "s"], .no) }
        return model
    }

    /// Knows every picture as this kind, as after a reading.
    private func analyzer(_ photos: [Photo], receipts: Set<String> = []) -> Analyzer {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let readings = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, PhotoReading(kind: receipts.contains($0.id) ? .receipt : .camera, print: [])) })
        try! PropertyListEncoder().encode(readings).write(to: folder.appending(path: "2026-1"))
        return Analyzer(folder: folder)
    }

    private func scan(_ model: LouppeModel, _ library: ScriptedLibrary, photos: [Photo]? = nil, kind: Source.Kind? = nil, isGrouped: Bool = false, isRead: Bool = true) async -> Scan {
        let source = Source(id: "x", kind: kind ?? .album("x"), title: "X", dates: "", photos: photos ?? self.photos())
        let scan = Scan(source: source, decisions: model.decisions, isGrouped: isGrouped)
        await scan.readCanDelete(from: library)
        if isRead { await scan.read(with: analyzer(source.photos)) }
        return scan
    }

    private func library() -> ScriptedLibrary { ScriptedLibrary(["a", "b", "c", "d", "e", "s"]) }
    private func shown(_ scan: Scan) -> [String] { scan.stacks.flatMap(\.photos).map(\.id) }

    // MARK: Which photos

    func testOnlyWhatTheGridShowsAndNeverAYes() async throws {
        let model = model(), scan = await scan(model, library())
        func sets() -> [Set<String>] { scan.removals(model.decisions).map(\.ids) }
        XCTAssertEqual(sets(), [["b", "c"], ["b", "c", "d", "e"]], "the screenshot is hidden")
        XCTAssertEqual(scan.removals(model.decisions).map(\.what), [.no, .noAndUnmarked])
        scan.filter.what = .everything
        XCTAssertEqual(sets(), [["b", "c", "s"], ["b", "c", "s", "d", "e"]])
        scan.filter = GridFilter(mark: .no)
        XCTAssertEqual(sets(), [["b", "c"]])
        scan.filter = GridFilter(mark: .yes)
        XCTAssertEqual(sets(), [])
        scan.filter = GridFilter(mark: .unmarked)
        XCTAssertEqual(sets(), [["d", "e"]])
        // It stays in view until the filter changes, but it is no unmarked photo now.
        model.change { $0.mark(["d"], .no) }
        scan.take(model.decisions)
        XCTAssertEqual(shown(scan), ["d", "e"])
        XCTAssertEqual(sets(), [["e"]])
        // Every filter there is: never a Yes, never one that is not in the grid.
        for what in [GridFilter.What.all, .photos, .videos, .everything] {
            for mark in [nil] + GridFilter.Mark.allCases.map(Optional.some) {
                scan.filter = GridFilter(what: what, mark: mark)
                for set in sets() { XCTAssertTrue(set.isSubset(of: shown(scan)) && !set.contains("a"), "\(what) \(mark as Any)") }
            }
        }
    }

    func testTheMarksOfThisMomentCountBeforeTheGridHasTakenThemIn() async {
        let model = model(), scan = await scan(model, library())
        model.change { $0.mark(["b"], .yes) }
        XCTAssertEqual(scan.removals(model.decisions).map(\.ids), [["c"], ["c", "d", "e"]])
    }

    /// A picture not looked at yet stands in the grid as a photo, and may be a receipt.
    func testUnmarkedPicturesWaitUntilAllHaveBeenRead() async {
        let library = library(), model = model(), scan = await scan(model, library, isRead: false)
        let early = scan.removals(model.decisions)
        XCTAssertEqual(early.map(\.isWaiting), [false, true], "what he marked No himself needs no reading")
        let words = await Deletion(library: library).run(early[1], in: scan, model)
        XCTAssertEqual(words, Removal.changed)
        XCTAssertEqual(library.asked, [])
        // The receipt is found while the viewer is open, so it stays in view, and is spared all the same.
        scan.isTouched = true
        await scan.read(with: analyzer(photos(), receipts: ["d"]))
        XCTAssertTrue(shown(scan).contains("d"))
        XCTAssertEqual(scan.removals(model.decisions).map(\.ids), [["b", "c"], ["b", "c", "e"]])
        XCTAssertEqual(scan.removals(model.decisions).map(\.isWaiting), [false, false])
        scan.filter.what = .everything
        XCTAssertEqual(scan.removals(model.decisions).last?.ids, ["b", "c", "s", "d", "e"], "he asked to see them")
    }

    func testShotsBehindACoverCountOneByOne() async {
        let burst = ["a", "b", "c", "d"].enumerated().map { Photo(id: $1, date: start + Double($0) * 0.1, burst: "x") }
        let model = model(), scan = await scan(model, library(), photos: burst, isGrouped: true)
        XCTAssertEqual(scan.stacks.count, 1)
        XCTAssertEqual(scan.removals(model.decisions).map(\.ids), [["b", "c"], ["b", "c", "d"]])
        XCTAssertEqual(scan.removals(model.decisions).map { $0.detail(inAlbum: false) }, ["2 photos", "2 No, 1 Unmarked"])
    }

    /// iOS deletes a whole burst with its cover, so the cover stays while one of the others does.
    func testACoverNeverTakesAShotThatStays() async throws {
        let shots = ["a", "b", "c", "d"], burst = shots.enumerated().map { Photo(id: $1, date: start + Double($0) * 0.1, burst: "x") }
        for cover in shots {
            for yes in shots {
                for no in 0..<8 {
                    let others = shots.filter { $0 != yes }, noes = others.indices.filter { no & 1 << $0 != 0 }.map { others[$0] }
                    let library = library(), model = LouppeModel(file: DecisionFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/d.json")))
                    library.bursts = [[cover] + shots.filter { $0 != cover }]
                    model.change { $0.mark([yes], .yes); $0.mark(noes, .no) }
                    let scan = await scan(model, library, photos: burst)
                    for choice in scan.removals(model.decisions) {
                        let library = ScriptedLibrary(library.photos); library.bursts = [[cover] + shots.filter { $0 != cover }]
                        XCTAssertFalse(choice.ids.contains(cover))
                        guard !choice.ids.isEmpty else { XCTAssertEqual(choice.covers, 1); continue }
                        let scan = await self.scan(model, library, photos: burst), before = library.photos
                        let said = await Deletion(library: library).run(choice, in: scan, model), words = try XCTUnwrap(said)
                        XCTAssertEqual(library.photos, before.subtracting(choice.ids), "exactly these, cover \(cover), Yes \(yes), No \(noes)")
                        XCTAssertEqual(words.contains("1 burst cover stays"), choice.covers == 1)
                    }
                }
            }
        }
    }

    func testAWholeBurstGoesByItsCover() async {
        let burst = ["b", "c", "d"].enumerated().map { Photo(id: $1, date: start + Double($0) * 0.1, burst: "x") } + [Photo(id: "e", date: start + 900)]
        let library = library(), model = model()
        library.bursts = [["c", "b", "d"]]
        let scan = await scan(model, library, photos: burst), choices = scan.removals(model.decisions)
        XCTAssertEqual(choices.map(\.ids), [["b"], ["b", "c", "d", "e"]], "c is marked No, and d is not")
        XCTAssertEqual(choices.map { $0.detail(inAlbum: false) }, ["1 photo. 1 burst cover stays", "2 No, 2 Unmarked"])
        let words = await Deletion(library: library).run(choices[1], in: scan, model)
        XCTAssertEqual(words, "Deleted 4 photos. They stay in Recently Deleted in Photos for 30 days.")
        XCTAssertEqual(library.asked, [["c", "e"]], "iOS counts the burst by itself")
        XCTAssertEqual(library.photos, ["a", "s"])
    }

    func testACoverAloneSaysWhyItStays() async {
        let burst = ["a", "b"].enumerated().map { Photo(id: $1, date: start + Double($0) * 0.1, burst: "x") }
        let library = library(), model = model()
        library.bursts = [["b", "a"]]
        let scan = await scan(model, library, photos: burst), choices = scan.removals(model.decisions)
        XCTAssertEqual(choices.map(\.what), [.no])
        XCTAssertEqual(choices.map { $0.detail(inAlbum: false) }, ["iOS would delete the whole burst"])
        // A shot that joined the burst meanwhile is spared too.
        library.bursts = [["b"]]
        let other = await self.scan(model, library, photos: burst), said = other.removals(model.decisions)[0]
        library.bursts = [["b", "a"]]
        let words = await Deletion(library: library).run(said, in: other, model)
        XCTAssertEqual(words, Removal.changed)
        XCTAssertEqual(library.asked, [])
    }

    /// Bit by bit a burst can go to its last shot, the cover.
    func testTheCoverGoesOnceTheOthersAreGone() async {
        let burst = ["a", "b", "c", "d"].enumerated().map { Photo(id: $1, date: start + Double($0) * 0.1, burst: "x") }
        let library = library(), model = model()
        library.bursts = [["b", "a", "c", "d"]]
        let scan = await scan(model, library, photos: burst)
        let first = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(first?.hasPrefix("Deleted 1 photo."), true)
        XCTAssertEqual(library.asked, [["c"]])
        // Photos may not have told of the change yet.
        model.change { $0.mark(["a", "d"], .no) }
        XCTAssertEqual(scan.removals(model.decisions).map(\.ids), [["a", "b", "d"]])
        let second = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(second, "Deleted 3 photos. They stay in Recently Deleted in Photos for 30 days.")
        XCTAssertEqual(library.asked, [["c"], ["b"]])
    }

    /// While the file with his marks cannot be read, a photo marked Yes looks like an unmarked one.
    func testNothingIsDeletedWhileTheEarlierMarksAreUnread() async throws {
        let place = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), url = place.appending(path: "d.json")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data(#"{"version":1,"marks":{"d":"yes"},"order":["d"]}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let library = library(), model = LouppeModel(file: DecisionFile(url: url), pauses: [.seconds(60)])
        XCTAssertTrue(model.isWaitingForFile)
        model.change { $0.mark(["b"], .no) }
        let scan = await scan(model, library)
        for choice in scan.removals(model.decisions) {
            let words = await Deletion(library: library).run(choice, in: scan, model)
            XCTAssertEqual(words, Removal.changed)
        }
        XCTAssertEqual(library.asked, [])
    }

    /// Thrown out in the viewer: off the screen at once, and one question at the end. A burst's cover takes the
    /// burst with it, so it goes only after the others.
    func testPhotosThrownOutInTheViewer() async throws {
        let shots = photos().prefix(1) + ["b", "c", "d"].enumerated().map { Photo(id: $1, date: start + 600 + Double($0) * 0.1, burst: "x") }
        let library = library(), model = model(), scan = await scan(model, library, photos: Array(shots)), deletion = Deletion(library: library)
        library.bursts = [["b", "c", "d"]]
        func drop(_ id: String) async -> String? {
            let photo = shots.first { $0.id == id }!
            if let why = await deletion.refusal(of: photo, dropping: true, in: scan) { return why }
            scan.drop(id)
            return nil
        }
        let refused = await drop("b"); XCTAssertNotNil(refused, "c and d would go with it")
        let words = [await drop("c"), await drop("d"), await drop("b")]; XCTAssertEqual(words, [nil, nil, nil])
        XCTAssertEqual(shown(scan), ["a"])
        XCTAssertEqual(library.asked, [], "nothing is deleted yet")
        model.change { $0.mark(["a"], .no) }
        XCTAssertNil(scan.takeBackDrop(model.decisions), "the mark came later")
        _ = model.undo(in: scan.ids)
        XCTAssertEqual(scan.takeBackDrop(model.decisions), "b")
        library.error = PHPhotosError(.userCancelled)
        let cancelled = await deletion.runDropped(in: scan, model); XCTAssertNil(cancelled)
        XCTAssertEqual(shown(scan), ["a", "b", "c", "d"], "a Cancel brings them back")
        library.error = nil
        _ = await drop("c"); _ = await drop("a")
        library.photos.remove("c")
        _ = await deletion.runDropped(in: scan, model)
        XCTAssertEqual(library.asked.last, ["a"], "one that is gone already does not stop the others")
        XCTAssertEqual(library.photos.intersection(["a", "b", "c", "d"]), ["b", "d"], "also one marked Yes, as he pointed at it")
        XCTAssertFalse(shown(scan).contains("a"))
    }

    func testNothingOnACard() async {
        let model = model(), scan = await scan(model, library(), kind: .card("card"))
        XCTAssertEqual(scan.canDelete, [:], "Photos is not even asked")
        XCTAssertEqual(scan.removals(model.decisions), [])
    }

    func testPhotosThatCannotBeDeletedAreLeftOutAndCounted() async {
        let library = library(), model = model()
        library.locked = ["c", "e"]
        let scan = await scan(model, library), choices = scan.removals(model.decisions)
        XCTAssertEqual(choices.map(\.ids), [["b"], ["b", "d"]])
        XCTAssertEqual(choices.map { $0.detail(inAlbum: false) }, ["1 photo. 1 can’t be deleted", "1 No, 1 Unmarked. 2 can’t be deleted"])
        XCTAssertEqual(choices[1].explanation(inAlbum: false), "1 marked No, 1 unmarked. They are deleted from Photos. 2 more can’t be deleted.")
        let words = await Deletion(library: library).run(choices[1], in: scan, model)
        XCTAssertEqual(words, "Deleted 2 photos. They stay in Recently Deleted in Photos for 30 days. 2 can’t be deleted.")
        XCTAssertEqual(library.asked, [["b", "d"]])
        library.locked = ["b", "c", "d", "e"]
        let other = await self.scan(model, library)
        XCTAssertEqual(other.removals(model.decisions), [], "nothing to offer")
    }

    func testAnAlbumSaysThatPhotosGoFromPhotos() async {
        let model = model(), choices = await scan(model, library()).removals(model.decisions)
        XCTAssertEqual(choices[0].detail(inAlbum: true), "2 from Photos, not only the album")
        XCTAssertEqual(choices[1].question, "Delete 4 Photos?")
        XCTAssertEqual(choices[1].explanation(inAlbum: true), "2 marked No, 2 unmarked. They are deleted from Photos, not only from this album.")
    }

    // MARK: Deleting

    func testDeletedPhotosLeaveTheGridAndKeepTheirMarks() async {
        let library = library(), model = model(), scan = await scan(model, library)
        let words = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(words, "Deleted 2 photos. They stay in Recently Deleted in Photos for 30 days.")
        XCTAssertEqual(library.asked, [["b", "c"]])
        XCTAssertEqual(library.photos, ["a", "d", "e", "s"])
        XCTAssertEqual(shown(scan), ["a", "d", "e"])
        XCTAssertEqual(scan.counts.total, 3)
        XCTAssertEqual(scan.removals(model.decisions).map(\.ids), [["d", "e"]])
        XCTAssertEqual(model.decisions["b"], .no, "for the day it is recovered")
        XCTAssertFalse(scan.isDeleting)
    }

    func testCancelIsSilent() async {
        let library = library(), model = model(), scan = await scan(model, library), before = model.decisions
        library.error = PHPhotosError(.userCancelled)
        for choice in scan.removals(model.decisions) {
            let words = await Deletion(library: library).run(choice, in: scan, model)
            XCTAssertNil(words)
        }
        XCTAssertEqual(library.asked.count, 2)
        XCTAssertEqual(shown(scan), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(model.decisions, before, "with every undo step")
        XCTAssertFalse(scan.isDeleting, "he can try again")
    }

    func testAFailureIsSaid() async {
        let library = library(), model = model(), scan = await scan(model, library), before = model.decisions
        library.error = PHPhotosError(.changeNotSupported)
        let words = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(words, "Nothing was deleted. Photos reported error \(PHPhotosError.changeNotSupported.rawValue).")
        XCTAssertEqual(shown(scan), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(model.decisions, before)
    }

    func testOnlyPhotosThatAreGoneCountAsDeleted() async {
        let library = library(), model = model(), scan = await scan(model, library)
        var reached: [Count] = []
        model.reached = { reached.append($0) }
        library.stubborn = ["b"]
        let words = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(words, "Deleted 1 of 2 photos. It stays in Recently Deleted in Photos for 30 days.")
        XCTAssertEqual(shown(scan), ["a", "b", "d", "e"])
        let again = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(again, "Nothing was deleted. Photos still has it.")
        XCTAssertEqual(reached, [], "not finished while one is left")
        library.stubborn = []
        _ = await Deletion(library: library).run(scan.removals(model.decisions)[0], in: scan, model)
        XCTAssertEqual(reached, [.firstFinish])
    }

    func testNothingIsDeletedWhenTheSetHasChanged() async {
        let changes: [(String, @MainActor (LouppeModel, Scan, ScriptedLibrary) -> Void)] = [
            ("a No became a Yes", { model, _, _ in model.change { $0.mark(["b"], .yes) } }),
            ("another No", { model, _, _ in model.change { $0.mark(["d"], .no) } }),
            ("a filter", { _, scan, _ in scan.filter = GridFilter(mark: .yes) }),
            ("gone from the library", { _, _, library in library.photos.remove("b") }),
            ("locked by now", { _, _, library in library.locked.insert("b") }),
        ]
        for (name, change) in changes {
            // Before his tap is handled, and while the app looks at the library.
            for isLate in [false, true] {
                let library = library(), model = model(), scan = await scan(model, library), said = scan.removals(model.decisions)[0]
                if isLate { library.meanwhile = { change(model, scan, library) } } else { change(model, scan, library) }
                let words = await Deletion(library: library).run(said, in: scan, model)
                XCTAssertEqual(words, "The photos have changed. Nothing was deleted.", "\(name), late \(isLate)")
                XCTAssertEqual(library.asked, [], name)
            }
        }
    }

    func testAChangeElsewhereDoesNotMatter() async {
        let library = library(), model = model(), scan = await scan(model, library), said = scan.removals(model.decisions)[0]
        model.change { $0.mark(["elsewhere"], .no); $0.mark(["d"], .yes) }
        let words = await Deletion(library: library).run(said, in: scan, model)
        XCTAssertEqual(words?.hasPrefix("Deleted 2 photos."), true)
    }

    func testASecondTapDoesNotAskTwice() async {
        let library = library(), model = model(), scan = await scan(model, library), said = scan.removals(model.decisions)[0]
        async let one = Deletion(library: library).run(said, in: scan, model)
        async let two = Deletion(library: library).run(said, in: scan, model)
        let words = await [one, two]
        XCTAssertEqual(words.compactMap { $0 }.count, 1)
        XCTAssertEqual(library.asked.count, 1)
    }

    // MARK: Undo

    private let all: Set<String> = ["a", "b", "c", "d"]

    /// Undoes everything there is and checks that each step changes something about the photos that are left.
    private func undoAll(_ decisions: inout Decisions, line: UInt = #line) -> [Decisions.Undone] {
        var steps: [Decisions.Undone] = []
        while decisions.canUndo(in: all) {
            let before = decisions
            guard let undone = decisions.undo(in: all) else { XCTFail("a button that does nothing", line: line); break }
            XCTAssertTrue(before.marks != decisions.marks || before.order != decisions.order || before.groups != decisions.groups, "\(undone)", line: line)
            steps.append(undone)
        }
        return steps
    }

    func testAStepAboutDeletedPhotosAloneIsGone() {
        var decisions = Decisions()
        decisions.mark(["a"], .yes); decisions.mark(["b", "c"], .no); decisions.mark(["b"], nil); decisions.mark(["b"], .no)
        decisions.forgetSteps(of: ["b"])
        XCTAssertEqual(decisions["b"], .no)
        XCTAssertEqual(undoAll(&decisions), [.init(act: .no, ids: ["c"]), .init(act: .yes, ids: ["a"])], "it speaks only of c")
        XCTAssertEqual(decisions.marks, ["b": .no])
    }

    func testAnOrderWithADeletedPhotoIsNotUndone() {
        var decisions = Decisions()
        decisions.mark(["a", "b"], .yes)
        decisions.reorder(["b", "a"])
        decisions.mark(["c"], .yes)
        // Puts a and b back as they lay at first, and c goes later.
        decisions.reorder(["a", "b", "c"].reversed()); decisions.reorder(["a", "b", "c"])
        decisions.mark(["c"], .no)
        decisions.forgetSteps(of: ["c"])
        XCTAssertEqual(decisions.order, ["a", "b"])
        XCTAssertEqual(undoAll(&decisions), [.init(act: .yes, ids: ["a", "b"])], "the earlier order would change nothing")
    }

    func testOrdersOfOtherPhotosCanStillBeUndone() {
        var decisions = Decisions()
        decisions.mark(["a", "b", "c"], .yes); decisions.reorder(["b", "a", "c"]); decisions.mark(["d"], .no)
        decisions.forgetSteps(of: ["d"])
        XCTAssertEqual(decisions.undo(in: all)?.act, .order)
        XCTAssertEqual(decisions.order, ["a", "b", "c"])
    }

    func testAStackWithADeletedPhotoIsNotUndone() {
        var decisions = Decisions()
        decisions.group([["a", "b"]], as: .join)
        decisions.group([["a", "b"], ["c"]], as: .split)
        decisions.mark(["c"], .no)
        let groups = decisions.groups
        decisions.forgetSteps(of: ["c"])
        XCTAssertFalse(decisions.canUndo(in: all))
        XCTAssertEqual(decisions.groups, groups, "the stack he made stays")
    }

    func testForgettingIsNoMarkGiven() {
        let model = model()
        var given = 0
        model.gaveMark = { given += 1 }
        model.forgetSteps(of: ["b"])
        XCTAssertEqual(given, 0)
        XCTAssertEqual(model.undo(in: ["a", "c", "s"])?.ids.sorted(), ["c", "s"])
        XCTAssertEqual(given, 0)
        model.change { $0.mark(["d"], .yes) }
        XCTAssertEqual(given, 1, "a Yes is a mark given")
        model.change { $0.mark(["d"], .no) }
        XCTAssertEqual(given, 2, "and so is a No")
    }
}
