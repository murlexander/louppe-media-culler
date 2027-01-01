import CryptoKit
import Darwin
import Foundation

/// Crash checkpoints for every operation that changes files.
///
/// Each operation owns a directory with one immutable plan and a tiny state
/// file per photo file, so a checkpoint never rewrites a 9,000-entry journal.
/// Recovery sees the directory only once the complete plan is renamed into place.
enum FileOperationJournal {
    enum Kind: String, Codable, Sendable {
        case exportCopy
        case exportMove
        case organizeSource
        case restoreOrganization
        case renameSource
        case restoreRename
        case moveToTrash
        case restoreFromTrash

        var isAtomicMove: Bool {
            switch self {
            case .exportMove, .organizeSource, .restoreOrganization,
                 .renameSource, .restoreRename:
                return true
            case .exportCopy, .moveToTrash, .restoreFromTrash:
                return false
            }
        }
    }

    enum StepState: String, Codable, Sendable {
        case started
        case staged
        case completed
        case rolledBack
    }

    /// Version-4 plans distinguish ordinary files from generated XMP packets
    /// and the source packet retired by a fully selected Move family. Missing
    /// values in installed version-1/2/3 journals mean ordinary media.
    enum PlannedFileRole: String, Codable, Sendable {
        case media
        case applicationXMP
        case preparedXMP
        case retiredXMPSource
    }

    struct Seed: Sendable {
        let itemID: String
        let source: URL
        let destination: URL?
        /// Identity captured when this file entered the session, so that
        /// starting an operation can't adopt a later same-path replacement.
        let expectedIdentity: FileIdentity?
        let role: PlannedFileRole
        /// Optional raw-byte CAS for XMP inputs prepared before activation.
        let expectedSourceDigest: Data?
        /// SHA-256 of a generated destination packet. Recovery uses this in
        /// place of comparing it with the (deliberately different) source.
        let preparedContentDigest: Data?
        /// The file whose stable volume/inode identity should be captured.
        /// Trash restore moves from `destination` back to `source`, so its
        /// identity URL differs from the desired source-state URL.
        let identityURL: URL

        init(
            itemID: String,
            source: URL,
            destination: URL?,
            expectedIdentity: FileIdentity? = nil,
            identityURL: URL? = nil,
            role: PlannedFileRole = .media,
            expectedSourceDigest: Data? = nil,
            preparedContentDigest: Data? = nil
        ) {
            self.itemID = itemID
            self.source = source
            self.destination = destination
            self.expectedIdentity = expectedIdentity
            self.identityURL = identityURL ?? source
            self.role = role
            self.expectedSourceDigest = expectedSourceDigest
            self.preparedContentDigest = preparedContentDigest
        }
    }

    struct Token: Codable, Equatable, Sendable {
        let operationID: String
        let directory: URL
    }

    struct FileIdentity: Codable, Equatable, Sendable {
        struct Timestamp: Codable, Equatable, Sendable {
            let seconds: Int64
            let nanoseconds: Int64

            /// While iCloud Drive uploads a new folder it can write the creation
            /// date back through a floating-point date, up to a few hundred
            /// nanoseconds off. Volume and inode carry a folder's identity; the
            /// date only rules out a reused inode, so 1 µs of tolerance is enough.
            func isSameFolderCreationDate(as other: Self) -> Bool {
                let difference = seconds - other.seconds
                guard (-1...1).contains(difference) else { return false }
                return abs(difference * 1_000_000_000 + nanoseconds - other.nanoseconds)
                    <= Self.folderCreationDateTolerance
            }

            static let folderCreationDateTolerance: Int64 = 1_000
        }

        let volumeRootPath: String
        /// Stable volume UUID when the filesystem exposes one. Older journals
        /// omit it and continue to use the mount-root path conservatively.
        let volumeUUIDString: String?
        let systemNumber: UInt64
        let fileNumber: UInt64
        /// Optional for compatibility with journals written before these
        /// content/change guards were added.
        let logicalSize: Int64?
        let modificationTime: Timestamp?
        let statusChangeTime: Timestamp?
        let birthTime: Timestamp?
    }

    struct PlannedFile: Codable, Equatable, Sendable {
        let itemID: String
        let sourcePath: String
        let destinationPath: String?
        let temporaryPath: String?
        let identity: FileIdentity

        /// Recovery authority since version 3: the exact bytes passed to the
        /// filesystem. The readable paths above can be normalized to another
        /// Unicode spelling. Nil only in version-1 and version-2 journals.
        let sourcePathBytes: Data?
        let destinationPathBytes: Data?
        let temporaryPathBytes: Data?
        let role: PlannedFileRole?
        let expectedSourceDigest: Data?
        let preparedContentDigest: Data?

        init(
            itemID: String,
            sourcePath: String,
            destinationPath: String?,
            temporaryPath: String?,
            identity: FileIdentity,
            sourcePathBytes: Data? = nil,
            destinationPathBytes: Data? = nil,
            temporaryPathBytes: Data? = nil,
            role: PlannedFileRole? = nil,
            expectedSourceDigest: Data? = nil,
            preparedContentDigest: Data? = nil
        ) {
            self.itemID = itemID
            self.sourcePath = sourcePath
            self.destinationPath = destinationPath
            self.temporaryPath = temporaryPath
            self.identity = identity
            self.sourcePathBytes = sourcePathBytes
            self.destinationPathBytes = destinationPathBytes
            self.temporaryPathBytes = temporaryPathBytes
            self.role = role
            self.expectedSourceDigest = expectedSourceDigest
            self.preparedContentDigest = preparedContentDigest
        }

        var effectiveRole: PlannedFileRole { role ?? .media }
    }

    struct Plan: Codable, Equatable, Sendable {
        let version: Int
        let operationID: String
        let kind: Kind
        let createdAt: Date
        let files: [PlannedFile]
    }

    struct StateRecord: Codable, Equatable, Sendable {
        let state: StepState
        /// `trashItem` chooses this path only after moving the file.
        let resolvedDestinationPath: String?
        let resolvedDestinationPathBytes: Data?
        /// The staged or completed file at this checkpoint. Recovery refuses to
        /// touch a same-named replacement.
        let resolvedIdentity: FileIdentity?
        let updatedAt: Date

        init(
            state: StepState,
            resolvedDestinationPath: String?,
            resolvedDestinationPathBytes: Data? = nil,
            resolvedIdentity: FileIdentity?,
            updatedAt: Date
        ) {
            self.state = state
            self.resolvedDestinationPath = resolvedDestinationPath
            self.resolvedDestinationPathBytes =
                resolvedDestinationPathBytes
            self.resolvedIdentity = resolvedIdentity
            self.updatedAt = updatedAt
        }
    }

    private struct CommitRecord: Codable {
        let version: Int
        let operationID: String
        let planDigest: String
    }

    private enum ManipulatedPathRole {
        case source
        case readOnlySource
        case owned
    }

    private enum PlannedPathRole {
        case source
        case destination
        case temporary
    }

    final class Writer {
        let token: Token
        let plan: Plan
        private let stepsDirectory: URL
        private var operationLock: OperationLock?

        fileprivate init(
            token: Token,
            plan: Plan,
            operationLock: OperationLock
        ) {
            self.token = token
            self.plan = plan
            self.operationLock = operationLock
            stepsDirectory = token.directory.appendingPathComponent(
                "steps",
                isDirectory: true
            )
        }

        func temporaryURL(at index: Int) -> URL? {
            guard plan.files.indices.contains(index) else { return nil }
            return try? FileOperationJournal.plannedURL(
                for: plan.files[index],
                role: .temporary,
                planVersion: plan.version
            )
        }

        /// Called right before a Move rename: a same-named replacement or an
        /// in-place rewrite must never become the file Louppe moves.
        func requireUnchangedSource(at index: Int) throws {
            guard plan.files.indices.contains(index) else {
                throw JournalError.invalidFileIndex
            }
            let file = plan.files[index]
            try FileOperationJournal.requireIdentity(
                file.identity,
                at: FileOperationJournal.plannedURL(
                    for: file,
                    role: .source,
                    planVersion: plan.version
                ),
                includeStatusChange: true
            )
            if let expectedDigest = file.expectedSourceDigest {
                guard try FileOperationJournal.contentDigest(
                    at: FileOperationJournal.plannedURL(
                        for: file,
                        role: .source,
                        planVersion: plan.version
                    )
                ) == expectedDigest else {
                    throw JournalError.sourceChangedSinceScan(
                        try FileOperationJournal.plannedURL(
                            for: file,
                            role: .source,
                            planVersion: plan.version
                        )
                    )
                }
            }
        }

        func requirePreparedContent(at index: Int, fileURL: URL) throws {
            guard plan.files.indices.contains(index),
                  let expected = plan.files[index].preparedContentDigest,
                  try FileOperationJournal.contentDigest(at: fileURL)
                    == expected else {
                throw JournalError.sourceChangedSinceScan(fileURL)
            }
        }

        @discardableResult
        func requirePlannedIdentity(
            at index: Int,
            fileURL: URL,
            includeStatusChange: Bool = false
        ) throws -> FileIdentity {
            guard plan.files.indices.contains(index) else {
                throw JournalError.invalidFileIndex
            }
            return try FileOperationJournal.requireIdentity(
                plan.files[index].identity,
                at: fileURL,
                includeStatusChange: includeStatusChange
            )
        }

        func plannedIdentity(at index: Int) throws -> FileIdentity {
            guard plan.files.indices.contains(index) else {
                throw JournalError.invalidFileIndex
            }
            return plan.files[index].identity
        }

        func mark(
            _ state: StepState,
            fileAt index: Int,
            resolvedDestination: URL? = nil,
            identityAt identityURL: URL? = nil,
            expectedIdentity: FileIdentity? = nil,
            includeStatusChange: Bool = true
        ) throws {
            try DurableFileIO.atomicWrite(
                record(state, fileAt: index, resolvedDestination: resolvedDestination, identityAt: identityURL,
                       expectedIdentity: expectedIdentity, includeStatusChange: includeStatusChange),
                to: stateURL(at: index),
                // `started` authorizes the first change and `staged` the rename
                // to the final name, so neither may outrun its checkpoint. The
                // final commit's flush covers the other records, and recovery
                // can repeat them if they are lost.
                fullSync: state == .started || state == .staged,
                sharesFolderSync: true
            )
        }

        /// A checkpoint that takes effect, durably, in `commit(_:)`.
        struct PreparedMark { fileprivate let file: (temporary: URL, destination: URL) }

        /// `mark`, except that several files share one flush in `commit(_:)`.
        func prepareMark(
            _ state: StepState, fileAt index: Int, identityAt identityURL: URL? = nil,
            expectedIdentity: FileIdentity? = nil, includeStatusChange: Bool = true
        ) throws -> PreparedMark {
            PreparedMark(file: try DurableFileIO.prepareReplacement(
                record(state, fileAt: index, identityAt: identityURL,
                       expectedIdentity: expectedIdentity, includeStatusChange: includeStatusChange),
                for: stateURL(at: index)
            ))
        }

