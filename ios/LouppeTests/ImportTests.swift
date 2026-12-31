import AVFoundation
import Photos
import XCTest
@testable import Louppe

/// A library in memory that a test can stop at each step of adding a photo.
final class MemoryStore: PhotoStore, @unchecked Sendable {
    enum Step: CaseIterable { case before, noted, kept }
    struct Asset { var id: String; var names: [String]; var data: [Data]; var date: Date? }

    private let lock = NSLock()
    private var kept: [Asset] = []
    private var count = 0
    private var unseen: Set<String> = []
    var assets: [Asset] { lock.withLock { kept } }
    var added: Int { lock.withLock { count } }
    /// Runs at each step of the n-th photo, counted from 0, and may wait or throw.
    var at: @Sendable (Step, Int) async throws -> Void = { _, _ in }

    func add(_ files: [ImportedFile], date: Date?, place: PlaceGuess.Place?, note: @escaping @Sendable (String) throws -> Void) async throws -> String {
        let number = lock.withLock { count += 1; return count - 1 }
        try await at(.before, number)
        let asset = Asset(id: UUID().uuidString + "/L0/001", names: files.map(\.file.name), data: try files.map { try Data(contentsOf: $0.place) }, date: date)
        try note(asset.id)
        try await at(.noted, number)
        lock.withLock { kept.append(asset) }
        try await at(.kept, number)
        return asset.id
    }

    func present(_ ids: [String]) async -> Set<String> { Set(ids).intersection(assets.map(\.id)).subtracting(lock.withLock { unseen }) }
    /// He allows the app only some of his photos, and this one is not among them.
    func hide(_ id: String) { _ = lock.withLock { unseen.insert(id) } }
    /// As on a new phone, where the same photo has another name.
    func rename(_ old: String, _ new: String) { lock.withLock { for index in kept.indices where kept[index].id == old { kept[index].id = new } } }
    func delete(_ id: String) { lock.withLock { kept.removeAll { $0.id == id } } }
}

private func forever() async throws { while true { try await Task.sleep(for: .seconds(1000)) } }

@MainActor final class ImportTests: XCTestCase {
    private var place = URL.temporaryDirectory
    private let library = MemoryStore()
    private var carried: [String] = []

    override func setUp() async throws { place = URL.temporaryDirectory.appending(path: UUID().uuidString) }

    /// The app as it starts: everything it knows comes from the disk and the library.
    private func launch() -> Importer {
        let importer = Importer(journal: ImportJournal(url: place.appending(path: "imports.jsonl")), store: library, folder: place.appending(path: "import"))
        importer.untilActive = {}
        importer.freeSpace = { 1 << 40 }
        importer.arrived = { [weak self] shot, _ in self?.carried.append(shot); return true }
        return importer
    }

    /// With RAW and JPEG as one photo, so that one name stands for a shot.
    private func center(_ importer: Importer) -> CardCenter {
        let center = CardCenter(importer: importer, pictures: CardPictures(folder: place.appending(path: "pictures")))
        center.isSeparate = false
        return center
    }

    private func session(_ card: ScriptedCard) async -> CardSession {
        let session = CardSession(card, pictures: CardPictures(folder: place.appending(path: "pictures")))
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        return session
    }

    private func shots(_ session: CardSession) -> [CardPhoto] { session.photos.map { session.shots[$0.id]! } }

    private func ended(_ importer: Importer) async -> Importer.Outcome? {
        _ = await waitUntil(20) { importer.outcome != nil }
        return importer.outcome
    }

    /// Every pair is there once, whole, with the camera's picture first.
    private func check(_ files: [(path: String, data: Data)], line: UInt = #line) {
        let all = Dictionary(uniqueKeysWithValues: files.map { (($0.path as NSString).lastPathComponent, $0.data) })
        XCTAssertEqual(library.assets.flatMap(\.names).sorted(), all.keys.sorted(), "each file once", line: line)
        for asset in library.assets {
            XCTAssertEqual(asset.names.map { ($0 as NSString).pathExtension }, ["JPG", "RAF"], line: line)
            for (name, data) in zip(asset.names, asset.data) { XCTAssertEqual(data, all[name], "\(name) is unchanged", line: line) }
        }
    }

