#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// A tile host that takes another photo keeps its views, so nothing of the
/// first photo may survive: pixels, badges, press, menu or accessibility.
/// Every check runs right after the host is refilled, before any decode ends.
@MainActor
final class TileRebindTests: XCTestCase {
    func testAnUncachedPhotoNeverShowsThePreviousOne() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try await mount(mode)
            defer { mounted.close() }
            let store = mounted.store
            // Away from the top, so both positions realize the same rows.
            mounted.scroll(rows: 3)
            let marked = mounted.visibleIndices
            for index in marked {
                store.rate(.yes, at: index)
                store.setStarRating(.four, at: index)
                store.setColorLabel(.red, at: index)
            }
            try await mounted.settle()
            // Marking moves the current photo, which can scroll a few rows.
            let first = mounted.visibleIndices.filter(marked.contains)
            XCTAssertGreaterThan(first.count, 2)
            try await waitUntil { first.allSatisfy { ImagePipeline.shared.cachedThumbnail(for: store.items[$0]) != nil } }
            try await mounted.settle()
            for index in first {
                XCTAssertGreaterThan(try mounted.saturation(ofItem: index), 0.12, "\(mode) \(index) shows its photo")
                XCTAssertEqual(Set(try mounted.badges(ofItem: index)), mode == .grid ? [.stars, .label] : [.decision, .stars, .label], "\(mode) \(index)")
            }

