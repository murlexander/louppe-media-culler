import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// The Info panel's Histogram header shows and switches both Gallery
/// overlays; P and X speak their new state.
@MainActor
final class HistogramOverlayToggleTests: XCTestCase {
    private var fixture: SelectionInteractionFixture!

    override func setUp() async throws {
        fixture = try SelectionInteractionFixture()
    }

    override func tearDown() async throws {
        fixture.remove()
    }

    private func galleryStore() throws -> SessionStore {
        let store = try fixture.readyStore(count: 3)
        store.viewMode = .gallery
        return store
    }

    private func mountHeader(_ store: SessionStore, loadFailed: Bool = false) -> (NSHostingView<AnyView>, NSWindow) {
        let size = CGSize(width: 300, height: 140)
        let analysis = HistogramAnalysis(bins: [1, 2, 3], sampleCount: 6, shadowCount: 0, highlightCount: 0)
        let host = NSHostingView(rootView: AnyView(
            HistogramSection(item: store.items[0], analysis: loadFailed ? nil : analysis, source: .renderedPreview,
                             loadFailed: loadFailed, store: store)
                .padding(20)
                .frame(width: size.width, height: size.height)
                .preferredColorScheme(.light)
                // SwiftUI builds its accessibility nodes only when asked to.
                .environment(\.accessibilityEnabled, true)))
        host.frame = CGRect(origin: .zero, size: size)
        return (host, SelectionInteractionFixture.mount(host, size: size))
    }

    /// The mounted control with this accessibility label. A hosting view is
    /// an ignored wrapper, so the walk starts from its unignored children.
    private func control(_ label: String, in host: NSView) throws -> NSObject {
        try XCTUnwrap(findControl(label, in: host), "Missing mounted control: \(label)")
    }

