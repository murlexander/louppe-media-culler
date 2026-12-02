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

    func testExportProgressAndResultFitTheirContent() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let exporter = ExportManager()
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 620))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(host.fittingSize, CGSize(width: 640, height: 620), "Setup keeps its form height")

        let states: [ExportManager.State] = [
            .validatingDestination(.copy),
            .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000),
            .working(mode: .move, completedBytes: 42_000_000, totalBytes: 100_000_000),
            .finished(.init(mode: .copy, files: 10, failedPhotos: 0, inconsistentPhotos: 0, cancelled: false,
                cancellationReason: nil, journalFailure: false, recoveryRequired: false, failureMessage: nil,
                destination: fixture.root, destinations: [fixture.root], xmpSummary: nil)),
            .failed("The destination is read-only."),
        ]
        for state in states {
            let exporter = ExportManager()
            exporter.state = state
            let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter)
                .environment(\.accessibilityEnabled, true))
            let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 400))
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let size = host.fittingSize
            XCTAssertLessThan(size.height, 330, "\(state) must not float above an empty area")
            if case .finished = state {
                XCTAssertEqual(size.width, 640, "\(state)")
                XCTAssertGreaterThan(size.height, 150, "\(state) keeps its header, content and actions")
            } else if case .failed = state {
                XCTAssertEqual(size.width, 640, "\(state)")
                XCTAssertGreaterThan(size.height, 150, "\(state) keeps its header, content and actions")
            } else {
                // Progress has the status panel's width, and no title header
                // or action row.
                XCTAssertEqual(size.width, FloatingStatusPanelMetrics.outerWidth, accuracy: 0.5, "\(state)")
                XCTAssertLessThan(size.height, 160, "\(state) is compact")
                XCTAssertGreaterThan(size.height, 50, "\(state) keeps its headline and progress")
                XCTAssertFalse(elements(in: host).contains { SelectionInteractionFixture.label($0) == L10n.text("Export")
                    || attribute("accessibilityValue", of: $0) as? String == L10n.text("Export") }, "\(state) has no Export title")
            }
        }

        // Moving has no action row, like Rename's progress: the same headline,
        // bar, count and "Keep Louppe open" line give the same height. (Body
        // text sits in a scroll view, which offscreen accessibility can't read.)
        let moving = ExportManager()
        moving.state = .working(mode: .move, completedBytes: 42_000_000, totalBytes: 100_000_000)
        store.presentSourceFileOperationForTesting(progress: .init(action: .organizing, done: 4, total: 10))
        defer { store.presentSourceFileOperationForTesting() }
        let export = NSHostingView(rootView: ExportView(store: store, exporter: moving)).fittingSize.height
        let rename = NSHostingView(rootView: RenameFilesView(store: store)).fittingSize.height
        XCTAssertEqual(export, rename, accuracy: 1, "Export reads the same as Rename and Organize while it works")
    }

    func testExportPreparationStepsFitAndKeepTheirCancelActions() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let steps: [(ExportManager.State, String)] = [
            (.preparingXMP(.copy), L10n.text("Stop Checking")),
            (.preparingMultiDestination, L10n.text("Cancel")),
        ]
        for (state, cancel) in steps {
            let exporter = ExportManager()
            exporter.state = state
            let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter)
                .environment(\.accessibilityEnabled, true))
            let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 400))
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let size = host.fittingSize
            XCTAssertEqual(size.width, FloatingStatusPanelMetrics.outerWidth, accuracy: 0.5, "\(state) has the panel's width")
            XCTAssertLessThan(size.height, 160, "\(state) is compact")
            let button = try XCTUnwrap(elements(in: host).first { SelectionInteractionFixture.label($0) == cancel },
                                       "\(state) keeps \(cancel)")
            XCTAssertEqual(attribute("accessibilityRole", of: button) as? String, NSAccessibility.Role.button.rawValue)
        }
        // Escape still cancels the routed-plan check (Return never starts it).
        let exporter = ExportManager()
        exporter.state = .preparingMultiDestination
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 400))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(host.performKeyEquivalent(with: escape))
        XCTAssertEqual(exporter.state, .summary)
    }

    func testLongFittedResultScrollsAndKeepsDoneVisible() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        // A valid folder name with many line breaks is printed verbatim.
        let folder = fixture.root.appendingPathComponent((1...40).map { "L\($0)" }.joined(separator: "\n"))
        let exporter = ExportManager()
        exporter.state = .finished(.init(mode: .copy, files: 10, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: false, cancellationReason: nil, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: folder, destinations: [folder], xmpSummary: nil))
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter)
            .environment(\.accessibilityEnabled, true))
        let size = host.fittingSize
        XCTAssertEqual(size.width, 640)
        XCTAssertLessThanOrEqual(size.height, 620, "The result never outgrows the setup height")
        XCTAssertGreaterThan(size.height, 400, "Long content uses the room it has")
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? NSScrollView }.first,
                                   "The overflowing body scrolls")
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height + 100, "The message overflows into the scroll view")
        let done = try XCTUnwrap(elements(in: host).first { SelectionInteractionFixture.label($0) == L10n.text("Done") })
        let frame = host.convert(window.convertFromScreen(
            try XCTUnwrap(attribute("accessibilityFrame", of: done) as? NSValue).rectValue), from: nil)
        XCTAssertTrue(host.bounds.contains(frame), "Done stays on screen: \(frame) in \(host.bounds)")
    }

    func testKeepOpenLineNamesTheRunningOperation() {
        XCTAssertEqual(KeepOpenNote.export(.copy), L10n.text("Keep Louppe open until copying finishes."))
        XCTAssertEqual(KeepOpenNote.export(.move), L10n.text("Keep Louppe open until moving finishes."))
        XCTAssertEqual(KeepOpenNote.sourceOperation(.rename, action: .organizing),
                       L10n.text("Keep Louppe open until renaming finishes."))
        XCTAssertEqual(KeepOpenNote.sourceOperation(.organization, action: .organizing),
                       L10n.text("Keep Louppe open until moving finishes."))
        for kind in [SourceFileChangeKind.rename, .organization] {
            XCTAssertEqual(KeepOpenNote.sourceOperation(kind, action: .restoring),
                           L10n.text("Keep Louppe open until restoring finishes."))
        }
        for language in ["es", "pt", "zh-Hans", "ar", "hi"] {
            let notes = ["copying", "moving", "renaming", "restoring"].map {
                L10n.render(.init(stringLiteral: "Keep Louppe open until \($0) finishes."), language: language)
            }
            XCTAssertEqual(Set(notes).count, 4, "\(language) names each operation")
            XCTAssertFalse(notes.contains { $0.hasPrefix("Keep Louppe open") }, "\(language) is translated")
        }
    }

    func testRenameAndOrganizeProgressAndResultFitTheirContent() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let sheets: [(String, AnyView, CGFloat)] = [
            ("Rename", AnyView(RenameFilesView(store: store)), 680),
            ("Organize", AnyView(OrganizeSourceView(store: store)), 680),
        ]
        for (name, view, width) in sheets {
            let host = NSHostingView(rootView: view)
            let window = SelectionInteractionFixture.mount(host, size: CGSize(width: width, height: 650))
            defer { window.contentView = nil; window.close() }
            store.presentSourceFileOperationForTesting(progress: nil, outcome: nil)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(host.fittingSize.height, 650, "\(name) setup keeps its form height")

            let steps: [(String, SourceOrganizationProgress?, SourceOrganizationOutcome?)] = [
                ("progress", .init(action: .organizing, done: 4, total: 10), nil),
                ("result", nil, .init(movedFiles: 10, failedItems: 0, message: nil, wasUndo: false)),
                ("partial", nil, .init(movedFiles: 1, failedItems: 1,
                    message: "One file could not be changed and kept its original path.", wasUndo: false)),
            ]
            for (step, progress, outcome) in steps {
                store.presentSourceFileOperationForTesting(progress: progress, outcome: outcome)
                try await SelectionInteractionFixture.settle(host)
                let size = host.fittingSize
                XCTAssertEqual(size.width, step == "progress" ? FloatingStatusPanelMetrics.outerWidth : width,
                               accuracy: 0.5, "\(name) \(step)")
                XCTAssertLessThan(size.height, step == "progress" ? 160 : 330, "\(name) \(step) must fit its content")
                XCTAssertGreaterThan(size.height, step == "progress" ? 80 : 120, "\(name) \(step)")
            }
        }
    }

    func testScrolledEdgesIgnoreRoundingAndRubberBanding() {
        func edges(_ minY: CGFloat, _ maxY: CGFloat, _ height: CGFloat) -> [Bool] {
            let edges = SheetScrolledEdges(visibleMinY: minY, visibleMaxY: maxY, contentHeight: height)
            return [edges.top, edges.bottom]
        }
        XCTAssertEqual(edges(0, 200, 200), [false, false], "Content that fits")
        XCTAssertEqual(edges(0, 200, 600), [false, true], "At the top of long content")
        XCTAssertEqual(edges(150, 350, 600), [true, true], "In the middle")
        XCTAssertEqual(edges(400, 600, 600), [true, false], "At the end")
        XCTAssertEqual(edges(0.3, 200.2, 200.5), [false, false], "Rounding")
        XCTAssertEqual(edges(-30, 170, 200), [false, true], "Pulled past the top: content has moved under the actions")
        XCTAssertEqual(edges(30, 230, 200), [true, false], "Pulled past the end")
        XCTAssertEqual(SheetScrolledEdges(), SheetScrolledEdges(visibleMinY: 0, visibleMaxY: 10, contentHeight: 10))
    }

    /// A sheet at rest has no rules. One appears under the header or above
    /// the actions only while content is scrolled under that edge, in every
    /// layout. The rendered pixels of the production `SheetForm` are read.
    func testSheetRulesShowOnlyWhereContentIsScrolledUnder() async throws {
        guard SheetForm<EmptyView, EmptyView>.followsScrolling else {
            throw XCTSkip("macOS 14 can't read the scroll position and keeps both rules")
        }
        for layout in [SheetFormLayout.scrolling, .fitted, .grouped] {
            for rows in [2, 60] {
                let view = SheetForm(title: "Title", layout: layout) {
                    if layout == .grouped {
                        Section { ForEach(0..<rows, id: \.self) { Text("Row \($0)") } }
                    } else {
                        ForEach(0..<rows, id: \.self) { Text("Line \($0)") }
                    }
                } actions: {
                    Button("Done") {}
                }
                .operationSheetFrame(width: 480, height: layout == .fitted ? nil : 360)
                let host = NSHostingView(rootView: view)
                let window = SelectionInteractionFixture.mount(host, size: host.fittingSize)
                defer { window.contentView = nil; window.close() }
                try await SelectionInteractionFixture.settle(host)
                let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? NSScrollView }.first,
                                           "\(layout) \(rows)")
                let document = try XCTUnwrap(scroll.documentView)

                func rules() async throws -> [Bool] {
                    // Past the rule's 0.15-second fade.
                    try await Task.sleep(for: .milliseconds(400))
                    host.layoutSubtreeIfNeeded()
                    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
                    let body = scroll.convert(scroll.bounds, to: host)
                    // Rows from the top of the bitmap, whichever way the host is flipped.
                    func row(_ y: CGFloat) -> Int { Int((host.isFlipped ? y : host.bounds.height - y) * scale) }
                    func differs(_ a: CGFloat, _ b: CGFloat) throws -> Bool {
                        let x = rep.pixelsWide / 2
                        let first = try XCTUnwrap(rep.colorAt(x: x, y: row(a))?.usingColorSpace(.deviceRGB))
                        let second = try XCTUnwrap(rep.colorAt(x: x, y: row(b))?.usingColorSpace(.deviceRGB))
                        return abs(first.redComponent - second.redComponent) + abs(first.greenComponent - second.greenComponent)
                            + abs(first.blueComponent - second.blueComponent) > 0.03
                    }
                    let top = host.isFlipped ? body.minY : body.maxY, bottom = host.isFlipped ? body.maxY : body.minY
                    let up: CGFloat = host.isFlipped ? -1 : 1
                    // The rule is the point between the body and its neighbour;
                    // four points further is that neighbour's plain padding.
                    return [try differs(top + up * 0.5, top + up * 5), try differs(bottom - up * 0.5, bottom - up * 5)]
                }
                func scrollBody(to y: CGFloat) {
                    let visible = scroll.contentView.bounds.height
                    document.scroll(NSPoint(x: 0, y: document.isFlipped ? y : document.bounds.height - visible - y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }

                let overflow = document.bounds.height - scroll.contentView.bounds.height
                if rows == 2 {
                    XCTAssertLessThan(overflow, 1, "\(layout): two rows fit")
                    let visible = try await rules()
                    XCTAssertEqual(visible, [false, false], "\(layout): no rules at rest")
                } else {
                    XCTAssertGreaterThan(overflow, 200, "\(layout): sixty rows overflow")
                    var visible = try await rules()
                    XCTAssertEqual(visible, [false, true], "\(layout): more below")
                    scrollBody(to: 120)
                    visible = try await rules()
                    XCTAssertEqual(visible, [true, true], "\(layout): scrolled into the middle")
                    scrollBody(to: overflow)
                    visible = try await rules()
                    XCTAssertEqual(visible, [true, false], "\(layout): at the end")
                    scrollBody(to: 0)
                    visible = try await rules()
                    XCTAssertEqual(visible, [false, true], "\(layout): back at the top")
                }
            }
        }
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