    func testPhotosArriveWholeAndInOrder() async throws {
        let files = Shots.pairs(5), session = await session(ScriptedCard(files)), importer = launch()
        let order = [3, 0, 4, 1, 2].map { shots(session)[$0] }
        var finished = 0
        importer.finishedWhole = { finished += 1 }
        importer.start(order, parts: .both, from: session)
        XCTAssertEqual(importer.progress?.total, 5)
        XCTAssertEqual(importer.progress?.totalBytes, files.reduce(0) { $0 + Int64($1.data.count) })
        let outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .done, card: "X-T50", total: 5, arrived: 5, failures: []))
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(library.assets.map { $0.names[0] }, ["DSCF0004.JPG", "DSCF0001.JPG", "DSCF0005.JPG", "DSCF0002.JPG", "DSCF0003.JPG"])
        XCTAssertEqual(carried, order.map(\.id))
        check(files)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.appending(path: "import").path), "no copies are left behind")
    }

    /// A video brings its own date, with a time zone that only it knows.
    func testOnlyAVideoWithADateKeepsItsOwn() async {
        let files = Shots.pairs(1) + [("DCIM/100_FUJI/DSCF0002.MOV", Shots.movie(seconds: 3)), ("DCIM/100_FUJI/DSCF0003.MOV", Shots.movie(seconds: 3, made: 0))]
        let session = await session(ScriptedCard(files)), importer = launch()
        XCTAssertTrue(session.photos.map(\.id).contains("card:DSCF0002:3900000000:video"), "marks and past imports are kept under this name: \(session.photos.map(\.id))")
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        let dates = Dictionary(uniqueKeysWithValues: library.assets.map { ($0.names[0], $0.date) })
        XCTAssertEqual(dates["DSCF0001.JPG"]!, session.photos.first { !$0.isVideo }!.date)
        XCTAssertEqual(dates["DSCF0002.MOV"]!, nil)
        XCTAssertEqual(dates["DSCF0003.MOV"]!, Date(timeIntervalSince1970: 1_790_000_000))
    }

    /// The app is killed at each point of each shot. Afterwards the library is asked what is true,
    /// the import goes on, and every photo is there exactly once.
    func testKilledAtAnyPointAndGoneOn() async {
        enum Point: String, CaseIterable { case beforeCopy, duringCopy, duringSecondFile, copied, named, inLibrary, beforeMark }
        let files = Shots.pairs(3)
        for point in Point.allCases {
            for victim in 0..<3 {
                place = URL.temporaryDirectory.appending(path: UUID().uuidString)
                carried = []
                for asset in library.assets { library.delete(asset.id) }
                let card = ScriptedCard(files), session = await session(card), importer = launch(), name = "DSCF000\(victim + 1)", reached = Counter()
                card.before = { moment, _ in
                    switch (point, moment) {
                    case (.beforeCopy, .copy(name + ".JPG", half: false)), (.duringCopy, .copy(name + ".JPG", half: true)), (.duringSecondFile, .copy(name + ".RAF", half: true)):
                        _ = reached.next(); try await forever()
                    default: break
                    }
                }
                let start = library.added
                library.at = { step, number in
                    guard number - start == victim else { return }
                    switch (point, step) {
                    case (.copied, .before), (.named, .noted), (.inLibrary, .kept): _ = reached.next(); try await forever()
                    default: break
                    }
                }
                var marked = 0
                importer.arrived = { [weak self] shot, _ in
                    if point == .beforeMark, marked == victim { _ = reached.next(); try? await forever() }
                    marked += 1
                    self?.carried.append(shot)
                    return true
                }
                importer.start(shots(session), parts: .both, from: session)
                // The next one is copied while Photos still takes in the one before.
                let isThere = await waitUntil { reached.count > 0 && importer.progress?.arrived == victim }
                XCTAssertTrue(isThere, "\(point) \(victim)")

                // Nothing of the old process goes on from here. A new one starts with what is on disk.
                card.before = { _, _ in }
                library.at = { _, _ in }
                let next = launch()
                await next.refresh()
                let there = point == .inLibrary || point == .beforeMark ? victim + 1 : victim
                XCTAssertEqual(library.assets.count, there, "\(point) \(victim)")
                XCTAssertEqual(next.imported.count, there, "\(point) \(victim)")
                XCTAssertEqual(next.interrupted, there == 3 ? nil : Importer.Outcome(end: .stopped, card: "X-T50", total: 3, arrived: there, failures: []), "\(point) \(victim)")
                XCTAssertEqual(Set(carried), Set(next.imported.keys), "the marks came along")

                let again = await self.session(ScriptedCard("Another reader", files))
                next.start(shots(again), parts: .both, from: again)
                let outcome = await ended(next)
                XCTAssertEqual(outcome?.end, .done)
                XCTAssertEqual(outcome?.total, 3 - there)
                XCTAssertEqual(outcome?.arrived, 3 - there)
                check(files)
                XCTAssertEqual(Set(carried).count, 3)
                let last = launch()
                await last.refresh()
                XCTAssertNil(last.interrupted)
                XCTAssertEqual(last.imported.count, 3)
            }
        }
    }

    /// Without a new start in between: the photo reached the library and the answer was lost.
    func testAPhotoWhoseAnswerWasLostIsNotAddedTwice() async {
        let files = Shots.pairs(2), session = await session(ScriptedCard(files)), importer = launch()
        library.at = { step, number in if step == .kept, number == 0 { throw CocoaError(.fileWriteUnknown) } }
        importer.start(shots(session), parts: .both, from: session)
        let first = await ended(importer)
        XCTAssertEqual(first, Importer.Outcome(end: .done, card: "X-T50", total: 2, arrived: 2, failures: []), "it is in the library, so it arrived")
        check(files)
    }

    func testPulledCable() async {
        let files = Shots.pairs(6)
        for half in [false, true] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            for asset in library.assets { library.delete(asset.id) }
            let card = ScriptedCard(files), session = await session(card), importer = launch()
            card.before = { moment, card in if moment == .copy("DSCF0004.RAF", half: half) { card.pull() } }
            importer.finishedWhole = { XCTFail("half of it is still on the card") }
            importer.start(shots(session), parts: .both, from: session)
            let outcome = await ended(importer)
            XCTAssertEqual(outcome, Importer.Outcome(end: .disconnected, card: "X-T50", total: 6, arrived: 3, failures: []))
            XCTAssertEqual(library.assets.count, 3, "no half photo")
            let words = CardWords.ending(outcome!, device: "iPhone")
            XCTAssertEqual(words.title, "X-T50 Was Disconnected")
            XCTAssertEqual(words.details, "3 of 6 are in your library. The other 3 are still marked Yes. Plug it in again to go on.")
            var whole = 0
            importer.finishedWhole = { whole += 1 }
            let back = await self.session(ScriptedCard(files))
            importer.start(shots(back), parts: .both, from: back)
            let rest = await ended(importer)
            XCTAssertEqual(rest?.total, 3)
            XCTAssertEqual(whole, 1, "the rest has arrived")
            check(files)
        }
        // Between the copy of the fourth, which came ahead, and its adding: it is whole and arrives, and the fifth does not.
        place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        for asset in library.assets { library.delete(asset.id) }
        let card = ScriptedCard(files), session = await session(card), importer = launch(), start = library.added, copied = place.appending(path: "import"), size = files.first { $0.path.hasSuffix("DSCF0004.RAF") }!.data.count
        @Sendable func isCopied() -> Bool {
            let folders = (try? FileManager.default.contentsOfDirectory(at: copied, includingPropertiesForKeys: nil)) ?? []
            return folders.contains { (try? Data(contentsOf: $0.appending(path: "DSCF0004.RAF")))?.count == size }
        }
        let ahead = Counter()
        library.at = { step, number in
            guard step == .noted, number - start == 2 else { return }
            for _ in 0..<500 where !isCopied() { try await Task.sleep(for: .milliseconds(10)) }
            if isCopied() { _ = ahead.next() }
            card.pull()
        }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(ahead.count, 1, "the fourth was copied while Photos took the third")
        XCTAssertEqual(outcome, Importer.Outcome(end: .disconnected, card: "X-T50", total: 6, arrived: 4, failures: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copied.path), "no copies are left behind")
        library.at = { _, _ in }
        let back = await self.session(ScriptedCard(files))
        importer.start(shots(back), parts: .both, from: back)
        let rest = await ended(importer)
        XCTAssertEqual(rest?.total, 2)
        check(files)
    }

    func testAFileThatEndsEarlyIsNotImported() async {
        let files = Shots.pairs(3), card = ScriptedCard(files), session = await session(card), importer = launch()
        card.halved = ["DSCF0002.RAF"]
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.end, .done)
        XCTAssertEqual(outcome?.arrived, 2)
        XCTAssertEqual(outcome?.failures.map(\.id), [shots(session)[1].id])
        XCTAssertEqual(library.assets.flatMap(\.names).filter { $0.hasPrefix("DSCF0002") }, [], "not one half of the pair either")
        XCTAssertEqual(CardWords.ending(outcome!, device: "iPhone").title, "Partly Imported")
    }

    /// Photos says yes, and the photo is not there. Only the library decides what arrived.
    func testAPhotoThatPhotosDidNotKeepIsNotReported() async {
        let files = Shots.pairs(3), session = await session(ScriptedCard(files)), importer = launch(), library = library
        library.at = { step, number in if step == .kept, number == 1 { library.delete(library.assets.last!.id) } }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 2)
        XCTAssertEqual(outcome?.failures.map(\.id), [shots(session)[1].id])
        XCTAssertNil(importer.imported[shots(session)[1].id], "no “in Photos” on its tile")
        XCTAssertEqual(CardWords.ending(outcome!, device: "iPhone").title, "Partly Imported")
        // It is still marked, and the next import brings it.
        importer.start([shots(session)[1]], parts: .both, from: session)
        let rest = await ended(importer)
        XCTAssertEqual(rest?.arrived, 1)
        check(files)
    }

    /// The cable is out before iOS says so: the file ends early, and only then the card is gone.
    func testAPulledCableIsNotTakenForABrokenFile() async {
        let card = ScriptedCard(Shots.pairs(3)), session = await session(card), importer = launch()
        card.halved = ["DSCF0002.JPG"]
        card.before = { moment, card in
            if moment == .copy("DSCF0002.JPG", half: true) { Task { try? await Task.sleep(for: .milliseconds(300)); card.pull() } }
        }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .disconnected, card: "X-T50", total: 3, arrived: 1, failures: []))
    }

    /// A shot whose start could not be read has no lasting name. Importing it could bring it in twice.
    func testAShotWithoutItsNameIsNotImported() async {
        let files = Shots.pairs(2), card = ScriptedCard(files), importer = launch()
        card.short = ["DSCF0002.RAF"]
        let first = await session(card)
        XCTAssertEqual(first.photos.count, 2)
        XCTAssertEqual(first.problem, "1 file can’t be read.")
        card.short = []
        importer.start(shots(first), parts: .both, from: first)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 1)
        XCTAssertEqual(outcome?.failures.map(\.reason), ["DSCF0002.JPG can’t be read."])
        let again = await session(ScriptedCard(files))
        importer.start(shots(again), parts: .both, from: again)
        _ = await ended(importer)
        check(files)
    }

    func testStop() async {
        let files = Shots.pairs(4), card = ScriptedCard(files), session = await session(card), importer = launch()
        // While a file is being copied: that photo does not arrive.
        card.before = { moment, _ in if moment == .copy("DSCF0002.JPG", half: true) { try await forever() } }
        importer.start(shots(session), parts: .both, from: session)
        _ = await waitUntil { importer.progress?.arrived == 1 && (importer.progress?.bytes ?? 0) > 0 }
        try? await Task.sleep(for: .milliseconds(50))
        importer.stop()
        var outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .stopped, card: "X-T50", total: 4, arrived: 1, failures: []))
        // While Photos is taking one: it still arrives and counts.
        card.before = { _, _ in }
        let isIn = Counter()
        library.at = { step, _ in if step == .noted { _ = isIn.next(); await Task { try? await Task.sleep(for: .milliseconds(200)) }.value } }
        importer.start(shots(session), parts: .both, from: session)
        _ = await waitUntil { isIn.count > 0 }
        importer.stop()
        outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .stopped, card: "X-T50", total: 3, arrived: 1, failures: []))
        XCTAssertEqual(library.assets.count, 2)
    }

    /// Two cards at once: the sheet of one knows nothing of the other, except that it has to wait.
    func testAnImportBelongsToItsCard() async {
        let importer = launch(), center = self.center(importer)
        let model = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: center)
        let slow = ScriptedCard("A", Shots.pairs(2)), first = center.connect(slow), second = center.connect(ScriptedCard("B", Shots.pairs(2, day: "2026:12:05")))
        _ = await waitUntil { first.state == .open && second.state == .open }
        model.change { $0.mark(first.photos.map(\.id) + second.photos.map(\.id), .yes) }
        let gate = Counter()
        slow.before = { moment, _ in if moment == .copy("DSCF0002.RAF", half: true) { while gate.count == 0 { try await Task.sleep(for: .milliseconds(10)) } } }
        importer.start(shots(first), parts: .both, from: first)
        XCTAssertNotNil(importer.progress(of: first))
        XCTAssertNil(importer.progress(of: second))
        XCTAssertEqual(CardPost(second, model: model).block(CardPost(second, model: model).jobs(.both), free: 1 << 40), .busy("A"))
        _ = gate.next()
        _ = await ended(importer)
        XCTAssertNotNil(importer.outcome(of: first))
        XCTAssertNil(importer.outcome(of: second))
        importer.close(second)
        XCTAssertNotNil(importer.outcome(of: first), "closing the sheet of B leaves what A has to say")
        XCTAssertNil(CardPost(second, model: model).block(CardPost(second, model: model).jobs(.both), free: 1 << 40))
        importer.close(first)
        XCTAssertNil(importer.outcome)
    }

    func testAFullPhone() async {
        let session = await session(ScriptedCard(Shots.pairs(4))), importer = launch(), left = Counter()
        importer.freeSpace = { left.next() < 2 ? 1 << 40 : Importer.reserve }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .full, card: "X-T50", total: 4, arrived: 2, failures: []))
        XCTAssertEqual(CardWords.ending(outcome!, device: "iPhone").title, "iPhone Is Full")
        for error in [CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC), PHPhotosError(.notEnoughSpace)] as [any Error] { XCTAssertEqual(Importer.end(for: error), .full) }
    }

    func testAPairPhotosRefusesIsSaidAndLeftWhole() async {
        let session = await session(ScriptedCard(Shots.pairs(2))), importer = launch()
        library.at = { step, number in if step == .noted, number == 0 { throw PHPhotosError(.invalidResource) } }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 1)
        XCTAssertEqual(outcome?.failures.first?.reason, "Photos does not accept this JPG with RAF as one photo. Nothing of it was imported.")
        XCTAssertNil(importer.imported[shots(session)[0].id])
    }

    func testAPhotoDeletedFromTheLibraryCanBeImportedAgain() async {
        let session = await session(ScriptedCard(Shots.pairs(2))), importer = launch()
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        library.delete(library.assets[0].id)
        await importer.refresh()
        XCTAssertEqual(importer.imported.count, 1)
        XCTAssertEqual(shots(session).compactMap { importer.job($0, .both) }, [], "not without asking")
        importer.start(shots(session).compactMap { importer.job($0, .both, again: true) }, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.total, 1)
        XCTAssertEqual(library.assets.count, 2)
        XCTAssertEqual(importer.missing, [])
    }

    /// Limited access: the photos are in the library, and the app does not see them.
    func testAPhotoTheAppMayNoLongerSeeIsNotImportedTwice() async {
        let files = Shots.pairs(3), session = await session(ScriptedCard(files)), importer = launch()
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        library.hide(library.assets[1].id)
        let next = launch(), center = self.center(next)
        let model = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: center), back = center.connect(ScriptedCard("Reader", files))
        await next.refresh()
        _ = await waitUntil { back.state == .open }
        model.change { $0.mark(back.photos.map(\.id), .yes) }
        let post = CardPost(back, model: model)
        XCTAssertNil(next.interrupted)
        XCTAssertEqual(post.missing.map(\.id), [back.photos[1].id])
        XCTAssertEqual(post.open.count, 0)
        XCTAssertEqual(post.block(post.jobs(.both), free: 1 << 40), .nothing)
        XCTAssertEqual(post.jobs(.both, again: true).map(\.shot.id), [back.photos[1].id], "only when he says so")
        next.start(shots(back), parts: .both, from: back)
        let outcome = await ended(next)
        XCTAssertEqual(outcome?.total, 0)
        check(files)
    }

    /// JPEG first and the RAW later: Photos cannot join them, so there are two photos, each file once.
    func testTheFileLeftOutCanFollow() async {
        for first in [ImportParts.jpeg, .raw] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            for asset in library.assets { library.delete(asset.id) }
            let files = Shots.pairs(2), session = await session(ScriptedCard(files)), importer = launch(), other = first == .jpeg ? ImportParts.raw : .jpeg
            importer.start(shots(session), parts: first, from: session)
            _ = await ended(importer)
            let next = launch()
            await next.refresh()
            let shots = shots(session)
            XCTAssertTrue(shots.allSatisfy { next.hasRest($0, .both) && next.hasRest($0, other) && !next.hasRest($0, first) })
            XCTAssertEqual(shots.compactMap { next.job($0, .both) }, [], "not without asking")
            next.start(shots.compactMap { next.job($0, .both, rest: true) }, from: session)
            let outcome = await ended(next)
            XCTAssertEqual(outcome?.arrived, 2)
            XCTAssertEqual(library.assets.map(\.names.count), [1, 1, 1, 1])
            XCTAssertEqual(library.assets.flatMap(\.names).sorted(), files.map { ($0.path as NSString).lastPathComponent }.sorted())
            let last = launch()
            await last.refresh()
            XCTAssertEqual(last.imported.count, 4)
            XCTAssertTrue(shots.allSatisfy { last.job($0, .both, again: true, rest: true) == nil })
        }
    }

    // MARK: Again

    /// A pair half listed: the RAW is there, its JPEG may still come.
    func testNothingIsImportedBeforeTheListIsComplete() async throws {
        let files = Shots.pairs(2), card = ScriptedCard(files, portion: 3), importer = launch(), center = self.center(importer)
        let model = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: center), gate = Counter()
        // The JPEG of the second pair comes later, or the cable ends the list before it.
        card.before = { moment, _ in if moment == .list(1) { while gate.count == 0 { try await Task.sleep(for: .milliseconds(10)) }; if gate.count == 1 { throw CardError.closed("It closed the connection.") } } }
        let session = center.connect(card)
        _ = await waitUntil { session.photos.count == 2 }
        XCTAssertEqual(session.state, .listing)
        model.change { $0.mark(session.photos.map(\.id), .yes) }
        func block() -> CardPost.Block? { let post = CardPost(session, model: model); return post.block(post.jobs(.both), free: 1 << 40) }
        XCTAssertNotNil(block(), "marking is possible, importing is not")
        importer.start(shots(session), parts: .both, from: session)
        XCTAssertFalse(importer.isRunning)
        _ = gate.next()
        _ = await waitUntil { session.state == .open }
        XCTAssertTrue(session.isCutShort)
        XCTAssertNotNil(block(), "one half of a pair must not go without a word")
        importer.start(shots(session), parts: .both, from: session)
        XCTAssertFalse(importer.isRunning)
        _ = gate.next()
        session.open()
        _ = await waitUntil { session.state == .open && !session.isCutShort }
        XCTAssertNil(block())
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        check(files)
    }

    /// One folder of a drive cannot be read. Its photos are missing, but no pair is torn.
    func testABadFolderDoesNotStopTheImport() async throws {
        let root = place.appending(path: "drive"), bad = root.appending(path: "DCIM/101_FUJI")
        for file in Shots.pairs(2) {
            let url = root.appending(path: file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
        }
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bad.path) }
        let session = CardSession(FolderCard(root), pictures: CardPictures(folder: place.appending(path: "pictures"))), importer = launch()
        session.open()
        _ = await waitUntil { session.state == .open }
        XCTAssertEqual(session.problem, "The folder “101_FUJI” can’t be read.")
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 2)
    }

    /// The JPEG was imported and hidden since. Bringing the RAW must not make the app forget the JPEG.
    func testTheOtherFileKeepsWhatIsKnownOfTheFirst() async {
        for first in [ImportParts.jpeg, .raw] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            for asset in library.assets { library.delete(asset.id) }
            let session = await session(ScriptedCard(Shots.pairs(1))), importer = launch(), shot = shots(session)[0]
            importer.start([shot], parts: first, from: session)
            _ = await ended(importer)
            library.hide(library.assets[0].id)
            let next = launch()
            await next.refresh()
            next.start([next.job(shot, .both, rest: true)!], from: session)
            let outcome = await ended(next)
            XCTAssertEqual(outcome?.arrived, 1)
            for app in [next, launch()] {
                if app !== next { await app.refresh() }
                XCTAssertNil(app.job(shot, .both, rest: true), "the first file was imported before, so it is no rest")
                XCTAssertTrue(app.isMissing(shot), "and can be asked for")
                XCTAssertEqual(app.job(shot, .both, again: true)?.files.map(\.kind), [first == .jpeg ? .still : .raw])
                XCTAssertNotNil(app.imported[shot.id], "one of its photos is there")
            }
        }
    }

    /// Imported again, and that import fails or is killed on its way.
    func testAnImportAgainThatFailsForgetsNothing() async {
        for isKilled in [false, true] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            for asset in library.assets { library.delete(asset.id) }
            library.at = { _, _ in }
            let session = await session(ScriptedCard(Shots.pairs(1))), importer = launch(), shot = shots(session)[0], reached = Counter()
            importer.start([shot], parts: .both, from: session)
            _ = await ended(importer)
            library.hide(library.assets[0].id)
            await importer.refresh()
            library.at = { step, _ in
                guard step == .noted else { return }
                _ = reached.next()
                if isKilled { try await forever() } else { throw PHPhotosError(.invalidResource) }
            }
            importer.start([importer.job(shot, .both, again: true)!], from: session)
            _ = await waitUntil { reached.count > 0 && (isKilled || importer.outcome != nil) }
            library.at = { _, _ in }
            let next = launch()
            await next.refresh()
            XCTAssertNil(next.job(shot, .both), "it was imported once, so the app asks")
            XCTAssertTrue(next.isMissing(shot))
            XCTAssertEqual(next.interrupted, isKilled ? Importer.Outcome(end: .stopped, card: "X-T50", total: 1, arrived: 0, failures: []) : nil)
            // It works the next time, and then the new photo counts.
            next.start([next.job(shot, .both, again: true)!], from: session)
            _ = await ended(next)
            let last = launch()
            await last.refresh()
            XCTAssertEqual(last.imported[shot.id], library.assets.last?.id)
            XCTAssertFalse(last.isMissing(shot))
            XCTAssertEqual(library.assets.count, 2)
        }
    }

    /// The import starts before the app has looked at what came before.
    func testAStartBeforeTheFirstLookStillAsks() async {
        let session = await session(ScriptedCard(Shots.pairs(2))), importer = launch()
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        library.hide(library.assets[0].id)
        let next = launch()
        next.start(shots(session), parts: .both, from: session)
        let outcome = await ended(next)
        XCTAssertEqual(library.assets.count, 2, "nothing arrives twice")
        XCTAssertEqual(outcome?.arrived, 1)
        XCTAssertEqual(outcome?.failures.map(\.id), [shots(session)[0].id])
        XCTAssertTrue(next.isMissing(shots(session)[0]))
    }

    /// On a new phone the photos have new names, and that comes up before the journal was read.
    func testNewNamesReachAJournalThatWasNotReadYet() async {
        let session = await session(ScriptedCard(Shots.pairs(2))), importer = launch()
        importer.start(shots(session), parts: .both, from: session)
        _ = await ended(importer)
        let old = library.assets.map(\.id), names = Dictionary(uniqueKeysWithValues: old.map { ($0, "new " + $0) })
        for (old, new) in names { library.rename(old, new) }
        let next = launch()
        next.rename(names)
        await next.refresh()
        XCTAssertEqual(shots(session).map { next.imported[$0.id] }, old.map { names[$0] })
        XCTAssertEqual(next.missing, [])
        XCTAssertNil(next.interrupted)
    }

    /// Killed while Photos was at work, which goes on without the app and ends after the next start,
    /// even while the same shot is being copied again.
    func testPhotosFinishesAfterTheRestart() async {
        for isDuringCopy in [false, true] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            for asset in library.assets { library.delete(asset.id) }
            let files = Shots.pairs(2), card = ScriptedCard(files), session = await session(card), importer = launch(), reached = Counter(), goesOn = Counter(), start = library.added
            library.at = { step, number in
                guard step == .noted, number == start else { return }
                _ = reached.next()
                while goesOn.count == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            }
            importer.arrived = { _, _ in try? await forever(); return false }
            importer.start(shots(session), parts: .both, from: session)
            _ = await waitUntil { reached.count > 0 }
            let next = launch(), store = library
            await next.refresh()
            XCTAssertEqual(next.imported.count, 0)
            XCTAssertEqual(next.missing, [], "nothing says that it arrived")
            let finish: @Sendable () async -> Void = { _ = goesOn.next(); while store.assets.isEmpty { try? await Task.sleep(for: .milliseconds(5)) } }
            if isDuringCopy { card.before = { moment, _ in if moment == .copy("DSCF0001.RAF", half: true) { await finish() } } } else { await finish() }
            next.start(shots(session), parts: .both, from: session)
            let outcome = await ended(next)
            XCTAssertEqual(outcome, Importer.Outcome(end: .done, card: "X-T50", total: 2, arrived: 2, failures: []))
            check(files)
        }
    }

    /// He leaves the app in the middle of a file and comes back.
    func testAPauseInTheMiddleOfACopy() async {
        let files = Shots.pairs(3), card = ScriptedCard(files), session = await session(card), importer = launch(), once = Counter()
        importer.untilActive = { await Foreground.shared.wait() }
        card.before = { moment, _ in
            guard moment == .copy("DSCF0002.RAF", half: true), once.next() == 0 else { return }
            await MainActor.run { NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }
            // iOS has closed the session by now.
            throw CardError.unreadable("DSCF0002.RAF")
        }
        importer.start(shots(session), parts: .both, from: session)
        let isPaused = await waitUntil { importer.progress?.isPaused == true }
        XCTAssertTrue(isPaused)
        XCTAssertEqual(library.assets.count, 1)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .done, card: "X-T50", total: 3, arrived: 3, failures: []))
        check(files)
    }

    func testABackgroundPauseWaits() async {
        let session = await session(ScriptedCard(Shots.pairs(2))), importer = launch(), gate = AsyncStream.makeStream(of: Void.self)
        importer.untilActive = { for await _ in gate.stream { break } }
        importer.start(shots(session), parts: .both, from: session)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(library.assets.count, 0)
        gate.continuation.finish()
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 2)
    }

    /// The mark could not be saved, so the next start brings it along once more.
    func testAMarkThatWasNotSavedIsCarriedAgain() async {
        let session = await session(ScriptedCard(Shots.pairs(1))), importer = launch()
        importer.arrived = { _, _ in false }
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        XCTAssertEqual(outcome?.arrived, 1)
        XCTAssertEqual(carried, [])
        let next = launch()
        await next.refresh()
        XCTAssertEqual(carried, shots(session).map(\.id))
        XCTAssertEqual(library.assets.count, 1)
    }

    // MARK: The journal

    func testATornLineLosesNothingElse() throws {
        let url = place.appending(path: "j.jsonl"), journal = ImportJournal(url: url)
        try journal.load()
        try journal.begin(card: "X-T50", total: 3)
        try journal.adding("a", as: "1"); try journal.done("a")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"kind\":\"adding\",\"shot\":\"b".utf8))
        try handle.close()
        let next = ImportJournal(url: url)
        try next.load()
        XCTAssertEqual(next.entries, ["a": .init(asset: "1", isDone: true)])
        try next.adding("c", as: "3")
        let last = ImportJournal(url: url)
        try last.load()
        XCTAssertEqual(last.entries, ["a": .init(asset: "1", isDone: true), "c": .init(asset: "3", isDone: false)])
        XCTAssertEqual(last.run?.hasEnded, false)
        try last.rename(["1": "9"])
        XCTAssertEqual(last.entries["a"], .init(asset: "9", isDone: true))
    }

    func testWithoutAJournalNothingIsImported() async throws {
        let session = await session(ScriptedCard(Shots.pairs(1)))
        // A folder where the file should be: it can be neither read nor written.
        try FileManager.default.createDirectory(at: place.appending(path: "imports.jsonl"), withIntermediateDirectories: true)
        let importer = launch()
        importer.start(shots(session), parts: .both, from: session)
        let outcome = await ended(importer)
        guard case .refused = outcome?.end else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertEqual(library.assets.count, 0)
    }

    // MARK: Marks

    func testMarksOfACardAreKeptAndAYesComesAlong() async {
        let file = DecisionFile(url: place.appending(path: "decisions.json")), files = Shots.pairs(3)
        let center = self.center(launch())
        let model = LouppeModel(file: file, cards: center), session = center.connect(ScriptedCard(files))
        _ = await waitUntil { session.state == .open }
        let ids = session.photos.map(\.id)
        model.change { $0.mark([ids[2]], .yes); $0.mark([ids[0]], .yes); $0.mark([ids[1]], .no) }
        center.importer.start(CardPost(session, model: model).open, parts: .both, from: session)
        let outcome = await ended(center.importer)
        XCTAssertEqual(outcome?.arrived, 2)
        let assets = [ids[0], ids[2]].map { center.importer.imported[$0]! }
        XCTAssertEqual(model.decisions.order, [ids[2], assets[1], ids[0], assets[0]], "each beside its photo on the card")
        XCTAssertEqual(CardPost(session, model: model).assets, assets)
        XCTAssertTrue(CardPost(session, model: model).open.isEmpty)

        let later = LouppeModel(file: file, cards: self.center(launch()))
        await later.cards.importer.refresh()
        let back = later.cards.connect(ScriptedCard("Reader", files))
        _ = await waitUntil { back.state == .open }
        XCTAssertEqual(later.decisions.marks[ids[1]], .no)
        XCTAssertEqual(CardPost(back, model: later).picks, [ids[0], ids[2]])
        XCTAssertEqual(CardPost(back, model: later).assets, assets)
    }

    // MARK: The marks of the files

    /// The app with a card in it, as it starts.
    private func start(_ files: [(path: String, data: Data)]) async -> (model: LouppeModel, session: CardSession) {
        let center = self.center(launch())
        let model = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: center), session = center.connect(ScriptedCard(files))
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        await center.importer.refresh()
        return (model, session)
    }

    private func names() -> [[String]] { library.assets.map(\.names) }

    /// For every way to mark two files and every choice for pairs: what arrives is marked Yes, and nothing else.
    func testOnlyFilesMarkedYesAreImported() async {
        let marks: [Decision?] = [.yes, .no, nil]
        for isSeparate in [false, true] {
            for parts in ImportParts.allCases {
                for still in marks {
                    for raw in marks {
                        place = URL.temporaryDirectory.appending(path: UUID().uuidString)
                        for asset in library.assets { library.delete(asset.id) }
                        let (model, session) = await start(Shots.pairs(1)), shot = session.photos[0].id
                        model.cards.isSeparate = isSeparate
                        model.change { $0.mark([CardPhoto.file(.still, of: shot)], still); $0.mark([CardPhoto.file(.raw, of: shot)], raw) }
                        let post = CardPost(session, model: model), jobs = post.jobs(parts)
                        let expected: [String] = switch (still == .yes, raw == .yes) {
                        case (true, true): ["DSCF0001.JPG", "DSCF0001.RAF"]
                        case (true, false): ["DSCF0001.JPG"]
                        case (false, true): ["DSCF0001.RAF"]
                        case (false, false): []
                        }
                        let what = "\(String(describing: still)), \(String(describing: raw)), \(parts), \(isSeparate)"
                        XCTAssertEqual(jobs.count, expected.isEmpty ? 0 : 1, what)
                        XCTAssertEqual(post.open.count, jobs.count, what)
                        XCTAssertFalse(post.hasPairs, "the marks say it all: " + what)
                        XCTAssertEqual(post.bothFiles(jobs), still == .yes && raw == .yes ? 1 : 0, what)
                        guard !jobs.isEmpty else { continue }
                        model.cards.importer.start(jobs, from: session)
                        _ = await ended(model.cards.importer)
                        XCTAssertEqual(names(), [expected], what)
                    }
                }
            }
        }
    }

    /// Only the JPEG is marked and imported. The mark on the RAW, made later, brings it without a question.
    func testTheFileMarkedLaterFollows() async {
        for (first, second) in [(CardFile.Kind.still, CardFile.Kind.raw), (.raw, .still)] {
            for isSeparate in [false, true] {
                place = URL.temporaryDirectory.appending(path: UUID().uuidString)
                for asset in library.assets { library.delete(asset.id) }
                let files = Shots.pairs(2)
                var (model, session) = await start(files)
                let shot = session.photos[0].id, one = CardPhoto.file(first, of: shot), other = CardPhoto.file(second, of: shot)
                model.cards.isSeparate = isSeparate
                model.change { $0.mark([one], .yes) }
                XCTAssertEqual(CardPost(session, model: model).left, [one])
                model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
                _ = await ended(model.cards.importer)
                XCTAssertEqual([one, other, shot].map(model.isImported), [true, false, true])
                XCTAssertEqual(CardPost(session, model: model).left, [])
                let isSaved = await model.saved()
                XCTAssertTrue(isSaved)

                // The app starts anew and knows it from the journal.
                (model, session) = await start(files)
                model.cards.isSeparate = isSeparate
                XCTAssertEqual([one, other, shot].map(model.isImported), [true, false, true])
                XCTAssertEqual(CardPost(session, model: model).jobs(.both).count, 0)
                model.change { $0.mark([other], .yes) }
                var post = CardPost(session, model: model)
                XCTAssertEqual(post.open.map(\.id), [shot])
                XCTAssertEqual(post.rest(.both), [], "he said so with the mark")
                XCTAssertFalse(model.isImported(shot), "one of its files is still to come")
                XCTAssertTrue(ImportParts.allCases.allSatisfy { post.jobs($0).map(\.files.count) == [1] }, "whatever was chosen for pairs")
                XCTAssertFalse(post.hasPairs)
                XCTAssertEqual(post.seconds(post.jobs(.both)), 1)
                model.cards.importer.start(post.jobs(.both), from: session)
                let outcome = await ended(model.cards.importer)
                XCTAssertEqual(outcome?.arrived, 1)
                XCTAssertEqual(names().map(\.count), [1, 1])
                XCTAssertEqual(Set(names().flatMap(\.self)), ["DSCF0001.JPG", "DSCF0001.RAF"])
                XCTAssertEqual([one, other, shot].map(model.isImported), [true, true, true])
                post = CardPost(session, model: model)
                XCTAssertEqual(post.left, [])
                XCTAssertEqual(Set(post.assets), Set(library.assets.map(\.id)), "both can go into an album")
                XCTAssertTrue(ImportParts.allCases.allSatisfy { post.jobs($0, again: true, rest: true).isEmpty })
                _ = await model.saved()

                (model, session) = await start(files)
                XCTAssertTrue(CardPost(session, model: model).jobs(.both, again: true, rest: true).isEmpty)
            }
        }
    }

    /// The same in the view where both are one photo: marking the pair brings the file that is not there.
    func testMarkingTheWholePairLaterBringsTheOtherFile() async {
        let (model, session) = await start(Shots.pairs(1)), shot = session.photos[0].id
        model.change { $0.mark([CardPhoto.file(.still, of: shot)], .yes) }
        model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
        _ = await ended(model.cards.importer)
        model.change { $0.toggle(shot, .yes) }
        XCTAssertEqual(CardPost(session, model: model).left, [CardPhoto.file(.raw, of: shot)])
        model.cards.importer.start(CardPost(session, model: model).jobs(.jpeg), from: session)
        _ = await ended(model.cards.importer)
        XCTAssertEqual(names(), [["DSCF0001.JPG"], ["DSCF0001.RAF"]])
        XCTAssertTrue(model.isImported(shot))
    }

    /// Pairs marked as one photo go by the choice for pairs. It left the RAW out, so its import still needs an answer.
    func testAFileLeftOutByTheChoiceStillAsks() async {
        let (model, session) = await start(Shots.pairs(1)), shot = session.photos[0].id
        model.change { $0.mark([shot], .yes) }
        XCTAssertTrue(CardPost(session, model: model).hasPairs)
        model.cards.importer.start(CardPost(session, model: model).jobs(.jpeg), from: session)
        _ = await ended(model.cards.importer)
        for isSeparate in [false, true] {
            model.cards.isSeparate = isSeparate
            let post = CardPost(session, model: model)
            XCTAssertEqual(post.jobs(.both), [])
            XCTAssertEqual(post.rest(.both).map(\.id), [shot])
            XCTAssertEqual(post.jobs(.both, rest: true).map(\.key), [CardPhoto.file(.raw, of: shot)])
            XCTAssertEqual(post.left, [])
            XCTAssertEqual(session.photos.map(\.id).map(model.isImported), isSeparate ? [true, false] : [true])
        }
        // Unmarked, the RAW is not offered any more.
        model.change { $0.mark([CardPhoto.file(.raw, of: shot)], nil) }
        XCTAssertEqual(CardPost(session, model: model).jobs(.both, again: true, rest: true), [])
    }

    /// Marked one by one, both files come, as one photo, whatever he chose for pairs. The others go by the choice.
    /// Clearing takes only the marks of files that are in the library, in one step.
    func testFilesMarkedOneByOneComeWhateverIsChosen() async {
        let (model, session) = await start(Shots.pairs(3)), ids = session.photos.map(\.id)
        model.change { $0.mark([CardPhoto.file(.raw, of: ids[0])], .yes); $0.mark([CardPhoto.file(.still, of: ids[0])], .yes); $0.mark([ids[1]], .yes); $0.mark([ids[2]], .no) }
        var post = CardPost(session, model: model)
        XCTAssertFalse(post.hasExceptions([]))
        XCTAssertTrue(post.hasPairs && post.hasExceptions(post.jobs(.jpeg)))
        XCTAssertEqual(post.jobs(.jpeg).map { $0.files.map(\.name) }, [["DSCF0001.JPG", "DSCF0001.RAF"], ["DSCF0002.JPG"]])
        XCTAssertEqual(ImportSheet.bothFiles(post.bothFiles(post.jobs(.jpeg)), of: 2), "1 of them with both files.")
        model.cards.importer.start(post.jobs(.jpeg), from: session)
        _ = await ended(model.cards.importer)
        XCTAssertEqual(names(), [["DSCF0001.JPG", "DSCF0001.RAF"], ["DSCF0002.JPG"]])
        post = CardPost(session, model: model)
        XCTAssertEqual(post.rest(.both).map(\.id), [ids[1]])
        XCTAssertEqual(post.left, [])
        XCTAssertEqual(Set(post.settled), Set([.raw, .still].map { CardPhoto.file($0, of: ids[0]) }), "the mark of the second pair is about its RAW too")
        // After a restart the list breaks off before that RAW, so nothing tells that there is one.
        let files = Shots.pairs(3), last = "DSCF0002.RAF"
        let card = ScriptedCard(files.filter { !$0.path.hasSuffix(last) } + files.filter { $0.path.hasSuffix(last) }, portion: 5)
        card.before = { moment, _ in if moment == .list(1) { throw CardError.closed("It closed the connection.") } }
        let isSaved = await model.saved(), next = center(launch())
        XCTAssertTrue(isSaved)
        let restarted = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: next), part = next.connect(card)
        let isRead = await waitUntil { part.state == .open }
        XCTAssertTrue(isRead)
        await next.importer.refresh()
        XCTAssertEqual(part.shots[ids[1]]?.isPair, false)
        XCTAssertEqual(Set(CardPost(part, model: restarted).settled), Set(post.settled))
        // A mark of its own on the RAW that was left out is the answer.
        model.change { $0.mark([CardPhoto.file(.raw, of: ids[1])], nil); $0.mark([CardPhoto.file(.raw, of: ids[1])], .yes) }
        XCTAssertFalse(model.isImported(ids[1]))
        post = CardPost(session, model: model)
        XCTAssertEqual(post.jobs(.jpeg).map { $0.files.map(\.name) }, [["DSCF0002.RAF"]])

        let before = model.decisions, marks = post.settled, copies = library.assets.map(\.id)
        model.change { $0.mark(marks, nil) }
        XCTAssertEqual(model.decisions.marks, [CardPhoto.file(.raw, of: ids[1]): .yes, ids[2]: .no].merging(copies.map { ($0, .yes) }) { $1 })
        post = CardPost(session, model: model)
        XCTAssertEqual(post.jobs(.jpeg).map { $0.files.map(\.name) }, [["DSCF0002.RAF"]], "what is still to come stays so")
        XCTAssertEqual([CardPhoto.file(.still, of: ids[1]), ids[0]].map(model.isImported), [true, true])
        model.change { $0.mark([ids[0]], .yes) }
        XCTAssertEqual(CardPost(session, model: model).open.map(\.id), [ids[1]], "marked again, it is known to be there")
        for _ in 0..<2 { _ = model.undo(in: session.ids) }
        XCTAssertEqual(model.decisions.marks, before.marks)
        XCTAssertEqual(model.decisions.order, before.order)
    }

    // MARK: Files that are not there

    /// The mark of a shot with one file says nothing about a file the card does not have.
    func testAFileThatIsNotMarkedYesStaysThoughItsPartnerNeverWasThere() async {
        for hasRaw in [false, true] {
            for decision in [Decision.no, nil] {
                place = URL.temporaryDirectory.appending(path: UUID().uuidString)
                let files = Shots.pairs(2).filter { $0.path.hasSuffix(hasRaw ? "RAF" : "JPG") }
                let (model, session) = await start(files), shot = session.photos[0].id
                model.change { $0.mark([shot], .yes) }
                model.cards.isSeparate = true
                model.change { $0.mark([session.photos[0].id], decision) }
                let post = CardPost(session, model: model)
                XCTAssertEqual(post.picks, [])
                XCTAssertEqual(post.left, [])
                XCTAssertTrue(ImportParts.allCases.allSatisfy { post.jobs($0, again: true, rest: true).isEmpty })
                for ids in [Set([shot]), session.photos.reduce(into: []) { $0.insert($1.id) }] { XCTAssertEqual(model.picks(in: ids), []) }
            }
        }
    }

    /// Only the RAW was marked Yes, and it is gone: in the same run, after a restart, or because he deleted it in the camera.
    func testAMarkOnAFileThatIsGoneBringsNothing() async {
        var (model, session) = await start(Shots.pairs(2))
        let shot = session.photos[0].id, jpegs = Shots.pairs(2).filter { $0.path.hasSuffix("JPG") }
        model.change { $0.mark([CardPhoto.file(.raw, of: shot)], .yes) }
        session.isShown = true
        session.disconnect()
        session.reconnect(ScriptedCard(jpegs))
        let isBack = await waitUntil { session.state == .open }
        XCTAssertTrue(isBack)
        for _ in 0..<2 {
            let post = CardPost(session, model: model)
            XCTAssertNil(session.shots[shot]?.raw)
            XCTAssertNil(model.decisions[shot], "the JPEG was never marked")
            XCTAssertNil(model.decisions.onlyYes(of: shot))
            XCTAssertEqual(post.picks, [])
            XCTAssertTrue(ImportParts.allCases.allSatisfy { post.jobs($0, again: true, rest: true).isEmpty })
            let isSaved = await model.saved()
            XCTAssertTrue(isSaved)
            (model, session) = await start(jpegs)
        }
        XCTAssertEqual(model.decisions.marks, [CardPhoto.file(.raw, of: shot): .yes], "the mark is kept, should the file come back")
    }

    /// The RAW lies on one card and the JPEG on another, and only the RAW is marked.
    func testTwoCardsWithAFileEach() async {
        let (model, raws) = await start(Shots.pairs(1).filter { $0.path.hasSuffix("RAF") }), shot = raws.photos[0].id
        let jpegs = model.cards.connect(ScriptedCard("Copy", Shots.pairs(1, raw: false)))
        _ = await waitUntil { jpegs.state == .open }
        XCTAssertEqual(jpegs.photos.map(\.id), [shot])
        model.change { $0.mark([CardPhoto.file(.raw, of: shot)], .yes) }
        XCTAssertEqual(CardPost(raws, model: model).jobs(.both).map { $0.files.map(\.name) }, [["DSCF0001.RAF"]])
        XCTAssertEqual(CardPost(jpegs, model: model).jobs(.both), [])
        var nothing = jpegs.shots[shot]!
        nothing.still = nil
        XCTAssertNil(model.cards.importer.job(nothing, .both, again: true, rest: true))
    }

    /// He marked a card of JPEGs. The RAWs that lie beside them on another day were never his question.
    func testARawThatWasNotThereWhenTheJPEGCameStillAsks() async {
        var (model, session) = await start(Shots.pairs(1, raw: false))
        let shot = session.photos[0].id
        model.change { $0.mark([shot], .yes) }
        model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
        _ = await ended(model.cards.importer)
        _ = await model.saved()
        (model, session) = await start(Shots.pairs(1))
        XCTAssertEqual(session.photos.map(\.id), [shot])
        var post = CardPost(session, model: model)
        XCTAssertEqual(post.jobs(.both), [])
        XCTAssertEqual(post.left, [])
        XCTAssertEqual(post.rest(.both).map(\.id), [shot])
        XCTAssertTrue(model.isImported(shot))
        // His own mark on the RAW is the answer.
        model.change { $0.mark([CardPhoto.file(.raw, of: shot)], nil); $0.mark([CardPhoto.file(.raw, of: shot)], .yes) }
        post = CardPost(session, model: model)
        XCTAssertEqual(post.jobs(.both).map { $0.files.map(\.name) }, [["DSCF0001.RAF"]])
    }

    /// Taken from the list, the file that is still to come loses its mark, and the one in the library keeps its own.
    func testTakingALateFileFromTheListLeavesTheOther() async {
        for isMarkedTogether in [true, false] {
            place = URL.temporaryDirectory.appending(path: UUID().uuidString)
            let (model, session) = await start(Shots.pairs(1)), shot = session.photos[0].id, raw = CardPhoto.file(.raw, of: shot), jpeg = CardPhoto.file(.still, of: shot)
            model.change { $0.mark([jpeg], .yes) }
            model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
            _ = await ended(model.cards.importer)
            model.change { $0.mark([isMarkedTogether ? shot : raw], .yes) }
            XCTAssertEqual(CardPost(session, model: model).left, [raw])
            let left = CardPost(session, model: model).left
            model.change { $0.mark(left, nil) }
            XCTAssertEqual([jpeg, raw].map { model.decisions[$0] }, [.yes, nil])
            XCTAssertEqual(CardPost(session, model: model).assets.count, 1)
        }
    }

    /// Only the file marked Yes comes again after its photo was deleted.
    func testAgainIsAboutTheFileMarkedYes() async {
        let files = Shots.pairs(1)
        var (model, session) = await start(files)
        let shot = session.photos[0].id
        model.change { $0.mark([shot], .yes) }
        model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
        _ = await ended(model.cards.importer)
        library.delete(library.assets[0].id)
        model.change { $0.mark([CardPhoto.file(.still, of: shot)], .no) }
        _ = await model.saved()
        (model, session) = await start(files)
        let post = CardPost(session, model: model)
        XCTAssertEqual(post.missing.map(\.id), [shot])
        XCTAssertEqual(post.jobs(.both), [])
        model.cards.importer.start(post.jobs(.jpeg, again: true), from: session)
        _ = await ended(model.cards.importer)
        XCTAssertEqual(names(), [["DSCF0001.RAF"]])
        XCTAssertEqual([CardPhoto.file(.raw, of: shot), CardPhoto.file(.still, of: shot)].map(model.isImported), [true, false])
    }

    /// Journals from before this version name no files: everything of the shot is there.
    func testAnOlderJournalCoversBothFiles() async throws {
        let (model, session) = await start(Shots.pairs(1)), shot = session.photos[0].id
        model.change { $0.mark([shot], .yes) }
        model.cards.importer.start(CardPost(session, model: model).jobs(.both), from: session)
        _ = await ended(model.cards.importer)
        let url = place.appending(path: "imports.jsonl")
        let old = try String(contentsOf: url, encoding: .utf8).replacing(/,?"files":\[[^\]]*\]/, with: "").replacing(/,?"whole":true/, with: "").replacing("{,", with: "{")
        XCTAssertFalse(old.contains("files") || old.contains("whole"))
        try old.write(to: url, atomically: true, encoding: .utf8)
        let (later, back) = await start(Shots.pairs(1))
        later.change { $0.mark([CardPhoto.file(.raw, of: shot)], .no) }
        XCTAssertEqual([CardPhoto.file(.raw, of: shot), CardPhoto.file(.still, of: shot), shot].map(later.isImported), [true, true, true])
        XCTAssertEqual(CardPost(back, model: later).jobs(.both, again: true, rest: true), [])
    }
}

