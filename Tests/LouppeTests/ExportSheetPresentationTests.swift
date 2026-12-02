import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ExportSheetPresentationTests: XCTestCase {
    private let size = CGSize(width: 640, height: 620)

    func testDecisionCheckboxesKeepIndependentMembershipAndPreviewCounts() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 2)
        store.items[0].setRating(.yes, ratedAt: nil)
        store.items[1].setRating(.no, ratedAt: nil)
        var selection: Set<Rating> = [.yes]
        let host = NSHostingView(rootView: DecisionCheckboxFixture(export: ExportView(store: store)) {
            selection = $0
        }.environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 340, height: 110))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)

        let yes = "\(L10n.text("Yes")) (\(L10n.number(1)))"
        let no = "\(L10n.text("No")) (\(L10n.number(1)))"
        let unmarked = "\(L10n.text("Unmarked")) (\(L10n.number(0)))"

        func assertSelection(_ expected: [Bool], previewCount: Int) throws {
            let elements = accessibilityElements(in: host)
            let labels = elements.compactMap(SelectionInteractionFixture.label)
            for (label, checked) in zip([yes, no, unmarked], expected) {
                let checkbox = try XCTUnwrap(elements.first { SelectionInteractionFixture.label($0) == label },
                                             "Missing \(label) in \(labels)")
                XCTAssertEqual(checkbox.value(forKey: "accessibilityRole") as? String, NSAccessibility.Role.checkBox.rawValue)
                XCTAssertEqual((checkbox.value(forKey: "accessibilityValue") as? NSNumber)?.boolValue, checked, label)
            }
            let configuration = ExportSelectionConfiguration(scope: .filtered,
                predicate: ExportSelectionPredicate(decisions: selection))
            let snapshot = configuration.snapshot(items: store.items, filtered: [0, 1], selected: [])
            XCTAssertEqual(snapshot.itemCount, previewCount)
        }

        func click(_ label: String) async throws {
            let checkbox = try XCTUnwrap(accessibilityElements(in: host).first {
                SelectionInteractionFixture.label($0) == label
            })
            let frame = window.convertFromScreen(try XCTUnwrap(checkbox.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
            XCTAssertTrue(host.convert(host.bounds, to: nil).contains(frame))
            try SelectionInteractionFixture.click(CGPoint(x: frame.midX, y: frame.midY), window: window)
            try await SelectionInteractionFixture.settle(host)
        }

        try assertSelection([true, false, false], previewCount: 1)
        try await click(yes)
        try assertSelection([false, false, false], previewCount: 0)
        try await click(no)
        try await click(yes)
        try assertSelection([true, true, false], previewCount: 2)
        try await click(unmarked)
        try assertSelection([true, true, true], previewCount: 2)
    }

    /// Attack 7: the sheet seeds its setup from the store's flow owner, and a
    /// sheet's disappearance ends only its own flow.
    func testTheSheetSeedsFromTheStoreFlowAndItsDisappearanceEndsOnlyThatFlow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 2)
        store.presentExport()
        let flow = try XCTUnwrap(store.exportFlow)
        XCTAssertEqual(flow.setup.selection, .initial(hasExplicitSelection: false, keepersOnly: false))
        XCTAssertEqual(flow.setup.mode, .copy)
        flow.setup.mode = .metadataXMP
        let seeded = flow.setup
        let host = NSHostingView(rootView: ExportView(store: store).environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let labels = accessibilityElements(in: host).compactMap(SelectionInteractionFixture.label)
        XCTAssertTrue(labels.contains(L10n.text("Review Sidecars…")), "Seeded in XMP mode: \(labels)")
        XCTAssertEqual(flow.setup, seeded, "Mounting writes nothing back")

        // The next presentation's flow outlives the old sheet's disappearance.
        store.presentExport(keepersOnly: true)
        let next = try XCTUnwrap(store.exportFlow)
        XCTAssertFalse(next === flow)
        window.contentView = nil
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(store.exportFlow === next)
        XCTAssertEqual(flow.exporter.state, .summary)
        store.endExportFlow(next)
        XCTAssertNil(store.exportFlow)
    }

    func testProgressStopsRunOnEscapeAndNeverOnReturn() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        let exporter = ExportManager()
        let host = NSHostingView(rootView: ExportView(store: store, exporter: exporter))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.contentView = nil; window.close() }
        let enter = try key("\r", code: 36, in: window)
        let escape = try key("\u{1b}", code: 53, in: window)

        // Escape runs every progress ✕ (`OperationProgressSheetTests`);
        // Return never does.
        for state in [ExportManager.State.validatingDestination(.copy), .preparingMultiDestination, .preparingXMP(.copy)] {
            exporter.state = state
            try await SelectionInteractionFixture.settle(host)
            _ = host.performKeyEquivalent(with: enter)
            XCTAssertEqual(exporter.state, state)
            XCTAssertTrue(host.performKeyEquivalent(with: escape))
            XCTAssertEqual(exporter.state, .summary)
        }

        // Copy's Escape asks first; that dialog is checked in a window that
        // hides sheets (`OperationProgressSheetTests.testEscapeRunsEveryStop`).
        exporter.state = .working(mode: .copy, completedBytes: 42, totalBytes: 100)
        try await SelectionInteractionFixture.settle(host)
        _ = host.performKeyEquivalent(with: enter)
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented, "Return never stops Copy")

        // Move can't stop: no ✕, so neither key does anything.
        let move = ExportManager.State.working(mode: .move, completedBytes: 42, totalBytes: 100)
        exporter.state = move
        try await SelectionInteractionFixture.settle(host)
        _ = host.performKeyEquivalent(with: enter)
        _ = host.performKeyEquivalent(with: escape)
        XCTAssertEqual(exporter.state, move)
        XCTAssertFalse(exporter.isCopyStopConfirmationPresented)
        XCTAssertFalse(exporter.isCancellingCopy)

        exporter.state = .failed("The destination is unavailable.")
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(host.performKeyEquivalent(with: enter))
        XCTAssertEqual(exporter.state, .summary)

        try await capture("sheet-export-terminal-failure", fixture: fixture) {
            let manager = ExportManager()
            manager.state = .failed("The destination is unavailable.")
            return ExportView(store: fixture.store(), exporter: manager)
        }
    }

    func testResolverKeepsItsAccessibleRowsWithShortAndLongFilenames() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let stems = ["IMG_0420", String(repeating: "Long RAW and JPEG comparison filename ", count: 4) + "0420"]
        for stem in stems {
            let raw = try member(stem + ".NEF", role: .raw, rating: .yes, root: fixture.root)
            let jpeg = try member(stem + ".JPG", role: .jpeg, rating: .no, root: fixture.root)
            let conflict = XMPSameStemConflictDescriptor(
                id: stem, sessionGeneration: 0, members: [raw, jpeg],
                differingDimensions: [.decision, .stars, .color], resolutionEligibility: .eligible
            )
            let resolver = XMPConflictResolverView(conflicts: [conflict], onCancel: {}, onApply: { _ in })
            let host = NSHostingView(rootView: resolver.metadataComparison(conflict.members, differing: conflict.differingDimensions)
                .frame(width: size.width - 48)
                .environment(\.accessibilityEnabled, true))
            let window = SelectionInteractionFixture.mount(host, size: size)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let labels = accessibilityElements(in: host).compactMap(SelectionInteractionFixture.label)
            let rawLabel = L10n.text("\("RAW"), \(raw.filename), decision \(L10n.text("Yes")), \(L10n.plural("%lld stars", 4)), color \(PhotoColorLabel.red.localizedDisplayName)")
            let jpegLabel = L10n.text("\("JPEG"), \(jpeg.filename), decision \(L10n.text("No")), \(L10n.text("Unrated")), color \(L10n.text("None"))")
            XCTAssertEqual(labels.filter { $0 == rawLabel || $0 == jpegLabel }, [rawLabel, jpegLabel], "Labels: \(labels)")

            let name = stem == stems[0] ? "sheet-xmp-conflict" : "sheet-xmp-conflict-long"
            try await capture(name, fixture: fixture) { resolver }
        }
    }

    private func member(_ name: String, role: XMPSameStemConflictDescriptor.Role, rating: Rating, root: URL)
        throws -> XMPSameStemConflictDescriptor.Member {
        let url = root.appendingPathComponent(name)
        try Data().write(to: url)
        return .init(
            id: name, exactPath: try XMPExactFileSystemPath(url: url), role: role,
            metadata: .init(fileID: name, rating: rating, ratedAt: nil,
                            starRating: role == .raw ? .four : nil, colorLabel: role == .raw ? .red : nil),
            scannedIdentity: try FileOperationJournal.captureIdentity(at: url),
            wasSelectedForExport: true
        )
    }

    private func key(_ text: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private func capture<V: View>(_ name: String, fixture: SelectionInteractionFixture, view: () -> V) async throws {
        guard let folder = ProcessInfo.processInfo.environment["LOUPPE_P3_CAPTURE_OUTPUT"] else { return }
        for appearance in OffscreenCapture.Appearance.allCases {
            let output = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(appearance.rawValue).png")
            try await OffscreenCapture.capture(view(), defaults: fixture.defaults, size: size,
                title: name, appearance: appearance, to: output)
        }
    }

    private func accessibilityElements(in host: NSView) -> [NSObject] {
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

private struct DecisionCheckboxFixture: View {
    let export: ExportView
    let onChange: (Set<Rating>) -> Void
    @State private var ratings: Set<Rating> = [.yes]

    var body: some View {
        HStack {
            export.ratingToggle(.yes, count: 1, label: L10n.text("Yes"), in: $ratings)
            export.ratingToggle(.no, count: 1, label: L10n.text("No"), in: $ratings)
            export.ratingToggle(.undecided, count: 0, label: L10n.text("Unmarked"), in: $ratings)
        }
        .onChange(of: ratings) { _, ratings in onChange(ratings) }
    }
}
