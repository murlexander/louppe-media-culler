import ImageCaptureCore
import XCTest
@testable import Pocket

/// A camera or card reader as ImageCaptureCore behaves: answers on other threads, or never, and a
/// session that can close at any moment.
@MainActor private final class FakeCamera: CameraDevice {
    weak var card: CameraCard?
    var hasSession = false
    var all: [FakeItem] = []
    /// What happens after the n-th request for a session, counted from 0.
    var onOpen: (Int) async -> Void = { _ in }
    private(set) var opens = 0
    private(set) var ends = 0
    private(set) var isClosed = false
    var items: [any CameraItem] { all }
    var isPluggedIn = true
    private(set) var isDropped = false
    func vanished() { isDropped = true; card?.gone() }

    func openSession() {
        opens += 1
        let number = opens - 1
        Task { await onOpen(number) }
    }

    func close() { isClosed = true; hasSession = false }
    /// Closed as the app asked.
    func endSession() { ends += 1; end() }

    func answer() { hasSession = true; card?.opened(nil) }
    func list() { card?.added(all); card?.ready() }
    func end() { hasSession = false; card?.closed(nil) }

    /// Opens and lists at once, each time.
    func behave() { onOpen = { [weak self] _ in self?.answer(); self?.list() } }

    func add(_ files: [(path: String, data: Data)]) { all += files.map { FakeItem($0.path, $0.data, self) } }

    /// The card of this camera, with little patience.
    func plugIn(isCamera: Bool = true, session: Double = 5, answer: Double = 3, first: Double = 1) -> CameraCard {
        var patience = CameraCard.Patience()
        (patience.session, patience.relist, patience.news, patience.answer, patience.address) = (session, 0.5, 0.3, answer, 1)
        (patience.silence, patience.first) = (1, first)
        let card = CameraCard(name: "X-T50", isCamera: isCamera, self, patience: patience)
        self.card = card
        return card
    }
}

private final class FakeItem: CameraItem, @unchecked Sendable {
    let place: String
    let data: Data
    /// What the camera says, when that is not the truth.
    var claims: Int64?
    var length: Int64 { claims ?? Int64(data.count) }
    /// How long its copy is, when that is more than `data`. The rest is empty and takes no room on the disk.
    var stretched: UInt64?
    let changed: Date?
    private weak var camera: FakeCamera?
    /// The session it was listed in. Items of a session that is over give no answers.
    var session: Int?
    /// How long a download takes. It writes ten parts and says nothing of its progress.
    var slowness = 0.0
    /// Fails or changes what an answer would be. Runs on the main thread.
    var onRead: @MainActor () -> (any Error)? = { nil }
    private(set) var saves = 0
    var onSave: @MainActor (URL) -> (any Error)? = { _ in nil }
    var address: (@MainActor () -> URL)?

    init(_ place: String, _ data: Data, _ camera: FakeCamera, changed: Date = Date(timeIntervalSince1970: 1_790_000_000)) {
        (self.place, self.data, self.camera, self.changed) = (place, data, camera, changed)
    }

    @MainActor private func isOpen(_ camera: FakeCamera?) -> Bool { camera?.hasSession == true && (session == nil || session == camera?.opens) }

    static let noSession = NSError(domain: "com.apple.ImageCaptureCore", code: -21348)

    private func answer(_ work: @escaping @MainActor (FakeCamera?) -> Void) { Task { @MainActor [self] in work(camera) } }

    func read(at offset: Int64, count: Int, then: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        answer { [self] camera in
            if let error = onRead() ?? (isOpen(camera) ? nil : Self.noSession) { return then(nil, error) }
            // Past the end there is nothing, and no error.
            guard Int(offset) + count <= data.count else { return then(nil, nil) }
            then(data.subdata(in: Int(offset)..<Int(offset) + count), nil)
        }
    }

    func fetchThumbnail(then: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        answer { [self] camera in
            // As the framework does: it asks its delegate also about what the app wanted itself.
            if camera?.card?.wantsThumbnail(self) != true { return then(nil, NSError(domain: "com.apple.ImageCaptureCore", code: -20098)) }
            then(Shots.jpeg(0.5, width: 160, height: 120, date: nil), nil)
        }
    }

    func fetchAddress(then: @escaping @Sendable (URL?, (any Error)?) -> Void) {
        answer { [self] _ in if let address { then(address(), nil) } else { then(nil, NSError(domain: "com.apple.ImageCaptureCore", code: -9922)) } }
    }

    func save(to place: URL, then: @escaping @Sendable (String?, (any Error)?) -> Void) -> Progress? {
        answer { [self] camera in
            saves += 1
            if let error = onSave(place) ?? (isOpen(camera) ? nil : Self.noSession) { return then(nil, error) }
            if slowness > 0 { return write(to: place, then) }
            do {
                try data.write(to: place)
                if let stretched { let file = try FileHandle(forWritingTo: place); try file.truncate(atOffset: stretched); try file.close() }
                then(place.lastPathComponent, nil)
            } catch { then(nil, error) }
        }
        return nil
    }

