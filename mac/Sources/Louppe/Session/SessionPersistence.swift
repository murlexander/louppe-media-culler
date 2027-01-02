import CryptoKit
import Darwin
import Foundation

/// What `SessionStore` needs; tests replace it to pause writes at exact points.
protocol SessionPersistenceClient: Sendable {
    func save(
        _ session: SessionFile,
        for folder: URL,
        sequence: UInt64,
        access: SessionPersistence.AccessContext
    ) async -> SessionPersistence.SaveResult

    func read(
        for folder: URL,
        folderIdentity: SessionPersistence.SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization?
    ) async -> SessionPersistence.ReadResult

    /// Optional head start for the `read` that takes it.
    func prepareRead(for folder: URL) async -> SessionPersistence.PreparedRead?

    /// The folder closed: memory held only to make its next save cheaper can go.
    func releaseKeptSnapshot() async

    func read(
        for folder: URL,
        folderIdentity: SessionPersistence.SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization?,
        prepared: SessionPersistence.PreparedRead?
    ) async -> SessionPersistence.ReadResult
}

extension SessionPersistenceClient {
    func prepareRead(for folder: URL) async -> SessionPersistence.PreparedRead? { nil }

    func releaseKeptSnapshot() async {}

    func read(
        for folder: URL,
        folderIdentity: SessionPersistence.SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            SessionPersistence.LegacySidecarRelocationAuthorization?,
        prepared: SessionPersistence.PreparedRead?
    ) async -> SessionPersistence.ReadResult {
        await read(for: folder, folderIdentity: folderIdentity,
                   legacySidecarRelocationAuthorization: legacySidecarRelocationAuthorization)
    }
}

