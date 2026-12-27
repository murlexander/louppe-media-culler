import Foundation
import SwiftUI
import XCTest
@testable import Louppe

final class BackgroundLaunchRecentsTests: XCTestCase {
    private struct Entry: Codable, Equatable {
        let path: String
        let bookmark: Data?
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "LouppeBackgroundLaunchTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private var operations: SecurityScopedFolderBookmarks.Operations {
        .init(
            resolve: { _ in .init(url: URL(fileURLWithPath: "/disposable/refreshed"), isStale: true) },
            create: { _ in Data("new-bookmark".utf8) },
            exists: { _ in true },
            access: .init(start: { _ in false }, stop: { _ in })
        )
    }

    func testOnlyExactBackgroundFlagEnablesSuppression() {
        XCTAssertTrue(LouppeLaunchEnvironment.isBackgroundLaunch(in: ["LOUPPE_BACKGROUND_LAUNCH": "1"]))
        for environment in [[:], ["LOUPPE_BACKGROUND_LAUNCH": "0"], ["LOUPPE_BACKGROUND_LAUNCH": "true"]] {
            XCTAssertFalse(LouppeLaunchEnvironment.isBackgroundLaunch(in: environment))
        }
    }

    func testBackgroundSavePreservesExistingRecentsAndBookmarks() throws {
        let defaults = isolatedDefaults()
        let original = try JSONEncoder().encode([Entry(path: "/user/photos", bookmark: Data("original".utf8))])
        defaults.set(original, forKey: "recentFolderBookmarks")
        defaults.set(["/user/photos"], forKey: "recentFolders")
        SecurityScopedFolderBookmarks.open(
            URL(fileURLWithPath: "/private/tmp/smoke"), in: defaults,
            operations: operations, environment: ["LOUPPE_BACKGROUND_LAUNCH": "1"]
        )
        XCTAssertEqual(defaults.data(forKey: "recentFolderBookmarks"), original)
        XCTAssertEqual(defaults.stringArray(forKey: "recentFolders"), ["/user/photos"])
    }

    func testBackgroundSaveDoesNotCreateRecents() {
        let defaults = isolatedDefaults()
        SecurityScopedFolderBookmarks.open(
            URL(fileURLWithPath: "/private/tmp/smoke"), in: defaults,
            operations: operations, environment: ["LOUPPE_BACKGROUND_LAUNCH": "1"]
        )
        XCTAssertNil(defaults.object(forKey: "recentFolderBookmarks"))
        XCTAssertNil(defaults.object(forKey: "recentFolders"))
    }

    func testBackgroundLoadDoesNotPersistRefreshedBookmarksOrPaths() throws {
        let defaults = isolatedDefaults()
        let original = try JSONEncoder().encode([Entry(path: "/user/photos", bookmark: Data("original".utf8))])
        defaults.set(original, forKey: "recentFolderBookmarks")
        defaults.set(["/user/photos"], forKey: "recentFolders")
        let folders = SecurityScopedFolderBookmarks.load(
            from: defaults, operations: operations,
            environment: ["LOUPPE_BACKGROUND_LAUNCH": "1"]
        )
        XCTAssertEqual(folders.map(\.path), ["/disposable/refreshed"])
        XCTAssertEqual(defaults.data(forKey: "recentFolderBookmarks"), original)
        XCTAssertEqual(defaults.stringArray(forKey: "recentFolders"), ["/user/photos"])
    }

    func testNormalLaunchStillPersistsRecents() throws {
        let defaults = isolatedDefaults()
        SecurityScopedFolderBookmarks.open(
            URL(fileURLWithPath: "/user/photos"), in: defaults,
            operations: operations, environment: [:]
        )
        let entries = try JSONDecoder().decode([Entry].self, from: XCTUnwrap(defaults.data(forKey: "recentFolderBookmarks")))
        XCTAssertEqual(entries, [Entry(path: "/user/photos", bookmark: Data("new-bookmark".utf8))])
        XCTAssertEqual(defaults.stringArray(forKey: "recentFolders"), ["/user/photos"])
    }

    // MARK: A slow resolver at launch

