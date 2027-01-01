import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ArchiveFoldersOutlineTests: XCTestCase {
    func testContextMenuOffersDirectFolderScopeAndRejectsRetiredGeneration() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let a = try XCTUnwrap(fixture.item("A"))
        let row = fixture.outline.row(forItem: a)
        let menu = try XCTUnwrap(fixture.coordinator.menu(forRow: row))
        let toggle = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(toggle.title, L10n.text("Include Subfolders"))
        XCTAssertEqual(toggle.state, .on)
        fixture.coordinator.toggleDescendants(toggle)
        XCTAssertEqual(fixture.state.selections, ["A"])
        XCTAssertEqual(fixture.state.scopes, [false])
        fixture.update()
        let cell = try XCTUnwrap(fixture.coordinator.outlineView(fixture.outline,
            viewFor: fixture.outline.outlineTableColumn, item: a) as? ArchiveFoldersView.FolderCell)
        XCTAssertEqual(cell.countField.stringValue, "1", "direct-folder count excludes the nested item")

        let staleMenu = try XCTUnwrap(fixture.coordinator.menu(forRow: row))
        let staleToggle = try XCTUnwrap(staleMenu.items.first)
        let staleItem = a
        fixture.state.index = fixture.state.index.reproject(items: [])
        fixture.update()
        fixture.coordinator.toggleDescendants(staleToggle)
        XCTAssertEqual(fixture.state.scopes, [false], "a menu from a replaced archive cannot change scope")
        XCTAssertNil(fixture.coordinator.outlineView(fixture.outline,
            viewFor: fixture.outline.outlineTableColumn, item: staleItem))
        XCTAssertEqual(fixture.coordinator.reloadCount, 2)
    }

    @MainActor
    private final class State {
        var index: ArchiveFolderIndex
        var selected = ""
        var expanded: Set<String> = [""]
        var includesDescendants = true
        var selections: [String] = []
        var scopes: [Bool] = []
        var expansionReports = 0
        init(folderCount: Int?, nestedParents: Int = 0) {
            let root = URL(fileURLWithPath: "/disposable-archive-outline")
            var directories: [ArchiveFolderIndex.Directory] = [
                .init(id: "", parentID: nil, name: "Fixture", identity: nil),
                .init(id: "A", parentID: "", name: "A", identity: nil),
                .init(id: "A/Nested", parentID: "A", name: "Nested", identity: nil),
                .init(id: "Empty", parentID: "", name: "Empty", identity: nil),
                .init(id: "Z", parentID: "", name: "Z", identity: nil)
            ]
            if let folderCount {
                directories += (0..<folderCount).map {
                    .init(id: "Folder\($0)", parentID: "", name: "Folder\($0)", identity: nil)
                }
            }
            for parent in 0..<nestedParents {
                directories += [.init(id: "P\(parent)", parentID: "", name: "P\(parent)", identity: nil),
                                .init(id: "P\(parent)/Child", parentID: "P\(parent)", name: "Child", identity: nil)]
            }
            let items = ["A/one.jpg", "A/Nested/two.jpg"].map { path in
                PhotoItem(primaryFile: PhotoFile(id: path, url: root.appendingPathComponent(path),
                    captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1))
            }
            index = ArchiveFolderIndex(root: root, directories: directories, items: items)
        }
        var view: ArchiveFoldersView {
            ArchiveFoldersView(index: index, selectedFolderID: selected, expandedFolderIDs: expanded,
                includesDescendants: includesDescendants,
                onSelect: { self.selected = $0; self.selections.append($0) },
                onExpansionChange: { self.expanded = $0; self.expansionReports += 1 },
                onIncludesDescendantsChange: { self.includesDescendants = $0; self.scopes.append($0) })
        }
    }

    @MainActor
    private final class Fixture {
        let state: State
        let coordinator: ArchiveFoldersView.Coordinator
        let scroll: NSScrollView
        let outline: ArchiveFoldersView.OutlineView
        let window: NSWindow
        init(folderCount: Int? = nil, nestedParents: Int = 0) {
            _ = NSApplication.shared
            state = State(folderCount: folderCount, nestedParents: nestedParents)
            coordinator = ArchiveFoldersView.Coordinator(owner: state.view)
            scroll = coordinator.makeScrollView()
            scroll.frame = NSRect(x: 0, y: 0, width: 220, height: 240)
            outline = scroll.documentView as! ArchiveFoldersView.OutlineView
            window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            window.contentView?.layoutSubtreeIfNeeded()
            outline.layoutSubtreeIfNeeded()
        }
        func update() { coordinator.owner = state.view; coordinator.update(scroll) }
        func item(_ id: String) -> ArchiveFoldersView.FolderItem? {
            for row in 0..<outline.numberOfRows {
                if let item = outline.item(atRow: row) as? ArchiveFoldersView.FolderItem,
                   item.node.id == id { return item }
            }
            return nil
        }
        func close() { coordinator.dismantle(scroll); window.close() }
    }
}
