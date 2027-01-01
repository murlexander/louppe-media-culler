import Photos
import XCTest

/// Really deletes photos, and answers iOS’s own question. It adds the photos it deletes, in an album of
/// their own, and looks in the library for what is left. Only for a simulator of its own, never for a device.
@MainActor final class DeleteFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #if !targetEnvironment(simulator)
        throw XCTSkip("Photos are deleted only in a simulator")
        #endif
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized else { return }
        // The test itself needs the library, to add photos and to look at it.
        // Detached, because looking for the button keeps the main thread busy.
        let asking = Task.detached { await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        let allow = system.buttons["Allow Full Access"].firstMatch
        if allow.waitForExistence(timeout: 20) { for _ in 0..<4 where allow.exists { allow.tap(); sleep(2) } }
        let answer = await asking.value
        XCTAssertEqual(answer, .authorized)
    }

    // MARK: Photos

    private nonisolated static func jpeg(_ hue: Double, burst: String?) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480), format: format).image { context in
            UIColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        }
        let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17 Pro"]]
        if let burst { properties[kCGImagePropertyMakerAppleDictionary] = ["11": burst] }
        CGImageDestinationAddImage(file, picture.cgImage!, properties as CFDictionary)
        CGImageDestinationFinalize(file)
        return data as Data
    }

    private final class Box: @unchecked Sendable { var ids: [String] = [] }

    /// Single photos a minute apart, then a burst, in a new album. The last one is of now, so that Home shows the album
    /// before those that other tests left.
    private func add(_ singles: Int, burst: Int, album title: String) async throws -> [String] {
        let box = Box(), name = UUID().uuidString, start = Date(timeIntervalSinceNow: Double(-60 * singles))
        let pictures = (0..<singles + burst).map { Self.jpeg(Double($0) / Double(singles + burst), burst: $0 < singles ? nil : name) }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            var made: [PHObjectPlaceholder] = []
            for (index, data) in pictures.enumerated() {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                request.creationDate = start + (index < singles ? Double(index) * 60 : Double(singles) * 60 + Double(index - singles) * 0.2)
                made.append(request.placeholderForCreatedAsset!)
            }
            box.ids = made.map(\.localIdentifier)
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).addAssets(made as NSArray)
        }
        XCTAssertEqual(left(box.ids), Set(0..<pictures.count))
        return box.ids
    }

    private func fetch(_ ids: [String]?) -> Set<String> {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        var found: Set<String> = []
        (ids.map { PHAsset.fetchAssets(withLocalIdentifiers: $0, options: options) } ?? PHAsset.fetchAssets(with: options)).enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        return found
    }

    /// Which of the photos the library still has, by their places in the list.
    private func left(_ ids: [String]) -> Set<Int> { let found = fetch(ids); return Set(ids.indices.filter { found.contains(ids[$0]) }) }

    // MARK: The app

    private func open(_ title: String, grouped: Bool = false, store: String = UUID().uuidString) {
        app.launchEnvironment["POCKET_STORE"] = store
        app.launchEnvironment["POCKET_GROUP"] = grouped ? "1" : "0"
        app.launch()
        if app.buttons["Continue"].waitForExistence(timeout: 3) {
            app.buttons["Continue"].tap()
            system.buttons["Allow Full Access"].firstMatch.tap()
        }
        let album = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(app.buttons["trip"].firstMatch.waitForExistence(timeout: 30))
        for _ in 0..<12 where !album.exists || !album.isHittable { app.swipeUp(); usleep(700_000) }
        album.tap()
        XCTAssertTrue(app.cells["tile"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
    }

    private func values() -> [String] { app.tiles().map(\.value) }

    private func waitForTiles(_ expected: [String], line: UInt = #line) {
        for _ in 0..<20 where values() != expected { usleep(300_000) }
        XCTAssertEqual(values(), expected, line: line)
    }

    /// Yes with the ring on the tile, No with the button in the viewer.
    private func mark(_ tile: Int, _ decision: String) {
        // After the viewer the tiles take a moment to be back.
        for _ in 0..<20 where app.tiles().count <= tile { usleep(300_000) }
        if app.tiles().count <= tile { shot("delete-0-tiles-missing"); print("NOTE tiles: \(app.tiles().map { "\($0.frame) \($0.value)" })") }
        XCTAssertGreaterThan(app.tiles().count, tile)
        let frame = app.tiles()[tile].frame, corner = app.coordinate(withNormalizedOffset: .zero)
        guard decision == "No" else { return corner.withOffset(CGVector(dx: frame.minX + frame.width * 0.86, dy: frame.minY + frame.height * 0.86)).tap() }
        corner.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(app.place.waitForExistence(timeout: 5))
        app.buttons["No"].firstMatch.tap()
        app.leaveViewer()
    }

    private var both: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete No and Unmarked' OR label BEGINSWITH 'Delete Unmarked'")).firstMatch }

    /// Opens the panel, checks what Delete No and Unmarked says, and taps it. It waits until the app has read
    /// every picture.
    private func deleteNoAndUnmarked(says detail: String, line: UInt = #line) {
        app.panel(isOpen: true, line: line)
        XCTAssertTrue(both.waitForExistence(timeout: 5), line: line)
        XCTAssertTrue(both.wait(for: \.isEnabled, toEqual: true, timeout: 90), "it never became ready", line: line)
        XCTAssertEqual(both.label, (detail.contains("No") ? "Delete No and Unmarked" : "Delete Unmarked") + ", \(detail)", line: line)
        both.tap()
    }

    /// The app's own question. iOS takes no tap while it still appears.
    private func agree(to question: String, line: UInt = #line) {
        let delete = app.alerts[question].buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), line: line)
        sleep(1)
        delete.tap()
    }

    private var bin: XCUIElement { app.buttons["delete no"].firstMatch }

    /// Shows only the photos marked No, with the button that deletes them.
    private func showNo(_ count: Int, line: UInt = #line) {
        app.control("marked no").tap()
        waitForTiles(Array(repeating: "No", count: count), line: line)
        XCTAssertTrue(bin.waitForExistence(timeout: 5), line: line)
        XCTAssertEqual(bin.label, "Delete \(count) marked No from Photos, not only the album", line: line)
    }

    /// iOS’s own question about so many photos.
    private func answer(_ name: String, count: Int, picture: String? = nil, line: UInt = #line) {
        let button = system.buttons[name].firstMatch
        var said = ""
        // On a busy Mac iOS takes its time. If the app has said something instead, there is nothing to wait for.
        for _ in 0..<60 { if button.waitForExistence(timeout: 0.5) { break }; if notice.exists { said = notice.label }; if said.contains("othing was deleted") { break } }
        if !button.exists { shot("delete-0-no-question") }
        XCTAssertTrue(button.exists, "iOS asks. The app said: \(said)", line: line)
        sleep(1)
        let words = system.alerts.firstMatch.label
        print("NOTE iOS asks: \(words)")
        XCTAssertTrue(words.contains(count == 1 ? "this photo" : "\(count) photos"), words, line: line)
        if let picture { shot(picture) }
        for _ in 0..<4 where button.exists { button.tap(); sleep(1) }
    }

    private var notice: XCUIElement { app.notice }

    /// Two are Yes, one of them in a burst. Everything else goes in two steps.
    func testDeletingNoAndThenTheUnmarked() async throws {
        // The library has the same pictures a second time. Those must get no mark from the deleted ones.
        _ = try await add(5, burst: 3, album: "Copies \(UUID().uuidString.prefix(6))")
        let title = "Delete \(UUID().uuidString.prefix(6))", store = UUID().uuidString, ids = try await add(5, burst: 3, album: title), before = fetch(nil)
        open(title, store: store)
        waitForTiles(Array(repeating: "Unmarked", count: 8))
        mark(0, "Yes"); mark(5, "Yes")
        for tile in [1, 2, 6] { mark(tile, "No") }
        waitForTiles(["Yes", "No", "No", "Unmarked", "Unmarked", "Yes", "No", "Unmarked"])

        // Cancelled: nothing happens and nothing is said.
        showNo(3); shot("delete-2-bar")
        bin.tap()
        answer("Don’t Allow", count: 3, picture: "2-ios")
        XCTAssertFalse(notice.waitForExistence(timeout: 2))
        XCTAssertEqual(values(), ["No", "No", "No"])
        XCTAssertEqual(left(ids).count, 8)

        bin.tap()
        answer("Delete", count: 3)
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertEqual(notice.label, "Deleted 3 items"); shot("delete-3-deleted")
        // Nothing is marked No any more, so the others are shown again.
        waitForTiles(["Yes", "Unmarked", "Unmarked", "Yes", "Unmarked"])
        XCTAssertEqual(left(ids), [0, 3, 4, 5, 7], "the other shots of the burst stay")
        XCTAssertEqual(fetch(nil), before.subtracting([1, 2, 6].map { ids[$0] }), "and nothing else in the library is gone")

        // The last step that is left is about a photo that is still here.
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Undid Yes on 1 item"].waitForExistence(timeout: 3))
        waitForTiles(["Yes", "Unmarked", "Unmarked", "Unmarked", "Unmarked"])
        mark(3, "Yes"); mark(1, "No")
        waitForTiles(["Yes", "No", "Unmarked", "Yes", "Unmarked"])

        // The app asks before iOS does.
        deleteNoAndUnmarked(says: "1 No, 2 Unmarked")
        let alert = app.alerts["Delete 3 Items?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5)); shot("delete-4-question")
        XCTAssertTrue(alert.staticTexts["1 marked No, 2 unmarked. They are deleted from Photos, not only from this album."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(system.buttons["Don’t Allow"].waitForExistence(timeout: 2), "iOS is not asked")
        XCTAssertEqual(left(ids), [0, 3, 4, 5, 7])
        deleteNoAndUnmarked(says: "1 No, 2 Unmarked")
        alert.buttons["Delete"].tap()
        answer("Delete", count: 3)
        waitForTiles(["Yes", "Yes"])
        XCTAssertEqual(left(ids), [0, 5])
        XCTAssertEqual(fetch(nil), before.subtracting([1, 2, 3, 4, 6, 7].map { ids[$0] }))

        // With only Yes there is nothing to delete.
        XCTAssertFalse(app.control("marked no").exists)
        app.panel(isOpen: true); shot("delete-1-panel")
        XCTAssertFalse(both.exists)
    }

    /// The button in the viewer. A tap asks at once, a long press asks when the viewer closes.
    func testDeletingInTheViewer() async throws {
        let title = "Viewer \(UUID().uuidString.prefix(6))", ids = try await add(5, burst: 0, album: title), before = fetch(nil)
        open(title)
        let first = app.tiles()[0].frame, trash = app.buttons["Delete"].firstMatch
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: first.midX, dy: first.midY)).tap()
        XCTAssertTrue(trash.waitForExistence(timeout: 5)); shot("delete-8-viewer")
        trash.tap(); answer("Don’t Allow", count: 1)
        XCTAssertEqual(left(ids).count, 5)
        trash.tap(); answer("Delete", count: 1)
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertEqual(left(ids), [1, 2, 3, 4])
        for _ in 0..<3 { trash.press(forDuration: 0.9); usleep(700_000) }
        shot("delete-9-held")
        XCTAssertFalse(system.buttons["Don’t Allow"].exists, "iOS is not asked yet")
        XCTAssertEqual(left(ids), [1, 2, 3, 4])
        app.buttons["Undo"].firstMatch.tap()
        app.leaveViewer()
        answer("Delete", count: 2, picture: "delete-10-all")
        waitForTiles(["Unmarked", "Unmarked"])
        XCTAssertEqual(left(ids), [3, 4])
        XCTAssertEqual(fetch(nil), before.subtracting([0, 1, 2].map { ids[$0] }))
    }

    /// A photo held in the grid. A slide to the right marks that photo and no other, a slide to nowhere and a rest
    /// mark nothing, and Delete asks as the viewer’s does.
    func testHoldingAPhoto() async throws {
        let title = "Hold \(UUID().uuidString.prefix(6))", ids = try await add(6, burst: 0, album: title), before = fetch(nil)
        open(title)
        let tile = app.tiles()[4].frame, middle = CGPoint(x: tile.midX, y: tile.midY), none = Array(repeating: "Unmarked", count: 6)
        let yes = app.buttons["hold Yes"].firstMatch, trash = app.buttons["hold Delete"].firstMatch
        /// A finger that rests on the tile and then goes somewhere, or nowhere. It rests for longer than a hand
        /// would: on a busy Mac the app can get the finger and its lift at once, and that is a tap.
        func hold(_ point: CGPoint, to end: CGPoint? = nil) {
            Fingers.play([[(point, 0), (point, 1.2)] + (end.map { Fingers.line(point, $0, from: 1.2, to: 1.5) + [($0, 1.8)] } ?? [])])
        }
        // Let go without a move, it stays open. A tap beside it closes it.
        hold(middle)
        XCTAssertTrue(yes.waitForExistence(timeout: 5)); shot("hold-1-open")
        let aim = CGPoint(x: yes.frame.midX, y: yes.frame.midY)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        XCTAssertTrue(yes.waitForNonExistence(timeout: 5))
        waitForTiles(none)
        // Away from all of them.
        hold(middle, to: CGPoint(x: middle.x, y: middle.y + (aim.y < middle.y ? 90 : -90)))
        XCTAssertTrue(yes.waitForNonExistence(timeout: 5))
        waitForTiles(none)
        // To the right, far from the element.
        hold(middle, to: CGPoint(x: middle.x + 45, y: middle.y))
        waitForTiles(["Unmarked", "Unmarked", "Unmarked", "Unmarked", "Yes", "Unmarked"])
        XCTAssertFalse(yes.exists)
        // On its side left is still left: iOS gives a finger's place for the upright device unless asked for the window.
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2)
        let side = app.tiles()[3].frame, from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: side.midX, dy: side.midY))
        from.press(forDuration: 1.2, thenDragTo: from.withOffset(CGVector(dx: -60, dy: 0)), withVelocity: 200, thenHoldForDuration: 0.3)
        waitForTiles(["Unmarked", "Unmarked", "Unmarked", "No", "Yes", "Unmarked"])
        XCUIDevice.shared.orientation = .portrait; sleep(2)
        // Delete is iOS’s question about that one photo.
        let first = app.tiles()[0].frame
        hold(CGPoint(x: first.midX, y: first.midY))
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap(); answer("Don’t Allow", count: 1)
        XCTAssertEqual(left(ids).count, 6)
        hold(CGPoint(x: first.midX, y: first.midY))
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap(); answer("Delete", count: 1)
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertEqual(left(ids), [1, 2, 3, 4, 5])
        XCTAssertEqual(fetch(nil), before.subtracting([ids[0]]))
    }

    /// The app is put away while iOS asks. Afterwards the question is still there or the grid can be used.
    func testPutAwayWithTheQuestionOpen() async throws {
        let title = "Away \(UUID().uuidString.prefix(6))", ids = try await add(3, burst: 0, album: title)
        open(title)
        mark(1, "No")
        showNo(1); bin.tap()
        let button = system.buttons["Don’t Allow"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10)); sleep(1)
        XCUIDevice.shared.press(.home); sleep(6)
        app.activate(); sleep(3); shot("delete-6-back")
        print("NOTE the question is \(button.exists ? "still there" : "gone")")
        for _ in 0..<4 where button.exists { button.tap(); sleep(1) }
        XCTAssertEqual(left(ids), [0, 1, 2])
        app.control("marked no").tap()
        waitForTiles(["Unmarked", "No", "Unmarked"])
        mark(2, "Yes")
        waitForTiles(["Unmarked", "No", "Yes"])
        // The app's own question stays.
        deleteNoAndUnmarked(says: "1 No, 1 Unmarked")
        let alert = app.alerts["Delete 2 Items?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home); sleep(4)
        app.activate(); sleep(1)
        XCTAssertTrue(alert.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(left(ids), [0, 1, 2])
    }

    /// With similar photos grouped, two tiles stand for five photos. A third is marked Yes and stays.
    func testDeletingWholeStacks() async throws {
        let title = "Stack \(UUID().uuidString.prefix(6))", ids = try await add(2, burst: 4, album: title), before = fetch(nil)
        open(title, grouped: true)
        for _ in 0..<20 where app.tiles().count != 3 { usleep(500_000) }
        XCTAssertEqual(app.tiles().count, 3)
        app.panel(isOpen: true)
        XCTAssertFalse(both.exists, "without a Yes it would delete everything")
        app.panel(isOpen: false)
        mark(0, "Yes")
        deleteNoAndUnmarked(says: "5 Unmarked")
        agree(to: "Delete 5 Items?")
        answer("Delete", count: 5)
        waitForTiles(["Yes"]); shot("delete-5-stacks")
        XCTAssertEqual(left(ids), [0])
        XCTAssertEqual(fetch(nil), before.subtracting(ids.dropFirst()), "and iOS asked about the burst by its cover alone")
    }

    /// iOS deletes the whole burst with its cover. So the cover stays while another shot of it is to stay.
    func testACoverNeverTakesTheShotHeKeeps() async throws {
        let title = "Burst \(UUID().uuidString.prefix(6))", ids = try await add(0, burst: 4, album: title), before = fetch(nil)
        let options = PHFetchOptions(); options.includeAllBurstAssets = true
        var covers: [String] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options).enumerateObjects { asset, _, _ in if asset.representsBurst { covers.append(asset.localIdentifier) } }
        XCTAssertEqual(covers.count, 1)
        let cover = try XCTUnwrap(ids.firstIndex(of: covers[0])), kept = cover == 2 ? 1 : 2
        open(title)
        waitForTiles(Array(repeating: "Unmarked", count: 4))
        mark(kept, "Yes"); mark(cover, "No")
        app.control("marked no").tap()
        waitForTiles(["No"]); shot("delete-6-cover")
        XCTAssertFalse(bin.waitForExistence(timeout: 2), "it would take the photo marked Yes with it")
        app.control("marked no").tap()
        deleteNoAndUnmarked(says: "2 Unmarked. 1 burst cover stays")
        agree(to: "Delete 2 Items?")
        answer("Delete", count: 2)
        XCTAssertTrue(notice.waitForExistence(timeout: 5)); shot("delete-7-cover-stays")
        XCTAssertEqual(left(ids), [cover, kept])
        XCTAssertEqual(fetch(nil), before.subtracting(ids.indices.filter { $0 != cover && $0 != kept }.map { ids[$0] }))
    }
}