/// Serializes sidecar reads and writes away from the main actor. Saves carry an
/// increasing sequence number, so an older one that arrives late can't overwrite
/// a newer one.
actor SessionPersistence: SessionPersistenceClient {
    static let defaultMaximumSnapshotBytes = 512 * 1_024 * 1_024
    enum SidecarRevision: Sendable, Hashable {
        case absent
        case content(String)
        case unavailable
    }

    /// The Open Anyway answer for a legacy sidecar saved under another folder
    /// path. Revision and path bind it to the file the question was about.
    struct LegacySidecarRelocationAuthorization: Sendable, Equatable {
        fileprivate let revision: SidecarRevision
        fileprivate let recordedSourcePath: String
    }

    struct AccessContext: Sendable, Equatable {
        let id: UUID
        let folderIdentity: SourceFolderIdentity
        let sidecarRevision: SidecarRevision
        /// Compared like the sidecar's, so that two writers can't race when the
        /// folder is read-only.
        let backupRevision: SidecarRevision
        /// The highest saved generation when this access began.
        let initialSnapshotGeneration: UInt64

        init(
            id: UUID,
            folderIdentity: SourceFolderIdentity,
            sidecarRevision: SidecarRevision,
            backupRevision: SidecarRevision = .absent,
            initialSnapshotGeneration: UInt64 = 0
        ) {
            self.id = id
            self.folderIdentity = folderIdentity
            self.sidecarRevision = sidecarRevision
            self.backupRevision = backupRevision
            self.initialSnapshotGeneration = initialSnapshotGeneration
        }
    }

    enum SnapshotLocation: String, Sendable {
        case sidecar
        case backup
    }

    enum FailureReason: String, Sendable, Equatable {
        case permissionDenied
        case outOfSpace
        case volumeUnavailable
        case busy
        case encoding
        case snapshotTooLarge
        case other
    }

    struct SaveFailure: Sendable, Equatable {
        let sidecar: FailureReason
        let backup: FailureReason
    }

    enum SaveResult: Sendable, Equatable {
        case savedToSidecar
        case savedToBackup(sidecarFailure: FailureReason)
        case failed(SaveFailure)
        /// `read` would refuse this snapshot. Nothing was touched.
        case rejectedInvalidSnapshot
        /// Another folder or volume is at the path now. Nothing was touched.
        case sourceFolderChanged
        /// Another writer changed a saved copy. Both versions stay.
        case sidecarChanged
        /// A newer sequence for this folder already reached stable storage.
        case superseded

        var canDiscardInMemoryState: Bool {
            switch self {
            case .savedToSidecar, .savedToBackup, .superseded:
                return true
            case .failed, .rejectedInvalidSnapshot,
                 .sourceFolderChanged, .sidecarChanged:
                return false
            }
        }
    }

    enum ReadProblem: Sendable, Equatable {
        case unreadable(SnapshotLocation, FailureReason)
        case corrupt(SnapshotLocation)
        case unsupportedVersion(SnapshotLocation, Int)
        case differentSourceFolder(SnapshotLocation)
        case invalidEntry(SnapshotLocation)
        case sourceFolderChanged
        case sidecarChanged
    }

    struct ReadResult: Sendable {
        let session: SessionFile?
        let origin: SnapshotLocation?
        let problems: [ReadProblem]
        let access: AccessContext?
        /// Present for a valid schema 1–3 sidecar recorded under another folder
        /// path. After Open Anyway, pass it into a fresh read.
        let legacySidecarRelocationAuthorization:
            LegacySidecarRelocationAuthorization?
        /// For a backup under its old path-based name, which may belong to another
        /// card: SessionStore must find at least one of its exact files.
        let requiresPhysicalIdentityProof: Bool

        init(
            session: SessionFile?,
            origin: SnapshotLocation?,
            problems: [ReadProblem],
            access: AccessContext? = nil,
            legacySidecarRelocationAuthorization:
                LegacySidecarRelocationAuthorization? = nil,
            requiresPhysicalIdentityProof: Bool = false
        ) {
            self.session = session
            self.origin = origin
            self.problems = problems
            self.access = access
            self.legacySidecarRelocationAuthorization =
                legacySidecarRelocationAuthorization
            self.requiresPhysicalIdentityProof =
                requiresPhysicalIdentityProof
        }

        /// A malformed or unreadable snapshot with no usable backup must not
        /// be silently replaced by a fresh, empty session.
        var blockingMessage: String? {
            if problems.contains(.sourceFolderChanged) {
                return L10n.text("The selected folder changed while Louppe was reading it. Nothing was saved; reconnect the original folder and try again.")
            }
            if problems.contains(.sidecarChanged) {
                return L10n.text("This folder's session file changed while Louppe was reading it. Nothing was saved; open the folder again.")
            }
            if problems.contains(where: {
                if case .unsupportedVersion(.sidecar, _) = $0 { return true }
                return false
            }) {
                return L10n.text("This folder has session data from a different Louppe version. It was left untouched so no saved ratings are lost.")
            }
            if problems.contains(where: {
                if case .differentSourceFolder(.sidecar) = $0 { return true }
                return false
            }) {
                return L10n.text("This folder has saved ratings from a different location. If you moved or renamed the folder, choose Open Anyway to load them.")
            }
            if problems.contains(where: {
                if case .invalidEntry(.sidecar) = $0 { return true }
                return false
            }) {
                return L10n.text("This folder's session data does not satisfy Louppe's safety checks. It was left untouched so no saved ratings are replaced by an older backup.")
            }
            guard session == nil, !problems.isEmpty else { return nil }
            return L10n.text("Louppe found session data for this folder but couldn't read it safely. The file was left untouched; fix its permissions or restore a valid backup, then try again.")
        }

        var recoveryMessage: String? {
            guard session != nil, origin == .backup else { return nil }
            return L10n.text("Louppe recovered the newest saved ratings from its backup. It will repair the folder's session file when it can.")
        }
    }

    private enum Candidate {
        case absent
        case valid(SessionFile)
        case problem(ReadProblem)
    }

    /// A decoded snapshot whose entries passed `entriesAreValid`.
    fileprivate struct DecodedSnapshot: Sendable {
        let revision: SidecarRevision
        let session: SessionFile
    }

    /// A sidecar decoded while discovery runs. It carries no authority: `read`
    /// still reads both files itself, at its own time, and uses this only for
    /// bytes with the same SHA-256.
    struct PreparedRead: Sendable {
        fileprivate let snapshot: DecodedSnapshot
    }

    private struct CandidateRead {
        let candidate: Candidate
        let revision: SidecarRevision
        let legacySidecarRelocationAuthorization:
            LegacySidecarRelocationAuthorization?
        let decoded: DecodedSnapshot?

        init(
            candidate: Candidate,
            revision: SidecarRevision,
            legacySidecarRelocationAuthorization:
                LegacySidecarRelocationAuthorization? = nil,
            decoded: DecodedSnapshot? = nil
        ) {
            self.candidate = candidate
            self.revision = revision
            self.legacySidecarRelocationAuthorization =
                legacySidecarRelocationAuthorization
            self.decoded = decoded
        }
    }

    var latestSequenceByFolder: [String: UInt64] = [:]
    /// The sidecar as it was read, or as this access last saved it durably.
    var revisionByAccessID: [UUID: SidecarRevision] = [:]
    var backupRevisionByAccessID: [UUID: SidecarRevision] = [:]
    var snapshotGenerationByAccessID: [UUID: UInt64] = [:]
    /// Sidecars this access may have renamed into place since then, without a
    /// flush that worked. After a reconnect the card can hold any of them, or
    /// still the one above. Everything else is another writer's.
    var possibleSidecarRevisionsByAccessID: [UUID: Set<SidecarRevision>] = [:]
    /// The last snapshot checked and encoded, so the next save checks and
    /// encodes only the entries that changed.
    var keptSnapshot: EncodedSnapshot?
    /// What the last `read` found in both copies, byte for byte, until that
    /// access first saves. A save that changes nothing then writes nothing.
    var openedSnapshot: (accessID: UUID, session: SessionFile, revision: SidecarRevision)?
    /// Files past this size (about 35,000 photos) aren't kept in memory.
    static let maximumKeptBytes = 16 * 1_024 * 1_024
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
    let maximumSnapshotBytes: Int
    let backupDirectory: URL
    private let lockDirectory: URL
    private let afterSidecarReadForTesting: (@Sendable () -> Void)?
    let beforeSaveLockForTesting: (@Sendable () -> Void)?
    let afterSaveLockAcquiredForTesting: (@Sendable () -> Void)?
    let afterSidecarReplaceForTesting: (@Sendable () throws -> Void)?
    let afterFailedSaveFolderCheckForTesting: (@Sendable () throws -> Void)?
    let beforeBackupValidationForTesting:
        (@Sendable () throws -> Void)?
    let afterBackupReplaceForTesting: (@Sendable () throws -> Void)?
    let beforeDirectorySyncRetryForTesting:
        (@Sendable (URL) throws -> Void)?

    init(
        backupDirectory: URL? = nil,
        maximumSnapshotBytesForTesting: Int? = nil,
        afterSidecarReadForTesting: (@Sendable () -> Void)? = nil,
        beforeSaveLockForTesting: (@Sendable () -> Void)? = nil,
        afterSaveLockAcquiredForTesting: (@Sendable () -> Void)? = nil,
        afterSidecarReplaceForTesting: (@Sendable () throws -> Void)? = nil,
        afterFailedSaveFolderCheckForTesting: (@Sendable () throws -> Void)? = nil,
        beforeBackupValidationForTesting:
            (@Sendable () throws -> Void)? = nil,
        afterBackupReplaceForTesting: (@Sendable () throws -> Void)? = nil,
        beforeDirectorySyncRetryForTesting:
            (@Sendable (URL) throws -> Void)? = nil
    ) {
        self.maximumSnapshotBytes = maximumSnapshotBytesForTesting
            ?? Self.defaultMaximumSnapshotBytes
        self.afterSidecarReadForTesting = afterSidecarReadForTesting
        self.beforeSaveLockForTesting = beforeSaveLockForTesting
        self.afterSaveLockAcquiredForTesting =
            afterSaveLockAcquiredForTesting
        self.afterSidecarReplaceForTesting = afterSidecarReplaceForTesting
        self.afterFailedSaveFolderCheckForTesting = afterFailedSaveFolderCheckForTesting
        self.beforeBackupValidationForTesting =
            beforeBackupValidationForTesting
        self.afterBackupReplaceForTesting = afterBackupReplaceForTesting
        self.beforeDirectorySyncRetryForTesting =
            beforeDirectorySyncRetryForTesting
        // Every process of this user shares the temporary folder, and it stays
        // writable when the backup folder isn't.
        self.lockDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe/SessionLocks", isDirectory: true)
        self.backupDirectory = backupDirectory ?? Self.defaultBackupDirectory
        memoryPressure.setEventHandler { [weak self] in Task { await self?.releaseKeptSnapshot() } }
        memoryPressure.activate()
    }

    deinit { memoryPressure.cancel() }

    func releaseKeptSnapshot() async {
        keptSnapshot = nil
        openedSnapshot = nil
    }

    /// `Application Support/Louppe/Sessions`.
    nonisolated static var defaultBackupDirectory: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support
            .appendingPathComponent("Louppe", isDirectory: true)
            .appendingPathComponent("Sessions", isDirectory: true)
    }

    nonisolated func prepareRead(for folder: URL) async -> PreparedRead? {
        guard let data = try? DurableFileIO.readRegularFile(
                at: Self.sidecarURL(for: folder), maximumBytes: maximumSnapshotBytes),
              !Task.isCancelled,
              let session = try? Self.decodeSnapshot(data),
              SessionConstants.supportedSchemaVersions.contains(session.version),
              Self.entriesAreValid(in: session) else { return nil }
        return PreparedRead(snapshot: DecodedSnapshot(
            revision: .content(Self.digest(data)), session: session))
    }

    func read(
        for folder: URL,
        folderIdentity: SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            LegacySidecarRelocationAuthorization? = nil
    ) async -> ReadResult {
        await read(for: folder, folderIdentity: folderIdentity,
                   legacySidecarRelocationAuthorization: legacySidecarRelocationAuthorization, prepared: nil)
    }

    func read(
        for folder: URL,
        folderIdentity: SourceFolderIdentity,
        legacySidecarRelocationAuthorization:
            LegacySidecarRelocationAuthorization?,
        prepared: PreparedRead?
    ) async -> ReadResult {
        keptSnapshot = nil
        openedSnapshot = nil
        let sourceFolder = folder
        guard folderIdentity.matches(folder: sourceFolder) else {
            return ReadResult(
                session: nil,
                origin: nil,
                problems: [.sourceFolderChanged]
            )
        }
        let sidecar = Self.sidecarURL(for: sourceFolder)
        let backup = backupSessionURL(for: folderIdentity)
        let sidecarRead = readCandidate(
            at: sidecar,
            location: .sidecar,
            sourceFolder: sourceFolder,
            legacySidecarRelocationAuthorization:
                legacySidecarRelocationAuthorization,
            decoded: prepared?.snapshot
        )
        afterSidecarReadForTesting?()
        let sidecarCandidate = sidecarRead.candidate
        let backupRead = readCandidate(
            at: backup,
            location: .backup,
            sourceFolder: sourceFolder,
            allowsVerifiedRelocation: true,
            decoded: sidecarRead.decoded
        )
        var backupCandidate = backupRead.candidate
        var usesLegacyPathBackup = false
        // The old backup name came from the mount path alone, so it can belong to
        // another card. Use it only when neither current copy exists; schema 1–3
        // then needs a confirmation, and schema 4 a matching file.
        if case .absent = sidecarCandidate,
           case .absent = backupCandidate {
            let legacyCandidate = readCandidate(
                at: legacyBackupSessionURL(for: sourceFolder),
                location: .backup,
                sourceFolder: sourceFolder
            ).candidate
            if case .absent = legacyCandidate {
                // Keep the ordinary empty-session path.
            } else {
                backupCandidate = legacyCandidate
                usesLegacyPathBackup = true
            }
        }

        guard folderIdentity.matches(folder: sourceFolder) else {
            return ReadResult(
                session: nil,
                origin: nil,
                problems: [.sourceFolderChanged]
            )
        }
        guard Self.revisionsMatch(
            expected: sidecarRead.revision,
            current: self.sidecarRevision(at: sidecar)
        ), Self.backupLineageAllowsSidecarSave(
            expected: backupRead.revision,
            current: self.sidecarRevision(at: backup)
        ) else {
            return ReadResult(
                session: nil,
                origin: nil,
                problems: [.sidecarChanged]
            )
        }

        var valid: [(location: SnapshotLocation, session: SessionFile)] = []
        var problems: [ReadProblem] = []
        for (location, candidate) in [
            (SnapshotLocation.sidecar, sidecarCandidate),
            (SnapshotLocation.backup, backupCandidate),
        ] {
            switch candidate {
            case .absent:
                break
            case .valid(let session):
                valid.append((location, session))
            case .problem(let problem):
                problems.append(problem)
            }
        }

        let newest = valid.max(by: Self.snapshotIsOlder)
        let initialSnapshotGeneration = valid.compactMap {
            $0.session.snapshotGeneration
        }.max() ?? 0
        let access = AccessContext(
            id: UUID(),
            folderIdentity: folderIdentity,
            sidecarRevision: sidecarRead.revision,
            backupRevision: backupRead.revision,
            initialSnapshotGeneration: initialSnapshotGeneration
        )
        revisionByAccessID[access.id] = access.sidecarRevision
        backupRevisionByAccessID[access.id] = access.backupRevision
        snapshotGenerationByAccessID[access.id] =
            access.initialSnapshotGeneration
        if let decoded = sidecarRead.decoded, decoded.revision == backupRead.revision {
            openedSnapshot = (access.id, decoded.session, decoded.revision)
        }
        return ReadResult(
            session: newest?.session,
            origin: newest?.location,
            problems: problems,
            access: access,
            legacySidecarRelocationAuthorization:
                sidecarRead.legacySidecarRelocationAuthorization,
            requiresPhysicalIdentityProof:
                usesLegacyPathBackup && newest?.location == .backup
        )
    }

    private func readCandidate(
        at url: URL,
        location: SnapshotLocation,
        sourceFolder: URL,
        allowsVerifiedRelocation: Bool = false,
        legacySidecarRelocationAuthorization:
            LegacySidecarRelocationAuthorization? = nil,
        decoded known: DecodedSnapshot? = nil
    ) -> CandidateRead {
        let data: Data
        do {
            data = try DurableFileIO.readRegularFile(
                at: url,
                maximumBytes: maximumSnapshotBytes
            )
        } catch {
            if Self.errorMeansFileIsAbsent(error) {
                return CandidateRead(candidate: .absent, revision: .absent)
            }
            return CandidateRead(
                candidate: .problem(.unreadable(
                    location,
                    Self.failureReason(for: error)
                )),
                revision: .unavailable
            )
        }
        let revision = SidecarRevision.content(Self.digest(data))

        // A save writes the same bytes to both places. Decoding and entry
        // rules depend only on those bytes; the folder checks below don't.
        let reused = known?.revision == revision ? known?.session : nil
        let session: SessionFile
        do {
            session = try reused ?? Self.decodeSnapshot(data)
        } catch {
            return CandidateRead(
                candidate: .problem(.corrupt(location)),
                revision: revision
            )
        }

        guard SessionConstants.supportedSchemaVersions.contains(session.version) else {
            return CandidateRead(
                candidate: .problem(.unsupportedVersion(
                    location,
                    session.version
                )),
                revision: revision
            )
        }
        guard session.version < 3
                || session.fileIDEncoding == .percentEncodedFileSystemPath else {
            return CandidateRead(
                candidate: .problem(.invalidEntry(location)),
                revision: revision
            )
        }
        let recordedFolder = URL(fileURLWithPath: session.sourcePath)
            .resolvingSymlinksInPath().standardizedFileURL
        let requestedFolder = sourceFolder
            .resolvingSymlinksInPath().standardizedFileURL
        guard reused != nil || Self.entriesAreValid(in: session) else {
            return CandidateRead(
                candidate: .problem(.invalidEntry(location)),
                revision: revision
            )
        }
        // A schema-4 sidecar travels with a renamed or moved folder, and
        // SessionStore then asks for a matching file. An older sidecar knows
        // only paths, so it needs Open Anyway for this exact revision. Backups
        // never get that exception.
        let isVerifiedRelocationCandidate =
            (location == .sidecar || allowsVerifiedRelocation)
            && session.version >= 4
        let isAuthorizedLegacySidecar = location == .sidecar
            && session.version < 4
            && legacySidecarRelocationAuthorization ==
                LegacySidecarRelocationAuthorization(
                    revision: revision,
                    recordedSourcePath: session.sourcePath
                )
        guard recordedFolder.path == requestedFolder.path
                || isVerifiedRelocationCandidate
                || isAuthorizedLegacySidecar else {
            let authorization = location == .sidecar && session.version < 4
                ? LegacySidecarRelocationAuthorization(
                    revision: revision,
                    recordedSourcePath: session.sourcePath
                )
                : nil
            return CandidateRead(
                candidate: .problem(.differentSourceFolder(location)),
                revision: revision,
                legacySidecarRelocationAuthorization: authorization
            )
        }
        return CandidateRead(
            candidate: .valid(Self.normalizingExactFileIDs(in: session)),
            revision: revision,
            decoded: DecodedSnapshot(revision: revision, session: session)
        )
    }

    /// Tells an ejected folder from another folder at the same path. Only an
    /// absent one may save to the backup without checking its identity.
    static func sourceFolderState(
        expected: SourceFolderIdentity,
        at folder: URL
    ) -> SourceFolderIdentity.PathState {
        // Another device number is fine only once the folder's identity proves
        // that the same volume came back. Without the folder, check devices
        // strictly: a blank card must not pass for the ejected one because both
        // roots have the same inode, such as 2.
        if let current = try? SourceFolderIdentity.capture(at: folder) {
            guard current == expected else { return .changed }
            return expected.pathState(
                at: folder,
                allowSourceVolumeDeviceRemapping: true
            ) == .matching ? .matching : .changed
        }
        switch expected.pathState(
            at: folder,
            allowSourceVolumeDeviceRemapping: false
        ) {
        case .unavailable:
            return .unavailable
        case .changed, .matching:
            // The path still exists, so a folder that can't be captured is no
            // proof of an eject.
            return .changed
        }
    }

    static func sidecarURL(for folder: URL) -> URL {
        folder.appendingPathComponent(SessionConstants.sidecarName)
    }

    /// The folder's backup, or where its first one goes. A backup saved before
    /// iCloud rounded the folder's date keeps its name and stays in use. If
    /// there is one under the current date too, a version without this lookup
    /// started it after the rounding, and it wins. Known limit: if that version
    /// only opened a read-only folder, its file is undecided and hides earlier
    /// decisions. Backups are not merged; the earlier file stays on disk.
    /// Look it up once in each transaction: another process can add the file.
    func backupSessionURL(
        for folderIdentity: SourceFolderIdentity
    ) -> URL {
        func url(_ key: String) -> URL {
            backupDirectory.appendingPathComponent("folder-\(key).json")
        }
        let current = url(folderIdentity.storageKey)
        guard !FileManager.default.fileExists(atPath: current.path) else { return current }
        func writtenAt(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return folderIdentity.equalStorageKeys.map(url)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .max { writtenAt($0) < writtenAt($1) } ?? current
    }

    func lockURL(key: String) -> URL {
        lockDirectory.appendingPathComponent("folder-\(key).lock")
    }

    /// Read-only compatibility with releases that keyed backups by the
    /// standardized path. New writes always use `SourceFolderIdentity`.
    private func legacyBackupSessionURL(for folder: URL) -> URL {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in folder.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return backupDirectory.appendingPathComponent(
            String(format: "%016llx.json", hash)
        )
    }

    func sidecarRevision(at url: URL) -> SidecarRevision {
        do {
            let data = try DurableFileIO.readRegularFile(
                at: url,
                maximumBytes: maximumSnapshotBytes
            )
            return .content(Self.digest(data))
        } catch {
            if Self.errorMeansFileIsAbsent(error) { return .absent }
            return .unavailable
        }
    }

    private static func errorMeansFileIsAbsent(_ error: Error) -> Bool {
        if case DurableFileIO.IOError.system(_, _, let code) = error {
            return code == ENOENT
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOENT)
        }
        if nsError.domain == NSCocoaErrorDomain {
            return CocoaError.Code(rawValue: nsError.code) == .fileNoSuchFile
                || CocoaError.Code(rawValue: nsError.code)
                    == .fileReadNoSuchFile
        }
        return false
    }

    static func digest(_ data: Data) -> String {
        // `equalStorageKeys` makes 2,001 of these; `String(format:)` is 20 times slower.
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: data).flatMap {
            [digits[Int($0 >> 4)], digits[Int($0 & 15)]]
        }, as: UTF8.self)
    }
}
