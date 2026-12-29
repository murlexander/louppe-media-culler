import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class DirectTouchInteractionTests: XCTestCase {
    func testNativeTileMenuHonorsSelectionAndFileOperationGate() throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu requires macOS 14.4") }
        _ = NSApplication.shared
        let suite = "DirectTouchInteractionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        store.items = ["A.JPG", "B.JPG"].map { name in
            PhotoItem(primaryFile: PhotoFile(id: name, url: URL(fileURLWithPath: "/tmp/\(name)"),
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1))
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.setIndex(0)
        let paths = store.items.map(\.primaryURL)
        var opens = 0
        let revision = store.items[1].contentRevision
        let menu = NSHostingMenu(rootView: MediaTileContextMenu(store: store, index: 1, revision: revision, open: { opens += 1 }))
        menu.update()
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.count, 7)
        XCTAssertNotNil(try XCTUnwrap(menu.items.first { $0.title == L10n.text("Open With") }).submenu,
                        "Open With is a native submenu for touch and pointer users")
        menu.performActionForItem(at: 0)
        XCTAssertEqual(opens, 1)
        menu.performActionForItem(at: 1)
        XCTAssertTrue(store.selectedIndices.contains(1))
        let yes = try XCTUnwrap(menu.items.firstIndex { $0.title == L10n.text("Mark Yes") })
        menu.performActionForItem(at: yes)
        XCTAssertEqual(store.items[1].rating, .yes)
        XCTAssertEqual(store.items[0].rating, .yes, "The menu shares the existing selected-items rating behavior")
        store.items.swapAt(0, 1)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(opens, 1, "A stale menu cannot open a replacement at the old index")
        store.items.swapAt(0, 1)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        defer { store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false) }
        let blocked = NSHostingMenu(rootView: MediaTileContextMenu(store: store, index: 1, revision: revision, open: {}))
        blocked.update()
        XCTAssertFalse(try XCTUnwrap(blocked.items.first { $0.title == L10n.text("Mark No") }).isEnabled)
        XCTAssertFalse(try XCTUnwrap(blocked.items.first { $0.title == L10n.text("Share…") }).isEnabled,
                       "Share waits for running file operations")
        let blockedOpenWith = try XCTUnwrap(blocked.items.first { $0.title == L10n.text("Open With") })
        // AppKit may keep a submenu parent enabled; none of its rows may be.
        let blockedRows = try XCTUnwrap(blockedOpenWith.submenu).items.filter { !$0.isSeparatorItem }
        XCTAssertFalse(blockedRows.isEmpty)
        XCTAssertFalse(blockedRows.contains(where: \.isEnabled), "Open With waits for running file operations")
        XCTAssertEqual(store.items.map(\.primaryURL), paths)
    }

    private func window(containing view: NSView) -> TouchTestWindow {
        let window = TouchTestWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }
}

@MainActor
private final class TouchTestWindow: NSWindow {
    var modalSheet: NSWindow?
    override var attachedSheet: NSWindow? { modalSheet }
}
