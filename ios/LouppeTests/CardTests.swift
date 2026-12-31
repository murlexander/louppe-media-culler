import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

private func file(_ path: String, _ size: Int64 = 100, _ time: TimeInterval = 1_790_000_000) -> CardFile { CardFile(path: path, size: size, modified: Date(timeIntervalSince1970: time))! }
private func head(_ stamp: String?) -> PictureFile.Head { var head = PictureFile.Head(); head.stamp = stamp; return head }

final class CardFileTests: XCTestCase {
    func testOnlyPicturesAndVideosCount() {
        XCTAssertEqual(CardFile(path: "DCIM/100_FUJI/DSCF0001.RAF", size: 1, modified: nil)?.kind, .raw)
        XCTAssertEqual(CardFile(path: "a/DSCF0001.hif", size: 1, modified: nil)?.kind, .still)
        XCTAssertEqual(CardFile(path: "DSCF0001.MOV", size: 1, modified: nil)?.kind, .video)
        for name in ["._DSCF0001.RAF", "DSCF0001.XMP", "DSCF0001.THM", "README", ".RAF"] { XCTAssertNil(CardFile(path: "DCIM/" + name, size: 1, modified: nil), name) }
        XCTAssertNil(CardFile(path: "DSCF0001.RAF", size: 0, modified: nil), "an empty file holds no picture")
    }

    func testAFolderIsReadWithItsSubfoldersAndLeftAsItIs() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString), manager = FileManager.default
        for path in ["DCIM/100_FUJI/DSCF0002.JPG", "DCIM/100_FUJI/DSCF0001.RAF", "DCIM/101_FUJI/DSCF0001.JPG", "DCIM/100_FUJI/._DSCF0001.RAF", ".Trashes/x.JPG", "note.txt", "top.mov"] {
            let place = root.appending(path: path)
            try manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: place)
        }
        try manager.createSymbolicLink(at: root.appending(path: "loop"), withDestinationURL: root)
        let before = try manager.subpathsOfDirectory(atPath: root.path).sorted()
        let card = FolderCard(root)
        var found: [String] = []
        for try await files in card.list() { found += files.map(\.path) }
        XCTAssertEqual(found, ["top.mov", "DCIM/100_FUJI/DSCF0001.RAF", "DCIM/100_FUJI/DSCF0002.JPG", "DCIM/101_FUJI/DSCF0001.JPG"])

        let one = CardFile(path: "DCIM/100_FUJI/DSCF0001.RAF", size: 27, modified: nil)!
        let part = try await card.read(one, at: 5, count: 8)
        XCTAssertEqual(String(decoding: part, as: UTF8.self), "100_FUJI")
        do { _ = try await card.read(one, at: 20, count: 20); XCTFail("too much was asked for") } catch { XCTAssertEqual(error as? CardError, .incomplete("DSCF0001.RAF")) }
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try await card.copy(one, to: copy) { _ in }
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: root.appending(path: one.path)))
        XCTAssertEqual(try manager.subpathsOfDirectory(atPath: root.path).sorted(), before)

        try manager.moveItem(at: root, to: root.appendingPathExtension("gone"))
        XCTAssertFalse(card.isPresent)
        do { _ = try await card.read(one, at: 0, count: 5); XCTFail("the drive is gone") } catch { XCTAssertEqual(error as? CardError, .disconnected) }
        do { for try await _ in card.list() {}; XCTFail("the drive is gone") } catch { XCTAssertEqual(error as? CardError, .disconnected) }
    }
}

final class CardAssemblerTests: XCTestCase {
    /// Puts files in and answers for each new shot with this moment, at once or after the last file from the end.
    private func shots(_ files: [CardFile], isBackwards: Bool = false, stamp: (CardFile) -> String?) -> [String: CardPhoto] {
        var assembler = CardAssembler(), result: [String: CardPhoto] = [:], started: [CardAssembler.New] = []
        func finish(_ new: CardAssembler.New) {
            for one in assembler.finish(new, head(stamp(new.file))).named {
                XCTAssertNil(result[one.shot.id], "two shots of one name")
                result[one.shot.id] = one.shot
            }
        }
        defer { XCTAssertEqual(result.count, isBackwards ? started.count : result.count, "each has a name in the end") }
        for file in files {
            switch assembler.place(file) {
            case .new(let new): if isBackwards { started.append(new) } else { finish(new) }
            case .partner(let id):
                guard let id else { break }
                let both = assembler.files(of: file)!
                (result[id]!.raw, result[id]!.still) = both
            case .twice: break
            }
        }
        for new in started.reversed() { finish(new) }
        return result
    }

