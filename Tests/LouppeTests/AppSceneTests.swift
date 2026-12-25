import AppKit
import XCTest
@testable import Louppe

/// The running app's scene and menus, which no hosted view can mount. Starts a
/// throwaway copy of the built app in the background; see `AppSceneDriver`.
@MainActor
final class AppSceneTests: XCTestCase {
    /// Opens a folder the way Finder does at launch, then reads every menu
    /// while the session changes.
    func testMenusFollowTheSessionWithoutUpdatingTheAppScene() async throws {
        let report = try await menuReport()
        let situations = Dictionary(uniqueKeysWithValues: report.situations.map { ($0.name, $0) })
        func item(_ path: String, _ situation: String) throws -> AppSceneDriver.MenuReport.Item {
            try XCTUnwrap(try XCTUnwrap(situations[situation]).items[path], "\(path) in \(situation)")
        }
        func assertEnabled(_ path: String, in enabled: Set<String>, line: UInt = #line) throws {
            for situation in report.situations {
                XCTAssertEqual(try item(path, situation.name).isEnabled, enabled.contains(situation.name),
                               "\(path), \(situation.name)", line: line)
            }
        }
        func assertChecked(_ path: String, in checked: Set<String>, line: UInt = #line) throws {
            for situation in report.situations {
                XCTAssertEqual(try item(path, situation.name).isChecked, checked.contains(situation.name),
                               "\(path), \(situation.name)", line: line)
            }
        }
        let all = Set(situations.keys), grid: Set = ["grid", "selected"], busy: Set = ["cleaning up"]

        for path in ["File > Open Folder…", "File > Open Apple Photos…", "File > Command Palette…",
                     "File > Rescan Folder", "File > Close Folder", "File > Export…"] {
            try assertEnabled(path, in: all.subtracting(busy))
        }
        for path in ["Edit > Undo Louppe Action", "Edit > Clear All Decisions…"] {
            try assertEnabled(path, in: ["marked"])
        }
        try assertEnabled("View > Zoom In", in: grid)
        try assertEnabled("View > View Photo at 100%", in: all.subtracting(grid).subtracting(busy))
        try assertChecked("View > Gallery", in: all.subtracting(grid))
        try assertChecked("View > Grid", in: grid)
        try assertChecked("View > Clipping Overlay", in: ["overlay on"])
        XCTAssertEqual(try item("File > Clean Up > Trash 3 Selected…", "selected").isEnabled, true)
        XCTAssertNil(situations["gallery again"]?.items["File > Clean Up > Trash 3 Selected…"])
        XCTAssertTrue(try item("File > Open Folder…", "gallery").shortcut.hasSuffix(" o"))

        let updates = report.situations.map(\.sceneUpdates)
        XCTAssertEqual(updates.last, updates.first, "The session changes, the app's scene does not: \(updates)")
        XCTAssertTrue(report.situations.allSatisfy { $0.windows.count == 1 })
    }

    private func menuReport() async throws -> AppSceneDriver.MenuReport {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent(), files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("LouppeAppScene-\(UUID().uuidString)")
        let identifier = "com.alexandermarkin.louppe.scene-test"
        defer {
            try? files.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
        let contents = root.appendingPathComponent("LouppeScene.app/Contents"), home = root.appendingPathComponent("home")
        for folder in ["MacOS", "Frameworks", "Resources"] {
            try files.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try files.createDirectory(at: home.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
        let executable = contents.appendingPathComponent("MacOS/Louppe")
        try files.copyItem(at: products.appendingPathComponent("Louppe"), to: executable)
        try files.copyItem(at: products.appendingPathComponent("Sparkle.framework"),
                           to: contents.appendingPathComponent("Frameworks/Sparkle.framework"))
        try files.copyItem(at: products.appendingPathComponent("Louppe_Louppe.bundle"),
                           to: contents.appendingPathComponent("Resources/Louppe_Louppe.bundle"))
        // An agent app has no Dock icon and never becomes active by itself. The review flag keeps the updater off.
        let info: [String: Any] = [
            "CFBundleExecutable": "Louppe", "CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL",
            "LSUIElement": true, "LouppeReviewBuild": true,
            "CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer", "LSItemContentTypes": ["public.folder"]]],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        _ = try fixture.readyStore(count: 12)
        let output = root.appendingPathComponent("report.json"), launch = NSWorkspace.OpenConfiguration()
        launch.activates = false
        launch.addsToRecentItems = false
        launch.createsNewApplicationInstance = true
        launch.arguments = ["-AppleLanguages", "(en)"]
        launch.environment = ["LOUPPE_BACKGROUND_LAUNCH": "1", "CFFIXED_USER_HOME": home.path,
                              "LOUPPE_APP_DRIVER": "menus", "LOUPPE_APP_OUTPUT": output.path]
        // As Finder opens a folder with an app that isn't running.
        let app = try await NSWorkspace.shared.open(
            [fixture.root], withApplicationAt: contents.deletingLastPathComponent(), configuration: launch)
        let deadline = ContinuousClock.now + .seconds(60)
        while !app.isTerminated, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        guard app.isTerminated else {
            app.terminate()
            throw AppSceneDriver.Failure(description: "The app did not finish; asked \(app.processIdentifier) to quit")
        }
        if let failure = try? String(contentsOfFile: output.path + ".failure", encoding: .utf8) {
            throw AppSceneDriver.Failure(description: failure)
        }
        return try JSONDecoder().decode(AppSceneDriver.MenuReport.self, from: Data(contentsOf: output))
    }
}
