import AppKit
import Combine
import Foundation

/// Durable identity, independent of mount point and spelling. UUID-less volumes
/// deliberately require the original device/root; uncertainty never adopts a pin.
struct PinnedFolderIdentity: Codable, Equatable, Sendable {
    let volumeRootPath: String
    let volumeUUIDString: String?
    let systemNumber: UInt64
    let fileNumber: UInt64
    let birthTime: FileOperationJournal.FileIdentity.Timestamp

    init(source: SessionPersistence.SourceFolderIdentity) {
        volumeRootPath = source.volumeRootPath
        volumeUUIDString = source.volumeUUIDString
        systemNumber = source.systemNumber
        fileNumber = source.fileNumber
        birthTime = source.birthTime
    }

    func matches(_ source: SessionPersistence.SourceFolderIdentity) -> Bool {
        self == Self(source: source)
    }

    /// Lets metadata-cache maintenance spare pinned folders. It holds the exact
    /// creation date, so after iCloud rounds that date the cache is not spared.
    var archiveMetadataProtectionKey: String {
        ArchiveMetadataIndex.protectionKey(volumeRootPath: volumeRootPath, volumeUUIDString: volumeUUIDString,
            systemNumber: systemNumber, fileNumber: fileNumber, birthTime: birthTime)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        let sameVolume = lhs.volumeUUIDString.map { rhs.volumeUUIDString == $0 }
            ?? (rhs.volumeUUIDString == nil && lhs.systemNumber == rhs.systemNumber
                && lhs.volumeRootPath == rhs.volumeRootPath)
        return sameVolume && lhs.fileNumber == rhs.fileNumber
            && lhs.birthTime.isSameFolderCreationDate(as: rhs.birthTime)
    }
}

/// Construct from frozen scan evidence, never from a pathname or item index.
/// Include the complete scan revision. An external file rename can change
/// ctime; conservatively fall back unless a later session captured that revision.
struct PinnedFolderFileAnchor: Codable, Equatable, Sendable {
    let physicalFileID: String
    let identity: FileOperationJournal.FileIdentity

    var isValid: Bool {
        !physicalFileID.isEmpty && physicalFileID.utf8.count <= 16_384
            && identity.birthTime != nil && identity.modificationTime != nil && identity.statusChangeTime != nil
            && (identity.logicalSize.map { $0 >= 0 } ?? false)
    }

    func matches(_ other: Self) -> Bool {
        guard isValid, other.isValid else { return false }
        let lhs = identity, rhs = other.identity
        let sameVolume = lhs.volumeUUIDString.map { rhs.volumeUUIDString == $0 }
            ?? (rhs.volumeUUIDString == nil && lhs.systemNumber == rhs.systemNumber
                && lhs.volumeRootPath == rhs.volumeRootPath)
        return sameVolume && lhs.fileNumber == rhs.fileNumber && lhs.birthTime == rhs.birthTime
            && lhs.logicalSize == rhs.logicalSize && lhs.modificationTime == rhs.modificationTime
            && lhs.statusChangeTime == rhs.statusChangeTime
    }
}

struct PinnedFolderViewport: Codable, Equatable, Sendable {
    let anchor: PinnedFolderFileAnchor
    let topOffset: Double

    var isValid: Bool { anchor.isValid && topOffset.isFinite && abs(topOffset) <= 10_000_000 }
}

struct PinnedFolderRestoredViewport: Equatable, Sendable {
    let physicalFileID: String
    let topOffset: Double
}

struct PinnedFolderRestoredPosition: Equatable, Sendable {
    let currentPhysicalFileID: String?
    let browser: PinnedFolderRestoredViewport?
    let grid: PinnedFolderRestoredViewport?
}

struct PinnedFolderPosition: Codable, Equatable, Sendable {
    let current: PinnedFolderFileAnchor?
    let browser: PinnedFolderViewport?
    let grid: PinnedFolderViewport?

    var isValid: Bool {
        (current?.isValid ?? true) && (browser?.isValid ?? true) && (grid?.isValid ?? true)
    }

    var anchorIDs: Set<String> {
        Set([current, browser?.anchor, grid?.anchor].compactMap { $0?.physicalFileID })
    }

