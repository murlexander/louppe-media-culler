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

    struct CommitRecord: Codable {
        let version: Int
        let operationID: String
        let planDigest: String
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

    static func cleanupRetiredOperation(at url: URL) {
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

    static func pendingOperationURLs(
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
    static func isOperationURL(
        _ url: URL,
        pathExtension: String
    ) -> Bool {
        guard url.pathExtension == pathExtension else { return false }
        let operationID = url.deletingPathExtension().lastPathComponent
        return UUID(uuidString: operationID) != nil
            && operationID == operationID.lowercased()
    }

    static func isRetiredOperationURL(_ url: URL) -> Bool {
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

    static var defaultDirectory: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent(
            "Louppe/Operations",
            isDirectory: true
        )
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
