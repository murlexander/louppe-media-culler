import XCTest

/// What the app must never be able to do, looked for in its source. A test of the running app
/// could only show that it did not do it this time.
final class SourceTests: XCTestCase {
    func testTheAppCannotDeleteEjectOrGoOnline() throws {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Pocket")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 30, "the source is there to be read")
        let never = [
            // Photos: adding is the only thing done to it.
            "deleteAssets", "deleteAssetCollections", "deleteCollectionLists", "removeAssets", "PHAssetChangeRequest(for", "PHContentEditingOutput",
            // A camera or a card is only read.
            "requestDeleteFiles", "requestEject", "requestUploadFile", "requestSendPTPCommand", "requestTakePicture", "requestSyncClock", "trashItem",
            // Nothing leaves the phone.
            "URLSession", "URLRequest", "NWConnection", "import Network", "import WebKit", "import SafariServices", "isNetworkAccessAllowed = true",
        ]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in never where text.contains(name) { XCTFail("\(file.lastPathComponent) has \(name)") }
        }
    }
}