    /// Holds every bookmark read until it opens.
    private final class Gate: @unchecked Sendable {
        private let condition = NSCondition()
        private var isOpen: Bool
        init(isOpen: Bool) { self.isOpen = isOpen }
        /// No bookmark can be made for an ejected drive.
        var isEjected = false
        /// Holds only this folder, or all of them.
        var slowPath: String?
        /// Folders on a drive that isn't connected.
        var missing: Set<String> = []
        private var held = 0
        /// Bookmark reads that wait here.
        var heldCount: Int { condition.withLock { held } }
        func open() { condition.withLock { isOpen = true; condition.broadcast() } }
        func wait(for path: String) {
            if let slowPath, slowPath != path { return }
            wait()
        }
        func wait() {
            condition.withLock {
                held += 1
                while !isOpen { condition.wait() }
                held -= 1
            }
        }
    }

    @MainActor
    private struct Launch {
        let store: SessionStore
        let defaults: UserDefaults
        let gate: Gate

        func saved() throws -> [Entry] {
            try JSONDecoder().decode([Entry].self, from: XCTUnwrap(defaults.data(forKey: "recentFolderBookmarks")))
        }

        func answer(expecting count: Int) async throws {
            gate.open()
            let deadline = ContinuousClock.now + .seconds(10)
            while store.recentFolders.count != count || store.pendingRecentCount > 0, .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// `/user/old` has moved to `/user/new` and its bookmark is stale; `/user/gone` doesn't resolve.
    @MainActor
    private func launch(_ paths: [String] = ["/user/a", "/user/b"], slow: Bool, slowPath: String? = nil, missing: Set<String> = [],
                        defaults given: UserDefaults? = nil) throws -> Launch {
        let defaults = given ?? isolatedDefaults(), gate = Gate(isOpen: !slow)
        gate.slowPath = slowPath
        gate.missing = missing
        addTeardownBlock { gate.open() }
        if given == nil {
            defaults.set(try JSONEncoder().encode(paths.map { Entry(path: $0, bookmark: Data($0.utf8)) }), forKey: "recentFolderBookmarks")
            defaults.set(paths, forKey: "recentFolders")
        }
        let pins = FileManager.default.temporaryDirectory.appendingPathComponent("RecentsPins-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: pins) }
        let store = SessionStore(reviewDefaults: defaults, usageCountsSender: nil,
                                 recentFolderOperations: .init(
            resolve: { data in
                let path = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "made:", with: "")
                let isMissing = gate.missing.contains(path)
                gate.wait(for: path)
                if path == "/user/gone" || isMissing { throw CocoaError(.fileNoSuchFile) }
                return .init(url: URL(fileURLWithPath: path == "/user/old" ? "/user/new" : path), isStale: path == "/user/old")
            },
            create: {
                if gate.isEjected { throw CocoaError(.fileNoSuchFile) }
                return Data("made:\($0.standardizedFileURL.path)".utf8)
            },
            exists: { _ in true },
            access: .init(start: { _ in false }, stop: { _ in })
        ), pinnedFolders: PinnedFoldersStore(storageDirectory: pins, observesSystemChanges: false))
        addTeardownBlock { @MainActor in store.closeSession() }
        return Launch(store: store, defaults: defaults, gate: gate)
    }

    private func folders(_ count: Int) throws -> [URL] {
        try (0..<count).map { index in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("SlowRecents-\(UUID())/\(index)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            return url
        }
    }

    /// The same launch and openings with a slow and an instant resolver, which stores what earlier versions did.
    @MainActor
    private func assertSlowMatchesInstant(_ paths: [String], opening opened: [URL], line: UInt = #line) async throws {
        let slow = try launch(paths, slow: true), instant = try launch(paths, slow: false)
        XCTAssertEqual(slow.store.recentFolders, [], line: line)
        for url in opened { slow.store.openFolder(url); instant.store.openFolder(url) }
        try await slow.answer(expecting: instant.store.recentFolders.count)
        XCTAssertEqual(slow.store.recentFolders.map(\.path), instant.store.recentFolders.map(\.path), line: line)
        XCTAssertEqual(try slow.saved(), try instant.saved(), line: line)
        XCTAssertEqual(slow.defaults.stringArray(forKey: "recentFolders"), instant.defaults.stringArray(forKey: "recentFolders"), line: line)
    }

    @MainActor
    func testRecentsAreReadyBeforeTheFirstWindow() throws {
        let launch = try launch(slow: false)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a", "/user/b"])
        XCTAssertEqual(launch.store.pendingRecentCount, 0)
    }

    @MainActor
    func testASlowRecentFolderDoesNotHoldLaunchAndKeepsItsPlace() async throws {
        let launch = try launch(slow: true)
        XCTAssertEqual(launch.store.recentFolders, [])
        XCTAssertEqual(launch.store.pendingRecentCount, 2)
        try launch.store.openFolder(folders(1)[0])
        XCTAssertEqual(launch.store.pendingRecentCount, 2)
        try await launch.answer(expecting: 3)
        XCTAssertEqual(launch.store.pendingRecentCount, 0)
    }

    @MainActor
    func testOneSlowRecentFolderDoesNotHideTheOthers() async throws {
        let launch = try launch(["/user/a", "/user/slow", "/user/b"], slow: true, slowPath: "/user/slow")
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a", "/user/b"])
        XCTAssertEqual(launch.store.pendingRecentCount, 1)
        try await launch.answer(expecting: 3)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a", "/user/slow", "/user/b"])
    }

    /// Two of these are on a drive that isn't connected; one was deleted for good.
    @MainActor
    func testRecentsOnADisconnectedDriveSurviveAnOpeningAndComeBackWithTheDrive() async throws {
        let paths = ["/user/card", "/user/a", "/user/gone", "/user/card/two"]
        let launch = try launch(paths, slow: false, missing: ["/user/card", "/user/card/two"])
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a"])
        let opened = try folders(1)[0], path = opened.standardizedFileURL.path
        launch.store.openFolder(opened)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), [path, "/user/a"])
        let saved = try launch.saved()
        XCTAssertEqual(saved.map(\.path), [path] + paths)
        XCTAssertEqual(saved[1].bookmark, Data("/user/card".utf8), "the grant is what makes it open again")

        launch.store.pinnedFolders.noteVolumeEventForTesting(.unmounted(volumeURL: nil))
        await launch.store.waitForRecents()
        XCTAssertEqual(launch.store.recentFolders.count, 2)
        launch.gate.missing = []
        launch.store.pinnedFolders.noteVolumeEventForTesting(.mounted(volumeURL: nil))
        try await launch.answer(expecting: 4)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), [path, "/user/card", "/user/a", "/user/card/two"])
    }

    /// The drive arrives after the lookup missed it but before the lookup ends.
    @MainActor
    func testADriveThatArrivesDuringAFailingLookupIsLookedForAgain() async throws {
        let launch = try launch(["/user/a", "/user/card"], slow: true, slowPath: "/user/card", missing: ["/user/card"])
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a"])
        let deadline = ContinuousClock.now + .seconds(10)
        while launch.gate.heldCount == 0, .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        launch.gate.missing = []
        launch.store.pinnedFolders.noteVolumeEventForTesting(.mounted(volumeURL: nil))
        try await launch.answer(expecting: 2)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/a", "/user/card"])
    }

    @MainActor
    func testRecentsOnAnEjectedDriveHideAndComeBackWithIt() async throws {
        let paths = ["/user/card/one", "/user/cardigan", "/user/card", "/user/a"]
        let launch = try launch(paths, slow: false)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), paths)
        let drive = URL(fileURLWithPath: "/user/card", isDirectory: true)
        launch.store.pinnedFolders.noteVolumeEventForTesting(.unmounted(volumeURL: drive))
        XCTAssertEqual(launch.store.recentFolders.map(\.path), ["/user/cardigan", "/user/a"])
        XCTAssertEqual(try launch.saved().map(\.path), paths)
        launch.store.pinnedFolders.noteVolumeEventForTesting(.mounted(volumeURL: drive))
        try await launch.answer(expecting: 4)
        XCTAssertEqual(launch.store.recentFolders.map(\.path), paths)
    }

    /// A deleted folder keeps a place in the stored list only until newer ones fill it.
    @MainActor
    func testFoldersThatNeverComeBackLeaveTheStoredList() throws {
        let launch = try launch(["/user/a", "/user/gone"], slow: false)
        let opened = try folders(7)
        for url in opened { launch.store.openFolder(url) }
        XCTAssertEqual(try launch.saved().map(\.path), opened.reversed().map(\.standardizedFileURL.path) + ["/user/a"])
        XCTAssertEqual(launch.store.recentFolders.count, 8)
    }

    /// Files picked in Finder may need the grant a recent folder still slow to resolve holds.
    @MainActor
    func testAFileSelectionWaitsForTheRecentFolderThatGrantsIt() async throws {
        let folder = try folders(1)[0].standardizedFileURL, file = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)
        let launch = try launch([folder.path], slow: true)
        var asked = 0
        let opening = FolderOpening(canListFolder: { _ in false }, chooseFolder: { _, _ in asked += 1; return nil })
        opening.store = launch.store
        opening.open([file])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(launch.store.sourceFolder)
        // A server that never answers must not keep the files from opening.
        await launch.store.waitForRecents(upTo: .milliseconds(50))
        XCTAssertEqual(launch.store.pendingRecentCount, 1)
        try await launch.answer(expecting: 1)
        await opening.validationTask?.value
        XCTAssertEqual(asked, 0, "asked for a folder Louppe already has")
        XCTAssertEqual(launch.store.sourceFolder?.standardizedFileURL.path, folder.path)
    }

    /// Quit, a crash and a resolver that never answers all leave what is stored at this point.
    @MainActor
    func testFoldersOpenedDuringTheWaitAreStoredAtOnce() async throws {
        let opened = try folders(2), slow = try launch(slow: true), instant = try launch(slow: false)
        for url in opened { slow.store.openFolder(url); instant.store.openFolder(url) }
        let paths = opened.reversed().map(\.standardizedFileURL.path) + ["/user/a", "/user/b"]
        XCTAssertEqual(try slow.saved().map(\.path), paths)
        XCTAssertEqual(try instant.saved().map(\.path), paths)
        XCTAssertEqual(try slow.saved().prefix(2), try instant.saved().prefix(2))
        XCTAssertEqual(slow.defaults.stringArray(forKey: "recentFolders"), paths)
        slow.store.beginTerminationPreparation()
        _ = await slow.store.saveSessionForTermination()
        XCTAssertEqual(try slow.saved().map(\.path), paths, "Quit during the wait")
        let next = try launch(slow: false, defaults: slow.defaults)
        XCTAssertEqual(next.store.recentFolders.map(\.path), paths, "the next launch")
    }

    /// Shoot was renamed and a new Shoot took its place; the stored bookmark follows the old one.
    @MainActor
    func testANewFolderUnderAnOldNameKeepsTheRenamedOne() throws {
        let shoot = try folders(1)[0], path = shoot.standardizedFileURL.path, defaults = isolatedDefaults()
        defaults.set(try JSONEncoder().encode([
            Entry(path: path, bookmark: Data("/user/Shoot-old".utf8)), Entry(path: "/user/a", bookmark: Data("/user/a".utf8)),
        ]), forKey: "recentFolderBookmarks")
        let slow = try launch(slow: true, defaults: defaults)
        slow.store.openFolder(shoot)
        slow.store.openFolder(shoot)
        XCTAssertEqual(try slow.saved().count, 3, "opening it twice stores it once")
        let next = try launch(slow: false, defaults: defaults)
        XCTAssertEqual(next.store.recentFolders.map(\.path), [path, "/user/Shoot-old", "/user/a"], "the launch after Quit")
    }

    /// The parent's bookmark is what lets a subfolder reach the parent's session.
    @MainActor
    func testAFolderOpenedDuringTheWaitGrantsItsSubfolders() throws {
        let parent = try folders(1)[0], slow = try launch(slow: true), instant = try launch(slow: false)
        for launch in [slow, instant] { launch.store.openFolder(parent) }
        let grants = SecurityScopedFolderBookmarks.nestedSessionGrants(from: slow.defaults)
        XCTAssertEqual(grants.map(\.path), [parent.standardizedFileURL.path, "/user/a", "/user/b"])
        XCTAssertEqual(grants.first, SecurityScopedFolderBookmarks.nestedSessionGrants(from: instant.defaults).first)
    }

    /// The late refresh must not overwrite the only bookmark of a folder that has gone since.
    @MainActor
    func testAFolderEjectedDuringTheWaitKeepsItsBookmark() async throws {
        let opened = try folders(1)[0], slow = try launch(["/user/a", "/user/old"], slow: true)
        slow.store.openFolder(opened)
        slow.gate.isEjected = true
        try await slow.answer(expecting: 3)
        let path = opened.standardizedFileURL.path
        XCTAssertEqual(try slow.saved(), [
            Entry(path: path, bookmark: Data("made:\(path)".utf8)),
            Entry(path: "/user/a", bookmark: Data("/user/a".utf8)),
            Entry(path: "/user/new", bookmark: Data("/user/old".utf8))])
    }

    @MainActor
    func testALateListEndsWhereAnInstantOneDoes() async throws {
        let opened = try folders(2)
        try await assertSlowMatchesInstant(["/user/a", "/user/b"], opening: [opened[0]])
        try await assertSlowMatchesInstant(["/user/a", "/user/b"], opening: opened)
        try await assertSlowMatchesInstant(["/user/a", opened[0].path, "/user/b"], opening: [opened[0]])
        // A bookmark refreshed after the folder was opened.
        try await assertSlowMatchesInstant(["/user/a", "/user/old"], opening: [])
        try await assertSlowMatchesInstant(["/user/a", "/user/old"], opening: opened)
        // A full list, with and without a folder that no longer resolves.
        let seven = (0..<7).map { "/user/\($0)" }
        try await assertSlowMatchesInstant(seven + ["/user/a"], opening: opened)
        try await assertSlowMatchesInstant(["/user/gone"] + seven, opening: [opened[0]])
    }

    /// The drive buttons must not move under the pointer when the list arrives.
    @MainActor
    func testALateListDoesNotMoveTheDrivesOnWelcome() async throws {
        let launch = try launch(["/user/a", "/user/b", "/user/c"], slow: true)
        let mounted = (0..<2).map { index in
            ConnectedDrive(id: .init(volumeUUID: "late-\(index)", mediaUUID: nil, bsdName: "late\(index)",
                                     mountURL: URL(fileURLWithPath: "/tmp/LateDrive-\(index)")),
                           name: "Drive \(index)", availableBytes: 1_000_000, totalBytes: 2_000_000, isRemovable: true)
        }
        let drives = ConnectedDrivesStore { mounted }
        defer { drives.stop() }
        var measured = CGSize.zero
        let host = NSHostingView(rootView: WelcomeView(
            store: launch.store, availableScreenWidth: 900, connectedDrives: drives, onContentSizeChange: { measured = $0 }))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 644, height: 600))
        defer { window.contentView = nil; window.close() }
        for _ in 0..<100 where drives.drives.count != mounted.count { try await Task.sleep(for: .milliseconds(10)) }
        // The columns meet at 32 + 280 points from the left; the drives are everything after them.
        func snapshot(_ name: String) async throws -> (size: CGSize, recents: Data, drives: Data) {
            try await SelectionInteractionFixture.settle(host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try XCTUnwrap(bitmap.cgImage), split = image.width * 312 / 644
            func pixels(_ x: Range<Int>) throws -> Data {
                let part = try XCTUnwrap(image.cropping(to: CGRect(x: x.lowerBound, y: 0, width: x.count, height: image.height)))
                return try XCTUnwrap(NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:]))
            }
            return try (measured, pixels(0..<split), pixels(split..<image.width))
        }
        let waiting = try await snapshot("waiting")
        try await launch.answer(expecting: 3)
        let arrived = try await snapshot("arrived")
        XCTAssertEqual(waiting.size, arrived.size)
        XCTAssertNotEqual(waiting.recents, arrived.recents, "the list did not appear")
        XCTAssertEqual(waiting.drives, arrived.drives)
    }
}