    func testFilesOfOneNameInOneFolderAreOneShot() {
        let files = [file("A/DSCF0001.RAF"), file("A/DSCF0001.JPG"), file("A/DSCF0002.HIF"), file("A/dscf0002.raf"), file("A/DSCF0003.JPG"), file("A/DSCF0004.MOV"), file("A/DSCF0001.RAF")]
        let found = shots(files) { "20261204" + $0.base.suffix(1) }
        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(found.values.count(where: \.isPair), 2)
        let second = found.values.first { $0.still?.type == "hif" }!
        XCTAssertEqual(second.raw?.name, "dscf0002.raf")
        XCTAssertEqual(second.files(.both).map(\.type), ["hif", "raf"], "the camera’s picture first")
        XCTAssertEqual(second.files(.jpeg).map(\.type), ["hif"])
        XCTAssertEqual(second.files(.raw).map(\.type), ["raf"])
        let lone = found.values.first { $0.shown.name == "DSCF0003.JPG" }!
        XCTAssertEqual(lone.files(.raw).map(\.type), ["jpg"], "a lone file is imported whatever is chosen for pairs")
    }

    func testAThirdFileAndACopyElsewhereStayShotsOfTheirOwn() {
        let found = shots([file("A/DSCF0001.RAF"), file("A/DSCF0001.JPG"), file("A/DSCF0001.HIF"), file("B/DSCF0001.JPG")]) { _ in "20261204" }
        XCTAssertEqual(found.count, 3, "nothing is left out")
        XCTAssertEqual(Set(found.values.flatMap { $0.files(.both).map(\.path) }).count, 4)
    }

    /// Marks are kept by name, and a camera is read from its newest shot on.
    func testTheOrderOfReadingChangesNoName() {
        let day = 86400.0, now = 1_790_000_000.0
        let files = [
            file("A/DSCF0001.RAF"), file("A/DSCF0001.JPG"), file("A/DSCF0001.HIF"), file("B/DSCF0001.JPG"), file("B/DSCF0002.JPG"), file("A/DSCF0002.JPG"),
            file("A/DSCF0003.JPG", 100, now - 30 * day), file("B/DSCF0003.JPG"), file("A/DSCF0004.MOV"), file("B/DSCF0004.MOV"),
        ]
        for stamp in ["20260921151320", nil] {
            let one = shots(files) { _ in stamp }.mapValues { $0.files(.both).map(\.path) }
            let other = shots(files, isBackwards: true) { _ in stamp }.mapValues { $0.files(.both).map(\.path) }
            XCTAssertEqual(one.count, 9)
            XCTAssertEqual(one, other)
        }
    }

    func testAShotKeepsItsNameInAnotherReader() {
        let raw = file("DCIM/100_FUJI/DSCF0001.RAF", 87_481_856), jpeg = file("DCIM/100_FUJI/DSCF0001.JPG", 14_000_000)
        let here = shots([raw, jpeg]) { _ in "20261204124806.70" }.keys
        // Another order, the folder chosen one level lower, another clock on the files.
        let there = shots([file("100_FUJI/DSCF0001.JPG", 14_000_000, 1), file("100_FUJI/DSCF0001.RAF", 87_481_856, 2)]) { _ in "20261204124806.70" }.keys
        let alone = shots([raw]) { _ in "20261204124806.70" }.keys
        XCTAssertEqual(Array(here), Array(there))
        XCTAssertEqual(Array(here), Array(alone), "the JPEG was deleted on the camera since")
        let other = shots([raw]) { _ in "20261205101112.30" }.keys
        XCTAssertNotEqual(Array(here), Array(other), "the DSCF0001 of another card")
    }

