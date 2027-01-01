import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ArchiveFolderCommandTests: XCTestCase {
    func testCommandsRejectFileWorkPresentationsWrongPhaseAndFlatArchives() {
        let store = makeStore()
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        XCTAssertFalse(store.canSelectNextArchiveFolder)
        XCTAssertFalse(store.selectNextArchiveFolder())
        store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false)
        store.isSortPresented = true
        XCTAssertFalse(store.selectNextArchiveFolder())
        XCTAssertFalse(store.canUseArchiveFolderCommands(allowingActionPalette: true))
        store.isSortPresented = false
        store.isActionPalettePresented = true
        XCTAssertFalse(store.selectNextArchiveFolder())
        XCTAssertTrue(store.canUseArchiveFolderCommands(allowingActionPalette: true))
        store.isActionPalettePresented = false
        store.phase = .welcome
        XCTAssertFalse(store.selectNextArchiveFolder())
        store.phase = .ready
        store.archiveFolderIndex = ArchiveFolderIndex(root: root, directories: [], items: [])
        XCTAssertFalse(store.canUseArchiveFolderCommands())
        XCTAssertNil(store.archiveNextFolderID(after: ""))
        XCTAssertNil(store.archivePreviousFolderID(before: ""))
    }

    private let root = URL(fileURLWithPath: "/private/tmp/louppe-synthetic-archive", isDirectory: true)
    private func makeStore(paths: [String] = ["root.JPG", "2/child/a.JPG", "10/b.JPG", "20/c.JPG",
                                              "Caf%C3%A9/d.JPG", "Cafe%CC%81/e.JPG"]) -> SessionStore {
        let store = SessionStore()
        store.items = paths.map {
            PhotoItem(primaryFile: PhotoFile(id: $0, url: URL(string: root.absoluteString + $0)!,
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1))
        }
        store.sort = PhotoSort(key: .name, ascending: true)
        store.archiveFolderIndex = ArchiveFolderIndex(root: root, directories: [
            .init(id: "Empty", parentID: "", name: "Empty")], items: store.items)
        store.phase = .ready
        return store
    }
}