    private func write(to place: URL, _ then: @escaping @Sendable (String?, (any Error)?) -> Void) {
        Task { [self] in
            // Under a name of its own until it is whole.
            let part = place.deletingLastPathComponent().appending(path: ".part"), size = data.count / 10 + 1
            for number in 1...10 {
                try? await Task.sleep(for: .seconds(slowness / 10))
                try? data.prefix(number * size).write(to: part)
            }
            do { try FileManager.default.moveItem(at: part, to: place); then(place.lastPathComponent, nil) } catch { then(nil, error) }
        }
    }
}

private final class Highest: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Int64 = 0
    var value: Int64 { lock.withLock { held } }
    func see(_ new: Int64) { lock.withLock { held = max(held, new) } }
}

@MainActor final class CameraCardTests: XCTestCase {
    private var place = URL.temporaryDirectory
    private let library = MemoryStore()

    override func setUp() async throws {
        place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    }

    private func session(_ card: any Card) -> CardSession { CardSession(card, pictures: CardPictures(folder: place.appending(path: "pictures"))) }

    private func importer() -> Importer {
        let importer = Importer(journal: ImportJournal(url: place.appending(path: "imports.jsonl")), store: library, folder: place.appending(path: "import"))
        importer.untilActive = {}
        importer.freeSpace = { 1 << 40 }
        return importer
    }

    private func bring(_ session: CardSession, _ importer: Importer) async -> Importer.Outcome? {
        importer.start(session.photos.map { session.shots[$0.id]! }, parts: .both, from: session)
        _ = await waitUntil(20) { importer.outcome != nil }
        return importer.outcome
    }