    func testWithoutACameraClockTheTimeZoneDoesNotMatter() {
        let file1 = file("DCIM/A/X.JPG", 500, 1_790_000_123), moved = file("DCIM/A/X.JPG", 500, 1_790_000_123 + 5.5 * 3600), later = file("DCIM/A/X.JPG", 500, 1_790_000_321)
        func id(_ file: CardFile) -> String { shots([file]) { _ in nil }.keys.first! }
        XCTAssertEqual(id(file1), id(moved))
        XCTAssertNotEqual(id(file1), id(later))
        // The date that iOS gives for a file of an X-T50. The app crashed on it.
        XCTAssertFalse(id(file("DCIM/A/X.JPG", 500, 1e19)).isEmpty)
    }
}

final class PictureFileTests: XCTestCase {
    private func picture(_ name: String, _ data: Data) -> (PictureFile, ScriptedCard) {
        let card = ScriptedCard([(name, data)])
        return (PictureFile(file: card.portions[0][0], card: card), card)
    }

    func testARAFIsReadOnlyWhereItsJPEGLies() async throws {
        let jpeg = Shots.file(Shots.image(0.3, width: 4416, height: 2944, isNoisy: true), type: .jpeg, date: "2026:12:04 12:48:06", quality: 0.95)
        XCTAssertGreaterThan(jpeg.count, 4 << 20, "larger than a camera answers at once")
        let (raf, card) = picture("DSCF0001.RAF", Shots.raf(jpeg, sensor: 40_000_000, offset: 300))
        let head = try await raf.head()
        XCTAssertEqual(head.stamp, "20261204124806.70")
        XCTAssertEqual(head.date, ISO8601DateFormatter().date(from: "2026-12-04T10:48:06Z")!.addingTimeInterval(0.7))
        XCTAssertEqual(head.zone?.secondsFromGMT(), 7200)
        XCTAssertEqual([head.width, head.height], [4416, 2944])
        XCTAssertNotNil(head.thumbnail)
        XCTAssertEqual(card.reads.reduce(0) { $0 + $1.count }, PictureFile.headSize)
        let before = card.reads.count
        let picture = try await raf.picture(side: 1400)
        XCTAssertEqual(picture.width, 1400)
        let reads = card.reads[before...]
        XCTAssertEqual(reads.reduce(0) { $0 + $1.count }, 4096 + jpeg.count, "the header and the JPEG, nothing of the sensor")
        XCTAssertLessThanOrEqual(reads.map(\.count).max()!, 2 << 20)
        let whole = try await raf.picture(side: 0)
        XCTAssertEqual(whole.width, 4416)
    }

    func testMissingBytesAreAFailure() async throws {
        let (raf, card) = picture("DSCF0001.RAF", Shots.raf(Shots.jpeg(0.3, date: "2026:12:04 12:48:06")))
        card.short = ["DSCF0001.RAF"]
        do { _ = try await raf.picture(side: 300); XCTFail("half a picture is none") } catch { XCTAssertEqual(error as? CardError, .incomplete("DSCF0001.RAF")) }
        // A header that points past the end of the file.
        let (cut, _) = picture("DSCF0002.RAF", Shots.raf(Shots.jpeg(0.3, width: 3000, height: 2000, date: nil)).prefix(4000))
        do { _ = try await cut.picture(side: 300); XCTFail("the file is cut off") } catch { XCTAssertEqual(error as? CardError, .incomplete("DSCF0002.RAF")) }
        let (junk, _) = picture("DSCF0003.JPG", Data(repeating: 7, count: 5000))
        do { _ = try await junk.picture(side: 300); XCTFail("no picture") } catch { XCTAssertEqual(error as? CardError, .unreadable("DSCF0003.JPG")) }
    }

    func testOtherFormatsAreReadThroughRanges() async throws {
        for type in [UTType.heic, .tiff] {
            let (file, _) = picture("A." + type.preferredFilenameExtension!, Shots.file(Shots.image(0.6, width: 3000, height: 2000, isNoisy: true), type: type, date: "2026:12:04 12:48:06"))
            let head = try await file.head(), image = try await file.picture(side: 600)
            XCTAssertEqual(head.stamp, "20261204124806.70", "\(type)")
            XCTAssertEqual([head.width, head.height], [3000, 2000])
            XCTAssertEqual(image.width, 600)
        }
        // An X-T50 puts so much between its facts and its picture.
        var long = Shots.jpeg(0.6, date: "2026:12:04 12:48:06")
        let filling = Data([0xFF, 0xEF, 0x9C, 0x42]) + Data(count: 40_000), facts = 4 + Int(long[4]) << 8 + Int(long[5])
        for _ in 0..<3 { long.insert(contentsOf: filling, at: facts) }
        let head = try await picture("A.JPG", long).0.head()
        XCTAssertEqual(head.stamp, "20261204124806.70")
        XCTAssertNotNil(head.thumbnail)
    }

