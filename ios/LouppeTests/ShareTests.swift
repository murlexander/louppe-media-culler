import Photos
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Photos of a library in memory, each with its files.
private struct MemoryOriginals: PhotoOriginals {
    var photos: [String: PhotoOriginal] = [:]
    var errors: [String: any Error] = [:]
    var before: @Sendable (String) async throws -> Void = { _ in }

    func original(_ id: String) async -> PhotoOriginal? { photos[id] }
    func copy(_ file: PhotoOriginal.File, to place: URL, freeSpace: @escaping @Sendable () -> Int64, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await before(file.name)
        try Data(file.name.utf8).write(to: place)
        if let error = errors[file.name] { throw error }
        progress(1)
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

@MainActor final class ShareTests: XCTestCase {
    private var place = URL.temporaryDirectory
    private var folder: URL { place.appending(path: "share") }

    override func setUp() async throws { place = URL.temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: place) }

    private func file(_ kind: PHAssetResourceType, _ name: String, _ type: UTType = .jpeg) -> PhotoOriginal.File { .init(kind: kind, name: name, type: type) }
    private func photo(_ name: String) -> PhotoOriginal { PhotoOriginal(files: [file(.photo, name)]) }
    private func maker(_ photos: MemoryOriginals = MemoryOriginals(), free: Int64 = 1 << 40) -> ShareMaker { ShareMaker(photos: photos, freeSpace: { free }) }
    private func inside(_ folder: URL) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private func names(_ made: SharedFiles) -> [String] { made.files.map(\.lastPathComponent) }
    private func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    private func session(_ card: ScriptedCard, _ pictures: CardPictures) async -> CardSession {
        let session = CardSession(card, pictures: pictures)
        session.open()
        let isOpen = await waitUntil { session.state == .open }
        XCTAssertTrue(isOpen)
        return session
    }

    private func model() -> LouppeModel {
        let importer = Importer(journal: ImportJournal(url: place.appending(path: "imports.jsonl")), store: MemoryStore(), folder: place.appending(path: "import"))
        return LouppeModel(file: DecisionFile(url: place.appending(path: "d.json")), cards: CardCenter(finder: NoFinder(), importer: importer))
    }

    private final class NoFinder: CardFinder {
        func start(center: CardCenter) {}
        func askForAccess() async {}
        func cameBack() {}
    }

    // MARK: Which file

    func testTheFileIsTheOneThatPhotosShows() {
        let heic = file(.photo, "IMG_1.HEIC", .heic), jpeg = file(.photo, "DSCF1.JPG"), raw = file(.alternatePhoto, "DSCF1.RAF", .rawImage)
        XCTAssertEqual(PhotoOriginal(files: [heic]).shown?.name, "IMG_1.HEIC")
        XCTAssertEqual(PhotoOriginal(files: [jpeg, raw]).shown?.name, "DSCF1.JPG")
        // Photos may call the RAW the photo.
        XCTAssertEqual(PhotoOriginal(files: [file(.photo, "A.DNG", UTType("com.adobe.raw-image")!), file(.alternatePhoto, "A.HIF", .heif)]).shown?.name, "A.HIF")
        XCTAssertEqual(PhotoOriginal(files: [file(.photo, "A.DNG", .rawImage)]).shown?.name, "A.DNG", "a RAW alone")
        XCTAssertEqual(PhotoOriginal(files: [heic, file(.pairedVideo, "IMG_1.MOV", .quickTimeMovie)]).shown?.name, "IMG_1.HEIC", "a Live Photo")

        let edited = PhotoOriginal(isEdited: true, files: [heic, file(.adjustmentData, "Adjustments.plist", .propertyList), file(.fullSizePhoto, "FullSizeRender.jpg")])
        XCTAssertEqual(edited.shown?.kind, .fullSizePhoto)
        XCTAssertEqual(edited.name(of: edited.shown!), "IMG_1.jpg")
        XCTAssertNil(PhotoOriginal(isEdited: true, files: [heic]).shown, "never the photo from before the edit")

        let movie = file(.video, "IMG_2.MOV", .quickTimeMovie)
        XCTAssertEqual(PhotoOriginal(isVideo: true, files: [movie]).shown?.name, "IMG_2.MOV")
        XCTAssertEqual(PhotoOriginal(isVideo: true, isEdited: true, files: [movie, file(.fullSizeVideo, "FullSizeRender.mov", .quickTimeMovie)]).shown?.kind, .fullSizeVideo)
        XCTAssertNil(PhotoOriginal(isVideo: true, isEdited: true, files: [movie]).shown)
        XCTAssertEqual(PhotoOriginal(isVideo: true, isEdited: true, isSlowMotion: true, files: [movie]).shown?.name, "IMG_2.MOV")
    }

    func testOrderAndNamesThatClash() async throws {
        let library = MemoryOriginals(photos: ["a": photo("IMG_1.JPG"), "b": photo("IMG_1.JPG"), "c": photo("img_1.jpg"), "d": photo("IMG_1 2.JPG"), "e": photo("a/b.JPG")])
        let made = try await maker(library).make(["d", "b", "a", "e", "c"].map(ShareItem.library), in: folder) { _ in }
        XCTAssertTrue(made.isWhole)
        XCTAssertEqual(names(made), ["IMG_1 2.JPG", "IMG_1.JPG", "IMG_1 3.JPG", "a-b.JPG", "img_1 4.jpg"])
        XCTAssertEqual(inside(folder).count, 5)
    }

    // MARK: From a card

    /// Marks for whole pairs, for one file of a pair, and for a video, by the time they were taken.
    func testACardGivesTheJPEGOfAPairAndTheRAWThatIsMarkedAlone() async throws {
        var files = Shots.pairs(3)
        files.append(("DCIM/100_FUJI/DSCF0009.MOV", Shots.movie(seconds: 3)))
        files.append(("DCIM/100_FUJI/DSCF0010.RAF", Shots.raf(Shots.jpeg(0.3, date: Shots.date(50)), sensor: 90_000)))
        let card = ScriptedCard(files), pictures = CardPictures(folder: place.appending(path: "pictures")), session = await session(card, pictures), model = model()
        func id(_ name: String) -> String { session.shots.values.first { [$0.raw, $0.still, $0.video].contains { $0?.name == name } }!.id }
        model.change { $0.mark([id("DSCF0003.JPG")], .yes) }
        model.change { $0.mark([id("DSCF0010.RAF")], .yes) }
        model.change { $0.mark([CardPhoto.file(.raw, of: id("DSCF0001.JPG"))], .yes) }
        model.change { $0.mark([id("DSCF0009.MOV")], .yes) }
        let shared = CardPost(session, model: model).shared()
        XCTAssertEqual(Set(shared), Set(model.decisions.picks(in: Set(session.shots.keys)).map { $0 == id("DSCF0001.JPG") ? CardPhoto.file(.raw, of: $0) : $0 }))

        let made = try await maker().make(shared.map { model.shareItem($0, pictures) }, in: folder) { _ in }
        XCTAssertEqual(names(made), ["DSCF0009.MOV", "DSCF0001.RAF", "DSCF0003.JPG", "DSCF0010.RAF"], "by the time they were taken")
        for url in made.files { XCTAssertEqual(try Data(contentsOf: url), files.first { $0.path.hasSuffix(url.lastPathComponent) }!.data, url.lastPathComponent) }
        XCTAssertEqual(model.decisions.picks(in: Set(session.shots.keys)).count, 4, "the marks stay")

        // Only the RAWs are shown: Share takes those alone, and the import still brings every file marked Yes.
        session.isSeparate = true
        let scan = Scan(source: session.source, decisions: model.decisions), post = CardPost(session, model: model)
        scan.filter.toggle(FileKind(hasRaw: true))
        let raws = try await maker().make(post.shared(of: scan.picks(model.decisions)).map { model.shareItem($0, pictures) }, in: place.appending(path: "raws")) { _ in }
        XCTAssertEqual(names(raws), ["DSCF0001.RAF", "DSCF0003.RAF", "DSCF0010.RAF"])
        XCTAssertEqual(post.jobs().flatMap(\.files).map(\.name).sorted(), ["DSCF0001.RAF", "DSCF0003.JPG", "DSCF0003.RAF", "DSCF0009.MOV", "DSCF0010.RAF"])

        // Unplugged and never imported.
        session.disconnect()
        let gone = try await maker().make(shared.map { model.shareItem($0, pictures) }, in: folder) { _ in }
        XCTAssertEqual([gone.files.count, gone.left], [0, 4])
        XCTAssertEqual(gone.title, "None of the 4 Can Be Shared")
        XCTAssertEqual(gone.reasons, "4 are missing: the card was disconnected.")
    }

    /// As many as the bar says, and the same ones: imported photos have left it.
    func testShareTakesWhatTheBarShows() async throws {
        let card = ScriptedCard(Shots.pairs(4)), pictures = CardPictures(folder: place.appending(path: "pictures")), session = await session(card, pictures), model = model()
        let importer = model.cards.importer, ids = session.photos.map(\.id)
        importer.untilActive = {}
        importer.freeSpace = { 1 << 40 }
        model.change { $0.mark(Array(ids.prefix(3)), .yes) }
        func bring(_ ids: [String]) async {
            importer.start(ids.map { session.shots[$0]! }, from: session)
            let isOver = await waitUntil(20) { importer.outcome != nil }
            XCTAssertTrue(isOver)
            XCTAssertEqual(importer.outcome?.arrived, ids.count)
            importer.close(session)
        }
        var post: CardPost { CardPost(session, model: model) }
        XCTAssertEqual(post.shared(), post.left)
        XCTAssertEqual(post.shared().count, 3)

        await bring([ids[1]])
        XCTAssertEqual(post.left.count, 2)
        XCTAssertEqual(post.open.count, 2, "Import 2")
        XCTAssertEqual(post.shared(), post.left)
        let made = try await maker().make(post.shared().map { model.shareItem($0, pictures) }, in: folder) { _ in }
        XCTAssertEqual(Set(names(made)), ["DSCF0001.JPG", "DSCF0003.JPG"])

        // Nothing is left to import, and Share takes them from the library.
        await bring([ids[0], ids[2]])
        XCTAssertEqual(post.left, [])
        XCTAssertEqual(post.assets.count, 3)
        XCTAssertEqual(post.shared(), post.assets)
        for id in post.shared() { if case .library(let name) = model.shareItem(id, pictures) { XCTAssertEqual(name, id) } else { XCTFail("not from the library") } }
    }

    func testAPulledCardIsCountedAndPhotosInTheLibraryStillCome() async throws {
        let card = ScriptedCard(Shots.pairs(4)), pictures = CardPictures(folder: place.appending(path: "pictures")), session = await session(card, pictures), model = model()
        card.before = { moment, card in if moment == .copy("DSCF0002.JPG", half: true) { card.pull() } }
        let items = session.photos.map { model.shareItem($0.id, pictures) } + [.library("a")]
        let made = try await maker(MemoryOriginals(photos: ["a": photo("IMG_1.JPG")])).make(items, in: folder) { _ in }
        XCTAssertEqual(names(made), ["DSCF0001.JPG", "IMG_1.JPG"])
        XCTAssertEqual(made.end, .disconnected)
        XCTAssertEqual(made.left, 3)
        XCTAssertEqual(inside(folder), ["DSCF0001.JPG", "IMG_1.JPG"], "no half file stays")
        XCTAssertEqual(made.title, "3 of 5 Can’t Be Shared")
        XCTAssertEqual(made.reasons, "3 are missing: the card was disconnected.")
    }

    func testAFileThatEndsEarlyIsNotShared() async throws {
        let card = ScriptedCard(Shots.pairs(3)), pictures = CardPictures(folder: place.appending(path: "pictures")), session = await session(card, pictures), model = model()
        card.halved = ["DSCF0002.JPG"]
        let made = try await maker().make(session.photos.map { model.shareItem($0.id, pictures) }, in: folder) { _ in }
        XCTAssertEqual(names(made), ["DSCF0001.JPG", "DSCF0003.JPG"])
        XCTAssertEqual([made.unreadable, made.left], [1, 0])
        XCTAssertEqual(made.reasons, "1 can’t be read.")
        XCTAssertEqual(inside(folder).count, 2)
    }

    // MARK: What is missing

    func testOriginalsThatDoNotComeFromICloudAreCounted() async throws {
        var library = MemoryOriginals(photos: ["a": photo("A.JPG"), "b": photo("B.JPG"), "c": photo("C.JPG"), "n": photo("N.JPG"), "d": PhotoOriginal(isEdited: true, files: [file(.photo, "D.JPG")])])
        library.errors = ["B.JPG": PHPhotosError(.networkAccessRequired), "N.JPG": PHPhotosError(.networkError), "C.JPG": NSError(domain: "CloudPhotoLibraryErrorDomain", code: 1)]
        let made = try await maker(library).make(["a", "b", "c", "n", "d", "deleted"].map(ShareItem.library), in: folder) { _ in }
        XCTAssertEqual(names(made), ["A.JPG"])
        XCTAssertEqual([made.inCloud, made.unreadable, made.left], [3, 2, 0])
        XCTAssertEqual(made.title, "5 of 6 Can’t Be Shared")
        XCTAssertEqual(made.reasons, "3 could not be downloaded from iCloud.\n2 can’t be read.")
        XCTAssertEqual(inside(folder), ["A.JPG"])
        let one = try await maker(library).make([.library("b")], in: folder) { _ in }
        XCTAssertEqual("\(one.title). \(one.reasons)", "Can’t Share It. Its original could not be downloaded from iCloud.")
    }

    func testAFullDiskEndsIt() async throws {
        let photos = Dictionary(uniqueKeysWithValues: (0..<5).map { ("\($0)", photo("\($0).JPG")) }), asked = Asked()
        let maker = ShareMaker(photos: MemoryOriginals(photos: photos), freeSpace: { asked.next() <= 2 ? 1 << 40 : 1000 })
        let made = try await maker.make((0..<5).map { .library("\($0)") }, in: folder) { _ in }
        XCTAssertEqual(names(made), ["0.JPG", "1.JPG"])
        XCTAssertEqual(made.end, .full)
        XCTAssertEqual(made.reasons, "3 are missing: there is not enough free space.")
        // The disk fills up while a file is written.
        var library = MemoryOriginals(photos: photos)
        library.errors = ["0.JPG": POSIXError(.ENOSPC)]
        let none = try await self.maker(library).make([.library("0")], in: place.appending(path: "other")) { _ in }
        XCTAssertEqual("\(none.title). \(none.reasons)", "Can’t Share It. There is not enough free space.")
        XCTAssertEqual(inside(place.appending(path: "other")), [])
    }

    // MARK: One share

    func testTheSheetOpensWithTheFilesAndTheProgressWasTold() async throws {
        let sharing = Sharing(folder: folder)
        sharing.maker = maker(MemoryOriginals(photos: ["a": photo("A.JPG"), "b": photo("B.JPG")]) )
        var shown: (SharedFiles, URL)?
        sharing.show = { shown = ($0, $1) }
        sharing.start([.library("a"), .library("b")], from: .grid)
        XCTAssertEqual(sharing.progress?.total, 2)
        sharing.start([.library("a")], from: .viewer)
        XCTAssertEqual(sharing.progress?.total, 2, "one at a time")
        let isShown = await waitUntil { shown != nil }
        XCTAssertTrue(isShown)
        XCTAssertNil(sharing.progress)
        XCTAssertEqual(shown?.0.files.map(text), ["A.JPG", "B.JPG"])
        XCTAssertEqual(inside(shown!.1), ["A.JPG", "B.JPG"])
    }

    /// The real sheet over the app, twice, and the message about a missing photo.
    func testTheSystemSheetComesUpOnceAndCleansUp() async throws {
        let sharing = Sharing(folder: folder)
        sharing.maker = maker(MemoryOriginals(photos: ["a": photo("A.JPG"), "b": photo("B.JPG")]))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), root = try XCTUnwrap(scene.keyWindow?.rootViewController)
        var finished = 0
        sharing.finished = { finished += 1 }
        for round in 0..<2 {
            sharing.start([.library("a"), .library("b")], from: .grid)
            // As fast as a finger, and again when the files are made but the sheet is not up.
            sharing.start([.library("a")], from: .grid)
            _ = await waitUntil { sharing.progress == nil }
            sharing.start([.library("a")], from: .grid)
            let isUp = await waitUntil(20) { root.presentedViewController is UIActivityViewController && root.presentedViewController?.isBeingPresented == false }
            XCTAssertTrue(isUp)
            if round == 0 { XCTAssertEqual(inside(folder).count, 3, "a folder with both") }
            // Another tap meanwhile brings no second sheet and leaves no files.
            sharing.start([.library("a")], from: .grid)
            try await Task.sleep(for: .seconds(1))
            XCTAssertNil(root.presentedViewController?.presentedViewController)
            if round == 0 { XCTAssertEqual(inside(folder).count, 3) }
            // What the system says after he gave up, and after the files went out.
            (root.presentedViewController as? UIActivityViewController)?.completionWithItemsHandler?(round == 0 ? nil : .mail, round == 1, nil, nil)
            _ = await waitUntil(2) { finished == round }
            XCTAssertEqual(finished, round)
            root.dismiss(animated: true)
            // Closed by the app and not by him, so its files may wait for the next start.
            let isGone = await waitUntil(20) { root.presentedViewController == nil }
            XCTAssertTrue(isGone)
        }
        sharing.start([.library("a"), .library("gone")], from: .grid)
        let isAsked = await waitUntil(20) { root.presentedViewController is UIAlertController }
        XCTAssertTrue(isAsked)
        XCTAssertEqual((root.presentedViewController as? UIAlertController)?.actions.map(\.title), ["Cancel", "Share 1"])
        root.dismiss(animated: false)
        _ = await waitUntil(5) { root.presentedViewController == nil }
    }