    /// Candidates must be the complete freshly scanned physical files (including
    /// hidden pair partners), projected back to displayed items by SessionStore.
    /// Ambiguous hard links and changed revisions are intentionally not restored.
    func restored(
        for folder: PinnedFolderIdentity,
        expectedFolder: PinnedFolderIdentity,
        candidates: [PinnedFolderFileAnchor]
    ) -> PinnedFolderRestoredPosition? {
        guard folder == expectedFolder, isValid else { return nil }
        func matching(_ anchor: PinnedFolderFileAnchor?) -> String? {
            guard let anchor else { return nil }
            var result: String?
            for candidate in candidates where anchor.matches(candidate) {
                guard result == nil else { return nil }
                result = candidate.physicalFileID
            }
            return result
        }
        func viewport(_ receipt: PinnedFolderViewport?) -> PinnedFolderRestoredViewport? {
            guard let receipt, let id = matching(receipt.anchor) else { return nil }
            return .init(physicalFileID: id, topOffset: receipt.topOffset)
        }
        let browser = viewport(self.browser), grid = viewport(self.grid)
        return .init(currentPhysicalFileID: matching(current) ?? browser?.physicalFileID ?? grid?.physicalFileID,
                     browser: browser, grid: grid)
    }
}

enum PinnedFolderAvailability: Equatable, Sendable {
    /// `unchecked` is a stored pin no check has reached since launch. It reads
    /// and opens like an available one, so nothing changes on screen or in
    /// VoiceOver when the check confirms it; opening verifies it either way.
    case available, unavailable, needsReconnect, unchecked

    var opensDirectly: Bool { self == .available || self == .unchecked }

    var status: String {
        switch self {
        case .available, .unchecked: L10n.text("Available")
        case .unavailable: L10n.text("Unavailable — reconnect the drive or locate the folder")
        case .needsReconnect: L10n.text("Access needed — locate the folder")
        }
    }
}

struct PinnedFolder: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let identity: PinnedFolderIdentity
    let availability: PinnedFolderAvailability
}

struct PinnedFolderOpenRequest: Sendable {
    let pinID: UUID
    /// Keep this exact bookmark/picker URL for scope authority. Never rebuild it
    /// from `path`. The opening worker must recheck expectedIdentity before read.
    let authorityURL: URL
    let expectedIdentity: PinnedFolderIdentity
}

/// Read authority for background preparation. Unlike `PinnedFolderOpenRequest`
/// it comes with no bookmark refresh or document write.
struct PinnedFolderPreparationAccess: Sendable {
    let authorityURL: URL
    let expectedIdentity: PinnedFolderIdentity
}

/// A mount, unmount or volume rename reported by `NSWorkspace`.
enum PinnedFolderVolumeEvent: Sendable, Equatable {
    case mounted(volumeURL: URL?)
    case unmounted(volumeURL: URL?)
    case renamed(oldVolumeURL: URL?, volumeURL: URL?)

    init?(_ notification: Notification) {
        let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        switch notification.name {
        case NSWorkspace.didMountNotification: self = .mounted(volumeURL: url)
        case NSWorkspace.didUnmountNotification: self = .unmounted(volumeURL: url)
        case NSWorkspace.didRenameVolumeNotification:
            self = .renamed(oldVolumeURL: notification.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL,
                            volumeURL: url)
        default: return nil
        }
    }
}

enum PinnedFolderError: LocalizedError {
    case changedIdentity, bookmarkUnavailable, capacity, invalidStorage, invalidPosition

    var errorDescription: String? {
        switch self {
        case .changedIdentity:
            L10n.text("This is a different folder or drive. Locate the original pinned folder.")
        case .bookmarkUnavailable:
            L10n.text("Folder access could not be saved. Locate the folder and try again.")
        case .capacity:
            L10n.text("Pinned-folder storage is full. Unpin a folder and try again.")
        case .invalidStorage:
            L10n.text("Pinned folders could not be read. Previous records are retained. Try again.")
        case .invalidPosition:
            L10n.text("The browsing position could not be saved. Previous positions are retained.")
        }
    }
}