    /// As NEF, ARW and CR2 are built: a small JPEG, a large one, and sensor data that is a JPEG in name only.
    func testATIFFRawIsReadOnlyWhereItsJPEGsLie() async throws {
        for isLittle in [true, false] {
            let small = Shots.jpeg(0.3, width: 600, height: 400, date: nil), large = Shots.file(Shots.image(0.3, width: 3000, height: 2000, isNoisy: true), type: .jpeg, date: nil)
            let data = Shots.tiffRAW(small: small, large: large, sensor: 20_000_000, orientation: 6, isLittle: isLittle)
            let (raw, card) = picture("A.NEF", data)
            let head = try await raw.head()
            XCTAssertEqual([head.width, head.height], [2000, 3000], "it lies on its side")
            XCTAssertEqual(head.stamp, "20261204124806.70")
            XCTAssertEqual(head.zone?.secondsFromGMT(), 7200)
            XCTAssertLessThan(card.reads.reduce(0) { $0 + $1.count }, 150 << 10)
            let before = card.reads.count
            let tile = try await raw.picture(side: 500), preview = try await raw.picture(side: 1400), whole = try await raw.picture(side: 0)
            XCTAssertEqual([tile.width, tile.height], [333, 500])
            XCTAssertEqual([preview.width, preview.height], [933, 1400])
            XCTAssertEqual([whole.width, whole.height], [2000, 3000])
            XCTAssertLessThan(card.reads[before...].reduce(0) { $0 + $1.count }, small.count + 2 * large.count + 200_000)
        }
    }

    /// The layout is Canon’s as published. No real CR3 was at hand.
    func testACR3IsReadOnlyWhereItsJPEGLies() async throws {
        let jpeg = Shots.jpeg(0.3, width: 1620, height: 1080, date: nil)
        let (raw, card) = picture("A.CR3", Shots.cr3(jpeg, orientation: 8))
        let image = try await raw.picture(side: 1400)
        XCTAssertEqual([image.width, image.height], [933, 1400])
        XCTAssertLessThan(card.reads.reduce(0) { $0 + $1.count }, jpeg.count + 150_000)
    }

