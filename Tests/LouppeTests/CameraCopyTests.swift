import AppKit
import XCTest
@testable import Louppe

/// A camera that lists scripted files and may be unplugged, stall or fail.
struct FakeCameraFile: CameraFile {
    var storage = "SLOT 1/DCIM", folder = "102_FUJI"
    let name: String
    var data = Data()
    var modified: Date? = Date(timeIntervalSince1970: 1_790_000_000)
    var size: Int64 { Int64(data.count) }
    var beforeRead: @Sendable (Int64) async throws -> Void = { _ in }

    func read(at offset: Int64, count: Int) async throws -> Data {
        try await beforeRead(offset)
        return data.subdata(in: Int(offset)..<min(data.count, Int(offset) + count))
    }
}

@MainActor final class FakeCamera: CameraSource {
    var files: [FakeCameraFile]
    var error: CameraError?
    private(set) var isClosed = false
    init(_ files: [FakeCameraFile]) { self.files = files }

    func files(found: @escaping @MainActor (Int) -> Void) async throws -> [any CameraFile] {
        if let error { throw error }
        found(files.count)
        return files
    }
    func close() { isClosed = true }
}

@MainActor final class FakeCameraFinder: CameraFinding {
    private let names: [String]
    init(_ names: [String]) { self.names = names }
    func start(changed: @escaping @MainActor ([ConnectedCamera]) -> Void) {
        changed(names.map { ConnectedCamera(id: UUID(), name: $0) { FakeCamera([]) } })
    }
    func stop() {}
}

@MainActor final class CameraCopyTests: XCTestCase {
    private var root: URL!
    private var leftover: CameraCopyLeftover!
    private let suite = "CameraCopy.\(UUID())"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CameraCopy-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        leftover = CameraCopyLeftover(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    // MARK: Plan

    func testPlanKeepsCameraFoldersAndSkipsOnlyTheSameFile() throws {
        let files = [file("DSCF0001.RAF", "raw"), file("DSCF0001.JPG", "jpeg"), file("DSCF0002.JPG", "other")]
        try put("jpeg", at: "102_FUJI/DSCF0001.JPG", date: files[1].modified)
        let plan = CameraCopyPlan(files: files, destination: root)
        XCTAssertEqual(plan.steps.map { $0.folder + "/" + $0.file.name }, ["102_FUJI/DSCF0001.RAF", "102_FUJI/DSCF0002.JPG"])
        XCTAssertEqual(plan.alreadyThere, 1)
        XCTAssertEqual(plan.bytes, 8)
    }

    /// Cameras start again at 0001, and uncompressed RAWs are all the same size.
    func testAnotherShotWithTheSameNameAndSizeMovesItsWholePairAside() throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try put("raw", at: "102_FUJI/DSCF0001.RAF", date: old)
        let files = [file("DSCF0001.RAF", "RAW"), file("DSCF0001.JPG", "jpeg")]
        XCTAssertEqual(places(files), ["102_FUJI 2/DSCF0001.RAF", "102_FUJI 2/DSCF0001.JPG"])
        try put("RAW", at: "102_FUJI 2/DSCF0001.RAF", date: files[0].modified)
        XCTAssertEqual(places(files), ["102_FUJI 2/DSCF0001.JPG"])
    }

    func testAFileWithoutADateIsNeverTakenForTheOneThere() throws {
        try put("raw", at: "102_FUJI/DSCF0001.RAF", date: nil)
        var undated = file("DSCF0001.RAF", "raw")
        undated.modified = nil
        XCTAssertEqual(places([undated]), ["102_FUJI 2/DSCF0001.RAF"])
    }

    /// An X-T50 answers with UInt64.max seconds, which no file can keep.
    func testAnImpossibleCameraDateGivesWayToTheNextOne() {
        let taken = Date(timeIntervalSince1970: 1_797_000_000), broken = Date(timeIntervalSince1970: Double(UInt64.max))
        XCTAssertEqual(PTPFile.date(of: [broken, nil, taken]), taken)
        XCTAssertNil(PTPFile.date(of: [broken, Date(timeIntervalSince1970: 0), .init(timeIntervalSince1970: .nan)]))
    }

