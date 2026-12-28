import Foundation
import ImageIO
import XCTest
@testable import Louppe

final class ModernImageFormatTests: XCTestCase {
    private let formats = [
        (ext: "jxl", type: "public.jpeg-xl"),
        (ext: "avif", type: "public.avif"),
        (ext: "webp", type: "org.webmproject.webp"),
    ]

    func testScanningRecognizesLowercaseAndUppercaseAsStandalonePhotos() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for format in formats {
            for (index, ext) in [format.ext, format.ext.uppercased()].enumerated() {
                let url = folder.appendingPathComponent("image-\(index).\(ext)")
                try FileManager.default.copyItem(at: fixture(format.ext), to: url)
            }
        }
        let items = try FolderScanner.scan(folder, progress: { _ in })
        XCTAssertEqual(items.count, 6)
        for item in items {
            XCTAssertEqual(item.mediaKind, .photo)
            XCTAssertTrue(item.isSupported)
            XCTAssertFalse(item.isRaw)
            XCTAssertNil(item.pairedURL)
        }
    }
    private func fixture(_ ext: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ModernImages/square.\(ext)")
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe-ModernImages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
