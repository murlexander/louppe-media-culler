import Foundation
import XCTest
@testable import Louppe

/// Only disposable /private/tmp folders; bookmarks are injectable capabilities,
/// while identities, renames, replacement and persistence use real filesystem I/O.
@MainActor
final class PinnedFolderPersistenceTests: XCTestCase {
    func testSelectedFolderPinsWithoutSessionAndPersistsWithoutSourceWrites() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let originalNames = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted()
        let originalBytes = try originalNames.map { try Data(contentsOf: fixture.folder.appendingPathComponent($0)) }
        let store = PinnedFoldersStore(storageDirectory: fixture.storage,
                                       persistence: fixture.worker(), observesSystemChanges: false)

        let selectedID = await store.pinSelectedFolder(url: fixture.folder)
        let id = try XCTUnwrap(selectedID)
        XCTAssertEqual(store.folders.first?.identity, fixture.identity)
        XCTAssertEqual(store.folders.first?.availability, .available)
        XCTAssertNil(store.statusMessage)
        XCTAssertFalse(store.isWorking)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.document.path))

        let relaunched = fixture.worker()
        let restored = await relaunched.refresh()
        XCTAssertEqual(restored.folders.map(\.id), [id])
        let position = try await relaunched.position(for: fixture.identity)
        XCTAssertNil(position, "Selecting a folder must not invent review state")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted(), originalNames)
        XCTAssertEqual(try originalNames.map { try Data(contentsOf: fixture.folder.appendingPathComponent($0)) }, originalBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent(".louppe_session.json").path))
    }

    func testSelectedFolderRepinKeepsIDPositionAndPinOrdering() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pinSelectedFolder(url: fixture.folder)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        let other = fixture.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let (otherID, _) = try await worker.pinSelectedFolder(url: other)

        let (repinnedID, snapshot) = try await worker.pinSelectedFolder(url: fixture.folder)
        XCTAssertEqual(repinnedID, id)
        XCTAssertEqual(snapshot.folders.map(\.id), [id, otherID])
        let saved = try await fixture.worker().position(for: fixture.identity)
        XCTAssertEqual(saved, position)
    }

    func testSelectedFolderWriteFailureRetainsPriorPinAndPosition() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let fault = PinnedFolderWriteFault()
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage, operations: fixture.operations(), write: fault.write)
        let store = PinnedFoldersStore(storageDirectory: fixture.storage, persistence: worker, observesSystemChanges: false)
        let id = await store.pinSelectedFolder(url: fixture.folder)
        XCTAssertNotNil(id)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        let other = fixture.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        fault.setFailure(true)

        let failedID = await store.pinSelectedFolder(url: other)
        XCTAssertNil(failedID)
        XCTAssertEqual(store.folders.map(\.id), [try XCTUnwrap(id)])
        XCTAssertNotNil(store.statusMessage)
        XCTAssertFalse(store.isWorking)
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let saved = try await fixture.worker().position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    func testSelectedFolderBookmarkFailureRetainsPriorRecords() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let (id, _) = try await fixture.worker().pinSelectedFolder(url: fixture.folder)
        let prior = try Data(contentsOf: fixture.document)
        let worker = fixture.worker(operations: fixture.operations(createFailure: true))
        do {
            _ = try await worker.pinSelectedFolder(url: fixture.folder)
            XCTFail("A selected folder needs a durable bookmark before pinning succeeds")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.map(\.id), [id])
    }

    func testSelectedFolderReplacementDuringBookmarkCreationCannotChangePriorRecords() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker()
        let (id, _) = try await first.pinSelectedFolder(url: fixture.folder)
        let position = try fixture.position()
        _ = try await first.savePosition(position, for: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        let base = fixture.operations()
        let moved = fixture.root.appendingPathComponent("Original")
        let operations = SecurityScopedFolderBookmarks.Operations(
            resolve: base.resolve,
            create: { url in
                try FileManager.default.moveItem(at: fixture.folder, to: moved)
                try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)
                return try base.create(url)
            }, exists: base.exists, access: base.access)
        let worker = fixture.worker(operations: operations)
        do {
            _ = try await worker.pinSelectedFolder(url: fixture.folder)
            XCTFail("Identity captured before bookmark creation must still match afterward")
        } catch PinnedFolderError.changedIdentity {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.map(\.id), [id])
        XCTAssertEqual(snapshot.folders.first?.availability, .unavailable)
        let saved = try await worker.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
    }

    func testSelectedReplacementIsANewPinWithoutOldPosition() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (oldID, _) = try await worker.pinSelectedFolder(url: fixture.folder)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        try FileManager.default.moveItem(at: fixture.folder, to: fixture.root.appendingPathComponent("Original"))
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)

        let (newID, _) = try await worker.pinSelectedFolder(url: fixture.folder)
        let snapshot = await worker.refresh()
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(snapshot.folders.map(\.id), [newID, oldID])
        XCTAssertEqual(snapshot.folders.first?.availability, .available)
        XCTAssertEqual(snapshot.folders.last?.availability, .unavailable)
        let newIdentity = try XCTUnwrap(snapshot.folders.first?.identity)
        let newPosition = try await worker.position(for: newIdentity)
        XCTAssertNil(newPosition)
        let retained = try await worker.position(for: fixture.identity)
        XCTAssertEqual(retained, position)
    }

    func testSelectedFolderUsesExactGrantOffMainAndBalancesScopesOnFailure() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Via"), withIntermediateDirectories: false)
        let granted = try XCTUnwrap(URL(string: fixture.root.absoluteString + "Via/../Photos/"))
        let recorder = PinnedFolderScopeRecorder()
        let base = fixture.operations(resolvedURL: granted)
        let original = granted.absoluteString
        let operations = SecurityScopedFolderBookmarks.Operations(
            resolve: base.resolve,
            create: { url in
                XCTAssertFalse(Thread.isMainThread, "Bookmark I/O belongs to the persistence actor")
                XCTAssertEqual(url.absoluteString, original)
                XCTAssertGreaterThan(recorder.events.filter { $0.hasPrefix("start:") }.count,
                                     recorder.events.filter { $0.hasPrefix("stop:") }.count)
                return try base.create(url)
            }, exists: base.exists, access: recorder.access)
        let (id, _) = try await fixture.worker(operations: operations).pinSelectedFolder(url: granted)
        let failing = SecurityScopedFolderBookmarks.Operations(
            resolve: base.resolve, create: { _ in throw PinnedFolderTestFailure.injected },
            exists: base.exists, access: recorder.access)
        do { _ = try await fixture.worker(operations: failing).pinSelectedFolder(url: granted); XCTFail("Expected bookmark failure") }
        catch {}
        let (request, _) = try await fixture.worker(operations: operations).prepareOpen(id: id)
        XCTAssertEqual(request.authorityURL.absoluteString, original)
        XCTAssertTrue(recorder.events.allSatisfy { $0 == "start:" + original || $0 == "stop:" + original })
        XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start:") }.count,
                       recorder.events.filter { $0.hasPrefix("stop:") }.count)
    }

    /// Opening a pin resolves and verifies only that pin, writes nothing when
    /// its record is unchanged, and keeps the other pins' last availability.
    func testOpeningAPinChecksOnlyThatPinAndWritesNothingWhenUnchanged() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let resolves = PinnedCallCounter()
        let writes = PinnedCallCounter()
        let base = fixture.operations()
        let counting = SecurityScopedFolderBookmarks.Operations(
            resolve: { resolves.increment(); return try base.resolve($0) },
            create: base.create, exists: base.exists, access: base.access)
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage, operations: counting,
            write: { data, url in writes.increment(); try DurableFileIO.atomicWrite(data, to: url, fullSync: true) })
        let missing = fixture.root.appendingPathComponent("Missing")
        let other = fixture.root.appendingPathComponent("Other")
        for folder in [missing, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            _ = try await worker.pinSelectedFolder(url: folder)
        }
        let (id, _) = try await worker.pinSelectedFolder(url: fixture.folder)
        try FileManager.default.removeItem(at: missing)
        let refreshed = await worker.refresh()
        XCTAssertEqual(refreshed.folders.map(\.availability), [.available, .available, .unavailable])
        let resolvesBefore = resolves.value
        let writesBefore = writes.value

        let (request, snapshot) = try await worker.prepareOpen(id: id)
        XCTAssertEqual(resolves.value - resolvesBefore, 1, "only the opened pin's bookmark")
        XCTAssertEqual(writes.value, writesBefore, "an unchanged record needs no durable write")
        XCTAssertEqual(request.pinID, id)
        XCTAssertEqual(request.expectedIdentity, fixture.identity)
        XCTAssertEqual(snapshot.folders.map(\.id), refreshed.folders.map(\.id))
        XCTAssertEqual(snapshot.folders.map(\.availability), [.available, .available, .unavailable])
        XCTAssertGreaterThan(snapshot.revision, refreshed.revision)

        // A replaced folder at the pinned path is still refused.
        try FileManager.default.moveItem(at: fixture.folder, to: fixture.root.appendingPathComponent("Moved"))
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)
        do { _ = try await worker.prepareOpen(id: id); XCTFail("a same-path replacement must not open") }
        catch { XCTAssertEqual(error as? PinnedFolderError, .changedIdentity) }
        XCTAssertEqual(writes.value, writesBefore)
    }

    func testPinAndIndependentPositionsSurviveRelaunchAndUnpinKeepsPosition() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let position = try fixture.position()
        let worker = fixture.worker()
        let (id, initial) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        XCTAssertEqual(initial.folders.map(\.id), [id])
        _ = try await worker.savePosition(position, for: fixture.identity)

        let relaunched = fixture.worker()
        let restored = await relaunched.refresh()
        XCTAssertEqual(restored.folders.first?.id, id)
        XCTAssertEqual(restored.folders.first?.availability, .available)
        let saved = try await relaunched.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        _ = try await relaunched.unpin(id: id)
        let finalWorker = fixture.worker()
        let final = await finalWorker.refresh()
        XCTAssertTrue(final.folders.isEmpty)
        let retained = try await finalWorker.position(for: fixture.identity)
        XCTAssertEqual(retained, position)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent(".louppe_session.json").path))
    }

    func testMissingFolderRetainsPinAndPositionAcrossRelaunch() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        try FileManager.default.removeItem(at: fixture.folder)
        let relaunched = fixture.worker()
        let snapshot = await relaunched.refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
        XCTAssertEqual(snapshot.folders.first?.availability, .unavailable)
        let saved = try await relaunched.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        do { _ = try await relaunched.prepareOpen(id: id); XCTFail("Absent folder must not open") }
        catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.folder.path))
        let unpinned = try await relaunched.unpin(id: id)
        XCTAssertTrue(unpinned.folders.isEmpty, "Unavailable pins must remain removable")
    }

    func testFirstPinCreationFailureRemainsRetryableWithoutOrphanPrevious() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let fault = PinnedFolderPrimaryWriteFault()
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage,
            operations: fixture.operations(), write: fault.write)
        fault.setMode(.beforePrimary)
        do {
            _ = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
            XCTFail("Injected first primary creation must fail")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.document.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.document.appendingPathExtension("previous").path),
            "A first save has no validated primary to preserve as previous")
        fault.setMode(.none)
        let (id, snapshot) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        XCTAssertNil(snapshot.message)
        XCTAssertEqual(snapshot.folders.first?.id, id)
    }

    func testUncertainPinWriteCannotBeAcceptedUntilDirectorySyncSucceeds() async throws {
        let fixture = try PinnedFolderFixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.storage.path)
            fixture.remove()
        }
        let fault = PinnedFolderPrimaryWriteFault()
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage,
            operations: fixture.operations(), write: fault.write)
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        _ = try await worker.savePosition(try fixture.position(), for: fixture.identity)
        let previous = try Data(contentsOf: fixture.document)
        let changed = PinnedFolderPosition(current: nil, browser: nil, grid: nil)
        fault.setMode(.afterPrimary)
        do {
            _ = try await worker.savePosition(changed, for: fixture.identity)
            XCTFail("An uncertain write cannot report success")
        } catch {}
        fault.setMode(.none)
        let uncertain = try Data(contentsOf: fixture.document)
        XCTAssertNotEqual(uncertain, previous)
        let failedRefresh = await worker.refresh()
        XCTAssertNotNil(failedRefresh.message, "Refresh must not silently adopt an undurable primary")
        do {
            _ = try await worker.prepareOpen(id: id)
            XCTFail("An unchanged open must secure the failed directory flush first")
        } catch {}
        do {
            _ = try await worker.position(for: fixture.identity)
            XCTFail("Position reads must not accept an uncertain snapshot")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), uncertain)
        XCTAssertEqual(try Data(contentsOf: fixture.document.appendingPathExtension("previous")), previous)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.storage.path)
        let recovered = await worker.refresh()
        XCTAssertNil(recovered.message)
        let saved = try await worker.position(for: fixture.identity)
        XCTAssertEqual(saved, changed)
        let (request, _) = try await worker.prepareOpen(id: id)
        XCTAssertEqual(request.pinID, id)
    }

    func testCachedPositionWriterPreservesAnotherInstancesUnpin() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker(), cached = fixture.worker()
        let (id, _) = try await first.pinSelectedFolder(url: fixture.folder)
        let loaded = await cached.refresh()
        XCTAssertEqual(loaded.folders.map(\.id), [id])

        _ = try await first.unpin(id: id)
        let position = try fixture.position()
        _ = try await cached.savePosition(position, for: fixture.identity)

        let reloaded = fixture.worker()
        let snapshot = await reloaded.refresh()
        XCTAssertNil(snapshot.message)
        XCTAssertTrue(snapshot.folders.isEmpty, "A position checkpoint must not resurrect another instance's unpin")
        let saved = try await reloaded.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
    }

    func testCachedPositionWriterPreservesAnotherInstancesNewPin() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker(), cached = fixture.worker()
        let (id, _) = try await first.pinSelectedFolder(url: fixture.folder)
        _ = await cached.refresh()
        let other = fixture.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let (otherID, _) = try await first.pinSelectedFolder(url: other)

        let position = try fixture.position()
        _ = try await cached.savePosition(position, for: fixture.identity)
        let reloaded = fixture.worker()
        let snapshot = await reloaded.refresh()
        XCTAssertNil(snapshot.message)
        XCTAssertEqual(snapshot.folders.map(\.id), [otherID, id], "A position checkpoint must retain pins created since load")
        let saved = try await reloaded.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
    }

    func testCachedPositionWriterRefusesNewlyCorruptPrimaryWithoutChangingEitherCopy() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        _ = try await worker.pinSelectedFolder(url: fixture.folder)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        let previousURL = fixture.document.appendingPathExtension("previous")
        let previous = try Data(contentsOf: previousURL)
        let corrupt = Data("new corruption after cached load".utf8)
        try corrupt.write(to: fixture.document)

        do {
            _ = try await worker.savePosition(.init(current: nil, browser: nil, grid: nil), for: fixture.identity)
            XCTFail("A cached document cannot authorize replacing a newly unreadable primary")
        } catch PinnedFolderError.invalidStorage {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), corrupt)
        XCTAssertEqual(try Data(contentsOf: previousURL), previous)
    }

    func testCachedPositionWriterPreservesAnotherInstancesRefreshedBookmark() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker(), cached = fixture.worker()
        let (id, _) = try await first.pinSelectedFolder(url: fixture.folder)
        _ = await cached.refresh()
        let renamed = fixture.root.appendingPathComponent("Renamed")
        try FileManager.default.moveItem(at: fixture.folder, to: renamed)
        _ = try await first.prepareOpen(id: id, reconnectingWith: renamed)

        _ = try await cached.savePosition(.init(current: nil, browser: nil, grid: nil), for: fixture.identity)
        let (request, snapshot) = try await fixture.worker().prepareOpen(id: id)
        XCTAssertEqual(request.authorityURL, renamed, "Position traffic must retain the newer bookmark grant")
        XCTAssertEqual(snapshot.folders.first?.path, renamed.path)
    }

    func testCachedWriterRefusesUnknownSchemaWithoutChangingEitherCopy() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pinSelectedFolder(url: fixture.folder)
        _ = try await worker.savePosition(try fixture.position(), for: fixture.identity)
        let previousURL = fixture.document.appendingPathExtension("previous")
        let previous = try Data(contentsOf: previousURL)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.document)) as? [String: Any])
        document["version"] = 2
        let newer = try JSONSerialization.data(withJSONObject: document)
        try newer.write(to: fixture.document)

        do { _ = try await worker.unpin(id: id); XCTFail("Unknown schema must refuse mutations") }
        catch PinnedFolderError.invalidStorage {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), newer)
        XCTAssertEqual(try Data(contentsOf: previousURL), previous)
    }

    func testInFlightUnpinExcludesPositionWriterWithFiniteRetry() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let (id, _) = try await fixture.worker().pinSelectedFolder(url: fixture.folder)
        let cached = fixture.worker()
        _ = await cached.refresh()
        let entered = expectation(description: "unpin reached primary replacement")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let position = try fixture.position()
        let first = PinnedFoldersPersistence(storageDirectory: fixture.storage, operations: fixture.operations(), write: { data, url in
            if url.lastPathComponent == "PinnedFolders.json" {
                entered.fulfill()
                guard release.wait(timeout: .now() + 10) == .success else { throw POSIXError(.ETIMEDOUT) }
            }
            try DurableFileIO.atomicWrite(data, to: url, fullSync: true)
        })
        let unpin = Task { try await first.unpin(id: id) }
        await fulfillment(of: [entered], timeout: 3)
        let started = ContinuousClock.now
        do {
            _ = try await cached.savePosition(position, for: fixture.identity)
            XCTFail("A checkpoint must not enter another writer's uncommitted transaction")
        } catch DurableFileIO.IOError.system(let operation, _, let code) {
            XCTAssertEqual(operation, "wait for persistence lock")
            XCTAssertEqual(code, EWOULDBLOCK)
        } catch { XCTFail("Unexpected contention error: \(error)") }
        XCTAssertLessThan(started.duration(to: .now), .seconds(5), "Contention must remain retryable")
        release.signal()
        _ = try await unpin.value
        _ = try await cached.savePosition(position, for: fixture.identity)
        let reloaded = fixture.worker()
        let snapshot = await reloaded.refresh()
        XCTAssertTrue(snapshot.folders.isEmpty)
        let saved = try await reloaded.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
    }

    func testSamePathReplacementCannotOpenOrReconnect() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let moved = fixture.root.appendingPathComponent("Original")
        try FileManager.default.moveItem(at: fixture.folder, to: moved)
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: false)
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.first?.availability, .unavailable)
        do { _ = try await worker.prepareOpen(id: id); XCTFail("Same pathname is not identity") }
        catch {}
        do { _ = try await worker.prepareOpen(id: id, reconnectingWith: fixture.folder); XCTFail("Replacement grant must be refused") }
        catch { XCTAssertTrue(error is PinnedFolderError) }
        let (request, _) = try await worker.prepareOpen(id: id, reconnectingWith: moved)
        XCTAssertEqual(request.expectedIdentity, fixture.identity)
        XCTAssertEqual(request.authorityURL, moved)
        let relaunched = fixture.worker()
        let restored = await relaunched.refresh()
        XCTAssertEqual(restored.folders.first?.path, moved.path)
        XCTAssertEqual(restored.folders.first?.availability, .available)
    }

    func testRenamedFolderBookmarkRefreshKeepsStablePinAndPosition() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker()
        let (id, _) = try await first.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let position = try fixture.position()
        _ = try await first.savePosition(position, for: fixture.identity)
        let renamed = fixture.root.appendingPathComponent("Renamed")
        try FileManager.default.moveItem(at: fixture.folder, to: renamed)
        let operations = fixture.operations(resolvedURL: renamed, stale: true)
        let worker = fixture.worker(operations: operations)
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
        XCTAssertEqual(snapshot.folders.first?.path, renamed.path)
        XCTAssertEqual(snapshot.folders.first?.availability, .available)
        let saved = try await worker.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        let (request, _) = try await worker.prepareOpen(id: id)
        XCTAssertEqual(request.authorityURL, renamed)
    }

    func testRevokedResolutionDoesNotFallBackToExistingPath() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker()
        let (id, _) = try await first.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        let worker = fixture.worker(operations: fixture.operations(resolveFailure: true))
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.first?.availability, .needsReconnect)
        do { _ = try await worker.prepareOpen(id: id); XCTFail("Never substitute a stored path for a failed bookmark") }
        catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let (request, _) = try await worker.prepareOpen(id: id, reconnectingWith: fixture.folder)
        XCTAssertEqual(request.expectedIdentity, fixture.identity)
    }

    func testFailedStaleRefreshPreservesWorkingBookmarkBytes() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        let stale = fixture.worker(operations: fixture.operations(stale: true, createFailure: true))
        let snapshot = await stale.refresh()
        XCTAssertEqual(snapshot.folders.first?.availability, .available)
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let (request, _) = try await stale.prepareOpen(id: id)
        XCTAssertEqual(request.expectedIdentity, fixture.identity)
    }

    func testFailedReconnectBookmarkWriteRetainsOldGrantAndPin() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let worker = fixture.worker()
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        let failed = fixture.worker(operations: fixture.operations(createFailure: true))
        do { _ = try await failed.prepareOpen(id: id, reconnectingWith: fixture.folder); XCTFail("Reconnect must save its grant") }
        catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let snapshot = await failed.refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
    }

    func testFailedWriteRetainsPriorPinAndPosition() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let fault = PinnedFolderWriteFault()
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage, operations: fixture.operations(), write: fault.write)
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let position = try fixture.position()
        _ = try await worker.savePosition(position, for: fixture.identity)
        let prior = try Data(contentsOf: fixture.document)
        fault.setFailure(true)
        do { _ = try await worker.unpin(id: id); XCTFail("Write failure cannot report successful unpin") }
        catch {}
        let changed = PinnedFolderPosition(current: nil, browser: nil, grid: nil)
        do { _ = try await worker.savePosition(changed, for: fixture.identity); XCTFail("Write failure cannot report saved position") }
        catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), prior)
        let saved = try await worker.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
        fault.setFailure(false)
        let unpinned = try await worker.unpin(id: id)
        XCTAssertTrue(unpinned.folders.isEmpty)
    }

    func testCorruptPrimaryShowsPreviousRecordsWithoutOverwritingEitherCopy() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker()
        let (id, _) = try await first.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        // A position checkpoint secures the pin in the previous document.
        _ = try await first.savePosition(try fixture.position(), for: fixture.identity)
        let corrupt = Data("broken document".utf8)
        try corrupt.write(to: fixture.document)
        let previous = try Data(contentsOf: fixture.document.appendingPathExtension("previous"))
        let worker = fixture.worker()
        let snapshot = await worker.refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
        XCTAssertNotNil(snapshot.message)
        do { _ = try await worker.unpin(id: id); XCTFail("Unreadable primary must block overwriting prior records") }
        catch {}
        XCTAssertEqual(try Data(contentsOf: fixture.document), corrupt)
        XCTAssertEqual(try Data(contentsOf: fixture.document.appendingPathExtension("previous")), previous)
    }

    func testOversizeReadAndInvalidPositionRetainPriorRecords() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let first = fixture.worker()
        let (id, _) = try await first.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let position = try fixture.position()
        _ = try await first.savePosition(position, for: fixture.identity)
        let invalid = PinnedFolderPosition(current: position.current,
                                          browser: .init(anchor: try XCTUnwrap(position.current), topOffset: .infinity), grid: nil)
        do { _ = try await first.savePosition(invalid, for: fixture.identity); XCTFail("Nonfinite viewport must not persist") }
        catch {}
        let saved = try await first.position(for: fixture.identity)
        XCTAssertEqual(saved, position)
        try Data(repeating: 0, count: PinnedFoldersPersistence.maximumBytes + 1).write(to: fixture.document)
        let snapshot = await fixture.worker().refresh()
        XCTAssertEqual(snapshot.folders.first?.id, id)
        XCTAssertNotNil(snapshot.message)
        XCTAssertEqual(try Data(contentsOf: fixture.document).count, PinnedFoldersPersistence.maximumBytes + 1)
    }

    func testStoreInjectionPublishesWithoutWelcomeAndReportsWriteFailure() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let fault = PinnedFolderWriteFault()
        let worker = PinnedFoldersPersistence(storageDirectory: fixture.storage, operations: fixture.operations(), write: fault.write)
        let store = PinnedFoldersStore(storageDirectory: fixture.storage, persistence: worker, observesSystemChanges: false)
        let id = await store.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        XCTAssertNotNil(id)
        XCTAssertEqual(store.folders.first?.id, id)
        fault.setFailure(true)
        let saved = await store.savePosition(try fixture.position(), for: fixture.identity)
        XCTAssertFalse(saved)
        XCTAssertNotNil(store.statusMessage)
        XCTAssertFalse(store.isWorking)
        let independent = PinnedFoldersStore(storageDirectory: fixture.storage,
                                             persistence: fixture.worker(), observesSystemChanges: false)
        await independent.refresh()
        XCTAssertEqual(independent.folders.first?.id, id)
    }

    func testScopeAuthorityUsesExactGrantedURLAndBalancesLeases() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let via = fixture.root.appendingPathComponent("Via")
        try FileManager.default.createDirectory(at: via, withIntermediateDirectories: false)
        let granted = try XCTUnwrap(URL(string: fixture.root.absoluteString + "Via/../Photos/"))
        let recorder = PinnedFolderScopeRecorder()
        let base = fixture.operations(resolvedURL: granted)
        let original = granted.absoluteString
        let operations = SecurityScopedFolderBookmarks.Operations(
            resolve: base.resolve,
            create: { url in
                guard url.absoluteString == original else { throw PinnedFolderTestFailure.injected }
                return try base.create(url)
            }, exists: base.exists, access: recorder.access)
        let worker = fixture.worker(operations: operations)
        let (id, _) = try await worker.pin(url: granted, expectedIdentity: fixture.identity)
        let (request, _) = try await worker.prepareOpen(id: id)
        XCTAssertEqual(request.authorityURL.absoluteString, original)
        XCTAssertTrue(recorder.events.allSatisfy { $0 == "start:" + original || $0 == "stop:" + original })
        XCTAssertEqual(recorder.events.filter { $0.hasPrefix("start:") }.count,
                       recorder.events.filter { $0.hasPrefix("stop:") }.count)
    }

    func testLiveFoundationBookmarkRoundTrip() async throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        // A real Foundation bookmark on a real temporary directory. No picker or
        // native UI; sandbox grant revocation remains deterministically injected.
        let worker = fixture.worker(operations: .live)
        let (id, _) = try await worker.pin(url: fixture.folder, expectedIdentity: fixture.identity)
        let relaunched = fixture.worker(operations: .live)
        let (request, _) = try await relaunched.prepareOpen(id: id)
        XCTAssertTrue(request.expectedIdentity.matches(try SessionPersistence.SourceFolderIdentity.capture(at: request.authorityURL)))
    }
}

