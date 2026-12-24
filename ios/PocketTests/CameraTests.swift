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
    private(set) var isClosed = false
    var items: [any CameraItem] { all }

    func openSession() {
        opens += 1
        let number = opens - 1
        Task { await onOpen(number) }
    }

    func close() { isClosed = true; hasSession = false }

    func answer() { hasSession = true; card?.opened(nil) }
    func list() { card?.added(all); card?.ready() }
    func end() { hasSession = false; card?.closed(nil) }

    /// Opens and lists at once, each time.
    func behave() { onOpen = { [weak self] _ in self?.answer(); self?.list() } }

    func add(_ files: [(path: String, data: Data)]) { all += files.map { FakeItem($0.path, $0.data, self) } }

    /// The card of this camera, with little patience.
    func plugIn(isCamera: Bool = true, session: Double = 5) -> CameraCard {
        var patience = CameraCard.Patience()
        (patience.session, patience.relist, patience.news, patience.answer, patience.address) = (session, 0.5, 0.3, 3, 1)
        let card = CameraCard(name: "X-T50", isCamera: isCamera, self, patience: patience)
        self.card = card
        return card
    }
}

private final class FakeItem: CameraItem, @unchecked Sendable {
    let place: String
    let data: Data
    var length: Int64 { Int64(data.count) }
    let changed: Date? = Date(timeIntervalSince1970: 1_790_000_000)
    private weak var camera: FakeCamera?
    /// Fails or changes what an answer would be. Runs on the main thread.
    var onRead: @MainActor () -> (any Error)? = { nil }
    var onSave: @MainActor (URL) -> (any Error)? = { _ in nil }
    var address: (@MainActor () -> URL)?

    init(_ place: String, _ data: Data, _ camera: FakeCamera) { (self.place, self.data, self.camera) = (place, data, camera) }

    static let noSession = NSError(domain: "com.apple.ImageCaptureCore", code: -21348)

    private func answer(_ work: @escaping @MainActor (FakeCamera?) -> Void) { Task { @MainActor [self] in work(camera) } }

    func read(at offset: Int64, count: Int, then: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        answer { [self] camera in
            if let error = onRead() ?? (camera?.hasSession == true ? nil : Self.noSession) { return then(nil, error) }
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
            if let error = onSave(place) ?? (camera?.hasSession == true ? nil : Self.noSession) { return then(nil, error) }
            do { try data.write(to: place); then(place.lastPathComponent, nil) } catch { then(nil, error) }
        }
        return nil
    }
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
        _ = await waitUntil { session.state == .closed("It is locked. Unlock it, tap Trust if it asks, and try again.") }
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
        weak var ears = delegate
        card = nil
        let isOver = await waitUntil { gone == nil }
        XCTAssertTrue(isOver, "the card itself is let go")
        XCTAssertNotNil(ears)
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
