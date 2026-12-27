import AVFoundation
import AppKit
import XCTest
@testable import Louppe

/// A camera that lists scripted files and may be unplugged, stall or refuse.
struct FakeCameraFile: CameraFile {
    var storage = "SLOT 1/DCIM", folder = "102_FUJI"
    var name: String
    var data = Data()
    var modified: Date? = Date(timeIntervalSince1970: 1_790_000_000)
    var claimedSize: Int64?
    var size: Int64 { claimedSize ?? Int64(data.count) }
    var beforeRead: @Sendable (Range<Int64>) throws -> Void = { _ in }
    var beforeDownload: @Sendable () throws -> Void = { throw CameraError.refused("no download") }
    var isLocked = false
    var companions: [String] = []
    var onDelete: @Sendable () throws -> Void = { throw CameraError.refused("") }
    func delete() throws { try onDelete() }

    func read(at offset: Int64, count: Int) throws -> Data {
        try beforeRead(offset..<offset + Int64(count))
        return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + count))
    }
    func download(to url: URL) throws {
        try beforeDownload()
        try data.write(to: url, options: .withoutOverwriting)
    }
}

@MainActor final class FakeCamera: CameraSource {
    var files: [FakeCameraFile]
    var error: CameraError?
    var canDelete = false
    var lost: (@MainActor () -> Void)?
    var whileListing: () -> Void = {}
    private(set) var listings = 0, isClosed = false
    init(_ files: [FakeCameraFile]) { self.files = files }

    func files(found: @escaping @MainActor (Int) -> Void) async throws -> [any CameraFile] {
        if let error { throw error }
        listings += 1
        whileListing()
        found(files.count)
        return files
    }
    func close() { isClosed = true }
}

@MainActor final class FakeCameraFinder: CameraFinding {
    private let names: [String], slow: Set<String>
    private(set) var changed: (@MainActor ([ConnectedCamera]) -> Void)?
    init(_ names: [String], slow: Set<String> = []) { (self.names, self.slow) = (names, slow) }
    func start(changed: @escaping @MainActor ([ConnectedCamera]) -> Void) {
        self.changed = changed
        changed(names.map { ConnectedCamera(id: UUID(), name: $0, key: $0, isSlow: slow.contains($0)) { FakeCamera([]) } })
    }
}

/// What a fake camera was asked for.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [Range<Int64>] = []
    var all: [Range<Int64>] { lock.withLock { ranges } }
    var bytes: Int { all.reduce(0) { $0 + $1.count } }
    func add(_ range: Range<Int64>) { lock.withLock { ranges.append(range) } }
}

/// The camera is asked away from the main thread only.
private func background<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Swift.Result(catching: work)) }
    }
}

