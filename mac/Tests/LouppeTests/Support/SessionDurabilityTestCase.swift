import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Folders, sessions and waits that the session saving suites share.
@MainActor
class SessionDurabilityTestCase: XCTestCase {
    struct Fixture {
        let root: URL
        let photos: URL
        let backup: URL
    }

    enum WaitError: Error {
        case timedOut
    }

    func makeFixture(named name: String) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Louppe-\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(
            at: photos,
            withIntermediateDirectories: true
        )
        let source = URL(
            fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png"
        )
        try Data(contentsOf: source).write(
            to: photos.appendingPathComponent("A.png")
        )
        return Fixture(root: root, photos: photos, backup: backup)
    }

    func waitForReadySession(
        _ store: SessionStore,
        expectedItems: Int = 1,
        requiresTransitionToFinish: Bool = false
    ) async throws {
        var observedTransition = !requiresTransitionToFinish
        for _ in 0..<240 {
            if store.isSessionTransitioning {
                observedTransition = true
            }
            if observedTransition,
               !store.isSessionTransitioning,
               case .ready = store.phase,
               store.items.count == expectedItems {
                return
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw WaitError.timedOut
    }

    func waitForSemaphore(
        _ semaphore: DispatchSemaphore
    ) async -> DispatchTimeoutResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    returning: semaphore.wait(timeout: .now() + 10)
                )
            }
        }
    }

    func currentSession(
        folder: URL,
        file: URL,
        rating: Rating
    ) -> SessionFile {
        SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: folder.path,
            scannedAt: Date(),
            entries: [
                SessionEntry(
                    filename: file.lastPathComponent,
                    pairedFilename: nil,
                    rating: rating.rawValue,
                    ratedAt: nil,
                    fileIdentity: try? FileOperationJournal.captureIdentity(
                        at: file
                    )
                )
            ],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
    }

    func waitForSidecar(
        in folder: URL,
        where predicate: (SessionFile) -> Bool
    ) async throws -> SessionFile {
        for _ in 0..<200 {
            if let session = try readSidecar(in: folder),
               predicate(session) {
                return session
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw WaitError.timedOut
    }

    func waitForSaveCalls(
        _ expected: Int,
        in persistence: GatedSessionPersistence
    ) async throws {
        for _ in 0..<200 {
            if await persistence.saveCallCount() >= expected {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw WaitError.timedOut
    }

    func waitForDeferredSave(
        in store: SessionStore
    ) async throws {
        for _ in 0..<200 {
            if store.hasDeferredPersistenceSave {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw WaitError.timedOut
    }

    func readSidecar(in folder: URL) throws -> SessionFile? {
        let url = folder.appendingPathComponent(SessionConstants.sidecarName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try readSession(at: url)
    }

    func readSession(at url: URL) throws -> SessionFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(
            SessionFile.self,
            from: Data(contentsOf: url)
        )
    }

    func writeSession(_ session: SessionFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(session).write(to: url, options: .atomic)
    }
}

final class PersistenceFailureSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func setEnabled(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        enabled = value
    }
}

actor GatedSessionPersistence: SessionPersistenceClient {
    private var saveCalls = 0
    private var capturedRatings: [String] = []
    private var shouldBlockSaves = true
    private var blockedSaves: [CheckedContinuation<Void, Never>] = []
    private let results: [SessionPersistence.SaveResult]

    init(
        results: [SessionPersistence.SaveResult] = [.savedToSidecar]
    ) {
        self.results = results.isEmpty ? [.savedToSidecar] : results
    }

    func save(
        _ session: SessionFile,
        for folder: URL,
        sequence: UInt64,
        access: SessionPersistence.AccessContext
    ) async -> SessionPersistence.SaveResult {
        let callIndex = saveCalls
        saveCalls += 1
        capturedRatings.append(
            session.entries.first?.rating ?? "<missing>"
        )
        if shouldBlockSaves {
            await withCheckedContinuation { continuation in
                blockedSaves.append(continuation)
            }
        }
        return results[min(callIndex, results.count - 1)]
    }

    func read(
        for folder: URL,
        folderIdentity: SessionPersistence.SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization?
    ) async -> SessionPersistence.ReadResult {
        SessionPersistence.ReadResult(
            session: nil,
            origin: nil,
            problems: [],
            access: SessionPersistence.AccessContext(
                id: UUID(),
                folderIdentity: folderIdentity,
                sidecarRevision: .absent
            )
        )
    }

    func saveCallCount() -> Int {
        saveCalls
    }

    func capturedRating(forCall index: Int) -> String? {
        guard capturedRatings.indices.contains(index) else { return nil }
        return capturedRatings[index]
    }

    func releaseNextSave() {
        guard !blockedSaves.isEmpty else { return }
        blockedSaves.removeFirst().resume()
    }

    func releaseAllSaves() {
        shouldBlockSaves = false
        let continuations = blockedSaves
        blockedSaves.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }
}
