import AppKit
import Foundation
import XCTest
@testable import Louppe

@MainActor
final class ArchiveSessionIntegrationTests: XCTestCase {
    func testExpectedPinRefusesSamePathReplacementBeforeSidecarCreation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-ArchiveIdentity-\(UUID())")
        let folder = root.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = PinnedFolderIdentity(source: try .capture(at: folder))
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: folder.appendingPathComponent("test.txt"))
        let defaultsName = "Louppe-ArchiveIdentity-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                                 reviewDefaults: defaults, pinnedFolders: makePins(root.appendingPathComponent("pins")))
        store.openFolder(folder, expectedPinnedIdentity: expected)
        try await until { store.scanError != nil }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: SessionPersistence.sidecarURL(for: folder).path))
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
        XCTAssertFalse(FileManager.default.fileExists(atPath: SessionPersistence.sidecarURL(for: folder).path))
    }

    func testAutosaveHardDeadlineBypassesSustainedForegroundDemand() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-ArchiveDeadline-\(UUID())")
        let folder = root.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("disposable".utf8).write(to: folder.appendingPathComponent("test.txt"))
        let defaultsName = "Louppe-ArchiveDeadline-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                                 saveTrailingDelay: 0.005, saveMaximumDelay: 0.04,
                                 reviewDefaults: defaults, pinnedFolders: makePins(root.appendingPathComponent("pins")))
        store.openFolder(folder)
        try await ready(store)
        _ = await store.waitForPersistenceIdleForTesting()
        let demand = ForegroundWorkCoordinator.shared.beginForegroundDemand()
        defer { demand.finish() }
        store.rate(.yes, at: 0)
        let start = ContinuousClock.now
        try await until(timeout: .milliseconds(500)) { store.sessionSaveStatus == L10n.text("Saved") }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(SessionFile.self, from: Data(contentsOf: SessionPersistence.sidecarURL(for: folder)))
        XCTAssertEqual(saved.entries.first?.rating, Rating.yes.rawValue)
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
    }

    func testPinLegacyConfirmationRetainsExpectedIdentityAcrossPathReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-PinConfirm-\(UUID())")
        let folder = root.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("original".utf8).write(to: folder.appendingPathComponent("A.txt"))
        let legacy = SessionFile(version: 2, sourcePath: root.appendingPathComponent("previous").path,
                                 scannedAt: Date(timeIntervalSince1970: 1),
                                 entries: [.init(filename: "A.txt", pairedFilename: nil, rating: Rating.yes.rawValue, ratedAt: nil)])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(legacy)
        try bytes.write(to: SessionPersistence.sidecarURL(for: folder))
        let pins = makePins(root.appendingPathComponent("pins"))
        let expected = PinnedFolderIdentity(source: try .capture(at: folder))
        let pinID = await pins.pin(url: folder, expectedIdentity: expected)
        XCTAssertNotNil(pinID)
        let defaultsName = "Louppe-PinConfirm-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                                 reviewDefaults: defaults, pinnedFolders: pins)
        store.openPinnedFolder(try XCTUnwrap(pins.folders.first))
        try await until { store.canOpenMismatchedSessionAnyway }
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: folder.appendingPathComponent("A.txt"))
        try bytes.write(to: SessionPersistence.sidecarURL(for: folder))
        store.openMismatchedSessionAnyway()
        try await until { store.scanError != nil }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: SessionPersistence.sidecarURL(for: folder)), bytes)
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
        XCTAssertEqual(try Data(contentsOf: SessionPersistence.sidecarURL(for: folder)), bytes)
    }

    func testNewPhotosIntentRetiresPendingPinOpenAndSamePathRefreshUsesExactGrant() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-PinRace-\(UUID())")
        let folder = root.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("text".utf8).write(to: folder.appendingPathComponent("A.txt"))
        let events = ArchiveSourceEvents()
        let operations = SecurityScopedFolderBookmarks.Operations(resolve: { data in
            events.blockResolutionIfRequested()
            return .init(url: URL(fileURLWithPath: String(decoding: data, as: UTF8.self)), isStale: false)
        }, create: { Data($0.path.utf8) }, exists: { FileManager.default.fileExists(atPath: $0.path) },
        access: .init(start: { _ in true }, stop: { _ in }))
        let pinsRoot = root.appendingPathComponent("pins")
        let pins = PinnedFoldersStore(storageDirectory: pinsRoot,
            persistence: PinnedFoldersPersistence(storageDirectory: pinsRoot, operations: operations), observesSystemChanges: false)
        let pinID = await pins.pin(url: folder, expectedIdentity: .init(source: try .capture(at: folder)))
        XCTAssertNotNil(pinID)
        let defaultsName = "Louppe-PinRace-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                                 reviewDefaults: defaults, pinnedFolders: pins,
                                 sourceResourceAccess: .init(start: { events.started($0); return true }, stop: { _ in }))
        events.requestBlockedResolution()
        store.openPinnedFolder(try XCTUnwrap(pins.folders.first))
        try await until { events.isResolutionBlocked }
        store.presentPhotosLibrary()
        events.release.signal()
        try await until { !pins.isWorking }
        XCTAssertNil(store.sourceFolder, "older pin intent must not replace the Photos chooser")
        store.isPhotosLibraryPresented = false
        store.openFolder(folder); try await ready(store)
        let renewed = folder.appendingPathComponent("..").appendingPathComponent("media")
        XCTAssertEqual(renewed.standardizedFileURL, folder.standardizedFileURL)
        store.openFolder(renewed)
        try await until { !store.isSessionTransitioning && events.startedURLs.contains(renewed.absoluteString) }
        try await ready(store)
        XCTAssertTrue(events.startedURLs.contains(renewed.absoluteString), "same identity path must still start the supplied exact grant")
        store.beginTerminationPreparation(); _ = await store.saveSessionForTermination()
    }

    private func makePins(_ directory: URL) -> PinnedFoldersStore {
        let operations = SecurityScopedFolderBookmarks.Operations(
            resolve: { data in .init(url: URL(fileURLWithPath: String(decoding: data, as: UTF8.self)), isStale: false) },
            create: { Data($0.path.utf8) }, exists: { FileManager.default.fileExists(atPath: $0.path) },
            access: .init(start: { _ in true }, stop: { _ in }))
        return PinnedFoldersStore(storageDirectory: directory,
            persistence: PinnedFoldersPersistence(storageDirectory: directory, operations: operations), observesSystemChanges: false)
    }

    private func ready(_ store: SessionStore) async throws {
        try await until {
            if let error = store.scanError { throw NSError(domain: "ArchiveSession", code: 1, userInfo: [NSLocalizedDescriptionKey: error]) }
            if case .ready = store.phase { return true }; return false
        }
    }

    private func until(timeout: Duration = .seconds(8), _ predicate: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while try !predicate() {
            guard ContinuousClock.now < deadline else { XCTFail("Timed out"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

}

private final class ArchiveSourceEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    private var block = false
    private var blocked = false
    let release = DispatchSemaphore(value: 0)
    var startedURLs: [String] { lock.withLock { urls } }
    var isResolutionBlocked: Bool { lock.withLock { blocked } }
    func started(_ url: URL) { lock.withLock { urls.append(url.absoluteString) } }
    func requestBlockedResolution() { lock.withLock { block = true } }
    func blockResolutionIfRequested() {
        let shouldBlock = lock.withLock { if block { block = false; blocked = true; return true }; return false }
        if shouldBlock { _ = release.wait(timeout: .now() + 5) }
    }
}
