import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Export, Rename and Organize follow the same sheet rules: named form rows
/// and progress/result steps that fit their content.
@MainActor
final class SheetConsistencyTests: XCTestCase {
    /// The grouped Form's rows aren't exposed to accessibility offscreen, so
    /// this reads the rendered controls' key-view frames: every control in the
    /// form, the Decisions checkboxes and the Preset menu included, sits on
    /// the trailing side of its row, leaving the leading side for the row name.
    func testExportDecisionsAndPresetAreOrdinaryNamedFormRows() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let host = NSHostingView(rootView: ExportView(store: store, exporter: ExportManager())
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 640, height: 620))
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        host.window?.displayIfNeeded()

        let controls = SelectionInteractionFixture.elements(host)
            .filter { String(describing: type(of: $0)).hasSuffix("KeyViewProxy") }
            .compactMap { (attribute("accessibilityFrame", of: $0) as? NSValue)?.rectValue }
            .map { host.convert(window.convertFromScreen($0), from: nil) }
            .filter { $0.height > 0 && $0.maxY < host.bounds.height - 70 } // the form, not the action row
        let checkboxes = controls.filter { $0.height < 20 }
        let decisions = try XCTUnwrap(checkboxes.lazy.map { box in checkboxes.filter { abs($0.midY - box.midY) < 3 } }
            .first { $0.count == 3 }, "Yes, No and Unmarked share one row")
        XCTAssertGreaterThan(decisions.map(\.minX).min() ?? 0, 200, "Decisions checkboxes trail their row name")

        let menus = controls.filter { $0.height >= 20 && $0.height < 30 }
        XCTAssertGreaterThanOrEqual(menus.count, 4, "Mode, Preset, Scope, Stars and Color menus")
        let trailingEdge = try XCTUnwrap(menus.map(\.maxX).max())
        for menu in menus {
            XCTAssertEqual(menu.maxX, trailingEdge, accuracy: 4, "Every form value, Preset included, is trailing: \(menu)")
            XCTAssertLessThan(menu.width, 250, "No full-width quick-pick buttons: \(menu)")
        }
        for menu in menus {
            XCTAssertEqual(menus.filter { abs($0.midY - menu.midY) < 3 }.count, 1, "One menu per row: \(menu)")
        }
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
            XCTAssertEqual(size.width, 640, "\(state)")
            XCTAssertLessThan(size.height, 330, "\(state) must not float above an empty area")
            XCTAssertGreaterThan(size.height, 150, "\(state) keeps its header, content and actions")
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
            XCTAssertEqual(size.width, 640, "\(state)")
            XCTAssertLessThan(size.height, 330, "\(state) must not leave a gap above its actions")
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
        let folder = fixture.root.appendingPathComponent((1...40).map { "Line \($0)" }.joined(separator: "\n"))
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
                XCTAssertEqual(size.width, width, "\(name) \(step)")
                XCTAssertLessThan(size.height, 330, "\(name) \(step) must fit its content")
                XCTAssertGreaterThan(size.height, 120, "\(name) \(step)")
            }
        }
    }

    // MARK: - Helpers

    private func texts(in host: NSView) -> [String] { elements(in: host).compactMap(text(of:)) }

    private func attribute(_ name: String, of object: NSObject) -> Any? {
        object.responds(to: NSSelectorFromString(name)) ? object.value(forKey: name) : nil
    }

    private func text(of object: NSObject) -> String? {
        guard attribute("accessibilityRole", of: object) as? String == NSAccessibility.Role.staticText.rawValue
        else { return nil }
        if let value = attribute("accessibilityValue", of: object) as? String, !value.isEmpty { return value }
        return SelectionInteractionFixture.label(object)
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