    /// Two cards may be listed as one, with the same folders and names.
    func testTwoCardsListedAsOneKeepEveryDifferentPhoto() {
        let files = [file("DSCF0001.RAF", "raw"), file("DSCF0001.JPG", "jpg"), file("DSCF0001.RAF", "RAW2"), file("DSCF0001.JPG", "JPG2")]
        XCTAssertEqual(places(files), ["102_FUJI/DSCF0001.RAF", "102_FUJI/DSCF0001.JPG", "102_FUJI 2/DSCF0001.RAF", "102_FUJI 2/DSCF0001.JPG"])
        XCTAssertEqual(places([files[0], files[1], files[0], files[1]]).count, 2, "a backup card")
    }

    func testTheBackupSlotIsCopiedOnceAndAnotherCardIsKept() {
        let first = file("DSCF0001.JPG", "one")
        var backup = first, other = file("DSCF0002.JPG", "two!")
        backup.storage = "SLOT 2/DCIM"
        other.storage = "SLOT 2/DCIM"
        let plan = CameraCopyPlan(files: [first, file("DSCF0002.JPG", "two"), backup, other], destination: root)
        XCTAssertEqual(plan.steps.map { $0.folder + "/" + $0.file.name },
                       ["102_FUJI/DSCF0001.JPG", "102_FUJI/DSCF0002.JPG", "102_FUJI 2/DSCF0002.JPG"])
        XCTAssertEqual(plan.alreadyThere, 0, "nothing is on the disk yet")
        XCTAssertEqual(plan.steps.map(\.spares.count), [1, 0, 0])
    }

    func testEverythingIsCopiedAndWhatCannotBeIsNamed() {
        var system = file("0000000", "log"), nested = file("store.db", "index")
        system.folder = ".fseventsd"
        nested.storage = "Card/.Spotlight-V100"
        var outside = file("DSCF0009.JPG", "x")
        outside.folder = "../elsewhere"
        let files = [file("DSCF0001.JPG", "a"), file("DSCF0001.WAV", "memo"), file("INDEX.DAT", "b"), file("EMPTY.CTG", ""), system, nested, file("CLIP.CRM", ""), file("EMPTY.JPG", ""), file("", "g"), file(".hidden.JPG", "c"),
                     file("CLIP.MOV", "d"), file("NOTES.TXT", "e"), outside, file("a/../../up.JPG", "f")]
        let plan = CameraCopyPlan(files: files, destination: root)
        XCTAssertEqual(plan.steps.map(\.file.name), ["DSCF0001.JPG", "DSCF0001.WAV", "INDEX.DAT", "CLIP.MOV", "NOTES.TXT"])
        XCTAssertEqual(plan.unusable, ["CLIP.CRM", "EMPTY.JPG", "?", "DSCF0009.JPG", "a/../../up.JPG"])
    }

    func testMirroredCardsCountEachFileOnTheDiskOnce() throws {
        let first = file("DSCF0001.JPG", "one")
        var backup = first
        backup.storage = "SLOT 2/DCIM"
        try put("one", at: "102_FUJI/DSCF0001.JPG", date: first.modified)
        XCTAssertEqual(CameraCopyPlan(files: [first, backup], destination: root).alreadyThere, 1)
    }

    // MARK: Copying

    func testCopiesBytesAndDatesAndLeavesNothingHidden() async throws { try await checkCopy(in: root) }

    /// The same on a real exFAT drive, where most cards and travel SSDs live.
    func testCopiesToAnExFATVolume() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LOUPPE_FILE_VOLUME_ROOT"], environment["LOUPPE_FILE_VOLUME_FS"] == "exfat",
              path.hasPrefix("/Volumes/Louppe") else { throw XCTSkip("requires a disposable mounted ExFAT volume") }
        let folder = URL(fileURLWithPath: path).appendingPathComponent("Camera-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(SourceOrganizationStorageSafety.detect(at: folder).fileSystemName, "exfat")
        try await checkCopy(in: folder)
    }

