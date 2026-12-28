import Foundation
import XCTest
@testable import Louppe

final class ArchiveFolderIndexTests: XCTestCase {
    private let syntheticRoot = URL(fileURLWithPath: "/archive", isDirectory: true)

    func testDiscoveryRetainsEmptyDirectoriesButExcludesHiddenPackagesAndSymlinks() throws {
        let root = try fixture(["shoot/A.JPG", "shoot/nested/B.JPG"])
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["empty", ".hidden", "Library.photoslibrary"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"),
            withDestinationURL: root.appendingPathComponent("shoot"))
        let inventory = try FolderScanner.discoverInventory(root)
        XCTAssertEqual(Set(inventory.directories.map(\.id)), ["", "empty", "shoot", "shoot/nested"])
        XCTAssertTrue(inventory.directories.allSatisfy { $0.identity != nil })
        let index = ArchiveFolderIndex(root: root, directories: inventory.directories, items: inventory.items)
        XCTAssertEqual(index.node(for: "empty")?.subtreeCount, 0)
        XCTAssertEqual(index.node(for: "")?.subtreeCount, 2)
        XCTAssertEqual(index.node(for: "shoot")?.directCount, 1)
        try FolderScanner.validateDirectories(in: inventory)
    }

    func testNaturalSiblingOrderingPrefixIsolationAndExactDirectScope() {
        let items = [photo("root.JPG"), photo("2/A.JPG"), photo("2/nested/B.JPG"),
                     photo("20/C.JPG"), photo("10/D.JPG")]
        let index = ArchiveFolderIndex(root: syntheticRoot, directories: [], items: items)
        XCTAssertEqual(index.children(of: ""), ["2", "10", "20"])
        XCTAssertEqual(index.itemIndices(in: "2", includingDescendants: false), [1])
        XCTAssertEqual(Set(index.itemIndices(in: "2", includingDescendants: true)), [1, 2])
        XCTAssertEqual(index.itemIndices(in: "20", includingDescendants: true), [3])
        XCTAssertEqual(index.itemIndices(in: "", includingDescendants: false), [0])
        XCTAssertEqual(index.itemIndices(in: "", includingDescendants: true), Array(items.indices))
        XCTAssertTrue(index.itemIndices(in: "missing", includingDescendants: true).isEmpty)
        XCTAssertEqual(index.breadcrumbs(to: "2/nested").map(\.id), ["", "2", "2/nested"])
    }

