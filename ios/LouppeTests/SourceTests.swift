import XCTest

/// What the app must never be able to do, looked for in its source. A test of the running app
/// could only show that it did not do it this time.
final class SourceTests: XCTestCase {
    private func files() throws -> [(name: String, text: String)] {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Louppe")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 30, "the source is there to be read")
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    func testTheAppCannotEditEjectOrGoOnline() throws {
        let never = [
            // Photos: photos are added and deleted, never edited, and albums only grow.
            "deleteAssetCollections", "deleteCollectionLists", "removeAssets", "PHAssetChangeRequest(for", "PHContentEditingOutput",
            // A camera or a card is only read.
            "requestDeleteFiles", "requestEject", "requestUploadFile", "requestSendPTPCommand", "requestTakePicture", "requestSyncClock", "trashItem",
            // Nothing leaves the phone but the counts.
            "NWConnection", "import Network", "import WebKit", "import SafariServices", "isNetworkAccessAllowed = true", "startDownloadingUbiquitousItem",
            // What goes out goes through the system's share sheet, where he sees to whom.
            "MFMailComposeViewController", "MFMessageComposeViewController", "UIPasteboard", "ShareLink",
        ]
        for file in try files() {
            for name in never where file.text.contains(name) { XCTFail("\(file.name) has \(name)") }
            for name in ["URLSession", "URLRequest"] where file.name != "Counts.swift" && file.text.contains(name) { XCTFail("\(file.name) has \(name)") }
        }
    }

    /// There is one place that deletes photos, and one that calls it: after the check of what he was told.
    func testPhotosAreDeletedInOnePlace() throws {
        func places(_ text: String) throws -> [String] { try files().flatMap { file in Array(repeating: file.name, count: file.text.components(separatedBy: text).count - 1) } }
        XCTAssertEqual(try places("deleteAssets"), ["PhotoLibrary.swift"])
        XCTAssertEqual(try places("PhotoLibrary.delete("), ["Deletion.swift"])
        XCTAssertEqual(try places("library.delete("), ["Deletion.swift"])
    }

    /// Photos may download the original of a photo he shares or a video he plays, and nothing for any other purpose.
    func testOnlySharingAndPlayMayDownload() throws {
        let files = try files()
        for file in files {
            for line in file.text.split(separator: "\n") where line.contains("isNetworkAccessAllowed") {
                let words = line.trimmingCharacters(in: .whitespaces)
                if words != "options.isNetworkAccessAllowed = false" { XCTAssertTrue(["SharedFiles.swift: options.isNetworkAccessAllowed = SharedFiles.mayDownload", "ClipBar.swift: options.isNetworkAccessAllowed = VideoClip.mayDownload"].contains("\(file.name): \(words)"), "\(file.name): \(words)") }
            }
        }
        XCTAssertEqual(Set(files.filter { $0.text.contains("static let mayDownload = true") }.map(\.name)), ["SharedFiles.swift", "ClipBar.swift"])
        // The files are made in one place, and that is called when he taps Share.
        XCTAssertEqual(files.filter { $0.text.contains("SharedFiles.mayDownload") || $0.text.contains("LibraryOriginals") }.map(\.name), ["SharedFiles.swift"])
        XCTAssertEqual(files.filter { $0.text.contains("ShareMaker()") || $0.text.contains("maker.make(") }.map(\.name), ["Sharing.swift"])
        XCTAssertEqual(files.filter { $0.text.contains("UIActivityViewController(") }.map(\.name), ["Sharing.swift"])
    }
}
