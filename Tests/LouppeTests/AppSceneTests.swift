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
        try assertChecked("View > Clipping Overlay", in: ["overlay on", "overlay by key"])
        XCTAssertEqual(try item("File > Clean Up > Trash 3 Selected…", "selected").isEnabled, true)
        XCTAssertNil(situations["gallery again"]?.items["File > Clean Up > Trash 3 Selected…"])
        XCTAssertTrue(try item("File > Open Folder…", "gallery").shortcut.hasSuffix(" o"))

        // Opening the menu bar builds the menus again. They must be right before that too.
        for situation in report.situations {
            XCTAssertEqual(Set(situation.closed.keys), Set(situation.items.keys), situation.name)
            for (path, open) in situation.items {
                guard let closed = situation.closed[path] else { continue }
                XCTAssertEqual(closed.isEnabled, open.isEnabled, "\(path), \(situation.name), before the menu bar opens")
                XCTAssertEqual(closed.isChecked, open.isChecked, "\(path), \(situation.name), before the menu bar opens")
                // MenuShortcutColumns adds its hints only while a menu is open.
                if closed.shortcut != open.shortcut { XCTAssertEqual(closed.shortcut, "0 ", "\(path), \(situation.name)") }
            }
        }

        // A session change moves, adds or drops no item. Clean Up names what is selected.
        func fixed(_ order: [String]) -> [String] {
            order.filter { !$0.hasPrefix("File > Clean Up > ") }.map { $0 == "View > Show Sidebar" ? "View > Hide Sidebar" : $0 }
        }
        let first = try XCTUnwrap(report.situations.first)
        for situation in report.situations { XCTAssertEqual(fixed(situation.order), fixed(first.order), situation.name) }
        let session = ["Command Palette…", "Rescan Folder", "Close Folder", "Check Saved Decisions…", "Add to Album…",
                       "Organize Source Folder…", "Rename Files…", "Export…", "Share…", "Open With", "Clean Up"].map { "File > " + $0 }
        XCTAssertEqual(first.order.filter(session.contains), session)
        // Even after other menus have opened, the View menu keeps its hints.
        for situation in ["grid", "selected"] {
            XCTAssertTrue(try item("View > Zoom In", situation).shortcut.hasSuffix("⌘+"), situation)
        }
        XCTAssertEqual(try XCTUnwrap(situations["five steps"]).menuUpdates, first.menuUpdates + 1,
                       "Five steps change no menu item; opening the menu bar builds the menus once")

        let updates = report.situations.map(\.sceneUpdates)
        XCTAssertEqual(updates.last, updates.first, "The session changes, the app's scene does not: \(updates)")
        XCTAssertTrue(report.situations.allSatisfy { $0.windows.count == 1 })
    }

    private func menuReport() async throws -> AppSceneDriver.MenuReport {
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent(), files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("LouppeAppScene-\(UUID().uuidString)")
        let identifier = "com.alexandermarkin.louppe.scene-test"
        var app: NSRunningApplication?
        // Never under a running app: it may still be saving.
        func hasEnded() -> Bool { app?.isTerminated != false }
        defer {
            if hasEnded() {
                try? files.removeItem(at: root)
                UserDefaults.standard.removePersistentDomain(forName: identifier)
            }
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
        defer { if hasEnded() { fixture.remove() } }
        _ = try fixture.readyStore(count: 12)
        let output = root.appendingPathComponent("report.json"), launch = NSWorkspace.OpenConfiguration()
        launch.activates = false
        launch.addsToRecentItems = false
        launch.createsNewApplicationInstance = true
        launch.arguments = ["-AppleLanguages", "(en)"]
        launch.environment = ["LOUPPE_BACKGROUND_LAUNCH": "1", "CFFIXED_USER_HOME": home.path,
                              "LOUPPE_APP_DRIVER": "menus", "LOUPPE_APP_OUTPUT": output.path]
        // As Finder opens a folder with an app that isn't running.
        let watch = WindowWatch()
        defer { watch.stop() }
        let running = try await NSWorkspace.shared.open(
            [fixture.root], withApplicationAt: contents.deletingLastPathComponent(), configuration: launch)
        app = running
        func waitForEnd(_ limit: Duration) async {
            let deadline = ContinuousClock.now + limit
            while !running.isTerminated, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        }
        await waitForEnd(.seconds(60))
        if !running.isTerminated {
            running.terminate()
            await waitForEnd(.seconds(60))
            throw AppSceneDriver.Failure(description: running.isTerminated
                ? "The app did not finish in a minute and quit when asked"
                : "The app \(running.processIdentifier) is still running. Quit it, then remove \(root.path) and \(fixture.root.path)")
        }
        let windows = watch.stop()[running.processIdentifier]
        XCTAssertGreaterThan(windows?.samples ?? 0, 100, "The watch must have seen the app's windows")
        XCTAssertEqual(windows?.shown, [], "No window of the driven app may be visible or on a display, not even for a moment")
        if let failure = try? String(contentsOfFile: output.path + ".failure", encoding: .utf8) {
            throw AppSceneDriver.Failure(description: failure)
        }
        return try JSONDecoder().decode(AppSceneDriver.MenuReport.self, from: Data(contentsOf: output))
    }
}

/// Asks the window server for the ordered-in windows of every Louppe, from
/// before the app starts, about every two milliseconds.
private final class WindowWatch: @unchecked Sendable {
    struct Windows { var samples = 0; var shown: [String] = [] }
    private let lock = NSLock()
    private var isStopped = false
    private var found: [pid_t: Windows] = [:]

    init() {
        let displays = NSScreen.screens.map { CGDisplayBounds($0.deviceDescription[.init("NSScreenNumber")] as! CGDirectDisplayID) }
        Thread.detachNewThread { [self] in
            while !lock.withLock({ isStopped }) {
                let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
                for window in windows {
                    guard (window[kCGWindowOwnerName as String] as? String)?.contains("Louppe") == true,
                          let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                          let bounds = CGRect(dictionaryRepresentation: window[kCGWindowBounds as String] as! CFDictionary) else { continue }
                    let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
                    let isShown = alpha > 0 || displays.contains { $0.intersects(bounds) }
                    lock.withLock {
                        found[pid, default: Windows()].samples += 1
                        if isShown { found[pid]!.shown.append("\(bounds) alpha \(alpha)") }
                    }
                }
                usleep(2_000)
            }
        }
    }

    @discardableResult
    func stop() -> [pid_t: Windows] {
        lock.withLock { isStopped = true; return found }
    }
}