    func testADamagedRAWEndsInsteadOfRunningOn() async throws {
        let small = Shots.jpeg(0.3, width: 600, height: 400, date: nil)
        let good = Shots.tiffRAW(small: small, large: small, sensor: 5000, orientation: 1, isLittle: true)
        var random = SplitMix(state: 5)
        for _ in 0..<300 {
            var bad = good
            for _ in 0..<6 { bad[Int.random(in: 4..<400, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            let (raw, _) = picture("A.NEF", bad)
            _ = try? await raw.head()
            _ = try? await raw.picture(side: 500)
        }
    }

    /// Every format with bytes changed at random, cut off at random, and with lengths no file can have.
    func testDamagedHeadersEndInEveryFormat() async throws {
        let small = Shots.jpeg(0.3, width: 160, height: 120, date: nil)
        let formats: [(name: String, data: Data)] = [
            ("A.NEF", Shots.tiffRAW(small: small, large: small, sensor: 3000, orientation: 1, isLittle: false)), ("A.CR3", Shots.cr3(small, orientation: 1).prefix(small.count + 2000)),
            ("A.RAF", Shots.raf(small, sensor: 3000)), ("A.MOV", Shots.movie(seconds: 3, media: 2000)),
        ]
        var random = SplitMix(state: 9)
        for (name, good) in formats {
            for round in 0..<200 {
                var bad = Data(good)
                for _ in 0..<(round % 5) { bad[Int.random(in: 0..<min(bad.count, 400), using: &random)] = Bool.random(using: &random) ? 0xFF : UInt8.random(in: 0...255, using: &random) }
                if round % 3 == 0 { bad = bad.prefix(Int.random(in: 1..<bad.count, using: &random)) }
                let (file, _) = picture(name, bad)
                _ = try? await file.head()
                if name != "A.MOV" { _ = try? await file.picture(side: 500) }
            }
        }
        // The length of the second part, written with 64 bits, is as large as it can be.
        for (name, kind, part) in [("B.CR3", "crx ", "free"), ("B.MOV", "qt  ", "free"), ("C.MOV", "qt  ", "moov")] {
            var box = Data([0, 0, 0, 16])
            box.append(Data("ftyp\(kind)".utf8))
            box.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
            box.append(Data(part.utf8))
            box.append(contentsOf: [0x7F] + [UInt8](repeating: 0xFF, count: 7))
            box.append(Data("mvhd".utf8))
            box.append(Data(count: 400))
            let (file, _) = picture(name, box)
            _ = try? await file.head()
        }
    }
}

@MainActor final class CardSessionTests: XCTestCase {
    private func pictures() -> CardPictures { CardPictures(folder: URL.temporaryDirectory.appending(path: UUID().uuidString)) }
    private func center(_ store: any PhotoStore = MemoryStore()) -> CardCenter {
        let center = CardCenter(importer: Importer(journal: ImportJournal(url: URL.temporaryDirectory.appending(path: UUID().uuidString)), store: store, folder: URL.temporaryDirectory.appending(path: UUID().uuidString)), pictures: pictures())
        center.isSeparate = false
        return center
    }

    func testPhotosAppearWhileTheCardIsStillBeingListed() async {
        // Listed from the oldest on. The camera gives out nothing until twenty shots are listed.
        let card = ScriptedCard("X-T50", Shots.pairs(40), portion: 20, isCamera: true) { Double($0.suffix(8).prefix(4))! * 10 }, isListed = Counter()
        card.before = { moment, card in
            if case .list(let part) = moment, part >= 2 {
                try await Task.sleep(for: .milliseconds(200))
                _ = isListed.next()
                while card.isPresent { try await Task.sleep(for: .milliseconds(10)) }
            } else if case .read = moment { while isListed.count == 0 { try await Task.sleep(for: .milliseconds(5)) } }
        }
        let session = center().connect(card)
        let isShown = await waitUntil { session.photos.count >= 20 }
        XCTAssertTrue(isShown, "\(session.photos.count)")
        XCTAssertEqual(session.state, .listing)
        XCTAssertEqual(card.reads.map(\.name), ([10] + (11...20).reversed() + (1...9).reversed()).map { String(format: "DSCF%04d.RAF", $0) }, "the newest of those listed so far, one read each")
        XCTAssertNotNil(ImageLoader.shared.readyTile(session.photos[0].id), "with their thumbnails")
        card.pull()
        let isOver = await waitUntil { session.state == .disconnected }
        XCTAssertTrue(isOver)
        XCTAssertEqual(session.photos.count, 20, "what was found stays")
    }

    func testAWholeCard() async {
        var files = Shots.pairs(30)
        files.append(("DCIM/100_FUJI/DSCF0100.MOV", Shots.movie(seconds: 12)))
        files.append(("DCIM/100_FUJI/DSCF0101.JPG", Data(repeating: 1, count: 3000)))
        let session = center().connect(ScriptedCard(files.shuffled(), portion: 7))
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(session.photos.count, 32)
        XCTAssertEqual(session.shots.values.count(where: \.isPair), 30)
        XCTAssertEqual(session.photos.count(where: \.isVideo), 1)
        XCTAssertEqual(session.photos.map(\.date), session.photos.map(\.date).sorted())
    }

    func testAnEmptyCardAndOneThatStaysClosed() async {
        let empty = center().connect(ScriptedCard([]))
        let isOpen = await waitUntil { empty.state == .open }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(CardWords.state(empty.state, 0), "No photos or videos")
        let card = ScriptedCard(Shots.pairs(2))
        card.before = { moment, _ in if case .list = moment { throw CardError.closed("It is locked.") } }
        let locked = center().connect(card)
        let isClosed = await waitUntil { locked.state == .closed("It is locked.") }
        XCTAssertTrue(isClosed)
        card.before = { _, _ in }
        locked.open()
        let isOpened = await waitUntil { locked.state == .open }
        XCTAssertTrue(isOpened, "trying again works")
    }

    /// Pulled at every step there is while listing: nothing hangs, and the card comes back whole.
    func testPulledAtAnyMomentAndBack() async {
        let files = Shots.pairs(6)
        for step in 0..<20 {
            let center = center(), card = ScriptedCard(files, portion: 3), count = Counter()
            card.before = { _, card in if count.next() == step { card.pull() } }
            let session = center.connect(card)
            session.isShown = true
            let isSettled = await waitUntil { session.state == .open || session.state == .disconnected }
            XCTAssertTrue(isSettled, "step \(step): \(session.state)")
            if session.state == .open { center.disconnect(card) }
            XCTAssertEqual(session.state, .disconnected)
            // In another reader, under another name.
            center.connect(ScriptedCard("Reader", files, portion: 5))
            let isBack = await waitUntil { center.sessions.contains { $0.state == .open && $0.photos.count == 6 } }
            XCTAssertTrue(isBack, "step \(step)")
            if !session.photos.isEmpty, session.state == .open { XCTAssertEqual(center.sessions.count, 1, "the open grid goes on with it") }
        }
    }

    func testAnotherCardIsNotTakenForThisOne() async {
        let center = center(), first = ScriptedCard(Shots.pairs(5)), session = center.connect(first)
        session.isShown = true
        _ = await waitUntil { session.state == .open }
        center.disconnect(first)
        let other = center.connect(ScriptedCard(Shots.pairs(5, day: "2026:12:05")))
        _ = await waitUntil { other.state == .open }
        XCTAssertEqual(session.state, .disconnected)
        XCTAssertEqual(center.sessions.count, 2)
        XCTAssertTrue(Set(session.shots.keys).isDisjoint(with: other.shots.keys), "the same names on two cards")
    }

    /// A card in the open grid, and gone.
    private func pulled(_ files: [(path: String, data: Data)], from center: CardCenter) async -> CardSession {
        let card = ScriptedCard(files), session = center.connect(card)
        session.isShown = true
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        center.disconnect(card)
        XCTAssertEqual(session.state, .disconnected)
        return session
    }

    func testAFolderChosenInPlaceOfOneThatIsGone() async {
        for (files, expected) in [(Shots.pairs(5), CardSession.Successor.same), (Shots.pairs(5, day: "2026:12:05"), .other), ([], .other)] {
            let center = center(), old = await pulled(Shots.pairs(5), from: center), new = center.connect(ScriptedCard(files))
            XCTAssertEqual(old.successor(new), .unknown)
            let isKnown = await waitUntil { old.successor(new) != .unknown }
            XCTAssertTrue(isKnown)
            XCTAssertEqual(old.successor(new), expected)
            XCTAssertEqual(center.sessions.count, expected == .same ? 1 : 2)
        }
        let center = center(), old = await pulled(Shots.pairs(5), from: center), card = ScriptedCard(Shots.pairs(5))
        card.pull()
        let new = center.connect(card), isKnown = await waitUntil { old.successor(new) != .unknown }
        XCTAssertTrue(isKnown)
        XCTAssertEqual(old.successor(new), .gone)
        XCTAssertEqual(center.sessions.map(\.id), [old.id])
    }

    func testAGridWithoutPhotosGoesOnWithTheNextCardOfItsName() async {
        let center = center(), session = await pulled([], from: center)
        XCTAssertFalse(center.connect(ScriptedCard("Reader", Shots.pairs(2))) === session)
        XCTAssertTrue(center.connect(ScriptedCard(Shots.pairs(3))) === session)
        let isBack = await waitUntil { session.state == .open && session.photos.count == 3 }
        XCTAssertTrue(isBack)
    }

    /// In the background iOS may tell of a card that is back before it tells that it was gone, or never.
    func testACardThatWasBackBeforeItWasGone() async {
        let center = center(), files = Shots.pairs(4), first = ScriptedCard(files), session = center.connect(first)
        session.isShown = true
        _ = await waitUntil { session.state == .open }
        let second = center.connect(ScriptedCard("Reader", files))
        _ = await waitUntil { second.state == .open }
        XCTAssertEqual(center.sessions.count, 2)
        center.disconnect(first)
        XCTAssertEqual(center.sessions.map(\.id), [session.id])
        XCTAssertFalse(center.isGone(session.photos[0].id))
        let isBack = await waitUntil { session.state == .open }
        XCTAssertTrue(isBack)
        XCTAssertEqual(session.photos.count, 4)
        center.disconnect(session.card!)
        XCTAssertTrue(center.isGone(session.photos[0].id))
        XCTAssertFalse(center.isGone("elsewhere"))
    }

    func testPhotosDeletedOnTheCameraLeaveTheList() async {
        let center = center(), files = Shots.pairs(5), first = ScriptedCard(files), session = center.connect(first)
        session.isShown = true
        _ = await waitUntil { session.state == .open }
        center.disconnect(first)
        center.connect(ScriptedCard(Array(files.dropFirst(2))))
        let isBack = await waitUntil { session.state == .open }
        XCTAssertTrue(isBack)
        XCTAssertEqual(session.photos.count, 4)
    }

    func testAPictureStaysAfterTheCardIsGoneAndIsReadOnce() async throws {
        let pictures = pictures(), card = ScriptedCard(Shots.pairs(1)), queue = CardQueue(width: 1)
        let session = CardSession(card, pictures: pictures)
        session.open()
        _ = await waitUntil { session.state == .open }
        let id = session.photos[0].id, before = card.reads.count
        async let one = pictures.preview(id, .ahead), two = pictures.preview(id, .inView)
        _ = try await (one, two)
        XCTAssertEqual(card.reads.count - before, 2, "header and JPEG, once for both")
        session.disconnect()
        let kept = try await pictures.preview(id, .tile)
        XCTAssertEqual(kept.width, 900)
        _ = queue
    }

    /// One answer lost while listing must not give a shot another name.
    func testALostAnswerWhileListingIsAskedAgain() async {
        let files = Shots.pairs(3), good = CardSession(ScriptedCard(files), pictures: pictures()), card = ScriptedCard(files), count = Counter()
        card.before = { moment, _ in if moment == .read("DSCF0002.RAF"), count.next() < 2 { throw CardError.incomplete("DSCF0002.RAF") } }
        let session = CardSession(card, pictures: pictures())
        for one in [good, session] { one.open() }
        let isOpen = await waitUntil { good.state == .open && session.state == .open }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(Set(session.shots.keys), Set(good.shots.keys))
        XCTAssertNil(session.problem)
    }

    func testAnUnreadablePictureSaysSoAndIsTriedAgain() async {
        let pictures = pictures(), card = ScriptedCard(Shots.pairs(1)), session = CardSession(card, pictures: pictures)
        session.open()
        _ = await waitUntil { session.state == .open }
        let id = session.photos[0].id
        card.short = ["DSCF0001.RAF"]
        do { _ = try await pictures.preview(id, .tile); XCTFail("half a picture") } catch {}
        XCTAssertEqual(pictures.unreadable, [id])
        card.short = []
        _ = try? await pictures.preview(id, .tile)
        XCTAssertEqual(pictures.unreadable, [])
    }

    func testPermission() async {
        let finder = Finder(), center = CardCenter(finder: finder, importer: Importer(journal: ImportJournal(url: URL.temporaryDirectory.appending(path: UUID().uuidString)), store: MemoryStore(), folder: URL.temporaryDirectory.appending(path: UUID().uuidString)))
        await center.askForAccess()
        XCTAssertTrue(center.hasNoAnswer)
        finder.answer = .denied
        await center.askForAccess()
        XCTAssertEqual(center.access, .denied)
        XCTAssertFalse(center.hasNoAnswer)
        let session = center.connect(ScriptedCard(Shots.pairs(1)), needsAccess: true)
        XCTAssertEqual(session.state, .waiting)
        center.accessChanged(.allowed)
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
    }

    private final class Finder: CardFinder {
        var answer = CardCenter.Access.unknown
        private weak var center: CardCenter?
        func start(center: CardCenter) { self.center = center }
        func askForAccess() async { center?.accessChanged(answer) }
        func cameBack() {}
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    /// 0 first.
    func next() -> Int { lock.withLock { value += 1; return value - 1 } }
}
