import AppKit
import MapKit
import SwiftUI
import XCTest
@testable import Louppe

/// The map's one rule: a mark or a move to the Trash reaches a selection made
/// on purpose, or else the current photo while its whole pin is in view.
@MainActor
final class MapReviewRuleTests: XCTestCase {
    typealias Place = (latitude: Double, longitude: Double)
    private var fixture: SelectionInteractionFixture!
    private var store: SessionStore!
    private var windows: [MapTestWindow] = []
    private var folders: [URL] = []
    private var eventNumber = 0

    override func setUp() async throws {
        try await super.setUp()
        fixture = try SelectionInteractionFixture()
        store = fixture.store()
    }

    override func tearDown() async throws {
        store.mapReview.reset()
        _ = await store.waitForPersistenceIdleForTesting()
        store.beginTerminationPreparation()
        for window in windows { window.contentView = nil; window.close() }
        windows = []
        store = nil
        fixture.remove()
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        try await super.tearDown()
    }

    private func show(_ places: [Place?]) {
        store.items = places.enumerated().map { MapMedia.item(String(format: "P%05d.JPG", $0.offset), at: $0.element) }
        store.phase = .ready
        store.sort = PhotoSort(key: .name, ascending: true)
        store.isGroupingEnabled = false
        store.rebuildDerivedDataForTesting()
    }

