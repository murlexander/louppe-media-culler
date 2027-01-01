import AppKit
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

@MainActor
final class FolderOpeningTests: XCTestCase {
    func testOneLocalFolderOrItsFilesAreAccepted() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.txt")
        try Data("fixture".utf8).write(to: file)
        let opening = FolderOpening()
        let store = SessionStore()
        opening.store = store
        XCTAssertNil(opening.open([folder]))
        await opening.validationTask?.value
        XCTAssertNil(opening.error)
        store.cancelScan()
        XCTAssertNotNil(FolderOpening.requestError(for: []))
        XCTAssertNotNil(FolderOpening.requestError(for: [folder, folder]))
        XCTAssertNotNil(FolderOpening.requestError(for: [URL(string: "https://example.com/photos")!]))
        XCTAssertNil(opening.open([file]))
        await opening.validationTask?.value
        XCTAssertNil(opening.error, "A file opens alone: FileSelectionTests")
        store.cancelScan()
        XCTAssertNil(opening.open([folder.appendingPathComponent("missing")]))
        await opening.validationTask?.value
        XCTAssertEqual(opening.error, L10n.text("Louppe couldn’t read the folder or files. Please try again."))
    }

    func testModalPresentationRefusesFolderReplacement() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionStore()
        let opening = FolderOpening()
        opening.store = store
        store.isFilterPresented = true
        XCTAssertNotNil(opening.open([folder]))
        XCTAssertNil(store.sourceFolder)
        XCTAssertNotNil(opening.error)
        store.isFilterPresented = false
        XCTAssertNil(opening.open([folder]))
        await opening.validationTask?.value
        XCTAssertEqual(store.sourceFolder, folder)
        XCTAssertNil(opening.error)
        store.cancelScan()
    }

    func testActiveTransitionRefusesFolderReplacement() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionStore()
        let opening = FolderOpening()
        opening.store = store
        store.beginTerminationPreparation()
        defer { store.cancelTerminationPreparation() }
        XCTAssertNotNil(opening.open([folder]))
        XCTAssertNil(store.sourceFolder)
    }

    func testFolderReplacementPersistsDecisionsBeforeOpeningNewFolder() async throws {
        let firstFolder = try makeFolder()
        let secondFolder = try makeFolder()
        defer {
            try? FileManager.default.removeItem(at: firstFolder)
            try? FileManager.default.removeItem(at: secondFolder)
        }
        try Data("First disposable document".utf8)
            .write(to: firstFolder.appendingPathComponent("first.txt"))
        try Data("Second disposable document".utf8)
            .write(to: secondFolder.appendingPathComponent("second.txt"))
        let store = SessionStore()
        let opening = FolderOpening()
        opening.store = store
        XCTAssertNil(opening.open([firstFolder]))
        await opening.validationTask?.value
        try await waitUntilReady(store)
        store.rate(.yes)
        XCTAssertNil(opening.open([secondFolder]))
        await opening.validationTask?.value
        for _ in 0..<500 where store.sourceFolder != secondFolder || store.isFileOperationRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitUntilReady(store)
        XCTAssertEqual(store.sourceFolder, secondFolder)
        XCTAssertNil(opening.open([firstFolder]))
        await opening.validationTask?.value
        for _ in 0..<500 where store.sourceFolder != firstFolder || store.isFileOperationRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitUntilReady(store)
        XCTAssertEqual(store.sourceFolder, firstFolder)
        XCTAssertEqual(store.items.first?.rating, .yes)
    }

    func testSlowValidationRunsOffMainAndRetainsAccessUntilWorkerExit() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let entered = expectation(description: "Directory read entered")
        let stopped = expectation(description: "Scope released")
        let release = DispatchSemaphore(value: 0)
        let scope = DispatchSemaphore(value: 0)
        let store = SessionStore()
        let opening = FolderOpening(readDirectory: { url in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(scope.wait(timeout: .now()), .success)
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        }, resourceAccess: .init(start: { _ in
            XCTAssertFalse(Thread.isMainThread)
            scope.signal()
            return true
        }, stop: { _ in stopped.fulfill() }))
        opening.store = store
        XCTAssertNil(opening.open([folder]))
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertNil(store.sourceFolder)
        XCTAssertNil(opening.error)
        // The main actor remains available while the worker is blocked.
        let staleTask = opening.validationTask
        XCTAssertNotNil(opening.open([]))
        release.signal()
        await staleTask?.value
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertNil(store.sourceFolder)
        XCTAssertEqual(opening.error, L10n.text("Open one folder at a time."))
    }

    func testNewerRequestRetiresSlowValidation() async throws {
        let first = try makeFolder()
        let second = try makeFolder()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let entered = expectation(description: "First validation entered")
        let release = DispatchSemaphore(value: 0)
        let opening = FolderOpening(readDirectory: { url in
            if url == first {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            }
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        })
        let store = SessionStore()
        opening.store = store
        opening.open([first])
        let staleTask = opening.validationTask
        await fulfillment(of: [entered], timeout: 5)
        let provider = NSItemProvider(item: second as NSURL, typeIdentifier: UTType.fileURL.identifier)
        XCTAssertTrue(opening.openDroppedFolder([provider]))
        for _ in 0..<500 where store.sourceFolder != second {
            try await Task.sleep(for: .milliseconds(10))
        }
        await opening.validationTask?.value
        XCTAssertEqual(store.sourceFolder, second)
        release.signal()
        await staleTask?.value
        XCTAssertEqual(store.sourceFolder, second)
        XCTAssertNil(opening.error)
        store.cancelScan()
    }

    func testNewerMenuOpenRetiresSlowExternalValidation() async throws {
        let first = try makeFolder()
        let second = try makeFolder()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let entered = expectation(description: "External validation entered")
        let release = DispatchSemaphore(value: 0)
        let opening = FolderOpening(readDirectory: { url in
            entered.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        })
        let store = SessionStore()
        opening.store = store
        opening.open([first])
        await fulfillment(of: [entered], timeout: 5)
        store.openFolder(second)
        release.signal()
        await opening.validationTask?.value
        XCTAssertEqual(store.sourceFolder, second)
        XCTAssertNil(opening.error)
        store.cancelScan()
    }

    func testGatesAreRecheckedAfterValidation() async throws {
        for operation in [false, true] {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let entered = expectation(description: "Validation entered")
            let release = DispatchSemaphore(value: 0)
            let opening = FolderOpening(readDirectory: { url in
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            })
            let store = SessionStore()
            opening.store = store
            opening.open([folder])
            await fulfillment(of: [entered], timeout: 5)
            if operation { store.beginTerminationPreparation() }
            else { store.isFilterPresented = true }
            release.signal()
            await opening.validationTask?.value
            XCTAssertNil(store.sourceFolder)
            XCTAssertEqual(opening.error, operation
                ? L10n.text("Wait for Louppe to finish its current operation, then try again.")
                : L10n.text("Close the current dialog or popover, then open the folder."))
            store.cancelTerminationPreparation()
            store.isFilterPresented = false
        }
    }

    private func waitUntilReady(_ store: SessionStore) async throws {
        for _ in 0..<500 {
            if case .ready = store.phase { return }
            if let error = store.scanError { XCTFail(error); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Disposable folder scan did not finish")
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeFolderOpening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testNewerPinRetiresPendingExternalValidation() async throws {
        try await checkRequestOrder(externalFirst: true)
    }

    func testNewerExternalValidationRetiresPendingPin() async throws {
        try await checkRequestOrder(externalFirst: false)
    }

    func testRecoveryDeferredOpenYieldsToNewerExternalRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeOpenOrder-\(UUID())")
        let older = root.appendingPathComponent("Older")
        let newer = root.appendingPathComponent("Newer")
        for folder in [older, newer] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("Disposable review document".utf8).write(to: folder.appendingPathComponent("Photo.txt"))
        }
        defer { try? FileManager.default.removeItem(at: root) }
        // A finalized, inconsistent journal makes the store recover at launch.
        let journals = root.appendingPathComponent("Journals")
        let source = root.appendingPathComponent("SOURCE.JPG")
        try Data("photo".utf8).write(to: source)
        let writer = try FileOperationJournal.start(
            kind: .exportMove,
            seeds: [.init(itemID: "SOURCE.JPG", source: source, destination: root.appendingPathComponent("EXPORTED.JPG"))],
            directory: journals)
        XCTAssertTrue(FileOperationJournal.finalize(writer, operationIsConsistent: false))
        let suite = "LouppeOpenOrder-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let newerRead = DelayedFolderRead(entered: expectation(description: "Newer validation entered"))
        defer { newerRead.release.signal() }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                                 operationJournalDirectory: journals,
                                 automaticallyRecoversInterruptedOperations: true,
                                 reviewDefaults: defaults)
        XCTAssertTrue(store.isRecoveringInterruptedOperations)
        let opening = FolderOpening(readDirectory: { url in
            newerRead.read()
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        })
        opening.store = store
        // Recovery parks the older choice (a recent folder) in its deferred slot;
        // the newer external request is still validating when recovery ends.
        store.openFolder(older)
        XCTAssertNil(store.sourceFolder)
        newerRead.arm()
        opening.open([newer])
        await fulfillment(of: [newerRead.entered], timeout: 5)
        try await wait { !store.isRecoveringInterruptedOperations }
        XCTAssertNil(store.sourceFolder, "Recovery must not open the older deferred folder over the newer request")
        newerRead.release.signal()
        await opening.validationTask?.value
        try await wait { if case .ready = store.phase { return true }; return false }
        XCTAssertEqual(store.sourceFolder?.path, newer.path)
        XCTAssertNil(opening.error)
        store.closeSession()
        try await wait { store.sourceFolder == nil }
        let persistenceIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(persistenceIdle)
    }

    private func checkRequestOrder(externalFirst: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeOpenOrder-\(UUID())")
        let external = root.appendingPathComponent("External")
        let pinned = root.appendingPathComponent("Pinned")
        for folder in [external, pinned] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("Disposable review document".utf8).write(to: folder.appendingPathComponent("Photo.txt"))
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let externalRead = DelayedFolderRead(entered: expectation(description: "External validation entered"))
        let pinRead = DelayedFolderRead(entered: expectation(description: "Pin resolution entered"))
        defer { externalRead.release.signal(); pinRead.release.signal() }
        let pinPersistence = PinnedFoldersPersistence(storageDirectory: root.appendingPathComponent("Pins"), operations: .init(
            resolve: { data in
                pinRead.read()
                return .init(url: try XCTUnwrap(URL(string: String(decoding: data, as: UTF8.self))), isStale: false)
            }, create: { Data($0.absoluteString.utf8) },
            exists: { FileManager.default.fileExists(atPath: $0.path) },
            access: .init(start: { _ in true }, stop: { _ in })))
        let pins = PinnedFoldersStore(storageDirectory: root.appendingPathComponent("Pins"),
                                     persistence: pinPersistence, observesSystemChanges: false)
        _ = await pins.pinSelectedFolder(url: pinned)
        let pin = try XCTUnwrap(pins.folders.first)
        let suite = "LouppeOpenOrder-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                                 operationJournalDirectory: root.appendingPathComponent("Journals"),
                                 reviewDefaults: defaults, pinnedFolders: pins)
        let opening = FolderOpening(readDirectory: { url in
            externalRead.read()
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        })
        opening.store = store
        externalRead.arm()
        pinRead.arm()
        if externalFirst {
            opening.open([external])
            await fulfillment(of: [externalRead.entered], timeout: 5)
            store.openPinnedFolder(pin)
            await fulfillment(of: [pinRead.entered], timeout: 5)
            externalRead.release.signal()
            await opening.validationTask?.value
            XCTAssertNil(store.sourceFolder, "The older external request must not retire the newer pin")
            pinRead.release.signal()
        } else {
            store.openPinnedFolder(pin)
            await fulfillment(of: [pinRead.entered], timeout: 5)
            opening.open([external])
            await fulfillment(of: [externalRead.entered], timeout: 5)
            pinRead.release.signal()
            try await wait { !pins.isWorking }
            // Allow the pin owner's continuation to consume its completed request.
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertNil(store.sourceFolder, "The older pin must not retire the newer external request")
            externalRead.release.signal()
            await opening.validationTask?.value
        }
        try await wait { if case .ready = store.phase { return true }; return false }
        XCTAssertEqual(store.sourceFolder?.path, (externalFirst ? pinned : external).path)
        XCTAssertNil(opening.error)
        XCTAssertFalse(pins.isWorking)
        store.closeSession()
        try await wait { store.sourceFolder == nil }
        let persistenceIdle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(persistenceIdle)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Folder request did not settle")
    }
}

private final class DelayedFolderRead: @unchecked Sendable {
    let entered: XCTestExpectation
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var armed = false

    init(entered: XCTestExpectation) { self.entered = entered }
    func arm() { lock.withLock { armed = true } }
    func read() {
        let shouldWait = lock.withLock { let value = armed; armed = false; return value }
        guard shouldWait else { return }
        XCTAssertFalse(Thread.isMainThread)
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
    }
}