            ImagePipeline.shared.dropMemoryCachesForTesting()
            let binds = mounted.document.contentBindCount, hosts = mounted.document.createdHostCount
            mounted.scroll(rows: 10)
            let second = mounted.visibleIndices
            XCTAssertTrue(Set(first).isDisjoint(with: second))
            XCTAssertGreaterThan(mounted.document.contentBindCount, binds)
            XCTAssertEqual(mounted.document.createdHostCount, hosts, "The case under test: hosts are refilled")
            for index in second {
                XCTAssertLessThan(try mounted.saturation(ofItem: index), 0.05, "\(mode) \(index) must wait on a placeholder")
                XCTAssertEqual(try mounted.badges(ofItem: index), mode == .grid ? [] : [.decision])
                let element = try mounted.element(ofItem: index)
                let value = try XCTUnwrap(element.value(forKey: "accessibilityValue") as? String)
                XCTAssertTrue(value.contains(L10n.text("Unmarked")) && value.contains(L10n.text("No stars")), value)
            }
            for index in first { XCTAssertNil(mounted.findElement(ofItem: index), "\(mode) \(index) left") }
            try await waitUntil { second.allSatisfy { ImagePipeline.shared.cachedThumbnail(for: store.items[$0]) != nil } }
            try await mounted.settle()
            for index in second {
                XCTAssertEqual(try mounted.hue(ofItem: index), Double(index % 12) / 12, accuracy: 0.03)
            }
        }
    }

    /// Every way the photo under an open menu can change.
    private enum ListChange: String, CaseIterable {
        case scroll, hideThePhoto, hideItsNeighbors, insertBefore
    }

    /// SwiftUI updates an open menu in place, so a refilled tile must not
    /// reach the menu of the photo it showed before.
    func testAnOpenMenuActsOnItsOwnPhotoOrNothing() async throws {
        let workspace = FakeOpenWithWorkspace()
        let editor = workspace.install("/System/Applications/Preview.app", "com.apple.Preview")
        await PhotoEditorCatalog.shared.replaceWorkspaceForTesting(workspace)
        var shared: [URL] = []
        let present = OriginalFilesSharer.present
        OriginalFilesSharer.present = { shared += $0.urls; $0.didChoose(false); return true }
        defer { OriginalFilesSharer.present = present }

        for mode in [ViewMode.gallery, .grid] {
            for change in [nil] + ListChange.allCases.map(Optional.some) {
                let mounted = try await mount(mode)
                defer { mounted.close() }
                let store = mounted.store
                for item in store.items { workspace.defaults[item.primaryURL.standardizedFileURL] = editor }
                mounted.scroll(rows: 3)
                try await mounted.settle()
                let index = mounted.visibleIndices[mounted.visibleIndices.count / 2], photo = store.items[index]
                let menu = try mounted.openContextMenu(ofItem: index)
                if let change { try await apply(change, to: mounted, pressed: index) }
                // AppKit closes the menu before it runs the chosen action.
                for isOpen in [true, false] {
                    if !isOpen { mounted.close(menu) }
                    let name = "\(mode) \(change?.rawValue ?? "no change") \(isOpen ? "open" : "closed")"
                    store.items.indices.forEach { store.rate(.undecided, at: $0) }
                    store.setSelection([])
                    let opened = workspace.openCount, current = store.currentItem?.id
                    shared = []
                    for title in ["Mark Yes", "Mark No", "Clear Decision", "Mark Yes"].map(L10n.label) + [L10n.text("Share…")] {
                        perform(title, in: menu)
                        mounted.host.layoutSubtreeIfNeeded()
                        let rated = store.items.filter { $0.rating != .undecided }.map(\.id)
                        XCTAssertTrue(rated.isEmpty || rated == [photo.id], "\(name): \(title) rated \(rated), not \(photo.id)")
                    }
                    if let submenu = menu.items.first(where: { $0.title == L10n.text("Open With") })?.submenu {
                        for title in ["Preview", L10n.text("Default App")] { perform(title, in: submenu) }
                    }
                    try await mounted.settle()
                    let files = Set(shared + workspace.opens.dropFirst(opened).flatMap(\.urls)).map(\.lastPathComponent)
                    XCTAssertTrue(files.isEmpty || files == [photo.primaryURL.lastPathComponent], "\(name): handed off \(files)")
                    // A decision makes its photo current; a hidden photo leaves none.
                    let mayBeCurrent = [photo.id, current, nil]
                    XCTAssertTrue(mayBeCurrent.contains(store.currentItem?.id), "\(name): moved to \(store.currentItem?.id ?? "")")
                    // The current photo joins a new selection.
                    if change == nil { store.setIndex(0) }
                    let selects = [L10n.text("Add to Selection"), L10n.text("Remove from Selection")]
                    if let title = menu.items.map(\.title).first(where: selects.contains) { perform(title, in: menu) }
                    let selected = Set(store.selectedIndices.map { store.items[$0].id })
                    XCTAssertTrue(selected.isSubset(of: [photo.id, current, store.currentItem?.id].compactMap { $0 }), "\(name): selected \(selected)")
                    perform(L10n.text("Show in Gallery"), in: menu)
                    XCTAssertTrue(mayBeCurrent.contains(store.currentItem?.id), "\(name): showed \(store.currentItem?.id ?? "")")
                    if change == nil {
                        XCTAssertEqual(photo.rating, .yes, "\(name): the menu works")
                        XCTAssertEqual(files, [photo.primaryURL.lastPathComponent])
                        XCTAssertEqual(workspace.openCount, opened + 2)
                        XCTAssertTrue(selected.contains(photo.id))
                        XCTAssertEqual(store.currentItem?.id, photo.id)
                    }
                }
            }
        }
    }

    /// The next menu of a tile whose last menu outlived its photo.
    func testAMenuOpenedAfterTheListChangedActsOnThePhotoShown() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try await mount(mode)
            defer { mounted.close() }
            let store = mounted.store
            mounted.scroll(rows: 3)
            try await mounted.settle()
            for change in [ListChange.scroll, .insertBefore] {
                let open = try mounted.openContextMenu(ofItem: mounted.visibleIndices[0])
                try await apply(change, to: mounted, pressed: mounted.visibleIndices[0])
                mounted.close(open)
                for index in mounted.visibleIndices {
                    let photo = store.items[index]
                    let menu = try mounted.openContextMenu(ofItem: index)
                    mounted.close(menu)
                    perform(L10n.label("Mark Yes"), in: menu)
                    XCTAssertEqual(store.items.filter { $0.rating == .yes }.map(\.id), [photo.id], "\(mode) \(change)")
                    perform(L10n.label("Clear Decision"), in: menu)
                    XCTAssertEqual(photo.rating, .undecided)
                }
            }
        }
    }

    private func perform(_ title: String, in menu: NSMenu) {
        if let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
    }

    private func apply(_ change: ListChange, to mounted: Mounted, pressed index: Int) async throws {
        let store = mounted.store, name = store.items[index].displayName, count = store.visibleIndices.count
        switch change {
        case .scroll: mounted.scroll(rows: 10)
        case .hideThePhoto: store.filter.searchText = name.contains("PHOTO_05") ? "PHOTO_08" : "PHOTO_05"
        case .hideItsNeighbors: store.filter.searchText = String(name.dropLast(4).suffix(1))
        case .insertBefore:
            let first = store.items[0]
            store.items.insert(PhotoItem(id: "PHOTO_000 \(store.items.count).JPG", primaryURL: first.primaryURL, pairedURL: nil,
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1), at: 0)
            store.rebuildDerivedDataForTesting()
        }
        if change == .hideThePhoto || change == .hideItsNeighbors {
            try await waitUntil { store.visibleIndices.count < count }
        }
        try await mounted.settle()
        try await mounted.settle()
    }

    /// VoiceOver can hold an element, and Grid's decision button, across any change.
    func testAnAccessibilityElementNeverBecomesAnotherPhoto() async throws {
        try await checkHeldElements()
    }

    /// Only with this setting, which VoiceOver turns on, does SwiftUI keep its
    /// elements up to date and move them along when it updates a tile in place.
    func testAnElementVoiceOverReadNeverBecomesAnotherPhoto() async throws {
        _ = NSApplication.shared
        let setting = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: setting)
        defer { NSApp.accessibilitySetValue(false, forAttribute: setting) }
        try await checkHeldElements()
    }

    /// The same photo keeps its tile, or VoiceOver would lose its place.
    func testOnlyAnotherPhotoReplacesATileThatWasRead() {
        let use = TileMenuUse()
        let first = use.identityOfNextTile(showing: "a")
        XCTAssertEqual(use.identityOfNextTile(showing: "b"), first, "nothing read it")
        use.wasReadByAccessibility = true
        XCTAssertEqual(use.identityOfNextTile(showing: "b"), first)
        let second = use.identityOfNextTile(showing: "c")
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(use.identityOfNextTile(showing: "c"), second)
        XCTAssertEqual(use.identityOfNextTile(showing: "a"), second, "nothing read the new tile")
        use.wasReadByAccessibility = true
        XCTAssertNotEqual(use.identityOfNextTile(showing: "b"), second)
    }

    private func checkHeldElements() async throws {
        for mode in [ViewMode.gallery, .grid] {
            for change in ListChange.allCases {
                let mounted = try await mount(mode)
                defer { mounted.close() }
                mounted.scroll(rows: 3)
                try await mounted.settle()
                let store = mounted.store, index = mounted.visibleIndices[0], photo = store.items[index]
                let element = try mounted.element(ofItem: index)
                let actions = (element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? []
                func perform(_ action: NSAccessibilityCustomAction) {
                    _ = action.handler?()
                    if action.handler == nil, let target = action.target as? NSObject, let selector = action.selector { target.perform(selector, with: action) }
                }
                perform(try XCTUnwrap(actions.first { $0.name == L10n.label("Mark Yes") }))
                XCTAssertEqual(photo.rating, .yes, "\(mode): an unchanged list")
                perform(try XCTUnwrap(actions.first { $0.name == L10n.label("Clear Decision") }))
                let decision = SelectionInteractionFixture.elements(mounted.document).first {
                    SelectionInteractionFixture.label($0) == L10n.text("Change decision for \(photo.displayName)")
                }
                XCTAssertEqual(decision != nil, mode == .grid)
                XCTAssertEqual(SelectionInteractionFixture.label(element), photo.displayName)
                try await apply(change, to: mounted, pressed: index)
                let label = SelectionInteractionFixture.label(element), current = store.currentItem?.id
                XCTAssertTrue([nil, "", photo.displayName].contains(label), "\(mode) \(change): became \(label ?? "")")
                func check(_ action: String) {
                    let marked = store.items.filter { $0.ratingState != .undecided || $0.starRatingState != .unrated || $0.colorLabelState != .none }
                    XCTAssertTrue(marked.allSatisfy { $0.id == photo.id }, "\(mode) \(change) \(action): marked \(marked.map(\.id)), not \(photo.id)")
                    // Adding to an empty selection takes the current photo along, like a ⌘-click.
                    XCTAssertTrue(store.selectedIndices.allSatisfy { [current, photo.id].contains(store.items[$0].id) }, "\(mode) \(change) \(action): selected another photo")
                    store.clearSelection()
                    XCTAssertTrue([current, photo.id, nil].contains(store.currentItem?.id), "\(mode) \(change) \(action): made \(store.currentItem?.id ?? "") current")
                }
                for action in actions {
                    perform(action)
                    check(action.name)
                }
                for held in [element, decision].compactMap({ $0 }) {
                    held.perform(NSSelectorFromString("accessibilityPerformPress"))
                    check("press")
                }
            }
        }
    }

    func testAHeldPlayButtonNeverMakesAnotherClipCurrent() async throws {
        let mounted = try await mount(.grid)
        defer { mounted.store.beginTerminationPreparation(); mounted.close() }
        let store = mounted.store
        store.items = store.items.map { item in
            PhotoItem(id: item.id, primaryURL: item.primaryURL.deletingPathExtension().appendingPathExtension("MOV"), pairedURL: nil,
                      captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .video, videoIsPlayable: true, fileSize: 1)
        }
        store.rebuildDerivedDataForTesting()
        try await mounted.settle()
        let play = SelectionInteractionFixture.elements(mounted.document).filter {
            SelectionInteractionFixture.label($0) == L10n.text("Play \(L10n.label(store.items[0].mediaKind.singularLabel))")
        }
        XCTAssertGreaterThan(play.count, 2)
        try await apply(.insertBefore, to: mounted, pressed: mounted.visibleIndices[0])
        let current = store.currentItem?.id
        for button in play {
            button.perform(NSSelectorFromString("accessibilityPerformPress"))
            XCTAssertEqual(store.currentItem?.id, current)
        }
    }

    /// A press that began on one photo ends when its tile takes another in
    /// place, whichever control it began on.
    func testAHeldPressNeverActsOnThePhotoThatTookItsTile() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.items = store.items.map { item in
            PhotoItem(id: item.id, primaryURL: item.primaryURL.deletingPathExtension().appendingPathExtension("MOV"), pairedURL: nil,
                      captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .video, videoIsPlayable: true, fileSize: 1)
        }
        store.rebuildDerivedDataForTesting()
        store.setIndex(2)
        XCTAssertTrue(store.items.allSatisfy(\.isPlayableMedia))
        let sizes = GridTileImageSizes()
        func tile(_ index: Int) -> AnyView {
            AnyView(GridCell(store: store, index: index, id: store.items[index].id, onPointerCurrentChange: {}, tileImageSizes: sizes)
                .environment(\.accessibilityEnabled, true))
        }
        let host = NSHostingView(rootView: tile(0))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 170, height: 200))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws { try send(type, at: point, to: window) }
        func center(_ label: String) throws -> CGPoint {
            let button = try XCTUnwrap(SelectionInteractionFixture.elements(host).first { SelectionInteractionFixture.label($0) == label }, label)
            let frame = window.convertFromScreen(try XCTUnwrap(button.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let surface = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? GridImmediateClickSurface.ClickView }.first { $0.bounds.height > 100 })
        let points = [
            "photo": surface.convert(CGPoint(x: surface.bounds.minX + 30, y: surface.bounds.maxY - 12), to: nil),
            "decision": try center(L10n.text("Change decision for \(store.items[0].displayName)")),
            "play": try center(L10n.text("Play \(L10n.label(store.items[0].mediaKind.singularLabel))")),
        ]
        for (control, point) in points {
            host.rootView = tile(0)
            try await SelectionInteractionFixture.settle(host)
            try mouse(.leftMouseDown, at: point)
            host.rootView = tile(1)
            host.layoutSubtreeIfNeeded()
            try mouse(.leftMouseUp, at: point)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(store.currentIndex, 2, "\(control): the release acted")
            XCTAssertTrue(store.items.allSatisfy { $0.rating == .undecided }, "\(control): the release rated")
            // The next whole press works.
            try mouse(.leftMouseDown, at: point)
            try mouse(.leftMouseUp, at: point)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(store.currentIndex, 1, "\(control): the next press")
            if control == "decision" { XCTAssertEqual(store.items[1].rating, .yes) }
            store.items.indices.forEach { store.rate(.undecided, at: $0) }
            store.setIndex(2)
        }
    }

    /// A press that slid off the button is still held: it acts again when it
    /// slides back, so it must end with its photo too.
    func testAPressThatSlidOffNeverRatesThePhotoThatTookItsTile() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3), sizes = GridTileImageSizes()
        store.setIndex(2)
        func tile(_ index: Int) -> AnyView {
            AnyView(GridCell(store: store, index: index, id: store.items[index].id, onPointerCurrentChange: {}, tileImageSizes: sizes)
                .environment(\.accessibilityEnabled, true))
        }
        let host = NSHostingView(rootView: tile(0))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 170, height: 200))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let button = try XCTUnwrap(decision(of: store.items[0], in: host))
        let on = try center(of: button, in: window), off = CGPoint(x: host.bounds.midX, y: 3)
        for settles in [true, false] {
            func pause() async throws { if settles { try await SelectionInteractionFixture.settle(host) } }
            for (refills, slides) in [(false, 1), (true, 1), (true, 2)] {
                let name = "settles \(settles), refills \(refills), slides \(slides)"
                host.rootView = tile(0)
                try await SelectionInteractionFixture.settle(host)
                try send(.leftMouseDown, at: on, to: window)
                try await pause()
                for slide in 1...slides {
                    try send(.leftMouseDragged, at: off, to: window)
                    try await pause()
                    if slide < slides { try send(.leftMouseDragged, at: on, to: window); try await pause() }
                }
                if refills { host.rootView = tile(1); host.layoutSubtreeIfNeeded(); try await pause() }
                try send(.leftMouseDragged, at: on, to: window)
                try await pause()
                try send(.leftMouseUp, at: on, to: window)
                try await SelectionInteractionFixture.settle(host)
                XCTAssertEqual(store.items.map(\.rating), [refills ? .undecided : .yes, .undecided, .undecided], name)
                store.items.indices.forEach { store.rate(.undecided, at: $0) }
                store.setIndex(2)
                // The next whole press rates the photo shown.
                try send(.leftMouseDown, at: on, to: window)
                try send(.leftMouseUp, at: on, to: window)
                try await SelectionInteractionFixture.settle(host)
                XCTAssertEqual(store.items.map(\.rating), refills ? [.undecided, .yes, .undecided] : [.yes, .undecided, .undecided], name)
                store.items.indices.forEach { store.rate(.undecided, at: $0) }
                store.setIndex(2)
            }
        }
    }

    /// The same press in the mounted Grid, across every way its list can change.
    func testAPressThatSlidOffNeverRatesAnotherPhotoInTheGrid() async throws {
        // An insert refills tiles in no fixed order, so it is tried from several.
        for (change, tile) in ListChange.allCases.map({ ($0, 2) }) + (0..<4).map({ (.insertBefore, $0) }) {
            let mounted = try await mount(.grid)
            defer { mounted.close() }
            if change != .insertBefore { mounted.scroll(rows: 3) }
            try await mounted.settle()
            let store = mounted.store, index = mounted.visibleIndices[tile], photo = store.items[index]
            let button = try XCTUnwrap(decision(of: photo, in: mounted.document))
            let on = try center(of: button, in: mounted.window), off = try mounted.mediaPoint(ofItem: index)
            let hosts = SelectionInteractionFixture.descendants(mounted.document).compactMap { $0 as? ReviewTileHost }
            let host = try XCTUnwrap(hosts.first { $0.convert($0.bounds, to: nil).contains(on) })
            let place = host.convert(on, from: nil)
            try send(.leftMouseDown, at: on, to: mounted.window)
            try await mounted.settle()
            try send(.leftMouseDragged, at: off, to: mounted.window)
            try await mounted.settle()
            // Only the press may hold the button here.
            hosts.forEach { $0.menuUse.wasReadByAccessibility = false }
            try await apply(change, to: mounted, pressed: index)
            // Back over the button of the same tile, wherever the change put it.
            let back = host.window == nil ? on : host.convert(place, to: nil)
            try send(.leftMouseDragged, at: back, to: mounted.window)
            try await mounted.settle()
            try send(.leftMouseUp, at: back, to: mounted.window)
            try await mounted.settle()
            let marked = store.items.filter { $0.rating != .undecided }.map(\.id)
            XCTAssertTrue(marked.isEmpty || marked == [photo.id], "\(change): marked \(marked), not \(photo.id)")
        }
    }

    /// Whatever hands out an element of the tile must note that it did.
    func testEveryWayToReadATileIsNoted() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 1)
        let host = ReviewTileHost(rootView: AnyView(EmptyView()))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 170, height: 200))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        host.rootView = AnyView(GridCell(store: store, index: 0, id: store.items[0].id, onPointerCurrentChange: {}, tileImageSizes: GridTileImageSizes())
            .environment(\.accessibilityEnabled, true)
            .environment(\.tileMenuUse, host.menuUse))
        try await SelectionInteractionFixture.settle(host)
        let middle = try center(of: try XCTUnwrap(decision(of: store.items[0], in: host)), in: window)
        let screen = window.convertPoint(toScreen: middle)

        // Every getter of NSAccessibility, then every attribute of the older API.
        var count: UInt32 = 0
        let methods = try XCTUnwrap(protocol_copyMethodDescriptionList(try XCTUnwrap(NSProtocolFromString("NSAccessibility")), true, true, &count))
        defer { free(methods) }
        let getters = (0..<Int(count)).compactMap { index -> Selector? in
            guard let name = methods[index].name, let types = methods[index].types, types[0] == 64, !name.description.contains(":") else { return nil }
            return name
        }
        XCTAssertGreaterThan(getters.count, 80)
        var reads: [(String, (NSView) -> Any?)] = getters.map { getter in
            (getter.description, { $0.responds(to: getter) ? $0.perform(getter)?.takeUnretainedValue() : nil })
        }
        reads.append(("accessibilityHitTest:", { $0.accessibilityHitTest(screen) }))
        let value = NSSelectorFromString("accessibilityAttributeValue:")
        let names = (host.perform(NSSelectorFromString("accessibilityAttributeNames"))?.takeUnretainedValue() as? [String]) ?? []
        for name in Set(names + ["AXChildren", "AXChildrenInNavigationOrder", "AXVisibleChildren", "AXSelectedChildren", "AXContents", "AXRows",
                                 "AXColumns", "AXVisibleRows", "AXSelectedRows", "AXVisibleCells", "AXSelectedCells", "AXFocusedUIElement",
                                 "AXSharedFocusElements", "AXCustomRotors", "AXSections"]) {
            reads.append((name, { $0.perform(value, with: name)?.takeUnretainedValue() }))
        }
        /// An element of SwiftUI's own, not a view, window or value.
        func handsOutAnElement(_ result: Any?) -> Bool {
            if let list = result as? [Any] { return list.contains(where: handsOutAnElement) }
            guard let object = result as? NSObject, !(object is NSResponder) else { return false }
            return object.responds(to: NSSelectorFromString("accessibilityPerformPress"))
        }
        var handing: [String] = []
        for view in SelectionInteractionFixture.descendants(host) {
            for (name, read) in reads {
                host.menuUse.wasReadByAccessibility = false
                guard handsOutAnElement(read(view)) else { continue }
                handing.append("\(type(of: view)).\(name)")
                XCTAssertTrue(host.menuUse.wasReadByAccessibility, "\(type(of: view)).\(name) hands out an element unnoted")
            }
        }
        XCTAssertGreaterThan(Set(handing).count, 2, "the read is real: \(handing)")
        // Without keyboard focus in the tile this one has no element to give.
        host.menuUse.wasReadByAccessibility = false
        _ = host.accessibilityFocusedUIElement
        XCTAssertTrue(host.menuUse.wasReadByAccessibility)
        host.menuUse.wasReadByAccessibility = false
        XCTAssertTrue(handsOutAnElement(window.accessibilityHitTest(screen)))
        XCTAssertTrue(host.menuUse.wasReadByAccessibility, "a hit test from the window")
    }

    /// SwiftUI answers a hit test on the window from the collection's outer view,
    /// and asks the tile only what AppKit asks for an ordinary click.
    /// Without the flag only the flag's own checks fail here: the element moves
    /// to another photo only for a client in another process.
    func testAnElementFoundByAHitTestNeverBecomesAnotherPhoto() async throws {
        _ = NSApplication.shared
        let setting = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        defer { NSApp.accessibilitySetValue(false, forAttribute: setting) }
        for (mode, on) in [(ViewMode.gallery, true), (.grid, true), (.gallery, false), (.grid, false)] {
            NSApp.accessibilitySetValue(on, forAttribute: setting)
            let mounted = try await mount(mode)
            defer { mounted.close() }
            let store = mounted.store, clip = mounted.document.enclosingScrollView!.contentView
            var held: [(element: NSObject, photo: PhotoItem)] = []
            mounted.scroll(rows: 3)
            // Later rounds read tiles that were replaced once already.
            for round in 1...3 {
                try await mounted.settle()
                let name = "\(mode), setting \(on), round \(round)", hosts = mounted.document.subviews.compactMap { $0 as? ReviewTileHost }
                hosts.forEach { $0.menuUse.wasReadByAccessibility = false }
                let count = held.count
                for y in stride(from: clip.bounds.minY + 5, to: clip.bounds.maxY, by: 15) {
                    for x in stride(from: CGFloat(20), to: clip.bounds.maxX, by: 25) {
                        let point = mounted.window.convertPoint(toScreen: mounted.document.convert(CGPoint(x: x, y: y), to: nil))
                        // Seen from inside the app, most tiles answer as a whole view.
                        guard let element = mounted.window.accessibilityHitTest(point) as? NSObject, !(element is NSView),
                              let label = SelectionInteractionFixture.label(element), !held.contains(where: { $0.element === element }),
                              let photo = store.items.first(where: { label.contains($0.displayName) }) else { continue }
                        held.append((element, photo))
                    }
                }
                XCTAssertGreaterThan(held.count, count, "\(name): found an element")
                XCTAssertTrue(hosts.filter { clip.bounds.intersects($0.frame) }.allSatisfy { $0.menuUse.wasReadByAccessibility }, name)
                mounted.scroll(rows: 6)
                try await mounted.settle()
                for (element, photo) in held {
                    let label = SelectionInteractionFixture.label(element) ?? ""
                    XCTAssertTrue(label.isEmpty || label.contains(photo.displayName), "\(name): \(photo.displayName) became \(label)")
                    let actions = (element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? []
                    _ = actions.first { $0.name == L10n.label("Mark Yes") }?.handler?()
                    element.perform(NSSelectorFromString("accessibilityPerformPress"))
                    let marked = store.items.filter { $0.rating != .undecided }.map(\.id)
                    XCTAssertTrue(marked.isEmpty || marked == [photo.id], "\(name): \(photo.displayName) marked \(marked)")
                    store.items.indices.forEach { store.rate(.undecided, at: $0) }
                }
            }
        }
    }

    /// AppKit hit-tests every tile for every event. Were that a read, the tiles
    /// under a resting pointer would be built again as they scroll by. Not
    /// async: like AppKit, it sends events while the main run loop is idle.
    func testOnlyAccessibilityHitTestsAreReads() throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try mountUnsettled(mode)
            defer { mounted.close() }
            func settle() {
                mounted.host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
                mounted.host.layoutSubtreeIfNeeded()
            }
            settle()
            mounted.scroll(rows: 3)
            settle()
            let point = try mounted.mediaPoint(ofItem: mounted.visibleIndices[2]), window = mounted.window
            let clip = mounted.document.enclosingScrollView!.contentView, start = clip.bounds.minY
            var hosts: [ReviewTileHost] { SelectionInteractionFixture.descendants(mounted.document).compactMap { $0 as? ReviewTileHost } }
            func read() -> Int { hosts.count { $0.menuUse.wasReadByAccessibility } }
            func forget() { hosts.forEach { $0.menuUse.wasReadByAccessibility = false } }
            func hitTest() { _ = window.accessibilityHitTest(window.convertPoint(toScreen: point)) }
            forget()
            for _ in 0..<5 {
                NSApp.sendEvent(SelectionInteractionFixture.wheelEvent(in: window, at: point, y: -40))
                settle()
            }
            XCTAssertGreaterThan(clip.bounds.minY, start, "the event reached the collection")
            try send(.leftMouseDown, at: point, to: window)
            try send(.leftMouseUp, at: point, to: window)
            settle()
            XCTAssertNotEqual(mounted.store.currentIndex, 0, "the click reached the tile")
            XCTAssertEqual(read(), 0, "\(mode): a wheel event or a click")

            // A request that was already waiting when the event came.
            let request = WaitingRequest(hitTest)
            NSApp.sendEvent(SelectionInteractionFixture.wheelEvent(in: window, at: point, y: -1))
            XCTAssertEqual(read(), 0, "\(mode): served early")
            settle()
            XCTAssertTrue(request.wasServed)
            XCTAssertGreaterThan(read(), 0, "\(mode): a request right after a wheel event")

            // A menu or a drag serves requests before its event ends, in any window.
            for loop in [RunLoop.Mode.eventTracking, .modalPanel, WaitingRequest.accessibilityOnly] {
                forget()
                let nested = WaitingRequest(hitTest), tracking = TrackingView(loop: loop)
                let other = SelectionInteractionFixture.mount(tracking, size: CGSize(width: 50, height: 50))
                defer { other.contentView = nil; other.close() }
                try send(.leftMouseDown, at: CGPoint(x: 25, y: 25), to: other)
                XCTAssertTrue(nested.wasServed, "\(loop): served while the event is handled")
                XCTAssertGreaterThan(read(), 0, "\(mode): a request in \(loop)")
            }
        }
    }

    /// Reaches the main run loop as accessibility requests do: through a port,
    /// in the modes theirs is in.
    private final class WaitingRequest: NSObject, PortDelegate {
        static let accessibilityOnly = RunLoop.Mode("com.apple.accessibilityServerIPC")
        private let port: Port = NSMachPort(), serve: () -> Void
        private(set) var wasServed = false

        init(_ serve: @escaping () -> Void) {
            self.serve = serve
            super.init()
            port.setDelegate(self)
            for mode in [RunLoop.Mode.common, Self.accessibilityOnly] { RunLoop.main.add(port, forMode: mode) }
            XCTAssertTrue(port.send(before: .now, components: nil, from: nil, reserved: 0))
        }

        func handle(_ message: PortMessage) {
            serve()
            wasServed = true
            port.invalidate()
        }
    }

    /// Runs the main run loop while it handles a press.
    private final class TrackingView: NSView {
        private let loop: RunLoop.Mode
        init(loop: RunLoop.Mode) { self.loop = loop; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            for _ in 0..<5 { RunLoop.main.run(mode: loop, before: Date(timeIntervalSinceNow: 0.05)) }
        }
    }

    /// Keyboard focus needs a key window, so only the rule is tested here.
    func testWhatEndsWithTheTilesPhoto() {
        func ends(_ pressed: Bool, _ wasPressed: Bool, _ focused: Bool, _ read: Bool) -> Bool {
            DecisionTargetStyle.outlivesItsPhoto(isPressed: pressed, wasPressed: wasPressed, isFocused: focused, wasReadByAccessibility: read)
        }
        XCTAssertFalse(ends(false, false, false, false), "an untouched button stays")
        XCTAssertTrue(ends(true, false, false, false))
        XCTAssertTrue(ends(false, true, false, false))
        XCTAssertTrue(ends(false, false, true, false))
        XCTAssertTrue(ends(false, false, false, true))
    }

    private func send(_ type: NSEvent.EventType, at point: CGPoint, to window: NSWindow) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
    }

    private func decision(of item: PhotoItem, in root: NSView) -> NSObject? {
        SelectionInteractionFixture.elements(root).first {
            SelectionInteractionFixture.label($0) == L10n.text("Change decision for \(item.displayName)")
        }
    }

    private func center(of element: NSObject, in window: NSWindow) throws -> CGPoint {
        let frame = window.convertFromScreen(try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// VoiceOver can hold a tile's decision button while the tile takes another photo.
    func testAHeldDecisionElementNeverRatesThePhotoThatTookItsTile() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3), sizes = GridTileImageSizes()
        func show(_ index: Int, in host: ReviewTileHost) async throws {
            host.rootView = AnyView(GridCell(store: store, index: index, id: store.items[index].id, onPointerCurrentChange: {}, tileImageSizes: sizes)
                .environment(\.accessibilityEnabled, true)
                .environment(\.tileMenuUse, host.menuUse))
            try await SelectionInteractionFixture.settle(host)
        }
        /// The first tile's button, reached by one route only.
        func button(by route: String, in host: ReviewTileHost) throws -> NSObject {
            func nested(_ element: Any) -> [NSObject] {
                guard let object = element as? NSObject else { return [] }
                return [object] + ((object.value(forKey: "accessibilityChildren") as? [Any]) ?? []).flatMap(nested)
            }
            let first = route == "children" ? host.accessibilityChildren() : host.accessibilityChildrenInNavigationOrder()
            return try XCTUnwrap((first ?? []).flatMap(nested).first {
                SelectionInteractionFixture.label($0) == L10n.text("Change decision for \(store.items[0].displayName)")
            }, route)
        }
        let press = NSSelectorFromString("accessibilityPerformPress")
        let host = ReviewTileHost(rootView: AnyView(EmptyView()))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 170, height: 200))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        for route in ["children", "navigation order"] {
            try await show(0, in: host)
            host.menuUse.wasReadByAccessibility = false
            let held = try button(by: route, in: host)
            try await show(1, in: host)
            let next = try XCTUnwrap(decision(of: store.items[1], in: host))
            held.perform(press)
            XCTAssertEqual(store.items[1].rating, .undecided, "\(route): became \(SelectionInteractionFixture.label(held) ?? "")")
            store.items.indices.forEach { store.rate(.undecided, at: $0) }
            next.perform(press)
            XCTAssertEqual(store.items.map(\.rating), [.undecided, .yes, .undecided], route)
            store.items.indices.forEach { store.rate(.undecided, at: $0) }
        }
    }

    /// Items that changed clear the priority list; photos on screen return to it.
    func testPhotosThatStayKeepCuePriorityWhenTheListChanges() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try await mount(mode)
            defer { mounted.close() }
            let store = mounted.store
            store.items.append(PhotoItem(id: "PHOTO_100.JPG", primaryURL: store.items[0].primaryURL, pairedURL: nil,
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1))
            XCTAssertTrue(store.qualityCueInterestIDs.isEmpty)
            store.rebuildDerivedDataForTesting()
            try await mounted.settle()
            let shown = Set(mounted.visibleIndices.map { store.items[$0].id })
            XCTAssertGreaterThan(shown.count, 3)
            XCTAssertTrue(shown.isSubset(of: Set(store.qualityCueInterestIDs)), "\(mode): \(store.qualityCueInterestIDs)")
        }
    }

    /// A photo that stays keeps its tile; only the rest are built again.
    func testAListChangeBuildsOnlyThePhotosThatArrive() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try await mount(mode)
            defer { mounted.close() }
            let store = mounted.store, document = mounted.document
            try await waitUntil { document.pendingTileCount == 0 }
            let binds = document.contentBindCount, before = Set(mounted.realizedIndices)
            store.rate(.yes, at: mounted.visibleIndices[1])
            store.filter.excludedDecisionStates = [.yes]
            try await mounted.settle()
            try await waitUntil { document.pendingTileCount == 0 }
            let after = Set(mounted.realizedIndices)
            XCTAssertGreaterThan(before.intersection(after).count, 5)
            XCTAssertEqual(after.subtracting(before).count, 1)
            XCTAssertEqual(document.contentBindCount, binds + 1, "\(mode)")
        }
    }

    func testCuesOfThePhotosOnScreenComeFirst() async throws {
        for mode in [ViewMode.gallery, .grid] {
            let mounted = try await mount(mode)
            defer { mounted.close() }
            mounted.scroll(rows: 10)
            try await mounted.settle()
            let shown = Set(mounted.visibleIndices.map { mounted.store.items[$0].id })
            XCTAssertTrue(shown.isSubset(of: Set(mounted.store.qualityCueInterestIDs.prefix(40))),
                          "\(mode): \(shown) not in \(mounted.store.qualityCueInterestIDs)")
        }
    }

    /// Grid reads these sizes to tell a drag on the photo from one beside it.
    func testTilesTradingPhotosKeepBothImageSizes() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let items = try fixture.readyStore(count: 2).items, sizes = GridTileImageSizes()
        func tile(_ index: Int) -> ThumbnailView {
            ThumbnailView(item: items[index], isCurrent: false, onImageSizeChange: sizes.report)
        }
        for item in items { _ = await ImagePipeline.shared.thumbnail(for: item) }
        let hosts = [NSHostingView(rootView: tile(0)), NSHostingView(rootView: tile(1))]
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 340, height: 170))
        for (index, host) in hosts.enumerated() {
            host.frame = CGRect(x: 170 * index, y: 0, width: 170, height: 170)
            content.addSubview(host)
        }
        let window = SelectionInteractionFixture.mount(content, size: content.frame.size)
        defer { window.contentView = nil; window.close() }
        for order in [[0, 1], [1, 0], [0, 1]] {
            for (host, index) in zip(hosts, order) { host.rootView = tile(index) }
            try await SelectionInteractionFixture.settle(content)
            for item in items { XCTAssertNotNil(sizes[item.contentRevision], "\(order) \(item.id)") }
        }
        hosts[0].rootView = tile(1)
        try await SelectionInteractionFixture.settle(content)
        XCTAssertNil(sizes[items[0].contentRevision])
        XCTAssertNotNil(sizes[items[1].contentRevision])
    }

    func testAPhotosTileNeverShowsThePreviousAsset() async throws {
        let provider = OnePhotosImage()
        let session = PhotosMediaSession(provider: provider, folder: FileManager.default.temporaryDirectory)
        func tile(_ asset: String) -> some View {
            ThumbnailView(item: PhotoItem(primaryFile: PhotoFile(id: asset, url: URL(fileURLWithPath: "/tmp/\(asset).jpg"),
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 0,
                photosMedia: PhotosMediaReference(assetID: asset, session: session))), isCurrent: false)
        }
        let host = NSHostingView(rootView: tile("loaded"))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 170, height: 170))
        defer { window.contentView = nil; window.close() }
        func red() throws -> Double {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.genericRGB))
            return Double(color.saturationComponent)
        }
        for _ in 0..<100 where try red() < 0.8 { try await Task.sleep(for: .milliseconds(20)); host.layoutSubtreeIfNeeded() }
        XCTAssertGreaterThan(try red(), 0.8)
        host.rootView = tile("waiting")
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThan(try red(), 0.1)
    }

    // MARK: Support

    /// Loads a red image for the asset "loaded" and never finishes any other.
    private struct OnePhotosImage: PhotosMediaProvider {
        func image(assetID: String, pixels: Int, network: Bool,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> PhotosReviewImage {
            if assetID != "loaded" { try await Task.sleep(for: .seconds(60)) }
            let image = NSImage(size: CGSize(width: 90, height: 90), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
            return PhotosReviewImage(image: image, pixels: image.size)
        }
        func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 { throw CancellationError() }
        func preheat(assetIDs: [String]) async {}
        func stop() async {}
    }

    @MainActor
    private struct Mounted {
        let fixture: SelectionInteractionFixture
        let store: SessionStore
        let host: NSView
        let window: NSWindow
        let document: ReviewCollectionDocument
        let mode: ViewMode

        func close() {
            store.beginTerminationPreparation()
            window.contentView = nil
            window.close()
            fixture.remove()
        }

        func settle() async throws { try await SelectionInteractionFixture.settle(host) }

        private var clip: NSClipView { document.enclosingScrollView!.contentView }

        /// Items wholly in view.
        var visibleIndices: [Int] {
            guard let projection = document.projection, let geometry = document.geometry else { return [] }
            return geometry.elements(in: clip.bounds, projection: projection).compactMap {
                guard case .item(let position) = $0.key, clip.bounds.contains($0.frame) else { return nil }
                return projection.entries[position].index
            }
        }

        /// Items with a tile, on screen or in the overscan row.
        var realizedIndices: [Int] {
            guard let projection = document.projection, let geometry = document.geometry else { return [] }
            return geometry.elements(in: clip.bounds.insetBy(dx: 0, dy: -(geometry.itemHeight + geometry.spacing)),
                                     projection: projection).compactMap {
                guard case .item(let position) = $0.key else { return nil }
                return projection.entries[position].index
            }
        }

        func scroll(rows: Int) {
            let geometry = document.geometry!
            let y = clip.bounds.minY + CGFloat(rows) * (geometry.itemHeight + geometry.spacing)
            clip.setBoundsOrigin(CGPoint(x: 0, y: y))
            host.layoutSubtreeIfNeeded()
        }

        /// The tile's square or Browser slot, in the document.
        func slot(ofItem index: Int) throws -> CGRect {
            let projection = try XCTUnwrap(document.projection), geometry = try XCTUnwrap(document.geometry)
            let position = try XCTUnwrap(projection.entries.firstIndex { $0.index == index })
            let frame = try XCTUnwrap(geometry.itemFrame(at: position, projection: projection))
            return mode == .grid ? CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.width) : frame
        }

        private func media(ofItem index: Int) throws -> CGRect {
            TileMediaGeometry.fittedRect(in: try slot(ofItem: index), imageSize: CGSize(width: 480, height: 320),
                                         alignment: mode == .grid ? .bottom : .center)
        }

        func mediaPoint(ofItem index: Int) throws -> CGPoint {
            let media = try media(ofItem: index)
            return document.convert(CGPoint(x: media.midX, y: media.midY), to: nil)
        }

        func badges(ofItem index: Int) throws -> [BrowserBadgeRole] {
            let slot = try slot(ofItem: index)
            return SelectionInteractionFixture.descendants(document).compactMap { view in
                guard let marker = view as? BrowserBadgeMarker.MarkerView, marker.bounds.width >= 1 else { return nil }
                let frame = marker.convert(marker.bounds, to: document)
                return slot.contains(CGPoint(x: frame.midX, y: frame.midY)) ? marker.role : nil
            }
        }

        func findElement(ofItem index: Int) -> NSObject? {
            let name = store.items[index].displayName
            return SelectionInteractionFixture.elements(document).first { SelectionInteractionFixture.label($0) == name }
        }

        func element(ofItem index: Int) throws -> NSObject {
            try XCTUnwrap(findElement(ofItem: index), "No element for \(store.items[index].displayName)")
        }

        func contextMenu(ofItem index: Int) throws -> NSMenu {
            let point = try mediaPoint(ofItem: index)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            var view = window.contentView?.superview?.hitTest(point), menu: NSMenu?
            while let hit = view, menu == nil { menu = hit.menu(for: event); view = hit.superview }
            let found = try XCTUnwrap(menu, "The tile's native context menu")
            found.delegate?.menuNeedsUpdate?(found)
            return found
        }

        /// Opens the menu as AppKit does, without showing it.
        func openContextMenu(ofItem index: Int) throws -> NSMenu {
            let menu = try contextMenu(ofItem: index)
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
            menu.delegate?.menuWillOpen?(menu)
            for submenu in menu.items.compactMap(\.submenu) {
                submenu.delegate?.menuNeedsUpdate?(submenu)
                submenu.delegate?.menuWillOpen?(submenu)
            }
            return menu
        }

        func close(_ menu: NSMenu) {
            for submenu in menu.items.compactMap(\.submenu) { submenu.delegate?.menuDidClose?(submenu) }
            menu.delegate?.menuDidClose?(menu)
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        }

        /// The photo's flat color below its middle, away from badges and text.
        private func color(ofItem index: Int) throws -> NSColor {
            let media = try media(ofItem: index)
            let area = CGRect(x: media.midX - 6, y: media.minY + media.height * 0.72, width: 12, height: 6)
            let bitmap = try XCTUnwrap(document.bitmapImageRepForCachingDisplay(in: area))
            document.cacheDisplay(in: area, to: bitmap)
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
            return try XCTUnwrap(color.usingColorSpace(.genericRGB))
        }

        func saturation(ofItem index: Int) throws -> Double { Double(try color(ofItem: index).saturationComponent) }
        func hue(ofItem index: Int) throws -> Double { Double(try color(ofItem: index).hueComponent) }
    }

    private func mount(_ mode: ViewMode) async throws -> Mounted {
        let mounted = try mountUnsettled(mode)
        try await mounted.settle()
        return mounted
    }

    private func mountUnsettled(_ mode: ViewMode) throws -> Mounted {
        let fixture = try SelectionInteractionFixture()
        let store = try fixture.readyStore(count: 100)
        store.viewMode = mode
        store.setIndex(0)
        let host = NSHostingView(rootView: Group {
            if mode == .gallery { BrowserView(store: store) } else { GridView(store: store) }
        }.environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(
            width: mode == .gallery ? BrowserView.width : 700, height: 560))
        host.layoutSubtreeIfNeeded()
        let document = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? ReviewCollectionDocument }.first)
        return Mounted(fixture: fixture, store: store, host: host, window: window, document: document, mode: mode)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
    }
}
#endif