    private func findControl(_ label: String, in host: NSView) -> NSObject? {
        var found: NSObject?
        var visited: Set<ObjectIdentifier> = []
        func walk(_ value: Any) {
            guard found == nil, let object = value as? NSObject,
                  visited.insert(ObjectIdentifier(object)).inserted else { return }
            if SelectionInteractionFixture.label(object) == label { found = object; return }
            let selector = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: selector), let children = object.perform(selector)?.takeUnretainedValue() as? [Any] {
                children.forEach(walk)
            }
            if let view = object as? NSView {
                NSAccessibility.unignoredChildren(from: [view]).forEach(walk)
                view.subviews.forEach(walk)
            }
        }
        NSAccessibility.unignoredChildren(from: [host]).forEach(walk)
        return found
    }

    /// The slot kept after a failed load is empty space, not a transparent
    /// control: no AppKit view (focus ring, tooltip owner) stays behind in it.
    func testKeptClippingSlotLeavesNoControlBehindAfterAFailedLoad() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        func viewsInSlot(loadFailed: Bool) async throws -> Int {
            let (host, window) = mountHeader(store, loadFailed: loadFailed)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let screen = try XCTUnwrap(control(L10n.text("Focus Peaking"), in: host).value(forKey: "accessibilityFrame") as? NSValue).rectValue
            // The clipping slot is the next 36 points.
            let slot = window.convertFromScreen(screen).offsetBy(dx: 36, dy: 0)
            return SelectionInteractionFixture.descendants(host).filter { view in
                let frame = view.convert(view.bounds, to: nil)
                return abs(frame.midX - slot.midX) < 1 && abs(frame.midY - slot.midY) < 1 && abs(frame.width - slot.width) < 1
            }.count
        }
        let loaded = try await viewsInSlot(loadFailed: false)
        let failed = try await viewsInSlot(loadFailed: true)
        XCTAssertGreaterThan(loaded, 0, "The loaded slot holds the clipping toggle")
        XCTAssertEqual(failed, 0)
    }

    private func value(of label: String, in host: NSView) throws -> String? {
        // Native toggles report their state as a number; VoiceOver speaks it as on/off.
        let raw = try control(label, in: host).value(forKey: "accessibilityValue")
        if let number = raw as? NSNumber { return number.boolValue ? L10n.text("On") : L10n.text("Off") }
        return raw as? String
    }

    /// A real mouse click in the middle of the control.
    private func click(_ label: String, in host: NSView, window: NSWindow) throws {
        let screen = try XCTUnwrap(control(label, in: host).value(forKey: "accessibilityFrame") as? NSValue).rectValue
        let frame = window.convertFromScreen(screen)
        XCTAssertTrue(host.convert(host.bounds, to: nil).contains(frame), "\(label) \(frame)")
        try SelectionInteractionFixture.click(CGPoint(x: frame.midX, y: frame.midY), window: window)
    }

    func testHeaderPeakingToggleSharesItsStateWithThePShortcut() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        let (host, window) = mountHeader(store)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let peaking = L10n.text("Focus Peaking")
        XCTAssertEqual(try value(of: peaking, in: host), L10n.text("Off"))

        // A real click turns peaking on; clipping stays independent.
        try click(peaking, in: host, window: window)
        XCTAssertTrue(store.showFocusPeaking)
        XCTAssertFalse(store.showClippingWarnings)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(try value(of: peaking, in: host), L10n.text("On"), "The icon reports the state P reads")

        // The shortcut's action turns the same state off again.
        XCTAssertTrue(SessionView(store: store).handleKey(try key("p", code: 35)))
        XCTAssertFalse(store.showFocusPeaking)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(try value(of: peaking, in: host), L10n.text("Off"))

        // X and the clipping icon beside it share their state the same way.
        XCTAssertTrue(SessionView(store: store).handleKey(try key("x", code: 7)))
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(try value(of: L10n.text("Clipping Overlay"), in: host), L10n.text("On"))
        try click(L10n.text("Clipping Overlay"), in: host, window: window)
        XCTAssertFalse(store.showClippingWarnings)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(try value(of: L10n.text("Clipping Overlay"), in: host), L10n.text("Off"),
                       "One label; the value carries the state")
        XCTAssertFalse(window.isKeyWindow)
    }

    /// The button's own value already changes from Off to On under VoiceOver;
    /// an announcement on top would speak twice or cut it off.
    func testHeaderButtonsDoNotAnnounceWhatTheirValueAlreadySays() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        let (host, window) = mountHeader(store)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        try click(L10n.text("Focus Peaking"), in: host, window: window)
        try click(L10n.text("Clipping Overlay"), in: host, window: window)
        XCTAssertTrue(store.showFocusPeaking)
        XCTAssertTrue(store.showClippingWarnings)
        XCTAssertEqual(spoken, [])

        // The keys have no control to read, so they still speak.
        XCTAssertTrue(SessionView(store: store).handleKey(try key("p", code: 35)))
        XCTAssertEqual(spoken, [L10n.text("Focus peaking off")])
    }

    /// The toggles show only in Gallery, yet the header keeps one height, so
    /// Info's histogram and readouts don't jump on a Grid ↔ Gallery switch.
    func testHeaderHeightIsTheSameInGridAndGallery() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        let analysis = HistogramAnalysis(bins: [1, 2, 3], sampleCount: 6, shadowCount: 0, highlightCount: 0)
        func height(_ mode: ViewMode) -> CGFloat {
            store.viewMode = mode
            return NSHostingView(rootView: HistogramSection(item: store.items[0], analysis: analysis, source: .renderedPreview,
                                                            loadFailed: false, store: store).frame(width: 260)).fittingSize.height
        }
        let gallery = height(.gallery)
        XCTAssertEqual(gallery, height(.grid))
        XCTAssertEqual(gallery, 16 + 6 + 88, "caption row, spacing and chart")
    }

    /// A photo whose histogram failed has no clipping overlay to offer, but
    /// its slot stays, so the peaking icon doesn't jump between photos.
    func testFailedHistogramKeepsThePeakingIconInPlace() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        func peakingFrame(loadFailed: Bool) async throws -> (CGRect, hasClipping: Bool) {
            let (host, window) = mountHeader(store, loadFailed: loadFailed)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let screen = try XCTUnwrap(control(L10n.text("Focus Peaking"), in: host).value(forKey: "accessibilityFrame") as? NSValue).rectValue
            return (window.convertFromScreen(screen), findControl(L10n.text("Clipping Overlay"), in: host) != nil)
        }
        let loaded = try await peakingFrame(loadFailed: false)
        let failed = try await peakingFrame(loadFailed: true)
        XCTAssertTrue(loaded.hasClipping)
        XCTAssertFalse(failed.hasClipping, "No clipping control without a histogram")
        XCTAssertEqual(loaded.0, failed.0)
    }

    /// Peaking needs one photo, like P: with two selected the icon is dimmed.
    func testHeaderPeakingToggleFollowsPAvailability() async throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        store.setSelection([0, 1])
        XCTAssertFalse(store.canToggleFocusPeaking)
        let (host, window) = mountHeader(store)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        try click(L10n.text("Focus Peaking"), in: host, window: window)
        XCTAssertFalse(store.showFocusPeaking)
    }

    func testOverlayShortcutsAnnounceTheirNewState() throws {
        let store = try galleryStore()
        defer { store.beginTerminationPreparation() }
        var spoken: [String] = []
        store.announce = { spoken.append($0) }
        let view = SessionView(store: store)
        XCTAssertTrue(view.handleKey(try key("p", code: 35)))
        XCTAssertTrue(view.handleKey(try key("x", code: 7)))
        XCTAssertTrue(view.handleKey(try key("p", code: 35)))
        XCTAssertTrue(view.handleKey(try key("x", code: 7)))
        XCTAssertEqual(spoken, [L10n.text("Focus peaking on"), L10n.text("Clipping overlay on"),
                                L10n.text("Focus peaking off"), L10n.text("Clipping overlay off")])

        // Nothing changes in Grid, so nothing is spoken.
        store.viewMode = .grid
        XCTAssertFalse(view.handleKey(try key("p", code: 35)))
        XCTAssertFalse(view.handleKey(try key("x", code: 7)))
        XCTAssertEqual(spoken.count, 4)
    }

    func testAnnouncementsAndHelpAreTranslatedInEveryLanguage() {
        let keys: [L10n.Message] = ["Focus peaking on", "Focus peaking off", "Clipping overlay on",
                                    "Clipping overlay off", "Show or hide focus peaking"]
        for language in L10n.supportedLanguages where language != "en" {
            for key in keys {
                XCTAssertNotEqual(L10n.render(key, language: language), L10n.render(key, language: "en"), "\(language): \(key.key)")
            }
        }
        XCTAssertNotNil(NSImage(systemSymbolName: "dot.viewfinder", accessibilityDescription: nil))
    }

    private func key(_ characters: String, code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
}
