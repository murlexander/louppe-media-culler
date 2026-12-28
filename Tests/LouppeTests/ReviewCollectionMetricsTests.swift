import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ReviewCollectionMetricsTests: XCTestCase {
    /// A pair is one tile, found by either of its files.
    func testATileListKeepsBothFilesOfAPair() {
        func item(_ name: String, paired: String?) -> PhotoItem {
            PhotoItem(id: name, primaryURL: URL(fileURLWithPath: "/tmp/\(name)"), pairedURL: paired.map { URL(fileURLWithPath: "/tmp/\($0)") },
                      captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        let items = [item("a.JPG", paired: nil), item("b.RAF", paired: "b.JPG")]
        let entries = items.indices.map { PreparedSessionIndex.VisibleEntry(id: items[$0].id, index: $0) }
        let projection = ReviewCollectionProjection(groups: [.init(id: .ungrouped, title: nil, entries: entries[...])],
                                                    items: items, owner: ObjectIdentifier(self))
        XCTAssertEqual(projection.entries.map(\.physicalFileIDs), items.map { $0.individualFiles.map(\.id) })
        XCTAssertEqual(projection.entries[1].physicalFileIDs.count, 2)
        for file in items[1].individualFiles { XCTAssertEqual(projection.position(ofPhysicalFileID: file.id), 1) }
    }
}
