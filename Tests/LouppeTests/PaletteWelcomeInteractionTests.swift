import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class PaletteWelcomeInteractionTests: XCTestCase {
    func testPaletteSingleClickRunsRenderedAction() async throws {
        let (store, window, host, field) = try await mountPalette()

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("switch to grid", replacementRange: editor.selectedRange())
        try await settle(host)

        let point = try selectedRowPoint(in: host)
        try click(point, in: window)
        XCTAssertFalse(store.isActionPalettePresented, "One mouse down/up must dismiss the actual palette")
        XCTAssertEqual(store.viewMode, .gallery)
        store.finishActionPaletteDismissal()
        XCTAssertEqual(store.viewMode, .grid)
    }

    /// O6/S2: the highlighted row uses Louppe's filled purple (never the
    /// system accent) with white ink in an active window, and the
    /// unemphasized gray when inactive.
    func testHighlightedRowUsesFocusedSelectionColorsOnlyInAnActiveWindow() async throws {
        let swatch = try await renderedColor(.louppeFilledAccentColor)
        for active in [true, false] {
            let (_, _, host, field) = try await mountPalette(appearsActive: active)
            // One enabled match with a detail line and a shortcut hint, fully visible.
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText("open folder", replacementRange: editor.selectedRange())
            try await settle(host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            // Between the search field and the footer.
            let rows = Int(60 * scale)..<(bitmap.pixelsHigh - Int(40 * scale))
            var selection = 0
            var box: (minX: Int, maxX: Int, minY: Int, maxY: Int)?
            for y in rows {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let rgb = [color.redComponent, color.greenComponent, color.blueComponent]
                    guard zip(rgb, swatch).allSatisfy({ abs($0 - $1) < 0.03 }) else { continue }
                    selection += 1
                    box = (min(box?.minX ?? x, x), max(box?.maxX ?? x, x), min(box?.minY ?? y, y), max(box?.maxY ?? y, y))
                }
            }
            guard active else {
                XCTAssertEqual(selection, 0, "Inactive windows keep the unemphasized selection")
                continue
            }
            XCTAssertGreaterThan(selection, Int(400 * scale * scale), "Focused selection fill")
            let fill = try XCTUnwrap(box)
            XCTAssertLessThan(CGFloat(fill.maxY - fill.minY) / scale, 70, "One highlighted row")
            var whiteInk = 0
            // Skip the rounded corners, where the window background shows.
            let corner = Int(8 * scale)
            for y in fill.minY...fill.maxY {
                for x in (fill.minX + corner)...(fill.maxX - corner) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if [color.redComponent, color.greenComponent, color.blueComponent].allSatisfy({ $0 > 0.9 }) {
                        whiteInk += 1
                    }
                }
            }
            XCTAssertGreaterThan(whiteInk, Int(25 * scale * scale), "White title and detail ink on the fill")
            // S3: the caption and shortcut hint use full-opacity white, not a
            // translucent secondary ink that drops below 4.5:1 on the fill.
            func brightestInk(xs: ClosedRange<Int>, ys: ClosedRange<Int>) -> CGFloat {
                var brightest: CGFloat = 0
                for y in ys {
                    for x in xs {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        brightest = max(brightest, min(color.redComponent, color.greenComponent, color.blueComponent))
                    }
                }
                return brightest
            }
            let middle = (fill.minY + fill.maxY) / 2
            let detail = brightestInk(xs: (fill.minX + corner)...(fill.minX + (fill.maxX - fill.minX) * 2 / 3),
                                      ys: (middle + Int(2 * scale))...(fill.maxY - Int(2 * scale)))
            let hint = brightestInk(xs: (fill.maxX - (fill.maxX - fill.minX) / 5)...(fill.maxX - corner),
                                    ys: fill.minY...fill.maxY)
            XCTAssertGreaterThan(detail, 0.95, "Detail caption ink")
            XCTAssertGreaterThan(hint, 0.95, "Shortcut hint ink")
        }
    }

    /// In dark mode the filled purple sits near the palette's own tone, so the
    /// highlighted row carries a lighter accent outline that keeps its edge
    /// above 3:1 there.
    func testDarkHighlightedRowHasALighterAccentOutline() async throws {
        let fill = try await renderedColor(.louppeFilledAccentColor, appearance: .darkAqua)
        let outline = try await renderedColor(.louppeAccentColor, appearance: .darkAqua)
        let (_, _, host, field) = try await mountPalette(appearsActive: true, appearance: .darkAqua)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("open folder", replacementRange: editor.selectedRange())
        try await settle(host)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func rgb(_ x: Int, _ y: Int) -> [CGFloat]? {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        func matches(_ a: [CGFloat]?, _ b: [CGFloat]) -> Bool {
            guard let a else { return false }
            return zip(a, b).allSatisfy { abs($0 - $1) < 0.04 }
        }
        var outlinePixels = 0
        var fillPixels = 0
        for y in Int(60 * scale)..<(bitmap.pixelsHigh - Int(40 * scale)) {
            for x in 0..<bitmap.pixelsWide {
                let color = rgb(x, y)
                if matches(color, outline) { outlinePixels += 1 }
                if matches(color, fill) { fillPixels += 1 }
            }
        }
        XCTAssertGreaterThan(fillPixels, Int(400 * scale * scale), "The highlighted row keeps its filled purple")
        // A 1-point outline around a ~300 × 40-point row.
        XCTAssertGreaterThan(outlinePixels, Int(400 * scale), "A lighter accent outline rings the row in dark mode")
    }

    /// The system color as this rendering path draws it in the light appearance.
    private func renderedColor(_ color: NSColor, appearance: NSAppearance.Name = .aqua) async throws -> [CGFloat] {
        let host = NSHostingView(rootView: Color(nsColor: color).frame(width: 40, height: 40))
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 40, height: 40),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: appearance)
        defer { window.close() }
        try await settle(host)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let sample = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB))
        return [sample.redComponent, sample.greenComponent, sample.blueComponent]
    }

    func testPaletteKeyboardScrollsAndSubmitsAfterEditingAndCancelsWithEscape() async throws {
        let (store, window, host, field) = try await mountPalette()

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let scroll = try XCTUnwrap(descendant(NSScrollView.self, in: host))
        let top = scroll.contentView.bounds.minY
        try key(126, "\u{F700}", in: window)
        try await settle(host)
        let bottom = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(bottom, top, "Up wraps to and reveals the last enabled row")
        try key(125, "\u{F701}", in: window)
        try await settle(host)
        XCTAssertLessThan(scroll.contentView.bounds.minY, bottom, "Down reveals the first enabled row again")
        XCTAssertTrue(field.currentEditor() === editor)

        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle(host)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "に")
        editor.unmarkText()
        editor.insertText("switch to grid", replacementRange: NSRange(location: 0, length: 1))
        try await settle(host)
        XCTAssertEqual(editor.string, "switch to grid")

        try key(36, "\r", in: window)
        XCTAssertFalse(store.isActionPalettePresented)
        store.finishActionPaletteDismissal()
        XCTAssertEqual(store.viewMode, .grid)

        store.isActionPalettePresented = true
        try await settle(host)
        try key(53, "\u{1b}", in: window)
        XCTAssertFalse(store.isActionPalettePresented)
        store.finishActionPaletteDismissal()
        XCTAssertEqual(store.viewMode, .grid)
    }

    func testWelcomeMeasuresLocalizedScanWarningsAndOffersEachRemedyInTurn() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeWelcomeWarning-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let media = folder.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data("Current file".utf8).write(to: media.appendingPathComponent("Current.txt"))
        let saved = SessionFile(version: 2, sourcePath: folder.appendingPathComponent("Old").path,
                                scannedAt: Date(timeIntervalSince1970: 1),
                                entries: [.init(filename: "Different.txt", pairedFilename: nil,
                                                rating: Rating.yes.rawValue, ratedAt: nil)])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let savedBytes = try encoder.encode(saved)
        let sidecar = SessionPersistence.sidecarURL(for: media)
        try savedBytes.write(to: sidecar)

        let domain = "PaletteWelcomeInteractionTests.welcome.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: folder.appendingPathComponent("Backups")),
            reviewDefaults: defaults,
            pinnedFolders: PinnedFoldersStore(storageDirectory: folder.appendingPathComponent("Pins"),
                                            observesSystemChanges: false)
        )
        let drives = ConnectedDrivesStore { [] }
        var measured = CGSize.zero
        let host = NSHostingView(rootView: WelcomeView(store: store, connectedDrives: drives,
                                                       onContentSizeChange: { measured = $0 })
            .background(Color.appBackground)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 456, height: 380),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await settle(host)
        let unblocked = measured
        XCTAssertEqual(unblocked.width, 456, accuracy: 1)
        XCTAssertGreaterThan(unblocked.height, 0)

        store.openFolder(media)
        try await waitForRemedy { store.canOpenMismatchedSessionAnyway }
        try await settle(host)
        XCTAssertFalse(store.canOpenIdentityConflictAsNewSession)
        store.recentFolders = []
        try await settle(host)
        _ = try element(labeled: L10n.text("Open Anyway"), in: host)
        try await captureWarning("welcome-open-anyway", host: host, window: window, size: measured)

        store.openMismatchedSessionAnyway()
        try await waitForRemedy { store.canOpenIdentityConflictAsNewSession }
        XCTAssertFalse(store.canOpenMismatchedSessionAnyway)
        store.recentFolders = []
        store.scanError = L10n.render(
            "No saved filenames match this folder. Saved decisions remain untouched. Open as New Session replaces them and opens the current files as Unmarked.",
            language: "es"
        )
        try await settle(host)
        XCTAssertEqual(measured.width, unblocked.width, accuracy: 1)
        XCTAssertGreaterThan(measured.height, unblocked.height)
        window.setContentSize(measured)
        try await settle(host)
        let remedy = try frame(of: element(labeled: L10n.text("Open as New Session"), in: host), in: window)
        XCTAssertTrue(window.contentLayoutRect.contains(remedy))
        let helpFooterTop = window.contentLayoutRect.minY + 24 + 28
        XCTAssertGreaterThan(remedy.minY, helpFooterTop, "The remedy clears the Help button's reserved space")
        XCTAssertEqual(try Data(contentsOf: sidecar), savedBytes)
        try await captureWarning("welcome-open-as-new", host: host, window: window, size: measured)
    }

    private func captureWarning(_ name: String, host: NSView, window: NSWindow, size: CGSize) async throws {
        guard let path = ProcessInfo.processInfo.environment["LOUPPE_UI_SNAPSHOTS"], !path.isEmpty else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        window.setContentSize(size)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            try await settle(host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }

    private func waitForRemedy(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Failed to stage scan remedy")
    }

    private final class OffscreenWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func mountPalette(appearsActive: Bool? = nil, appearance: NSAppearance.Name = .aqua) async throws -> (SessionStore, NSWindow, NSView, NSSearchField) {
        _ = NSApplication.shared
        let domain = "PaletteWelcomeInteractionTests.palette.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let store = SessionStore(reviewDefaults: defaults)
        store.phase = .ready
        store.viewMode = .gallery
        store.isActionPalettePresented = true
        let palette = ActionPaletteView(store: store)
            .defaultAppStorage(defaults)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: appearsActive.map {
            AnyView(palette.environment(\.appearsActive, $0))
        } ?? AnyView(palette))
        let window = OffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 560, height: 480),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: appearance)
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        addTeardownBlock { @MainActor in
            window.makeFirstResponder(nil)
            window.contentView = nil
            window.close()
            defaults.removePersistentDomain(forName: domain)
        }
        try await settle(host)
        await PhotoEditorCatalog.shared.waitForRefreshForTesting()
        let field = try XCTUnwrap(descendant(NSSearchField.self, in: host))
        return (store, window, host, field)
    }

    private func settle(_ view: NSView) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    private func descendant<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        (view as? V) ?? view.subviews.lazy.compactMap { self.descendant(type, in: $0) }.first
    }

    private func element(labeled label: String, in root: NSView) throws -> NSObject {
        let labelSelector = #selector(NSAccessibilityProtocol.accessibilityLabel)
        let childrenSelector = #selector(NSAccessibilityProtocol.accessibilityChildren)
        var visited = Set<ObjectIdentifier>()
        var labels: [String] = []
        func find(in object: NSObject) -> NSObject? {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return nil }
            if object.responds(to: labelSelector),
               let name = object.perform(labelSelector)?.takeUnretainedValue() as? String {
                if name == label { return object }
                labels.append(name)
            }
            if object.responds(to: childrenSelector),
               let children = object.perform(childrenSelector)?.takeUnretainedValue() as? [NSObject] {
                for child in children {
                    if let match = find(in: child) { return match }
                }
            }
            if let view = object as? NSView {
                let unignored = NSAccessibility.unignoredChildren(from: [view]).compactMap { $0 as? NSObject }
                for child in unignored + view.subviews {
                    if let match = find(in: child) { return match }
                }
            }
            return nil
        }
        let match = find(in: root)
        return try XCTUnwrap(match, "Missing rendered element: \(label). Found: \(labels)")
    }

    private func frame(of element: NSObject, in window: NSWindow) throws -> CGRect {
        let screen = try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue
        return window.convertFromScreen(screen)
    }

    private func selectedRowPoint(in host: NSView) throws -> CGPoint {
        // Locate a painted band in the results rather than mirroring the row
        // layout or calling the action directly. The trailing quarter is blank
        // on the filtered Grid command apart from the selection background.
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        var selectionColor: NSColor?
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            selectionColor = NSColor.unemphasizedSelectedContentBackgroundColor.usingColorSpace(.deviceRGB)
        }
        let color = try XCTUnwrap(selectionColor)
        let x = bitmap.pixelsWide * 3 / 4
        let rows = (0..<bitmap.pixelsHigh).filter { y in
            guard let sample = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return abs(sample.redComponent - color.redComponent) < 0.035
                && abs(sample.greenComponent - color.greenComponent) < 0.035
                && abs(sample.blueComponent - color.blueComponent) < 0.035
        }
        var bands: [Range<Int>] = []
        for y in rows {
            if let previous = bands.last, previous.upperBound == y {
                bands[bands.count - 1] = previous.lowerBound..<(y + 1)
            } else {
                bands.append(y..<(y + 1))
            }
        }
        let band = try XCTUnwrap(bands.max { $0.count < $1.count }, "The filtered command paints a selection")
        let scale = host.bounds.height / CGFloat(bitmap.pixelsHigh)
        XCTAssertGreaterThan(CGFloat(band.count) * scale, 20, "The highlight spans a row")
        let xInView = (CGFloat(x) + 0.5) / CGFloat(bitmap.pixelsWide) * host.bounds.width
        let fromTop = CGFloat(band.lowerBound + band.upperBound) / 2 * scale
        let yInView = host.isFlipped ? fromTop : host.bounds.height - fromTop
        return host.convert(CGPoint(x: xInView, y: yInView), to: nil)
    }

    private func click(_ point: CGPoint, in window: NSWindow) throws {
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: time + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(queued)
        }
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        // Dequeue through AppKit so the search delegate sees this key as
        // NSApp.currentEvent, even if a prior test last dequeued a mouse event.
        NSApp.postEvent(event, atStart: true)
        let queued = try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: .distantPast,
                                                   inMode: .default, dequeue: true))
        // Send directly to the offscreen window to reach its field editor.
        window.sendEvent(queued)
    }
}