    func testCancelLeavesNothing() async throws {
        let sharing = Sharing(folder: folder)
        var library = MemoryOriginals(photos: ["a": photo("A.JPG"), "b": photo("B.JPG")])
        library.before = { if $0 == "B.JPG" { try await Task.sleep(for: .seconds(1000)) } }
        sharing.maker = maker(library)
        sharing.show = { _, _ in XCTFail("shown after Cancel") }
        sharing.start([.library("a"), .library("b")], from: .grid)
        let isUnderway = await waitUntil { sharing.progress?.done == 1 && sharing.progress?.isShown == true }
        XCTAssertTrue(isUnderway)
        XCTAssertEqual(inside(folder).count, 2, "a folder with the first file")
        sharing.leave(.viewer)
        XCTAssertNotNil(sharing.progress)
        sharing.leave(.grid)
        let isOver = await waitUntil { sharing.progress == nil && self.inside(self.folder).isEmpty }
        XCTAssertTrue(isOver)
        // And the next one can start.
        var isShown = false
        sharing.show = { _, _ in isShown = true }
        sharing.start([.library("a")], from: .viewer)
        let isNext = await waitUntil { isShown }
        XCTAssertTrue(isNext)
    }

    func testTheNextStartEmptiesTheFolder() async throws {
        let old = folder.appending(path: "old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data([1]).write(to: old.appending(path: "A.JPG"))
        let sharing = Sharing(folder: folder)
        let isEmpty = await waitUntil { self.inside(self.folder).isEmpty }
        XCTAssertTrue(isEmpty)
        XCTAssertNil(sharing.progress)
    }
}

/// With the real Photos library of the simulator.
@MainActor final class ShareFromPhotosTests: XCTestCase {
    private var place = URL.temporaryDirectory
    private final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