/// A separate Application Support document, never a decision sidecar or cache.
/// All document reads and durable writes are serialized here. Stored bookmarks
/// are resolved and verified outside the actor and its file lock, since a folder
/// on an absent server can take long, and applied only if the pin is unchanged.
/// Failed writes never publish a successfully saved snapshot.
actor PinnedFoldersPersistence {
    static let maximumBytes = 2 * 1_024 * 1_024
    static let maximumPins = 128
    static let maximumRecords = 256
    private static let maximumBookmarkBytes = 64 * 1_024

    struct Record: Codable, Equatable, Sendable {
        var id: UUID
        var identity: PinnedFolderIdentity
        var name: String
        var path: String
        var bookmark: Data?
        var isPinned: Bool
        var position: PinnedFolderPosition?
        var updated: Date

        mutating func setLocation(_ url: URL) {
            path = url.path
            name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        }
    }

    private struct Document: Codable {
        let version: Int
        let records: [Record]
    }

    struct Snapshot: Sendable {
        let revision: UInt64
        let folders: [PinnedFolder]
        let message: String?
    }

    private let fileURL: URL
    private let operations: SecurityScopedFolderBookmarks.Operations
    private let write: @Sendable (Data, URL) throws -> Void
    /// Metadata-cache directory that receives the pinned set, if any.
    private let archiveMetadataProtection: URL?
    private var records: [Record] = []
    private var loaded = false
    private var primaryRevision: Data?
    private struct InterruptedWrite {
        let data: Data
        let previous: Data?
    }
    private var interruptedWrite: InterruptedWrite?
    private var revision: UInt64 = 0
    /// What the last check of each pin found.
    private var availability: [UUID: PinnedFolderAvailability] = [:]
    /// The revision at which a pin or open last verified each folder; a refresh
    /// that started before it keeps that newer result.
    private var verifiedRevisions: [UUID: UInt64] = [:]
    private var runningChecks: [UUID: Task<Void, Never>] = [:]
    /// Pins asked for again while their check was running.
    private var checksAgain: Set<UUID> = []
    /// Why the last check of a pin couldn't be stored.
    private var checkFailures: [UUID: String] = [:]
    private var checkFailure: String? { checkFailures.values.min() }

    init(
        storageDirectory: URL,
        operations: SecurityScopedFolderBookmarks.Operations = .live,
        archiveMetadataProtection: URL? = nil,
        write: @escaping @Sendable (Data, URL) throws -> Void = {
            try DurableFileIO.atomicWrite($0, to: $1, fullSync: true)
        }
    ) {
        fileURL = storageDirectory.appendingPathComponent("PinnedFolders.json")
        self.operations = operations
        self.archiveMetadataProtection = archiveMetadataProtection
        self.write = write
    }

    private var previousURL: URL { fileURL.appendingPathExtension("previous") }

    private func read(_ url: URL) throws -> [Record] {
        try readDocument(url).records
    }

    private func readDocument(_ url: URL) throws -> (records: [Record], data: Data) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= Self.maximumBytes else {
            throw PinnedFolderError.invalidStorage
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw PinnedFolderError.invalidStorage }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 1, document.records.count <= Self.maximumRecords,
              document.records.filter(\.isPinned).count <= Self.maximumPins,
              Set(document.records.map(\.id)).count == document.records.count else {
            throw PinnedFolderError.invalidStorage
        }
        // Earlier versions stored a second record once iCloud had rounded the
        // folder's date, so only an exact repeat is invalid.
        for (index, record) in document.records.enumerated() {
            guard record.name.utf8.count <= 16_384, record.path.utf8.count <= 32_768,
                  (record.bookmark?.count ?? 0) <= Self.maximumBookmarkBytes,
                  !record.isPinned || (record.bookmark != nil && !record.path.isEmpty),
                  record.position?.isValid ?? true,
                  !document.records.prefix(index).contains(where: {
                      $0.identity == record.identity && $0.identity.birthTime == record.identity.birthTime
                  }) else {
                throw PinnedFolderError.invalidStorage
            }
        }
        return (document.records, data)
    }

    private func load() throws {
        try DurableFileIO.withExclusiveFileLock(at: fileURL.appendingPathExtension("lock")) {
            try loadCurrent()
        }
    }

    /// The caller holds the transaction lock for validation and recovery.
    private func loadCurrent() throws {
        // A cached list is only presentation state, never write authority.
        loaded = false
        try recoverInterruptedWrite()
        do {
            let document = try readDocument(fileURL)
            records = document.records
            primaryRevision = document.data
            loaded = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A surviving previous copy proves this is not a first launch.
            if FileManager().fileExists(atPath: previousURL.path) {
                records = (try? read(previousURL)) ?? records
                throw PinnedFolderError.invalidStorage
            }
            records = []
            primaryRevision = nil
            loaded = true
        } catch {
            // Show the last good records but block mutations until the primary
            // can be read again. Never overwrite an unreadable document as empty.
            records = (try? read(previousURL)) ?? records
            throw PinnedFolderError.invalidStorage
        }
    }

    private func encoded(_ records: [Record]) throws -> Data {
        guard records.count <= Self.maximumRecords,
              records.filter(\.isPinned).count <= Self.maximumPins else {
            throw PinnedFolderError.capacity
        }
        for record in records {
            guard record.name.utf8.count <= 16_384, record.path.utf8.count <= 32_768,
                  (record.bookmark?.count ?? 0) <= Self.maximumBookmarkBytes,
                  record.position?.isValid ?? true else {
                throw PinnedFolderError.capacity
            }
        }
        let data = try JSONEncoder().encode(Document(version: 1, records: records))
        guard data.count <= Self.maximumBytes else { throw PinnedFolderError.capacity }
        return data
    }

    private func commit(_ proposed: [Record]) throws {
        guard proposed != records else { return }
        let data = try encoded(proposed)
        try FileManager().createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep prior bytes even if the new rename succeeds but directory sync
        // fails. The visible store remains unchanged and reports the failure.
        if let primaryRevision { try write(primaryRevision, previousURL) }
        interruptedWrite = .init(data: data, previous: primaryRevision)
        try write(data, fileURL)
        records = proposed
        primaryRevision = data
        interruptedWrite = nil
    }

    private func existingData(at url: URL) throws -> Data? {
        do { return try readDocument(url).data }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    /// A throwing write may have renamed the primary without flushing its
    /// directory. Never publish those bytes until that exact attempt is durable.
    private func recoverInterruptedWrite() throws {
        guard let attempt = interruptedWrite else { return }
        let current = try existingData(at: fileURL)
        guard try existingData(at: previousURL) == attempt.previous else {
            throw PinnedFolderError.invalidStorage
        }
        if current == primaryRevision {
            interruptedWrite = nil
            return
        }
        guard current == attempt.data else { throw PinnedFolderError.invalidStorage }
        try DurableFileIO.syncDirectory(fileURL.deletingLastPathComponent(), fullSync: true)
        guard try existingData(at: fileURL) == attempt.data,
              try existingData(at: previousURL) == attempt.previous else {
            throw PinnedFolderError.invalidStorage
        }
        interruptedWrite = nil
    }

    /// Compute the mutation from the current validated primary while excluding
    /// other writers. Reloading after computing a proposed array would still
    /// replay stale pins, bookmarks and positions over their newer changes.
    private func mutate<T>(_ body: (inout [Record]) throws -> T) throws -> T {
        try DurableFileIO.withExclusiveFileLock(at: fileURL.appendingPathExtension("lock")) {
            try loadCurrent()
            var proposed = records
            let result = try body(&proposed)
            try commit(proposed)
            return result
        }
    }

    private func withScope<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        let started = operations.access.start(url)
        defer { if started { operations.access.stop(url) } }
        return try body()
    }

    private static func verify(_ url: URL, identity: PinnedFolderIdentity) throws {
        guard identity.matches(try SessionPersistence.SourceFolderIdentity.capture(at: url)) else {
            throw PinnedFolderError.changedIdentity
        }
    }

    /// Uses each pin's last known availability and never resolves a bookmark.
    private func snapshot(message: String? = nil) -> Snapshot {
        revision &+= 1
        // Only a readable primary is authoritative; otherwise keep the last list.
        if loaded, let archiveMetadataProtection {
            ArchiveMetadataIndex.publishProtectedFolders(
                Set(records.filter(\.isPinned).map(\.identity.archiveMetadataProtectionKey)),
                in: archiveMetadataProtection)
        }
        let folders = records.filter(\.isPinned).map {
            PinnedFolder(id: $0.id, name: $0.name, path: $0.path, identity: $0.identity,
                         availability: availability[$0.id] ?? .unchecked)
        }
        return .init(revision: revision, folders: folders, message: message)
    }

    private func markVerified(_ id: UUID) {
        availability[id] = .available
        verifiedRevisions[id] = revision &+ 1
    }

    /// One pin's stored authority, copied under the actor so that resolving it
    /// never occupies the actor or the file lock.
    private struct StoredPin: Sendable {
        let id: UUID
        let identity: PinnedFolderIdentity
        let bookmark: Data?
        let operations: SecurityScopedFolderBookmarks.Operations

        init(_ record: Record, operations: SecurityScopedFolderBookmarks.Operations) {
            id = record.id
            identity = record.identity
            bookmark = record.bookmark
            self.operations = operations
        }

        func resolve() throws -> SecurityScopedFolderBookmarks.Resolution {
            guard let bookmark else { throw PinnedFolderError.bookmarkUnavailable }
            return try operations.resolve(bookmark)
        }

        func withScope<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
            let started = operations.access.start(url)
            defer { if started { operations.access.stop(url) } }
            return try body()
        }

        /// The same pin, with the bookmark this copy was made from.
        func isCurrent(_ record: Record) -> Bool {
            record.isPinned && record.id == id && record.identity == identity && record.bookmark == bookmark
        }

        /// An absent server can block for minutes, so this waits on a thread of
        /// its own instead of one of the few that Swift tasks share.
        func checked() async -> CheckedPin {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: check()) }
            }
        }

        private func check() -> CheckedPin {
            guard let resolved = try? resolve() else {
                return .init(pin: self, availability: .needsReconnect, url: nil, freshBookmark: nil)
            }
            let url = resolved.url
            do {
                let fresh = try withScope(url) { () -> Data? in
                    try PinnedFoldersPersistence.verify(url, identity: identity)
                    guard resolved.isStale else { return nil }
                    let fresh = try? operations.create(url)
                    // Creating the bookmark took time: verify the folder again.
                    try PinnedFoldersPersistence.verify(url, identity: identity)
                    return fresh.flatMap { PinnedFoldersPersistence.isStorable($0) ? $0 : nil }
                }
                return .init(pin: self, availability: .available, url: url, freshBookmark: fresh)
            } catch {
                return .init(pin: self, availability: .unavailable, url: nil, freshBookmark: nil)
            }
        }
    }

    private struct CheckedPin: Sendable {
        let pin: StoredPin
        let availability: PinnedFolderAvailability
        /// Set only for a verified folder.
        let url: URL?
        let freshBookmark: Data?
    }

    private static func isStorable(_ bookmark: Data) -> Bool {
        !bookmark.isEmpty && bookmark.count <= maximumBookmarkBytes
    }

    /// Checks every pin on its own and hands over the list after each one, so a
    /// server that doesn't answer holds back only its own pin. Returns after
    /// the last. Pins changed or verified meanwhile keep their newer state.
    func refresh(afterEach publish: @escaping @Sendable (Snapshot) async -> Void = { _ in }) async -> Snapshot {
        // An unreadable document still lists its last good records.
        try? load()
        let checks = records.filter(\.isPinned).map { check($0.id, publish: publish) }
        for check in checks { await check.value }
        do { try load() } catch { return snapshot(message: error.localizedDescription) }
        return snapshot(message: checkFailure)
    }

    /// The stored pins before any check. A refresh reports a read failure.
    func storedFolders() -> Snapshot {
        try? load()
        return snapshot()
    }

    /// One check per pin runs at a time, so an absent server holds at most one
    /// thread for it. Requests during it share one more, which sees their changes.
    private func check(_ id: UUID, publish: @escaping @Sendable (Snapshot) async -> Void) -> Task<Void, Never> {
        if let running = runningChecks[id] {
            checksAgain.insert(id)
            return running
        }
        let check = Task {
            repeat {
                checksAgain.remove(id)
                guard let record = records.first(where: { $0.id == id && $0.isPinned }) else { break }
                let started = revision
                finishCheck(await StoredPin(record, operations: operations).checked(), startedAt: started)
                await publish(snapshot(message: checkFailure))
            } while checksAgain.contains(id)
            runningChecks[id] = nil
        }
        runningChecks[id] = check
        return check
    }

    private func finishCheck(_ check: CheckedPin, startedAt started: UInt64) {
        let id = check.pin.id
        checkFailures[id] = nil
        guard verifiedRevisions[id, default: 0] <= started else { return }
        do {
            try mutate { proposed in
                guard let index = proposed.firstIndex(where: check.pin.isCurrent) else { return }
                availability[id] = check.availability
                guard let url = check.url else { return }
                proposed[index].setLocation(url)
                if let fresh = check.freshBookmark { proposed[index].bookmark = fresh }
            }
        } catch {
            checkFailures[id] = error.localizedDescription
            if records.contains(where: check.pin.isCurrent) { availability[id] = check.availability }
        }
        let pinned = Set(records.filter(\.isPinned).map(\.id))
        availability = availability.filter { pinned.contains($0.key) }
        verifiedRevisions = verifiedRevisions.filter { pinned.contains($0.key) }
        checkFailures = checkFailures.filter { pinned.contains($0.key) }
    }

    /// Welcome's picker needs no open session or scan evidence. Capture fresh
    /// directory identity off-main, retaining the exact grant through checked pinning.
    func pinSelectedFolder(url: URL) throws -> (UUID, Snapshot) {
        try withScope(url) {
            let identity = PinnedFolderIdentity(source: try .capture(at: url))
            return try pin(url: url, expectedIdentity: identity)
        }
    }

    func pin(url: URL, expectedIdentity: PinnedFolderIdentity) throws -> (UUID, Snapshot) {
        let id = try mutate { proposed in
            let bookmark = try withScope(url) {
                try Self.verify(url, identity: expectedIdentity)
                let data = try operations.create(url)
                guard Self.isStorable(data) else { throw PinnedFolderError.bookmarkUnavailable }
                try Self.verify(url, identity: expectedIdentity)
                return data
            }
            let previous = proposed.first { $0.identity == expectedIdentity }
            guard previous?.isPinned == true || proposed.filter(\.isPinned).count < Self.maximumPins else {
                throw PinnedFolderError.capacity
            }
            let id = previous?.id ?? UUID()
            proposed.removeAll { $0.identity == expectedIdentity }
            var record = Record(id: id, identity: expectedIdentity, name: "", path: "", bookmark: bookmark,
                                isPinned: true, position: previous?.position, updated: Date())
            record.setLocation(url)
            proposed.insert(record, at: 0)
            trimUnpinned(&proposed)
            return id
        }
        markVerified(id)
        return (id, snapshot())
    }

    func unpin(id: UUID) throws -> Snapshot {
        try mutate { proposed in
            if let index = proposed.firstIndex(where: { $0.id == id }) {
                proposed[index].isPinned = false
                proposed[index].bookmark = nil
                proposed[index].updated = Date()
            }
        }
        return snapshot()
    }

    /// Resolves and verifies only this pin, outside the actor. The record is
    /// written only when its path, name or bookmark changed; the opening worker
    /// verifies the identity again before reading.
    @concurrent
    nonisolated func prepareOpen(id: UUID, reconnectingWith selected: URL? = nil) async throws
        -> (PinnedFolderOpenRequest, Snapshot) {
        let pin = try await storedPin(id: id)
        let resolved = try selected.map { .init(url: $0, isStale: true) } ?? pin.resolve()
        let url = resolved.url
        let bookmark = try pin.withScope(url) { () -> Data? in
            try Self.verify(url, identity: pin.identity)
            guard resolved.isStale else { return pin.bookmark }
            // A picker grant must become durable before reconnect succeeds.
            // A stale bookmark may continue with its prior working bytes.
            let fresh = selected != nil ? try pin.operations.create(url)
                : (try? pin.operations.create(url)) ?? pin.bookmark
            guard let fresh, Self.isStorable(fresh) else { throw PinnedFolderError.bookmarkUnavailable }
            // Creating the bookmark took time: verify the folder again.
            try Self.verify(url, identity: pin.identity)
            return fresh
        }
        let snapshot = try await finishOpen(pin, at: url, bookmark: bookmark, isReconnect: selected != nil)
        return (.init(pinID: id, authorityURL: url, expectedIdentity: pin.identity), snapshot)
    }

    private func finishOpen(_ pin: StoredPin, at url: URL, bookmark: Data?, isReconnect: Bool) throws -> Snapshot {
        try mutate { proposed in
            guard let index = proposed.firstIndex(where: {
                $0.id == pin.id && $0.isPinned && $0.identity == pin.identity
            }) else { throw PinnedFolderError.bookmarkUnavailable }
            // A bookmark saved meanwhile is newer than the one resolved here,
            // unless the user just chose this folder.
            guard isReconnect || pin.isCurrent(proposed[index]) else { return }
            proposed[index].setLocation(url)
            proposed[index].bookmark = bookmark
        }
        markVerified(pin.id)
        return snapshot()
    }

    private func storedPin(id: UUID) throws -> StoredPin {
        try load()
        guard let record = records.first(where: { $0.id == id && $0.isPinned }) else {
            throw PinnedFolderError.bookmarkUnavailable
        }
        return StoredPin(record, operations: operations)
    }

    /// Resolves and verifies one pin without refreshing its bookmark or
    /// writing the document. The caller starts its own scope from the URL.
    @concurrent
    nonisolated func accessForPreparation(id: UUID) async throws -> PinnedFolderPreparationAccess {
        let pin = try await storedPin(id: id)
        let url = try pin.resolve().url
        try pin.withScope(url) { try Self.verify(url, identity: pin.identity) }
        return .init(authorityURL: url, expectedIdentity: pin.identity)
    }

    func savePosition(_ position: PinnedFolderPosition, for identity: PinnedFolderIdentity) throws -> Snapshot {
        guard position.isValid else { throw PinnedFolderError.invalidPosition }
        try mutate { proposed in
            if let index = proposed.firstIndex(where: { $0.identity == identity }) {
                proposed[index].position = position
                proposed[index].updated = Date()
            } else {
                proposed.append(Record(id: UUID(), identity: identity, name: "", path: "", bookmark: nil,
                                       isPinned: false, position: position, updated: Date()))
            }
            trimUnpinned(&proposed)
        }
        // Position traffic must not publish UI changes.
        return .init(revision: revision, folders: [], message: nil)
    }

    func position(for identity: PinnedFolderIdentity) throws -> PinnedFolderPosition? {
        try load()
        return records.first { $0.identity == identity }?.position
    }

    /// Stored pin bookmarks for nested-session merging; read-only, no
    /// resolution or refresh. An unreadable document grants nothing.
    func nestedSessionGrants() -> [NestedSessionGrant] {
        guard (try? load()) != nil else { return [] }
        return records.compactMap { record in
            guard record.isPinned, let bookmark = record.bookmark else { return nil }
            return NestedSessionGrant(path: record.path, bookmark: bookmark)
        }
    }

    private func trimUnpinned(_ proposed: inout [Record]) {
        while proposed.count > Self.maximumRecords,
              let oldest = proposed.indices.filter({ !proposed[$0].isPinned })
                .min(by: { proposed[$0].updated < proposed[$1].updated }) {
            proposed.remove(at: oldest)
        }
    }
}