        /// How many marks, in order, are now durable, and why the next one isn't.
        func commit(_ marks: [PreparedMark]) throws -> (count: Int, failure: (any Error)?) {
            try DurableFileIO.replace(marks.map(\.file))
        }

        private func record(
            _ state: StepState,
            fileAt index: Int,
            resolvedDestination: URL? = nil,
            identityAt identityURL: URL?,
            expectedIdentity: FileIdentity?,
            includeStatusChange: Bool
        ) throws -> Data {
            guard plan.files.indices.contains(index) else {
                throw JournalError.invalidFileIndex
            }
            let resolvedIdentity: FileIdentity?
            if let identityURL {
                try FileOperationJournal.requireRegularEntry(at: identityURL)
                let current = try FileOperationJournal.captureIdentity(
                    at: identityURL
                )
                if let expectedIdentity,
                   !FileOperationJournal.identitiesMatch(
                    expected: expectedIdentity,
                    actual: current,
                    includeStatusChange: includeStatusChange
                   ) {
                    // A replacement that raced into place since the worker's
                    // check must not become operation-owned.
                    throw JournalError.sourceChangedSinceScan(identityURL)
                }
                resolvedIdentity = current
            } else {
                resolvedIdentity = nil
            }
            let resolvedPathBytes = try resolvedDestination.map {
                try FileOperationJournal.validatedPathBytes(for: $0)
            }
            let resolvedPath = try resolvedPathBytes.map {
                try FileOperationJournal.exactURL(
                    fromFileSystemPathBytes: $0
                ).path
            }
            return try Self.encoder.encode(StateRecord(
                state: state,
                resolvedDestinationPath: resolvedPath,
                resolvedDestinationPathBytes: resolvedPathBytes,
                resolvedIdentity: resolvedIdentity,
                updatedAt: Date()
            ))
        }

        /// With this marker, launch recovery removes a stale journal instead of
        /// undoing the completed operation. Retiring the operation, which comes
        /// next, makes the marker durable.
        func markCommitted() throws {
            let record = CommitRecord(
                version: 1,
                operationID: plan.operationID,
                planDigest: try FileOperationJournal.planDigest(
                    at: token.directory.appendingPathComponent("plan.json")
                )
            )
            try FileOperationJournal.writeAhead(
                FileOperationJournal.encoder.encode(record),
                to: token.directory.appendingPathComponent("committed")
            )
        }

        fileprivate func releaseOperationLock() {
            operationLock?.release()
            operationLock = nil
        }

        private func stateURL(at index: Int) -> URL {
            stepsDirectory.appendingPathComponent(
                String(format: "%08d.json", index)
            )
        }

        private static let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            return encoder
        }()
    }

    struct RecoveryReport: Equatable, Sendable {
        var discoveredOperations = 0
        var restoredOperations = 0
        var committedOperations = 0
        var unresolvedOperations = 0
        var restoredFiles = 0
        var preservedCopies = 0
        var preservedMoves = 0
        var removedPartialCopies = 0
        var unresolvedFiles = 0
        var operationLockUnavailable = false
        var unavailableVolumes: [String] = []
        var details: [String] = []

        var hasUnresolvedFiles: Bool { unresolvedFiles > 0 }
    }

    enum JournalError: LocalizedError {
        case invalidFileIndex
        case invalidFileSystemPath
        case missingFileIdentity(URL)
        case sourceChangedSinceScan(URL)
        case unsafePlan(URL)
        case corruptPlan(URL)
        case operationInUse
        case recoveryRequired
        case cannotInspectOperations(URL)
        case cannotLockOperations(Int32)

        var errorDescription: String? {
            switch self {
            case .invalidFileIndex:
                return L10n.text("The operation journal contains an invalid file index.")
            case .invalidFileSystemPath:
                return L10n.text("Louppe refused a filename whose exact filesystem representation could not be preserved safely.")
            case .missingFileIdentity(let url):
                return L10n.text("Louppe couldn't identify \(url.lastPathComponent) before starting the file operation.")
            case .sourceChangedSinceScan(let url):
                return L10n.text("\(url.lastPathComponent) changed after it was scanned. Rescan the folder before changing files.")
            case .unsafePlan:
                return L10n.text("Louppe refused an unsafe file-operation plan before changing any files.")
            case .corruptPlan:
                return L10n.text("An interrupted-operation journal is unreadable.")
            case .operationInUse:
                return L10n.text("Another Louppe process is currently changing files.")
            case .recoveryRequired:
                return L10n.text("An interrupted file operation must be recovered before another one can start.")
            case .cannotInspectOperations:
                return L10n.text("Louppe couldn't verify that its operation journal is clear.")
            case .cannotLockOperations(let code):
                return L10n.text("Louppe couldn't lock its operation journal (system error \(code)).")
            }
        }
    }

    static func start(
        kind: Kind,
        seeds: [Seed],
        directory rootOverride: URL? = nil
    ) throws -> Writer {
        let fm = FileManager()
        let root = rootOverride ?? defaultDirectory
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let operationLock = try OperationLock.acquire(in: root)
        cleanupRetiredOperations(in: root)
        guard try pendingOperationURLs(
            in: root,
            fileManager: fm
        ).isEmpty else {
            throw JournalError.recoveryRequired
        }

        let operationID = UUID().uuidString.lowercased()
        let creating = root.appendingPathComponent(
            "\(operationID).creating",
            isDirectory: true
        )
        let active = root.appendingPathComponent(
            "\(operationID).operation",
            isDirectory: true
        )
        try fm.createDirectory(
            at: creating.appendingPathComponent("steps", isDirectory: true),
            withIntermediateDirectories: true
        )

        do {
            let planVersion = seeds.contains {
                $0.role != .media
                    || $0.expectedSourceDigest != nil
                    || $0.preparedContentDigest != nil
            } ? 4 : 3
            let files = try seeds.enumerated().map { index, seed in
                let destination = seed.destination
                let temporary: URL?
                switch kind {
                case .exportCopy, .exportMove, .organizeSource,
                     .restoreOrganization, .renameSource, .restoreRename:
                    guard let destination else {
                        throw JournalError.unsafePlan(creating)
                    }
                    temporary = try temporaryURL(
                        beside: destination,
                        operationID: operationID,
                        fileIndex: index
                    )
                case .moveToTrash, .restoreFromTrash:
                    temporary = nil
                }
                try requireRegularEntry(at: seed.identityURL)
                let currentIdentity = try captureIdentity(at: seed.identityURL)
                if kind != .exportCopy,
                   seed.role != .preparedXMP,
                   try linkCount(at: seed.identityURL) != 1 {
                    // A directory entry with another hard link cannot be
                    // located unambiguously after a pre-checkpoint Trash or
                    // Move crash. Copy is non-mutating and remains safe.
                    throw JournalError.unsafePlan(creating)
                }
                if let expectedIdentity = seed.expectedIdentity,
                   !identitiesMatch(
                    expected: expectedIdentity,
                    actual: currentIdentity,
                    includeStatusChange: true
                   ) {
                    throw JournalError.sourceChangedSinceScan(seed.identityURL)
                }
                if let expectedDigest = seed.expectedSourceDigest,
                   try contentDigest(at: seed.identityURL) != expectedDigest {
                    throw JournalError.sourceChangedSinceScan(seed.identityURL)
                }
                if seed.role == .preparedXMP,
                   seed.preparedContentDigest?.count != 32 {
                    throw JournalError.unsafePlan(creating)
                }
                let sourcePathBytes = try validatedPathBytes(
                    for: seed.source
                )
                let destinationPathBytes = try destination.map {
                    try validatedPathBytes(for: $0)
                }
                let temporaryPathBytes = try temporary.map {
                    try validatedPathBytes(for: $0)
                }
                return PlannedFile(
                    itemID: seed.itemID,
                    sourcePath: seed.source.path,
                    destinationPath: destination?.path,
                    temporaryPath: temporary?.path,
                    identity: seed.expectedIdentity ?? currentIdentity,
                    sourcePathBytes: sourcePathBytes,
                    destinationPathBytes: destinationPathBytes,
                    temporaryPathBytes: temporaryPathBytes,
                    role: planVersion >= 4 ? seed.role : nil,
                    expectedSourceDigest: seed.expectedSourceDigest,
                    preparedContentDigest: seed.preparedContentDigest
                )
            }
            let plan = Plan(
                version: planVersion,
                operationID: operationID,
                kind: kind,
                createdAt: Date(),
                files: files
            )
            do {
                try validatePlan(plan, at: creating)
            } catch {
                throw JournalError.unsafePlan(creating)
            }
            let encodedPlan = try encoder.encode(plan)
            guard encodedPlan.count <= maximumPlanBytes else {
                throw JournalError.unsafePlan(creating)
            }
            try writeAhead(encodedPlan, to: creating.appendingPathComponent("plan.json"))
            // The completed plan becomes discoverable in one rename, and this
            // flush covers both.
            try fm.moveItem(at: creating, to: active)
            try DurableFileIO.syncRenameDirectories(
                from: creating,
                to: active
            )
            return Writer(
                token: Token(operationID: operationID, directory: active),
                plan: plan,
                operationLock: operationLock
            )
        } catch {
            if fm.fileExists(atPath: active.path) {
                // The plan is visible but its folder flush failed. Force
                // recovery: an ordinary failure would let a second operation
                // start over active evidence.
                throw JournalError.recoveryRequired
            }
            try? fm.removeItem(at: creating)
            throw error
        }
    }

    /// Writes a file of the operation that has to be durable before a rename that
    /// follows. On APFS it is only kept ahead of that rename, whose own full
    /// flush then covers both.
    private static func writeAhead(_ data: Data, to url: URL) throws {
        guard DurableFileIO.apfsVolume(of: url.deletingLastPathComponent()) != nil else {
            return try DurableFileIO.atomicWrite(data, to: url, fullSync: true)
        }
        let result = try DurableFileIO.replace([DurableFileIO.prepareReplacement(data, for: url)], flushes: false)
        if let failure = result.failure { throw failure }
    }

    /// Removes an operation from the active recovery namespace in one rename.
    /// Recursive deletion happens only after the parent directory has durably
    /// recorded the `.retired` name, so a crash can never leave an active
    /// journal with its plan or commit marker partially dismantled.
    static func remove(_ token: Token) throws {
        let active = token.directory.standardizedFileURL
        guard UUID(uuidString: token.operationID) != nil,
              token.operationID == token.operationID.lowercased(),
              active.lastPathComponent == "\(token.operationID).operation" else {
            throw JournalError.corruptPlan(active)
        }
        let root = active.deletingLastPathComponent()
        let retired = root.appendingPathComponent(
            "\(token.operationID)-\(UUID().uuidString.lowercased()).retired",
            isDirectory: true
        )
        try DurableFileIO.atomicExclusiveRename(
            from: active,
            to: retired
        )
        try DurableFileIO.syncRenameDirectories(
            from: active,
            to: retired
        )
        cleanupRetiredOperation(at: retired)
    }

    private static func cleanupRetiredOperations(in root: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in contents where isRetiredOperationURL(url) {
            cleanupRetiredOperation(at: url)
        }
    }

    private static func cleanupRetiredOperation(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            _ = try? DurableFileIO.syncRemoval(of: url, fullSync: false)
        } catch {
            // Retried later. `.retired` already keeps recovery away from it.
        }
    }

    /// Seals an operation whose files are consistent. If the committed marker
    /// can't be written, the journal stays active: it is the only evidence left
    /// to reconcile the operation.
    @discardableResult
    static func finalize(
        _ writer: Writer,
        operationIsConsistent: Bool
    ) -> Bool {
        defer { writer.releaseOperationLock() }
        guard operationIsConsistent else { return true }
        do {
            try writer.markCommitted()
            do { try remove(writer.token) } catch {
                // Recovery removes a committed journal and keeps its result, but
                // the flush that would have sealed the marker didn't happen.
                try DurableFileIO.syncDirectory(writer.token.directory, fullSync: true)
            }
            return true
        } catch {
            return false
        }
    }

    /// Photos staging retirement shares the journal's nonblocking authority.
    /// Decode one bounded plan at a time; any uncertainty aborts the entire
    /// pass before the synchronous cleanup callback can delete a batch.
    static func withUnreferencedPhotosBatches(
        _ candidates: [URL], directory rootOverride: URL? = nil,
        cleanup: ([URL]) throws -> Void
    ) throws {
        let root = rootOverride ?? defaultDirectory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let operationLock = try OperationLock.acquire(in: root, photosCleanup: true)
        defer { operationLock.release() }
        let roots = try candidates.map { url in
            let bytes = try validatedPathBytes(for: url)
            return (url, bytes, try resolvedFileSystemPathBytes(bytes))
        }
        var referenced = Set<Int>()
        for operation in try pendingOperationURLs(in: root, fileManager: .default) {
            let plan = try decodePlan(at: operation)
            for file in plan.files {
                for role in [PlannedPathRole.source, .destination, .temporary] {
                    if role == .destination && file.destinationPath == nil { continue }
                    if role == .temporary && file.temporaryPath == nil { continue }
                    let url = try plannedURL(for: file, role: role, planVersion: plan.version)
                    let bytes = try validatedPathBytes(for: url)
                    let resolved = try resolvedFileSystemPathBytes(bytes)
                    for (index, candidate) in roots.enumerated() {
                        if XMPExactFileSystemPath.relativeBytes(of: bytes, under: candidate.1) != nil
                            || XMPExactFileSystemPath.relativeBytes(of: resolved, under: candidate.2) != nil {
                            referenced.insert(index)
                        }
                    }
                }
            }
        }
        try cleanup(roots.enumerated().compactMap { referenced.contains($0.offset) ? nil : $0.element.0 })
    }

