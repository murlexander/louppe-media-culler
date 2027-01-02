#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// The Browser and Folders switch and Info's controls are drawn again only when
/// something in them changes. A click must still change the session and photo on show.
@MainActor
final class DrawnOnceTests: XCTestCase {
    private var fixture: SelectionInteractionFixture!
    private var drawn: Set<String> = []
    /// GitHub's virtual Macs sometimes draw the same controls differently in two new
    /// windows, so a picture proves nothing there. The elements are compared everywhere.
    private let comparesPictures = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil
    override func setUp() async throws {
        fixture = try SelectionInteractionFixture()
        DrawnOnceTestProbe.didDraw = { [unowned self] name in drawn.insert(name) }
    }

    override func tearDown() async throws {
        DrawnOnceTestProbe.didDraw = nil
        fixture.remove()
    }

    /// The same look, but another session's: a click must change that one.
    func testTheControlsChangeTheSessionTheyShow() async throws {
        let first = try gallery(), second = try gallery(), inputs = Inputs(store: first, defaults: fixture.defaults)
        let window = Window(inputs)
        defer { window.close() }
        try await window.settle()
        let before = window.look()
        inputs.store = second
        try await window.settle()
        let after = window.look()
        XCTAssertEqual(after.elements, before.elements)
        XCTAssertEqual(after.segment, before.segment)
        if comparesPictures { XCTAssertEqual(after.image, before.image) }

        try window.click(1)
        try window.press(L10n.plural("Set %lld Stars", 4))
        try window.press(L10n.text("Change decision"))
        try window.press(L10n.text("Focus Peaking"))
        try window.press(L10n.text("Clipping Overlay"))
        XCTAssertEqual(second.archiveLeadingPane, .folders)
        XCTAssertEqual(second.effectiveStarRatingState, .stars(.four))
        XCTAssertEqual(second.items[0].rating, .yes)
        XCTAssertTrue(second.showFocusPeaking && second.showClippingWarnings)
        XCTAssertEqual(first.archiveLeadingPane, .browser)
        XCTAssertEqual(first.effectiveStarRatingState, .unrated)
        XCTAssertEqual(first.items[0].rating, .undecided)
        XCTAssertFalse(first.showFocusPeaking || first.showClippingWarnings)
    }

    /// Steps between photos with the same look draw nothing, so the controls still
    /// come from the first photo. A click must change the current one.
    func testTheControlsChangeThePhotoSteppedTo() async throws {
        let store = try gallery(), window = Window(Inputs(store: store, defaults: fixture.defaults))
        defer { window.close() }
        try await window.settle()
        try await stepAndBack(store, in: window.host)
        drawn = []
        for _ in 0..<3 {
            store.goNext()
            try await window.settle()
        }
        XCTAssertEqual(store.currentIndex, 3)
        XCTAssertEqual(drawn, [])

        try window.press(L10n.plural("Set %lld Stars", 4))
        XCTAssertEqual(store.items.map(\.starRatingState), store.items.indices.map { $0 == 3 ? .stars(.four) : .unrated })
        try window.press(L10n.text("Change decision"))
        XCTAssertEqual(store.items.map(\.rating), store.items.indices.map { $0 == 3 ? .yes : .undecided })
    }

    // MARK: -

    private func gallery() throws -> SessionStore {
        let store = try fixture.readyStore(count: 12)
        store.archiveFolderIndex = ArchiveFolderIndex(root: fixture.root, directories: [.init(id: "Shoot", parentID: "", name: "Shoot")], items: [])
        store.viewMode = .gallery
        store.setIndex(0)
        return store
    }

    /// SwiftUI prepares its comparison of each kind of view in the background, so
    /// the first change in a process draws them all once more. Do this before counting.
    private func stepAndBack(_ store: SessionStore, in host: NSView) async throws {
        store.goNext()
        for _ in 0..<2 { try await SelectionInteractionFixture.settle(host) }
        store.goPrevious()
        for _ in 0..<2 { try await SelectionInteractionFixture.settle(host) }
        XCTAssertEqual(store.currentIndex, 0)
    }