    override func setUp() async throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw XCTSkip("Run AccessTests first: they end with full access") }
        place = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: place) }

    private func add(_ files: [(PHAssetResourceType, String, URL)]) async throws -> String {
        let id = Box("")
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let request = PHAssetCreationRequest.forAsset()
            for (type, name, url) in files {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                request.addResource(with: type, fileURL: url, options: options)
            }
            request.creationDate = Date(timeIntervalSince1970: 989_056_800)
            id.value = request.placeholderForCreatedAsset!.localIdentifier
        }
        return id.value
    }

    /// Photos refuses a file without a type in its name.
    private func write(_ data: Data, _ type: String = "JPG") throws -> URL {
        let url = place.appending(path: UUID().uuidString + "." + type)
        try data.write(to: url)
        return url
    }

    /// Memory the app takes now.
    private nonisolated static func footprint() -> Int64 {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { _ = task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int64(info.phys_footprint)
    }

    func testThePhotoItsPairAndItsEdit() async throws {
        let still = Shots.jpeg(0.4, date: "2001:05:05 12:00:00"), raf = Shots.raf(still)
        let plain = try await add([(.photo, "IMG_0007.JPG", try write(still))])
        let pair = try await add([(.photo, "DSCF0007.JPG", try write(still)), (.alternatePhoto, "DSCF0007.RAF", try write(raf, "RAF"))])
        let edited = try await add([(.photo, "IMG_0007.HEIC", try write(Shots.file(Shots.image(0.1, width: 900, height: 600), type: .heic, date: nil), "HEIC"))])

        let asset = PhotoAssets.fetch([edited])[edited]!, input = Box<PHContentEditingInput?>(nil)
        asset.requestContentEditingInput(with: nil) { found, _ in input.value = found }
        while input.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        let output = PHContentEditingOutput(contentEditingInput: input.value!), blue = Shots.jpeg(0.66, date: nil)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "test", formatVersion: "1", data: Data([1]))
        try blue.write(to: output.renderedContentURL)
        nonisolated(unsafe) let edit = output
        try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetChangeRequest(for: asset).contentEditingOutput = edit }

        let made = try await ShareMaker().make([.library(edited), .library(pair), .library(plain)], in: place.appending(path: "share")) { _ in }
        XCTAssertTrue(made.isWhole, "\(made)")
        print("NOTE shared as \(made.files.map(\.lastPathComponent))")
        XCTAssertEqual(made.files.map { $0.lastPathComponent.lowercased() }, ["img_0007.jpeg", "dscf0007.jpg", "img_0007.jpg"])
        let data = try made.files.map { try Data(contentsOf: $0) }
        XCTAssertEqual(data[1], still)
        XCTAssertEqual(data[2], still)
        // Photos may write the edit anew, so its color is compared: blue, and not the red from before.
        let image = try XCTUnwrap(UIImage(data: data[0])), pixel = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in image.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        let bytes = [UInt8](pixel.cgImage!.dataProvider!.data! as Data)
        print("NOTE edited pixel \(bytes.prefix(4)), same bytes as the edit: \(data[0] == blue)")
        XCTAssertEqual(image.size, CGSize(width: 900, height: 600), "full size")
        XCTAssertGreaterThan(max(bytes[0], bytes[2]), 150)
        XCTAssertNotEqual(data[0], try Data(contentsOf: input.value!.fullSizeImageURL!), "not the photo from before the edit")
    }

    /// Needs a picture that Tools/cloud-only.sh took the original of. A simulator without an account can't
    /// download it, so it must be named as missing, and the small copy must not go out.
    func testAnOriginalThatDoesNotComeIsNamed() async throws {
        let names = (ProcessInfo.processInfo.environment["POCKET_CLOUD"] ?? "").split(separator: ",").map(String.init)
        try XCTSkipIf(names.isEmpty, "No iCloud-only pictures")
        var away: [String] = []
        PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { asset, _, _ in
            if let name = PHAssetResource.assetResources(for: asset).first?.originalFilename, names.contains(name) { away.append(asset.localIdentifier) }
        }
        XCTAssertFalse(away.isEmpty)
        let here = try await add([(.photo, "HERE.JPG", try write(Shots.jpeg(0.4, date: nil)))])
        let start = ContinuousClock.now, original = await LibraryOriginals().original(away[0]), file = try XCTUnwrap(original?.shown)
        do { try await LibraryOriginals().copy(file, to: place.appending(path: "x"), freeSpace: { 1 << 40 }) { _ in }; XCTFail("it came") } catch {
            print("NOTE iCloud only: \((error as NSError).domain) \((error as NSError).code) after \(start.duration(to: .now)), counts as iCloud: \(ShareMaker.isInCloud(error))")
        }
        let made = try await ShareMaker().make([.library(away[0]), .library(here)], in: place.appending(path: "share")) { _ in }
        print("NOTE iCloud only: \(made.title) / \(made.reasons)")
        XCTAssertEqual(made.files.map(\.lastPathComponent), ["HERE.JPG"])
        XCTAssertEqual(made.inCloud + made.unreadable, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.appending(path: "share").path), ["HERE.JPG"])
    }

    /// 400 MB of video with little memory.
    func testALargeVideoIsNeverWholeInMemory() async throws {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        var movie: URL?
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder) where path.uppercased().hasSuffix(".MOV") { movie = URL(fileURLWithPath: folder).appending(path: path) }
        let long = place.appending(path: "long.mov"), size: Int64 = 400 << 20
        try FileManager.default.copyItem(at: try XCTUnwrap(movie), to: long)
        // A free atom at the end, which players pass over.
        let handle = try FileHandle(forWritingTo: long)
        try handle.seekToEnd()
        try handle.write(contentsOf: withUnsafeBytes(of: UInt32(size).bigEndian) { Data($0) } + Data("free".utf8))
        let portion = Data((0..<1 << 20).map { _ in UInt8.random(in: 0...255) })
        for _ in 0..<400 { try handle.write(contentsOf: portion) }
        try handle.truncate(atOffset: handle.offset() - 8)
        try handle.close()
        let id = try await add([(.video, "LONG.MOV", long)])
        let before = Self.footprint(), top = Box<Int64>(0)
        let watch = Task.detached { while !Task.isCancelled { top.value = max(top.value, Self.footprint()); try? await Task.sleep(for: .milliseconds(5)) } }
        let start = ContinuousClock.now
        let made = try await ShareMaker().make([.library(id)], in: place.appending(path: "share")) { _ in }
        watch.cancel()
        print("NOTE 400 MB took \(start.duration(to: .now)) and \((top.value - before) >> 20) MB of memory at most")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: XCTUnwrap(made.files.first).path)[.size] as? Int64, try FileManager.default.attributesOfItem(atPath: long.path)[.size] as? Int64)
        XCTAssertLessThan(top.value - before, 100 << 20)
    }
}
