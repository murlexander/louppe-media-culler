import ImageIO
import Photos
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import Pocket

/// What happens when Photos holds bursts, edited, deleted or iCloud-only photos. These tests add
/// their own small photos to the simulator's library.
@MainActor final class LibraryChangeTests: XCTestCase {
    override func setUp() async throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw XCTSkip("Run AccessTests first: they end with full access") }
    }

    private nonisolated static func jpeg(_ hue: Double, side: Int = 640, burst: String? = nil) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: side, height: side * 3 / 4, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(UIColor(hue: hue, saturation: 0.8, brightness: 0.8, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17 Pro"]]
        if let burst { properties[kCGImagePropertyMakerAppleDictionary] = ["11": burst] }
        CGImageDestinationAddImage(file, context.makeImage()!, properties as CFDictionary)
        CGImageDestinationFinalize(file)
        return data as Data
    }

    private final class Box<T>: @unchecked Sendable { var value: T; init(_ value: T) { self.value = value } }

    private nonisolated static func make(_ pictures: [Data], date: Date = Date()) async throws -> [String] {
        let ids = Box<[String]>([])
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            for (index, data) in pictures.enumerated() {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                request.creationDate = date + Double(index) * 0.1
                ids.value.append(request.placeholderForCreatedAsset!.localIdentifier)
            }
        }
        return ids.value
    }

    private func temporaryModel() -> PocketModel { PocketModel(file: DecisionFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/d.json"))) }

    // MARK: Bursts

    func testEveryShotOfABurstIsLoadedAsOneStack() async throws {
        let name = UUID().uuidString
        let ids = try await Self.make((0..<8).map { Self.jpeg(0.11 * Double($0), burst: name) }, date: Date() - 500)
        let photos = PhotoLibrary.allPhotos().filter { ids.contains($0.id) }
        XCTAssertEqual(photos.count, 8)
        XCTAssertEqual(Stacker().stacks(photos, readings: [:]).map(\.count), [8])
        // A burst reaches an album through one shot; the others must follow.
        let album = try await PhotoLibrary.add([photos[0].id], to: .new("Burst \(name.prefix(4))")).album
        XCTAssertEqual(PhotoLibrary.photos(inAlbum: album).count, 8)
        // Can a pick that is not the burst's front shot be seen in the album?
        let front = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var fronts: [String] = []
        front.enumerateObjects { asset, _, _ in fronts.append(asset.localIdentifier) }
        let other = photos.map(\.id).first { !fronts.contains($0) }!
        let second = try await PhotoLibrary.add([other], to: .new("Burst pick \(name.prefix(4))"))
        let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [second.album], options: nil).firstObject!
        let listed = PHAsset.fetchAssets(in: collection, options: nil)
        print("NOTE burst: front shots \(fronts.count); a pick behind the front: added \(second.added), Photos lists \(listed.count) in the album, \(listed.firstObject?.localIdentifier == other ? "the pick itself" : "another shot")")
    }

    // MARK: Edits and deletions

    private func color(_ id: String) async -> String {
        for _ in 0..<40 {
            if let image = ImageLoader.shared.ready(id)?.cgImage {
                var pixel = [UInt8](repeating: 0, count: 4)
                let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return pixel[0] > pixel[2] ? "red" : "blue"
            }
            ImageLoader.shared.load(id, .preview) { _ in }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "nothing"
    }

    func testAnEditInPhotosIsShownAndReadAgain() async throws {
        let id = try await Self.make([Self.jpeg(0)])[0], model = temporaryModel()
        await model.load()
        let before = try XCTUnwrap(model.photos.first { $0.id == id })
        let analyzer = Analyzer(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        await analyzer.read([before]) { _ in }
        let first = await color(id)
        XCTAssertEqual(first, "red")

        let asset = PhotoAssets.fetch([id])[id]!, input = Box<PHContentEditingInput?>(nil)
        asset.requestContentEditingInput(with: nil) { found, _ in input.value = found }
        while input.value == nil { try await Task.sleep(for: .milliseconds(50)) }
        let output = PHContentEditingOutput(contentEditingInput: input.value!)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "test", formatVersion: "1", data: Data([1]))
        try Self.jpeg(0.66).write(to: output.renderedContentURL)
        nonisolated(unsafe) let edit = output
        let target = asset
        let revision = model.revision
        try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetChangeRequest(for: target).contentEditingOutput = edit }
        // Other tests change the library too, so another revision may come first.
        func isNoticed() -> Bool { model.photos.first { $0.id == id }?.modified != before.modified }
        for _ in 0..<100 where !isNoticed() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThan(model.revision, revision, "the app notices by itself")
        let second = await color(id)
        XCTAssertEqual(second, "blue")
        XCTAssertGreaterThan(PhotoEdits.shared.count[id, default: 0], 0, "views load it again")
        let after = try XCTUnwrap(model.photos.first { $0.id == id })
        XCTAssertNotEqual(before, after)
        let open = await analyzer.open([after])
        XCTAssertEqual(open, 1, "it is read again")
    }

    // MARK: The album says what is true

    private func say(_ added: PhotoLibrary.Added) -> String { let result = AlbumSheet.Result(name: "Post", what: added); return "\(result.title). \(result.details)" }

    func testTheAlbumSheetIsTrue() async throws {
        let ids = try await Self.make([0.1, 0.4, 0.7].map { Self.jpeg($0) }), name = "Post \(UUID().uuidString.prefix(4))"
        let first = try await PhotoLibrary.add(ids, to: .new(name))
        XCTAssertEqual(say(first), "3 Photos Added. They are in “Post”.")

        let turned: [String] = ids.reversed()
        let again = try await PhotoLibrary.add(turned, to: .existing(first.album))
        XCTAssertEqual(PhotoLibrary.order(ofAlbum: first.album), ids)
        XCTAssertEqual(say(again), "Nothing New to Add. All 3 are already in “Post”. The album keeps its own order.")

        let more = try await Self.make([Self.jpeg(0.9)])
        let some = try await PhotoLibrary.add([ids[0], more[0], "GONE/L0/001"], to: .existing(first.album))
        XCTAssertEqual(say(some), "1 Photo Added. Another was already in “Post”. One photo is no longer in your library.")

        XCTAssertEqual(say(.init(album: first.album, added: 0, present: 0, missing: 2, isInOrder: true)), "Nothing New to Add. 2 photos are no longer in your library.")
        XCTAssertEqual(PhotoLibrary.album(named: name.uppercased())?.id, first.album, "a second album of this name is offered, not made")
    }

    func testNoAlbumForPhotosThatAreGone() async throws {
        let name = "Gone \(UUID().uuidString.prefix(4))"
        do {
            _ = try await PhotoLibrary.add(["GONE/L0/001"], to: .new(name))
            XCTFail("this must not work")
        } catch { XCTAssertEqual(error.localizedDescription, "These photos are no longer in your library.") }
        XCTAssertNil(PhotoLibrary.album(named: name))
    }

    // MARK: Albums on the Home screen

    /// Makes albums and folders side by side: `[name: photos]` in this order, in a folder or at the top.
    private nonisolated static func makeAlbums(_ albums: [(name: String, photos: [String])], inFolder name: String? = nil, of parent: String? = nil) async throws -> (folder: String?, albums: [String]) {
        let assets = PhotoAssets.fetch(albums.flatMap(\.photos)), made = Box<(String?, [String])>((nil, []))
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            var holders: [PHObjectPlaceholder] = []
            for (name, photos) in albums {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                request.addAssets(photos.compactMap { assets[$0] } as NSArray)
                holders.append(request.placeholderForCreatedAssetCollection)
            }
            if let name {
                let folder = PHCollectionListChangeRequest.creationRequestForCollectionList(withTitle: name)
                folder.addChildCollections(holders as NSArray)
                if let parent, let list = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [parent], options: nil).firstObject {
                    PHCollectionListChangeRequest(for: list)?.addChildCollections([folder.placeholderForCreatedCollectionList] as NSArray)
                }
                made.value.0 = folder.placeholderForCreatedCollectionList.localIdentifier
            }
            made.value.1 = holders.map(\.localIdentifier)
        }
        return made.value
    }

    private func until(_ words: String, line: UInt = #line, _ isTrue: () -> Bool) async throws {
        for _ in 0..<150 where !isTrue() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(isTrue(), words, line: line)
    }

    func testAlbumsStandInFoldersInTheOrderOfPhotos() async throws {
        let ids = try await Self.make([0.1, 0.3, 0.5].map { Self.jpeg($0) }), tag = String(UUID().uuidString.prefix(4))
        let top = try await Self.makeAlbums([("Zebra \(tag)", [ids[0]]), ("Empty \(tag)", []), ("Apple \(tag)", ids)]).albums
        let folder = try await Self.makeAlbums([("B \(tag)", [ids[1]]), ("None \(tag)", []), ("A \(tag)", [ids[2]])], inFolder: "Travel \(tag)")
        let inner = try await Self.makeAlbums([("2026", [ids[0], ids[1]])], inFolder: "Winter", of: folder.folder)
        _ = try await Self.makeAlbums([("Nothing", [])], inFolder: "Bare \(tag)")

        let model = temporaryModel()
        await model.load()
        let shelves = try XCTUnwrap(model.shelves), all = shelves.flatMap(\.albums)
        XCTAssertEqual(shelves.first?.title, "My Albums")
        XCTAssertEqual(shelves[0].albums.map(\.id).filter(top.contains), [top[0], top[2]], "in the order of Photos, without the empty one")
        XCTAssertEqual(all.first { $0.id == top[2] }?.count, 3)
        XCTAssertEqual(shelves.first { $0.title == "Travel \(tag)" }?.albums.map(\.title), ["B \(tag)", "A \(tag)"])
        XCTAssertEqual(shelves.first { $0.title == "Travel \(tag) › Winter" }?.albums.map(\.id), inner.albums)
        XCTAssertFalse(shelves.contains { $0.title == "Bare \(tag)" }, "no name over nothing")
        XCTAssertFalse(all.contains { $0.count == 0 })
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "each once")
        for album in all { XCTAssertNotNil(album.cover, album.title) }
        XCTAssertTrue(model.albums.contains { $0.id == top[1] }, "picks can still be added to an empty one")
        let types = shelves.firstIndex { $0.id == "types" } ?? shelves.count - 1
        XCTAssertEqual(types, shelves.count - 1, "media types come last")
    }

    /// Home shows the first ten of these.
    func testHisOwnNewestAlbumsComeFirst() async throws {
        let tag = String(UUID().uuidString.prefix(4)), now = Date()
        var made: [String] = []
        for days in [3, 1, 2] {
            let id = try await Self.make([Self.jpeg(0.4)], date: now - Double(days) * 86_400)
            made += try await Self.makeAlbums([("\(days) \(tag)", id)], inFolder: days == 1 ? "Folder \(tag)" : nil).albums
        }
        let model = temporaryModel()
        await model.load()
        // The new albums make Photos report a change, and a second look at the library may overtake this one.
        let isThere = await waitUntil(30) { made.allSatisfy { id in model.recentAlbums.contains { $0.id == id } } }
        XCTAssertTrue(isThere)
        let shelves = try XCTUnwrap(model.shelves), recent = model.recentAlbums
        XCTAssertEqual(recent.map(\.id).filter(made.contains), [made[1], made[2], made[0]], "also one in a folder")
        XCTAssertEqual(Set(recent), Set(shelves.flatMap(\.albums)))
        let others = Set(shelves.filter { ["shared", "synced", "types"].contains($0.id) }.flatMap(\.albums).map(\.id))
        XCTAssertEqual(recent.map { others.contains($0.id) }, recent.map { _ in false }.dropLast(others.count) + others.map { _ in true }, "his own before all others")
        let own = recent.dropLast(others.count).map { $0.end ?? .distantPast }
        XCTAssertEqual(own, own.sorted(by: >))
    }

    /// Whole days by the calendar, today among them.
    func testTheLastDaysTurnAtMidnight() async throws {
        let calendar = Calendar.current, day = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: -86_400 * Double.random(in: 2_000..<9_000).rounded()))
        func at(_ days: Int, _ seconds: Double = 0) -> Date { calendar.date(byAdding: .day, value: days, to: day)! + seconds }
        var ids: [String] = []
        for date in [at(-2, -1), at(-2), at(0)] { ids += try await Self.make([Self.jpeg(0.7)], date: date) }
        let model = temporaryModel()
        await model.load()
        func check(_ now: Date, _ expected: [Int: [String]], line: UInt = #line) {
            for (days, photos) in expected {
                XCTAssertEqual(model.source(ofLast: days, now: now).photos.map(\.id), photos, "\(days)", line: line)
                XCTAssertEqual(model.hasPhotos(inLast: days, now: now), !photos.isEmpty, "\(days)", line: line)
            }
        }
        check(at(0), [1: [ids[2]], 3: [ids[1], ids[2]], 5: ids])
        check(at(1, -1), [1: [ids[2]], 3: [ids[1], ids[2]], 5: ids])
        check(at(1), [1: [], 3: [ids[2]], 5: ids])
        check(at(3), [1: [], 3: [], 5: [ids[2]]])
        check(at(-1), [1: [], 3: [ids[0], ids[1]]])
        check(at(-20), [1: [], 3: [], 5: []])
    }

    func testAlbumsFollowTheLibraryAndTheMarks() async throws {
        let burst = UUID().uuidString, tag = String(UUID().uuidString.prefix(4))
        let ids = try await Self.make([0.2, 0.6].map { Self.jpeg($0) }), shots = try await Self.make((0..<4).map { Self.jpeg(0.2 * Double($0), burst: burst) }, date: Date() - 900)
        let id = try await Self.makeAlbums([("Follow \(tag)", [ids[0]])]).albums[0], model = temporaryModel()
        await model.load()
        func album() -> PhotoLibrary.Album? { model.shelves?.flatMap(\.albums).first { $0.id == id } }
        let before = try XCTUnwrap(album())
        XCTAssertEqual(before.count, 1)
        await model.countPicks(in: before)
        XCTAssertEqual(model.albumPicks[id], 0)

        _ = try await PhotoLibrary.add([ids[1], shots[0]], to: .existing(id))
        try await until("the app notices by itself") { album()?.count ?? 0 >= 3 }
        // One photo of the album, one that is elsewhere, and a shot behind the front of the burst.
        model.change { $0.mark([(ids[1], .yes), (ids[0], .no), (shots[3], .yes)], as: .yes) }
        await model.countPicks(in: before)
        let source = await model.source(for: before)
        XCTAssertEqual(source.photos.count, 6)
        XCTAssertEqual(model.albumPicks[id], 2)
        XCTAssertEqual(model.albumPicks[id], model.picks(in: Set(source.photos.map(\.id))).count, "as many as the open album shows")
        _ = model.undo(in: Set(source.photos.map(\.id)))
        await model.countPicks(in: before)
        XCTAssertEqual(model.albumPicks[id], 0)
    }

    // MARK: iCloud

    /// Needs pictures whose originals a script took away and marked as in iCloud, in this
    /// simulator's own library: see Tools/cloud-only.sh.
    func testPhotosOnlyInICloudAreReadAndLabelled() async throws {
        let names = Set((ProcessInfo.processInfo.environment["POCKET_CLOUD"] ?? "").split(separator: ",").map(String.init))
        try XCTSkipIf(names.isEmpty, "No iCloud-only pictures")
        var found: [String] = []
        PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { asset, _, _ in
            if let name = PHAssetResource.assetResources(for: asset).first?.originalFilename, names.contains(name) { found.append(asset.localIdentifier) }
        }
        XCTAssertEqual(found.count, names.count)
        let photos = PhotoLibrary.allPhotos().filter { found.contains($0.id) }
        let readings = Box<[String: PhotoReading]>([:])
        await Analyzer(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)).read(photos) { new in readings.value.merge(new) { $1 } }
        XCTAssertEqual(readings.value.count, photos.count, "none is left unread")
        for photo in photos {
            let isAway = await withCheckedContinuation { continuation in CloudState.shared.check(photo.id) { continuation.resume(returning: $0) } }
            XCTAssertTrue(isAway, "labelled")
            ImageLoader.shared.load(photo.id, .preview) { _ in }
            try await Task.sleep(for: .milliseconds(700))
            let kept = ImageLoader.shared.ready(photo.id)
            XCTAssertNotNil(kept, "the small copy is kept for flipping")
            print("NOTE iCloud only: read a copy of \(readings.value[photo.id]!.side) pixels, print \(readings.value[photo.id]!.print.count), shows \(kept.map { "\(Int($0.size.width * $0.scale))" } ?? "nothing")")
        }
        let here = PhotoLibrary.allPhotos().first { !found.contains($0.id) }!
        let isAway = await withCheckedContinuation { continuation in CloudState.shared.check(here.id) { continuation.resume(returning: $0) } }
        XCTAssertFalse(isAway)
    }

    func testCloudNamesAreHarmlessWithoutICloud() {
        let ids = PhotoLibrary.allPhotos().prefix(3).map(\.id), names = PhotoLibrary.cloudNames(of: ids)
        print("NOTE iCloud names without an account: \(names.count) of 3, such as \(names.values.first ?? "none")")
        XCTAssertEqual(PhotoLibrary.localNames(of: ["nobody", "", "00000000-0000-0000-0000-000000000000:001:AAAA"]), [:])
        let back = PhotoLibrary.localNames(of: Array(names.values))
        for (id, name) in names { XCTAssertEqual(back[name], id, "found again") }
    }
}