/// One pin's stored bookmark takes long to resolve, as on an absent server.
@MainActor
final class PinnedFolderSlowServerTests: XCTestCase {
    /// Requests for other pins, and unpinning the slow one, never wait for it,
    /// and the check that was running doesn't bring it back.
    func testABlockedPinDelaysNoOtherRequest() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let worker = setup.worker
        let refresh = Task { await worker.refresh() }
        try await setup.waitUntilHeld()

        let start = ContinuousClock.now
        let position = try setup.fixture.position()
        _ = try await worker.savePosition(position, for: setup.fixture.identity)
        let saved = try await worker.position(for: setup.fixture.identity)
        XCTAssertEqual(saved, position)
        let (request, opened) = try await worker.prepareOpen(id: setup.localID)
        XCTAssertEqual(request.expectedIdentity, setup.fixture.identity)
        XCTAssertEqual(opened.folders.map(\.availability), [.available, .available])
        let unpinned = try await worker.unpin(id: setup.serverID)
        XCTAssertEqual(unpinned.folders.map(\.id), [setup.localID])
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))

        setup.gate.release()
        let refreshed = await refresh.value
        XCTAssertNil(refreshed.message)
        XCTAssertEqual(refreshed.folders.map(\.id), [setup.localID])
        let reloaded = await setup.fixture.worker().refresh()
        XCTAssertEqual(reloaded.folders.map(\.id), [setup.localID])
    }

    /// Another Louppe located the folder again while this one was resolving
    /// the old bookmark.
    func testANewerBookmarkSurvivesAnOlderCheck() async throws {
        let setup = try await Setup(stale: true); defer { setup.remove() }
        let refresh = Task { await setup.worker.refresh() }
        try await setup.waitUntilHeld()
        let located = try XCTUnwrap(URL(string: setup.fixture.root.absoluteString + "Photos/../Server/"))
        _ = try await setup.fixture.worker().prepareOpen(id: setup.serverID, reconnectingWith: located)
        let newer = try setup.bookmark(of: setup.serverID)
        XCTAssertEqual(newer, Data(located.absoluteString.utf8))

        setup.gate.release()
        let refreshed = await refresh.value
        XCTAssertNil(refreshed.message)
        XCTAssertEqual(try setup.bookmark(of: setup.serverID), newer)
    }

    /// The drive came back while the pins were being checked.
    func testAnOpenVerifiedDuringTheCheckStaysAvailable() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let away = setup.fixture.root.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: setup.fixture.folder, to: away)
        let refresh = Task { await setup.worker.refresh() }
        try await setup.waitUntilHeld()
        try FileManager.default.moveItem(at: away, to: setup.fixture.folder)
        _ = try await setup.worker.prepareOpen(id: setup.localID)
        setup.gate.release()
        let refreshed = await refresh.value
        XCTAssertEqual(refreshed.folders.map(\.availability), [.available, .available])
        XCTAssertEqual(refreshed.folders.map(\.id), [setup.localID, setup.serverID])
    }

    /// A server that doesn't answer must not leave a drive that connects later
    /// as "Unavailable", where a click opens Locate.
    func testADriveThatConnectsWhileAServerHangsBecomesAvailable() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let away = setup.fixture.root.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: setup.fixture.folder, to: away)
        let store = PinnedFoldersStore(storageDirectory: setup.fixture.storage, persistence: setup.relaunchedWorker(),
                                       observesSystemChanges: false)
        let first = Task { await store.refresh() }
        try await setup.waitUntilHeld()
        try await setup.wait { store.folders.map(\.availability) == [.unavailable, .unchecked] }

        try FileManager.default.moveItem(at: away, to: setup.fixture.folder)
        let second = Task { await store.refresh() }
        try await setup.wait { store.folders.map(\.availability) == [.available, .unchecked] }
        XCTAssertEqual(setup.gate.entries, 1, "the server holds one thread")

        setup.gate.release()
        await first.value
        await second.value
        XCTAssertEqual(setup.gate.entries, 2, "asked again once, for what changed meanwhile")
        XCTAssertEqual(store.folders.map(\.availability), [.available, .available])
    }

    func testRepeatedTriggersRunOneCheckAndShareOneMore() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let store = setup.store()
        let first = Task { await store.refresh() }
        try await setup.waitUntilHeld()
        let more = (0..<5).map { _ in Task { await store.refresh() } }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(setup.gate.entries, 1)
        setup.gate.release()
        for task in [first] + more { await task.value }
        XCTAssertEqual(setup.gate.entries, 2)
        XCTAssertEqual(store.folders.count, 2)
    }

    /// Why an open failed is on screen at once and outlasts both the running
    /// check and the one the failure asks for.
    func testAFailedOpenIsExplainedWhileOtherPinsAreChecked() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let store = setup.store()
        try FileManager.default.moveItem(at: setup.fixture.folder, to: setup.fixture.root.appendingPathComponent("Moved"))
        try FileManager.default.createDirectory(at: setup.fixture.folder, withIntermediateDirectories: false)
        let running = Task { await store.refresh() }
        try await setup.waitUntilHeld()
        let start = ContinuousClock.now
        let request = await store.prepareOpen(id: setup.localID)
        XCTAssertNil(request)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        let message = PinnedFolderError.changedIdentity.localizedDescription
        XCTAssertEqual(store.statusMessage, message)
        XCTAssertFalse(store.isWorking)
        try await Task.sleep(for: .milliseconds(200))
        setup.gate.release()
        await running.value
        XCTAssertEqual(setup.gate.entries, 2)
        XCTAssertEqual(store.statusMessage, message)
        XCTAssertEqual(store.folders.first?.availability, .unavailable)
        await store.refresh()
        XCTAssertNil(store.statusMessage, "a later check replaces it")
    }

    /// After a launch, a folder opened by its path is known to be pinned while
    /// the first check still waits: its position is saved and it can be unpinned.
    func testAPinnedFolderIsKnownBeforeTheFirstCheckAnswers() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let pins = PinnedFoldersStore(storageDirectory: setup.fixture.storage, persistence: setup.relaunchedWorker(),
                                      observesSystemChanges: false)
        XCTAssertTrue(pins.awaitsFirstCheck)
        let refresh = Task { await pins.refresh() }
        try await setup.waitUntilHeld()
        XCTAssertEqual(pins.folders.map(\.id), [setup.localID, setup.serverID])
        XCTAssertEqual(pins.folders.last?.availability, .unchecked)
        XCTAssertTrue(PinnedFolderAvailability.unchecked.opensDirectly)
        XCTAssertEqual(PinnedFolderAvailability.unchecked.status, PinnedFolderAvailability.available.status,
                       "nothing for VoiceOver to announce when the check confirms it")

        let suite = "Louppe-PinLaunch-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(persistence: SessionPersistence(
            backupDirectory: setup.fixture.root.appendingPathComponent("Backup")), reviewDefaults: defaults, pinnedFolders: pins)
        store.openFolder(setup.fixture.folder)
        try await setup.wait { if case .ready = store.phase { return !store.isSessionTransitioning } else { return false } }
        XCTAssertEqual(store.currentPinnedFolderID, setup.localID)
        store.setIndex(1)
        let expected = store.items[1].primaryFile.id
        try await setup.wait { try setup.record(setup.localID)?.position?.current?.physicalFileID == expected }
        store.toggleCurrentFolderPin()
        try await setup.wait { pins.folders.map(\.id) == [setup.serverID] }
        XCTAssertEqual(try setup.record(setup.localID)?.isPinned, false)
        try await setup.wait { !pins.awaitsFirstCheck }
        XCTAssertEqual(setup.gate.entries, 1, "Welcome shows its pins while the check still waits")

        setup.gate.release()
        await refresh.value
        XCTAssertEqual(pins.folders.map(\.id), [setup.serverID])
        XCTAssertEqual(pins.folders.map(\.availability), [.available])
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
    }

    /// A server that doesn't answer holds its own row only: another pin opens,
    /// and the stuck one can be unpinned without a late error or opening.
    func testOnePinThatDoesNotAnswerHoldsOnlyItself() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let pins = setup.store()
        let stuck = Task { await pins.prepareOpen(id: setup.serverID) }
        try await setup.waitUntilHeld()
        XCTAssertEqual(pins.openingPinID, setup.serverID)
        let other = await pins.prepareOpen(id: setup.localID)
        XCTAssertEqual(other?.pinID, setup.localID)
        XCTAssertNil(pins.openingPinID)

        let again = Task { await pins.prepareOpen(id: setup.serverID) }
        try await setup.wait { pins.openingPinID == setup.serverID && setup.gate.entries == 2 }
        let unpinned = await pins.unpin(id: setup.serverID)
        XCTAssertTrue(unpinned)
        XCTAssertNil(pins.openingPinID)
        XCTAssertEqual(pins.folders.map(\.id), [setup.localID])

        setup.gate.release()
        let late = await stuck.value, lateAgain = await again.value
        XCTAssertNil(late, "the newer opening won")
        XCTAssertNil(lateAgain)
        XCTAssertNil(pins.statusMessage)
        XCTAssertFalse(pins.isWorking)
        XCTAssertEqual(pins.folders.map(\.id), [setup.localID])
    }

    /// A pin made before the first check publishes a list too; the other rows
    /// must still appear while the check waits.
    func testRowsAppearWhenAnotherRequestPublishesBeforeTheFirstCheck() async throws {
        let setup = try await Setup(); defer { setup.remove() }
        let pins = PinnedFoldersStore(storageDirectory: setup.fixture.storage, persistence: setup.relaunchedWorker(),
                                      observesSystemChanges: false)
        let unpinned = await pins.unpin(id: setup.localID)
        XCTAssertTrue(unpinned)
        XCTAssertTrue(pins.awaitsFirstCheck)
        let refresh = Task { await pins.refresh() }
        try await setup.waitUntilHeld()
        try await setup.wait { !pins.awaitsFirstCheck }
        XCTAssertEqual(pins.folders.map(\.availability), [.unchecked])
        setup.gate.release()
        await refresh.value
    }

    @MainActor
    private struct Setup {
        let fixture: PinnedFolderFixture
        let gate: Gate
        let worker: PinnedFoldersPersistence
        /// `Photos`, listed first.
        let localID: UUID
        let serverID: UUID

        init(stale: Bool = false) async throws {
            fixture = try PinnedFolderFixture()
            let server = fixture.root.appendingPathComponent("Server", isDirectory: true)
            try FileManager.default.createDirectory(at: server, withIntermediateDirectories: false)
            let gate = Gate(bookmark: Data(server.absoluteString.utf8))
            let base = fixture.operations(stale: stale)
            worker = fixture.worker(operations: .init(resolve: { gate.pass($0); return try base.resolve($0) },
                                                      create: base.create, exists: base.exists, access: base.access))
            (serverID, _) = try await worker.pinSelectedFolder(url: server)
            (localID, _) = try await worker.pinSelectedFolder(url: fixture.folder)
            self.gate = gate
        }

        func store() -> PinnedFoldersStore {
            PinnedFoldersStore(storageDirectory: fixture.storage, persistence: worker, observesSystemChanges: false)
        }

        /// The same document after a launch: no pin has been checked.
        func relaunchedWorker() -> PinnedFoldersPersistence {
            let base = fixture.operations(), gate = gate
            return fixture.worker(operations: .init(resolve: { gate.pass($0); return try base.resolve($0) },
                                                    create: base.create, exists: base.exists, access: base.access))
        }

        func waitUntilHeld() async throws { try await wait { gate.entries > 0 } }

        func wait(until condition: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while try !condition() {
                guard ContinuousClock.now < deadline else { throw PinnedFolderTestFailure.injected }
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func bookmark(of id: UUID) throws -> Data? { try record(id)?.bookmark }

        func record(_ id: UUID) throws -> PinnedFoldersPersistence.Record? {
            struct Document: Decodable { let records: [PinnedFoldersPersistence.Record] }
            return try JSONDecoder().decode(Document.self, from: Data(contentsOf: fixture.document))
                .records.first { $0.id == id }
        }

        func remove() { gate.release(); fixture.remove() }
    }

    /// Holds every resolution of one bookmark until `release()`, or 8 s.
    private final class Gate: @unchecked Sendable {
        private let bookmark: Data
        private let condition = NSCondition()
        private var count = 0
        private var open = false

        init(bookmark: Data) { self.bookmark = bookmark }
        var entries: Int { condition.withLock { count } }
        func release() { condition.withLock { open = true; condition.broadcast() } }
        func pass(_ data: Data) {
            guard data == bookmark else { return }
            condition.withLock {
                count += 1
                let deadline = Date().addingTimeInterval(8)
                while !open, condition.wait(until: deadline) {}
            }
        }
    }
}

@MainActor
final class PinnedFolderPositionTests: XCTestCase {
    func testIndependentViewportOffsetsRestoreAgainstExactPhysicalRevisions() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let position = try fixture.position()
        let candidates = [try fixture.anchor(fixture.first), try fixture.anchor(fixture.second)]
        let restored = try XCTUnwrap(position.restored(for: fixture.identity, expectedFolder: fixture.identity, candidates: candidates))
        XCTAssertEqual(restored.currentPhysicalFileID, "A.JPG")
        XCTAssertEqual(restored.browser?.physicalFileID, "A.JPG")
        XCTAssertEqual(restored.browser?.topOffset, -17.5)
        XCTAssertEqual(restored.grid?.physicalFileID, "B.JPG")
        XCTAssertEqual(restored.grid?.topOffset, 23)
    }

    func testRemovalFallsBackOnlyToSurvivingViewportAnchor() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let position = try fixture.position()
        try FileManager.default.removeItem(at: fixture.first)
        let restored = try XCTUnwrap(position.restored(for: fixture.identity, expectedFolder: fixture.identity,
                                                     candidates: [try fixture.anchor(fixture.second)]))
        XCTAssertEqual(restored.currentPhysicalFileID, "B.JPG")
        XCTAssertNil(restored.browser)
        XCTAssertEqual(restored.grid?.topOffset, 23)
    }

    func testChangedRevisionOrSamePathReplacementCannotInheritPosition() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let position = try fixture.position()
        try Data("Different length and contents".utf8).write(to: fixture.first)
        try FileManager.default.moveItem(at: fixture.second, to: fixture.folder.appendingPathComponent("Old-B.JPG"))
        try Data("second".utf8).write(to: fixture.second)
        let restored = try XCTUnwrap(position.restored(for: fixture.identity, expectedFolder: fixture.identity,
                                                     candidates: [try fixture.anchor(fixture.first), try fixture.anchor(fixture.second)]))
        XCTAssertNil(restored.currentPhysicalFileID)
        XCTAssertNil(restored.browser)
        XCTAssertNil(restored.grid)
    }

    func testDifferentFolderOrVolumeNeverRestoresPositions() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let other = fixture.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let otherIdentity = PinnedFolderIdentity(source: try .capture(at: other))
        let position = try fixture.position()
        let candidates = [try fixture.anchor(fixture.first), try fixture.anchor(fixture.second)]
        XCTAssertNil(position.restored(for: otherIdentity, expectedFolder: fixture.identity, candidates: candidates))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.identity)) as? [String: Any])
        fields["volumeUUIDString"] = "another-volume"
        let differentDrive = try JSONDecoder().decode(PinnedFolderIdentity.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertNil(position.restored(for: differentDrive, expectedFolder: fixture.identity, candidates: candidates))
    }

    func testAmbiguousHardLinksCannotBorrowViewportOrCurrent() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let alias = fixture.folder.appendingPathComponent("Hardlink.JPG")
        try FileManager.default.linkItem(at: fixture.first, to: alias)
        let anchor = try fixture.anchor(fixture.first)
        let position = PinnedFolderPosition(current: anchor, browser: .init(anchor: anchor, topOffset: 9), grid: nil)
        let restored = try XCTUnwrap(position.restored(for: fixture.identity, expectedFolder: fixture.identity,
                                                     candidates: [anchor, try fixture.anchor(alias)]))
        XCTAssertNil(restored.currentPhysicalFileID)
        XCTAssertNil(restored.browser)
    }

    func testCtimeOnlyChangeCannotReusePositionWhenSizeAndMtimeArePreserved() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let position = try fixture.position()
        let anchor = try XCTUnwrap(position.current)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(anchor)) as? [String: Any])
        var identity = try XCTUnwrap(fields["identity"] as? [String: Any])
        var change = try XCTUnwrap(identity["statusChangeTime"] as? [String: Any])
        change["seconds"] = try XCTUnwrap(change["seconds"] as? Int64) + 1
        identity["statusChangeTime"] = change
        fields["identity"] = identity
        let changed = try JSONDecoder().decode(PinnedFolderFileAnchor.self, from: JSONSerialization.data(withJSONObject: fields))
        let restored = try XCTUnwrap(position.restored(for: fixture.identity, expectedFolder: fixture.identity,
                                                     candidates: [changed]))
        XCTAssertNil(restored.currentPhysicalFileID)
        XCTAssertNil(restored.browser)
    }

    func testUUIDIdentityAllowsDeviceRemapButNotDifferentFolder() throws {
        let fixture = try PinnedFolderFixture()
        defer { fixture.remove() }
        let source = try SessionPersistence.SourceFolderIdentity.capture(at: fixture.folder)
        let remapped = source.remappingSourceSystemNumberForTesting(to: source.systemNumber &+ 1)
        XCTAssertEqual(fixture.identity.matches(remapped), source.volumeUUIDString != nil)
    }
}

