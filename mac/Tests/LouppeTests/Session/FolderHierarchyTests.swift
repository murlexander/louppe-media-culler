import Foundation
import XCTest
@testable import Louppe

final class FolderHierarchyTests: XCTestCase {
    func testRootAndLiteralRootLabelsRemainDistinctGroups() {
        let items = [makeItem("ROOT.JPG"), makeItem("Source folder/a.JPG"), makeItem("None/a.JPG")]
        let index = prepared(items)
        XCTAssertEqual(index.visibleGroups.count, 3)
        XCTAssertEqual(Set(index.visibleGroups.map(\.id)).count, 3)
        XCTAssertFalse(PhotoSort.Key.folderHierarchy.sameGroup(items[0], items[1]))
        XCTAssertFalse(PhotoSort.Key.folderHierarchy.sameGroup(items[0], items[2]))
    }

    func testByteDistinctUnicodeFoldersNeverMergeOrInterleave() {
        let items = [
            makeItem("caf%C3%A9/z.JPG", displayPath: "caf\u{00E9}/z.JPG"),
            makeItem("cafe%CC%81/a.JPG", displayPath: "cafe\u{0301}/a.JPG"),
            makeItem("caf%C3%A9/a.JPG", displayPath: "caf\u{00E9}/a.JPG"),
            makeItem("cafe%CC%81/z.JPG", displayPath: "cafe\u{0301}/z.JPG"),
        ]
        XCTAssertEqual(items[0].subfolder, items[1].subfolder, "Swift display-string equality normalizes Unicode")
        for ascending in [true, false] {
            let sort = PhotoSort(key: .folderHierarchy, ascending: ascending)
            let index = prepared(items, sort: sort)
            XCTAssertEqual(index.visibleGroups.count, 2)
            XCTAssertEqual(Set(index.visibleGroups.map(\.id)).count, 2)
            XCTAssertTrue(index.visibleGroups.allSatisfy { $0.indices.count == 2 })
            XCTAssertEqual(index.visibleIndices.map { items[$0].id }, items.sorted(by: sort.areInOrder).map(\.id))
            XCTAssertEqual(
                items.sorted(by: sort.areInOrder).map(\.id),
                items.reversed().sorted(by: sort.areInOrder).map(\.id)
            )
        }
    }

    private func prepared(_ items: [PhotoItem], sort: PhotoSort = .init(key: .folderHierarchy)) -> PreparedSessionIndex {
        var index = PreparedSessionIndex()
        index.rebuildItems(items, sort: sort)
        index.applyFilter(PhotoFilter(), to: items, sort: sort, isGroupingEnabled: true)
        return index
    }

    private func makeItem(_ id: String, displayPath: String? = nil, captureDate: Date? = nil) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(displayPath ?? id)"),
            displayRelativePath: displayPath,
            captureDate: captureDate,
            cameraModel: nil,
            lensModel: nil,
            fileSize: 1
        ))
    }
}
