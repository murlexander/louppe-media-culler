import AppKit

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
