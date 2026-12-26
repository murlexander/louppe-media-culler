#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// The Browser and Folders switch and Info's controls are drawn again only when
/// something in them changes. After each change they must still match the ones a
/// new window draws from scratch.
@MainActor
final class DrawnOnceTests: XCTestCase {
    private var fixture: SelectionInteractionFixture!
    private var drawn: Set<String> = []
    private static let paneSwitch = "switch", marks = "marks", decision = "decision", header = "header"
    private static let all: Set = [paneSwitch, marks, decision, header]

    override func setUp() async throws {
        fixture = try SelectionInteractionFixture()
        ArchivePanePicker.didEvaluateBody = { [unowned self] in drawn.insert(Self.paneSwitch) }
        DrawnOnceTestProbe.didDraw = { [unowned self] name in
            drawn.insert(name.contains("MetadataEditingControls") ? Self.marks : name.contains("MetadataDecisionButton") ? Self.decision
                : name.contains("HistogramSection") ? Self.header : name)
        }
    }

    override func tearDown() async throws {
        ArchivePanePicker.didEvaluateBody = nil
        DrawnOnceTestProbe.didDraw = nil
        fixture.remove()
    }

    func testAHeldStepDrawsNoneOfThem() async throws {
        let store = try gallery()
        store.showMetadataPanel = true
        var sessions = 0
        SessionView.didEvaluateBody = { sessions += 1 }
        defer { SessionView.didEvaluateBody = nil }
        let host = NSHostingView(rootView: SessionView(store: store).localizedInterface().defaultAppStorage(fixture.defaults))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 1_200, height: 700))
        defer { window.close() }
        for _ in 0..<6 { try await SelectionInteractionFixture.settle(host) }
        XCTAssertEqual(drawn, Self.all, "The count follows each of them")
        try await stepAndBack(store, in: host)

        drawn = []
        sessions = 0
        for _ in 0..<8 {
            store.goNext()
            try await Task.sleep(for: .milliseconds(33))
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(store.currentIndex, 8)
        XCTAssertGreaterThanOrEqual(sessions, 8)
        XCTAssertEqual(drawn, [])
    }

    func testEachChangeReachesItsControls() async throws {
        let store = try gallery(), inputs = Inputs(store: store, defaults: fixture.defaults)
        let window = Window(inputs)
        defer { window.close() }
        try await window.settle()
        try await stepAndBack(store, in: window.host)
        var before = window.look()
        XCTAssertGreaterThan(before.elements.count, 10, "\(before)")

        func assert(_ name: String, draws controls: Set<String>?, line: UInt = #line, _ change: () throws -> Void) async throws {
            drawn = []
            try change()
            try await window.settle()
            if let controls { XCTAssertEqual(drawn, controls, name, line: line) }
            let after = window.look(), fresh = Window(inputs)
            defer { fresh.close() }
            fresh.host.appearance = window.host.appearance
            XCTAssertNotEqual(after, before, "\(name) shows", line: line)
            try await fresh.settle()
            let expected = fresh.look()
            XCTAssertEqual(after.elements, expected.elements, "\(name) as a new window has it", line: line)
            XCTAssertEqual(after.image, expected.image, "\(name) as a new window draws it", line: line)
            before = after
        }

        try await assert("stars", draws: [Self.marks]) { store.setStarRating(.three) }
        try await assert("color", draws: [Self.marks]) { store.setColorLabel(.red) }
        try await assert("decision", draws: [Self.decision]) { store.rate(.yes) }
        try await assert("two selected, mixed", draws: [Self.marks, Self.decision, Self.header]) { store.setSelection([0, 1]) }
        try await assert("one selected", draws: [Self.marks, Self.decision, Self.header]) { store.setSelection([0]) }
        try await assert("a job runs", draws: [Self.marks, Self.decision]) {
            store.presentCleanUpProgressForTesting(.init(action: .movingToTrash, done: 1, total: 3))
        }
        try await assert("the job ends", draws: [Self.marks, Self.decision]) { store.presentCleanUpProgressForTesting(nil) }
        try await assert("peaking on", draws: [Self.header]) { store.toggleFocusPeaking() }
        try await assert("clipping on", draws: [Self.header]) { store.toggleClippingWarnings() }
        try await assert("Folders", draws: [Self.paneSwitch]) { store.archiveLeadingPane = .folders }
        try await assert("Browser", draws: [Self.paneSwitch]) { store.archiveLeadingPane = .browser }
        try await assert("Grid", draws: [Self.header]) { store.viewMode = .grid }
        try await assert("Gallery", draws: [Self.header]) { store.viewMode = .gallery }
        try await assert("no histogram", draws: [Self.header]) { inputs.loadFailed = true }
        try await assert("a histogram", draws: [Self.header]) { inputs.loadFailed = false }
        try await assert("a RAW photo's preview", draws: [Self.header]) { inputs.item = Self.raw }
        try await assert("its own histogram", draws: [Self.header]) { inputs.source = .rawDecode }
        try await assert("the decision row", draws: [Self.marks, Self.decision]) { inputs.isBatch = true }
        // The button in that row may be drawn once more as it goes.
        try await assert("without it", draws: nil) { inputs.isBatch = false }
        try await assert("a smaller decision", draws: [Self.decision]) { inputs.decisionSize = 22 }
        for (action, controls) in [(ReviewShortcutAction.browser, Set([Self.paneSwitch])), (.folders, [Self.paneSwitch]),
                                   (.focusPeaking, [Self.paneSwitch, Self.header]), (.clipping, [Self.paneSwitch, Self.header])] {
            try await assert("no key for \(action)", draws: controls) { try removeKeys(of: action) }
        }
        // Without keys, and with two selected, only the toggles themselves change with the view.
        store.setSelection([0, 1])
        try await window.settle()
        before = window.look()
        try await assert("Grid, two selected", draws: [Self.header]) { store.viewMode = .grid }
        try await assert("Gallery, two selected", draws: [Self.header]) { store.viewMode = .gallery }
        // Not in any look: SwiftUI brings these to what is drawn already.
        try await assert("disabled", draws: []) { inputs.isDisabled = true }
        try await assert("enabled", draws: []) { inputs.isDisabled = false }
        try await assert("dark", draws: []) { window.host.appearance = NSAppearance(named: .darkAqua) }
        try await assert("more contrast", draws: []) { inputs.contrast = .increased }
        let accent = LouppeAccentStore.shared.palette
        defer { LouppeAccentStore.shared.show(accent) }
        // Three stars in the accent; two photos with different stars show none.
        store.setSelection([0])
        try await window.settle()
        before = window.look()
        let filled = L10n.plural("Set %lld Stars", 3), empty = L10n.plural("Set %lld Stars", 4)
        let stars = try (window.picture(of: filled), window.picture(of: empty))
        try await assert("accent", draws: [Self.paneSwitch, Self.header]) {
            LouppeAccentStore.shared.show(AccentPalette(choice: AccentRGB(0x1F8A8A)))
        }
        XCTAssertNotEqual(try window.picture(of: filled), stars.0, "A filled star has the accent")
        XCTAssertEqual(try window.picture(of: empty), stars.1, "An empty star doesn't")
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
        XCTAssertEqual(window.look(), before)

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

    /// A click that is undone before the next redraw leaves every look as it was.
    func testAClickUndoneAtOnceLeavesTheControlsAsTheyWere() async throws {
        let store = try gallery(), window = Window(Inputs(store: store, defaults: fixture.defaults))
        defer { window.close() }
        try await window.settle()
        let before = window.look()
        let clicks: [(String, () throws -> Void, () -> Void)] = [
            ("Folders", { try window.click(1) }, { store.archiveLeadingPane = .browser }),
            ("stars", { try window.press(L10n.plural("Set %lld Stars", 4)) }, { store.setStarRating(nil) }),
            ("color", { try window.chooseColor(.green) }, { store.setColorLabel(nil) }),
            ("decision", { try window.press(L10n.text("Change decision")) }, { store.undo() }),
            ("peaking", { try window.press(L10n.text("Focus Peaking")) }, { store.showFocusPeaking = false }),
            ("clipping", { try window.press(L10n.text("Clipping Overlay")) }, { store.showClippingWarnings = false }),
        ]
        for (name, click, back) in clicks {
            try click()
            back()
            try await window.settle()
            XCTAssertEqual(try window.segments().selectedSegment, 0, name)
            XCTAssertEqual(window.look(), before, name)
            try click()
            try await window.settle()
            XCTAssertNotEqual(window.look(), before, "\(name) works after that")
            back()
            try await window.settle()
            XCTAssertEqual(window.look(), before, "\(name) and back")
        }
    }

    /// The same in the session window, where the pane itself also comes and goes.
    func testTheSwitchFollowsAPaneThatChangesBackAtOnce() async throws {
        let store = try gallery()
        let host = NSHostingView(rootView: SessionView(store: store).localizedInterface().defaultAppStorage(fixture.defaults))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 1_200, height: 700))
        defer { window.close() }
        for _ in 0..<3 { try await SelectionInteractionFixture.settle(host) }
        func control() throws -> NSSegmentedControl {
            try XCTUnwrap(SelectionInteractionFixture.descendants(host).lazy.compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 2 })
        }
        for (pane, other) in [(ArchiveLeadingPane.browser, 1), (.folders, 0)] {
            store.archiveLeadingPane = pane
            for _ in 0..<3 { try await SelectionInteractionFixture.settle(host) }
            let shown = try control()
            shown.selectedSegment = other
            shown.sendAction(shown.action, to: shown.target)
            XCTAssertNotEqual(store.archiveLeadingPane, pane)
            store.archiveLeadingPane = pane
            for _ in 0..<3 { try await SelectionInteractionFixture.settle(host) }
            XCTAssertEqual(try control().selectedSegment, 1 - other, "\(pane)")
        }
    }

    /// Ready's status has one text for each line and draws it without measuring
    /// for a shorter one. At every width it must look as if it had measured.
    func testTheStatusLooksTheSameWithoutAShorterText() throws {
        for text in ["1 of 12", "3 of 16,848 · Filtered · 12 photos selected"] {
            for limit in [nil, 156.0] as [CGFloat?] {
                func image(_ short: Text?, _ shortDetail: Text?, width: CGFloat) throws -> (CGSize, Data?) {
                    let host = NSHostingView(rootView: SessionPrincipalStatus(
                        title: Text(text).monospacedDigit(), shortTitle: short, detail: Text("Saved in this folder"),
                        shortDetail: shortDetail, maxTextWidth: limit, showsDisclosure: true) { Color.red.frame(width: 16, height: 16) })
                    let ideal = host.fittingSize
                    host.frame = CGRect(x: 0, y: 0, width: width, height: 40)
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    return (ideal, bitmap.tiffRepresentation)
                }
                for width in stride(from: 60, through: 420, by: 24) as StrideThrough<CGFloat> {
                    let plain = try image(nil, nil, width: width)
                    let measured = try image(Text(text).monospacedDigit(), Text("Saved in this folder"), width: width)
                    XCTAssertEqual(plain.0, measured.0, text)
                    XCTAssertEqual(plain.1, measured.1, "\(text) in \(width) points, limit \(limit ?? 0)")
                }
            }
        }
    }

    // MARK: -

    private static let raw = PhotoItem(id: "RAW.RAF", primaryURL: URL(fileURLWithPath: "/private/tmp/none/RAW.RAF"), pairedURL: nil,
                                       captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)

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

    private func removeKeys(of action: ReviewShortcutAction) throws {
        let key = ReviewShortcutPreferences.preferenceKey
        var shortcuts = ReviewShortcutPreferences.decode(fixture.defaults.string(forKey: key) ?? "")
        for assignment in shortcuts.assignments(for: action) { XCTAssertTrue(shortcuts.remove(assignment.id, for: action)) }
        fixture.defaults.set(shortcuts.encoded, forKey: key)
    }

    @MainActor
    private final class Inputs: ObservableObject {
        @Published var store: SessionStore
        @Published var item: PhotoItem
        @Published var source = HistogramAnalysisSource.renderedPreview
        @Published var loadFailed = false
        @Published var isBatch = false
        @Published var isDisabled = false
        @Published var contrast = ColorSchemeContrast.standard
        @Published var decisionSize: CGFloat = 27
        let defaults: UserDefaults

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
                    MetadataDecisionButton(store: store, size: inputs.decisionSize)
                    MetadataEditingControls(store: store, showsDecision: inputs.isBatch)
                    HistogramSection(item: inputs.item, analysis: inputs.loadFailed ? nil : analysis, source: inputs.source,
                                     loadFailed: inputs.loadFailed, store: store)
                }
                .padding(12)
                .disabled(inputs.isDisabled)
                .environment(\._colorSchemeContrast, inputs.contrast)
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

        /// Picks from the color menu without opening it.
        func chooseColor(_ label: PhotoColorLabel) throws {
            let button = try XCTUnwrap(SelectionInteractionFixture.descendants(host).lazy.compactMap { $0 as? NSPopUpButton }.first)
            let menu = try XCTUnwrap(button.menu)
            (menu.delegate as? NSObject)?.perform(NSSelectorFromString("popUpButtonCell:willShowMenu:"), with: button.cell, with: menu)
            let index = menu.indexOfItem(withTitle: label.localizedDisplayName)
            XCTAssertGreaterThanOrEqual(index, 0)
            menu.performActionForItem(at: index)
        }

        func picture(of title: String) throws -> Data? {
            let element = try XCTUnwrap(SelectionInteractionFixture.elements(host).first { SelectionInteractionFixture.label($0) == title }, title)
            let screen = try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue
            let frame = host.convert(window.convertFromScreen(screen), from: nil)
            XCTAssertTrue(host.bounds.contains(frame) && !frame.isEmpty, title)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: frame))
            host.cacheDisplay(in: frame, to: bitmap)
            return bitmap.tiffRepresentation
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
