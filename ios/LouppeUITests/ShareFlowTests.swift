import Photos
import XCTest

/// Opens the system's share sheet and closes it. Nothing is sent to anybody. It adds the photos it shares, in
/// an album of their own, and looks into the temporary folder of the app, which a simulator lets it do.
@MainActor final class ShareFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var card: URL?
    private var away: URL? { card?.appendingPathExtension("away") }

    override func setUp() async throws {
        continueAfterFailure = false
        #if !targetEnvironment(simulator)
        throw XCTSkip("It adds photos, so only in a simulator")
        #endif
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized else { return }
        let asking = Task.detached { await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        let allow = system.buttons["Allow Full Access"].firstMatch
        if allow.waitForExistence(timeout: 20) { for _ in 0..<4 where allow.exists { allow.tap(); sleep(2) } }
        let answer = await asking.value
        XCTAssertEqual(answer, .authorized)
    }

    override func tearDown() async throws {
        app.terminate()
        // A failed check that ends the test leaves the whole run hanging otherwise.
        continueAfterFailure = true
        if let card { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
    }

    private nonisolated static func jpeg(_ hue: Double) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900), format: format).image { context in
            UIColor(hue: hue, saturation: 0.6, brightness: 0.85, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            UIColor(hue: hue, saturation: 0.3, brightness: 1, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 350, y: 200, width: 500, height: 500))
        }
        let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, picture.cgImage!, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17 Pro"]] as CFDictionary)
        CGImageDestinationFinalize(file)
        return data as Data
    }

    /// Named IMG_7001.JPG and so on, a minute apart.
    private func add(_ count: Int, album title: String) async throws {
        let pictures = (0..<count).map { Self.jpeg(Double($0) / Double(count)) }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            var made: [PHObjectPlaceholder] = []
            for (index, data) in pictures.enumerated() {
                let request = PHAssetCreationRequest.forAsset(), options = PHAssetResourceCreationOptions()
                options.originalFilename = "IMG_\(7001 + index).JPG"
                request.addResource(with: .photo, data: data, options: options)
                request.creationDate = Date(timeIntervalSinceNow: Double(index) * 60 - 3600)
                made.append(request.placeholderForCreatedAsset!)
            }
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).addAssets(made as NSArray)
        }
    }

    private func openAlbum(_ title: String) {
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_GROUP": "0"]
        app.launch()
        if app.buttons["Continue"].waitForExistence(timeout: 3) {
            app.buttons["Continue"].tap()
            system.buttons["Allow Full Access"].firstMatch.tap()
        }
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        // A simulator without trips has only its albums.
        XCTAssertTrue(album.waitForExistence(timeout: 90) || app.buttons["trip"].firstMatch.exists)
        // Home shows about ten albums, and other tests may have left newer ones.
        let all = app.buttons["all Albums"].firstMatch
        // The newest stands last there, after the albums of all earlier runs.
        for _ in 0..<30 where !album.exists || !album.isHittable {
            if all.exists, all.isHittable { all.tap() } else { app.swipeUp(velocity: .fast) }
            usleep(700_000)
        }
        album.tap()
        XCTAssertTrue(app.cells["tile"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
    }

    private func mark(_ tile: Int) {
        let frame = app.tilesInView()[tile].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap()
    }

    /// What lies in the app's temporary folder for sharing.
    private func files(line: UInt = #line) throws -> [String] {
        let data = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"], "no simulator", line: line)
        let homes = URL(fileURLWithPath: data).appendingPathComponent("Containers/Data/Application")
        var found: [String] = [], isApp = false
        for home in try FileManager.default.contentsOfDirectory(at: homes, includingPropertiesForKeys: nil) {
            guard let facts = NSDictionary(contentsOf: home.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")), facts["MCMMetadataIdentifier"] as? String == "com.alexandermarkin.Louppe" || (facts["MCMMetadataIdentifier"] as? String)?.lowercased() == "com.alexandermarkin.louppe" else { continue }
            isApp = true
            let share = home.appendingPathComponent("tmp/share")
            for folder in (try? FileManager.default.contentsOfDirectory(at: share, includingPropertiesForKeys: nil)) ?? [] {
                found += try FileManager.default.contentsOfDirectory(atPath: folder.path)
            }
        }
        XCTAssertTrue(isApp, "the folder of the app is found", line: line)
        return found.sorted()
    }

    private var sheet: XCUIElement { app.otherElements["ActivityListView"].firstMatch }
    private var button: XCUIElement { app.buttons.matching(identifier: "share").allElementsBoundByIndex.last { $0.isHittable } ?? app.buttons["share"].firstMatch }

    /// Share stands in the bar while only the photos marked Yes are shown.
    private func openPicks(line: UInt = #line) {
        app.control("post").tap()
        XCTAssertTrue(app.buttons["share"].firstMatch.waitForExistence(timeout: 5), line: line)
        sleep(1)
    }

    private func waitForSheet(_ expected: [String], picture: String, line: UInt = #line) throws {
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "the sheet opens", line: line)
        sleep(2); shot(picture)
        XCTAssertEqual(try files(), expected, line: line)
    }

    private func closeSheet(line: UInt = #line) throws {
        let close = app.buttons["header.closeButton"].firstMatch
        if close.exists, close.isHittable { close.tap() } else if app.otherElements["PopoverDismissRegion"].firstMatch.exists {
            // Beside the sheet, which on a phone may lie over the middle.
            let sheet = sheet.frame, middle = app.frame.midX, inside = sheet.contains(CGPoint(x: middle, y: app.frame.midY))
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: middle, dy: !inside ? app.frame.midY : sheet.minY > 200 ? sheet.minY - 60 : sheet.maxY + 60)).tap()
        } else { app.buttons["Close"].firstMatch.tap() }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "the sheet closes", line: line)
        for _ in 0..<20 where try !files().isEmpty { usleep(300_000) }
        XCTAssertEqual(try files(), [], "nothing stays behind", line: line)
    }

    func testSharingFromThePicksAndTheViewer() async throws {
        let title = "Share \(UUID().uuidString.prefix(6))"
        try await add(6, album: title)
        openAlbum(title)
        for tile in [2, 0, 4] { mark(tile) }
        let post = app.control("post")
        XCTAssertTrue(post.wait(for: \.label, toEqual: "Marked Yes, 3 items", timeout: 5), post.label)
        XCTAssertFalse(app.buttons["share"].exists, "only beside the photos it takes")
        shot("1-grid")
        // The count shows only what is marked Yes, which is what Share takes.
        let all = app.tiles(), marks = all.map(\.value)
        openPicks(); shot("3-post")
        XCTAssertEqual(app.tiles().map(\.label), [0, 2, 4].map { all[$0].label })
        XCTAssertEqual(button.label, "Share, 3 items")
        button.tap()
        try waitForSheet(["IMG_7001.JPG", "IMG_7003.JPG", "IMG_7005.JPG"], picture: "2-sheet-picks")
        try closeSheet()
        // A second tap brings the others back, and the marks stay.
        post.tap(); sleep(1)
        XCTAssertEqual(app.tiles(), all)

        let frame = app.tilesInView()[1].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(app.place.waitForExistence(timeout: 5)); shot("5-viewer")
        let place = app.place.label
        button.tap()
        try waitForSheet(["IMG_7002.JPG"], picture: "6-sheet-viewer")
        try closeSheet()
        XCTAssertEqual(app.place.label, place, "the same photo is there")
        app.leaveViewer()
        XCTAssertEqual(app.tiles().map(\.value), marks)
    }

    /// Save to Files, given up, and then Copy. iOS lets no test read what was copied: it lies whole in the
    /// simulator's Library/Caches/com.apple.Pasteboard when the files are gone.
    func testAWayThatIsGivenUpAndCopy() async throws {
        let title = "Copy \(UUID().uuidString.prefix(6))"
        try await add(2, album: title)
        openAlbum(title)
        mark(1)
        openPicks()
        button.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 20)); sleep(1)
        let save = app.cells["Save to Files"].firstMatch
        if !save.exists || !save.isHittable, app.cells["View More"].firstMatch.exists { app.cells["View More"].firstMatch.tap(); sleep(2); shot("11-view-more") }
        if save.exists, save.isHittable {
            // A window of iOS, which takes its time on a busy Mac.
            let giveUp = app.navigationBars.buttons["Cancel"].firstMatch
            save.tap(); XCTAssertTrue(giveUp.waitForExistence(timeout: 30)); shot("12-save-to-files")
            giveUp.tap(); sleep(3)
            print("NOTE after giving up Save to Files: sheet \(sheet.exists), files \(try files())")
            XCTAssertEqual(try files(), sheet.exists ? ["IMG_7002.JPG"] : [])
        } else { print("NOTE no Save to Files here") }
        if !sheet.exists { button.tap(); XCTAssertTrue(sheet.waitForExistence(timeout: 20)); sleep(1) }
        let copy = app.cells["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        for _ in 0..<20 where try !files().isEmpty { usleep(300_000) }
        XCTAssertEqual(try files(), [])
    }

    private func openCard(slowCopy: Int) throws {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_CARD_FOLDER"] else { throw XCTSkip("No test card") }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), card = home.appendingPathComponent("X-T50")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: folder), to: card)
        self.card = card
        app.launchEnvironment = ["POCKET_STORE": UUID().uuidString, "POCKET_GROUP": "0", "POCKET_SEPARATE": "0", "POCKET_CARD": card.path, "POCKET_CARD_SLOW_COPY": "\(slowCopy)"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'X-T50'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        for _ in 0..<90 where !row.label.contains(" items") || row.label.contains("so far") { sleep(1) }
        row.tap()
        XCTAssertTrue(app.cells["tile"].firstMatch.waitForExistence(timeout: 20))
        sleep(3)
    }

    func testSharingFromACardWithCancelAndAPulledCard() throws {
        try openCard(slowCopy: 1200)
        for tile in [0, 1, 2, 3] { mark(tile) }
        XCTAssertTrue(app.buttons["import picks"].firstMatch.waitForExistence(timeout: 5)); shot("7-card")
        XCTAssertEqual(app.buttons["import picks"].firstMatch.label, "Import 4")
        openPicks()
        XCTAssertEqual(button.label, "Share, 4 items")
        button.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "identifier == 'share' AND label BEGINSWITH 'Cancel sharing'")).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        for _ in 0..<20 where cancel.label.hasPrefix("Cancel sharing, 0") { usleep(200_000) }
        shot("8-card-progress")
        XCTAssertTrue(cancel.label.hasSuffix("of 4"), cancel.label)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertFalse(sheet.waitForExistence(timeout: 2))
        XCTAssertEqual(try files(), [])

        button.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        for _ in 0..<40 where cancel.label.hasPrefix("Cancel sharing, 0") { usleep(200_000) }
        try FileManager.default.moveItem(at: XCTUnwrap(card), to: XCTUnwrap(away))
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10)); shot("9-pulled")
        print("NOTE alert: \(alert.label) / \(alert.staticTexts.allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(alert.label.hasSuffix("of 4 Can’t Be Shared"), alert.label)
        let share = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Share '")).firstMatch
        let ready = try files()
        XCTAssertEqual(share.label, "Share \(ready.count)")
        XCTAssertTrue(ready.allSatisfy { $0.hasSuffix(".JPG") }, "\(ready)")
        share.tap()
        try waitForSheet(ready, picture: "10-sheet-rest")
        try closeSheet()
    }
}
