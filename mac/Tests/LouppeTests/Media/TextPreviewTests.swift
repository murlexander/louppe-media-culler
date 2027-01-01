import AppKit
import SwiftUI
import XCTest
@testable import Louppe

final class TextPreviewTests: XCTestCase {
    private func fixture(_ files: [String: Data]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeText-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for (name, bytes) in files { try bytes.write(to: root.appendingPathComponent(name)) }
        return root
    }

    func testScanKeepsTextSeparateFromPhotosAndSidecars() throws {
        let root = try fixture([
            "shot.NEF": Data(), "shot.JPG": Data(), "shot.md": Data("note".utf8),
            "readme.TXT": Data(), "data.XML": Data(), "rows.csv": Data(),
            "shot.xmp": Data(), ".louppe_session.json": Data(),
        ])
        let items = try FolderScanner.scan(root, pairingMode: .together) { _ in }
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(items.filter(\.isText).count, 4)
        XCTAssertEqual(items.filter { $0.pairedURL != nil }.count, 1)
        XCTAssertTrue(items.filter(\.isText).allSatisfy { $0.isSupported && !$0.hasVisualPreview && !$0.isPlayableMedia })
        var filter = PhotoFilter()
        filter.excludedMediaKinds = [.text]
        XCTAssertEqual(items.filter { PreparedPhotoFilter(filter).matches($0) }.count, 1)
        XCTAssertEqual(PhotoSelectionSummary(items: items).textCount, 4)
    }

    /// Text another app replaced since the scan is never shown, so it can't be decided on unseen.
    func testReplacedFileNeedsARescan() async throws {
        let root = try fixture(["changed.txt": Data("old".utf8)])
        let changed = try XCTUnwrap(FolderScanner.scan(root) { _ in }.first)
        try Data("new content".utf8).write(to: changed.primaryURL, options: .atomic)
        do {
            _ = try await TextPreviewLoader.shared.load(item: changed)
            XCTFail("Replaced file should require rescan")
        } catch TextPreviewLoader.PreviewError.changed { }
        let rescanned = try XCTUnwrap(FolderScanner.scan(root) { _ in }.first)
        let fresh = try await TextPreviewLoader.shared.load(item: rescanned)
        XCTAssertEqual(String(fresh.characters), "new content")
    }
}