#if LOUPPE_TEST_SEAMS
    static func photosCleanupWaiterCountForTesting(directory: URL) throws -> Int {
        try OperationLock.photosCleanupWaiterCount(in: directory)
    }
#endif

    static func hasPendingOperations(directory rootOverride: URL? = nil) -> Bool {
        let root = rootOverride ?? defaultDirectory
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return false }
        do {
            return try !pendingOperationURLs(
                in: root,
                fileManager: fm
            ).isEmpty
        } catch {
            // Uncertainty must start visible recovery, never mean “no journal”.
            return true
        }
    }

    static func errorRequiresRecovery(_ error: Error) -> Bool {
        guard let journalError = error as? JournalError else { return false }
        switch journalError {
        case .operationInUse,
             .recoveryRequired,
             .cannotInspectOperations,
             .cannotLockOperations,
             .corruptPlan:
            return true
        case .invalidFileIndex,
             .invalidFileSystemPath,
             .missingFileIdentity,
             .sourceChangedSinceScan,
             .unsafePlan:
            return false
        }
    }

    /// Reconciles every *active* operation without overwriting an existing
    /// path. Move restores its conservative source state, Copy keeps every
    /// identity-verified staged or completed destination, and an intentional
    /// Clean Up accepts the files exactly where they are. Only explicit Trash
    /// undo recovery moves a trashed file back to its source path.
    static func recoverPendingOperations(
        directory rootOverride: URL? = nil
    ) -> RecoveryReport {
        let root = rootOverride ?? defaultDirectory
        let fm = FileManager()
        var report = RecoveryReport()
        guard fm.fileExists(atPath: root.path) else { return report }
        let operationLock: OperationLock
        do {
            operationLock = try OperationLock.acquire(in: root)
        } catch {
            if case JournalError.operationInUse = error {
                report.operationLockUnavailable = true
            }
            report.unresolvedOperations = 1
            report.unresolvedFiles = 1
            report.details.append(error.localizedDescription)
            return report
        }
        defer { operationLock.release() }
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            )
        } catch {
            report.unresolvedOperations = 1
            report.unresolvedFiles = 1
            report.details.append(
                JournalError.cannotInspectOperations(root)
                    .localizedDescription
            )
            return report
        }

        // A `.creating` operation never started.
        for url in contents where isOperationURL(url, pathExtension: "creating") {
            try? fm.removeItem(at: url)
        }
        for url in contents where isRetiredOperationURL(url) {
            cleanupRetiredOperation(at: url)
        }

        for operationURL in contents
            .filter({ isOperationURL($0, pathExtension: "operation") })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            report.discoveredOperations += 1
            do {
                let plan = try decodePlan(at: operationURL)
                let committedURL = operationURL
                    .appendingPathComponent("committed")
                if fm.fileExists(atPath: committedURL.path) {
                    try validateCommit(at: committedURL, for: plan)
                    try remove(Token(
                        operationID: plan.operationID,
                        directory: operationURL
                    ))
                    report.committedOperations += 1
                    continue
                }

                if plan.kind == .moveToTrash {
                    let ambiguousPairFiles = ambiguousTrashPairFileCount(
                        plan: plan,
                        operationURL: operationURL
                    )
                    if ambiguousPairFiles > 0 {
                        report.unresolvedOperations += 1
                        report.unresolvedFiles += ambiguousPairFiles
                        report.details.append(
                            L10n.text("A paired Trash action stopped between its files. Louppe left every file where it is.")
                        )
                        continue
                    }
                }

                let completedMoveItemIDs: Set<String>
                if plan.kind.isAtomicMove {
                    let grouped = Dictionary(
                        grouping: plan.files.indices,
                        by: { plan.files[$0].itemID }
                    )
                    completedMoveItemIDs = Set(grouped.compactMap {
                        itemID, indices in
                        indices.allSatisfy {
                            readState(at: operationURL, index: $0)?.state
                                == .completed
                        } ? itemID : nil
                    })
                } else {
                    completedMoveItemIDs = []
                }

                var operationUnresolved = 0
                for index in plan.files.indices {
                    let state = readState(
                        at: operationURL,
                        index: index
                    )
                    do {
                        let result = try recover(
                            plan.files[index],
                            kind: plan.kind,
                            state: state,
                            operationID: plan.operationID,
                            fileIndex: index,
                            planVersion: plan.version,
                            preserveCompletedMove:
                                completedMoveItemIDs.contains(
                                    plan.files[index].itemID
                                )
                        )
                        report.restoredFiles += result.restoredFiles
                        report.preservedCopies += result.preservedCopies
                        report.preservedMoves += result.preservedMoves
                        report.removedPartialCopies += result.removedCopies
                    } catch {
                        operationUnresolved += 1
                        report.details.append(error.localizedDescription)
                        let volume = plan.files[index].identity.volumeRootPath
                        if !fm.fileExists(atPath: volume),
                           !report.unavailableVolumes.contains(volume) {
                            report.unavailableVolumes.append(volume)
                        }
                    }
                }

                if operationUnresolved == 0 {
                    try remove(Token(
                        operationID: plan.operationID,
                        directory: operationURL
                    ))
                    report.restoredOperations += 1
                } else {
                    report.unresolvedOperations += 1
                    report.unresolvedFiles += operationUnresolved
                }
            } catch {
                report.unresolvedOperations += 1
                report.unresolvedFiles += 1
                report.details.append(error.localizedDescription)
            }
        }
        return report
    }

    /// The photographer's way out of a permanently ambiguous or corrupt journal.
    /// It never decodes a plan and never reads, moves or removes a photo.
    static func keepFilesAsTheyAreAndForgetPendingOperations(
        directory rootOverride: URL? = nil
    ) -> RecoveryReport {
        let root = rootOverride ?? defaultDirectory
        let fm = FileManager()
        var report = RecoveryReport()
        guard fm.fileExists(atPath: root.path) else { return report }

        let operationLock: OperationLock
        do {
            operationLock = try OperationLock.acquire(in: root)
        } catch {
            if case JournalError.operationInUse = error {
                report.operationLockUnavailable = true
            }
            report.unresolvedOperations = 1
            report.unresolvedFiles = 1
            report.details = [error.localizedDescription]
            return report
        }
        defer { operationLock.release() }

        let operations: [URL]
        do {
            operations = try pendingOperationURLs(in: root, fileManager: fm)
        } catch {
            report.unresolvedOperations = 1
            report.unresolvedFiles = 1
            report.details = [error.localizedDescription]
            return report
        }

        for operation in operations {
            report.discoveredOperations += 1
            do {
                let operationID = operation.deletingPathExtension()
                    .lastPathComponent
                let forgotten = root.appendingPathComponent(
                    "\(operationID)-\(UUID().uuidString.lowercased()).forgotten",
                    isDirectory: true
                )
                try DurableFileIO.atomicExclusiveRename(
                    from: operation,
                    to: forgotten
                )
                try DurableFileIO.syncRenameDirectories(
                    from: operation,
                    to: forgotten
                )
                // Nothing is deleted: a corrupt record could hold an entry that
                // Louppe can't prove to be journal metadata.
                report.restoredOperations += 1
            } catch {
                report.unresolvedOperations += 1
                report.unresolvedFiles += 1
                report.details.append(error.localizedDescription)
            }
        }
        return report
    }

    private struct RecoveredFileCounts {
        var restoredFiles = 0
        var preservedCopies = 0
        var preservedMoves = 0
        var removedCopies = 0
    }

    private static func recover(
        _ file: PlannedFile,
        kind: Kind,
        state: StateRecord?,
        operationID: String,
        fileIndex: Int,
        planVersion: Int,
        preserveCompletedMove: Bool
    ) throws -> RecoveredFileCounts {
        let role = file.effectiveRole
        // The photographer chose to trash these files. Recovery must not reverse
        // that, search the Trash for an inode, or guess whether it was emptied
        // since. Retiring the journal accepts the files as they are.
        if kind == .moveToTrash, role != .preparedXMP { return RecoveredFileCounts() }
        if kind == .restoreFromTrash, role != .preparedXMP {
            return try recoverTrashRestore(file, planVersion: planVersion)
        }
        let step = try RecoveryStep(
            file,
            kind: kind,
            state: state,
            operationID: operationID,
            fileIndex: fileIndex,
            planVersion: planVersion
        )
        switch role {
        case .preparedXMP:
            return kind.isAtomicMove && !preserveCompletedMove
                ? try step.rollbackPreparedMoveCopy()
                : try step.recoverPreparedCopy()
        case .retiredXMPSource where kind.isAtomicMove && preserveCompletedMove:
            return try step.finishRetiringXMPSource()
        case .media, .applicationXMP, .retiredXMPSource:
            return kind.isAtomicMove
                ? try step.recoverMove(preserveDestination: preserveCompletedMove)
                : try step.recoverCopy()
        }
    }

    /// One file of an interrupted operation that has a temporary and a final name.
    private struct RecoveryStep {
        let file: PlannedFile
        let state: StateRecord?
        let source: URL
        let temporary: URL
        let destination: URL
        let sync: DurableFileIO.DirectorySyncPolicy
        let rename: DurableFileIO.NoOverwriteRenameStrategy

        init(
            _ file: PlannedFile,
            kind: Kind,
            state: StateRecord?,
            operationID: String,
            fileIndex: Int,
            planVersion: Int
        ) throws {
            func url(_ role: PlannedPathRole) throws -> URL {
                try plannedURL(for: file, role: role, planVersion: planVersion)
            }
            self.file = file
            self.state = state
            source = try url(.source)
            temporary = try url(.temporary)
            destination = try url(.destination)
            guard exactPathsEqual(temporary, try temporaryURL(
                beside: destination, operationID: operationID, fileIndex: fileIndex
            )) else {
                throw RecoveryError.unsafeTemporaryPath(temporary)
            }
            let safety = organizationStorageSafety(kind: kind, file: file)
            sync = safety?.directorySyncPolicy ?? .required
            rename = safety?.noOverwriteRenameStrategy ?? .exclusivePOSIX
        }

        /// The file at either reserved path. Two are ambiguous, so neither is touched.
        private func ownedFile(reportedAs name: URL) throws -> URL? {
            let found = [temporary, destination].filter(isOccupiedOrUnknown)
            guard found.count <= 1 else {
                throw RecoveryError.multipleRecoveryCandidates(name)
            }
            return found.first
        }

        private func isTemporary(_ url: URL) -> Bool { exactPathsEqual(url, temporary) }

        private func requireSourceDigest(at url: URL) throws {
            if let expected = file.expectedSourceDigest, try contentDigest(at: url) != expected {
                throw RecoveryError.unverifiedOwnedFile(url)
            }
        }

        func rollbackPreparedMoveCopy() throws -> RecoveredFileCounts {
            guard let copy = try ownedFile(reportedAs: destination) else {
                return RecoveredFileCounts()
            }
            // Copy may keep a complete generated packet that has no recorded
            // identity. Move rollback must never delete one by name and digest alone.
            guard let state, state.state != .rolledBack, let recorded = state.resolvedIdentity else {
                throw RecoveryError.unverifiedOwnedFile(copy)
            }
            let identity = try requireIdentity(recorded, at: copy)
            // A failed write records its partial file as started, so that one
            // need not be complete.
            if state.state != .started,
               try contentDigest(at: copy) != file.preparedContentDigest {
                throw RecoveryError.unverifiedOwnedFile(copy)
            }
            return try removePartialCopy(copy, identity: identity)
        }

        func recoverPreparedCopy() throws -> RecoveredFileCounts {
            guard let copy = try ownedFile(reportedAs: source) else {
                return RecoveredFileCounts()
            }
            guard let state, state.state != .rolledBack else {
                throw RecoveryError.unverifiedOwnedFile(copy)
            }
            let recorded = try state.resolvedIdentity.map { try requireIdentity($0, at: copy) }
            let identity = try recorded ?? captureIdentity(at: copy)
            guard try contentDigest(at: copy) == file.preparedContentDigest else {
                guard state.state == .started, recorded != nil else {
                    throw RecoveryError.unverifiedOwnedFile(copy)
                }
                return try removePartialCopy(copy, identity: identity)
            }
            // Before the staged identity exists, only the operation's own
            // temporary may be adopted, because its bytes match the plan's digest.
            guard state.state == .started ? isTemporary(copy) : recorded != nil else {
                throw RecoveryError.unverifiedOwnedFile(copy)
            }
            try requireIdentity(identity, at: copy)
            if isTemporary(copy) {
                try DurableFileIO.syncFile(at: temporary)
                try DurableFileIO.atomicExclusiveRename(from: temporary, to: destination)
                try DurableFileIO.syncRenameDirectories(from: temporary, to: destination)
            }
            guard try contentDigest(at: destination) == file.preparedContentDigest else {
                throw RecoveryError.unverifiedOwnedFile(destination)
            }
            return RecoveredFileCounts(preservedCopies: 1)
        }

        /// The photo's Move finished, so its old packet goes, unless another
        /// photo may still own it.
        func finishRetiringXMPSource() throws -> RecoveredFileCounts {
            let sourceExists = isOccupiedOrUnknown(source)
            let retired = try ownedFile(reportedAs: source)
            guard !sourceExists || retired == nil else {
                throw RecoveryError.multipleRecoveryCandidates(source)
            }
            guard state?.state == .completed else {
                throw RecoveryError.unverifiedOwnedFile(source)
            }
            let expected = state?.resolvedIdentity ?? file.identity
            if try XMPFamilyMembership.retainPacketIfOwned(
                packet: XMPExactFileSystemPath(url: source), artifact: retired,
                identity: expected, digest: file.expectedSourceDigest) {
                return RecoveredFileCounts()
            }
            if sourceExists {
                try requireIdentity(file.identity, at: source)
                try requireSourceDigest(at: source)
                try DurableFileIO.atomicExclusiveRename(from: source, to: destination)
                try DurableFileIO.syncRenameDirectories(from: source, to: destination)
            }
            guard let artifact = sourceExists ? destination : retired else {
                // The worker or an earlier recovery already retired it.
                return RecoveredFileCounts()
            }
            // A crash during this cleanup can leave the packet at either
            // reserved name.
            let current = try requireIdentity(expected, at: artifact)
            try requireSourceDigest(at: artifact)
            if try XMPFamilyMembership.retainPacketIfOwned(
                packet: XMPExactFileSystemPath(url: source), artifact: artifact,
                identity: current, digest: file.expectedSourceDigest) {
                return RecoveredFileCounts()
            }
            _ = try removePartialCopy(artifact, identity: current)
            // A finished Move, not a failed copy to report.
            return RecoveredFileCounts()
        }

        func recoverCopy() throws -> RecoveredFileCounts {
            guard let copy = try ownedFile(reportedAs: source) else {
                return RecoveredFileCounts()
            }
            let recorded = try state?.resolvedIdentity.map { try requireIdentity($0, at: copy) }
            let identity = try recorded ?? captureIdentity(at: copy)
            switch state?.state {
            case .started:
                // Louppe may have died between the copy and its staged checkpoint.
                // The reserved path alone doesn't prove ownership; the unchanged
                // original and a full byte comparison do.
                guard recorded != nil || isTemporary(copy) else {
                    throw RecoveryError.unverifiedOwnedFile(copy)
                }
                // A failed copy call can still have written the entire file.
                if !completedCopyMatchesSource(copy, identity: identity) {
                    guard recorded != nil else {
                        throw RecoveryError.unverifiedOwnedFile(copy)
                    }
                    try setLock(0, onCopy: copy, identity: identity)
                    return try removePartialCopy(copy, identity: identity)
                }
            case .staged, .completed:
                // A staged copy was flushed and verified against its source, so it
                // is kept even if that source is gone by now. The recorded identity,
                // not the temporary name, proves that it is ours.
                guard recorded != nil else {
                    throw RecoveryError.unverifiedOwnedFile(copy)
                }
            case .rolledBack, nil:
                throw RecoveryError.unverifiedOwnedFile(copy)
            }
            try requireIdentity(identity, at: copy)

            if isTemporary(copy) {
                // Flushed before its checkpoint already, but an older version's
                // recovery may have moved a completed copy back to this name.
                let lock = try setLock(0, onCopy: temporary, identity: identity)
                try DurableFileIO.syncFile(at: temporary)
                try DurableFileIO.atomicExclusiveRename(from: temporary, to: destination)
                try DurableFileIO.syncRenameDirectories(from: temporary, to: destination)
                if lock != 0 { _ = try? setLock(lock, onCopy: destination, identity: identity) }
            } else if state?.state == .staged {
                // The rename may have outrun its folder flush or checkpoint.
                try DurableFileIO.syncFile(at: destination)
                try DurableFileIO.syncDirectory(
                    destination.deletingLastPathComponent(),
                    fullSync: true
                )
            }
            try requireIdentity(identity, at: destination)
            return RecoveredFileCounts(preservedCopies: 1)
        }

        private func completedCopyMatchesSource(_ copy: URL, identity: FileIdentity) -> Bool {
            do {
                try requireIdentity(file.identity, at: source, includeStatusChange: true)
                guard contentsEqual(source, copy) else { return false }
                // Again after the long read, so no replacement can be accepted.
                try requireIdentity(file.identity, at: source, includeStatusChange: true)
                try requireIdentity(identity, at: copy)
                return true
            } catch {
                return false
            }
        }

        /// Deletes only the exact file that the checkpoint recorded.
        private func removePartialCopy(
            _ copy: URL,
            identity: FileIdentity
        ) throws -> RecoveredFileCounts {
            let reserved = isTemporary(copy) ? destination : temporary
            try FileRetirement.retireOwnedCopy(copy, via: reserved, identity: identity)
            guard !isOccupiedOrUnknown(copy), !isOccupiedOrUnknown(reserved) else {
                throw RecoveryError.unverifiedOwnedFile(reserved)
            }
            return RecoveredFileCounts(removedCopies: 1)
        }

        func recoverMove(preserveDestination: Bool) throws -> RecoveredFileCounts {
            let sourceExists = isOccupiedOrUnknown(source)
            let moved = try ownedFile(reportedAs: source)

            if preserveDestination {
                if sourceExists {
                    // The worker may have rolled back after the final checkpoint.
                    // Accept that, but never remove a second location.
                    guard moved == nil else {
                        throw RecoveryError.bothLocationsExist(source)
                    }
                    try requireIdentity(file.identity, at: source)
                    try syncRestoredFolders()
                    return RecoveredFileCounts()
                }
                guard let moved, !isTemporary(moved) else {
                    throw RecoveryError.missingMovedFile(source)
                }
                try requireIdentity(movedFileIdentity(at: moved), at: moved)
                return RecoveredFileCounts(preservedMoves: 1)
            }

            if sourceExists {
                // A same-named replacement doesn't prove that the move rolled back:
                // check the original before deleting anything elsewhere. A rollback
                // changes its ctime, so that is left out.
                let sourceIdentity = try requireIdentity(file.identity, at: source)
                if let moved {
                    try removeDuplicate(at: moved, sourceIdentity: sourceIdentity)
                }
                try syncRestoredFolders()
                return RecoveredFileCounts()
            }

            guard let moved else {
                // The worker already brought it home and recorded that; the folder
                // itself was moved.
                if state?.state == .rolledBack { return RecoveredFileCounts() }
                throw RecoveryError.missingMovedFile(source)
            }
            try FileRetirement.bringHome(
                moved,
                to: source,
                identity: movedFileIdentity(at: moved),
                creatingFolder: true,
                flushing: .both,
                rename: rename,
                sync: sync
            )
            return RecoveredFileCounts(restoredFiles: 1)
        }

        /// The original is home and a second file has a reserved name. It goes
        /// only if it is the recorded file with the same bytes.
        private func removeDuplicate(at url: URL, sourceIdentity: FileIdentity) throws {
            func requireUnchanged(_ identity: FileIdentity, at other: URL) throws {
                try requireIdentity(sourceIdentity, at: source, includeStatusChange: true)
                try requireIdentity(identity, at: other, includeStatusChange: true)
            }
            let identity = try requireIdentity(movedFileIdentity(at: url), at: url)
            guard contentsEqual(source, url) else {
                throw RecoveryError.contentMismatch(source, url)
            }
            try requireUnchanged(identity, at: url)
            let reserved = isTemporary(url) ? destination : temporary
            try FileRetirement.retireOwnedCopy(
                url, via: reserved, identity: identity, rename: rename, sync: sync
            ) { retired in
                guard contentsEqual(source, reserved) else {
                    throw RecoveryError.contentMismatch(source, reserved)
                }
                try requireUnchanged(retired, at: reserved)
            }
        }

        private func movedFileIdentity(at url: URL) throws -> FileIdentity {
            // Before the staged checkpoint, the plan can only prove a same-volume
            // move to the reserved temporary path.
            if state?.state == .started, isTemporary(url) {
                return file.identity
            }
            // A cross-volume move creates a new identity, and its checkpoint is the
            // proof from then on.
            if state?.state == .staged || state?.state == .completed,
               let identity = state?.resolvedIdentity {
                return identity
            }
            throw RecoveryError.unverifiedOwnedFile(url)
        }

        /// An earlier restore may have renamed the file home, then failed a
        /// directory flush. Its current name proves identity, not durability.
        /// Repeat both sides before retiring recovery; an unstarted record need
        /// not have created its planned destination directories yet.
        private func syncRestoredFolders() throws {
            var synced = Set<Data>()
            for (index, location) in ([source] + (state == nil ? [] : [temporary, destination])).enumerated() {
                var parent = try XMPExactFileSystemPath(url: location).parent
                while synced.insert(parent.bytes).inserted {
                    do {
                        try DurableFileIO.syncDirectory(parent.url, fullSync: true, policy: sync)
                        break
                    } catch DurableFileIO.IOError.system(_, _, let code) where index > 0 && code == ENOENT {
                        // An empty former destination may have been removed after
                        // rollback. Persist its absence in the nearest surviving
                        // ancestor; permission errors and redirected paths still fail.
                        let ancestor = parent.parent
                        guard ancestor.bytes != parent.bytes else { throw POSIXError(.ENOENT) }
                        parent = ancestor
                    }
                }
            }
        }
    }

    /// A single trashed file can be accepted in any crash state. If Louppe
    /// stopped between the files of a RAW+JPEG photo, the journal stays as
    /// nonblocking attention, so the photographer can look or keep the files.
    private static func ambiguousTrashPairFileCount(
        plan: Plan,
        operationURL: URL
    ) -> Int {
        let grouped = Dictionary(
            grouping: plan.files.indices,
            by: { plan.files[$0].itemID }
        )
        return grouped.values.reduce(into: 0) { count, indices in
            guard indices.count > 1 else { return }
            var states: [StepState?] = []
            var hasUnreadableState = false
            for index in indices {
                let stateURL = operationURL
                    .appendingPathComponent("steps", isDirectory: true)
                    .appendingPathComponent(String(format: "%08d.json", index))
                let state = readState(at: operationURL, index: index)
                if isOccupiedOrUnknown(stateURL), state == nil {
                    hasUnreadableState = true
                }
                states.append(state?.state)
            }
            let allCompleted = states.allSatisfy { $0 == .completed }
            let allUntouched = states.allSatisfy {
                $0 == nil || $0 == .rolledBack
            }
            if hasUnreadableState || (!allCompleted && !allUntouched) {
                count += indices.count
            }
        }
    }

    private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// A copy of a locked photo is locked as well, as in Finder, and nothing can
    /// rename or remove a locked file. Copy and recovery take the lock off (0)
    /// while they handle the file and put it back last. Only the exact file in
    /// `identity` is changed. Returns the lock it had.
    @discardableResult
    static func setLock(_ lock: UInt32, onCopy url: URL, identity: FileIdentity) throws -> UInt32 {
        let named = try DurableFileIO.requiredStatus(of: url, operation: "inspect copy")
        guard named.st_flags & lockFlags != lock else { return lock }
        let descriptor = url.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw POSIXError.last }
        defer { Darwin.close(descriptor) }
        try requireIdentity(identity, at: url)
        var opened = Darwin.stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
              UInt64(opened.st_ino) == identity.fileNumber else { throw POSIXError(.ESTALE) }
        guard fchflags(descriptor, opened.st_flags & ~lockFlags | lock) == 0 else {
            throw POSIXError.last
        }
        return opened.st_flags & lockFlags
    }

    /// How the source's volume syncs and renames; nil for kinds that don't
    /// reorganize the source.
    private static func organizationStorageSafety(
        kind: Kind,
        file: PlannedFile
    ) -> SourceOrganizationStorageSafety? {
        guard kind == .organizeSource || kind == .restoreOrganization
                || kind == .renameSource || kind == .restoreRename else {
            return nil
        }
        return SourceOrganizationStorageSafety.detect(at: URL(
            fileURLWithPath: file.identity.volumeRootPath,
            isDirectory: true
        ))
    }

    private static func recoverTrashRestore(
        _ file: PlannedFile,
        planVersion: Int
    ) throws -> RecoveredFileCounts {
        let source = try plannedURL(
            for: file,
            role: .source,
            planVersion: planVersion
        )
        let trash = try plannedURL(
            for: file,
            role: .destination,
            planVersion: planVersion
        )
        let sourceExists = isOccupiedOrUnknown(source)
        let trashExists = isOccupiedOrUnknown(trash)
        if sourceExists && trashExists {
            throw RecoveryError.bothLocationsExist(source)
        }
        if sourceExists {
            guard try linkCount(at: source) == 1 else {
                throw RecoveryError.unverifiedOwnedFile(source)
            }
            try requireIdentity(file.identity, at: source)
            // An earlier attempt may have renamed it home and then failed the
            // folder flush.
            try DurableFileIO.syncDirectory(
                source.deletingLastPathComponent(),
                fullSync: true
            )
            return RecoveredFileCounts()
        }
        guard trashExists else { throw RecoveryError.missingTrashedFile(source) }
        guard try linkCount(at: trash) == 1 else {
            throw RecoveryError.unverifiedOwnedFile(trash)
        }
        try FileRetirement.bringHome(
            trash,
            to: source,
            identity: file.identity,
            creatingFolder: true,
            flushing: .originalOnly
        )
        return RecoveredFileCounts(restoredFiles: 1)
    }

    /// Returns the identity the file has now.
    @discardableResult
    static func requireIdentity(
        _ expected: FileIdentity,
        at url: URL,
        includeStatusChange: Bool = false
    ) throws -> FileIdentity {
        let actual = try captureIdentity(at: url)
        guard identitiesMatch(
            expected: expected,
            actual: actual,
            includeStatusChange: includeStatusChange
        ) else {
            throw RecoveryError.unverifiedOwnedFile(url)
        }
        return actual
    }

    static func identitiesMatch(
        expected: FileIdentity,
        actual: FileIdentity,
        includeStatusChange: Bool
    ) -> Bool {
        let volumeMatches: Bool
        if let expectedUUID = expected.volumeUUIDString {
            volumeMatches = actual.volumeUUIDString == expectedUUID
        } else {
            volumeMatches = actual.volumeRootPath == expected.volumeRootPath
                && actual.systemNumber == expected.systemNumber
        }
        return volumeMatches
            && actual.fileNumber == expected.fileNumber
            && (expected.logicalSize.map { actual.logicalSize == $0 } ?? true)
            && (
                expected.modificationTime.map {
                    actual.modificationTime == $0
                } ?? true
            )
            && (expected.birthTime.map { actual.birthTime == $0 } ?? true)
            && (
                !includeStatusChange
                    || (
                        expected.statusChangeTime.map {
                            actual.statusChangeTime == $0
                        } ?? true
                    )
            )
    }

    private static func pendingOperationURLs(
        in root: URL,
        fileManager: FileManager
    ) throws -> [URL] {
        do {
            return try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            ).filter({ isOperationURL($0, pathExtension: "operation") })
        } catch {
            throw JournalError.cannotInspectOperations(root)
        }
    }

    /// `<lowercase UUID>.<pathExtension>`: "creating" while its plan is being
    /// written, then "operation".
    private static func isOperationURL(
        _ url: URL,
        pathExtension: String
    ) -> Bool {
        guard url.pathExtension == pathExtension else { return false }
        let operationID = url.deletingPathExtension().lastPathComponent
        return UUID(uuidString: operationID) != nil
            && operationID == operationID.lowercased()
    }

    private static func isRetiredOperationURL(_ url: URL) -> Bool {
        guard url.pathExtension == "retired" else { return false }
        let name = url.deletingPathExtension().lastPathComponent
        guard name.utf8.count == 73 else { return false }
        let separator = name.index(name.startIndex, offsetBy: 36)
        guard name[separator] == "-" else { return false }
        let operationID = String(name[..<separator])
        let retirementID = String(name[name.index(after: separator)...])
        return UUID(uuidString: operationID) != nil
            && UUID(uuidString: retirementID) != nil
            && name == name.lowercased()
    }

    /// Captures the same physical-file identity used by operation plans.
    /// FolderScanner supplies already-prefetched volume facts to avoid a
    /// mounted-volume lookup for every media file.
    static func captureIdentity(
        at url: URL,
        volumeRoot: URL? = nil,
        volumeUUIDString: String? = nil
    ) throws -> FileIdentity {
        guard let info = try? DurableFileIO.status(of: url) else {
            throw JournalError.missingFileIdentity(url)
        }
        // The scanner already knows both facts.
        let resourceValues: URLResourceValues?
        if volumeRoot != nil, volumeUUIDString != nil {
            resourceValues = nil
        } else {
            resourceValues = try? url.resourceValues(forKeys: [
                .volumeURLKey,
                .volumeUUIDStringKey,
            ])
        }
        // The mounted-volume scan needs a FileManager only as a last resort.
        guard let volume = volumeRoot
                ?? resourceValues?.volume
                ?? Self.volumeRoot(containing: url, fileManager: FileManager()) else {
            throw JournalError.missingFileIdentity(url)
        }
        return identity(
            from: info,
            volumeRootPath: volume.standardizedFileURL.path,
            volumeUUIDString: volumeUUIDString ?? resourceValues?.volumeUUIDString
        )
    }

    /// Opening-barrier variant: one `lstat`, with the volume taken from a
    /// per-pass lookup memoized by device number. Produces the same identity
    /// as `captureIdentity(at:)`; a failed lookup falls back to it.
    static func captureIdentity(at url: URL, volumes: VolumeLookup) throws -> FileIdentity {
        guard let info = try? DurableFileIO.status(of: url) else {
            throw JournalError.missingFileIdentity(url)
        }
        guard let volume = volumes.volume(device: info.st_dev, containing: url) else {
            return try captureIdentity(at: url)
        }
        return identity(from: info, volumeRootPath: volume.rootPath, volumeUUIDString: volume.uuid)
    }

    /// Builds an identity from an `lstat` the caller already made. The volume
    /// facts must describe that `stat`'s device.
    static func identity(
        from info: Darwin.stat,
        volumeRootPath: String,
        volumeUUIDString: String?
    ) -> FileIdentity {
        return FileIdentity(
            volumeRootPath: volumeRootPath,
            volumeUUIDString: volumeUUIDString,
            systemNumber: UInt64(info.st_dev),
            fileNumber: UInt64(info.st_ino),
            logicalSize: info.st_size,
            modificationTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_mtimespec.tv_sec),
                nanoseconds: Int64(info.st_mtimespec.tv_nsec)
            ),
            statusChangeTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_ctimespec.tv_sec),
                nanoseconds: Int64(info.st_ctimespec.tv_nsec)
            ),
            birthTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_birthtimespec.tv_sec),
                nanoseconds: Int64(info.st_birthtimespec.tv_nsec)
            )
        )
    }

    /// Volume facts for one identity pass, looked up once per device number.
    /// Create a new lookup for every pass: a device number can be reused by
    /// another volume after a remount, and only a fresh lookup sees that.
    final class VolumeLookup: @unchecked Sendable {
        struct Volume: Equatable, Sendable {
            /// `volumeURL.standardizedFileURL.path`, as `captureIdentity` stores it.
            let rootPath: String
            let uuid: String?
        }

        /// Returns the volume URL and UUID containing a URL, or nil if unknown.
        typealias Resolver = @Sendable (URL) -> (root: URL, uuid: String?)?

        private let lock = NSLock()
        private var volumes: [UInt64: Volume] = [:]
        private let resolver: Resolver

        init(resolver: Resolver? = nil) {
            self.resolver = resolver ?? Self.resolveFresh
        }

        func volume(device: dev_t, containing url: URL) -> Volume? {
            let key = UInt64(device)
            lock.lock()
            defer { lock.unlock() }
            if let known = volumes[key] { return known }
            // Resolving under the lock keeps it to one lookup per device.
            guard let resolved = resolver(url) else { return nil }
            let volume = Volume(rootPath: resolved.root.standardizedFileURL.path, uuid: resolved.uuid)
            volumes[key] = volume
            return volume
        }

        /// A new URL object, so no resource value cached on `url` is reused.
        private static func resolveFresh(_ url: URL) -> (root: URL, uuid: String?)? {
            let fresh: URL? = url.withUnsafeFileSystemRepresentation { path in
                path.map { NSURL(fileURLWithFileSystemRepresentation: $0, isDirectory: url.hasDirectoryPath,
                                 relativeTo: nil) as URL }
            }
            guard let values = try? fresh?.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey]),
                  let root = values.volume else { return nil }
            return (root, values.volumeUUIDString)
        }
    }

    private static func requireRegularEntry(at url: URL) throws {
        guard let info = try? DurableFileIO.status(of: url),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw JournalError.missingFileIdentity(url)
        }
    }

    private static func linkCount(at url: URL) throws -> UInt64 {
        UInt64(try DurableFileIO.requiredStatus(of: url, operation: "read link count").st_nlink)
    }

    private static func volumeRoot(
        containing url: URL,
        fileManager: FileManager
    ) -> URL? {
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: []
        )?
        .map { $0.resolvingSymlinksInPath().standardizedFileURL }
        .filter {
            let root = $0.path
            return filePath == root
                || filePath.hasPrefix(root == "/" ? "/" : root + "/")
        }
        .max(by: { $0.path.count < $1.path.count })
    }

    /// The exact bytes the filesystem gets for this path. On nil, never
    /// substitute `URL.path`: its Unicode normalization can name another file.
    static func exactPathBytes(for url: URL) -> Data? {
        try? validatedPathBytes(for: url)
    }

    static func exactPathsEqual(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsBytes = exactPathBytes(for: lhs),
              let rhsBytes = exactPathBytes(for: rhs) else {
            return false
        }
        return lhsBytes == rhsBytes
    }

    /// POSIX `realpath`, because Foundation's `resolvingSymlinksInPath()` can
    /// decompose a Unicode folder name.
    static func resolvingSymlinksExactly(_ url: URL) throws -> URL {
        try exactURL(
            fromFileSystemPathBytes: resolvedFileSystemPathBytes(
                try validatedPathBytes(for: url)
            )
        )
    }

    /// `URL.appendingPathComponent` also normalizes the existing base path.
    /// Build export targets from raw directory bytes so the selected folder
    /// remains byte-for-byte unchanged.
    static func appendingPathComponentExactly(
        _ component: String,
        to directory: URL
    ) throws -> URL {
        let componentBytes = Data(component.utf8)
        guard !componentBytes.isEmpty,
              !componentBytes.contains(0),
              !componentBytes.contains(UInt8(ascii: "/")),
              componentBytes != Data(".".utf8),
              componentBytes != Data("..".utf8) else {
            throw JournalError.invalidFileSystemPath
        }
        var pathBytes = try validatedPathBytes(for: directory)
        if pathBytes.count > 1 {
            pathBytes.append(UInt8(ascii: "/"))
        }
        pathBytes.append(componentBytes)
        return try exactURL(fromFileSystemPathBytes: pathBytes)
    }

    private static func validatedPathBytes(for url: URL) throws -> Data {
        guard let bytes = XMPExactFileSystemPath.captureBytes(url),
              rawPathIsLexicallyAbsoluteAndCanonical(bytes),
              let roundTripped = try? exactURL(
                fromFileSystemPathBytes: bytes
              ),
              XMPExactFileSystemPath.captureBytes(roundTripped) == bytes else {
            throw JournalError.invalidFileSystemPath
        }
        return bytes
    }

    private static func exactURL(
        fromFileSystemPathBytes bytes: Data
    ) throws -> URL {
        guard rawPathIsLexicallyAbsoluteAndCanonical(bytes) else {
            throw JournalError.invalidFileSystemPath
        }
        let url = try XMPExactFileSystemPath.makeURL(bytes: bytes)
        // Foundation cannot represent every byte sequence on every supported
        // filesystem. Never accept its U+FFFD replacement as authority for the
        // original raw name: leave such a journal retryable and untouched.
        guard XMPExactFileSystemPath.captureBytes(url) == bytes else {
            throw JournalError.invalidFileSystemPath
        }
        return url
    }

    private static func plannedURL(
        for file: PlannedFile,
        role: PlannedPathRole,
        planVersion: Int
    ) throws -> URL {
        let legacyPath: String?
        let exactBytes: Data?
        switch role {
        case .source:
            legacyPath = file.sourcePath
            exactBytes = file.sourcePathBytes
        case .destination:
            legacyPath = file.destinationPath
            exactBytes = file.destinationPathBytes
        case .temporary:
            legacyPath = file.temporaryPath
            exactBytes = file.temporaryPathBytes
        }
        if planVersion >= 3 {
            guard let exactBytes else {
                throw JournalError.invalidFileSystemPath
            }
            return try exactURL(fromFileSystemPathBytes: exactBytes)
        }
        guard let legacyPath else {
            throw JournalError.invalidFileSystemPath
        }
        return URL(fileURLWithPath: legacyPath)
    }

    private static func temporaryURL(
        beside destination: URL,
        operationID: String,
        fileIndex: Int
    ) throws -> URL {
        let destinationBytes = try validatedPathBytes(for: destination)
        return try exactURL(
            fromFileSystemPathBytes: temporaryPathBytes(
                beside: destinationBytes,
                operationID: operationID,
                fileIndex: fileIndex
            )
        )
    }

    private static func temporaryPathBytes(
        beside destinationBytes: Data,
        operationID: String,
        fileIndex: Int
    ) throws -> Data {
        guard rawPathIsLexicallyAbsoluteAndCanonical(destinationBytes),
              let separator = destinationBytes.lastIndex(
                of: UInt8(ascii: "/")
              ) else {
            throw JournalError.invalidFileSystemPath
        }
        var result = Data(destinationBytes[..<separator])
        if result.isEmpty { result.append(UInt8(ascii: "/")) }
        if result.count > 1 { result.append(UInt8(ascii: "/")) }
        result.append(contentsOf: Data(
            ".louppe-\(operationID)-\(fileIndex).partial".utf8
        ))
        guard rawPathIsLexicallyAbsoluteAndCanonical(result) else {
            throw JournalError.invalidFileSystemPath
        }
        return result
    }

    private static func rawPathIsLexicallyAbsoluteAndCanonical(
        _ bytes: Data
    ) -> Bool {
        let slash = UInt8(ascii: "/")
        guard bytes.first == slash,
              !bytes.contains(0) else {
            return false
        }
        if bytes.count == 1 { return true }
        guard bytes.last != slash else { return false }
        var component = Data()
        for byte in bytes.dropFirst() {
            if byte == slash {
                guard !component.isEmpty,
                      component != Data(".".utf8),
                      component != Data("..".utf8) else {
                    return false
                }
                component.removeAll(keepingCapacity: true)
            } else {
                component.append(byte)
            }
        }
        return !component.isEmpty
            && component != Data(".".utf8)
            && component != Data("..".utf8)
    }

    /// Resolves every existing symlink component and keeps the raw bytes of a
    /// suffix that doesn't exist.
    private static func resolvedFileSystemPathBytes(
        _ bytes: Data
    ) throws -> Data {
        guard rawPathIsLexicallyAbsoluteAndCanonical(bytes) else {
            throw JournalError.invalidFileSystemPath
        }
        let slash = UInt8(ascii: "/")
        var candidate = bytes
        var missingComponents: [Data] = []
        while true {
            let resolved = rawRealPath(candidate)
            if let path = resolved.path {
                var result = path
                for component in missingComponents {
                    if result.count > 1 { result.append(slash) }
                    result.append(component)
                }
                guard rawPathIsLexicallyAbsoluteAndCanonical(result) else {
                    throw JournalError.invalidFileSystemPath
                }
                return result
            }
            guard resolved.error == ENOENT || resolved.error == ENOTDIR,
                  candidate.count > 1,
                  let separator = candidate.lastIndex(of: slash) else {
                throw JournalError.invalidFileSystemPath
            }
            missingComponents.insert(
                Data(candidate[candidate.index(after: separator)...]),
                at: 0
            )
            candidate = separator == candidate.startIndex
                ? Data([slash])
                : Data(candidate[..<separator])
        }
    }

    private static func rawRealPath(
        _ bytes: Data
    ) -> (path: Data?, error: Int32) {
        var terminated = bytes
        terminated.append(0)
        var failure: Int32 = 0
        let pointer: UnsafeMutablePointer<CChar>? =
            terminated.withUnsafeBytes { rawBuffer in
                errno = 0
                let result = Darwin.realpath(
                    rawBuffer.baseAddress!.assumingMemoryBound(to: CChar.self),
                    nil
                )
                if result == nil { failure = errno }
                return result
            }
        guard let pointer else { return (nil, failure) }
        defer { free(pointer) }
        return (Data(bytes: pointer, count: strlen(pointer)), 0)
    }

    /// A path that can't be inspected counts as occupied, so that recovery never
    /// writes over something it couldn't see.
    static func isOccupiedOrUnknown(_ url: URL) -> Bool {
        do { return try DurableFileIO.status(of: url) != nil } catch { return true }
    }

    /// Byte comparison that opens the exact URL representations instead of
    /// routing through `String` paths, which can normalize to a sibling.
    static func contentsEqual(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhs = try? CameraFolder.readable(lhs).url, let left = openExactRegularFileForReading(lhs) else {
            return false
        }
        defer { Darwin.close(left.descriptor) }
        guard let right = openExactRegularFileForReading(rhs) else {
            return false
        }
        defer { Darwin.close(right.descriptor) }
        guard left.info.st_size == right.info.st_size else { return false }
        if left.info.st_dev == right.info.st_dev,
           left.info.st_ino == right.info.st_ino {
            return true
        }

        var leftBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        var rightBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let leftCount = readRetryingInterrupts(
                descriptor: left.descriptor,
                into: &leftBuffer
            )
            let rightCount = readRetryingInterrupts(
                descriptor: right.descriptor,
                into: &rightBuffer
            )
            guard leftCount >= 0, leftCount == rightCount else { return false }
            if leftCount == 0 { return true }
            guard leftBuffer[..<leftCount] == rightBuffer[..<rightCount] else {
                return false
            }
        }
    }

    private static func openExactRegularFileForReading(
        _ url: URL
    ) -> (descriptor: Int32, info: Darwin.stat)? {
        var descriptor: Int32 = -1
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return }
            repeat {
                descriptor = Darwin.open(
                    pointer,
                    O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
                )
            } while descriptor < 0 && errno == EINTR
        }
        guard descriptor >= 0 else { return nil }
        var info = Darwin.stat()
        var status: Int32
        repeat {
            status = Darwin.fstat(descriptor, &info)
        } while status != 0 && errno == EINTR
        guard status == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            Darwin.close(descriptor)
            return nil
        }
        return (descriptor, info)
    }

    private static func readRetryingInterrupts(
        descriptor: Int32,
        into buffer: inout [UInt8]
    ) -> Int {
        var count: Int
        repeat {
            count = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(
                    descriptor,
                    rawBuffer.baseAddress,
                    rawBuffer.count
                )
            }
        } while count < 0 && errno == EINTR
        return count
    }

    private static func decodePlan(at operationURL: URL) throws -> Plan {
        let planURL = operationURL.appendingPathComponent("plan.json")
        do {
            guard isDirectoryWithoutFollowingSymlink(operationURL) else {
                throw JournalError.corruptPlan(operationURL)
            }
            let plan = try decoder.decode(
                Plan.self,
                from: DurableFileIO.readRegularFile(
                    at: planURL,
                    maximumBytes: maximumPlanBytes
                )
            )
            guard (1...4).contains(plan.version),
                  operationURL.lastPathComponent == "\(plan.operationID).operation" else {
                throw JournalError.corruptPlan(planURL)
            }
            let allowsEmptyLegacyCommit =
                plan.version == 1
                && plan.files.isEmpty
                && (try? DurableFileIO.readRegularFile(
                    at: operationURL.appendingPathComponent("committed"),
                    maximumBytes: maximumCommitBytes
                )) == legacyCommitMarker
            try validatePlan(
                plan,
                at: operationURL,
                allowsEmptyLegacyCommit: allowsEmptyLegacyCommit
            )
            return plan
        } catch {
            throw JournalError.corruptPlan(planURL)
        }
    }

    private static func validatePlan(
        _ plan: Plan,
        at operationURL: URL,
        allowsEmptyLegacyCommit: Bool = false
    ) throws {
        guard (allowsEmptyLegacyCommit || !plan.files.isEmpty),
              UUID(uuidString: plan.operationID) != nil,
              plan.operationID == plan.operationID.lowercased() else {
            throw JournalError.corruptPlan(operationURL)
        }
        let journalRootURL = operationURL.deletingLastPathComponent()
        let journalRootPath = journalRootURL
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let journalRootBytes = try resolvedFileSystemPathBytes(
            validatedPathBytes(for: journalRootURL)
        )
        var pathBytes = Set<Data>()
        var resolvedPathBytes = Set<Data>()
        var ownedPathBytes = Set<Data>()
        var ownedResolvedPathBytes = Set<Data>()
        var readOnlyPathBytes = Set<Data>()
        var readOnlyResolvedPathBytes = Set<Data>()
        var mutatingSourceFileIdentities = Set<String>()
        var readOnlySourceIdentities = Set<String>()
        var ownedFileIdentities = Set<String>()

        func isInJournalRoot(
            path: String,
            bytes: Data
        ) -> Bool {
            if plan.version >= 3 {
                return XMPExactFileSystemPath.relativeBytes(of: bytes, under: journalRootBytes) != nil
            }
            return path == journalRootPath
                || path.hasPrefix(journalRootPath + "/")
        }

        func registerManipulatedPath(
            _ path: String,
            exactBytes: Data?,
            role: ManipulatedPathRole
        ) -> Bool {
            let url: URL
            let registeredBytes: Data
            let registeredPath: String
            if plan.version >= 3 {
                guard let exactBytes,
                      let exactURL = try? exactURL(
                        fromFileSystemPathBytes: exactBytes
                      ),
                      Data(path.utf8) == Data(exactURL.path.utf8) else {
                    return false
                }
                url = exactURL
                registeredBytes = exactBytes
                registeredPath = path
            } else {
                guard (path as NSString).isAbsolutePath else { return false }
                let legacyURL = URL(fileURLWithPath: path)
                let standardizedPath = legacyURL.standardizedFileURL.path
                guard Data(path.utf8) == Data(standardizedPath.utf8) else {
                    return false
                }
                url = legacyURL
                registeredBytes = Data(standardizedPath.utf8)
                registeredPath = standardizedPath
            }
            guard !isInJournalRoot(
                path: registeredPath,
                bytes: registeredBytes
            ) else {
                return false
            }
            let pathWasInserted = pathBytes.insert(registeredBytes).inserted
            if role == .readOnlySource {
                guard !ownedPathBytes.contains(registeredBytes) else {
                    return false
                }
            } else if !pathWasInserted,
                      !(role == .source
                        && readOnlyPathBytes.contains(registeredBytes)) {
                return false
            }

            // Two names can also alias through a symlink. Version 3 resolves raw
            // bytes, so that NFC and NFD siblings stay apart.
            let resolvedBytes: Data
            let resolvedPath: String
            if plan.version >= 3 {
                guard let bytes = try? resolvedFileSystemPathBytes(
                    registeredBytes
                ), let resolvedURL = try? exactURL(
                    fromFileSystemPathBytes: bytes
                ) else {
                    return false
                }
                resolvedBytes = bytes
                resolvedPath = resolvedURL.path
            } else {
                resolvedPath = url
                    .resolvingSymlinksInPath()
                    .standardizedFileURL.path
                resolvedBytes = Data(resolvedPath.utf8)
            }
            guard !isInJournalRoot(
                path: resolvedPath,
                bytes: resolvedBytes
            ) else {
                return false
            }
            let resolvedWasInserted = resolvedPathBytes
                .insert(resolvedBytes).inserted
            if role == .readOnlySource {
                guard !ownedResolvedPathBytes.contains(resolvedBytes) else {
                    return false
                }
            } else if !resolvedWasInserted,
                      !(role == .source
                        && readOnlyResolvedPathBytes.contains(resolvedBytes)) {
                return false
            }

            // Case aliases and hard links still resolve to different strings, so
            // reject a shared inode too: recovery could remove through either name.
            let status: Darwin.stat?
            do { status = try DurableFileIO.status(of: url) } catch { return false }
            if let info = status {
                guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                    return false
                }
                let identity = "\(UInt64(info.st_dev)):\(UInt64(info.st_ino))"
                switch role {
                case .source:
                    guard !ownedFileIdentities.contains(identity) else {
                        return false
                    }
                    // Copying two hard-linked directory entries is safe.
                    // Renaming or trashing either entry changes the shared
                    // inode's ctime, which would invalidate its sibling's
                    // checkpoint and make crash recovery ambiguous. Mutating
                    // batches therefore fail before their first file change.
                    guard plan.kind == .exportCopy
                            || !mutatingSourceFileIdentities.contains(identity) else {
                        return false
                    }
                    mutatingSourceFileIdentities.insert(identity)
                case .readOnlySource:
                    guard !ownedFileIdentities.contains(identity) else {
                        return false
                    }
                    readOnlySourceIdentities.insert(identity)
                case .owned:
                    guard !mutatingSourceFileIdentities.contains(identity),
                          !readOnlySourceIdentities.contains(identity),
                          ownedFileIdentities.insert(identity).inserted else {
                        return false
                    }
                }
            }
            if role == .owned {
                ownedPathBytes.insert(registeredBytes)
                ownedResolvedPathBytes.insert(resolvedBytes)
            } else if role == .readOnlySource {
                readOnlyPathBytes.insert(registeredBytes)
                readOnlyResolvedPathBytes.insert(resolvedBytes)
            }
            return true
        }

        for (index, file) in plan.files.enumerated() {
            let effectiveRole = file.effectiveRole
            guard plan.version >= 4 || effectiveRole == .media,
                  file.expectedSourceDigest == nil
                    || file.expectedSourceDigest?.count == 32,
                  (effectiveRole == .preparedXMP)
                    == (file.preparedContentDigest?.count == 32),
                  effectiveRole == .preparedXMP
                    || file.preparedContentDigest == nil else {
                throw JournalError.corruptPlan(operationURL)
            }
            guard !file.itemID.isEmpty,
                  (file.identity.volumeRootPath as NSString).isAbsolutePath,
                  registerManipulatedPath(
                    file.sourcePath,
                    exactBytes: file.sourcePathBytes,
                    role: effectiveRole == .preparedXMP
                        ? .readOnlySource
                        : .source
                  ) else {
                throw JournalError.corruptPlan(operationURL)
            }

            switch plan.kind {
            case .exportCopy, .exportMove, .organizeSource,
                 .restoreOrganization, .renameSource, .restoreRename:
                guard let destinationPath = file.destinationPath,
                      let temporaryPath = file.temporaryPath else {
                    throw JournalError.corruptPlan(operationURL)
                }
                let temporaryMatches: Bool
                if plan.version >= 3 {
                    guard let destinationBytes = file.destinationPathBytes,
                          let temporaryBytes = file.temporaryPathBytes,
                          let expectedTemporary = try? temporaryPathBytes(
                            beside: destinationBytes,
                            operationID: plan.operationID,
                            fileIndex: index
                          ) else {
                        throw JournalError.corruptPlan(operationURL)
                    }
                    temporaryMatches = temporaryBytes == expectedTemporary
                } else {
                    let destination = URL(
                        fileURLWithPath: destinationPath
                    )
                    let expectedTemporary = destination
                        .deletingLastPathComponent()
                        .appendingPathComponent(
                            ".louppe-\(plan.operationID)-\(index).partial"
                        )
                        .standardizedFileURL.path
                    temporaryMatches = Data(temporaryPath.utf8)
                        == Data(expectedTemporary.utf8)
                }
                guard temporaryMatches,
                      registerManipulatedPath(
                          destinationPath,
                          exactBytes: file.destinationPathBytes,
                          role: .owned
                      ),
                      registerManipulatedPath(
                          temporaryPath,
                          exactBytes: file.temporaryPathBytes,
                          role: .owned
                      ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            case .moveToTrash:
                guard file.destinationPath == nil,
                      file.temporaryPath == nil,
                      plan.version < 3
                        || (
                            file.destinationPathBytes == nil
                                && file.temporaryPathBytes == nil
                        ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            case .restoreFromTrash:
                guard let destinationPath = file.destinationPath,
                      file.temporaryPath == nil,
                      plan.version < 3
                        || file.temporaryPathBytes == nil,
                      registerManipulatedPath(
                          destinationPath,
                          exactBytes: file.destinationPathBytes,
                          role: .owned
                      ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            }
        }
    }

    private static func validateCommit(
        at url: URL,
        for plan: Plan
    ) throws {
        do {
            let data = try DurableFileIO.readRegularFile(
                at: url,
                maximumBytes: maximumCommitBytes
            )
            // Version-1 journals used this exact marker. Later plans need the
            // digest record.
            if plan.version == 1,
               data == legacyCommitMarker {
                return
            }
            let record = try decoder.decode(
                CommitRecord.self,
                from: data
            )
            let rawDigest = try planDigest(
                at: url.deletingLastPathComponent()
                    .appendingPathComponent("plan.json")
            )
            let matchesLegacySemanticDigest: Bool
            if plan.version == 1 {
                matchesLegacySemanticDigest =
                    record.planDigest == (try semanticPlanDigest(plan))
            } else {
                matchesLegacySemanticDigest = false
            }
            guard record.version == 1,
                  record.operationID == plan.operationID,
                  record.planDigest == rawDigest
                    || matchesLegacySemanticDigest else {
                throw JournalError.corruptPlan(url)
            }
        } catch {
            throw JournalError.corruptPlan(url)
        }
    }

    private static func planDigest(at planURL: URL) throws -> String {
        digest(try DurableFileIO.readRegularFile(
            at: planURL,
            maximumBytes: maximumPlanBytes
        ))
    }

    private static func semanticPlanDigest(_ plan: Plan) throws -> String {
        digest(try encoder.encode(plan))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func contentDigest(at url: URL) throws -> Data {
        Data(SHA256.hash(data: try DurableFileIO.readRegularFile(
            at: url,
            maximumBytes: maximumXMPPacketBytes
        )))
    }

    // 100,000 files with long Unicode paths take well over 64 MiB.
    private static let maximumPlanBytes = 512 * 1024 * 1024
    private static let maximumXMPPacketBytes = 64 * 1024 * 1024
    private static let maximumStateBytes = 64 * 1024
    private static let maximumCommitBytes = 64 * 1024
    private static let legacyCommitMarker = Data("committed\n".utf8)

    private static func readState(
        at operationURL: URL,
        index: Int
    ) -> StateRecord? {
        let url = operationURL
            .appendingPathComponent("steps", isDirectory: true)
            .appendingPathComponent(String(format: "%08d.json", index))
        guard let data = try? DurableFileIO.readRegularFile(
            at: url,
            maximumBytes: maximumStateBytes
        ) else { return nil }
        return try? decoder.decode(StateRecord.self, from: data)
    }

    private static func isDirectoryWithoutFollowingSymlink(_ url: URL) -> Bool {
        guard let info = try? DurableFileIO.status(of: url) else { return false }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    enum RecoveryError: LocalizedError {
        case missingMovedFile(URL)
        case missingTrashedFile(URL)
        case bothLocationsExist(URL)
        case multipleRecoveryCandidates(URL)
        case refusesOverwrite(URL)
        case unsafeTemporaryPath(URL)
        case unverifiedOwnedFile(URL)
        case contentMismatch(URL, URL)

        var errorDescription: String? {
            switch self {
            case .missingMovedFile(let source):
                return L10n.text("The interrupted move couldn't locate \(source.lastPathComponent).")
            case .missingTrashedFile(let source):
                return L10n.text("The interrupted Trash undo couldn't locate \(source.lastPathComponent).")
            case .bothLocationsExist(let source):
                return L10n.text("\(source.lastPathComponent) exists in both locations; Louppe left both untouched.")
            case .multipleRecoveryCandidates(let source):
                return L10n.text("Recovery found multiple possible copies of \(source.lastPathComponent). All remain untouched.")
            case .refusesOverwrite(let url):
                return L10n.text("Recovery refused to overwrite \(url.lastPathComponent).")
            case .unsafeTemporaryPath:
                return L10n.text("Recovery found an invalid temporary path and left it untouched.")
            case .unverifiedOwnedFile(let url):
                return L10n.text("Recovery couldn't verify ownership of \(url.lastPathComponent). The file remains untouched.")
            case .contentMismatch(let source, let copy):
                return L10n.text("Recovery found different contents in \(source.lastPathComponent) and \(copy.lastPathComponent). Both remain intact.")
            }
        }
    }

    private static var defaultDirectory: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent(
            "Louppe/Operations",
            isDirectory: true
        )
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// One process may own the operation root at a time. The system releases the
    /// lock after a crash, so launch recovery can then inspect the journals.
    fileprivate final class OperationLock {
        // Only command workers may wait for this process's bounded cleanup.
        // Never wait on the main thread, another command, or another process.
        private final class CleanupArbitration: @unchecked Sendable {
            let condition = NSCondition()
            var owners: [Data: pthread_t] = [:]
            var waiters: [Data: Int] = [:]
        }
        private static let arbitration = CleanupArbitration()
        private var descriptor: Int32
        private let cleanupKey: Data?

        private init(descriptor: Int32, cleanupKey: Data?) {
            self.descriptor = descriptor
            self.cleanupKey = cleanupKey
        }

        static func acquire(in root: URL, photosCleanup: Bool = false) throws -> OperationLock {
            let key = try validatedPathBytes(for: resolvingSymlinksExactly(root))
            let state = arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            if photosCleanup {
                // A pending command gets the next chunk boundary. Do not spin
                // or wait here: the operation may need the Photos service actor.
                guard state.waiters[key, default: 0] == 0 else { throw JournalError.operationInUse }
            } else if let owner = state.owners[key], !Thread.isMainThread,
                      pthread_equal(owner, pthread_self()) == 0 {
                state.waiters[key, default: 0] += 1
                defer {
                    state.waiters[key, default: 0] -= 1
                    if state.waiters[key] == 0 { state.waiters[key] = nil }
                }
                while state.owners[key] != nil { state.condition.wait() }
            }
            let path = root.appendingPathComponent(".operation.lock").path
            var descriptor: Int32
            repeat {
                descriptor = Darwin.open(
                    path,
                    O_CREAT | O_RDWR | O_CLOEXEC | O_EXLOCK | O_NONBLOCK
                        | O_NOFOLLOW,
                    mode_t(0o600)
                )
            } while descriptor < 0 && errno == EINTR
            guard descriptor >= 0 else {
                let code = errno
                if code == EWOULDBLOCK || code == EAGAIN {
                    throw JournalError.operationInUse
                }
                throw JournalError.cannotLockOperations(code)
            }
            var info = Darwin.stat()
            var status: Int32
            repeat {
                status = Darwin.fstat(descriptor, &info)
            } while status != 0 && errno == EINTR
            guard status == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_nlink == 1 else {
                let code = status == 0 ? EFTYPE : errno
                Darwin.close(descriptor)
                throw JournalError.cannotLockOperations(code)
            }
            if photosCleanup { state.owners[key] = pthread_self() }
            return OperationLock(descriptor: descriptor, cleanupKey: photosCleanup ? key : nil)
        }

#if LOUPPE_TEST_SEAMS
        static func photosCleanupWaiterCount(in root: URL) throws -> Int {
            let key = try validatedPathBytes(for: resolvingSymlinksExactly(root))
            let state = arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            return state.waiters[key, default: 0]
        }
#endif

        func release() {
            let state = Self.arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            guard descriptor >= 0 else { return }
            Darwin.close(descriptor)
            descriptor = -1
            if let cleanupKey {
                state.owners[cleanupKey] = nil
                state.condition.broadcast()
            }
        }

        deinit {
            release()
        }
    }
}
