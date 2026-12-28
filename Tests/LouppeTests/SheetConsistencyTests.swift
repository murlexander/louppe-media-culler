import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Export, Rename and Organize follow the same sheet rules: named form rows,
/// progress steps the size of the status panel and results that fit their
/// content.
@MainActor
final class SheetConsistencyTests: XCTestCase {
    /// Export's Preset and Decisions rows, mounted outside the grouped Form:
    /// offscreen, accessibility never reaches SwiftUI content inside a scroll
    /// view, so the production rows are exercised here through their public
    /// labels: real clicks on the checkboxes, the menu's value read back.
    func testExportPresetFollowsTheCheckboxesAndEachPresetSelectsItsCriteria() async throws {
        let state = PresetFixtureState()
        let host = NSHostingView(rootView: PresetRowsFixture(state: state)
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 520, height: 140))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)

        func frame(_ element: NSObject) throws -> CGRect {
            try XCTUnwrap(attribute("accessibilityFrame", of: element) as? NSValue).rectValue
        }
        func role(_ element: NSObject) -> String? { attribute("accessibilityRole", of: element) as? String }
        /// The pop-up button on the row the static text "Preset" names.
        func presetElement() throws -> NSObject {
            let elements = SelectionInteractionFixture.elements(host)
            let name = try XCTUnwrap(elements.first { role($0) == NSAccessibility.Role.staticText.rawValue
                && attribute("accessibilityValue", of: $0) as? String == L10n.text("Preset") }, "Missing the Preset row name")
            let nameFrame = try frame(name)
            return try XCTUnwrap(elements.first {
                role($0) == NSAccessibility.Role.popUpButton.rawValue
                    && (try? frame($0)).map { abs($0.midY - nameFrame.midY) < 6 && $0.minX > nameFrame.maxX } == true
            }, "Missing the Preset menu beside its name")
        }
        func presetValue() throws -> String? { attribute("accessibilityValue", of: try presetElement()) as? String }
        /// SwiftUI draws this pop-up itself: there is no NSPopUpButton or
        /// NSMenu until it opens, and opening one from an offscreen window
        /// would show the menu on screen. Choose through the picker's own path.
        func choose(_ pick: ExportQuickPick) async throws {
            PresetRowsFixture.picker(state).choose(pick)
            try await SelectionInteractionFixture.settle(host)
        }

        let keepers = L10n.text("Keepers (Yes)")
        XCTAssertEqual(try presetValue(), keepers)
        XCTAssertEqual(state.configuration, .preset(.keepers))

        // The Decisions name leads the row; its checkboxes trail.
        let elements = SelectionInteractionFixture.elements(host)
        let unmarked = "\(L10n.text("Unmarked")) (\(L10n.number(4)))"
        let name = try XCTUnwrap(elements.first { role($0) == NSAccessibility.Role.staticText.rawValue
            && attribute("accessibilityValue", of: $0) as? String == L10n.text("Decisions") }, "Missing the Decisions row name")
        let yes = try XCTUnwrap(elements.first { SelectionInteractionFixture.label($0)?.hasPrefix(L10n.text("Yes")) == true
            && role($0) == NSAccessibility.Role.checkBox.rawValue })
        let nameFrame = try frame(name)
        let yesFrame = try frame(yes)
        XCTAssertLessThan(nameFrame.maxX, yesFrame.minX)
        XCTAssertEqual(nameFrame.midY, yesFrame.midY, accuracy: 6)
        // Each checkbox is the only mark: as wide as a plain checkbox with the
        // same label, with no ✓ or ✗ glyph beside it.
        for (rating, label) in [(Rating.yes, "\(L10n.text("Yes")) (\(L10n.number(3)))"),
                                (.no, "\(L10n.text("No")) (\(L10n.number(3)))"), (.undecided, unmarked)] {
            let box = try XCTUnwrap(elements.first { SelectionInteractionFixture.label($0) == label }, label)
            let plain = NSHostingView(rootView: Toggle(label, isOn: .constant(rating == .yes))
                .toggleStyle(.checkbox).fixedSize()).fittingSize.width
            XCTAssertEqual(try frame(box).width, plain, accuracy: 1.5, "\(label) has no extra decision glyph")
        }

        // Keepers → Custom: a checkbox no longer matches the preset.
        try SelectionInteractionFixture.clickControl(unmarked, in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(state.configuration.predicate.decisions, [.yes, .undecided])
        XCTAssertEqual(try presetValue(), L10n.text("Custom"))

        // Custom → Keepers: Yes only, every star and color, the filtered scope.
        try await choose(.keepers)
        XCTAssertEqual(state.configuration, .preset(.keepers))
        XCTAssertEqual(try presetValue(), keepers)

        try await choose(.fourFiveStars)
        XCTAssertEqual(try presetValue(), L10n.text("4–5 Stars"))
        XCTAssertEqual(state.configuration, .preset(.fourFiveStars))
        XCTAssertEqual(state.configuration.predicate.decisions, [.yes, .no, .undecided])
        XCTAssertEqual(state.configuration.predicate.starStates, [.stars(.four), .stars(.five)])

        // All Selected needs a selection; nothing is selected here.
        try await choose(.allSelected)
        XCTAssertEqual(state.configuration, .preset(.fourFiveStars))
        XCTAssertEqual(try presetValue(), L10n.text("4–5 Stars"))
    }

    // MARK: - Helpers

    private func attribute(_ name: String, of object: NSObject) -> Any? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil
    }

    private func elements(in host: NSView) -> [NSObject] {
        var elements: [NSObject] = []
        var visited: Set<ObjectIdentifier> = []
        func visit(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            elements.append(object)
            for name in ["accessibilityChildren", "accessibilityContents", "accessibilityRows"] {
                let selector = NSSelectorFromString(name)
                if object.responds(to: selector),
                   let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] {
                    children.forEach(visit)
                }
            }
            if let view = object as? NSView {
                NSAccessibility.unignoredChildren(from: [view]).compactMap { $0 as? NSObject }.forEach(visit)
                view.subviews.forEach(visit)
            }
        }
        host.window?.displayIfNeeded()
        visit(host)
        return elements
    }
}

@MainActor
private final class PresetFixtureState: ObservableObject {
    @Published var configuration = ExportSelectionConfiguration.preset(.keepers)
}

/// Export's production Preset and Decisions rows over one configuration, as
/// ExportView wires them.
private struct PresetRowsFixture: View {
    @ObservedObject var state: PresetFixtureState

    static func picker(_ state: PresetFixtureState) -> ExportPresetPicker {
        ExportPresetPicker(configuration: Binding(get: { state.configuration }, set: { state.configuration = $0 }),
                           hasSelection: false, keepersFromWholeFolder: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Self.picker(state)
            ExportDecisionsRow(selection: $state.configuration.predicate.decisions) { rating in
                [Rating.yes: 3, .no: 3, .undecided: 4][rating] ?? 0
            }
        }
        .padding(16)
        .frame(width: 520)
    }
}