/// A file of a photo as Photos keeps it. Photos hands it over on a thread of its own.
private func storedBytes(_ id: String, _ type: PHAssetResourceType) async throws -> Data {
    final class Box: @unchecked Sendable { var data = Data() }
    let box = Box(), asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject)
    let resource = try XCTUnwrap(PHAssetResource.assetResources(for: asset).first { $0.type == type })
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
        PHAssetResourceManager.default().requestData(for: resource, options: nil) { box.data.append($0) } completionHandler: { if let error = $0 { done.resume(throwing: error) } else { done.resume() } }
    }
    return box.data
}

/// With the real Photos library of the simulator. The photos are dated 2001, away from the test trips.
@MainActor final class PhotosStoreTests: XCTestCase {
    private var place = URL.temporaryDirectory

    override func setUp() async throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw XCTSkip("Run AccessTests first: they end with full access") }
        place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    }

    private func file(_ name: String, _ data: Data) throws -> ImportedFile {
        let place = place.appending(path: UUID().uuidString + "-" + name)
        try data.write(to: place)
        return ImportedFile(place: place, file: CardFile(path: name, size: Int64(data.count), modified: nil)!)
    }

    private let day = "2001:05:05 12:00:00"
    private let photo = Photo(id: "card:x", date: Date(timeIntervalSince1970: 989_056_800), coordinate: Coordinate(latitude: 42.5, longitude: 23.5))

    private func raf() throws -> Data {
        if let real = ProcessInfo.processInfo.environment["POCKET_RAF"], let name = try FileManager.default.contentsOfDirectory(atPath: real).filter({ $0.hasSuffix(".RAF") && Shots.isHere(URL(fileURLWithPath: real).appending(path: $0)) }).sorted().first {
            return try Data(contentsOf: URL(fileURLWithPath: real).appending(path: name))
        }
        return Shots.raf(Shots.jpeg(0.4, date: day))
    }

    func testARAFAndAJPEGAreOnePhotoWithBothFilesUnchanged() async throws { try await checkPair("DSCF0001.JPG", Shots.jpeg(0.4, date: day)) }

    /// Skipped, and not passed, where Photos refuses this pair.
    func testARAFAndAHEIFAreOnePhotoWithBothFilesUnchanged() async throws {
        do { try await checkPair("DSCF0002.HIF", Shots.file(Shots.image(0.7, width: 900, height: 600), type: .heic, date: day)) } catch let error as PHPhotosError {
            throw XCTSkip("Photos refuses a RAF with a HEIF: \(error.code.rawValue)")
        }
    }

    private func checkPair(_ name: String, _ still: Data) async throws {
        let raf = try raf(), raw = (name as NSString).deletingPathExtension + ".RAF"
        let id = try await PhotosStore().add([try file(name, still), try file(raw, raf)], date: photo.date, place: photo.coordinate.map { PlaceGuess.Place(coordinate: $0, accuracy: 0) }) { _ in }
        let asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject)
        let resources = PHAssetResource.assetResources(for: asset)
        XCTAssertEqual(asset.creationDate, photo.date)
        XCTAssertEqual(asset.location?.coordinate.latitude ?? 0, 42.5, accuracy: 0.001)
        print("NOTE \(name) + RAF (\(raf.count) bytes): accepted as \(resources.map { "\($0.type.rawValue) \($0.originalFilename) \($0.uniformTypeIdentifier)" }), \(asset.pixelWidth)x\(asset.pixelHeight)")
        XCTAssertEqual(resources.map(\.type).filter { [.photo, .alternatePhoto].contains($0) }.count, 2)
        for (type, data, file) in [(PHAssetResourceType.photo, still, name), (.alternatePhoto, raf, raw)] {
            let resource = try XCTUnwrap(resources.first { $0.type == type })
            XCTAssertEqual(resource.originalFilename, file)
            let kept = try await storedBytes(id, type)
            XCTAssertEqual(kept, data, "\(file) is unchanged")
        }
        let present = await PhotosStore().present([id, "nothing/L0/001"])
        XCTAssertEqual(present, [id])
    }

    /// The test card has a real one. Photos reads the date in it, with its time zone.
    func testAVideoKeepsItsOwnDate() async throws {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        var video: CardFile?
        let card = FolderCard(URL(fileURLWithPath: folder))
        for try await files in card.list() { video = video ?? files.first { $0.kind == .video } }
        let found = try XCTUnwrap(video), data = try Data(contentsOf: URL(fileURLWithPath: folder).appending(path: found.path))
        let own = try await AVURLAsset(url: URL(fileURLWithPath: folder).appending(path: found.path)).load(.creationDate)?.load(.dateValue)
        let head = try await PictureFile(file: found, card: card).head()
        XCTAssertNotNil(head.stamp)
        let id = try await PhotosStore().add([try file("DSCF0009.MOV", data)], date: nil, place: nil) { _ in }
        let asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject)
        XCTAssertEqual(asset.creationDate!.timeIntervalSince1970, try XCTUnwrap(own).timeIntervalSince1970, accuracy: 1)
    }

    /// The journal could not be written: the photo must not appear without its name on disk.
    func testWithoutANoteNothingIsAdded() async throws {
        final class Box: @unchecked Sendable { var id: String? }
        let box = Box(), before = PHAsset.fetchAssets(with: nil).count
        do {
            _ = try await PhotosStore().add([try file("DSCF0001.JPG", Shots.jpeg(0.2, date: day))], date: photo.date, place: nil) { box.id = $0; throw POSIXError(.EIO) }
            XCTFail("added without a note")
        } catch { XCTAssertEqual((error as? POSIXError)?.code, .EIO) }
        XCTAssertEqual(PHAsset.fetchAssets(with: nil).count, before)
        let present = await PhotosStore().present([box.id!])
        XCTAssertEqual(present, [])
    }

    func testABrokenFileIsRefusedAndNothingIsAdded() async throws {
        let before = PHAsset.fetchAssets(with: nil).count
        do {
            _ = try await PhotosStore().add([try file("DSCF0001.JPG", Data(repeating: 3, count: 900))], date: photo.date, place: nil) { _ in }
            XCTFail("no picture")
        } catch { print("NOTE broken file: \((error as NSError).domain) \((error as NSError).code), \(Importer.reason(error, [CardFile(path: "A.JPG", size: 1, modified: nil)!]))") }
        XCTAssertEqual(PHAsset.fetchAssets(with: nil).count, before)
    }

    /// Also the guess of places: a wrong or lost one would go unseen. His own photos stand in Lisbon around the shots.
    func testAWholeImportIntoPhotos() async throws {
        let lisbon = Coordinate(latitude: 38.7139, longitude: -9.1394), porto = Coordinate(latitude: 41.1496, longitude: -8.6110), day = "2001:12:20"
        let noon = try XCTUnwrap(ISO8601DateFormatter().date(from: "2001-12-20T10:00:00Z"))
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@ AND creationDate < %@", noon.addingTimeInterval(-9 * 86400) as NSDate, noon.addingTimeInterval(-86400) as NSDate)
        if PHAsset.fetchAssets(with: options).count == 0 {
            let picture = Shots.jpeg(0.6, width: 120, height: 90, date: nil)
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                for hour in stride(from: -8 * 24, through: 8 * 24, by: 2) {
                    let request = PHAssetCreationRequest.forAsset()
                    request.creationDate = noon.addingTimeInterval(Double(hour) * 3600)
                    request.location = CLLocation(latitude: lisbon.latitude + Double(hour % 5) * 0.0004, longitude: lisbon.longitude)
                    request.addResource(with: .photo, data: picture, options: nil)
                }
                // Guesses that another device made. Taken for true, they would leave the shots without a clear place.
                for minute in stride(from: -150.0, through: 30, by: 10) {
                    let request = PHAssetCreationRequest.forAsset()
                    request.creationDate = noon.addingTimeInterval(minute * 60)
                    request.location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: porto.latitude, longitude: porto.longitude), altitude: 0, horizontalAccuracy: GuessMark.rounded(2059), verticalAccuracy: -1, timestamp: noon)
                    request.addResource(with: .photo, data: picture, options: nil)
                }
            }
        }
        // The RAF of the third says nothing of the place that its JPEG has.
        var files = Shots.pairs(4, day: day)
        let own = try XCTUnwrap(files.firstIndex { $0.path.hasSuffix("DSCF0003.JPG") })
        files[own].data = Shots.jpeg(0.2, date: Shots.date(2, day: day), place: porto)
        let session = CardSession(ScriptedCard(files), pictures: CardPictures(folder: place.appending(path: "pictures")))
        session.open()
        _ = await waitUntil { session.state == .open }
        let shots = session.photos.map { session.shots[$0.id]! }

        func launch() async -> (LouppeModel, PlaceSearch) {
            let importer = Importer(journal: ImportJournal(url: place.appending(path: "j")), folder: place.appending(path: "import"))
            importer.untilActive = {}
            let model = LouppeModel(file: DecisionFile(url: place.appending(path: "decisions.json")), cards: CardCenter(importer: importer)), search = PlaceSearch()
            await model.load()
            search.look(for: session, in: model)
            _ = await waitUntil { !search.found.places.isEmpty }
            return (model, search)
        }
        func bring(_ jobs: [Importer.Job], _ importer: Importer, _ search: PlaceSearch?) async -> Importer.Outcome? {
            importer.start(jobs, from: session, search: search)
            _ = await waitUntil(30) { importer.outcome != nil }
            return importer.outcome
        }
        func spot(_ id: String?) throws -> CLLocation? { try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [XCTUnwrap(id)], options: nil).firstObject).location }

        let (model, search) = await launch(), importer = model.cards.importer
        let off = await bring(shots[..<1].compactMap { importer.job($0, .both) }, importer, nil)
        XCTAssertEqual([off?.arrived, off?.guessed], [1, 0], "\(String(describing: off))")
        let on = await bring(shots[1..<3].compactMap { importer.job($0, .both) } + [importer.job(shots[3], .jpeg)].compactMap(\.self), importer, search)
        XCTAssertEqual([on?.arrived, on?.guessed], [3, 2], "\(String(describing: on))")
        // The RAW that follows after a new start gets the place of its JPEG, and no guess is evidence for the next.
        let (later, again) = await launch(), next = later.cards.importer, ids = shots.compactMap { next.imported[$0.id] }
        XCTAssertEqual(next.earlierPlaces?.given.keys.sorted(), [shots[1].id, shots[3].id])
        XCTAssertEqual(next.earlierPlaces?.doubtful, Set(ids))
        let rest = await bring([next.job(shots[3], .raw, rest: true)].compactMap(\.self), next, again)
        XCTAssertEqual(rest?.guessed, 1, "\(String(describing: rest))")

        let assets = PhotoAssets.fetch(ids)
        XCTAssertEqual(ids.compactMap { assets[$0]?.creationDate }.map { Int($0.timeIntervalSince1970) }, session.photos.map { Int($0.date.timeIntervalSince1970) }, "dated as on the camera")
        XCTAssertNil(try spot(ids[0]), "he did not ask for it")
        for id in [ids[1], ids[3], next.asset(of: CardPhoto.file(.raw, of: shots[3].id))] {
            let found = try XCTUnwrap(spot(id))
            XCTAssertLessThan(Coordinate(latitude: found.coordinate.latitude, longitude: found.coordinate.longitude).distance(to: lisbon), 3)
            XCTAssertTrue(GuessMark.isOn(found.horizontalAccuracy), "\(found.horizontalAccuracy)")
        }
        XCTAssertEqual(try XCTUnwrap(spot(ids[2])).coordinate.latitude, porto.latitude, accuracy: 0.001, "its own place stays")
        for (id, name) in [(ids[1], "DSCF0002"), (ids[2], "DSCF0003")] {
            for (type, end) in [(PHAssetResourceType.photo, ".JPG"), (.alternatePhoto, ".RAF")] {
                let kept = try await storedBytes(id, type)
                XCTAssertEqual(kept, files.first { $0.path.hasSuffix(name + end) }?.data, "\(name + end) is unchanged")
            }
        }
    }
}
