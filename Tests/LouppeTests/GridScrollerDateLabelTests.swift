import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Real AppKit knob drags through the mounted Grid. Events are app-local and
/// the windows stay offscreen; nothing is posted to the desktop.
@MainActor
final class GridScrollerDateLabelTests: XCTestCase {
    private struct Sample {
        let clipX: CGFloat
        let clipY: CGFloat
        let text: String?
        let expected: String?
        let frame: CGRect
        let knob: CGRect
        let clip: CGRect
        let scroller: CGRect
        let visible: Bool
    }

    /// AppKit treats a press in a non-key window as a first click, which a
    /// native scroller ignores. The offscreen app stays inactive, so report
    /// key status without activating anything.
    ///
    /// While `withholdsFixturePresses` is set, the fixture's numbered mouse
    /// events reach NSApplication (and so the label's event monitor) but not
    /// the window, so AppKit's scroller tracking never runs.
    private final class KeyedWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        var withholdsFixturePresses = false

        override func sendEvent(_ event: NSEvent) {
            if withholdsFixturePresses, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
               event.eventNumber >= GridScrollerDateLabelTests.fixtureEventNumber {
                return
            }
            super.sendEvent(event)
        }
    }

    fileprivate static let fixtureEventNumber = 9_000

    private var samples: [Sample] = []

    override func tearDown() {
        ReviewCollectionKnobLabel.didUpdate = nil
        super.tearDown()
    }

    func testKnobDragShowsMonthBesideKnobAndKeepsVerticalOnlyInLTRAndMirroredGrid() async throws {
        _ = NSApplication.shared
        // In-process AppKit keeps the app's left-to-right scroller side; the
        // SwiftUI direction still mirrors the Grid's columns.
        for rightToLeft in [false, true] {
            try await assertKnobDrag(rightToLeftContent: rightToLeft, leftGutter: false)
        }
    }

    /// AppKit places the scroller from the app-wide direction, which it caches
    /// at first use. Prove the Arabic layout in a child test process launched
    /// with right-to-left direction, as an Arabic system language does.
    func testKnobDragWithNativeRightToLeftScrollerOnTheLeft() async throws {
        _ = NSApplication.shared
        if NSApp.userInterfaceLayoutDirection == .rightToLeft {
            return try await assertKnobDrag(rightToLeftContent: true, leftGutter: true)
        }
        try runInRightToLeftChild("testKnobDragWithNativeRightToLeftScrollerOnTheLeft")
    }

    /// Reruns one test of this suite in a child process launched with the
    /// right-to-left direction and requires it to pass.
    private func runInRightToLeftChild(_ test: String) throws {
        if ProcessInfo.processInfo.environment[Self.childKey] != nil {
            return XCTFail("The child process did not receive the right-to-left direction")
        }
        let bundle = Bundle(for: Self.self).bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
        process.arguments = ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES",
                             "-XCTest", "LouppeTests.GridScrollerDateLabelTests/\(test)", bundle]
        var environment = ProcessInfo.processInfo.environment
        environment[Self.childKey] = "1"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, log)
        XCTAssertTrue(log.contains("Executed 1 test, with 0 failures"), log)
    }

    private static let childKey = "LOUPPE_RTL_KNOB_CHILD"

    private func assertKnobDrag(rightToLeftContent: Bool, leftGutter: Bool) async throws {
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: rightToLeftContent)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        XCTAssertEqual(scroller.frame.midX < scroll.contentView.frame.midX, leftGutter,
                       "The native gutter is on the \(leftGutter ? "left" : "right")")
        let startY = scroll.contentView.bounds.minY
        record(scroll, store: store)
        var injections = 0
        ReviewCollectionKnobLabel.didUpdate = { [unowned self] label in
            // Unconstrained X at every step of the drag is corrected at once.
            injections += 1
            let clip = scroll.contentView
            clip.setBoundsOrigin(NSPoint(x: CGFloat(20 * injections), y: clip.bounds.minY))
            XCTAssertEqual(clip.bounds.minX, 0, accuracy: 0.01, "X injection \(injections)")
            self.capture(label, scroll: scroll, store: store)
        }
        try dragKnob(scroll, to: [0.1, 0.2, 0.3, 0.45, 0.62, 0.8, 0.65, 0.5], diagonal: 45)
        XCTAssertGreaterThanOrEqual(samples.count, 5, "The label updates inside AppKit's tracking loop")
        XCTAssertGreaterThanOrEqual(injections, 5)
        XCTAssertGreaterThanOrEqual(Set(samples.compactMap(\.text)).count, 3, "Several months pass under the knob")
        for sample in samples {
            XCTAssertEqual(sample.clipX, 0, accuracy: 0.01, "X stays zero during the knob drag")
            XCTAssertTrue(sample.visible)
            XCTAssertEqual(sample.text, sample.expected, "Month of the first visible item")
            XCTAssertTrue(sample.clip.insetBy(dx: -0.5, dy: -0.5).contains(sample.frame), "Inside the clip")
            XCTAssertFalse(sample.frame.intersects(sample.scroller), "Never over the scroller")
            if leftGutter {
                XCTAssertEqual(sample.frame.minX, sample.clip.minX + 6, accuracy: 1, "Inboard of the left gutter")
            } else {
                XCTAssertEqual(sample.frame.maxX, sample.clip.maxX - 6, accuracy: 1, "Inboard of the right gutter")
            }
            let clampedTop = sample.clip.minY + 5, clampedBottom = sample.clip.maxY - 5
            if sample.knob.midY - sample.frame.height / 2 > clampedTop,
               sample.knob.midY + sample.frame.height / 2 < clampedBottom {
                XCTAssertEqual(sample.frame.midY, sample.knob.midY, accuracy: 1, "Centered on the knob")
            }
        }
        let label = try XCTUnwrap(scroll.knobLabel)
        XCTAssertFalse(label.isShowing, "Mouse-up hides the label")
        XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 0.01)
        XCTAssertNotEqual(scroll.contentView.bounds.minY, startY, "The knob drag scrolled")
        XCTAssertNil(scroller.accessibilityValueDescription(), "The scroller's own description returns")
        samples = []
    }

    /// The label's hit decision without AppKit's tracking loop: presses reach
    /// the label's event monitor, and the clip moves as AppKit's paging,
    /// jump-to-click and knob tracking would move it, inside the same
    /// live-scroll lifecycle. Native paging, whose loop can read the real
    /// pointer, is checked in `testNativeTrackClicksPageAndJump`.
    func testTrackClicksHoverWheelAndStillPressShowNothing() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let keyed = try XCTUnwrap(window as? KeyedWindow)
        let label = try XCTUnwrap(scroll.knobLabel)
        var shown = 0
        ReviewCollectionKnobLabel.didUpdate = { _ in shown += 1 }

        // A page click, then a jump-to-click that continues as a drag after
        // the knob jumped under the pointer.
        keyed.withholdsFixturePresses = true
        for jump in [false, true] {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            let slot = scroller.rect(for: .knobSlot)
            let trackPoint = CGPoint(x: slot.midX, y: slot.minY + slot.height * 0.85)
            XCTAssertNotEqual(scroller.testPart(scroller.convert(trackPoint, to: nil)), .knob)
            let before = scroll.contentView.bounds.minY
            let drags = jump ? [0.9, 0.95].map { CGPoint(x: slot.midX, y: slot.minY + slot.height * $0) } : []
            let offsets = jump
                ? ([trackPoint] + drags).map { knobOffset(scroll, under: $0) }
                : [min(before + scroll.contentView.bounds.height - scroll.verticalPageScroll, maxOffset(scroll))]
            try withheldPress(scroll, at: trackPoint, drags: drags, offsets: offsets)
            XCTAssertNotEqual(scroll.contentView.bounds.minY, before, jump ? "The jump scrolled" : "The page scrolled")
            XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 0.01)
        }
        // Press and release on the knob without moving.
        let still = scroller.rect(for: .knob)
        try withheldPress(scroll, at: CGPoint(x: still.midX, y: still.midY), drags: [],
                          offsets: [scroll.contentView.bounds.minY])
        keyed.withholdsFixturePresses = false
        // Hover over the knob.
        for offset in [CGFloat(0), 4, 8] {
            let point = scroller.convert(CGPoint(x: still.midX, y: still.midY + offset), to: nil)
            let moved = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            NSApp.sendEvent(moved)
        }
        // Wheel, trackpad phases and momentum.
        try VerticalScrollRegression.assertWheelInputStaysVertical(scroll)
        XCTAssertEqual(shown, 0, "Only a drag that began on the knob shows the label")
        XCTAssertFalse(label.isShowing)

        // Positive control: the same delivery starting on the knob shows it.
        var showing = false
        ReviewCollectionKnobLabel.didUpdate = { label in
            shown += 1
            showing = showing || label.isShowing
        }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        keyed.withholdsFixturePresses = true
        let knob = scroller.rect(for: .knob)
        let start = CGPoint(x: knob.midX, y: knob.midY)
        let knobDrags = [CGPoint(x: knob.midX, y: knob.midY + 40), CGPoint(x: knob.midX, y: knob.midY + 80)]
        try withheldPress(scroll, at: start, drags: knobDrags,
                          offsets: [scroll.contentView.bounds.minY] + knobDrags.map { knobOffset(scroll, under: $0) })
        keyed.withholdsFixturePresses = false
        XCTAssertGreaterThan(shown, 0, "A press on the knob arms the label")
        XCTAssertTrue(showing, "The knob drag showed the label")
        XCTAssertFalse(label.isShowing, "The end of the drag hides it")

        // A native knob drag right after the wheel still works.
        shown = 0
        try dragKnob(scroll, to: [0.4, 0.6], diagonal: 0)
        XCTAssertGreaterThan(shown, 0)
    }

    /// AppKit's own paging and Option jump-to-click. Its tracking loop may
    /// read the real pointer and buttons, so this runs only while the desktop
    /// is handed over.
    func testNativeTrackClicksPageAndJump() async throws {
        try requireForegroundUI()
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        var shown = 0
        ReviewCollectionKnobLabel.didUpdate = { _ in shown += 1 }

        // Page and jump-to-click (Option flips the system preference), then a
        // drag that continues after the knob jumped under the pointer.
        for modifiers: NSEvent.ModifierFlags in [[], .option] {
            let clip = scroll.contentView
            clip.scroll(to: .zero)
            scroll.reflectScrolledClipView(clip)
            let slot = scroller.rect(for: .knobSlot)
            let trackPoint = CGPoint(x: slot.midX, y: slot.minY + slot.height * 0.85)
            let part = scroller.testPart(scroller.convert(trackPoint, to: nil))
            XCTAssertNotEqual(part, .knob)
            let before = clip.bounds.minY
            // Any movement counts, even a late one or one that later returns.
            let moved = XCTNSNotificationExpectation(name: NSView.boundsDidChangeNotification, object: clip)
            moved.handler = { _ in MainActor.assumeIsolated { clip.bounds.minY != before } }
            try press(scroll, at: trackPoint, drags: [0.9, 0.95].map { CGPoint(x: slot.midX, y: slot.minY + slot.height * $0) },
                      modifiers: modifiers)
            await fulfillment(of: [moved], timeout: 2)
            print("NATIVE TRACK CLICK modifiers=\(modifiers.rawValue) part=\(part.rawValue) "
                  + "before=\(before) after=\(clip.bounds.minY)")
            XCTAssertNotEqual(clip.bounds.minY, before, "Track click scrolls natively")
            XCTAssertEqual(clip.bounds.minX, 0, accuracy: 0.01)
        }
        XCTAssertEqual(shown, 0, "Only a drag that began on the knob shows the label")
        XCTAssertFalse(try XCTUnwrap(scroll.knobLabel).isShowing)
    }

    func testOtherSortKeysShowNothingAndDescendingAndUndatedTailRead() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        record(scroll, store: store)

        // The undated tail is longer than the viewport.
        try dragKnob(scroll, to: [0.5, 1], diagonal: 0)
        XCTAssertEqual(samples.last?.text, L10n.text("Unknown date"))
        XCTAssertEqual(samples.last?.expected, L10n.text("Unknown date"))

        // Newest first keeps undated items last.
        samples = []
        store.sort = PhotoSort(key: .captureDate, ascending: false)
        try await settle(host)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try dragKnob(scroll, to: [0.03, 0.2], diagonal: 0)
        let first = try XCTUnwrap(samples.first)
        XCTAssertEqual(first.text, first.expected)
        XCTAssertTrue(samples.allSatisfy { $0.text == $0.expected })
        // Newest months come first while the knob moves down.
        let months = Dictionary(uniqueKeysWithValues: (1...12).map { (AppDateFormat.yearAndMonth(month($0)), $0) })
        let order = samples.compactMap { $0.text.flatMap { months[$0] } }
        XCTAssertEqual(order.count, samples.count)
        XCTAssertGreaterThanOrEqual(order.first ?? 0, 9, "Starts among the newest months: \(order)")
        XCTAssertEqual(order, order.sorted(by: >), "Descending months: \(order)")

        for key in [PhotoSort.Key.name, .fileType] {
            samples = []
            store.sort = PhotoSort(key: key, ascending: true)
            try await settle(host)
            try dragKnob(scroll, to: [0.2, 0.4, 0.7], diagonal: 0)
            XCTAssertTrue(samples.isEmpty, "\(key) sort shows no label")
            XCTAssertFalse(scroll.knobLabel?.isShowing ?? false)
            XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 0.01)
        }
    }

    func testLargeGridDragDoesNotRebuildProjectionOrGeometry() async throws {
        _ = NSApplication.shared
        let store = datedStore(dated: 100_000, undated: 0)
        var projections = 0
        GridCollectionContent.didBuildProjection = { projections += 1 }
        defer { GridCollectionContent.didBuildProjection = nil }
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let document = try XCTUnwrap(scroll.documentView as? ReviewCollectionDocument)
        let geometry = document.geometryGeneration
        let projection = document.projectionGeneration
        let builtProjections = projections
        let label = try XCTUnwrap(scroll.knobLabel)
        let lookups = label.lookupCount
        var updates = 0
        ReviewCollectionKnobLabel.didUpdate = { _ in updates += 1 }
        try dragKnob(scroll, to: [0.1, 0.35, 0.6, 0.85, 0.99], diagonal: 0)
        XCTAssertGreaterThan(updates, 0)
        XCTAssertLessThanOrEqual(label.lookupCount - lookups, updates, "One indexed lookup per update at most")
        XCTAssertEqual(document.geometryGeneration, geometry)
        XCTAssertEqual(document.projectionGeneration, projection)
        XCTAssertEqual(projections, builtProjections, "No prepared projection rebuild")
        XCTAssertLessThanOrEqual(document.retainedHostCount, 200, "Only viewport cells stay realized")
    }

    /// Work per knob drag: one month format per newly exposed first row and
    /// one re-host and fit per month change, never more. Formats stay
    /// uncached and fits unreused: both cost little next to realizing a row.
    func testKnobDragFormatsPerFirstRowAndFitsPerMonthChange() async throws {
        _ = NSApplication.shared
        let store = datedStore(dated: 100_000, undated: 0)
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let label = try XCTUnwrap(scroll.knobLabel)
        var texts: [String] = []
        ReviewCollectionKnobLabel.didUpdate = { label in label.text.map { texts.append($0) } }

        // Small steps inside one month (each month is a twelfth of the travel).
        var lookups = label.lookupCount, fits = label.fitCount
        try dragKnob(scroll, to: (0..<12).map { 0.27 + CGFloat($0) * 0.004 }, diagonal: 0)
        let sameMonth = (updates: texts.count, formats: label.lookupCount - lookups, fits: label.fitCount - fits)
        XCTAssertEqual(Set(texts).count, 1, "The drag stays inside one month")
        XCTAssertGreaterThan(sameMonth.updates, 5)
        XCTAssertLessThanOrEqual(sameMonth.formats, sameMonth.updates, "At most one format per update")
        XCTAssertEqual(sameMonth.fits, 1, "One month, one fit")

        // Jumps back and forth across a month boundary.
        texts = []
        lookups = label.lookupCount
        fits = label.fitCount
        try dragKnob(scroll, to: [0.23, 0.27, 0.23, 0.27, 0.23, 0.27, 0.23, 0.27], diagonal: 0)
        let crossing = (updates: texts.count, formats: label.lookupCount - lookups, fits: label.fitCount - fits,
                        changes: 1 + zip(texts, texts.dropFirst()).filter { $0 != $1 }.count)
        XCTAssertEqual(Set(texts).count, 2, "Two months alternate")
        XCTAssertEqual(crossing.fits, crossing.changes, "One fit per shown month change, none for a repeat")

        // Unit costs behind the decision not to cache.
        guard !texts.isEmpty else { return XCTFail("No month updates to time") }
        let clock = ContinuousClock()
        let dates = (0..<1_000).map { Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 3_600) }
        let format = clock.measure { for date in dates { _ = AppDateFormat.yearAndMonth(date) } } / dates.count
        let overlay = ReviewCollectionKnobLabelOverlay()
        let fit = clock.measure {
            for index in 0..<100 { overlay.show(text: texts[index % texts.count], environment: EnvironmentValues()) }
        } / 100
        print("KNOB_LABEL_WORK same-month updates \(sameMonth.updates) formats \(sameMonth.formats) fits "
              + "\(sameMonth.fits); boundary updates \(crossing.updates) formats \(crossing.formats) fits "
              + "\(crossing.fits) month changes \(crossing.changes); format \(format), re-host+fit \(fit)")
    }

    /// A drag reaching a stretch with no visible entry names no month and
    /// gives VoiceOver the scroller's own value back.
    func testNoVisibleEntryClearsTheMonthAndRestoresTheScrollerValue() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let document = try XCTUnwrap(scroll.documentView as? ReviewCollectionDocument)
        let prior = scroller.accessibilityValueDescription()
        var emptied = false
        var afterEmpty: [(text: String?, showing: Bool, value: String?)] = []
        ReviewCollectionKnobLabel.didUpdate = { label in
            if emptied {
                afterEmpty.append((label.text, label.isShowing, scroller.accessibilityValueDescription()))
                return
            }
            guard let text = label.text, label.isShowing else { return }
            XCTAssertEqual(scroller.accessibilityValueDescription(), text, "VoiceOver reads the month while shown")
            emptied = true
            // The projection loses every entry inside the drag; the next live
            // scroll finds nothing visible.
            document.configure(projection: ReviewCollectionProjection(sections: []), style: .grid(thumbnailSize: 90),
                               controller: nil, rubberBand: nil, environment: EnvironmentValues(),
                               cell: { _ in AnyView(EmptyView()) })
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        }
        try dragKnob(scroll, to: [0.3, 0.5, 0.7], diagonal: 0)
        XCTAssertTrue(emptied)
        let first = try XCTUnwrap(afterEmpty.first, "The label updated after the projection emptied")
        XCTAssertNil(first.text, "No month without a visible entry")
        XCTAssertFalse(first.showing)
        XCTAssertEqual(first.value, prior, "The scroller's own value returns at once, not only at mouse-up")
        for sample in afterEmpty {
            XCTAssertNil(sample.text)
            XCTAssertFalse(sample.showing)
        }
        XCTAssertEqual(scroller.accessibilityValueDescription(), prior)
    }

    func testNewDragNeverOpensWithThePreviousMonth() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        record(scroll, store: store)
        try dragKnob(scroll, to: [0.5, 1], diagonal: 0)
        XCTAssertEqual(samples.last?.text, L10n.text("Unknown date"))
        // New identities the mounted projection has not seen yet: until
        // SwiftUI delivers them, every lookup is stale and resolves nothing.
        store.items = store.items.enumerated().map { index, _ in
            PhotoItem(id: "NEW_\(index).JPG", primaryURL: URL(fileURLWithPath: "/tmp/NEW_\(index).JPG"),
                      pairedURL: nil, captureDate: month(1), cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.rebuildDerivedDataForTesting()
        let label = try XCTUnwrap(scroll.knobLabel)
        label.presentForCapture()
        XCTAssertNil(label.text, "A new presentation starts without the previous drag's month")
        XCTAssertFalse(label.isShowing)
        label.cancel()
        // Once current, a real drag names the new items' month.
        try await settle(host)
        samples = []
        try dragKnob(scroll, to: [0.3, 0.6], diagonal: 0)
        XCTAssertFalse(samples.isEmpty)
        for sample in samples {
            XCTAssertTrue(sample.visible)
            XCTAssertEqual(sample.text, AppDateFormat.yearAndMonth(month(1)))
        }
    }

    func testItemsChangingMidDragNeverShowAStaleMonth() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        var changedAt: Int?
        samples = []
        ReviewCollectionKnobLabel.didUpdate = { [unowned self] label in
            self.capture(label, scroll: scroll, store: store)
            guard changedAt == nil, self.samples.count == 2 else { return }
            changedAt = self.samples.count
            // A rescan replaces every item inside AppKit's tracking loop.
            store.items = store.items.enumerated().map { index, _ in
                PhotoItem(id: "RESCAN_\(index).JPG", primaryURL: URL(fileURLWithPath: "/tmp/RESCAN_\(index).JPG"),
                          pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
            }
            store.rebuildDerivedDataForTesting()
        }
        try dragKnob(scroll, to: [0.1, 0.2, 0.35, 0.5, 0.65, 0.8], diagonal: 0)
        let changed = try XCTUnwrap(changedAt)
        XCTAssertGreaterThan(samples.count, changed, "The drag continued after the change")
        for sample in samples.dropFirst(changed) where sample.visible {
            XCTAssertEqual(sample.text, sample.expected)
            XCTAssertEqual(sample.text, L10n.text("Unknown date"), "Only the current, undated items are named")
        }
        XCTAssertFalse(try XCTUnwrap(scroll.knobLabel).isShowing)
        XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 0.01)
    }

    func testSwitchingToGalleryMidDragRetiresTheLabel() async throws {
        _ = NSApplication.shared
        let store = datedStore()
        let host = NSHostingView(rootView: SessionView(store: store))
        let window = KeyedWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(host)
        let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? ReviewCollectionScrollView }
            .first { $0.knobLabel != nil })
        let label = try XCTUnwrap(scroll.knobLabel)
        var detachedDuringDrag = false
        var updates = 0
        ReviewCollectionKnobLabel.didUpdate = { _ in
            updates += 1
            guard updates == 2 else { return }
            store.viewMode = .gallery
            host.layoutSubtreeIfNeeded()
            detachedDuringDrag = scroll.window == nil
        }
        try dragKnob(scroll, to: [0.1, 0.2, 0.3, 0.45, 0.6], diagonal: 0)
        try await settle(host)
        XCTAssertTrue(detachedDuringDrag, "The Grid left the window inside the drag")
        XCTAssertEqual(updates, 2, "No update after the Grid retired")
        XCTAssertFalse(label.isShowing)
        XCTAssertNil(scroll.window)
        XCTAssertFalse(descendants(host).contains { $0 is ReviewCollectionKnobLabelOverlay && !$0.isHidden },
                       "No label remains in the window")
    }

    func testGroupedReviewShowsNoLabel() async throws {
        _ = NSApplication.shared
        let store = SessionStore()
        // Pairs one second apart: every pair is a capture burst.
        store.items = (0..<300).map { index in
            let name = String(format: "BURST_%04d.JPG", index)
            let date = month(1 + index / 25).addingTimeInterval(Double(index / 2) * 60 + Double(index % 2))
            return PhotoItem(id: name, primaryURL: URL(fileURLWithPath: "/tmp/\(name)"), pairedURL: nil,
                             captureDate: date, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.viewMode = .grid
        store.gridThumbSize = 90
        store.setBurstGroupingInterval(2)
        store.enterGroupedReview(.captureBursts)
        let deadline = Date().addingTimeInterval(5)
        while store.isDuplicateBurstAnalysisRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.isGroupedReviewActive)
        XCTAssertEqual(store.sort.key, .captureDate)
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        record(scroll, store: store)
        let before = scroll.contentView.bounds.minY
        try dragKnob(scroll, to: [0.2, 0.5, 0.8], diagonal: 0)
        XCTAssertNotEqual(scroll.contentView.bounds.minY, before, "The knob drag scrolled")
        XCTAssertTrue(samples.isEmpty, "Grouped Review shows no label")
        XCTAssertFalse(scroll.knobLabel?.isShowing ?? false)
    }

    func testRawPlusJPEGUsesTheItemsSortDate() async throws {
        _ = NSApplication.shared
        let store = SessionStore()
        func file(_ name: String, _ date: Date?) -> PhotoFile {
            PhotoFile(id: name, url: URL(fileURLWithPath: "/tmp/\(name)"), captureDate: date,
                      cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        // The companion JPEGs carry other dates; the last pairs have no RAW date.
        store.items = (0..<300).map { index in
            let raw = index < 240 ? month(1 + index / 20) : nil
            return PhotoItem(primaryFile: file(String(format: "PAIR_%04d.RAF", index), raw),
                             pairedFile: file(String(format: "PAIR_%04d.JPG", index),
                                              Calendar.current.date(byAdding: .year, value: -6, to: month(1 + index % 12))))
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.viewMode = .grid
        store.gridThumbSize = 90
        let (host, window) = mount(store, rightToLeft: false)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        record(scroll, store: store)
        try dragKnob(scroll, to: [0.1, 0.3, 0.5, 0.7, 1], diagonal: 0)
        let rawMonths = Set((1...12).map { AppDateFormat.yearAndMonth(month($0)) } + [L10n.text("Unknown date")])
        // A slow Mac coalesces stops: at least one dated month and the end.
        XCTAssertGreaterThanOrEqual(samples.count, 2)
        for sample in samples where sample.visible {
            XCTAssertEqual(sample.text, sample.expected)
            XCTAssertTrue(sample.text.map(rawMonths.contains) ?? false, "RAW sort date, not the JPEG's: \(sample.text ?? "")")
        }
        XCTAssertEqual(samples.last?.text, L10n.text("Unknown date"), "A date-less RAW reads Unknown date despite its dated JPEG")
    }

    func testOverlayStyleScrollerKeepsTheLabelClearOfTheKnob() async throws {
        _ = NSApplication.shared
        try await assertOverlayClearance(leftGutter: false)
    }

    /// The mirrored overlay case: AppKit puts the scroller on the left only
    /// under the app-wide right-to-left direction, so it runs in a child.
    func testOverlayStyleLeftScrollerKeepsTheLabelClearOfTheKnob() async throws {
        _ = NSApplication.shared
        if NSApp.userInterfaceLayoutDirection == .rightToLeft {
            return try await assertOverlayClearance(leftGutter: true)
        }
        try runInRightToLeftChild("testOverlayStyleLeftScrollerKeepsTheLabelClearOfTheKnob")
    }

    private func assertOverlayClearance(leftGutter: Bool) async throws {
        let store = datedStore()
        let (host, window) = mount(store, rightToLeft: leftGutter)
        defer { window.close() }
        try await settle(host)
        let scroll = try gridScroll(in: host)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 600))
        scroll.reflectScrolledClipView(clip)
        // A preferred-style change can briefly run the clip under the scroller.
        scroll.scrollerStyle = .overlay
        scroll.tile()
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let bar = scroll.convert(scroller.bounds, from: scroller)
        XCTAssertEqual(bar.midX < clip.frame.midX, leftGutter,
                       "The overlay scroller is on the \(leftGutter ? "left" : "right")")
        if leftGutter {
            // AppKit's left-side tile keeps the clip beside the scroller;
            // recreate the transient overlap the right side shows.
            if clip.frame.minX >= bar.maxX {
                clip.frame = NSRect(x: bar.minX, y: clip.frame.minY,
                                    width: clip.frame.maxX - bar.minX, height: clip.frame.height)
            }
            XCTAssertLessThan(clip.frame.minX, bar.maxX, "The overlay scroller lies over the clip")
        } else {
            XCTAssertGreaterThan(clip.frame.maxX, bar.minX, "The overlay scroller lies over the clip")
        }
        let label = try XCTUnwrap(scroll.knobLabel)
        label.presentForCapture()
        XCTAssertTrue(label.isShowing)
        XCTAssertFalse(label.frame.intersects(bar), "Never over the overlay scroller")
        if leftGutter {
            XCTAssertEqual(label.frame.minX, bar.maxX + 6, accuracy: 1)
        } else {
            XCTAssertEqual(label.frame.maxX, bar.minX - 6, accuracy: 1)
        }
        label.cancel()
        PersistentVerticalScroller.configure(scroll)
    }

    func testFirstVisiblePositionMatchesViewportReceiptQuery() {
        // Grouped sections of mixed sizes, an empty one and an ungrouped tail.
        let sizes = [1, 7, 0, 23, 4, 60, 2]
        var position = 0
        let sections = sizes.enumerated().map { index, count in
            ReviewCollectionSection(id: "\(index)", title: index == sizes.count - 1 ? nil : "Day \(index)",
                entries: (0..<count).map { _ in
                    defer { position += 1 }
                    return ReviewCollectionEntry(id: "\(position)", index: position, physicalFileIDs: ["\(position)"])
                })
        }
        let projection = ReviewCollectionProjection(sections: sections)
        for rightToLeft in [false, true] {
            for width in [CGFloat(300), 620, 1000] {
                let geometry = ReviewCollectionGeometry(projection: projection, style: .grid(thumbnailSize: 120),
                    width: width, captionHeight: 15, headerHeight: 22, rightToLeft: rightToLeft)
                for height in [CGFloat(8), 40, 300] {
                    var y = CGFloat(-10)
                    while y < geometry.contentHeight + 10 {
                        let visible = CGRect(x: 0, y: y, width: width, height: height)
                        let expected = geometry.elements(in: visible, projection: projection)
                            .compactMap { element -> (Int, CGRect)? in
                                if case .item(let position) = element.key { return (position, element.frame) }
                                return nil
                            }
                            .min { $0.1.minY == $1.1.minY ? $0.0 < $1.0 : $0.1.minY < $1.1.minY }?.0
                        XCTAssertEqual(geometry.firstVisiblePosition(in: visible), expected,
                                       "y \(y), height \(height), width \(width), rtl \(rightToLeft)")
                        y += 3.5
                    }
                }
            }
        }
    }

    // MARK: - Fixture

    private func month(_ month: Int, day: Int = 10) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: month, day: day, hour: 12))!
    }

    /// Twelve months in ascending capture order, then undated items.
    private func datedStore(dated: Int = 240, undated: Int = 60) -> SessionStore {
        let store = SessionStore()
        let perMonth = max(1, dated / 12)
        store.items = (0..<(dated + undated)).map { index in
            let name = String(format: "MONTH_%06d.JPG", index)
            let date: Date? = index < dated
                ? Calendar.current.date(byAdding: .minute, value: index % perMonth,
                                        to: month(min(12, index / perMonth + 1), day: 1 + (index % perMonth) % 27))
                : nil
            return PhotoItem(id: name, primaryURL: URL(fileURLWithPath: "/tmp/\(name)"),
                             pairedURL: nil, captureDate: date, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.viewMode = .grid
        store.gridThumbSize = 90
        return store
    }

    private func mount(_ store: SessionStore, rightToLeft: Bool) -> (NSView, NSWindow) {
        let host = NSHostingView(rootView: GridView(store: store)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight))
        let window = KeyedWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        window.makeKey()
        return (host, window)
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
    }

    private func gridScroll(in view: NSView) throws -> ReviewCollectionScrollView {
        try XCTUnwrap(descendants(view).compactMap { $0 as? ReviewCollectionScrollView }.first)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func record(_ scroll: ReviewCollectionScrollView, store: SessionStore) {
        samples = []
        ReviewCollectionKnobLabel.didUpdate = { [unowned self] label in
            self.capture(label, scroll: scroll, store: store)
        }
    }

    private func capture(_ label: ReviewCollectionKnobLabel, scroll: ReviewCollectionScrollView, store: SessionStore) {
        let scroller = scroll.verticalScroller!
        // Expected text from the independent viewport receipt query.
        let document = scroll.documentView as! ReviewCollectionDocument
        let expected = document.snapshotViewport().flatMap { receipt in
            store.items.first { $0.individualFiles.contains { $0.id == receipt.physicalFileID } }
        }.map { $0.captureDate.map(AppDateFormat.yearAndMonth) ?? L10n.text("Unknown date") }
        samples.append(Sample(clipX: scroll.contentView.bounds.minX, clipY: scroll.contentView.bounds.minY,
                              text: label.text, expected: expected, frame: label.frame,
                              knob: scroll.convert(scroller.rect(for: .knob), from: scroller),
                              clip: scroll.contentView.frame, scroller: scroller.frame, visible: label.isShowing))
    }

    private func maxOffset(_ scroll: NSScrollView) -> CGFloat {
        max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
    }

    /// The clip offset that puts the knob's center under `point`, as
    /// jump-to-click and knob tracking do.
    private func knobOffset(_ scroll: NSScrollView, under point: CGPoint) -> CGFloat {
        guard let scroller = scroll.verticalScroller else { return 0 }
        let knob = scroller.rect(for: .knob)
        let slot = scroller.rect(for: .knobSlot)
        let travel = slot.height - knob.height
        guard travel > 0 else { return 0 }
        let fraction = min(max((point.y - slot.minY - knob.height / 2) / travel, 0), 1)
        return (fraction * maxOffset(scroll)).rounded()
    }

    /// Delivers a press, its drags and release through NSApplication while the
    /// window withholds them, and moves the clip to `offsets` (one after the
    /// press, one after each drag) inside the live-scroll lifecycle AppKit's
    /// tracking posts.
    private func withheldPress(_ scroll: NSScrollView, at point: CGPoint, drags: [CGPoint],
                               offsets: [CGFloat]) throws {
        XCTAssertEqual(offsets.count, drags.count + 1)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let window = try XCTUnwrap(scroll.window as? KeyedWindow)
        XCTAssertTrue(window.withholdsFixturePresses)
        let time = ProcessInfo.processInfo.systemUptime
        func deliver(_ type: NSEvent.EventType, _ point: CGPoint, _ step: Int) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: scroller.convert(point, to: nil),
                modifierFlags: [], timestamp: time + Double(step) * 0.02, windowNumber: window.windowNumber,
                context: nil, eventNumber: Self.fixtureEventNumber + step, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
            // Make it the current event, as the production pump does.
            NSApp.postEvent(event, atStart: true)
            NSApp.sendEvent(try XCTUnwrap(NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type),
                                                          until: .distantPast, inMode: .default, dequeue: true)))
        }
        let center = NotificationCenter.default
        let clip = scroll.contentView
        func move(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        }
        try deliver(.leftMouseDown, point, 0)
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        move(to: offsets[0])
        for (index, drag) in drags.enumerated() {
            try deliver(.leftMouseDragged, drag, index + 1)
            move(to: offsets[index + 1])
        }
        try deliver(.leftMouseUp, drags.last ?? point, drags.count + 1)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        scroll.layoutSubtreeIfNeeded()
    }

    /// Down on the knob's center, drags to fractions of the knob's travel
    /// (with optional diagonal pointer movement), then up.
    private func dragKnob(_ scroll: NSScrollView, to fractions: [CGFloat], diagonal: CGFloat) throws {
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let knob = scroller.rect(for: .knob)
        let slot = scroller.rect(for: .knobSlot)
        let travel = slot.height - knob.height
        XCTAssertGreaterThan(travel, 20)
        let start = CGPoint(x: knob.midX, y: knob.midY)
        XCTAssertEqual(scroller.testPart(scroller.convert(start, to: nil)), .knob, "The press begins on the knob")
        let drags = fractions.enumerated().map { index, fraction in
            CGPoint(x: knob.midX + (index.isMultiple(of: 2) ? diagonal : -diagonal),
                    y: slot.minY + knob.height / 2 + fraction * travel)
        }
        try press(scroll, at: start, drags: drags)
    }

    /// Queue the drags and release, then dispatch the press through
    /// NSApplication so local monitors and the scroller's nested loop run.
    private func press(_ scroll: NSScrollView, at point: CGPoint, drags: [CGPoint],
                       modifiers: NSEvent.ModifierFlags = []) throws {
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        let window = try XCTUnwrap(scroll.window)
        let time = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType, _ point: CGPoint, _ step: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: scroller.convert(point, to: nil),
                modifierFlags: modifiers, timestamp: time + Double(step) * 0.02, windowNumber: window.windowNumber,
                context: nil, eventNumber: Self.fixtureEventNumber + step, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let down = try event(.leftMouseDown, point, 0)
        // AppKit's nested tracking loop coalesces queued drags. Feed one event
        // per tick so every step reaches the scroller, as a real pointer does.
        let source = EventFeeder(try drags.enumerated().map { try event(.leftMouseDragged, $0.element, $0.offset + 1) }
            + [try event(.leftMouseUp, drags.last ?? point, drags.count + 1)])
        let feeder = Timer(timeInterval: 0.015, target: source, selector: #selector(EventFeeder.tick(_:)),
                           userInfo: nil, repeats: true)
        RunLoop.current.add(feeder, forMode: .common)
        RunLoop.current.add(feeder, forMode: .eventTracking)
        defer { feeder.invalidate() }
        // Model the production pump: the press is the current event.
        NSApp.postEvent(down, atStart: true)
        let dequeued = try XCTUnwrap(NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                                     inMode: .default, dequeue: true))
        NSApp.sendEvent(dequeued)
        // A press that did not track returns at once; deliver the rest normally.
        while !source.pending.isEmpty || feeder.isValid {
            if let queued = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                           until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
                NSApp.sendEvent(queued)
            } else if source.pending.isEmpty {
                break
            }
        }
        while let queued = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                          until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(queued)
        }
        scroll.layoutSubtreeIfNeeded()
    }
}

@MainActor
private final class EventFeeder: NSObject {
    private(set) var pending: [NSEvent]
    init(_ pending: [NSEvent]) { self.pending = pending }

    @objc func tick(_ timer: Timer) {
        if pending.isEmpty { timer.invalidate() } else { NSApp.postEvent(pending.removeFirst(), atStart: false) }
    }
}