/// Child views observe this owner directly; SessionStore need not forward its
/// publications. Inject a worker or storageDirectory for isolated session tests.
@MainActor
final class PinnedFoldersStore: ObservableObject {
    @Published private(set) var folders: [PinnedFolder] = []
    @Published private(set) var statusMessage: String?
    @Published private(set) var isWorking = false
    /// The pin whose folder hasn't answered yet. Only its row waits: opening
    /// another folder, locating or unpinning takes over from it.
    @Published private(set) var openingPinID: UUID?
    private var openingRequest: UUID?
    /// True while the first check may still be quick. Welcome keeps room for
    /// unchecked pins but doesn't show them yet, so a pin on a drive that isn't
    /// connected doesn't look ready for an instant at launch.
    @Published private(set) var awaitsFirstCheck = true
    private let persistence: PinnedFoldersPersistence
    private var revision: UInt64 = 0
    private var activeRequests = 0
    private var observations: [AnyCancellable] = []
    private var scheduledRefresh: Task<Void, Never>?
    /// A failed request's message. A refresh already running when it appeared
    /// keeps it, and so does the check a failed open asks for.
    private var requestFailure: String?
    /// Mount, unmount and rename events, after the pin list refresh is scheduled.
    let volumeEvents = PassthroughSubject<PinnedFolderVolumeEvent, Never>()

