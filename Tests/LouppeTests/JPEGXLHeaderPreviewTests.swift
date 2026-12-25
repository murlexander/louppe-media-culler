import AppKit
import Compression
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// The camera preview in a JPEG XL header: Gallery's stand-in until a thumbnail or Fit arrives.
@MainActor
final class JPEGXLHeaderPreviewTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/private/tmp/louppe-jxl-header-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        FullImageView.fitRequestTimingForTesting = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Reading

    func testRealFileMatchesItsDecodedPhoto() throws {
        let url = Self.fixture
        let preview = try XCTUnwrap(JPEGXLHeaderPreview.image(url: url))
        let photo = try XCTUnwrap(ImagePipeline.decodeImage(url: url, maxPixel: ImagePipeline.thumbPixelSize))
        XCTAssertEqual(photo.width, 160)
        XCTAssertEqual(photo.height, 240)
        XCTAssertEqual(preview.size.width / preview.size.height, 160.0 / 240, accuracy: 1e-9)
        XCTAssertEqual(try corners(preview), try corners(NSImage(cgImage: photo, size: .zero)))
    }

    func testCodestreamHeaders() {
        // From cjxl: both a stored ratio and an orientation, then a small square file.
        for (bytes, photo) in [
            ([0xff, 0x0a, 0xfa, 0xa0, 0x04, 0x91], JPEGXLHeaderPreview.Photo(width: 7728, height: 5152, orientation: 1)),
            ([0xff, 0x0a, 0xfa, 0x18, 0xb4, 0x40, 0x4c], JPEGXLHeaderPreview.Photo(width: 1200, height: 800, orientation: 6)),
        ] as [([UInt8], JPEGXLHeaderPreview.Photo)] {
            XCTAssertEqual(JPEGXLHeaderPreview.codestreamPhoto(Data(bytes)), photo)
            for count in 0..<5 { XCTAssertNil(JPEGXLHeaderPreview.codestreamPhoto(Data(bytes.prefix(count)))) }
        }
        XCTAssertNil(JPEGXLHeaderPreview.codestreamPhoto(Data([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0])))
    }

    func testEveryShapeAndOrientationKeepsThePhotosShapeAndCorners() throws {
        // Top left, top right, bottom left, bottom right as displayed, per Exif orientation.
        let displayed = ["RGBY", "GRYB", "YBGR", "BYRG", "RBGY", "BRYG", "YGBR", "GYRB"]
        for (width, height) in [(6000, 4000), (4000, 3000), (6000, 3375), (4000, 4000), (4000, 6000), (3000, 4000), (7728, 5152)] {
            for orientation in 1...8 {
                var file = Synthetic(width: width, height: height)
                file.orientation = orientation
                let name = "\(width) × \(height), orientation \(orientation)"
                let preview = try XCTUnwrap(read(file), name)
                let shape = Double(width) / Double(height)
                XCTAssertEqual(preview.size.width / preview.size.height, orientation >= 5 ? 1 / shape : shape, accuracy: 1e-9, name)
                XCTAssertEqual(try corners(preview), displayed[orientation - 1], name)
            }
        }
    }

    func testBoxLayouts() throws {
        for change: (inout Synthetic) -> Void in [
            { $0.compressesExif = true }, { $0.usesLongSizes = true }, { $0.exifFollowsCodestream = true }, { $0.splitsCodestream = true },
        ] {
            var file = Synthetic(width: 6000, height: 4000)
            change(&file)
            XCTAssertEqual(try corners(try XCTUnwrap(read(file))), "RGBY")
        }
    }

    func testShowsNothingWhenTheHeaderDoesNotSettleShapeOrOrientation() throws {
        let cases: [(String, (inout Synthetic) -> Void)] = [
            ("cropped by an editor", { $0.exifWidth = 6000; $0.width = 5000 }),
            ("turned by an editor", { $0.exifOrientation = 6 }),
            ("a picture where the bars belong", { $0.preview = Synthetic.preview(width: 4000, height: 3000) }),
            ("unknown colors", { $0.colorSpace = 65535 }),
            ("no preview", { $0.preview = nil }),
            ("half a preview", { $0.preview = $0.preview!.prefix($0.preview!.count / 2) }),
            ("not a JPEG", { $0.preview = Data(repeating: 7, count: 900) }),
            ("a preview past the end", { $0.previewLength = 4_000_000_000 }),
            ("a huge preview", { $0.preview = Synthetic.preview(width: 6000, height: 4000, canvas: (5000, 3750)) }),
        ]
        XCTAssertNotNil(try read(Synthetic(width: 6000, height: 4000)))
        for (name, change) in cases {
            var file = Synthetic(width: 6000, height: 4000)
            change(&file)
            XCTAssertNil(try read(file), name)
        }
        let whole = Synthetic(width: 6000, height: 4000).data
        for data in [Data(), Data([0xff, 0x0a]), whole.dropFirst(12), Synthetic.preview(width: 4, height: 3)] {
            XCTAssertNil(try read(data))
        }
    }

    func testDamagedHeadersNeverCrash() throws {
        var random = SeededGenerator(state: 24)
        for compressed in [false, true] {
            var file = Synthetic(width: 6000, height: 4000)
            file.compressesExif = compressed
            let whole = file.data
            for _ in 0..<400 {
                var bytes = [UInt8](whole)
                // Mostly in the boxes, the codestream header and the directories.
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    bytes[Int.random(in: 0..<(Bool.random(using: &random) ? 260 : bytes.count), using: &random)] = .random(in: 0...255, using: &random)
                }
                if Bool.random(using: &random) { bytes.removeLast(Int.random(in: 0..<bytes.count, using: &random)) }
                if let image = try read(Data(bytes)) { XCTAssertGreaterThan(image.size.width * image.size.height, 0) }
            }
        }
    }

    func testPipelineReadsOnlyTheScannedJPEGXLFileAndKeepsNothing() async throws {
        let pipeline = ImagePipeline(testingDiskCacheRoot: root.appendingPathComponent("cache"))
        let photo = try item(Synthetic(width: 6000, height: 4000), "photo.jxl")
        let preview = await pipeline.headerPreview(for: photo)
        XCTAssertNotNil(preview)
        XCTAssertNil(pipeline.cachedThumbnail(for: photo))
        XCTAssertNil(pipeline.cachedFullImage(for: photo))
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail + pipeline.sourceDecodesForTesting.full, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("cache").path), [])

        let other = await pipeline.headerPreview(for: try item(Synthetic(width: 6000, height: 4000), "photo.heic"))
        XCTAssertNil(other)
        // Another file under the scanned name is another photo.
        try Synthetic(width: 6000, height: 4000).data.write(to: photo.primaryURL)
        let replaced = await pipeline.headerPreview(for: photo)
        XCTAssertNil(replaced)
    }

    // MARK: Gallery

    func testStandsInAtOnceAndGivesWayWithoutMoving() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .milliseconds(50))
        let gate = Gate()
        defer { gate.open() }
        let pipeline = pipeline(gate)
        for (size, name) in [((6000, 4000), "landscape"), ((4000, 6000), "portrait")] {
            try await Task.sleep(for: .milliseconds(80))
            let photo = try item(Synthetic(width: size.0, height: size.1, solid: .red), "\(name).jxl")
            gate.sharpSize = size
            let gallery = mount(photo, pipeline)
            defer { gallery.close() }
            try await gallery.shows("red")
            let standIn = try gallery.pictureFrame()
            XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 0, "the stand-in must not decode the photo a second time")
            gate.open()
            try await gallery.shows("white")
            let sharp = try gallery.pictureFrame()
            XCTAssertEqual(standIn, sharp, "\(name) must not move or change shape")
            gate.close()
        }
    }

    func testThumbnailsReplaceIt() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 300_000_000, isolatedStepInterval: .milliseconds(1))
        let gate = Gate()
        defer { gate.open() }
        let first = pipeline(gate)
        let photo = try item(Synthetic(width: 6000, height: 4000, solid: .red), "photo.jxl")
        let gallery = mount(photo, first)
        try await gallery.shows("red")
        try await gallery.shows("blue")
        gallery.close()
        await first.waitForPendingDiskWrites()

        // Once the thumbnail is on disk the header isn't used, even before memory has it.
        let second = pipeline(gate)
        let fromHeader = await second.headerPreview(for: photo)
        XCTAssertNil(fromHeader)
        let reopened = mount(photo, second)
        defer { reopened.close() }
        try await reopened.shows("blue")
        XCTAssertEqual(second.sourceDecodesForTesting.thumbnail, 0)
    }

    func testALateReadNeverShowsThePreviousPhoto() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .zero)
        let gate = Gate(), reads = Gate()
        defer { gate.open(); reads.open() }
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        // The same relative name in two folders, as after opening another one.
        let old = try item(Synthetic(width: 6000, height: 4000, solid: .red), "photo.jxl", folder: "old")
        let new = try item(Synthetic(width: 6000, height: 4000, solid: .green), "photo.jxl", folder: "new")
        let gallery = mount(old, pipeline)
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return reads.waiting == 1 }
        gallery.show(new)
        gallery.layout()
        // Only the old read ends; the new one is still held.
        reads.letOnePass()
        try await waitUntil { gallery.layout(); return reads.waiting == 2 }
        for _ in 0..<20 {
            gallery.layout()
            XCTAssertEqual(gallery.color, "empty")
            try await Task.sleep(for: .milliseconds(10))
        }
        reads.open()
        try await gallery.shows("green")
        // A photo without a preview keeps nothing of the one before it.
        var plain = Synthetic(width: 6000, height: 4000)
        plain.preview = nil
        gallery.show(try item(plain, "plain.jxl"))
        gallery.layout()
        XCTAssertEqual(gallery.color, "empty")
        try await Task.sleep(for: .milliseconds(150))
        gallery.layout()
        XCTAssertEqual(gallery.color, "empty")
    }

    func testPhotosLeftBeforeTheirTurnAreNotRead() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .zero)
        let gate = Gate(), reads = Gate()
        defer { gate.open(); reads.open() }
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        let photos = try ["a", "b", "c", "d"].map {
            try item(Synthetic(width: 6000, height: 4000, solid: $0 == "d" ? .green : .red), "\($0).jxl")
        }
        let gallery = mount(photos[0], pipeline)
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return reads.waiting == 1 }
        for photo in photos.dropFirst() {
            gallery.show(photo)
            gallery.layout()
            // Long enough for each to queue its read behind the held one.
            try await Task.sleep(for: .milliseconds(100))
        }
        reads.open()
        try await gallery.shows("green")
        XCTAssertEqual(reads.passed, 2)
    }

    /// The first photo's drive is asleep; the next photo's thumbnail is on this Mac.
    func testAThumbnailOnDiskNeverWaitsForAnotherPhotosHeader() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 1_000_000_000, isolatedStepInterval: .zero)
        let gate = Gate(), reads = Gate()
        defer { gate.open(); reads.open() }
        let asleep = try item(Synthetic(width: 6000, height: 4000, solid: .red), "asleep.jxl")
        let known = try item(Synthetic(width: 6000, height: 4000, solid: .red), "known.jxl")
        let writer = pipeline(gate)
        _ = await writer.thumbnail(for: known)
        await writer.waitForPendingDiskWrites()

        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        let gallery = mount(asleep, pipeline)
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return reads.waiting == 1 }
        gallery.show(known)
        try await waitUntil {
            gallery.layout()
            let color = gallery.color
            XCTAssertNotEqual(color, "red", "the thumbnail on disk wins")
            return color == "blue"
        }
        XCTAssertEqual(reads.passed, 0, "the first read must still be held")
        let answered = await pipeline.headerPreview(for: known)
        XCTAssertNil(answered, "the disk check must not wait for the held read either")
        reads.open()
        try await Task.sleep(for: .milliseconds(150))
        gallery.layout()
        XCTAssertEqual(gallery.color, "blue")
        XCTAssertEqual(reads.passed, 1)
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 0)
    }

    func testKeyRepeatShowsEachStandInAndStartsNoDecode() async throws {
        try requireScreen()
        // Every step counts as key repeat, and nothing that waits for a rest starts.
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .seconds(60))
        let gate = Gate()
        defer { gate.open() }
        let pipeline = pipeline(gate)
        let photos = try (0..<6).map {
            try item(Synthetic(width: 6000, height: 4000, solid: $0.isMultiple(of: 2) ? .red : .green), "step-\($0).jxl")
        }
        let gallery = mount(photos[0], pipeline)
        defer { gallery.close() }
        try await gallery.shows("red")
        for (index, photo) in photos.enumerated().dropFirst() {
            gallery.show(photo)
            gallery.layout()
            XCTAssertEqual(gallery.color, "empty", "a step must drop the previous photo's stand-in")
            try await gallery.shows(index.isMultiple(of: 2) ? "red" : "green")
        }
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 0)
        XCTAssertEqual(pipeline.sourceDecodesForTesting.full, 1, "only the first photo's, which was no key repeat")
    }

    func testHoldingAnArrowOnASleepingDriveReadsOnlyThePhotoOnScreen() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .seconds(60))
        let gate = Gate(), reads = Gate()
        defer { gate.open(); reads.open() }
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        let photos = try (0..<30).map {
            try item(Synthetic(width: 6000, height: 4000, solid: $0 == 29 ? .green : .red), "held-\($0).jxl")
        }
        let gallery = mount(photos[0], pipeline)
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return reads.waiting == 1 }
        var ahead: Task<Void, Never>?
        for (index, photo) in photos.enumerated().dropFirst() {
            ahead?.cancel()
            ahead = pipeline.prefetchHeaderPreviews(for: Array(photos[index..<min(index + 3, photos.count)]))
            gallery.show(photo)
            gallery.layout()
            try await Task.sleep(for: .milliseconds(33))
            XCTAssertLessThanOrEqual(pipeline.headerPreviewRequestsForTesting, 2, "step \(index)")
        }
        // The first read still runs; of the rest only the photo on screen waits.
        try await waitUntil { gallery.layout(); return pipeline.headerPreviewRequestsForTesting == 2 }
        XCTAssertEqual(reads.waiting, 1)
        reads.open()
        try await gallery.shows("green")
        XCTAssertEqual(reads.passed, 2)
        XCTAssertEqual(pipeline.headerPreviewRequestsForTesting, 0)
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 0)
        XCTAssertEqual(pipeline.sourceDecodesForTesting.full, 1)
    }

    /// The zoom control shows no percentage before Fit is ready, so the stand-in doesn't open the file for it.
    func testScaleIsMeasuredOnceThePhotoIsSharp() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .zero)
        let gate = Gate()
        defer { gate.open() }
        gate.sharpSize = (1600, 2400)
        let gallery = mount(try fixtureItem(), pipeline(gate))
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return gallery.color != "empty" }
        try await Task.sleep(for: .milliseconds(200))
        gallery.layout()
        XCTAssertEqual(gallery.scales, [])
        gate.open()
        try await waitUntil { gallery.layout(); return !gallery.scales.isEmpty }
        XCTAssertEqual(gallery.color, "white")
    }

    /// Its thumbnail settles the scale, which turns the zoom slider on before the photo is sharp.
    func testScaleIsMeasuredOnceTheThumbnailShows() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 300_000_000, isolatedStepInterval: .milliseconds(1))
        let gate = Gate()
        defer { gate.open() }
        let gallery = mount(try fixtureItem(), pipeline(gate))
        defer { gallery.close() }
        try await waitUntil { gallery.layout(); return gallery.color != "empty" }
        XCTAssertEqual(gallery.scales, [])
        try await gallery.shows("blue")
        try await waitUntil { gallery.layout(); return !gallery.scales.isEmpty }
        XCTAssertEqual(gallery.color, "blue", "the photo is still not sharp")
    }

    /// The next photos' stand-ins are read ahead, so no empty frame shows between two photos.
    func testAStepShowsItsStandInInTheSameFrame() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .seconds(60))
        let gate = Gate(), reads = Gate()
        defer { gate.open() }
        reads.open()
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        var plain = Synthetic(width: 6000, height: 4000)
        plain.preview = nil
        let photos = try (0..<6).map {
            try item($0 == 4 ? plain : Synthetic(width: 6000, height: 4000, solid: $0.isMultiple(of: 2) ? .red : .green), "ahead-\($0).jxl")
        }
        let gallery = mount(photos[0], pipeline)
        defer { gallery.close() }
        for (index, photo) in photos.enumerated() {
            let expected = index == 4 ? "empty" : index.isMultiple(of: 2) ? "red" : "green"
            gallery.show(photo)
            gallery.layout()
            if index > 0 { XCTAssertEqual(gallery.color, expected, "photo \(index), first frame") }
            await pipeline.prefetchHeaderPreviews(for: Array(photos[index..<min(index + 3, 6)]))?.value
            try await gallery.shows(expected)
            for _ in 0..<5 {
                gallery.layout()
                XCTAssertEqual(gallery.color, expected, "photo \(index)")
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        XCTAssertEqual(reads.passed, 6, "each header is read once")
        XCTAssertEqual(photos.filter { pipeline.cachedHeaderPreview(for: $0) != nil }.map(\.id), ["ahead-5.jxl"], "only the window is kept")
        XCTAssertEqual(pipeline.sourceDecodesForTesting.thumbnail, 0)
    }

    func testADroppedWindowKeepsNothing() async throws {
        let gate = Gate(), reads = Gate()
        defer { gate.open(); reads.open() }
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        let photos = try (0..<2).map { try item(Synthetic(width: 6000, height: 4000, solid: .red), "dropped-\($0).jxl") }
        let window = pipeline.prefetchHeaderPreviews(for: photos)
        try await waitUntil { reads.waiting == 1 }
        window?.cancel()
        XCTAssertNil(pipeline.prefetchHeaderPreviews(for: []))
        reads.open()
        try await waitUntil { pipeline.headerPreviewRequestsForTesting == 0 }
        await window?.value
        XCTAssertEqual(reads.passed, 1)
        XCTAssertTrue(photos.allSatisfy { pipeline.cachedHeaderPreview(for: $0) == nil })
    }

    func testTheSessionReadsStandInsAheadInTheDirectionOfTravel() async throws {
        let suite = "louppe-stand-ins-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SessionStore(reviewDefaults: defaults)
        defer { store.phase = .welcome; defaults.removePersistentDomain(forName: suite) }
        store.items = try (0..<9).map { try item(Synthetic(width: 6000, height: 4000, solid: .red), "s\($0).jxl") }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        let kept = { store.items.indices.filter { ImagePipeline.shared.cachedHeaderPreview(for: store.items[$0]) != nil } }
        store.setIndex(2)
        store.goNext()
        try await waitUntil { kept() == [3, 4, 5] }
        store.goNext()
        store.goPrevious()
        try await waitUntil { kept() == [1, 2, 3] }
        store.zoomMode = .actual
        XCTAssertEqual(kept(), [], "100% shows no stand-in")
        store.zoomMode = .fit
        try await waitUntil { kept() == [1, 2, 3] }
        store.viewMode = .grid
        XCTAssertEqual(kept(), [])
    }

    /// The photo's decode starts at the press, and its stand-in still comes first.
    func testAJumpReadsTheStandInWhileThePhotoDecodes() async throws {
        let suite = "louppe-stand-ins-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SessionStore(reviewDefaults: defaults)
        let gate = Gate(), prefix = root.path
        ImagePipeline.shared.beforeFullDecodeForTesting = { if $0.path.hasPrefix(prefix) { gate.wait() } }
        defer {
            gate.open()
            store.phase = .welcome
            ImagePipeline.shared.beforeFullDecodeForTesting = nil
            defaults.removePersistentDomain(forName: suite)
        }
        store.items = try (0..<20).map { try item(Synthetic(width: 6000, height: 4000, solid: .red), "j\($0).jxl") }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.setIndex(12)
        let photo = store.items[12]
        // The main thread is blocked, so no view has asked.
        for _ in 0..<2_000 where gate.waiting == 0 || ImagePipeline.shared.cachedHeaderPreview(for: photo) == nil { usleep(1_000) }
        XCTAssertEqual(gate.waiting, 1)
        XCTAssertNotNil(ImagePipeline.shared.cachedHeaderPreview(for: photo))
    }

    func testActualSizeNeverShowsIt() async throws {
        try requireScreen()
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 30_000_000_000, isolatedStepInterval: .zero)
        let gate = Gate(), reads = Gate()
        reads.open()
        defer { gate.open() }
        let pipeline = pipeline(gate)
        pipeline.beforeHeaderPreviewForTesting = { _ in reads.wait() }
        let photo = try item(Synthetic(width: 6000, height: 4000, solid: .red), "photo.jxl")
        let gallery = mount(photo, pipeline)
        defer { gallery.close() }
        try await gallery.shows("red")
        gallery.show(photo, zoom: .actual)
        try await waitUntil { gallery.layout(); return gallery.color != "red" }
        gallery.show(try item(Synthetic(width: 6000, height: 4000, solid: .red), "next.jxl"), zoom: .actual)
        try await waitUntil { gallery.layout(); return gate.waiting == 2 }
        try await Task.sleep(for: .milliseconds(150))
        gallery.layout()
        XCTAssertNotEqual(gallery.color, "red")
        XCTAssertEqual(reads.passed, 1)
    }

    // MARK: Helpers

    private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ModernImages/portrait-preview.jxl")

    private func fixtureItem() throws -> PhotoItem {
        let url = root.appendingPathComponent("measured.jxl")
        try FileManager.default.copyItem(at: Self.fixture, to: url)
        return PhotoItem(primaryFile: PhotoFile(id: "measured.jxl", url: url, captureDate: nil, cameraModel: nil, lensModel: nil,
                                                fileSize: 1, scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
    }

    private func requireScreen() throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
    }

    private func read(_ file: Synthetic) throws -> NSImage? { try read(file.data) }

    private func read(_ data: Data) throws -> NSImage? {
        let url = root.appendingPathComponent("header.jxl")
        try data.write(to: url)
        return JPEGXLHeaderPreview.image(url: url)
    }

    private func item(_ file: Synthetic, _ name: String, folder: String = "photos") throws -> PhotoItem {
        let url = root.appendingPathComponent(folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.data.write(to: url)
        return PhotoItem(primaryFile: PhotoFile(id: name, url: url, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1,
                                                scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
    }

    /// Fit is white and waits for the gate; a thumbnail is blue and may wait too.
    private func pipeline(_ gate: Gate, holdsThumbnails: Bool = false) -> ImagePipeline {
        ImagePipeline(testingDiskCacheRoot: root.appendingPathComponent("cache")) { _, bound in
            let isThumbnail = bound != ImagePipeline.fullPixelSize
            if !isThumbnail || holdsThumbnails { gate.wait() }
            if isThumbnail { return Synthetic.solid(.blue, width: 320, height: 213) }
            return Synthetic.solid(.white, width: gate.sharpSize.0 / 10, height: gate.sharpSize.1 / 10)
        }
    }

    private func mount(_ photo: PhotoItem, _ pipeline: ImagePipeline) -> MountedGallery { MountedGallery(photo, pipeline) }

    /// The colors of the four quarters, top left to bottom right.
    private func corners(_ image: NSImage) throws -> String {
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        let (right, bottom) = (bitmap.pixelsWide - 3, bitmap.pixelsHigh - 3)
        return try [(2, 2), (right, 2), (2, bottom), (right, bottom)].map { x, y in
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
            return switch (color.redComponent > 0.5, color.greenComponent > 0.4, color.blueComponent > 0.5) {
            case (true, false, false): "R"
            case (false, true, false): "G"
            case (false, false, true): "B"
            case (true, true, false): "Y"
            default: "?"
            }
        }.joined()
    }
}

@MainActor
private final class MountedGallery {
    private let pipeline: ImagePipeline
    private let host: NSHostingView<FullImageView>
    private let window: NSWindow
    private let measured = Measured()
    var scales: [CGFloat] { measured.scales }

    init(_ photo: PhotoItem, _ pipeline: ImagePipeline) {
        self.pipeline = pipeline
        host = NSHostingView(rootView: Self.view(photo, .fit, pipeline, measured))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        layout()
    }

    func show(_ photo: PhotoItem, zoom: ZoomMode = .fit) { host.rootView = Self.view(photo, zoom, pipeline, measured) }
    func layout() { host.layoutSubtreeIfNeeded() }
    func close() { window.orderOut(nil); window.contentView = nil; window.close() }

    private static func view(_ photo: PhotoItem, _ zoom: ZoomMode, _ pipeline: ImagePipeline, _ measured: Measured) -> FullImageView {
        FullImageView(item: photo, zoomMode: .constant(zoom), actualSizeViewport: ActualSizeViewport(),
                      onZoomToActual: { _ in }, onZoomToFit: {},
                      onFittedScaleMeasured: { scale, _, _ in measured.scales.append(scale) }, imagePipeline: pipeline)
    }

    private final class Measured { var scales: [CGFloat] = [] }

    private var bitmap: NSBitmapImageRep {
        host.displayIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// What the middle of the pane shows.
    var color: String { Self.name(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)) }

    private static func name(_ color: NSColor?) -> String {
        guard let color = color?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { return "empty" }
        return switch (color.redComponent > 0.6, color.greenComponent > 0.5, color.blueComponent > 0.6) {
        case (true, true, true): "white"
        case (true, false, false): "red"
        case (false, true, false): "green"
        case (false, false, true): "blue"
        default: "other"
        }
    }

    func shows(_ name: String) async throws {
        try await waitUntil("\(name), not \(color)") { layout(); return color == name }
    }

    /// The colored part of the pane's middle row and column.
    func pictureFrame() throws -> [Int] {
        let bitmap = bitmap
        let columns = (0..<bitmap.pixelsWide).filter { Self.name(bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2)) != "empty" }
        let rows = (0..<bitmap.pixelsHigh).filter { Self.name(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: $0)) != "empty" }
        return [try XCTUnwrap(columns.first), try XCTUnwrap(columns.last), try XCTUnwrap(rows.first), try XCTUnwrap(rows.last)]
    }
}

@MainActor
private func waitUntil(_ what: String = "condition", _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            XCTFail("Did not settle: \(what)")
            throw NSError(domain: "JPEGXLHeaderPreviewTests", code: 1)
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false
    private var waits = 0, passes = 0, permits = 0
    private var size = (6000, 4000)
    var waiting: Int { condition.withLock { waits } }
    var passed: Int { condition.withLock { passes } }
    var sharpSize: (Int, Int) {
        get { condition.withLock { size } }
        set { condition.withLock { size = newValue } }
    }

    func open() { condition.withLock { isOpen = true; condition.broadcast() } }
    func close() { condition.withLock { isOpen = false } }
    func letOnePass() { condition.withLock { permits += 1; condition.broadcast() } }
    func wait() {
        condition.withLock {
            waits += 1
            let deadline = Date().addingTimeInterval(20)
            while !isOpen, permits == 0, condition.wait(until: deadline) {}
            permits = max(0, permits - 1)
            passes += 1
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ state >> 29
    }
}

/// A JPEG XL file with a real header and no image data.
private struct Synthetic {
    var width: Int, height: Int
    var orientation = 1
    var exifOrientation: Int?
    var exifWidth: Int?
    var colorSpace = 1
    var preview: Data?
    var previewLength: Int?
    var compressesExif = false, usesLongSizes = false, exifFollowsCodestream = false, splitsCodestream = false

    init(width: Int, height: Int, solid: NSColor? = nil) {
        self.width = width
        self.height = height
        preview = Self.preview(width: width, height: height, solid: solid)
    }

    var data: Data {
        var data = box("JXL ", Data([0x0d, 0x0a, 0x87, 0x0a])) + box("ftyp", Data("jxl \0\0\0\0jxl ".utf8))
        let codestream = splitsCodestream
            ? box("jxlp", Data([0, 0, 0, 0]) + codestreamHeader) + box("jxlp", Data([0x80, 0, 0, 1]) + Data(repeating: 0, count: 400))
            : box("jxlc", codestreamHeader + Data(repeating: 0, count: 400))
        let exif = compressesExif ? box("brob", Data("Exif".utf8) + Self.compressed(exifBox)) : box("Exif", exifBox)
        data += exifFollowsCodestream ? codestream + exif : exif + codestream
        return data
    }

    private func box(_ kind: String, _ content: Data) -> Data {
        usesLongSizes
            ? big(1, 4) + Data(kind.utf8) + big(content.count + 16, 8) + content
            : big(content.count + 8, 4) + Data(kind.utf8) + content
    }

    private func big(_ value: Int, _ count: Int) -> Data {
        Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    private var codestreamHeader: Data {
        var bits: [Int] = []
        func put(_ value: Int, _ count: Int) { bits += (0..<count).map { value >> $0 & 1 } }
        put(0, 1)
        put(1, 2); put(height - 1, 13); put(0, 3)
        put(1, 2); put(width - 1, 13)
        put(0, 1); put(1, 1); put(orientation - 1, 3); put(0, 16)
        return Data([0xff, 0x0a]) + Data(stride(from: 0, to: bits.count - 7, by: 8).map { start in
            UInt8((0..<8).reduce(0) { $0 | bits[start + $1] << $1 })
        })
    }

    private var exifBox: Data {
        func entry(_ tag: Int, _ type: Int, _ value: Int) -> Data {
            big(tag, 2) + big(type, 2) + big(1, 4) + (type == 3 ? big(value, 2) + big(0, 2) : big(value, 4))
        }
        let exifStart = 8 + 2 + 24 + 4, previewStart = exifStart + 2 + 36 + 4
        let pixels = previewStart + 2 + 36 + 4
        var tiff = Data("MM".utf8) + big(42, 2) + big(8, 4)
        tiff += big(2, 2) + entry(0x0112, 3, exifOrientation ?? orientation) + entry(0x8769, 4, exifStart)
        tiff += big(preview == nil ? 0 : previewStart, 4)
        tiff += big(3, 2) + entry(0xa001, 3, colorSpace) + entry(0xa002, 4, exifWidth ?? width) + entry(0xa003, 4, height) + big(0, 4)
        if let preview {
            tiff += big(3, 2) + entry(0x0103, 3, 6) + entry(0x0201, 4, pixels) + entry(0x0202, 4, previewLength ?? preview.count) + big(0, 4)
            tiff += preview
        }
        return big(0, 4) + tiff
    }

    private static func compressed(_ data: Data) -> Data {
        var output = Data(count: data.count + 1024)
        let capacity = output.count
        let count = output.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          input.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_BROTLI)
            }
        }
        return output.prefix(count)
    }

    /// As a camera stores it: the photo fitted into 4:3 between black bars,
    /// with red, green, blue and yellow quarters or one color.
    static func preview(width: Int, height: Int, solid: NSColor? = nil, canvas: (Int, Int) = (160, 120)) -> Data {
        let context = context(canvas.0, canvas.1)
        let scale = min(Double(canvas.0) / Double(width), Double(canvas.1) / Double(height))
        let photo = CGRect(x: 0, y: 0, width: canvas.0, height: canvas.1)
            .insetBy(dx: (Double(canvas.0) - Double(width) * scale) / 2, dy: (Double(canvas.1) - Double(height) * scale) / 2)
        for (x, y, color) in [(0.0, 1.0, NSColor.red), (1, 1, .green), (0, 0, .blue), (1, 0, .yellow)] {
            context.setFillColor(rgb(solid ?? color))
            context.fill(CGRect(x: photo.minX + x * photo.width / 2, y: photo.minY + y * photo.height / 2,
                                width: photo.width / 2, height: photo.height / 2))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func solid(_ color: NSColor, width: Int, height: Int) -> CGImage? {
        let context = context(width, height)
        context.setFillColor(rgb(color))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func rgb(_ color: NSColor) -> CGColor { color.usingColorSpace(.sRGB)!.cgColor }

    private static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }
}