    /// Real files, and a folder that stands in for the Trash.
    private func open(_ places: [Place?]) async throws -> URL {
        let root = try MapMedia.directory(), media = root.appendingPathComponent("Media"), trash = root.appendingPathComponent("Trash")
        folders.append(root)
        for folder in [media, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (index, place) in places.enumerated() { try MapMedia.photo(media, String(format: "P%02d.JPG", index), at: place, second: index) }
        store.makeCleanUpFileManagerForTesting = { FolderTrashFileManager(trash: trash) }
        store.cleanUpJournalDirectoryForTesting = root.appendingPathComponent("Operations")
        store.openFolder(media)
        try await until { if case .ready = self.store.phase { self.store.items.count == places.count } else { false } }
        store.sort = PhotoSort(key: .name, ascending: true)
        store.isGroupingEnabled = false
        return trash
    }

    private func mountCanvas(_ size: CGSize = CGSize(width: 900, height: 600)) async throws -> MapCanvas {
        store.mapReview.reset()
        windows.last?.contentView = nil
        store.mapReview.allowAppleMaps()
        store.viewMode = .map
        // GitHub's Macs have Reduce Motion on, and there the map jumps instead of gliding.
        let map = MapReviewView(store: store).environment(\._accessibilityReduceMotion, false)
        windows.append(MapTestWindow.mount(NSHostingView(rootView: map), size: size))
        try await until { self.store.mapReview.canvas?.pinsForTesting.isEmpty == false }
        let canvas = try XCTUnwrap(store.mapReview.canvas)
        try await until { canvas.pinsForTesting.allSatisfy(canvas.isInPlaceForTesting) }
        return canvas
    }

    @discardableResult
    private func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
        SessionView(store: store).handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!)
    }

    private func marked(_ rating: Rating) -> [Int] { store.items.indices.filter { store.items[$0].rating == rating } }

    private func pan(_ canvas: MapCanvas, south: Double, north: Double, west: Double, east: Double) {
        let corners = [(south, west), (north, east)].map { WorldPoint(PhotoGPSCoordinate(latitude: $0.0, longitude: $0.1)) }
        canvas.mapView.setVisibleMapRect(MKMapRect(WorldRect.fitting(corners)!), animated: false)
    }

    /// The photo's own pin view, whole and inside the map, as a person sees it;
    /// or also well clear of the controls and notices along the edges.
    private func isSeen(_ index: Int, on canvas: MapCanvas, wellClear: Bool = false) -> Bool {
        guard let pin = canvas.pinsForTesting.first(where: { $0.itemIndices.contains(index) }), canvas.isInPlaceForTesting(pin),
              let view = canvas.pinViewForTesting(pin) else { return false }
        let frame = view.convert(view.bounds, to: canvas.view), edge = wellClear ? 110.0 : 0
        return canvas.view.bounds.insetBy(dx: edge, dy: edge).contains(frame)
    }

    /// The map has stopped and its pins stand in their places.
    private func atRest(_ canvas: MapCanvas) async throws {
        windows.last?.wake()
        // SwiftUI passes a new current photo to the map a moment later.
        try await Task.sleep(for: .milliseconds(30))
        try await until {
            !canvas.isMovingForTesting
                && canvas.pinsForTesting.allSatisfy { !canvas.visibleRect.contains($0.center) || canvas.isInPlaceForTesting($0) }
        }
    }

    private func until(_ predicate: () throws -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while try !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - A current photo off screen

    func testCommandClickLeavesOutACurrentPhotoOffScreen() async throws {
        let trash = try await open([(48.85, 2.35), (35.60, 139.60), (35.75, 139.80)])
        let canvas = try await mountCanvas()
        XCTAssertEqual(store.currentIndex, 0)
        pan(canvas, south: 35.4, north: 35.95, west: 139.3, east: 140.1)
        try await until { self.isSeen(1, on: canvas) && self.isSeen(2, on: canvas) }
        // Pins come apart after the photos are in view.
        try await until { canvas.pinsForTesting.contains { $0.itemIndices == [1] } && self.isSeen(1, on: canvas) }
        canvas.clickForTesting(try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == [1] }), modifiers: .command)
        XCTAssertEqual(store.effectiveSelection, [1])
        XCTAssertTrue(press(51, "\u{7F}", .command))
        try await until { !self.store.isCleaningUp }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), ["P01.JPG"])
        store.undo()
        try await until { !self.store.isCleaningUp }

        // The Browser stands beside the map and follows the same rule.
        store.setIndex(0)
        try await until { canvas.isInView(0) }
        pan(canvas, south: 35.4, north: 35.95, west: 139.3, east: 140.1)
        store.toggleSelection(of: 1)
        XCTAssertEqual(store.effectiveSelection, [1])
        // In view it joins, as in Grid.
        try await until { canvas.isInView(1) }
        store.toggleSelection(of: 2)
        XCTAssertEqual(store.selectedIndices, [1, 2])
    }

    func testThePressThatFindsTheCurrentPhotoOffScreenOnlyShowsIt() async throws {
        let trash = try await open([(10, 20), (12, 24), nil])
        let ways: [(String, (MapCanvas) async throws -> Void)] = [
            ("pan", { self.pan($0, south: 40, north: 41, west: 60, east: 62) }),
            ("⌘+", { canvas in for _ in 0..<2 { self.press(24, "=", .command) }; try await self.atRest(canvas) }),
        ]
        let actions: [(String, () -> Void, () -> Bool)] = [
            ("F", { self.press(3, "f") }, { self.marked(.yes) == [0] }),
            ("D", { self.press(2, "d") }, { self.marked(.no) == [0] }),
            ("clear", { self.store.rate(.undecided) }, { self.store.canUndo }),
            ("3", { self.press(20, "3") }, { self.store.items[0].starRatingState == .stars(.three) }),
            ("color", { self.store.setColorLabel(.red) }, { self.store.items[0].colorLabelState == .label(.red) }),
            ("Trash Selected…", { self.store.requestCleanUp(.selection) }, { self.store.pendingCleanUp == .selection }),
            ("⌘⌫", { self.press(51, "\u{7F}", .command) }, { self.store.isCleaningUp }),
        ]
        for (way, leave) in ways {
            for (name, act, isDone) in actions {
                store.setIndex(0)
                let canvas = try await mountCanvas(), note = "\(name) after \(way)"
                try await leave(canvas)
                XCTAssertFalse(isSeen(0, on: canvas), note)
                let undoes = store.canUndo
                act()
                XCTAssertFalse(isDone() && !undoes, note)
                XCTAssertEqual(store.items[0].ratingState, .undecided, note)
                XCTAssertNil(store.pendingCleanUp, note)
                XCTAssertFalse(store.isCleaningUp, note)
                // The first press shows it, however long the map takes to start moving.
                try await until { self.isSeen(0, on: canvas) }
                try await atRest(canvas)
                act()
                XCTAssertTrue(isDone(), "\(note): the next press acts")
                try await until { !self.store.isCleaningUp }
                store.pendingCleanUp = nil
                while store.canUndo { store.undo(); try await until { !self.store.isCleaningUp } }
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
            }
        }
        // Without a location there is no pin to show; the notice says so.
        store.setIndex(2)
        XCTAssertFalse(press(3, "f"))
        XCTAssertFalse(press(51, "\u{7F}", .command))
        XCTAssertEqual(marked(.yes), [])
    }

    /// The Info panel stays beside the map, and its decision button names no pin.
    func testTheInfoPanelsDecisionButtonOnlyShowsAPhotoOffScreenFirst() async throws {
        show([(48.85, 2.35), (35.60, 139.60), (35.75, 139.80)])
        let canvas = try await mountCanvas()
        XCTAssertEqual(store.currentIndex, 0)
        pan(canvas, south: 35.4, north: 35.95, west: 139.3, east: 140.1)
        try await until { self.isSeen(1, on: canvas) && self.isSeen(2, on: canvas) }
        store.toggleRating(at: store.currentIndex)
        XCTAssertEqual(marked(.yes), [])
        try await atRest(canvas)
        XCTAssertTrue(isSeen(0, on: canvas))
        store.toggleRating(at: store.currentIndex)
        XCTAssertEqual(marked(.yes), [0])
    }

    /// A drag in Grid can select one photo. The toolbar shows no count for it.
    func testASelectionOfOneIsNoReasonToActUnseen() async throws {
        let trash = try await open([(48.85, 2.35), (35.60, 139.60), (35.75, 139.80)])
        let canvas = try await mountCanvas()
        pan(canvas, south: 35.4, north: 35.95, west: 139.3, east: 140.1)
        try await until { self.isSeen(1, on: canvas) && self.isSeen(2, on: canvas) }
        store.setSelection([0])
        XCTAssertEqual(store.selectedIndices, [0])
        press(3, "f")
        XCTAssertEqual(marked(.yes), [])
        try await atRest(canvas)
        XCTAssertTrue(isSeen(0, on: canvas))
        pan(canvas, south: 35.4, north: 35.95, west: 139.3, east: 140.1)
        try await until { self.isSeen(1, on: canvas) && !self.isSeen(0, on: canvas) }
        press(51, "\u{7F}", .command)
        try await atRest(canvas)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(store.items.count, 3)
        press(3, "f")
        XCTAssertEqual(marked(.yes), [0])
    }

    func testAPhotoNearThePoleCanStillBeMarked() async throws {
        show([(84, 20), (10, 20), (-84, 20)])
        store.setIndex(1)
        let canvas = try await mountCanvas()
        canvas.fit(WorldRect(x: 0, y: 0, width: 1, height: 1), animated: false)
        for index in [0, 2] {
            store.setIndex(index)
            try await atRest(canvas)
            press(3, "f")
            XCTAssertTrue(isSeen(index, on: canvas), "Photo \(index)")
            XCTAssertTrue(marked(.yes).contains(index), "Photo \(index)")
        }
    }

    // MARK: - A steady rhythm

    func testQuickArrowsKeepTheCurrentPhotoInView() async throws {
        for gap in [100, 200, 400, 700] {
            show([(10, 20), (10, 21.6), (10, 19.4), (10, 60)])
            store.setIndex(0)
            let canvas = try await mountCanvas()
            pan(canvas, south: 9.4, north: 10.6, west: 19.1, east: 20.9)
            try await until { self.isSeen(0, on: canvas) }
            // Right after a jump MapKit doesn't glide, and there is nothing to test.
            try await Task.sleep(for: .milliseconds(400))
            press(124, "\u{F703}")
            try await Task.sleep(for: .milliseconds(gap))
            if gap < 700 { XCTAssertLessThan(canvas.visibleRect.midX, 0.5599, "Still gliding to photo 1") }
            press(124, "\u{F703}")
            XCTAssertEqual(store.currentIndex, 2)
            try await Task.sleep(for: .milliseconds(100))
            try await atRest(canvas)
            XCTAssertTrue(isSeen(2, on: canvas), "→ → \(gap) ms apart")
            press(2, "d")
            XCTAssertEqual(marked(.no), [2], "\(gap) ms")
        }
    }

    func testASteadyRhythmIsNeverSwallowed() async throws {
        fixture.defaults.set(true, forKey: ReviewPreferences.Keys.advancesAfterDecision)
        for gap in [100, 200, 400, 700] {
            show([(10, 20), (10, 21.6), (10, 19.4), (10, 21.6), (10, 19.4), (10, 21.6)])
            store.setIndex(0)
            let canvas = try await mountCanvas()
            pan(canvas, south: 9.4, north: 10.6, west: 19.1, east: 20.9)
            try await until { self.isSeen(0, on: canvas) }
            // Right after a jump MapKit doesn't glide, and there is nothing to test.
            try await Task.sleep(for: .milliseconds(400))
            for count in 1...5 {
                XCTAssertTrue(canvas.isInView(store.currentIndex), "Photo \(store.currentIndex) is on its way, \(gap) ms")
                press(3, "f")
                XCTAssertEqual(marked(.yes), Array(0..<count), "\(gap) ms")
                try await Task.sleep(for: .milliseconds(gap))
            }
            try await atRest(canvas)
            XCTAssertEqual(store.currentIndex, 5)
            XCTAssertTrue(isSeen(5, on: canvas), "\(gap) ms")
        }
    }

    // MARK: - Controls over pins

    func testMapKitsControlsWinOverThePinsBeneath() async throws {
        show([(10, 20), (10, 20), (40, 60)])
        let canvas = try await mountCanvas()
        let window = try XCTUnwrap(windows.last), size = canvas.view.bounds.size
        func control(_ name: String) throws -> CGRect {
            func find(_ view: NSView) -> NSView? { String(describing: type(of: view)).contains(name) ? view : view.subviews.lazy.compactMap(find).first }
            let view = try XCTUnwrap(find(canvas.mapView), name)
            return view.convert(view.bounds, to: canvas.view)
        }
        /// Slides the lone photo's pin under a point.
        func slide(under point: CGPoint) async throws {
            let visible = canvas.visibleRect, spot = WorldPoint(store.items[2].location!)
            let down = canvas.view.isFlipped ? point.y : size.height - point.y
            let foot = down + Double(PhotoPinView.side) / 2 + Double(PhotoPinView.pointerHeight)
            canvas.mapView.setVisibleMapRect(MKMapRect(WorldRect(x: spot.x - visible.width * point.x / size.width,
                y: spot.y - visible.height * foot / size.height, width: visible.width, height: visible.height)), animated: false)
            try await until {
                guard let pin = canvas.pinsForTesting.first(where: { $0.itemIndices == [2] }), canvas.isInPlaceForTesting(pin),
                      let view = canvas.pinViewForTesting(pin) else { return false }
                return view.convert(view.bounds, to: canvas.view).contains(point)
            }
            store.selectOnMap([0, 1], modifiers: [])
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int, _ modifiers: NSEvent.ModifierFlags = []) throws {
            if type == .leftMouseDown { eventNumber += 1 }
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.view.convert(point, to: nil), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: eventNumber, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
            NSApp.postEvent(event, atStart: type == .leftMouseDown)
        }
        /// A button tracks the pointer in its own loop, so the release waits in the queue.
        func click(_ point: CGPoint, clicks: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) throws {
            try send(.leftMouseUp, point, clicks: clicks, modifiers)
            try send(.leftMouseDown, point, clicks: clicks, modifiers)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSApp.nextEvent(matching: .init(rawValue: 1 << type.rawValue), until: .distantPast, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
        let zoom = try control("MKZoomControl"), legal = try control("MKAttributionLabel")
        for (name, point) in [("zoom", CGPoint(x: zoom.maxX - zoom.width / 4, y: zoom.midY + zoom.height / 4)), ("legal", CGPoint(x: legal.midX, y: legal.midY))] {
            for (kind, clicks, modifiers) in [("click", [1], []), ("double-click", [1, 2], []), ("⇧-click", [1], .shift)] as [(String, [Int], NSEvent.ModifierFlags)] {
                try await slide(under: point)
                let width = canvas.visibleRect.width
                if name == "zoom" { for count in clicks { try click(point, clicks: count, modifiers) } }
                // The legal link opens a web page, so nothing clicks it here.
                else { for count in clicks { canvas.clickForTesting(at: point, count: count, modifiers: modifiers) } }
                XCTAssertEqual(store.selectedIndices, [0, 1], "\(kind) on \(name)")
                XCTAssertEqual(store.viewMode, .map, "\(kind) on \(name)")
                if name == "zoom" { try await until { canvas.visibleRect.width != width } }
                try await atRest(canvas)
            }
            // A right-click asks the view under the pointer, then what holds it.
            try await slide(under: point)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.view.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let content = try XCTUnwrap(window.contentView)
            var view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
            XCTAssertNotNil(view)
            while let next = view {
                XCTAssertNil(next.menu(for: event), "right-click on \(name): \(type(of: next))")
                view = next.superview
            }
        }
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - A pin's menu

    func testAPinsMenuMarksTheWholeSelectionItBelongsTo() async throws {
        fixture.defaults.set(true, forKey: ReviewPreferences.Keys.advancesAfterDecision)
        show([(10, 20), (30, 40), (50, 60), (50, 60), (-20, -30)])
        let canvas = try await mountCanvas()
        let titles = MediaTileAccessibility.RatingAction.allCases.map { L10n.label($0.rawValue) }
        for members in [[1], [2, 3]] {
            let pin = try XCTUnwrap(canvas.pinsForTesting.first { $0.itemIndices == members })
            for (selection, covered) in [([0, 1, 2, 3], [0, 1, 2, 3]), ([0, 4], members), ([], members)] {
                for title in titles {
                    let isClear = title == titles[2], note = "\(title) on \(members) with \(selection) selected"
                    for index in store.items.indices { store.items[index].setRating(isClear ? .yes : .undecided, ratedAt: Date()) }
                    store.rebuildDerivedDataForTesting()
                    store.setIndex(0)
                    if !selection.isEmpty { store.selectOnMap(selection, modifiers: []) }
                    let menu = try XCTUnwrap(canvas.menuForTesting(pin))
                    let count = selection.count == 4 ? L10n.plural("%lld selected", 4) : nil
                    XCTAssertEqual(menu.items.first(where: \.isSectionHeader)?.title, count, note)
                    let spoken = [title, count].compactMap { $0 }.joined(separator: ", ")
                    XCTAssertTrue(canvas.accessibilityActions(for: pin).contains { $0.name == spoken }, "\(note): \(spoken)")
                    let item = try XCTUnwrap(menu.items.first { $0.title == title })
                    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
                    let changed = store.items.indices.filter { (store.items[$0].rating == .undecided) == isClear }
                    XCTAssertEqual(changed, covered, note)
                    XCTAssertTrue(store.effectiveSelection == Set(covered), "\(note): what was marked stays in play")
                }
            }
        }
    }

    // MARK: - Before Show Map

    func testNothingIsOfferedForTheTrashBeforeShowMap() async throws {
        show([(10, 20), nil, (50, 60)])
        store.viewMode = .map
        func isOffered(_ id: String) throws -> Bool { try XCTUnwrap(ActionPaletteView(store: store).actions.first { $0.id == id }).isEnabled }
        store.items[0].setRating(.no, ratedAt: Date())
        store.rebuildDerivedDataForTesting()
        for scope in [CleanUpScope.filtered, .selected] {
            store.cleanUpScope = scope
            for mode in [CleanUpMode.selection] + (scope == .selected ? [.trashNo] : []) {
                XCTAssertFalse(store.hasCleanUpTargets(for: mode), "\(mode) \(scope)")
                store.requestCleanUp(mode)
                XCTAssertNil(store.pendingCleanUp, "\(mode) \(scope)")
                store.performCleanUp(mode)
                XCTAssertFalse(store.isCleaningUp, "\(mode) \(scope)")
            }
        }
        XCTAssertFalse(try isOffered("trash-selection"))
        XCTAssertFalse(try isOffered("trash-no"))
        XCTAssertFalse(try isOffered("mark-yes"))
        store.cleanUpScope = .filtered
        XCTAssertTrue(try isOffered("trash-no"), "The whole list needs no map")
        _ = try await mountCanvas()
        XCTAssertTrue(try isOffered("trash-selection"))
        store.requestCleanUp(.selection)
        XCTAssertEqual(store.pendingCleanUp, .selection)
        store.pendingCleanUp = nil
    }

    // MARK: - The rule itself

    /// Random clicks, keys, pans, zooms and filters. The test keeps its own
    /// record of what was selected on purpose and looks at the pins themselves.
    func testNothingUnseenIsEverMarkedOrTrashed() async throws {
        var seed: UInt64 = 20_261_224
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        let spots: [Place] = [(10, 20), (10, 20), (10.4, 20.5), (30, 40), (31, 41), (-20, -30), (50, 60), (50.001, 60.001)]
        let trash = try await open((0..<32).map { $0 % 7 == 3 ? nil : spots[$0 % spots.count] })
        let canvas = try await mountCanvas(CGSize(width: 1100, height: 750))
        var chosen: Set<Int> = [], log: [String] = [], acted = 0, shown = 0, trashed = 0
        func located() -> Set<Int> { Set(store.visibleIndices.filter { store.items[$0].location != nil }) }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(20))
            await store.mapReview.waitForPointsForTesting()
            try await until {
                store.mapReview.points?.itemIndices == MapPointSet(items: store.items, visibleIndices: store.visibleIndices).itemIndices
                    && canvas.levelForTesting?.step == MapClusterLevel.step(pointsPerWorld: Double(canvas.mapView.bounds.width) / canvas.visibleRect.width)
            }
            try await atRest(canvas)
        }
        // On a busy Mac it goes on until enough has happened.
        let start = ContinuousClock.now
        while ContinuousClock.now < start + .seconds(25)
                || (ContinuousClock.now < start + .seconds(75) && (acted <= 20 || shown <= 3 || trashed == 0)) {
            let isAtRest = random(3) > 0
            if isAtRest { try await settle() }
            let pins = canvas.pinsForTesting.filter { canvas.isInPlaceForTesting($0) }.sorted { $0.itemIndices[0] < $1.itemIndices[0] }
            let current = store.currentIndex
            switch random(18) {
            case 0, 1, 2, 3:
                guard isAtRest, !pins.isEmpty else { continue }
                let pin = pins[random(pins.count)], modifiers: NSEvent.ModifierFlags = [[], [], .command, .shift][random(4)]
                log.append("click \(pin.itemIndices) \(modifiers.rawValue)")
                var next = modifiers.isEmpty ? [] : chosen
                let joins = !modifiers.isEmpty && next.isEmpty && isSeen(current, on: canvas)
                if joins { next = [current] }
                if modifiers == .command, next.isSuperset(of: pin.itemIndices) { next.subtract(pin.itemIndices) } else { next.formUnion(pin.itemIndices) }
                canvas.clickForTesting(pin, modifiers: modifiers)
                // One photo alone is current, not a selection.
                chosen = next.count > 1 ? next : []
            case 4: log.append("⌘A"); press(0, "a", .command); chosen = located().count > 1 ? located() : []
            case 5: log.append("esc"); press(53, "\u{1B}"); chosen = []
            case 6: log.append("arrow"); press(random(2) == 0 ? 124 : 123, " ")
                // At either end of the list nothing changes.
                if store.currentIndex != current { chosen = [] }
            case 7, 11, 12:
                let place = spots[random(spots.count)], reach = [0.5, 4, 20][random(3)]
                log.append("pan \(place) \(reach)")
                pan(canvas, south: place.latitude - reach, north: place.latitude + reach, west: place.longitude - reach, east: place.longitude + reach)
            case 8: log.append("zoom"); press(24, random(2) == 0 ? "=" : "-", .command)
            case 9:
                log.append("filter")
                store.filter.excludedDecisionStates = [[], [.yes], [.no]][random(3)]
                store.flushPendingFilter()
                chosen.formIntersection(store.visibleIndices)
            case 10:
                log.append("place")
                store.filter.place = store.filter.place == nil ? .area(GeoArea(south: 9, north: 42, west: 19, east: 42)) : nil
                chosen.formIntersection(store.visibleIndices)
            default:
                let before = store.items.map(\.rating), names = store.items.map(\.displayName)
                let key = random(8), wasSeen = isAtRest && isSeen(current, on: canvas)
                let wasClear = isAtRest && isSeen(current, on: canvas, wellClear: true)
                log.append("\(key == 0 ? "⌘⌫" : key < 5 ? "F" : "D") on \(chosen.sorted()) or \(current), at rest \(isAtRest)")
                if key == 0 { press(51, "\u{7F}", .command) } else { press(key < 5 ? 3 : 2, key < 5 ? "f" : "d") }
                try await until { !self.store.isCleaningUp }
                let gone = Set(try FileManager.default.contentsOfDirectory(atPath: trash.path))
                let touched = key == 0 ? names.indices.filter { gone.contains(names[$0]) } : store.items.indices.filter { store.items[$0].rating != before[$0] }
                acted += touched.isEmpty ? 0 : 1
                trashed += gone.count
                let unseen = Set(touched).subtracting(chosen)
                if !unseen.isEmpty {
                    XCTAssertEqual(unseen, [current], log.suffix(8).joined(separator: "; "))
                    XCTAssertTrue(chosen.isEmpty, log.suffix(8).joined(separator: "; "))
                    // While the map moves, the photo has to arrive. In the
                    // Trash it no longer can, and a mark may filter it out.
                    if isAtRest {
                        XCTAssertTrue(wasSeen, log.suffix(8).joined(separator: "; "))
                    } else if key > 0, store.visibleIndices.contains(current), store.currentIndex == current {
                        try await atRest(canvas)
                        XCTAssertTrue(isSeen(current, on: canvas), log.suffix(8).joined(separator: "; "))
                    }
                } else if touched.isEmpty, chosen.isEmpty, isAtRest, located().contains(current) {
                    XCTAssertFalse(wasClear, "Swallowed: " + log.suffix(8).joined(separator: "; "))
                    try await atRest(canvas)
                    XCTAssertTrue(isSeen(current, on: canvas), "Shown: " + log.suffix(8).joined(separator: "; "))
                    shown += 1
                }
                if key == 0, !gone.isEmpty {
                    store.undo()
                    try await until { !self.store.isCleaningUp }
                    chosen = store.selectedIndices
                } else { chosen.formIntersection(store.visibleIndices) }
            }
            XCTAssertTrue(store.selectedIndices.isSubset(of: chosen), "\(store.selectedIndices.sorted()): " + log.suffix(8).joined(separator: "; "))
            chosen = store.selectedIndices
            if store.visibleIndices.allSatisfy({ store.items[$0].location == nil }) {
                log.append("reset")
                store.resetFilter()
                chosen.formIntersection(store.visibleIndices)
            }
        }
        print("RULE steps \(log.count), marks \(acted), trashed \(trashed), only shown \(shown)")
        XCTAssertGreaterThan(acted, 20)
        XCTAssertGreaterThan(shown, 3)
        XCTAssertGreaterThan(trashed, 0)
    }
}