private enum PinnedFolderTestFailure: Error { case injected }

private struct PinnedFolderFixture {
    let root: URL
    let folder: URL
    let storage: URL
    let first: URL
    let second: URL
    let identity: PinnedFolderIdentity
    var document: URL { storage.appendingPathComponent("PinnedFolders.json") }

    init() throws {
        root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("LouppePins-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Photos", isDirectory: true)
        storage = root.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        first = folder.appendingPathComponent("A.JPG")
        second = folder.appendingPathComponent("B.JPG")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        identity = PinnedFolderIdentity(source: try .capture(at: folder))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
    func worker(operations: SecurityScopedFolderBookmarks.Operations? = nil) -> PinnedFoldersPersistence {
        PinnedFoldersPersistence(storageDirectory: storage, operations: operations ?? self.operations())
    }
    func operations(resolvedURL: URL? = nil, resolveFailure: Bool = false,
                    stale: Bool = false, createFailure: Bool = false) -> SecurityScopedFolderBookmarks.Operations {
        .init(resolve: { data in
            guard !resolveFailure, let string = String(data: data, encoding: .utf8), let url = URL(string: string) else {
                throw PinnedFolderTestFailure.injected
            }
            return .init(url: resolvedURL ?? url, isStale: stale)
        }, create: {
            guard !createFailure else { throw PinnedFolderTestFailure.injected }
            return Data($0.absoluteString.utf8)
        }, exists: { FileManager.default.fileExists(atPath: $0.path) },
              access: .init(start: { _ in true }, stop: { _ in }))
    }
    func anchor(_ url: URL) throws -> PinnedFolderFileAnchor {
        .init(physicalFileID: url.lastPathComponent, identity: try FileOperationJournal.captureIdentity(at: url))
    }
    func position() throws -> PinnedFolderPosition {
        let current = try anchor(first)
        return .init(current: current, browser: .init(anchor: current, topOffset: -17.5),
                     grid: .init(anchor: try anchor(second), topOffset: 23))
    }
}

private final class PinnedCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class PinnedFolderPrimaryWriteFault: @unchecked Sendable {
    enum Mode { case none, beforePrimary, afterPrimary }
    private let lock = NSLock()
    private var mode = Mode.none
    func setMode(_ mode: Mode) { lock.withLock { self.mode = mode } }
    func write(_ data: Data, _ url: URL) throws {
        let mode = lock.withLock { self.mode }
        let isPrimary = url.lastPathComponent == "PinnedFolders.json"
        if isPrimary, mode == .beforePrimary { throw POSIXError(.ENOSPC) }
        try DurableFileIO.atomicWrite(data, to: url, fullSync: true)
        if isPrimary, mode == .afterPrimary {
            // The caller cannot know whether a throwing rename/sync attempt is
            // durable. Keep a real directory flush unavailable on subsequent retries.
            try FileManager.default.setAttributes([.posixPermissions: 0o300],
                ofItemAtPath: url.deletingLastPathComponent().path)
            throw POSIXError(.EIO)
        }
    }
}

private final class PinnedFolderWriteFault: @unchecked Sendable {
    private let lock = NSLock()
    private var fail = false
    func setFailure(_ enabled: Bool) { lock.withLock { fail = enabled } }
    func write(_ data: Data, _ url: URL) throws {
        if lock.withLock({ fail }) { throw POSIXError(.ENOSPC) }
        try DurableFileIO.atomicWrite(data, to: url, fullSync: true)
    }
}

private final class PinnedFolderScopeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var events: [String] { lock.withLock { recorded } }
    var access: SecurityScopedResourceAccess {
        .init(start: { [self] url in
            lock.withLock { recorded.append("start:" + url.absoluteString) }
            return true
        }, stop: { [self] url in lock.withLock { recorded.append("stop:" + url.absoluteString) } })
    }
}