    func testACameraListsAndImports() async {
        let camera = FakeCamera(), files = Shots.pairs(3)
        camera.behave(); camera.add(files)
        let session = session(camera.plugIn())
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen, "\(session.state)")
        XCTAssertEqual(session.photos.count, 3)
        let outcome = await bring(session, importer())
        XCTAssertEqual(outcome?.arrived, 3)
        XCTAssertEqual(library.assets.flatMap(\.data).map(\.count).sorted(), files.map(\.data.count).sorted())
    }

    // MARK: Thumbnails

    /// The framework refuses the app’s own request unless its delegate allows that file.
    func testAThumbnailTheAppAsksForIsAllowed() async throws {
        let camera = FakeCamera()
        camera.behave(); camera.add([("DCIM/100_FUJI/DSCF0001.MOV", Shots.movie(seconds: 3)), ("DCIM/100_FUJI/DSCF0002.MOV", Shots.movie(seconds: 3))])
        let card = camera.plugIn(), session = session(card)
        session.open()
        _ = await waitUntil { session.state == .open }
        let video = session.photos.map { session.shots[$0.id]! }.first { $0.video?.name == "DSCF0001.MOV" }!
        let still = try await VideoFrame.first(of: video.video!, on: card, side: 300)
        XCTAssertEqual(still.width, 160)
        XCTAssertFalse(card.wantsThumbnail(camera.all[1]), "nothing the app did not ask for")
    }

    // MARK: Sessions

    /// The card is back and still lists its files when the import goes on.
    func testContinueRightAfterAReplug() async {
        let files = Shots.pairs(4), before = FakeCamera()
        before.behave(); before.add(files)
        let session = session(before.plugIn()), importer = importer()
        session.open()
        _ = await waitUntil { session.state == .open }
        before.card?.gone(); session.disconnect()
        let after = FakeCamera()
        after.add(files)
        after.onOpen = { [weak after] _ in
            after?.answer()
            try? await Task.sleep(for: .milliseconds(700))
            after?.list()
        }
        session.reconnect(after.plugIn())
        importer.start(session.photos.map { session.shots[$0.id]! }, parts: .both, from: session)
        XCTAssertFalse(importer.isRunning, "not before the list is complete")
        _ = await waitUntil { session.state == .open }
        let outcome = await bring(session, importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .done, card: "X-T50", total: 4, arrived: 4, failures: []))
        XCTAssertEqual(library.assets.count, 4)
    }

    /// An address is good for one session only.
    func testAnAddressIsForgottenWithItsSession() async throws {
        let data = Shots.raf(Shots.jpeg(0.3, date: Shots.date(1))), reader = FakeCamera(), good = place.appending(path: "good.RAF"), old = place.appending(path: "old.RAF")
        reader.behave(); reader.add([("DCIM/100_FUJI/DSCF0001.RAF", data)])
        try data.write(to: good)
        reader.all[0].address = { reader.opens == 1 ? old : good }
        let card = reader.plugIn(isCamera: false)
        var files: [CardFile] = []
        for try await some in card.list() { files += some }
        let first = try await card.address(of: files[0])
        XCTAssertEqual(first, old)
        reader.end()
        try await card.copy(files[0], to: place.appending(path: "copy.RAF")) { _ in }
        XCTAssertEqual(try Data(contentsOf: place.appending(path: "copy.RAF")), data)
        XCTAssertEqual(reader.opens, 2)
    }

    /// The first try leaves a part of the file behind.
    func testAPartOfAFileDoesNotStopTheSecondTry() async throws {
        let data = Shots.raf(Shots.jpeg(0.3, date: Shots.date(1))), reader = FakeCamera()
        reader.behave(); reader.add([("DCIM/100_FUJI/DSCF0001.RAF", data)])
        let good = place.appending(path: "good.RAF"), folder = place
        try data.write(to: good)
        var asked = 0
        reader.all[0].address = {
            asked += 1
            if asked > 1 { return good }
            // By the time the app reads there, the session is gone.
            reader.end()
            return folder
        }
        let card = reader.plugIn(isCamera: false)
        var files: [CardFile] = []
        for try await some in card.list() { files += some }
        let copy = place.appending(path: "copy.RAF")
        try await card.copy(files[0], to: copy) { _ in }
        XCTAssertEqual(try Data(contentsOf: copy), data)
        XCTAssertEqual(asked, 2)
    }

    /// The reader is still plugged in and gives nothing out any more.
    func testAReaderThatStopsAnsweringWasNotDisconnected() async {
        let camera = FakeCamera()
        camera.behave(); camera.add(Shots.pairs(3))
        let session = session(camera.plugIn()), importer = importer()
        session.open()
        _ = await waitUntil { session.state == .open }
        for item in camera.all where item.place.contains("0002") { item.onSave = { _ in FakeItem.noSession } }
        let outcome = await bring(session, importer)
        XCTAssertEqual(outcome?.end, .refused("X-T50 stopped answering. Unplug it and plug it in again."))
        XCTAssertEqual(outcome?.arrived, 1)
        // The same with the cable out.
        for item in camera.all where item.place.contains("0002") { item.onSave = { [weak camera] _ in camera?.card?.gone(); return FakeItem.noSession } }
        let second = await bring(session, importer)
        XCTAssertEqual(second?.end, .disconnected)
    }

    func testASessionThatClosesWhileListingEndsAndCanBeTriedAgain() async {
        for listed in [0, 2] {
            let camera = FakeCamera()
            camera.add(Shots.pairs(3))
            camera.onOpen = { [weak camera] number in
                guard let camera else { return }
                camera.answer()
                if number > 0 { return camera.list() }
                if listed > 0 { camera.card?.added(Array(camera.all[..<(listed * 2)])) }
                try? await Task.sleep(for: .milliseconds(600))
                camera.end()
            }
            let session = session(camera.plugIn()), why = "It closed the connection. Try again, or unplug it and plug it in again."
            session.open()
            let hasEnded = await waitUntil { session.state != .listing }
            XCTAssertTrue(hasEnded, "it must not load for ever")
            if listed == 0 { XCTAssertEqual(session.state, .closed(why)) } else {
                XCTAssertEqual(session.state, .open)
                XCTAssertEqual(session.photos.count, listed)
                XCTAssertEqual(session.problem, why)
                XCTAssertTrue(session.isCutShort)
            }
            session.open()
            let isOpen = await waitUntil { session.state == .open && session.photos.count == 3 }
            XCTAssertTrue(isOpen, "\(session.state)")
            XCTAssertNil(session.problem)
            XCTAssertFalse(session.isCutShort)
        }
    }

    /// Files are found, and their session closes before they could be read.
    func testReadingThatWaitsForAClosedSessionEnds() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(2))
        for item in camera.all { item.onRead = { FakeItem.noSession } }
        camera.onOpen = { [weak camera] _ in
            camera?.answer(); camera?.card?.added(camera!.all)
            try? await Task.sleep(for: .milliseconds(200))
            camera?.end()
        }
        let session = session(camera.plugIn())
        session.open()
        let hasEnded = await waitUntil { if case .closed = session.state { true } else { false } }
        XCTAssertTrue(hasEnded, "\(session.state)")
    }

    /// The clock of a first try that failed runs out during the second one.
    func testTheEndOfOneTryDoesNotEndTheNext() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(1))
        camera.onOpen = { [weak camera] number in
            if number == 0 {
                try? await Task.sleep(for: .seconds(1))
                camera?.card?.opened(NSError(domain: "com.apple.ImageCaptureCore", code: -9943))
            } else {
                try? await Task.sleep(for: .milliseconds(900))
                camera?.answer(); camera?.list()
            }
        }
        let session = session(camera.plugIn(session: 1.5))
        session.open()
        _ = await waitUntil { session.state == .closed("It is locked. Unlock it and tap Trust if it asks.") }
        session.open()
        let hasEnded = await waitUntil { session.state != .listing }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(session.state, .open)
    }

    func testADeviceThatNeverAnswersIsSaid() async {
        let camera = FakeCamera(), session = session(camera.plugIn(session: 0.3))
        session.open()
        let hasEnded = await waitUntil { if case .closed(let why) = session.state { why.hasPrefix("It does not answer.") } else { false } }
        XCTAssertTrue(hasEnded, "\(session.state)")
    }

    // MARK: A list that comes in pieces

    private func files(_ card: CameraCard) async throws -> [CardFile] {
        var files: [CardFile] = []
        for try await some in card.list() { files += some }
        return files
    }

    /// Listing again after a lock takes longer than the app waits for the next file, all in all.
    func testAListThatComesSlowlyAgainIsWaitedFor() async {
        let camera = FakeCamera(), files = Shots.pairs(6)
        camera.add(files)
        for item in camera.all { item.session = 1 }
        camera.onOpen = { [weak camera] number in
            guard let camera else { return }
            camera.answer()
            if number == 0 { return camera.list() }
            // New objects for the same files, one every 0.3 seconds. The app waits 0.5 for each.
            let old = camera.all
            camera.all = []
            for item in old {
                try? await Task.sleep(for: .milliseconds(300))
                let new = FakeItem(item.place, item.data, camera)
                new.session = 2
                camera.all.append(new)
                camera.card?.added([new])
            }
            camera.card?.ready()
        }
        let session = session(camera.plugIn())
        session.open()
        _ = await waitUntil { session.state == .open }
        camera.end()
        let outcome = await bring(session, importer())
        XCTAssertEqual(outcome, Importer.Outcome(end: .done, card: "X-T50", total: 6, arrived: 6, failures: []))
    }

    /// The end of the second list never comes, though every file does.
    func testASecondListWithoutAnEndIsEnough() async throws {
        let camera = FakeCamera(), place = place
        camera.add(Shots.pairs(2))
        camera.onOpen = { [weak camera] number in camera?.answer(); if number == 0 { camera?.list() } else { camera?.card?.added(camera!.all) } }
        let card = camera.plugIn(), files = try await files(card)
        camera.end()
        try await card.copy(files[3], to: place.appending(path: "copy")) { _ in }
        // Past the time after which a list without an end counts as stuck.
        try await Task.sleep(for: .seconds(1.5))
        try await card.copy(files[0], to: place.appending(path: "other")) { _ in }
        XCTAssertEqual(camera.opens, 2)
    }

    /// Only a part of the files is listed again. The rest is not broken.
    func testASecondListThatStopsIsSaidAndCanBeTriedAgain() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(3))
        let all = camera.all
        camera.onOpen = { [weak camera] number in
            guard let camera else { return }
            camera.answer()
            camera.all = number == 1 ? Array(all.prefix(2)) : all
            if number == 1 { camera.card?.added(camera.all) } else { camera.list() }
        }
        let session = session(camera.plugIn()), importer = importer()
        session.open()
        _ = await waitUntil { session.state == .open }
        camera.end()
        let outcome = await bring(session, importer), why = "It has not listed all its files again. Try again, or unplug it and plug it in again."
        XCTAssertEqual(outcome?.failures, [], "no file is called broken")
        XCTAssertEqual(outcome?.end, .refused(why))
        let isSaid = await waitUntil { session.isCutShort }
        XCTAssertTrue(isSaid)
        XCTAssertEqual(session.problem, why)
        session.open()
        let isWhole = await waitUntil { session.state == .open && !session.isCutShort }
        XCTAssertTrue(isWhole)
        let rest = await bring(session, importer)
        XCTAssertEqual(rest?.end, .done)
        XCTAssertEqual(library.assets.count, 3)
    }

    /// The session opens and no end of the list ever comes, with or without some files.
    func testAListThatNeverEndsIsSaidAndCanBeTriedAgain() async {
        for listed in [0, 4] {
            let camera = FakeCamera(), why = "It stopped before its list was complete. Try again, or unplug it and plug it in again."
            camera.add(Shots.pairs(3))
            camera.onOpen = { [weak camera] number in
                guard let camera else { return }
                camera.answer()
                if number > 0 { return camera.list() }
                // Each file starts the wait again: 1.6 seconds for four, and the app waits 1.
                for item in camera.all.prefix(listed) { try? await Task.sleep(for: .milliseconds(400)); camera.card?.added([item]) }
            }
            let session = session(camera.plugIn())
            session.open()
            let hasEnded = await waitUntil(5) { session.state != .listing }
            XCTAssertTrue(hasEnded, "it must not load for ever")
            if listed == 0 { XCTAssertEqual(session.state, .closed(why)) } else {
                XCTAssertEqual(session.photos.count, 2)
                XCTAssertEqual(session.problem, why)
            }
            session.open()
            let isOpen = await waitUntil(5) { session.state == .open && session.photos.count == 3 && !session.isCutShort }
            XCTAssertTrue(isOpen, "\(session.state)")
            XCTAssertEqual(camera.opens, 2, "a new session, since the old one was stuck")
        }
    }

    /// A Sony in its MTP mode is silent for minutes, gives out everything at once, and does so in every session.
    func testAListThatComesAllAtOnceAfterALongSilence() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(3))
        camera.onOpen = { [weak camera] _ in
            camera?.answer()
            try? await Task.sleep(for: .seconds(1.6))
            camera?.list()
        }
        let session = session(camera.plugIn(first: 10))
        session.slowness = .milliseconds(300)
        session.open()
        XCTAssertFalse(session.isSlow)
        let isSlow = await waitUntil { session.isSlow }
        XCTAssertTrue(isSlow, "it says that it still waits")
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen, "\(session.state)")
        XCTAssertEqual(session.photos.count, 3)
        // Far longer than the app waits for a list that came in portions.
        camera.end()
        let outcome = await bring(session, importer())
        XCTAssertEqual(outcome?.end, .done)
        XCTAssertEqual(library.assets.count, 3)
        XCTAssertEqual(camera.opens, 2)
    }

    /// An iPhone turns down the first session, and says a moment later that it may be opened.
    func testAnUnlockedDeviceOpensByItself() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(2))
        camera.onOpen = { [weak camera] number in
            if number > 0 { camera?.answer(); camera?.list() } else { camera?.card?.opened(NSError(domain: "com.apple.ImageCaptureCore", code: -9943)) }
        }
        let session = session(camera.plugIn())
        session.open()
        let isLocked = await waitUntil { session.state == .closed("It is locked. Unlock it and tap Trust if it asks.") }
        XCTAssertTrue(isLocked, "\(session.state)")
        camera.card?.unlocked()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen, "\(session.state)")
        XCTAssertEqual(session.photos.count, 2)
        XCTAssertNil(session.problem)
    }

    /// Unplugged while the app was in the background, and iOS never said so.
    func testACameraThatIsNoLongerThereIsDropped() async {
        let camera = FakeCamera()
        camera.isPluggedIn = false
        camera.onOpen = { [weak camera] _ in camera?.answer() }
        let session = session(camera.plugIn(first: 30))
        session.open()
        let isGone = await waitUntil { session.state == .disconnected }
        XCTAssertTrue(isGone, "\(session.state)")
        XCTAssertTrue(camera.isDropped)
    }

    /// The same after its list was complete, when nothing waits for it any more.
    func testAListedCameraThatIsNoLongerThereIsDropped() async {
        let camera = FakeCamera()
        camera.add(Shots.pairs(2))
        camera.behave()
        let card = camera.plugIn(), session = session(card)
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        XCTAssertFalse(card.dropIfGone())
        camera.isPluggedIn = false
        XCTAssertTrue(card.dropIfGone())
        XCTAssertTrue(camera.isDropped)
        XCTAssertFalse(card.isPresent)
    }

    /// A few cameras cannot read from the middle of a file.
    func testACameraThatGivesOutWholeFilesOnly() async throws {
        let camera = FakeCamera()
        camera.add(Shots.pairs(5))
        for item in camera.all { item.onRead = { NSError(domain: "com.apple.ImageCaptureCore", code: -9934) } }
        camera.behave()
        let session = session(camera.plugIn())
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen, "\(session.state)")
        XCTAssertEqual(session.photos.count, 5)
        XCTAssertEqual(session.shots.values.count(where: \.isUnread), 0)
        XCTAssertNil(session.problem)
        let file = try XCTUnwrap(session.shots.values.first?.still), item = try XCTUnwrap(camera.all.first { $0.place == file.path })
        let card = try XCTUnwrap(session.card), before = item.saves
        for offset in [0, 100, 2000] {
            let data = try await card.read(file, at: Int64(offset), count: 64)
            XCTAssertEqual(data, item.data.subdata(in: offset..<offset + 64))
        }
        XCTAssertLessThanOrEqual(item.saves, before + 1, "one copy serves them all")
        let outcome = await bring(session, importer())
        XCTAssertEqual(outcome?.arrived, 5)
        XCTAssertEqual(outcome?.failures, [])
    }

    /// One file that cannot be read says nothing about the camera.
    func testOneBrokenFileIsNotAMissingAbility() async throws {
        let camera = FakeCamera()
        camera.add(Shots.pairs(2))
        let broken = camera.all[1], refusal = NSError(domain: "com.apple.ImageCaptureCore", code: -9934)
        broken.onRead = { refusal }
        broken.onSave = { _ in refusal }
        camera.behave()
        let card = camera.plugIn(), files = try await files(card)
        for file in files.sorted(by: { ($0.path == broken.place ? 0 : 1) < ($1.path == broken.place ? 0 : 1) }) {
            do {
                let data = try await card.read(file, at: 0, count: 16)
                XCTAssertEqual(data.count, 16)
                XCTAssertNotEqual(file.path, broken.place)
            } catch { XCTAssertEqual(file.path, broken.place) }
        }
        XCTAssertEqual(camera.all.map(\.saves).reduce(0, +), 1, "only the broken one was tried as a whole")
    }

    /// PTP counts bytes up to 4 GB, and a camera gives that number for everything larger.
    func testAVideoOfUnknownSizeArrivesUnlessItsCopyIsTooShort() async {
        /// Counts the bytes. The file is too large to be kept in memory.
        final class Scales: PhotoStore, @unchecked Sendable {
            private(set) var weighed: [Int64?] = []
            func add(_ files: [ImportedFile], date: Date?, place: Coordinate?, note: @escaping @Sendable (String) throws -> Void) async throws -> String {
                try note("a/L0/001")
                weighed.append(try FileManager.default.attributesOfItem(atPath: files[0].place.path)[.size] as? Int64)
                return "a/L0/001"
            }
            func present(_ ids: [String]) async -> Set<String> { weighed.isEmpty ? [] : Set(ids) }
        }
        let most = Int64(UInt32.max), whole = most + 4096
        for length in [nil, most, whole] {
            let camera = FakeCamera(), scales = Scales()
            camera.add([("DCIM/100_FUJI/DSCF0001.MOV", Shots.movie(seconds: 5) + Data(count: 4096))])
            camera.all[0].claims = most
            camera.all[0].stretched = length.map(UInt64.init)
            camera.behave()
            let session = session(camera.plugIn())
            session.open()
            _ = await waitUntil { session.state == .open }
            XCTAssertEqual(session.photos.count, 1)
            XCTAssertEqual(session.shots.values.count(where: \.isUnread), 0)
            let importer = Importer(journal: ImportJournal(url: place.appending(path: UUID().uuidString)), store: scales, folder: place.appending(path: "import"))
            importer.untilActive = {}
            importer.freeSpace = { 1 << 40 }
            let outcome = await bring(session, importer)
            // Only a copy that is longer than that number is known to be whole.
            XCTAssertEqual(outcome?.arrived, length == whole ? 1 : 0, "\(length ?? 0) bytes")
            XCTAssertEqual(scales.weighed, length == whole ? [whole] : [])
        }
    }

    func testShotsThatStayOnTheCardAreCounted() async throws {
        let camera = FakeCamera(), video = Shots.movie(seconds: 2)
        camera.add(Shots.pairs(1) + [("DCIM/100/A.CRM", video), ("DCIM/100/B.crm", video), ("DCIM/100/C.LRV", video), ("PRIVATE/M4ROOT/CLIP/C0001.MP4", video), ("PRIVATE/M4ROOT/SUB/C0001S03.MP4", video)])
        camera.behave()
        let session = session(camera.plugIn())
        session.open()
        _ = await waitUntil { session.state == .open }
        XCTAssertEqual(session.photos.count, 2, "the pair and the clip, without its small copy")
        XCTAssertEqual(session.foreign, ["CRM": 2])
        XCTAssertEqual(CardWords.foreign(session.foreign), "2 CRM files stay on the card. Photos can’t hold them.")
        for path in ["one/A.INSV", "one/._B.INSV", "C.JPG"] {
            let url = place.appending(path: "disk/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (path == "C.JPG" ? Shots.jpeg(0.5, date: Shots.date(1)) : video).write(to: url)
        }
        let disk = self.session(LoggedCard(FolderCard(place.appending(path: "disk"))))
        disk.open()
        _ = await waitUntil { disk.state == .open }
        XCTAssertEqual(disk.photos.count, 1)
        XCTAssertEqual(disk.foreign, ["INSV": 1])
    }

    func testTheGuideKnowsTheMaker() {
        XCTAssertEqual(CameraGuide.find(0x054C, "ILCE-7CM2")?.name, "Sony")
        XCTAssertEqual(CameraGuide.find(0x04DA, "LEICA SL (Typ 601)")?.name, "Leica")
        XCTAssertEqual(CameraGuide.find(0x04DA, "DC-S5M2")?.name, "Panasonic")
        XCTAssertNil(CameraGuide.find(0x05AC, "iPhone"))
        XCTAssertEqual(Set(CameraGuide.all.map(\.name)).count, CameraGuide.all.count)
    }

    /// Two cards that both hold a DSCF0001 of the same size, one after the other in the same reader.
    func testAnotherFileUnderTheSamePathIsNotTaken() async throws {
        for isSameDate in [true, false] {
            let first = FakeCamera(), second = FakeCamera(), path = "DCIM/100_FUJI/DSCF0001.RAF", place = place
            first.behave(); second.behave()
            first.add([(path, Data(repeating: 1, count: 5000))])
            second.all = [FakeItem(path, Data(repeating: 2, count: isSameDate ? 5001 : 5000), second, changed: Date(timeIntervalSince1970: isSameDate ? 1_790_000_000 : 1_790_009_000))]
            let wanted = try await files(first.plugIn())[0], card = second.plugIn()
            _ = try await files(card)
            do {
                try await card.copy(wanted, to: place.appending(path: "copy")) { _ in }
                XCTFail("a different picture came")
            } catch { XCTAssertEqual(error as? CardError, .unreadable("DSCF0001.RAF")) }
            do { _ = try await card.read(wanted, at: 0, count: 100); XCTFail("a different picture came") } catch {}
        }
    }

    // MARK: Downloads

    /// A device answers a stopped download with an error of its own.
    func testStopIsNotABrokenFile() async {
        let camera = FakeCamera()
        camera.behave(); camera.add(Shots.pairs(3))
        let session = session(camera.plugIn()), importer = importer()
        session.open()
        _ = await waitUntil { session.state == .open }
        for item in camera.all where item.place.contains("0002") { item.onSave = { _ in importer.stop(); return NSError(domain: "com.apple.ImageCaptureCore", code: -9937) } }
        let outcome = await bring(session, importer)
        XCTAssertEqual(outcome, Importer.Outcome(end: .stopped, card: "X-T50", total: 3, arrived: 1, failures: []))
    }

    /// It takes longer than the app waits for an answer, and only the file shows that it goes on.
    func testASlowDownloadWithoutProgressIsNotGivenUp() async throws {
        let camera = FakeCamera(), place = place, data = Data(count: 400_000), bytes = Highest()
        camera.behave(); camera.add([("DCIM/100_FUJI/DSCF0001.RAF", data)])
        camera.all[0].slowness = 3
        let card = camera.plugIn(answer: 1), file = try await files(card)[0]
        try await card.copy(file, to: place.appending(path: "copy.RAF")) { done in if done < 400_000 { bytes.see(done) } }
        XCTAssertEqual(try Data(contentsOf: place.appending(path: "copy.RAF")), data)
        XCTAssertGreaterThan(bytes.value, 0, "the bar moves too")
    }

    /// One that really stands still ends.
    func testADownloadThatStandsStillEnds() async throws {
        let camera = FakeCamera(), place = place
        camera.behave(); camera.add([("DCIM/100_FUJI/DSCF0001.RAF", Data(count: 4000))])
        camera.all[0].slowness = 60
        let card = camera.plugIn(answer: 1), file = try await files(card)[0]
        do { try await card.copy(file, to: place.appending(path: "copy.RAF")) { _ in }; XCTFail("it cannot be there") } catch { XCTAssertEqual(error as? CardError, .incomplete("DSCF0001.RAF")) }
    }

    // MARK: Sessions that open or do not

    func testASessionThatIsOpenAlreadyIsGood() async {
        for code in [-21347, -9914] {
            let camera = FakeCamera()
            camera.add(Shots.pairs(2))
            camera.onOpen = { [weak camera] _ in
                camera?.hasSession = true
                camera?.card?.opened(NSError(domain: "com.apple.ImageCaptureCore", code: code))
                camera?.list()
            }
            let session = session(camera.plugIn())
            session.open()
            _ = await waitUntil { session.state != .listing }
            XCTAssertEqual(session.state, .open)
            XCTAssertNil(session.problem)
        }
    }

    /// The whole list was there. Then the phone was locked, and the camera does not open again.
    func testACardThatDoesNotOpenAgainIsSaid() async throws {
        let camera = FakeCamera(), why = "It can’t be opened. Unplug it and plug it in again.", pictures = CardPictures(folder: place.appending(path: "pictures"))
        camera.add(Shots.pairs(2))
        camera.onOpen = { [weak camera] number in
            if number == 1 { camera?.card?.opened(NSError(domain: "com.apple.ImageCaptureCore", code: -9927)) } else { camera?.answer(); camera?.list() }
        }
        let session = CardSession(camera.plugIn(), pictures: pictures)
        session.open()
        _ = await waitUntil { session.state == .open }
        camera.end()
        let isSaid = await waitUntil(3) { session.isCutShort }
        XCTAssertTrue(isSaid, "there is a way to try again")
        XCTAssertEqual(session.problem, why)
        let id = session.photos[0].id
        do { _ = try await pictures.preview(id, .inView); XCTFail("the card is closed") } catch { XCTAssertEqual(error as? CardError, .closed(why)) }
        XCTAssertFalse(pictures.unreadable.contains(id), "the file is not to blame")
        session.open()
        let isBack = await waitUntil(3) { session.state == .open && !session.isCutShort }
        XCTAssertTrue(isBack)
        XCTAssertNil(session.problem)
        _ = try await pictures.preview(id, .inView)
    }

    // MARK: Two cards in one camera

    func testFilesOfTheSameNameOnTwoCardsBothAppear() async {
        let camera = FakeCamera(), first = Shots.pairs(1), second = Shots.pairs(1, day: "2026:12:06").map { (path: $0.path, data: $0.data + Data(count: 7)) }
        camera.behave(); camera.add(first + second)
        let session = session(camera.plugIn())
        session.open()
        _ = await waitUntil { session.state == .open }
        XCTAssertEqual(session.photos.count, 2)
        XCTAssertTrue(session.shots.values.allSatisfy(\.isPair))
        // After a new session the cards may be listed the other way round.
        let names = Dictionary(uniqueKeysWithValues: session.shots.values.map { ($0.raw!.path, $0.raw!.size) })
        camera.all.reverse()
        camera.end()
        _ = await waitUntil { camera.opens == 2 && camera.hasSession }
        let outcome = await bring(session, importer())
        XCTAssertEqual(outcome?.arrived, 2)
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(library.assets.map(\.data), [[first[1].data, first[0].data], [second[1].data, second[0].data]])
    }

    // MARK: The end of a card

    /// ImageCaptureCore holds its delegate without keeping it, and calls it after the card is gone.
    func testTheDelegateLivesAsLongAsTheDevice() async throws {
        let device = ICCameraDevice()
        var card: CameraCard?
        weak var gone: CameraCard?
        autoreleasepool {
            let camera = ICCamera(device)
            card = CameraCard(name: "X-T50", isCamera: true, camera)
            camera.tell(card!)
            gone = card
        }
        let delegate = try XCTUnwrap(device.delegate as? CameraEars)
        card = nil
        let isOver = await waitUntil { gone == nil }
        XCTAssertTrue(isOver, "the card itself is let go")
        delegate.device(device, didCloseSessionWithError: nil)
        delegate.cameraDevice(device, didAdd: [])
        XCTAssertFalse(delegate.cameraDevice(device, shouldGetThumbnailOf: ICCameraItem()))
    }

    /// Whatever thread the framework uses, the app must not end.
    func testCallsFromAnotherThread() async {
        let device = ICCameraDevice(), fake = FakeCamera(), card = fake.plugIn(), ears = CameraEars(card)
        nonisolated(unsafe) let camera = device
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                ears.device(camera, didOpenSessionWithError: nil)
                ears.cameraDevice(camera, didAdd: [])
                ears.deviceDidBecomeReady(withCompleteContentCatalog: camera)
                ears.cameraDeviceDidEnableAccessRestriction(camera)
                ears.device(camera, didCloseSessionWithError: nil)
                ears.didRemove(camera)
                DispatchQueue.main.async { done.resume() }
            }
        }
        XCTAssertFalse(card.isPresent)
    }
}