/// Pictures with text on them, drawn and then read as the app reads photos.
final class HiddenPictureTests: XCTestCase {
    private func picture(_ lines: [(String, String)], dark: Bool = false, size: CGFloat = 44) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200), format: format).image { context in
            (dark ? UIColor(white: 0.12, alpha: 1) : UIColor(white: 0.96, alpha: 1)).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
            let ink: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: dark ? UIColor.white : .black]
            for (index, line) in lines.enumerated() {
                let y = 60 + CGFloat(index) * size * 1.7
                (line.0 as NSString).draw(at: CGPoint(x: 60, y: y), withAttributes: ink)
                let width = (line.1 as NSString).size(withAttributes: ink).width
                (line.1 as NSString).draw(at: CGPoint(x: 840 - width, y: y), withAttributes: ink)
            }
        }.cgImage!
    }

    func testSignsMenusAndTimetablesStay() {
        let signs: [(String, CGImage)] = [
            ("chalkboard", picture([("COFFEE", ""), ("Espresso", "2.50"), ("Cortado", "3.20"), ("Flat white", "3.80"), ("Croissant", "2.90"), ("Pastel de nata", "1.40")], dark: true)),
            ("opening hours", picture([("OPEN", ""), ("Mon", "10.00-18.30"), ("Tue", "10.00-18.30"), ("Wed", "10.00-18.30"), ("Thu", "10.00-20.00"), ("Fri", "10.00-20.00")])),
            ("station board", picture([("DEPARTURES", ""), ("Malmo C", "14.32"), ("Helsingor", "14.41"), ("Roskilde", "14.47"), ("Odense", "14.55"), ("Aarhus", "15.02")], dark: true)),
            ("market stall", picture([("Tomatoes", "2,40"), ("Figs", "5,90"), ("Olives", "7,50"), ("Peaches", "3,20")])),
            ("menu with tax", picture([("MENU", ""), ("Soup", "6.50"), ("Trout", "18.90"), ("Lamb", "24.50"), ("Cheese", "9.00"), ("Wine", "7.50"), ("Prices include VAT", "")])),
            ("lift prices", picture([("SKI PASS", ""), ("1 day", "49.00"), ("2 days", "95.00"), ("6 days", "259.00"), ("Child", "29.00"), ("Total area 75 km", "")])),
        ]
        for (name, image) in signs { XCTAssertFalse(ReceiptFinder.isReceipt(image), name) }
    }

    func testAMisreadTotalStillCounts() {
        func line(_ text: String, _ x: Double, _ y: Double) -> ReceiptFinder.Line { .init(text: text, box: CGRect(x: x, y: y, width: 0.12, height: 0.02)) }
        let prices = [line("7.70", 0.7, 0.8), line("11.40", 0.7, 0.75), line("15.10", 0.7, 0.7)]
        XCTAssertTrue(ReceiptFinder.isReceipt(prices + [line("IOTAL EUR", 0.3, 0.27), line("34.20", 0.68, 0.25)]))
        XCTAssertFalse(ReceiptFinder.isReceipt(prices + [line("Total 3.10", 0.7, 0.6)]), "less than a price above it")
    }

    func testReceiptsAreFound() {
        let receipts: [(String, CGImage)] = [
            ("English", picture([("MEHANA BANSKO", ""), ("Shopska salad", "8.40"), ("Kavarma", "15.20"), ("Bread", "2.10"), ("Ayran", "3.00"), ("TOTAL EUR", "28.70"), ("CARD", "28.70")])),
            ("Danish", picture([("Irma", ""), ("Rugbrod", "24,95"), ("Smor", "21,00"), ("Kaffe", "49,00"), ("Ost", "38,50"), ("I alt", "133,45"), ("Kontant", "150,00")])),
            ("German", picture([("Hofer", ""), ("Milch", "1,29"), ("Brot", "2,49"), ("Butter", "1,99"), ("Apfel", "2,20"), ("Summe", "7,97")])),
        ]
        for (name, image) in receipts { XCTAssertTrue(ReceiptFinder.isReceipt(image), name) }
    }

    func testOnlyWebPicturesAreSavedOnes() {
        XCTAssertFalse(FileFacts(type: "public.jpeg", side: 3000).isFromTheWeb, "a film scan")
        XCTAssertFalse(FileFacts(type: "public.jpeg", side: 1600).isFromTheWeb, "a photo from a message")
        XCTAssertFalse(FileFacts(type: "public.tiff", side: 5000).isFromTheWeb)
        XCTAssertFalse(FileFacts(type: "public.png", side: 4000).isFromTheWeb, "an export")
        XCTAssertFalse(FileFacts(hasDate: true, type: "public.png", side: 1200).isFromTheWeb)
        XCTAssertFalse(FileFacts(camera: "Apple", type: "public.png", side: 1200).isFromTheWeb)
        XCTAssertTrue(FileFacts(type: "public.png", side: 1200).isFromTheWeb)
        XCTAssertTrue(FileFacts(type: "org.webmproject.webp", side: 800).isFromTheWeb)
    }
}
