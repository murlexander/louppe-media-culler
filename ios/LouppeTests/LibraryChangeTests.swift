import ImageIO
import Photos
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import Louppe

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

    private func temporaryModel() -> LouppeModel { LouppeModel(file: DecisionFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/d.json"))) }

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
    }

    // MARK: The list from last time

    /// Home and the grids believe the kept list, so it has to equal what a first start reads, whatever happened meanwhile.
    func testAStartFromTheKeptListGivesWhatAFullReadGives() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), start = Date() - 4000
        defer { KeptLibrary.delete(file) }
        // As a new start of the app: nothing in memory, only the file.
        func compare(_ step: String, isFirst: Bool = false) async throws {
            let (photos, own, types, isKept) = await Task.detached { () -> ([Photo], PhotoLibrary.Shelf, [PhotoLibrary.Album], Bool) in
                let memory = LibraryMemory(file: file), read = KeptLibrary.read(file)?.photos?.read
                let (photos, look) = PhotoLibrary.allPhotos(noting: memory) { _ in }
                memory.keep(look)
                let shelves = PhotoLibrary.shelves(memory)
                _ = await memory.save()
                return (photos, shelves.own, shelves.types, look.photos.read == read)
            }.value
            XCTAssertEqual(isKept, !isFirst, "\(step): read from the file")
            XCTAssertTrue(photos == PhotoLibrary.allPhotos(), "\(step): photos")
            let now = PhotoLibrary.shelves()
            XCTAssertEqual(own, now.own, step)
            XCTAssertEqual(types, now.types, step)
        }
        func change(_ step: String, _ body: @escaping @Sendable () -> Void) async throws {
            try await PHPhotoLibrary.shared().performChanges(body)
            try await compare(step)
        }
        try await compare("first", isFirst: true)
        // A photo that was hidden or deleted is named by Photos as changed, and does not come back. iOS asks before
        // either, so no test here does it.
        let all = PhotoLibrary.allPhotos()
        XCTAssertTrue(PhotoLibrary.renew(all + [Photo(id: "GONE/L0/001", date: .now)], ["GONE/L0/001"]) == all)
        // Six photos of two moments: only Photos knows their order.
        let ids = try await Self.make((0..<3).map { Self.jpeg(0.1 * Double($0)) }, date: start) + Self.make((0..<3).map { Self.jpeg(0.5 + 0.1 * Double($0)) }, date: start)
        let album = try await PhotoLibrary.add(ids, to: .new("Kept \(UUID().uuidString.prefix(4))")).album
        try await compare("six new ones in a new album")
        let assets = PhotoAssets.fetch(ids)
        nonisolated(unsafe) let some = ids.compactMap { assets[$0] }
        try await change("another day") { PHAssetChangeRequest(for: some[2]).creationDate = start - 86_400 * 400 }
        try await change("one taken out of the album, the album renamed") {
            let request = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject.flatMap { PHAssetCollectionChangeRequest(for: $0) }
            request?.removeAssets([some[0]] as NSArray)
            request?.title = "Kept again"
        }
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
        // Put together in another order than they were taken in.
        let made = try await Self.make([0.1, 0.4, 0.7].map { Self.jpeg($0) }), ids = [made[2], made[0], made[1]], name = "Post \(UUID().uuidString.prefix(4))"
        let first = try await PhotoLibrary.add(ids, to: .new(name))
        XCTAssertEqual(say(first), "3 Photos Added. They are in “Post”.")
        XCTAssertTrue(first.isInOrder)
        XCTAssertEqual(PhotoLibrary.order(ofAlbum: first.album), ids)

        let turned: [String] = ids.reversed()
        let again = try await PhotoLibrary.add(turned, to: .existing(first.album))
        XCTAssertEqual(PhotoLibrary.order(ofAlbum: first.album), ids)
        XCTAssertEqual(say(again), "Nothing New to Add. All 3 are already in “Post”. The album keeps its own order.")

        let more = try await Self.make([Self.jpeg(0.9)])
        let some = try await PhotoLibrary.add([ids[0], more[0], "GONE/L0/001"], to: .existing(first.album))
        XCTAssertEqual(say(some), "1 Photo Added. Another was already in “Post”. One is no longer in your library.")

        XCTAssertEqual(say(.init(album: first.album, added: 0, present: 0, missing: 2, isInOrder: true)), "Nothing New to Add. 2 are no longer in your library.")
        XCTAssertEqual(PhotoLibrary.album(named: name.uppercased())?.id, first.album, "a second album of this name is offered, not made")
    }

    // MARK: iCloud

    func testCloudNamesAreHarmlessWithoutICloud() {
        let ids = PhotoLibrary.allPhotos().prefix(3).map(\.id), names = PhotoLibrary.cloudNames(of: ids)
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
