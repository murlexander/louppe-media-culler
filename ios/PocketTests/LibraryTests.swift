import Photos
import XCTest
@testable import Pocket

/// Runs against the simulator's Photos library when it holds the test library. The manifest says
/// which scene and kind each picture really is.
@MainActor final class LibraryTests: XCTestCase {
    private struct Entry: Decodable { let name, scene, kind: String }
    private static var truth: [String: Entry] = [:]
    private static var trip: Source?
    private static var readings: [String: PhotoReading] = [:]

    override func setUp() async throws {
        guard let seed = ProcessInfo.processInfo.environment["POCKET_SEED"] else { throw XCTSkip("No test library") }
        guard Self.trip == nil else { return }
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(fileURLWithPath: seed + "/manifest.json")))
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { asset, _, _ in
            guard let file = PHAssetResource.assetResources(for: asset).first?.originalFilename else { return }
            Self.truth[asset.localIdentifier] = byName[(file as NSString).deletingPathExtension]
        }
        let model = PocketModel(file: DecisionFile(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        await model.load()
        model.stopReadingAhead()
        print("NOTE trips", model.trips.map { "\($0.title) | \($0.dates) | \($0.photos.count)" })
        // Photos that other tests added today can be a trip too.
        XCTAssertEqual(model.trips.filter { $0.photos[0].date < Date() - 7 * 86400 }.map(\.title).prefix(2), ["Lisbon", "Bansko"])
        Self.trip = model.trips.first { $0.title == "Bansko" }
    }

    func test1TripHoldsEverythingFromThoseDays() throws {
        let trip = try XCTUnwrap(Self.trip)
        XCTAssertEqual(trip.photos.count { Self.truth[$0.id]?.kind == "camera" }, 512)
        XCTAssertFalse(trip.photos.contains { Self.truth[$0.id]?.scene.hasPrefix("home") == true })
    }

    func test2ReadingFindsCameraPhotosAndScenes() async throws {
        let trip = try XCTUnwrap(Self.trip)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let analyzer = Analyzer(folder: folder)
        let clock = ContinuousClock()
        let time = await clock.measure { await analyzer.read(trip.photos) { new in await MainActor.run { Self.readings.merge(new) { $1 } } } }
        print("NOTE read \(trip.photos.count) in \(time)")
        XCTAssertEqual(Self.readings.count, trip.photos.count)
        let again = await clock.measure { let known = await Analyzer(folder: folder).known(trip.photos); XCTAssertEqual(known.count, trip.photos.count) }
        print("NOTE from disk in \(again)")

        var wrong: [String] = []
        for photo in trip.photos {
            let kind = CameraFilter.kind(of: photo, reading: Self.readings[photo.id])
            if kind.rawValue != Self.truth[photo.id]?.kind { wrong.append("\(Self.truth[photo.id]?.name ?? "?") \(kind)") }
        }
        XCTAssertEqual(wrong, [], "kinds")

        let shown = Filtered(trip.photos, GridFilter(), marks: [:], settled: [:], readings: Self.readings).shown
        XCTAssertEqual(shown.count, 512)
        let stacks = Stacker(similarity: PictureReader.similarity).stacks(shown, readings: Self.readings)
        let mixed = stacks.filter { Set($0.photos.map { Self.truth[$0.id]!.scene }).count > 1 }
        let scenes = Set(shown.map { Self.truth[$0.id]!.scene }).count
        print("NOTE \(shown.count) photos, \(scenes) scenes, \(stacks.count) stacks, \(mixed.count) mixed")
        XCTAssertEqual(mixed.count, 0, "no stack hides another scene")
        XCTAssertLessThan(stacks.count, scenes * 3 / 2)
    }

    /// Without grouping only the kinds are looked for, and the same pictures are hidden. Grouping later
    /// adds the prints.
    func test2WithoutGroupingTheSamePicturesAreHidden() async throws {
        let trip = try XCTUnwrap(Self.trip)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), analyzer = Analyzer(folder: folder)
        let scan = Scan(source: trip, decisions: Decisions()), clock = ContinuousClock()
        XCTAssertGreaterThan(scan.photoCount, 512, "the grid is there before anything was read")
        let time = await clock.measure { await scan.read(with: analyzer) }
        print("NOTE kinds of \(trip.photos.count) in \(time)")
        XCTAssertEqual(scan.photoCount, 512)
        XCTAssertEqual(scan.stackCount, 512)
        XCTAssertEqual(scan.counts.hiddenCount, 29)
        let known = await analyzer.known(trip.photos)
        XCTAssertTrue(known.values.allSatisfy { $0.print.isEmpty && $0.layout.isEmpty }, "nothing was made to compare")
        scan.isGrouped = true
        await scan.read(with: analyzer)
        XCTAssertEqual(scan.photoCount, 512)
        XCTAssertLessThan(scan.stackCount, 512)
        let types = await clock.measure { await scan.readKinds() }
        print("NOTE file types of \(trip.photos.count) in \(types): \(scan.counts.kinds.map { "\($0.value) \($0.key.name(besidePairs: true))" })")
        XCTAssertEqual(scan.counts.kinds.values.reduce(0, +), 512, "each photo has one")
    }

    /// Scrolls the real grid as fast as a hard flick, and measures how late each frame is.
    func test3ScrollingKeepsUp() async throws {
        let trip = try XCTUnwrap(Self.trip)
        await ImageLoader.shared.prepare(trip.photos.map(\.id))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let grid = GridController(density: 3)
        window.rootViewController = grid
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // Every photo on its own, which is the most tiles this trip can have.
        let day = Scan.Day(number: 0, stacks: trip.photos.map { Stack(photos: [$0]) })
        grid.update(days: [day], decisions: Decisions(), focus: nil)
        try await Task.sleep(for: .seconds(1))
        for reading in [false, true] {
            let background = reading ? Task(priority: .utility) {
                await Analyzer(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)).read(trip.photos) { _ in }
            } : nil
            let meter = FrameMeter(scroll: grid.collectionView, speed: 5000)
            let frames = await meter.run(seconds: 5)
            background?.cancel()
            await background?.value
            let late = frames.filter { $0 > 1.5 / 60 }.count
            print("NOTE scroll while reading \(reading): \(frames.count) frames, median \(Int(frames.sorted()[frames.count / 2] * 1000)) ms, late \(late), worst \(Int((frames.max() ?? 0) * 1000)) ms")
            if !reading { XCTAssertLessThan(Double(late) / Double(frames.count), 0.05) }
        }
    }

    func test4AlbumKeepsPostOrderAndSkipsDuplicates() async throws {
        let trip = try XCTUnwrap(Self.trip)
        let picks = [40, 3, 200, 77].map { trip.photos[$0].id }
        let first = try await PhotoLibrary.add(picks, to: .new("Order \(UUID().uuidString.prefix(6))"))
        XCTAssertEqual(first.added, 4)
        XCTAssertTrue(first.isInOrder)
        XCTAssertEqual(PhotoLibrary.order(ofAlbum: first.album), picks)
        let second = try await PhotoLibrary.add([picks[1], trip.photos[9].id], to: .existing(first.album))
        XCTAssertEqual(second.added, 1)
        XCTAssertEqual(PhotoLibrary.order(ofAlbum: first.album), picks + [trip.photos[9].id])
    }
}

@MainActor private final class FrameMeter: NSObject {
    private let scroll: UIScrollView
    private let speed: CGFloat
    private var last: CFTimeInterval?
    private var frames: [CFTimeInterval] = []
    private var direction: CGFloat = 1

    init(scroll: UIScrollView, speed: CGFloat) { self.scroll = scroll; self.speed = speed }

    func run(seconds: Double) async -> [CFTimeInterval] {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        try? await Task.sleep(for: .seconds(seconds))
        link.invalidate()
        return frames
    }

    @objc private func tick(_ link: CADisplayLink) {
        if let last {
            let gap = link.timestamp - last
            frames.append(gap)
            var y = scroll.contentOffset.y + direction * speed * gap
            let end = scroll.contentSize.height - scroll.bounds.height
            if y > end { direction = -1; y = end } else if y < 0 { direction = 1; y = 0 }
            scroll.contentOffset.y = y
        }
        last = link.timestamp
    }
}