    static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.alexandermarkin.louppe", isDirectory: true)
    }

    init(storageDirectory: URL? = nil,
         persistence: PinnedFoldersPersistence? = nil,
         observesSystemChanges: Bool = true) {
        let directory = storageDirectory ?? Self.defaultStorageDirectory
        // Only the app's own pin document protects the shared metadata cache.
        let protects = directory.standardizedFileURL.path == Self.defaultStorageDirectory.standardizedFileURL.path
        self.persistence = persistence ?? PinnedFoldersPersistence(storageDirectory: directory,
            archiveMetadataProtection: protects ? ArchiveMetadataIndex.defaultDirectory : nil)
        if observesSystemChanges {
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                         NSWorkspace.didRenameVolumeNotification] {
                observations.append(workspace.publisher(for: name).sink { [weak self] notification in
                    let event = PinnedFolderVolumeEvent(notification)
                    Task { @MainActor [weak self] in
                        self?.scheduleRefresh()
                        if let event { self?.volumeEvents.send(event) }
                    }
                })
            }
            observations.append(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in Task { @MainActor [weak self] in self?.scheduleRefresh() } })
            Task { [weak self] in await self?.publishStoredFolders() }
            scheduleRefresh()
        }
    }

    /// A folder opened right after launch must know it is pinned, even while
    /// the first check waits for a server that doesn't answer.
    private func publishStoredFolders() async {
        if awaitsFirstCheck {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.endFirstCheckWait()
            }
        }
        guard revision == 0 else { return }
        apply(await persistence.storedFolders())
    }

    private func endFirstCheckWait() {
        if awaitsFirstCheck { awaitsFirstCheck = false }
    }

    private func scheduleRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            await self?.refresh()
        }
    }

    func refresh() async {
        requestFailure = nil
        await checkPins()
    }

    /// Shows what each pin's check found as soon as it ends.
    private func checkPins() async {
        await publishStoredFolders()
        apply(await persistence.refresh { [weak self] in await self?.apply($0) })
        endFirstCheckWait()
    }

    private func report(_ message: String) {
        requestFailure = message
        statusMessage = message
    }

    #if LOUPPE_TEST_SEAMS
    /// Stands in for the workspace observers above.
    func noteVolumeEventForTesting(_ event: PinnedFolderVolumeEvent) { volumeEvents.send(event) }
    #endif

    /// Silent: no status message, no working state and no published snapshot.
    func preparationAccess(id: UUID) async -> PinnedFolderPreparationAccess? {
        try? await persistence.accessForPreparation(id: id)
    }

    @discardableResult
    func pinSelectedFolder(url: URL) async -> UUID? {
        beginRequest()
        defer { endRequest() }
        do {
            let (id, snapshot) = try await persistence.pinSelectedFolder(url: url)
            apply(snapshot)
            return id
        } catch { report(error.localizedDescription); return nil }
    }

    @discardableResult
    func pin(url: URL, expectedIdentity: PinnedFolderIdentity) async -> UUID? {
        beginRequest()
        defer { endRequest() }
        do {
            let (id, snapshot) = try await persistence.pin(url: url, expectedIdentity: expectedIdentity)
            apply(snapshot)
            return id
        } catch { report(error.localizedDescription); return nil }
    }

    @discardableResult
    func unpin(id: UUID) async -> Bool {
        if openingPinID == id { endOpening() }
        beginRequest()
        defer { endRequest() }
        do { apply(try await persistence.unpin(id: id)); return true }
        catch { report(error.localizedDescription); return false }
    }

    func prepareOpen(id: UUID, reconnectingWith url: URL? = nil) async -> PinnedFolderOpenRequest? {
        let opening = UUID()
        openingRequest = opening
        openingPinID = id
        beginRequest()
        defer {
            endRequest()
            if openingRequest == opening { endOpening() }
        }
        do {
            let (request, snapshot) = try await persistence.prepareOpen(id: id, reconnectingWith: url)
            apply(snapshot)
            return openingRequest == opening ? request : nil
        } catch {
            guard openingRequest == opening else { return nil }
            report(error.localizedDescription)
            Task { await checkPins() }
            return nil
        }
    }

    @discardableResult
    func savePosition(_ position: PinnedFolderPosition, for identity: PinnedFolderIdentity) async -> Bool {
        do { _ = try await persistence.savePosition(position, for: identity); return true }
        catch { report(error.localizedDescription); return false }
    }

    /// Silent: no status message or published snapshot; never on the main actor.
    nonisolated func nestedSessionGrants() async -> [NestedSessionGrant] {
        await persistence.nestedSessionGrants()
    }

    func position(for identity: PinnedFolderIdentity) async -> PinnedFolderPosition? {
        do { return try await persistence.position(for: identity) }
        catch { report(error.localizedDescription); return nil }
    }

    private func apply(_ snapshot: PinnedFoldersPersistence.Snapshot) {
        guard snapshot.revision >= revision else { return }
        revision = snapshot.revision
        // Most checks change nothing, and each one publishes.
        if folders != snapshot.folders { folders = snapshot.folders }
        let message = snapshot.message ?? requestFailure
        if statusMessage != message { statusMessage = message }
    }

    func reportPositionFailure() { report(PinnedFolderError.invalidPosition.localizedDescription) }

    private func beginRequest() {
        activeRequests += 1
        isWorking = true
        statusMessage = nil
        requestFailure = nil
    }
    private func endOpening() {
        openingRequest = nil
        openingPinID = nil
    }
    private func endRequest() { activeRequests -= 1; isWorking = activeRequests > 0 }
}