    private func checkCopy(in folder: URL) async throws {
        let big = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var movie = FakeCameraFile(name: "DSCF0003.MOV", data: big)
        movie.modified = Date(timeIntervalSince1970: 1_790_000_123.5)
        let files = [file("DSCF0001.RAF", "raw"), movie]
        let seen = Seen()
        let result = await CameraCopyWorker.copy(CameraCopyPlan(files: files, destination: folder), to: folder, leftover: leftover) { seen.add($0) }
        XCTAssertEqual(result.copied, 2)
        XCTAssertNil(result.error)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("102_FUJI/DSCF0003.MOV")), big)
        let date = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path + "/102_FUJI/DSCF0003.MOV")[.modificationDate] as? Date)
        XCTAssertEqual(date.timeIntervalSince1970, 1_790_000_123.5, accuracy: 2)
        XCTAssertEqual(visible(in: folder), ["102_FUJI/DSCF0001.RAF", "102_FUJI/DSCF0003.MOV"])
        XCTAssertEqual(seen.values, seen.values.sorted())
        XCTAssertEqual(seen.values.last, 9_000_004)
        XCTAssertNil(leftover.defaults.string(forKey: CameraCopyLeftover.key))

        let again = CameraCopyPlan(files: files, destination: folder)
        XCTAssertTrue(again.steps.isEmpty)
        XCTAssertEqual(again.alreadyThere, 2)

        // Another file takes the place after the plan was made.
        let late = file("DSCF0004.JPG", "camera")
        let plan = CameraCopyPlan(files: [late], destination: folder)
        let place = folder.appendingPathComponent("102_FUJI/DSCF0004.JPG")
        try Data("mine".utf8).write(to: place)
        let refused = await CameraCopyWorker.copy(plan, to: folder, leftover: leftover) { _ in }
        XCTAssertEqual(refused.failed, ["DSCF0004.JPG"])
        XCTAssertEqual(try Data(contentsOf: place), Data("mine".utf8))
        XCTAssertFalse(visible(in: folder).contains { $0.contains(".partial") })
    }

    func testUnpluggingEndsTheCopyAndTheNextOneContinues() async throws {
        var files = (1...4).map { file("DSCF000\($0).JPG", "photo \($0)") }
        files[2].beforeRead = { _ in throw CameraError.disconnected }
        let first = await copy(files)
        XCTAssertEqual(first.copied, 2)
        XCTAssertEqual(first.error as? CameraError, .disconnected)
        XCTAssertEqual(visible(in: root).count, 2)
        files[2].beforeRead = { _ in }
        let second = await copy(files)
        XCTAssertEqual(second.copied, 2)
        XCTAssertNil(second.error)
        XCTAssertEqual(visible(in: root).count, 4)
    }

    func testOneBadFileDoesNotStopTheRest() async throws {
        var files = (1...3).map { file("DSCF000\($0).JPG", "photo \($0)") }
        files[1].beforeRead = { _ in throw CameraError.refused("bad sector") }
        let result = await copy(files)
        XCTAssertEqual(result.copied, 2)
        XCTAssertEqual(result.failed, ["DSCF0002.JPG"])
        XCTAssertEqual(visible(in: root), ["102_FUJI/DSCF0001.JPG", "102_FUJI/DSCF0003.JPG"])
    }

    func testAFolderThatDisappearsEndsTheCopy() async throws {
        let folder = root.appendingPathComponent("Shoot"), moved = root.appendingPathComponent("Moved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var files = (1...3).map { file("DSCF000\($0).JPG", "photo \($0)") }
        files[1].beforeRead = { _ in try FileManager.default.moveItem(at: folder, to: moved) }
        let result = await CameraCopyWorker.copy(CameraCopyPlan(files: files, destination: folder), to: folder, leftover: leftover) { _ in }
        XCTAssertEqual(result.copied, 1)
        XCTAssertTrue(result.error is DurableFileIO.DestinationChanged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAHiddenFileFromACrashIsRemovedByTheNextCopy() async throws {
        try put("half", at: "102_FUJI/.louppe-camera-x.partial", date: nil)
        leftover.remember(URL(fileURLWithPath: "/Volumes/Elsewhere/.louppe-camera-y.partial"))
        leftover.remember(root.appendingPathComponent("102_FUJI/.louppe-camera-x.partial"))
        _ = await copy([file("DSCF0001.JPG", "a")])
        XCTAssertEqual(visible(in: root), ["102_FUJI/DSCF0001.JPG"])
        XCTAssertEqual(leftover.defaults.stringArray(forKey: CameraCopyLeftover.key), ["/Volumes/Elsewhere/.louppe-camera-y.partial"])
    }

    func testTheSecondCardStepsInForAnUnreadableFile() async throws {
        var first = file("DSCF0001.JPG", "photo"), second = first
        first.beforeRead = { _ in throw CameraError.refused("bad sector") }
        second.storage = "SLOT 2/DCIM"
        let result = await copy([first, second])
        XCTAssertEqual(result.copied, 1)
        XCTAssertNil(result.error)
        XCTAssertEqual(visible(in: root), ["102_FUJI/DSCF0001.JPG"])
    }

    /// A camera that counts in 32 bits would repeat the start of a long clip after 4 GB.
    func testALongClipThatStartsOverIsRefusedBeforeCopying() async throws {
        struct LongClip: CameraFile {
            let storage = "", folder = "100", name = "LONG.MOV", modified: Date? = Date(timeIntervalSince1970: 1_790_000_000)
            var size: Int64 = 5 << 30
            func read(at offset: Int64, count: Int) async throws -> Data { Data(repeating: UInt8(truncatingIfNeeded: UInt32(truncatingIfNeeded: offset) >> 22), count: count) }
        }
        let result = await CameraCopyWorker.copy(CameraCopyPlan(files: [LongClip()], destination: root), to: root, leftover: leftover) { _ in }
        XCTAssertEqual(result.failed, ["LONG.MOV"])
        XCTAssertEqual(visible(in: root), [])
        let unknown = CameraCopyPlan(files: [LongClip(size: Int64(UInt32.max)), LongClip(size: .max)], destination: root)
        XCTAssertEqual(unknown.unusable, ["LONG.MOV", "LONG.MOV"])
    }

    // MARK: In the app

    func testTheStoreCopiesLocksAndOpensTheFolder() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let source = try fixture.readyStore(count: 2), store = fixture.store()
        store.cameraCopy.leftover = leftover
        let gate = Gate()
        let camera = FakeCamera(try source.items.map {
            var file = FakeCameraFile(name: $0.primaryURL.lastPathComponent, data: try Data(contentsOf: $0.primaryURL))
            file.beforeRead = { _ in await gate.wait() }
            return file
        })
        store.copyPhotos(from: ConnectedCamera(id: UUID(), name: "X-T50") { camera }, to: root)
        XCTAssertEqual(store.activeFileOperation, .cameraCopy)
        XCTAssertTrue(store.isProgressFlowLocking)
        XCTAssertEqual(store.progressPanelState?.headline, L10n.text("Reading “\("X-T50")”…"))
        try await eventually { if case .copying = store.cameraCopy.phase { true } else { false } }
        XCTAssertEqual(store.progressPanelState?.headline, L10n.text("Copying from “\("X-T50")”…"))
        gate.open()
        try await eventually { if case .ready = store.phase { true } else { false } }
        XCTAssertEqual(store.sourceFolder?.standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertNil(store.activeFileOperation)
        XCTAssertFalse(store.isProgressFlowLocking)
        XCTAssertNil(store.cameraCopy.notice)
        XCTAssertTrue(camera.isClosed)
        _ = await store.saveSessionForTermination()
    }

    func testStopActsAtOnceAndSaysWhatIsThere() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.cameraCopy.leftover = leftover
        store.announce = { _ in }
        var files = [file("DSCF0001.JPG", "a"), file("DSCF0002.JPG", "b")]
        files[1].beforeRead = { _ in try await Task.sleep(for: .seconds(60)) }
        let camera = FakeCamera(files), root = root!
        store.copyPhotos(from: ConnectedCamera(id: UUID(), name: "X-T50") { camera }, to: root)
        try await eventually { self.visible(in: root).contains("102_FUJI/DSCF0001.JPG") && self.visible(in: root).count == 2 }
        store.progressPanelState?.stop?.action()
        try await eventually { store.activeFileOperation == nil }
        XCTAssertEqual(visible(in: root), ["102_FUJI/DSCF0001.JPG"])
        let notice = try XCTUnwrap(store.cameraCopy.notice)
        XCTAssertEqual(notice.folder, root)
        XCTAssertTrue(notice.message.hasPrefix(L10n.text("Copying from “\("X-T50")” was stopped.")), notice.message)
        XCTAssertTrue(notice.message.contains(L10n.plural("%@ of %lld files", 2, arguments: [L10n.number(1)])), notice.message)
        XCTAssertNil(store.sourceFolder)
        XCTAssertTrue(camera.isClosed)
    }

    func testAnEmptyOrUnreadableCameraSaysSo() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.announce = { _ in }
        for error in [nil, CameraError.noAnswer] {
            let camera = FakeCamera([])
            camera.error = error
            store.copyPhotos(from: ConnectedCamera(id: UUID(), name: "X-T50") { camera }, to: root)
            try await eventually { store.activeFileOperation == nil }
            let notice = try XCTUnwrap(store.cameraCopy.notice)
            XCTAssertNil(notice.folder)
            XCTAssertTrue(notice.message.contains(error?.localizedDescription ?? L10n.text("“\("X-T50")” has no photos or videos to copy.")))
            XCTAssertTrue(camera.isClosed)
        }
        XCTAssertEqual(visible(in: root), [])
    }

    /// Opt-in: LOUPPE_REAL_CAMERA=1 with a camera on the cable. Copies its first six files, stops a
    /// second copy in the middle of a file, and only reads.
    func testARealCamera() async throws {
        guard ProcessInfo.processInfo.environment["LOUPPE_REAL_CAMERA"] == "1" else { throw XCTSkip("requires a camera on USB") }
        let store = ConnectedCamerasStore(finder: CameraFinder())
        store.start()
        defer { store.stop() }
        try await eventually { !store.cameras.isEmpty }
        let source = try XCTUnwrap(store.cameras.first).connect()
        let all = try await source.files { _ in }
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(all.allSatisfy { $0.modified != nil && $0.size > 0 && !$0.folder.isEmpty })
        let files = Array(all.prefix(6)), plan = CameraCopyPlan(files: files, destination: root)
        let start = Date()
        let result = await CameraCopyWorker.copy(plan, to: root, leftover: leftover) { _ in }
        print("REAL CAMERA \(all.count) files, \(Double(plan.bytes) / 1e6 / Date().timeIntervalSince(start)) MB/s,", visible(in: root))
        XCTAssertNil(result.error)
        XCTAssertEqual(result.copied, 6)
        XCTAssertEqual(CameraCopyPlan(files: files, destination: root).alreadyThere, 6)
        for path in visible(in: root) {
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(root.appendingPathComponent(path) as CFURL, nil))
            XCTAssertNotNil(CGImageSourceCopyPropertiesAtIndex(image, 0, nil), path)
        }
        source.close()

        let again = try XCTUnwrap(store.cameras.first).connect(), other = root.appendingPathComponent("Stopped")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let more = CameraCopyPlan(files: try await again.files { _ in }, destination: other), leftover = leftover!
        let task = Task { await CameraCopyWorker.copy(more, to: other, leftover: leftover) { _ in } }
        try await Task.sleep(for: .seconds(4))
        let stop = Date()
        task.cancel()
        let stopped = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(stop), 0.5)
        XCTAssertTrue(stopped.isStopped)
        XCTAssertEqual(visible(in: other).count, stopped.copied)
        again.close()
    }

    /// Copying again would never bring these, so the notice points to a card reader instead.
    func testAFileTheCameraCannotGiveIsNamedWithItsRemedy() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.cameraCopy.leftover = leftover
        store.announce = { _ in }
        store.copyPhotos(from: ConnectedCamera(id: UUID(), name: "X-T50") { FakeCamera([self.file("A.JPG", "a"), self.file("B.JPG", "")]) }, to: root)
        try await eventually { store.activeFileOperation == nil }
        let message = try XCTUnwrap(store.cameraCopy.notice?.message)
        XCTAssertTrue(message.contains(L10n.text("Louppe can’t copy these from the camera: \("B.JPG"). Copy them with a card reader.")), message)
        XCTAssertFalse(message.contains(L10n.text("Copy to the same folder again to get the rest.")), message)
        XCTAssertEqual(visible(in: root), ["102_FUJI/A.JPG"])
    }

    // MARK: Helpers

    private func file(_ name: String, _ text: String) -> FakeCameraFile { FakeCameraFile(name: name, data: Data(text.utf8)) }

    private func places(_ files: [FakeCameraFile]) -> [String] {
        CameraCopyPlan(files: files, destination: root).steps.map { $0.folder + "/" + $0.file.name }
    }

    private func copy(_ files: [FakeCameraFile]) async -> CameraCopyResult {
        await CameraCopyWorker.copy(CameraCopyPlan(files: files, destination: root), to: root, leftover: leftover) { _ in }
    }

    private func put(_ text: String, at place: String, date: Date?) throws {
        let url = root.appendingPathComponent(place)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }

    /// Every file, hidden ones too.
    private func visible(in folder: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).filter { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.path + "/" + path, isDirectory: &isFolder) && !isFolder.boolValue
                && !(path as NSString).lastPathComponent.hasPrefix("._")
        }.sorted()
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { throw CameraError.noAnswer }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int64] = []
    func add(_ value: Int64) { lock.withLock { all.append(value) } }
    var values: [Int64] { lock.withLock { all } }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    func open() { lock.withLock { isOpen = true } }
    func wait() async { while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(5)) } }
}