    @MainActor
    private final class Inputs: ObservableObject {
        @Published var store: SessionStore
        let item: PhotoItem, defaults: UserDefaults

        init(store: SessionStore, defaults: UserDefaults) {
            self.store = store
            item = store.items[0]
            self.defaults = defaults
        }
    }

    private struct Controls: View {
        @ObservedObject var inputs: Inputs
        var body: some View { Panel(inputs: inputs, store: inputs.store) }

        private struct Panel: View {
            @ObservedObject var inputs: Inputs
            @ObservedObject var store: SessionStore
            private let analysis = HistogramAnalysis(bins: [1, 2, 3], sampleCount: 6, shadowCount: 0, highlightCount: 0)

            var body: some View {
                VStack(alignment: .leading, spacing: 10) {
                    ArchivePaneSwitcher(store: store)
                    MetadataDecisionButton(store: store, size: 27)
                    MetadataEditingControls(store: store, showsDecision: false)
                    HistogramSection(item: inputs.item, analysis: analysis, source: .renderedPreview,
                                     loadFailed: false, store: store)
                }
                .padding(12)
            }
        }
    }

    private struct Look: Equatable, CustomStringConvertible {
        let segment: Int, elements: [String], image: Data?
        var description: String { "segment \(segment)\n\(elements.joined(separator: "\n"))\nimage \(image?.hashValue ?? 0)" }
    }

    @MainActor
    private struct Window {
        let window: NSWindow, host: NSView

        init(_ inputs: Inputs) {
            let size = CGSize(width: 300, height: 420)
            host = NSHostingView(rootView: Controls(inputs: inputs).frame(width: size.width, height: size.height, alignment: .top)
                .background(Color.appBackground).defaultAppStorage(inputs.defaults).environment(\.accessibilityEnabled, true))
            host.appearance = NSAppearance(named: .aqua)
            window = SelectionInteractionFixture.mount(host, size: size, scale: 2)
        }

        func close() { window.contentView = nil; window.close() }

        func settle() async throws { for _ in 0..<2 { try await SelectionInteractionFixture.settle(host) } }

        func segments() throws -> NSSegmentedControl {
            try XCTUnwrap(SelectionInteractionFixture.descendants(host).lazy.compactMap { $0 as? NSSegmentedControl }.first)
        }

        func click(_ segment: Int) throws {
            let control = try segments()
            control.selectedSegment = segment
            control.sendAction(control.action, to: control.target)
        }

        func press(_ title: String) throws {
            let button = try XCTUnwrap(SelectionInteractionFixture.elements(host).first { SelectionInteractionFixture.label($0) == title }, title)
            XCTAssertEqual((button as? NSAccessibilityProtocol)?.accessibilityPerformPress()
                ?? (button.perform(NSSelectorFromString("accessibilityPerformPress")) != nil), true, title)
        }

        func look() -> Look {
            let elements = SelectionInteractionFixture.elements(host).map { object in
                ["accessibilityLabel", "accessibilityValue", "accessibilityValueDescription", "accessibilityHelp",
                 "isAccessibilityEnabled", "isAccessibilitySelected"].map { name in
                    guard object.responds(to: NSSelectorFromString(name)) else { return "" }
                    switch object.value(forKey: name) {
                    case let text as String: return text
                    case let number as NSNumber: return number.stringValue
                    default: return ""
                    }
                }.joined(separator: "|")
            }.filter { !$0.hasPrefix("|") }
            let tips = (try? segments()).map { control in (0..<control.segmentCount).map { control.toolTip(forSegment: $0) ?? "" } } ?? []
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
            if let bitmap { host.cacheDisplay(in: host.bounds, to: bitmap) }
            return Look(segment: (try? segments().selectedSegment) ?? -1, elements: elements + tips, image: bitmap?.tiffRepresentation)
        }
    }
}
#endif