@MainActor final class CameraFolderTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private let suite = "CameraFolder.\(UUID())"
    private var open: [CameraFolder] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CameraFolder-\(UUID())").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        open.forEach { $0.close() }
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    // MARK: Stand-ins

    func testAStandInHasTheSizeAndDateButCannotBeRead() throws {
        let file = file("DSCF0001.RAF", "raw data")
        let result = try sync([file])
        XCTAssertEqual(result.folder.lastPathComponent, "X-T50")
        XCTAssertEqual(places(result), ["102_FUJI/DSCF0001.RAF"])
        let url = result.folder.appendingPathComponent("102_FUJI/DSCF0001.RAF")
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        XCTAssertEqual(values.fileSize, 8)
        XCTAssertEqual(values.contentModificationDate, file.modified)
        XCTAssertThrowsError(try Data(contentsOf: url), "a reader that forgets to ask must fail")
        XCTAssertThrowsError(try FileManager.default.copyItem(at: url, to: root.appendingPathComponent("copy")))
    }

    /// Ratings and thumbnails belong to a file's identity, so it stays until the photo is another one.
    func testStandInsStayWhileThePhotoDoes() throws {
        let kept = file("DSCF0001.RAF", "raw"), gone = file("DSCF0002.RAF", "raw")
        var other = file("DSCF0003.RAF", "raw")
        let folder = try sync([kept, gone, other]).folder
        try Data("ratings".utf8).write(to: folder.appendingPathComponent(".louppe_session.json"))
        let before = try identities(folder)
        // Camera dates have no time zone: they shift when the Mac travels.
        var travelled = kept
        travelled.modified = kept.modified?.addingTimeInterval(-9 * 3600)
        other.modified = other.modified?.addingTimeInterval(100)
        let after = try identities(try sync([travelled, other]).folder)
        XCTAssertEqual(before["102_FUJI/DSCF0001.RAF"], after["102_FUJI/DSCF0001.RAF"])
        XCTAssertNil(after["102_FUJI/DSCF0002.RAF"])
        XCTAssertNotEqual(before["102_FUJI/DSCF0003.RAF"], after["102_FUJI/DSCF0003.RAF"])
        XCTAssertNotNil(after[".louppe_session.json"])
    }

    /// Another card, or a USB mode that lists nothing, between two sessions.
    func testRatingsWaitWhileTheirPhotosAreAway() async throws {
        let mine = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), its = file("DSCF0001.JPG", data: try jpeg(width: 200, height: 300))
        let start = try identities(try sync([mine]).folder)
        XCTAssertEqual(places(try sync([])), [])
        XCTAssertEqual(try identities(try sync([mine]).folder), start)
        for (photo, expected, rating) in [(mine, Rating.undecided, Rating.yes), (its, .undecided, .no), (mine, .yes, .yes), (its, .no, .no), (mine, .yes, .yes)] {
            let store = makeStore()
            store.openCamera(connected(FakeCamera([photo])), root: root)
            try await ready(store)
            try await eventually { store.items.map(\.rating) == [expected] }
            if expected != rating { store.rate(rating) }
            store.closeSession()
            try await eventually { store.sourceFolder == nil }
        }
    }

    func testBothRatingsReturnAfterOneOfTwoCardsWasOut() async throws {
        let first = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200))
        var second = file("DSCF0001.JPG", data: try jpeg(width: 200, height: 300))
        second.storage = "SLOT 2/DCIM"
        for (round, photos) in [[first, second], [second], [first, second]].enumerated() {
            let store = makeStore()
            store.openCamera(connected(FakeCamera(photos)), root: root)
            try await ready(store)
            func rating(_ size: Int) -> Rating? { store.items.first { $0.fileSize == Int64(size) }?.rating }
            if round == 0 {
                for index in store.items.indices { store.rate(store.items[index].fileSize == Int64(first.data.count) ? .yes : .no, at: index) }
            }
            try await eventually { rating(second.data.count) == .no && (photos.count == 1 || rating(first.data.count) == .yes) }
            // A change makes sure that the session is saved again.
            if round == 1 { store.rate(.undecided); store.rate(.no) }
            store.closeSession()
            try await eventually { store.sourceFolder == nil }
        }
    }

    func testTwoCardsKeepEveryDifferentPhotoAndListABackupOnce() throws {
        func second(_ name: String, _ text: String, _ date: TimeInterval = 0) -> FakeCameraFile {
            var file = file(name, text)
            file.storage = "SLOT 2/DCIM"
            file.modified = file.modified?.addingTimeInterval(date)
            return file
        }
        let first = [file("DSCF0001.RAF", "raw"), file("DSCF0001.JPG", "jpg"), file("DSCF0002.JPG", "two")]
        XCTAssertEqual(places(try sync(first + [second("DSCF0001.RAF", "raw"), second("DSCF0001.JPG", "jpg"), second("DSCF0002.JPG", "other", 60)])),
                       ["102_FUJI 2/DSCF0002.JPG", "102_FUJI/DSCF0001.JPG", "102_FUJI/DSCF0001.RAF", "102_FUJI/DSCF0002.JPG"])
        // Some cameras list both cards as one. The whole pair moves aside.
        XCTAssertEqual(places(try sync([first[0], first[1], file("DSCF0001.RAF", "RAW2"), file("DSCF0001.JPG", "jpg")])),
                       ["102_FUJI 2/DSCF0001.JPG", "102_FUJI 2/DSCF0001.RAF", "102_FUJI/DSCF0001.JPG", "102_FUJI/DSCF0001.RAF"])
    }

    func testOnlyMediaWithAPlainNameAndSizeIsListed() throws {
        var unknown = file("DSCF0009.MOV", "clip"), nested = file("DSCF0004.JPG", "x"), hidden = file("DSCF0005.JPG", "x")
        unknown.claimedSize = Int64(UInt32.max)
        nested.folder = "nested/escape"
        hidden.folder = ".Trashes"
        let result = try sync([file("INDEX.CTG", "x"), file("._DSCF0001.JPG", "x"), file("../DSCF0003.JPG", "x"), file("DSCF0001.JPG", "x"),
                               unknown, nested, hidden], name: "../My: camera/")
        XCTAssertEqual(places(result), ["102_FUJI/DSCF0001.JPG"])
        XCTAssertEqual(result.unusable.sorted(), ["DSCF0004.JPG", "DSCF0009.MOV"])
        XCTAssertEqual(result.folder.deletingLastPathComponent().lastPathComponent, "key")
        XCTAssertFalse(result.folder.lastPathComponent.contains("/"))
    }

    func testANameThatComesLateKeepsTheRatings() throws {
        let photo = file("DSCF0001.JPG", "x"), before = try sync([photo], name: "USB Camera").folder
        try Data("ratings".utf8).write(to: before.appendingPathComponent(".louppe_session.json"))
        let after = try sync([photo]).folder
        XCTAssertEqual(after.lastPathComponent, "X-T50")
        XCTAssertEqual(try String(contentsOf: after.appendingPathComponent(".louppe_session.json"), encoding: .utf8), "ratings")
        XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
    }

    /// An X-T50 answers with UInt64.max seconds, which no file can keep.
    func testAnImpossibleCameraDateGivesWayToTheNextOne() {
        let taken = Date(timeIntervalSince1970: 1_797_000_000), broken = Date(timeIntervalSince1970: Double(UInt64.max))
        XCTAssertEqual(PTPFile.date(of: [broken, nil, taken]), taken)
        XCTAssertNil(PTPFile.date(of: [broken, Date(timeIntervalSince1970: 0), .init(timeIntervalSince1970: .nan)]))
    }

    // MARK: Reading

    func testAPreviewOfARawBringsOnlyItsPart() async throws {
        let asked = Asked(), jpeg = try jpeg(width: 1800, height: 1200), raw = raf(preview: jpeg, sensor: 30 << 20)
        let folder = try folder([file("DSCF0001.RAF", data: raw, asked: asked)]), url = place(folder, "DSCF0001.RAF")
        let details = try await background { try CameraFolder.readable(url, .details) }
        XCTAssertFalse(details.isWhole)
        XCTAssertLessThan(asked.bytes, 1 << 20)
        let preview = try await background { try CameraFolder.readable(url, .preview) }
        XCTAssertLessThan(asked.bytes, 6 << 20)
        let part = try Data(contentsOf: preview.url)
        XCTAssertEqual(part.count, raw.count)
        XCTAssertEqual(part.subdata(in: 148..<148 + jpeg.count), jpeg)
        let count = asked.all.count
        _ = try await background { try CameraFolder.readable(url, .preview) }
        XCTAssertEqual(asked.all.count, count, "asked for once")
        let whole = try await background { try CameraFolder.readable(url) }
        XCTAssertTrue(whole.isWhole)
        XCTAssertEqual(try Data(contentsOf: whole.url), raw)
        XCTAssertLessThan(asked.bytes, raw.count + (1 << 20), "no part twice")
    }

    /// HEIF keeps the Exif among the pixels.
    /// The header holds a small picture, which is there long before a JPEG of 20 MB.
    func testASmallPictureOfAJPEGComesWithoutThePhoto() async throws {
        let asked = Asked(), data = try jpeg(width: 1500, height: 1000, smallPicture: true) + Data(count: 6_000_000)
        let folder = try folder([file("DSCF0001.JPG", data: data, asked: asked), file("DSCF0002.JPG", data: try jpeg(width: 1500, height: 1000))])
        let items = try await background { try FolderScanner.scan(folder.url) { _ in } }
        let pipeline = ImagePipeline(testingDiskCacheRoot: root.appendingPathComponent("Thumbnails"))
        let small = await pipeline.headerPreview(for: items[0])
        let size = try XCTUnwrap(small?.size)
        XCTAssertEqual(size.width / size.height, 1.5, accuracy: 0.02)
        XCTAssertLessThan(asked.bytes, 1_000_000)
        let none = await pipeline.headerPreview(for: items[1])
        XCTAssertNil(none, "no small picture")
        let photo = await pipeline.thumbnail(for: items[0])
        XCTAssertNotNil(photo)
        // On the Mac the photo itself is as fast.
        let local = root.appendingPathComponent("local.JPG")
        try data.write(to: local)
        let item = PhotoItem(id: "local.JPG", primaryURL: local, pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: Int64(data.count))
        XCTAssertFalse(ImagePipeline.hasHeaderPreview(item))
    }

    func testHEIFDetailsComeWithoutThePixels() async throws {
        let photo = NSMutableData(), noise = try XCTUnwrap(CGImageSourceCreateWithData(try jpeg(width: 6000, height: 4000) as CFData, nil))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(photo, "public.heic" as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(destination, noise, 0, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let local = root.appendingPathComponent("local.HIF"), asked = Asked()
        // A real one is larger than a drawing.
        photo.append(Data([0, 0x40, 0, 0]) + Data("free".utf8) + Data(count: 0x400000 - 8))
        try (photo as Data).write(to: local)
        let url = place(try folder([file("DSCF0001.HIF", data: photo as Data, asked: asked)]), "DSCF0001.HIF")
        try await background {
            let mine = MetadataExtractor.scanInfo(for: url), its = MetadataExtractor.scanInfo(for: local)
            XCTAssertEqual(mine.cameraModel, "X-T50")
            XCTAssertEqual(mine.cameraModel, its.cameraModel)
            XCTAssertEqual(mine.captureDate, its.captureDate)
        }
        XCTAssertLessThan(asked.bytes, 1 << 20)
    }

    func testAnOrdinaryFileIsReadWhereItIs() async throws {
        let folder = try folder([file("DSCF0001.JPG", "x")]), other = root.appendingPathComponent("photo.jpg")
        try Data("photo".utf8).write(to: other)
        let answer = try await background { try CameraFolder.readable(other, .preview) }
        XCTAssertEqual(answer.url, other)
        XCTAssertTrue(answer.isWhole)
        let sidecar = folder.url.appendingPathComponent(".louppe_session.json")
        let own = try await background { try CameraFolder.readable(sidecar) }
        XCTAssertEqual(own.url, sidecar)
    }

    func testDecodingDetailsAndSizeComeFromTheCamera() async throws {
        let photo = try jpeg(width: 1800, height: 1200, camera: "X-T50"), url = place(try folder([file("DSCF0001.JPG", data: photo)]), "DSCF0001.JPG")
        let local = root.appendingPathComponent("local.JPG")
        try photo.write(to: local)
        try await background {
            XCTAssertEqual(MetadataExtractor.scanInfo(for: url).cameraModel, "X-T50")
            XCTAssertEqual(HighResolutionImagePipeline.orientedPixelSize(url: url), CGSize(width: 1800, height: 1200))
            for (mine, its) in [(ImagePipeline.decodeImage(url: url, maxPixel: 320), ImagePipeline.decodeImage(url: local, maxPixel: 320)),
                                (ImagePipeline.decodeFitImage(url: url, sizing: .bounded), ImagePipeline.decodeFitImage(url: local, sizing: .bounded))] {
                XCTAssertNotNil(mine)
                XCTAssertEqual(mine?.dataProvider?.data as Data?, its?.dataProvider?.data as Data?)
            }
        }
    }

    /// Part of a file never stands in for a photo: a preview that is too small brings the whole file.
    func testASmallPreviewBringsTheWholePhoto() async throws {
        let asked = Asked(), raw = raf(preview: try jpeg(width: 200, height: 133), sensor: 6 << 20)
        let url = place(try folder([file("DSCF0001.RAF", data: raw, asked: asked)]), "DSCF0001.RAF")
        _ = try await background { ImagePipeline.decodeImage(url: url, maxPixel: 320) }
        XCTAssertGreaterThanOrEqual(asked.bytes, raw.count)
    }

    func testACameraThatCannotReadAPartSendsWholeFiles() async throws {
        let asked = Asked(), bytes = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        var files = ["DSCF0001.JPG", "DSCF0002.JPG"].map { file($0, data: bytes, asked: asked) }
        for index in files.indices {
            files[index].beforeRead = { asked.add($0); throw CameraError.refused("") }
            files[index].beforeDownload = {}
        }
        let folder = try folder(files)
        for name in ["DSCF0001.JPG", "DSCF0002.JPG"] {
            let url = place(folder, name), answer = try await background { try CameraFolder.readable(url, .details) }
            XCTAssertTrue(answer.isWhole)
            XCTAssertEqual(try Data(contentsOf: answer.url), bytes)
        }
        XCTAssertEqual(asked.all.count, 1, "it isn't asked for parts again")
    }

    func testAnUnpluggedCameraFailsEveryReaderAndGoesOnWhenItIsBack() async throws {
        var photo = file("DSCF0001.JPG", "photo"), other = file("DSCF0002.JPG", "other")
        photo.beforeRead = { _ in throw CameraError.disconnected }
        other.beforeRead = photo.beforeRead
        let folder = try folder([photo, other]), url = place(folder, "DSCF0001.JPG"), second = place(folder, "DSCF0002.JPG")
        for url in [url, second] {
            do { _ = try await background { try CameraFolder.readable(url) }; XCTFail("unplugged") } catch { XCTAssertEqual(error as? CameraError, .disconnected) }
        }
        folder.update(["102_FUJI/DSCF0001.JPG": file("DSCF0001.JPG", "photo"), "102_FUJI/DSCF0002.JPG": file("DSCF0002.JPG", "other")])
        let answer = try await background { try CameraFolder.readable(second) }
        XCTAssertEqual(try String(contentsOf: answer.url, encoding: .utf8), "other")
    }

    func testAFileThatBreaksOffFailsAloneAndNeverLooksWhole() async throws {
        var short = file("DSCF0001.JPG", "photo")
        short.claimedSize = 300_000
        let folder = try folder([short, file("DSCF0002.JPG", "other")]), url = place(folder, "DSCF0001.JPG"), second = place(folder, "DSCF0002.JPG")
        do { _ = try await background { try CameraFolder.readable(url) }; XCTFail("cut off") } catch { XCTAssertEqual(error as? CameraError, .incomplete) }
        let answer = try await background { try CameraFolder.readable(second) }
        XCTAssertTrue(answer.isWhole)
    }

    /// The photo on screen doesn't wait for the ones around it.
    func testTheMostUrgentPhotoComesNext() async throws {
        let order = Order(), gate = DispatchSemaphore(value: 0)
        let files = (0..<4).map { index -> FakeCameraFile in
            var file = file("DSCF000\(index).JPG", "photo \(index)")
            file.beforeRead = { _ in
                order.add("\(index)")
                if index == 0 { gate.wait() }
            }
            return file
        }
        let folder = try folder(files), urls = (0..<4).map { place(folder, "DSCF000\($0).JPG") }
        let first = Task { try await background { _ = try CameraFolder.readable(urls[0]) } }
        try await eventually { order.values == ["0"] }
        var waiting: [Task<Void, any Error>] = []
        for (index, priority) in [(1, 9), (2, 33), (3, 17)] {
            waiting.append(Task { try await background { _ = try folder.bytes(0..<7, of: urls[index], priority: priority) } })
            try await eventually { folder.waitingForTesting == waiting.count + 1 }
        }
        gate.signal()
        try await first.value
        for task in waiting { try await task.value }
        XCTAssertEqual(order.values, ["0", "2", "3", "1"])
    }

    func testWhatWasLookedAtLongestAgoMakesRoom() async throws {
        let bytes = Data(repeating: 7, count: 1 << 20)
        let folder = try folder((0..<4).map { file("DSCF000\($0).JPG", data: bytes) }, capacity: 2 << 20)
        var stored: [URL] = []
        for index in 0..<4 {
            let url = place(folder, "DSCF000\(index).JPG")
            stored.append(try await background { try CameraFolder.readable(url).url })
        }
        XCTAssertTrue(stored.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "a photo in use a moment ago stays")
        folder.ageForTesting()
        folder.update(folder.filesForTesting)
        let url = place(folder, "DSCF0003.JPG"), first = place(folder, "DSCF0000.JPG")
        let again = try await background { () -> Data in
            _ = try CameraFolder.readable(first)
            return try Data(contentsOf: CameraFolder.readable(url).url)
        }
        XCTAssertEqual(again, bytes)
    }

    func testClosingRemovesWhatWasRead() async throws {
        let folder = try folder([file("DSCF0001.JPG", "photo")]), url = place(folder, "DSCF0001.JPG")
        let stored = try await background { try CameraFolder.readable(url).url }
        folder.close()
        try await eventually { !FileManager.default.fileExists(atPath: stored.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the stand-in keeps the rating's place")
        XCTAssertNil(CameraFolder.containing(url))
    }

    func testAClipPlaysFromTheCamera() async throws {
        let movie = try await MapMedia.movie(root, "clip.mov", iso6709: "+55.6761+012.5683/")
        let url = place(try folder([file("DSCF0001.MOV", data: try Data(contentsOf: movie))]), "DSCF0001.MOV")
        let asset = CameraFolder.asset(url)
        XCTAssertEqual(CameraFolder.file(of: asset), url)
        let duration = try await asset.load(.duration).seconds, own = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertEqual(duration, own)
        let info = try await background { VideoMetadataExtractor.scanInfo(for: url) }
        XCTAssertTrue(info.isPlayable)
        XCTAssertEqual(info.location?.latitude ?? 0, 55.6761, accuracy: 0.001)
        let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
        XCTAssertEqual(frame.width, 160)
    }

    // MARK: Export

    func testExportCopiesFromTheCamera() async throws {
        let bytes = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 / 11) }), taken = Date(timeIntervalSince1970: 1_790_000_000)
        let folder = try folder([file("DSCF0001.JPG", data: bytes)]), destination = root.appendingPathComponent("Export"), journals = root.appendingPathComponent("Journals")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try await background { () -> ExportWorker.CopyResult in
            let items = try FolderScanner.scan(folder.url) { _ in }
            return ExportWorker.copy(items, to: destination, journalDirectory: journals, progress: { _, _ in })
        }
        XCTAssertEqual(result.copiedFiles, 1, result.failureMessage ?? "")
        let copy = try XCTUnwrap(FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "DSCF0001.JPG" })
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(try copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, taken)
    }

    /// Its stand-ins can't be read, and the sidecar needs only their names.
    func testExportFromTheCameraWritesSidecars() async throws {
        let folder = try folder([file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200))])
        let destination = root.appendingPathComponent("Export"), journals = root.appendingPathComponent("Journals")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        var items = try await background { try FolderScanner.scan(folder.url) { _ in } }
        items[0].rating = .yes
        let plan = try await XMPExportPlanner.prepare(selected: items, familyContextItems: items, profile: .universal, visibleDecisionKeywords: false, allowExternalLabelReplacement: false)
        let copied = items
        let result = try await background { ExportWorker.copy(copied, to: destination, xmpPlan: plan, journalDirectory: journals, progress: { _, _ in }) }
        XCTAssertEqual(result.xmpSummary?.mediaFiles, 1, result.failureMessage ?? "")
        let names = try FileManager.default.subpathsOfDirectory(atPath: destination.path).map { ($0 as NSString).lastPathComponent }
        XCTAssertTrue(names.contains { $0.lowercased().hasSuffix(".xmp") }, "\(names)")
    }

    func testAnExportThatBreaksOffLeavesNoPartOfAPhoto() async throws {
        var photo = file("DSCF0001.JPG", data: Data(repeating: 3, count: 9_000_000))
        photo.beforeRead = { if $0.lowerBound > 0 { throw CameraError.disconnected } }
        let folder = try folder([photo]), destination = root.appendingPathComponent("Export"), journals = root.appendingPathComponent("Journals")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let result = try await background { () -> ExportWorker.CopyResult in
            ExportWorker.copy(try FolderScanner.scan(folder.url) { _ in }, to: destination, journalDirectory: journals, progress: { _, _ in })
        }
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: destination.path), [])
    }

    // MARK: Clean Up

    /// A RAW and its JPEG, and what the camera deleted.
    private func pair(_ name: String, deleted: Order, failing: String? = nil, with error: CameraError = .disconnected) throws -> [FakeCameraFile] {
        try ["RAF", "JPG"].map { kind in
            var file = file("\(name).\(kind)", data: kind == "JPG" ? try jpeg(width: 300, height: 200) : Data(kind.utf8))
            if kind == "JPG" { file.companions = ["\(name).RAF"] }
            let full = file.name
            file.onDelete = {
                if full == failing { throw error }
                deleted.add(full)
            }
            return file
        }
    }

    private func cleanUp(_ files: [FakeCameraFile], _ names: [[String]], stopAfter: Int = .max) async throws
        -> (result: TrashBatchResult, folder: CameraFolder, trash: [String]) {
        let folder = try folder(files), staging = root.appendingPathComponent("Leaving"), trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let result = try await background { () -> TrashBatchResult in
            let items = try FolderScanner.scan(folder.url) { _ in }.flatMap(\.individualFiles)
            let photos = names.enumerated().map { index, names in
                let files = names.compactMap { name in items.first { $0.url.lastPathComponent == name } }
                return CleanUpPhotoSnapshot(index: index, item: PhotoItem(primaryFile: files[0], pairedFile: files.dropFirst().first))
            }
            var done = 0
            return CameraCleanUp.run(photos, in: folder, staging: staging, trash: { url in
                let landed = trash.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: landed)
                return landed
            }, isStopped: { defer { done += 1 }; return done >= stopAfter }, progress: { _, _ in })
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        return (result, folder, try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted())
    }

    func testCleanUpCopiesAPhotoToTheTrashThenDeletesItOnTheCamera() async throws {
        let deleted = Order(), files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)
        let (result, folder, trash) = try await cleanUp(files, [["DSCF0001.RAF", "DSCF0001.JPG"]])
        XCTAssertNil(result.cameraProblem)
        XCTAssertEqual(result.succeeded.map(\.index), [0])
        XCTAssertEqual(deleted.values, ["DSCF0001.RAF", "DSCF0001.JPG"])
        XCTAssertEqual(trash, ["DSCF0001.JPG", "DSCF0001.RAF"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Trash/DSCF0001.RAF")), Data("RAF".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place(folder, "DSCF0001.RAF").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: place(folder, "DSCF0002.RAF").path))
    }

    func testNothingIsDeletedBeforeItsCopyIsThere() async throws {
        let deleted = Order()
        var files = try pair("DSCF0001", deleted: deleted)
        files[1].beforeRead = { _ in throw CameraError.disconnected }
        let (result, _, _) = try await cleanUp(files, [["DSCF0001.RAF", "DSCF0001.JPG"]])
        XCTAssertEqual(deleted.values, [])
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertNotNil(result.cameraProblem)
        XCTAssertFalse(result.leftPartOfAPhoto)
    }

    /// An X-T50 keeps the RAW. The first time, a copy waits until the camera has shown that it does.
    func testAJPEGGoesWithoutItsRAW() async throws {
        let deleted = Order(), asked = Order()
        var files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)
        for index in [0, 2] { let name = files[index].name; files[index].beforeRead = { _ in asked.add(name) } }
        let (result, folder, trash) = try await cleanUp(files, [["DSCF0001.JPG"], ["DSCF0002.JPG"]])
        XCTAssertNil(result.cameraProblem)
        XCTAssertEqual(result.succeeded.count, 2)
        XCTAssertEqual(deleted.values, ["DSCF0001.JPG", "DSCF0002.JPG"])
        XCTAssertEqual(trash, ["DSCF0001.JPG", "DSCF0002.JPG"])
        XCTAssertEqual(asked.values.sorted(), ["DSCF0001.RAF", "DSCF0001.RAF", "DSCF0002.RAF"], "one look at the camera after the first deletion")
        XCTAssertTrue(FileManager.default.fileExists(atPath: place(folder, "DSCF0001.RAF").path))
    }

    func testARAWThatACameraDeletesWithItsJPEGIsInTheTrash() async throws {
        let deleted = Order()
        var files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)
        files[1].companions = [] // Not every camera says so.
        files[0].beforeRead = { _ in if deleted.values.contains("DSCF0001.JPG") { throw CameraError.refused("") } }
        let (result, _, trash) = try await cleanUp(files, [["DSCF0001.JPG"], ["DSCF0002.JPG"]])
        XCTAssertEqual(result.cameraProblem, CameraError.partnerGone("DSCF0001.RAF").localizedDescription)
        XCTAssertTrue(result.leftPartOfAPhoto)
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(deleted.values, ["DSCF0001.JPG"])
        XCTAssertEqual(trash, ["DSCF0001.JPG", "DSCF0001.RAF"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Trash/DSCF0001.RAF")), Data("RAF".utf8))
    }

    /// That a JPEG outlives its RAW says nothing about the other way round.
    func testEachCombinationHasToShowThatTheOtherFileStays() async throws {
        let deleted = Order()
        var files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)
        files[2].beforeRead = { _ in if deleted.values.contains("DSCF0002.JPG") { throw CameraError.refused("") } }
        let (result, _, trash) = try await cleanUp(files, [["DSCF0001.RAF"], ["DSCF0002.JPG"]])
        XCTAssertEqual(result.cameraProblem, CameraError.partnerGone("DSCF0002.RAF").localizedDescription)
        XCTAssertEqual(trash, ["DSCF0001.RAF", "DSCF0002.JPG", "DSCF0002.RAF"])
    }

    func testNothingIsDeletedWhenTheCardChangedUnnoticed() async throws {
        let deleted = Order(), reads = Order()
        var files = try pair("DSCF0001", deleted: deleted)
        files[0].beforeRead = { _ in
            reads.add("")
            if reads.values.count == 2 { throw CameraError.refused("no such file") }
        }
        let (result, _, _) = try await cleanUp(files, [["DSCF0001.RAF", "DSCF0001.JPG"]])
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(deleted.values, [])
    }

    func testAPhotoBesideAClipThatCanNotBeShownStays() async throws {
        let deleted = Order()
        var clip = file("DSCF0001.MOV", "clip"), photo = file("DSCF0001.JPG", "photo")
        clip.claimedSize = Int64(UInt32.max)
        photo.onDelete = { deleted.add("JPG") }
        let listed = try sync([clip, photo])
        let folder = try CameraFolder(url: listed.folder, store: CameraStandIns.store(for: "key", root: root), files: listed.files, hidden: listed.unusable)
        XCTAssertThrowsError(try folder.requireDeletable([place(folder, "DSCF0001.JPG")])) { XCTAssertEqual($0 as? CameraError, .tied("DSCF0001.JPG", "DSCF0001.MOV")) }
    }

    /// Louppe or the Mac may stop between the camera's deletion and the Trash.
    func testAPhotoOnItsWayGoesToTheTrashAtTheNextLaunch() throws {
        let place = CameraStandIns.staging(for: "key", root: root).appendingPathComponent("run/photo"), trash = root.appendingPathComponent("Trash")
        for folder in [place, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("photo".utf8).write(to: place.appendingPathComponent("DSCF0001.RAF"))
        try Data("ph".utf8).write(to: place.appendingPathComponent(".arriving"))
        CameraStandIns.clearStores(in: root, trash: { _ in throw CameraError.incomplete })
        XCTAssertTrue(FileManager.default.fileExists(atPath: place.appendingPathComponent("DSCF0001.RAF").path))
        CameraStandIns.clearStores(in: root, trash: {
            let landed = trash.appendingPathComponent($0.lastPathComponent)
            try FileManager.default.moveItem(at: $0, to: landed)
            return landed
        })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), ["DSCF0001.RAF"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: CameraStandIns.staging(for: "key", root: root).path))
    }

    func testAPhotoFromTheSecondCardKeepsItsRatingWhenItMovesUp() throws {
        let first = file("DSCF0001.JPG", "one")
        var second = file("DSCF0001.JPG", "second")
        second.storage = "SLOT 2/DCIM"
        let both = try identities(try sync([first, second]).folder), alone = try identities(try sync([second]).folder)
        XCTAssertNotNil(both["102_FUJI 2/DSCF0001.JPG"])
        XCTAssertEqual(alone, ["102_FUJI/DSCF0001.JPG": try XCTUnwrap(both["102_FUJI 2/DSCF0001.JPG"])])
        XCTAssertEqual(try identities(try sync([first, second]).folder), both)
    }

    func testAJPEGWhoseRAWIsChosenTooGoesAfterIt() async throws {
        let deleted = Order(), files = try pair("DSCF0001", deleted: deleted)
        let (result, _, _) = try await cleanUp(files, [["DSCF0001.JPG"], ["DSCF0001.RAF"]])
        XCTAssertEqual(result.succeeded.map(\.index).sorted(), [0, 1])
        XCTAssertEqual(deleted.values, ["DSCF0001.RAF", "DSCF0001.JPG"])
    }

    func testACompanionThatIsNotShownIsNotLost() async throws {
        let deleted = Order()
        var photo = file("DSCF0001.JPG", "photo")
        photo.companions = ["DSCF0001.WAV"]
        photo.onDelete = { deleted.add("JPG") }
        let (result, _, trash) = try await cleanUp([photo], [["DSCF0001.JPG"]])
        XCTAssertEqual(result.failedPhotos, 1)
        XCTAssertEqual(trash + deleted.values, [])
    }

    /// The card was changed while the old photos are still on screen.
    func testAnotherPhotoOfTheSameNameStays() async throws {
        let deleted = Order()
        var other = file("DSCF0001.JPG", "another")
        other.onDelete = { deleted.add("JPG") }
        let folder = try folder([file("DSCF0001.JPG", "photo")]), staging = root.appendingPathComponent("Leaving")
        let items = try await background { try FolderScanner.scan(folder.url) { _ in } }
        folder.update(try sync([other]).files)
        let result = try await background {
            CameraCleanUp.run([CleanUpPhotoSnapshot(index: 0, item: items[0])], in: folder, staging: staging,
                              trash: { $0 }, isStopped: { false }, progress: { _, _ in })
        }
        XCTAssertEqual(result.cameraProblem, CameraError.changed("DSCF0001.JPG").localizedDescription)
        XCTAssertEqual(deleted.values, [])
    }

    func testCleanUpLeavesOutAProtectedPhotoAndEndsAtAProblemOrAStop() async throws {
        let deleted = Order()
        var files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted, failing: "DSCF0002.JPG") + pair("DSCF0003", deleted: deleted)
        let photos = (1...3).map { ["DSCF000\($0).RAF", "DSCF000\($0).JPG"] }
        let (stopped, _, _) = try await cleanUp(files, photos, stopAfter: 1)
        XCTAssertEqual(stopped.succeeded.count, 1)
        XCTAssertNil(stopped.cameraProblem)
        XCTAssertTrue(stopped.wasStopped)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Trash"))
        let (failed, _, _) = try await cleanUp(files, photos)
        XCTAssertEqual(failed.succeeded.count, 1)
        XCTAssertEqual(failed.failedPhotos, 2)
        XCTAssertTrue(failed.leftPartOfAPhoto)
        XCTAssertFalse(failed.wasStopped)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Trash"))
        // A protected photo stays, and the others go.
        files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted) + pair("DSCF0003", deleted: deleted)
        files[0].isLocked = true
        let (locked, _, trash) = try await cleanUp(files, photos)
        XCTAssertEqual(locked.failedPhotos, 1)
        XCTAssertEqual(locked.cameraProblem, CameraError.protected("DSCF0001.RAF").localizedDescription)
        XCTAssertEqual(Set(trash), ["DSCF0002.RAF", "DSCF0002.JPG", "DSCF0003.RAF", "DSCF0003.JPG"])
        XCTAssertFalse(locked.wasStopped)
    }

    /// A camera leaves a protected RAW alone and may take the next one with its JPEG.
    func testAProtectedRAWThatStaysShowsNothingAboutTheNextOne() async throws {
        let deleted = Order()
        var files = try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)
        files[0].isLocked = true
        files[2].beforeRead = { _ in if deleted.values.contains("DSCF0002.JPG") { throw CameraError.refused("") } }
        let (result, _, trash) = try await cleanUp(files, [["DSCF0001.JPG"], ["DSCF0002.JPG"]])
        XCTAssertEqual(result.cameraProblem, CameraError.partnerGone("DSCF0002.RAF").localizedDescription)
        XCTAssertEqual(trash, ["DSCF0001.JPG", "DSCF0002.JPG", "DSCF0002.RAF"])
    }

    func testAPhotoTheCameraRefusesToDeleteStaysAndTheThirdEndsIt() async throws {
        let deleted = Order()
        func files(refused: ClosedRange<Int>) throws -> [FakeCameraFile] {
            try (1...5).flatMap { index in
                let name = "DSCF000\(index).RAF"
                return try pair("DSCF000\(index)", deleted: deleted, failing: refused.contains(index) ? name : nil, with: .undeleted(name, ""))
            }
        }
        let photos = (1...5).map { ["DSCF000\($0).RAF"] }
        let (two, _, _) = try await cleanUp(files(refused: 1...2), photos)
        XCTAssertEqual(two.succeeded.map(\.index), [2, 3, 4])
        XCTAssertEqual(two.failedPhotos, 2)
        XCTAssertEqual(two.cameraProblem, CameraError.undeleted("DSCF0001.RAF", "").localizedDescription)
        XCTAssertFalse(two.leftPartOfAPhoto)
        XCTAssertFalse(two.wasStopped)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Trash"))
        let (three, _, _) = try await cleanUp(files(refused: 1...3), photos)
        XCTAssertEqual(three.succeeded.count, 0)
        XCTAssertEqual(three.failedPhotos, 5)
        XCTAssertFalse(three.wasStopped)
    }

    func testACameraThatFallsSilentInCleanUpIsReported() async throws {
        let told = Order()
        var photo = file("DSCF0001.JPG", "photo")
        photo.onDelete = { throw CameraError.noAnswer }
        let folder = try folder([photo]), url = place(folder, photo.name)
        folder.failed = { told.add($0 == .noAnswer ? "no answer" : "other") }
        let deleted = try await background { (try? folder.delete([url])) != nil }
        XCTAssertFalse(deleted)
        XCTAssertEqual(told.values, ["no answer"])
        let read = try await background { (try? CameraFolder.readable(url)) != nil }
        XCTAssertFalse(read, "no reader waits for a silent camera")
    }

    func testCleanUpInASession() async throws {
        let deleted = Order(), camera = FakeCamera(try pair("DSCF0001", deleted: deleted) + pair("DSCF0002", deleted: deleted)), store = makeStore()
        camera.canDelete = true
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        store.cameraTrashForTesting = {
            let landed = trash.appendingPathComponent($0.lastPathComponent)
            try FileManager.default.moveItem(at: $0, to: landed)
            return landed
        }
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        store.setRawJPEGPairingMode(.together)
        try await eventually { store.items.count == 2 }
        XCTAssertTrue(store.canCleanUp)
        store.rate(.no)
        store.cleanUpScope = .all
        store.requestCleanUp(.trashNo)
        XCTAssertEqual(store.pendingCleanUp, .trashNo)
        store.performCleanUp(.trashNo)
        try await eventually { !store.isFileOperationRunning && store.items.count == 1 }
        XCTAssertNil(store.cleanUpError)
        XCTAssertNil(store.cameraCleanUpStop)
        XCTAssertFalse(store.canUndo, "a camera takes nothing back")
        XCTAssertEqual(deleted.values, ["DSCF0001.RAF", "DSCF0001.JPG"])
        XCTAssertEqual(store.items.first?.rating, .undecided)
        // Unplugged, there is nothing to delete from.
        camera.lost?()
        XCTAssertFalse(store.canCleanUp)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    // MARK: Session

    func testACameraOpensLikeAFolderAndKeepsRatings() async throws {
        let photos = [file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), file("DSCF0002.JPG", data: try jpeg(width: 200, height: 300))]
        let camera = FakeCamera(photos), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        XCTAssertEqual(store.items.map(\.displayName), ["DSCF0001.JPG", "DSCF0002.JPG"])
        XCTAssertEqual(store.sourceFolder?.lastPathComponent, "X-T50")
        XCTAssertTrue(store.recentFolders.isEmpty)
        XCTAssertTrue(store.canRate)
        XCTAssertTrue(store.canExport)
        XCTAssertFalse(store.canCleanUp)
        XCTAssertFalse(store.canRenameSource)
        XCTAssertFalse(store.canOrganizeSource)
        XCTAssertFalse(store.canHandOffOriginals)
        XCTAssertFalse(store.canPinCurrentFolder)
        XCTAssertFalse(store.exportWillStart(mode: .move))
        store.setIndex(1)
        store.rate(.yes)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
        XCTAssertTrue(camera.isClosed)
        XCTAssertNil(store.camera)

        // The next day.
        let again = makeStore()
        again.openCamera(connected(FakeCamera(photos)), root: root)
        try await ready(again)
        XCTAssertEqual(again.items.map(\.rating), [.undecided, .yes])
        again.closeSession()
        try await eventually { again.sourceFolder == nil }
    }

    func testUnpluggingKeepsTheReviewAndReconnectingGoesOn() async throws {
        let photo = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), camera = FakeCamera([photo]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        store.rate(.no)
        camera.lost?()
        XCTAssertNotNil(store.cameraNotice)
        XCTAssertEqual(store.items.count, 1)
        // Another camera isn't this one. This one is back with a new photo.
        store.cameraDidConnect(ConnectedCamera(id: UUID(), name: "X-T50", key: "other") { FakeCamera([]) })
        XCTAssertNotNil(store.cameraNotice)
        store.cameraDidConnect(connected(FakeCamera([photo, file("DSCF0002.JPG", data: try jpeg(width: 200, height: 300))])))
        try await eventually { store.items.count == 2 }
        try await ready(store)
        XCTAssertNil(store.cameraNotice)
        XCTAssertEqual(store.items.map(\.rating), [.no, .undecided])
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testACameraThatStopsAnsweringIsReportedAndTriedAgainOnRescan() async throws {
        var photo = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200))
        let answers = Asked(), camera = FakeCamera([photo]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        photo.name = "DSCF0002.JPG"
        photo.beforeRead = { answers.add($0); throw CameraError.noAnswer }
        camera.files.append(photo)
        store.rescan()
        try await eventually { store.cameraNotice != nil && store.items.count == 2 }
        XCTAssertFalse(store.canCleanUp)
        camera.files[1].beforeRead = { _ in }
        store.rescan()
        try await eventually { store.cameraNotice == nil }
        XCTAssertEqual(store.camera?.isConnected, true)
        try await ready(store)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testACameraUnpluggedWhileItIsListedStaysDisconnected() async throws {
        let photo = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), camera = FakeCamera([photo]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        camera.whileListing = { camera.lost?() }
        store.rescan()
        // A second one while the first runs changes nothing.
        store.rescan()
        guard case .ready = store.phase else { return XCTFail("the folder is scanned after the camera is listed") }
        try await eventually { !store.isRefreshingCamera }
        XCTAssertEqual(camera.listings, 2)
        XCTAssertEqual(store.camera?.isConnected, false)
        XCTAssertNotNil(store.cameraNotice)
        try await ready(store)
        XCTAssertEqual(store.items.count, 1)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testACameraThatFallsSilentWhileItIsListedIsReported() async throws {
        let camera = FakeCamera([file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200))]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        camera.whileListing = { store.camera?.folder?.failed?(.noAnswer) }
        store.rescan()
        try await eventually { !store.isRefreshingCamera }
        XCTAssertEqual(store.camera?.isConnected, false)
        XCTAssertTrue(store.cameraNotice?.contains("stopped answering") == true)
        try await ready(store)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testACablePutBackWhileTheCameraIsListedGoesOn() async throws {
        let photo = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), camera = FakeCamera([photo]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        let back = connected(FakeCamera([photo, file("DSCF0002.JPG", data: try jpeg(width: 200, height: 300))]))
        camera.whileListing = {
            camera.lost?()
            store.cameraDidConnect(back)
        }
        store.rescan()
        try await eventually { store.items.count == 2 }
        XCTAssertNil(store.cameraNotice)
        XCTAssertEqual(store.camera?.isConnected, true)
        try await ready(store)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    /// macOS may still list a camera that fell silent. It gets a new connection.
    func testRescanConnectsAgain() async throws {
        let photo = file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200)), dead = FakeCamera([photo]), store = makeStore()
        var listed: [ConnectedCamera] = []
        store.listedCamera = { key in listed.first { $0.key == key } }
        store.openCamera(connected(dead), root: root)
        try await ready(store)
        dead.error = .disconnected
        dead.lost?()
        let notice = store.cameraNotice
        store.rescan()
        XCTAssertTrue(store.isRefreshingCamera)
        try await eventually { !store.isRefreshingCamera }
        try await ready(store)
        XCTAssertEqual(store.cameraNotice, notice, "still asks for the camera")
        listed = [connected(FakeCamera([photo, file("DSCF0002.JPG", data: try jpeg(width: 200, height: 300))]))]
        store.rescan()
        try await eventually { store.items.count == 2 }
        XCTAssertNil(store.cameraNotice)
        XCTAssertTrue(dead.isClosed)
        try await ready(store)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testFilesTheCameraCannotSendAreCountedAndStayNamed() async throws {
        let clips = (1...5).map { number in
            var clip = file("DSCF000\(number).MOV", "clip")
            clip.claimedSize = Int64(UInt32.max)
            return clip
        }
        let camera = FakeCamera([file("DSCF0009.JPG", data: try jpeg(width: 300, height: 200))] + clips), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        let notice = try XCTUnwrap(store.cameraNotice)
        XCTAssertTrue(notice.contains("5 files") && notice.contains("DSCF0003.MOV…"), notice)
        store.rescan()
        try await eventually { !store.isRefreshingCamera }
        try await ready(store)
        XCTAssertEqual(store.cameraNotice, notice)
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
        store.openCamera(connected(FakeCamera(clips)), root: root)
        try await eventually { store.cameraOpening.notice != nil && store.progressFlow == nil }
        XCTAssertEqual(store.cameraOpening.notice, notice)
    }

    func testACameraIsOneMoreTimeToldOfWhenItsKeyChanges() {
        let id = UUID(), finder = FakeCameraFinder([]), cameras = ConnectedCamerasStore(finder: finder)
        var told: [String] = []
        cameras.connected = { told.append($0.key) }
        cameras.start()
        for key in ["early", "early", "final", "final"] { finder.changed?([ConnectedCamera(id: id, name: "X-T50", key: key) { FakeCamera([]) }]) }
        XCTAssertEqual(told, ["early", "final"])
    }

    func testWhatNeedsFilesOnTheMacIsOffAndSaysWhy() async throws {
        let bytes = try jpeg(width: 300, height: 200), camera = FakeCamera([file("DSCF0001.JPG", data: bytes), file("DSCF0002.JPG", data: bytes)]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        XCTAssertFalse(store.canFindExactDuplicates)
        store.enterGroupedReview(.exactDuplicates)
        XCTAssertFalse(store.isGroupedReviewActive || store.isDuplicateBurstAnalysisRunning)
        XCTAssertTrue(DuplicateBurstAnalysis.inputs(from: store.items, mode: .all).allSatisfy { $0.exactFiles.isEmpty && !$0.visualFiles.isEmpty })
        let silent = store.cameraCleanUpReason
        XCTAssertNotNil(silent)
        camera.lost?()
        XCTAssertNotEqual(store.cameraCleanUpReason, silent)
        await store.camera?.closeAndClear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: CameraStandIns.store(for: "key", root: root).path))
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testRescanFindsNewPhotos() async throws {
        let camera = FakeCamera([file("DSCF0001.JPG", data: try jpeg(width: 300, height: 200))]), store = makeStore()
        store.openCamera(connected(camera), root: root)
        try await ready(store)
        camera.files.append(file("DSCF0002.JPG", data: try jpeg(width: 200, height: 300)))
        store.rescan()
        try await eventually { store.items.count == 2 }
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    func testAnEmptyOrUnwillingCameraSaysWhy() async throws {
        let store = makeStore(), unwilling = FakeCamera([])
        unwilling.error = .unopened("Busy.")
        for camera in [FakeCamera([]), unwilling] {
            store.openCamera(connected(camera), root: root)
            try await eventually { store.cameraOpening.notice != nil && store.progressFlow == nil }
            XCTAssertTrue(camera.isClosed)
            XCTAssertNil(store.camera)
            XCTAssertNil(store.sourceFolder)
        }
    }

    // MARK: A real camera

    /// Read only: nothing on the camera changes.
    func testARealCamera() async throws {
        guard ProcessInfo.processInfo.environment["LOUPPE_REAL_CAMERA"] == "1" else { throw XCTSkip("requires a camera on USB") }
        let cameras = ConnectedCamerasStore(finder: CameraFinder())
        cameras.start()
        try await eventually { !cameras.cameras.isEmpty }
        let store = makeStore(), start = Date()
        store.openCamera(try XCTUnwrap(cameras.cameras.first), root: root)
        try await ready(store)
        print("REAL CAMERA opened", store.items.count, "items in", Date().timeIntervalSince(start))
        XCTAssertFalse(store.items.isEmpty)
        XCTAssertTrue(store.items.allSatisfy { $0.captureDate != nil && $0.cameraModel != nil })
        let pipeline = ImagePipeline(testingDiskCacheRoot: root.appendingPathComponent("Thumbnails"))
        for item in store.items.filter(ImagePipeline.hasHeaderPreview).prefix(40) {
            let start = Date(), image = await pipeline.headerPreview(for: item)
            print("REAL SMALL PICTURE", item.displayName, image?.size ?? .zero, Date().timeIntervalSince(start))
        }
        for item in store.items.filter({ !$0.isVideo }).prefix(6) {
            let start = Date(), image = await pipeline.fullImage(for: item)
            print("REAL PREVIEW", item.displayName, image?.size ?? .zero, Date().timeIntervalSince(start))
            XCTAssertNotNil(image)
        }
        store.closeSession()
        try await eventually { store.sourceFolder == nil }
    }

    // MARK: Helpers

    private final class Order: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var values: [String] { lock.withLock { all } }
        func add(_ value: String) { lock.withLock { all.append(value) } }
    }

    private func file(_ name: String, _ text: String) -> FakeCameraFile { FakeCameraFile(name: name, data: Data(text.utf8)) }
    private func file(_ name: String, data: Data, asked: Asked = Asked()) -> FakeCameraFile {
        FakeCameraFile(name: name, data: data, beforeRead: { asked.add($0) })
    }
    private func connected(_ camera: FakeCamera) -> ConnectedCamera { ConnectedCamera(id: UUID(), name: "X-T50", key: "key") { camera } }
    private func sync(_ files: [FakeCameraFile], name: String = "X-T50") throws -> CameraStandIns.Result {
        try CameraStandIns.sync(files, name: name, key: "key", root: root)
    }
    private func places(_ result: CameraStandIns.Result) -> [String] { result.files.keys.sorted() }
    private nonisolated func place(_ folder: CameraFolder, _ name: String) -> URL { folder.url.appendingPathComponent("102_FUJI/" + name) }

    private func folder(_ files: [FakeCameraFile], capacity: Int64? = nil) throws -> CameraFolder {
        let result = try sync(files)
        let folder = try CameraFolder(url: result.folder, store: CameraStandIns.store(for: "key", root: root), files: result.files, capacity: capacity)
        folder.register()
        open.append(folder)
        return folder
    }

    private func identities(_ folder: URL) throws -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for place in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            var status = stat()
            guard lstat(folder.path + "/" + place, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { continue }
            result[place] = status.st_ino
        }
        return result
    }

    private func jpeg(width: Int, height: Int, camera: String = "X-T50", smallPicture: Bool = false) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for stripe in 0..<20 {
            context.setFillColor(red: CGFloat(stripe) / 20, green: 0.4, blue: 0.7, alpha: 1)
            context.fill(CGRect(x: stripe * width / 20, y: 0, width: width / 20, height: height * (stripe + 1) / 20))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:09:21 10:00:00", kCGImagePropertyExifColorSpace: 1],
            kCGImageDestinationEmbedThumbnail: smallPicture,
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Fujifilm's table, the preview, and noise where the sensor's data would be.
    private func raf(preview: Data, sensor: Int) -> Data {
        var data = Data("FUJIFILMCCD-RAW 0201".utf8)
        data.append(Data(count: 84 - data.count))
        let header = 148 + preview.count
        for value in [148, preview.count, header, 4096, header + 4096, sensor] { withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) } }
        data.append(Data(count: 148 - data.count))
        data.append(preview)
        data.append(Data(repeating: 1, count: 4096))
        data.append(Data(repeating: 9, count: sensor))
        return data
    }

    private func makeStore() -> SessionStore {
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                                 operationJournalDirectory: root.appendingPathComponent("Journals"), reviewDefaults: defaults, usageCountsSender: nil)
        store.announce = { _ in }
        return store
    }

    private func ready(_ store: SessionStore) async throws {
        try await eventually {
            if case .ready = store.phase { return !store.isFileOperationRunning && store.progressFlow == nil }
            return false
        }
    }

    private func eventually(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out", line: line)
        throw CancellationError()
    }
}