@MainActor final class CardPicturesTests: XCTestCase {
    private var place = URL.temporaryDirectory
    override func setUp() async throws { place = URL.temporaryDirectory.appending(path: UUID().uuidString) }

    /// One card, open through its reader and as a folder.
    func testClosingOneSessionLeavesTheOther() async throws {
        let files = Shots.pairs(2), pictures = CardPictures(folder: place), first = CardSession(ScriptedCard(files), pictures: pictures), second = CardSession(ScriptedCard("Folder", files), pictures: pictures)
        for session in [first, second] {
            session.open()
            _ = await waitUntil { session.state == .open }
        }
        let id = first.photos[0].id
        second.disconnect()
        XCTAssertTrue(pictures.origin(id)?.card === first.card)
        _ = try await pictures.preview(id, .inView)
        first.disconnect()
        XCTAssertNil(pictures.origin(id))
    }

    /// A tile scrolls away, and while its reading ends another one asks for the same picture.
    func testAPictureAskedForAgainWhileItsReadingStops() async throws {
        let card = ScriptedCard(Shots.pairs(1)), pictures = CardPictures(folder: place), session = CardSession(card, pictures: pictures), reads = Counter(), done = Counter()
        session.open()
        _ = await waitUntil { session.state == .open }
        card.before = { moment, _ in
            guard case .read = moment, reads.next() == 0 else { return }
            try? await Task.sleep(for: .seconds(20))
            // Stopped. The card takes a moment to notice.
            await Task { try? await Task.sleep(for: .milliseconds(200)) }.value
            throw CancellationError()
        }
        // A test on the main thread cannot tell by itself that this thread hangs.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if done.count == 0 { fatalError("the main thread hangs") } }
        let id = session.photos[0].id, first = Task { try await pictures.preview(id, .tile) }
        _ = await waitUntil { reads.count == 1 }
        first.cancel()
        try await Task.sleep(for: .milliseconds(100))
        _ = try await pictures.preview(id, .tile)
        _ = done.next()
    }

    func testKeptPicturesStayWithinTheirLimit() async throws {
        func size() -> Int { ((try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.fileSizeKey])) ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } }
        let limit = 60_000, pictures = CardPictures(folder: place, limit: limit), session = CardSession(ScriptedCard(Shots.pairs(30)), pictures: pictures)
        session.open()
        _ = await waitUntil { session.state == .open }
        var all = 0
        for photo in session.photos {
            _ = try await pictures.preview(photo.id, .inView)
            all += 1
        }
        let isTrimmed = await waitUntil { size() <= limit + limit / 3 }
        XCTAssertTrue(isTrimmed, "\(size()) bytes of \(all) pictures while the card is still there")
        let center = CardCenter(importer: Importer(journal: ImportJournal(url: place.appending(path: "none"))), pictures: CardPictures(folder: place, limit: 5000))
        let card = ScriptedCard("Other", Shots.pairs(1, day: "2026:12:07"))
        center.connect(card)
        let isSmall = await waitUntil { size() <= 5000 }
        XCTAssertTrue(isSmall, "\(size()) bytes after a card came")
    }
}
