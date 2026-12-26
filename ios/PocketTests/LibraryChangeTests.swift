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
        XCTAssertEqual(say(some), "1 Photo Added. Another was already in “Post”. One pick is no longer in your library.")

        XCTAssertEqual(say(.init(album: first.album, added: 0, present: 0, missing: 2, isInOrder: true)), "Nothing New to Add. 2 picks are no longer in your library.")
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