    func testSkippedEntriesCannotHideFollowingSiblingAndMediaNamedDirectoryRemainsAFolder() throws {
        let root = try fixture(["B-folder/nested/A.JPG", "C-folder.JPG/nested/B.JPG"])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("A-package.app"),
            withIntermediateDirectories: true)
        try Data("package contents are excluded".utf8).write(to:
            root.appendingPathComponent("A-package.app/hidden.JPG"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("A-link"),
            withDestinationURL: root.appendingPathComponent("B-folder"))
        // A back-link would loop if FileManager followed directory symlinks.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("B-folder/back"),
            withDestinationURL: root)
        let inventory = try FolderScanner.discoverInventory(root)
        XCTAssertEqual(Set(inventory.items.map(\.id)), ["B-folder/nested/A.JPG", "C-folder.JPG/nested/B.JPG"])
        XCTAssertEqual(Set(inventory.directories.map(\.id)),
                       ["", "B-folder", "B-folder/nested", "C-folder.JPG", "C-folder.JPG/nested"])
        XCTAssertFalse(inventory.items.contains { $0.id == "C-folder.JPG" },
            "recognized file extensions do not turn directory entries into media")
        try FolderScanner.validateDirectories(in: inventory)
    }

    func testUnicodeEquivalentDisplayNamesAndLiteralPercentPathsStayDistinct() {
        let first = "Caf%C3%A9", second = "Cafe%CC%81", literal = "Caf%25C3%25A9"
        let directories = [directory(first, name: "Caf\u{00e9}"), directory(second, name: "Cafe\u{0301}"),
                           directory(literal, name: "Caf%C3%A9")]
        let index = ArchiveFolderIndex(root: syntheticRoot, directories: directories,
            items: [photo("\(first)/A.JPG"), photo("\(second)/B.JPG"), photo("\(literal)/C.JPG")])
        XCTAssertEqual(index.nodes.count, 4)
        for (id, offset) in [(first, 0), (second, 1), (literal, 2)] {
            XCTAssertEqual(index.itemIndices(in: id, includingDescendants: true), [offset])
            XCTAssertEqual(index.node(for: id)?.subtreeCount, 1)
        }
    }

    func testCrossFolderPairsCountOnceAtSharedAncestorsAndBelongToEitherParent() {
        let pair = PhotoItem(primaryFile: file("shoot/raw/A.NEF"), pairedFile: file("shoot/jpeg/A.JPG"))
        let nestedPair = PhotoItem(primaryFile: file("shoot/B.NEF"), pairedFile: file("shoot/jpeg/B.JPG"))
        let sameParentPair = PhotoItem(primaryFile: file("shoot/raw/C.NEF"), pairedFile: file("shoot/raw/C.JPG"))
        let index = ArchiveFolderIndex(root: syntheticRoot, directories: [], items: [pair, nestedPair, sameParentPair])
        XCTAssertEqual(index.node(for: "")?.subtreeCount, 3)
        XCTAssertEqual(index.node(for: "shoot")?.subtreeCount, 3)
        XCTAssertEqual(index.node(for: "shoot")?.directCount, 1)
        XCTAssertEqual(index.node(for: "shoot/raw")?.directCount, 2)
        XCTAssertEqual(Set(index.itemIndices(in: "shoot/jpeg", includingDescendants: false)), [0, 1])
        XCTAssertEqual(Set(index.itemIndices(in: "shoot", includingDescendants: true)), [0, 1, 2])
    }

    func testManifestRejectsReplacedEmptyDirectoryEvenWithoutAnyMedia() throws {
        let root = try fixture([])
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let inventory = try FolderScanner.discoverInventory(root)
        try FileManager.default.moveItem(at: empty, to: root.appendingPathComponent("old-empty"))
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderScanner.validateDirectories(in: inventory))
    }

    func testDirectoryContentsTimestampDoesNotChangeStableDirectoryIdentity() throws {
        let root = try fixture(["shoot/A.JPG"])
        defer { try? FileManager.default.removeItem(at: root) }
        let inventory = try FolderScanner.discoverInventory(root)
        try Data("new unrelated contents".utf8).write(to: root.appendingPathComponent("shoot/readme.unknown"))
        XCTAssertNoThrow(try FolderScanner.validateDirectories(in: inventory))
    }

    func testDirectoryReplacementDuringMetadataCannotReturnReadyItems() throws {
        let root = try fixture(["A.JPG"])
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let inventory = try FolderScanner.discoverInventory(root)
        XCTAssertThrowsError(try FolderScanner.prepareMetadata(in: inventory,
            beforeFinalIdentityValidation: {
                try FileManager.default.moveItem(at: empty, to: root.appendingPathComponent("old-empty"))
                try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            }, metadataReaderForTesting: { _ in MetadataExtractor.ScanInfo() }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".louppe_session.json").path))
    }

    func testCancellationDuringDirectoryDiscoveryAndValidationStopsWithoutSidecarWrites() throws {
        let root = try fixture(["shoot/A.JPG", "other/B.JPG"])
        defer { try? FileManager.default.removeItem(at: root) }
        let flag = FolderScanner.CancelFlag()
        XCTAssertThrowsError(try FolderScanner.discoverInventory(root, isCancelled: { flag.isSet },
            beforeEnumeratingURLForTesting: { _ in flag.set() }))
        let inventory = try FolderScanner.discoverInventory(root)
        XCTAssertThrowsError(try FolderScanner.validateDirectories(in: inventory, isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".louppe_session.json").path))
    }

    func testScopedPreparedFilterKeepsSortGroupsAndRejectsInvalidOrDuplicateIndices() {
        let items = [photo("a/Z.JPG", date: 30), photo("b/A.JPG", date: 10),
                     photo("a/B.JPG", date: 20), photo("b/C.JPG", date: 40)]
        for key in [PhotoSort.Key.captureDate, .name, .folderHierarchy, .decision, .camera] {
            for ascending in [true, false] {
                let sort = PhotoSort(key: key, ascending: ascending)
                var index = PreparedSessionIndex()
                index.rebuildItems(items, sort: sort)
                let expected = index.sortedIndices.filter { [0, 2].contains($0) }
                index.applyFilter(PhotoFilter(), to: items, sort: sort, isGroupingEnabled: true,
                    candidateIndices: [2, -1, 0, 2, 400])
                XCTAssertEqual(index.visibleIndices, expected)
                XCTAssertEqual(index.visibleGroups.flatMap(\.indices), expected)
                XCTAssertEqual(index.visibleEntries.map(\.index), expected)
                XCTAssertNil(index.location(forItemIndex: 1))
                index.applyFilter(PhotoFilter(), to: items, sort: sort, isGroupingEnabled: true, candidateIndices: [])
                XCTAssertTrue(index.visibleIndices.isEmpty)
            }
        }
    }

    private func directory(_ id: String, name: String? = nil) -> ArchiveFolderIndex.Directory {
        .init(id: id, parentID: id.lastIndex(of: "/").map { String(id[..<$0]) } ?? "",
              name: name ?? (id as NSString).lastPathComponent)
    }

    private func photo(_ id: String, date: Double = 0) -> PhotoItem { PhotoItem(primaryFile: file(id, date: date)) }

    private func file(_ id: String, date: Double = 0) -> PhotoFile {
        PhotoFile(id: id, url: URL(string: syntheticRoot.absoluteString + id)!,
                  captureDate: Date(timeIntervalSince1970: date), cameraModel: nil, lensModel: nil, fileSize: 1)
    }

    private func fixture(_ paths: [String]) throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp/louppe-folder-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("disposable image fixture".utf8).write(to: url)
        }
        return root
    }
}
