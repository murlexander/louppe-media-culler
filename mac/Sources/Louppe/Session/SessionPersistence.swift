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
    private static let defaultMaximumSnapshotBytes = 512 * 1_024 * 1_024
    struct SourceFolderIdentity: Hashable, Sendable {
        let volumeRootPath: String
        let volumeUUIDString: String?
        let systemNumber: UInt64
        let fileNumber: UInt64
        let birthTime: FileOperationJournal.FileIdentity.Timestamp
        /// Every path component as it was when this access began. It only tells
        /// an absent path from a replaced one; equality doesn't use it.
        private let pathEntries: [PathEntry]

        private struct PathEntry: Hashable, Sendable {
            let pathBytes: Data
            let systemNumber: UInt64
            let fileNumber: UInt64
            let fileType: UInt32
        }

        fileprivate enum PathState {
            case matching
            case unavailable
            case changed
        }

        static func capture(at folder: URL) throws -> Self {
            // Inspect the scanner's exact URL. `.path`, standardization and
            // symlink resolution can lead from an NFC spelling to its NFD
            // sibling on a normalization-sensitive volume.
            let values = try folder.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            guard values.isDirectory == true,
                  values.isSymbolicLink != true else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let identity = try FileOperationJournal.captureIdentity(at: folder)
            guard let birthTime = identity.birthTime else {
                throw CocoaError(.fileReadUnknown)
            }
            return Self(
                volumeRootPath: identity.volumeRootPath,
                volumeUUIDString: identity.volumeUUIDString,
                systemNumber: identity.systemNumber,
                fileNumber: identity.fileNumber,
                birthTime: birthTime,
                pathEntries: try capturePathEntries(for: folder)
            )
        }

        private static func fileSystemPathBytes(
            for folder: URL
        ) throws -> Data {
            try folder.withUnsafeFileSystemRepresentation { pointer in
                guard let pointer else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                return Data(bytes: pointer, count: strlen(pointer))
            }
        }

        private static func capturePathEntries(
            for folder: URL
        ) throws -> [PathEntry] {
            let path = try fileSystemPathBytes(for: folder)
            let bytes = [UInt8](path)
            guard bytes.first == UInt8(ascii: "/"),
                  bytes.count > 1 else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            var prefixes = [Data([UInt8(ascii: "/")])]
            for index in 1..<bytes.count where bytes[index] == UInt8(ascii: "/") {
                prefixes.append(Data(bytes[..<index]))
            }
            prefixes.append(path)
            return try prefixes.map { prefix in
                let (status, _) = lstatPath(prefix)
                guard let status else {
                    throw CocoaError(.fileReadUnknown)
                }
                return PathEntry(
                    pathBytes: prefix,
                    systemNumber: UInt64(status.st_dev),
                    fileNumber: UInt64(status.st_ino),
                    fileType: UInt32(status.st_mode & mode_t(S_IFMT))
                )
            }
        }

        private static func lstatPath(
            _ path: Data
        ) -> (Darwin.stat?, Int32) {
            var terminated = [UInt8](path)
            terminated.append(0)
            var info = Darwin.stat()
            var failure: Int32 = 0
            let result = terminated.withUnsafeMutableBufferPointer { buffer in
                buffer.baseAddress!.withMemoryRebound(
                    to: CChar.self,
                    capacity: buffer.count
                ) { pointer in
                    var status: Int32
                    repeat {
                        status = Darwin.lstat(pointer, &info)
                    } while status != 0 && errno == EINTR
                    if status != 0 { failure = errno }
                    return status
                }
            }
            return result == 0 ? (info, 0) : (nil, failure)
        }

        fileprivate func pathState(
            at folder: URL,
            allowSourceVolumeDeviceRemapping: Bool
        ) -> PathState {
            guard let requestedPath = try? Self.fileSystemPathBytes(
                for: folder
            ), requestedPath == pathEntries.last?.pathBytes else {
                return .changed
            }
            for expected in pathEntries {
                let (current, failure) = Self.lstatPath(expected.pathBytes)
                guard let current else {
                    switch failure {
                    case ENOENT, ENODEV, ENXIO, ESTALE:
                        return .unavailable
                    default:
                        return .changed
                    }
                }
                // A removable volume can get a new st_dev number on remount. If
                // it has a UUID, `sourceFolderState` checks that, so allow it
                // here. Folders outside that volume keep the strict check.
                let sourceVolumeCanRemount =
                    allowSourceVolumeDeviceRemapping
                    && volumeUUIDString != nil
                    && expected.systemNumber == systemNumber
                guard (sourceVolumeCanRemount
                        || UInt64(current.st_dev) == expected.systemNumber),
                      UInt64(current.st_ino) == expected.fileNumber,
                      UInt32(current.st_mode & mode_t(S_IFMT))
                        == expected.fileType else {
                    return .changed
                }
            }
            return .matching
        }

        func matches(folder: URL) -> Bool {
            guard let current = try? Self.capture(at: folder) else { return false }
            guard self == current else { return false }
            return pathState(
                at: folder,
                allowSourceVolumeDeviceRemapping: true
            ) == .matching
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            let sameVolume: Bool
            if let uuid = lhs.volumeUUIDString {
                sameVolume = rhs.volumeUUIDString == uuid
            } else {
                sameVolume = rhs.volumeUUIDString == nil
                    && rhs.volumeRootPath == lhs.volumeRootPath
                    && rhs.systemNumber == lhs.systemNumber
            }
            return sameVolume
                && rhs.fileNumber == lhs.fileNumber
                && rhs.birthTime.isSameFolderCreationDate(as: lhs.birthTime)
        }

        func hash(into hasher: inout Hasher) {
            if let volumeUUIDString {
                hasher.combine(0)
                hasher.combine(volumeUUIDString)
            } else {
                hasher.combine(1)
                hasher.combine(volumeRootPath)
                hasher.combine(systemNumber)
            }
            // `==` tolerates iCloud's creation-date rounding, so equal values
            // may differ there; leave the date out of the hash.
            hasher.combine(fileNumber)
        }

#if LOUPPE_TEST_SEAMS
        /// Stands in for a card that got another st_dev after a remount.
        func remappingSourceSystemNumberForTesting(
            to replacement: UInt64
        ) -> Self {
            let previous = systemNumber
            let remappedEntries = pathEntries.map { entry in
                guard entry.systemNumber == previous else { return entry }
                return PathEntry(
                    pathBytes: entry.pathBytes,
                    systemNumber: replacement,
                    fileNumber: entry.fileNumber,
                    fileType: entry.fileType
                )
            }
            return Self(
                volumeRootPath: volumeRootPath,
                volumeUUIDString: volumeUUIDString,
                systemNumber: replacement,
                fileNumber: fileNumber,
                birthTime: birthTime,
                pathEntries: remappedEntries
            )
        }
#endif

        /// Holds the exact creation date, so it can differ between identities
        /// that are `==`.
        fileprivate var storageKey: String {
            SessionPersistence.digest(Data("\(undatedKey)|\(birthTime.seconds)|\(birthTime.nanoseconds)".utf8))
        }

        /// The `storageKey` of every identity that is `==` to this one.
        fileprivate var equalStorageKeys: [String] {
            let prefix = undatedKey, tolerance = type(of: birthTime).folderCreationDateTolerance, second: Int64 = 1_000_000_000
            return (birthTime.nanoseconds - tolerance...birthTime.nanoseconds + tolerance).map { nanoseconds in
                let carry: Int64 = nanoseconds < 0 ? -1 : nanoseconds / second
                return SessionPersistence.digest(Data(
                    "\(prefix)|\(birthTime.seconds + carry)|\(nanoseconds - carry * second)".utf8))
            }
        }

        /// One key for all identities that are `==`.
        fileprivate var undatedStorageKey: String {
            SessionPersistence.digest(Data(undatedKey.utf8))
        }

        private var undatedKey: String {
            let volume = volumeUUIDString.map { "uuid:\($0)" }
                ?? "legacy:\(volumeRootPath):\(systemNumber)"
            return "\(volume)|\(fileNumber)"
        }
    }

    enum SidecarRevision: Sendable, Equatable {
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

    private enum SaveGuardError: Error {
        case sourceFolderUnavailable
        case sourceFolderChanged
        case sidecarChanged
    }

    private enum SourceFolderState {
        case matching
        case unavailable
        case changed
    }

    private var latestSequenceByFolder: [String: UInt64] = [:]
    private var revisionByAccessID: [UUID: SidecarRevision] = [:]
    private var backupRevisionByAccessID: [UUID: SidecarRevision] = [:]
    private var snapshotGenerationByAccessID: [UUID: UInt64] = [:]
    /// A sidecar this access may have renamed into place just before its volume
    /// disappeared. After a reconnect, only this exact revision may be adopted.
    private var possibleCommittedSidecarRevisionByAccessID:
        [UUID: SidecarRevision] = [:]
    /// The last snapshot checked and encoded, so the next save checks and
    /// encodes only the entries that changed.
    private var keptSnapshot: EncodedSnapshot?
    /// What the last `read` found in both copies, byte for byte, until that
    /// access first saves. A save that changes nothing then writes nothing.
    private var openedSnapshot: (accessID: UUID, session: SessionFile, revision: SidecarRevision)?
    /// Files past this size (about 35,000 photos) aren't kept in memory.
    private static let maximumKeptBytes = 16 * 1_024 * 1_024
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
    private let maximumSnapshotBytes: Int
    private let backupDirectory: URL
    private let lockDirectory: URL
    private let afterSidecarReadForTesting: (@Sendable () -> Void)?
    private let beforeSaveLockForTesting: (@Sendable () -> Void)?
    private let afterSaveLockAcquiredForTesting: (@Sendable () -> Void)?
    private let afterSidecarReplaceForTesting: (@Sendable () throws -> Void)?
    private let beforeBackupValidationForTesting:
        (@Sendable () throws -> Void)?
    private let afterBackupReplaceForTesting: (@Sendable () throws -> Void)?
    private let beforeDirectorySyncRetryForTesting:
        (@Sendable (URL) throws -> Void)?

    init(
        backupDirectory: URL? = nil,
        maximumSnapshotBytesForTesting: Int? = nil,
        afterSidecarReadForTesting: (@Sendable () -> Void)? = nil,
        beforeSaveLockForTesting: (@Sendable () -> Void)? = nil,
        afterSaveLockAcquiredForTesting: (@Sendable () -> Void)? = nil,
        afterSidecarReplaceForTesting: (@Sendable () throws -> Void)? = nil,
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

    static func encodeSnapshot(_ session: SessionFile) throws -> Data {
        try snapshotEncoder().encode(session)
    }

    private static func snapshotEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    struct EncodedSnapshot: Sendable {
        let session: SessionFile
        /// Exactly what `encodeSnapshot(session)` returns.
        let data: Data
        /// Where each entry ends in `data`.
        fileprivate let entryEnds: [Int]
    }

    /// Encodes the entries at `changed` and copies every other one from `kept`.
    /// Without `kept`, encodes all of them.
    static func encodeSnapshot(
        _ session: SessionFile, reusing kept: (snapshot: EncodedSnapshot, changed: [Int])?
    ) throws -> EncodedSnapshot {
        let encoder = snapshotEncoder()
        // Sorted keys put `entries` first, so everything else follows the list.
        let head = Data(#"{"entries":["#.utf8)
        var envelope = session
        envelope.entries = []
        let shell = try encoder.encode(envelope)
        guard shell.starts(with: head) else { throw CocoaError(.coderInvalidValue) }

        var data = Data(capacity: (kept?.snapshot.data.count ?? session.entries.count * 512) + 4_096)
        data.append(head)
        var ends: [Int] = []
        ends.reserveCapacity(session.entries.count)
        func copyKept(upTo end: Int) {
            guard let old = kept?.snapshot, ends.count < end else { return }
            // Starts with the comma after the entry before it, if there is one.
            let start = ends.isEmpty ? head.count : old.entryEnds[ends.count - 1]
            let shift = data.count - start
            let range = ends.count..<end
            data.append(old.data[start..<old.entryEnds[end - 1]])
            for index in range { ends.append(old.entryEnds[index] + shift) }
        }
        for index in kept?.changed ?? Array(session.entries.indices) {
            copyKept(upTo: index)
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(try encoder.encode(session.entries[index]))
            ends.append(data.count)
        }
        copyKept(upTo: session.entries.count)
        data.append(shell[head.count...])
        return EncodedSnapshot(session: session, data: data, entryEnds: ends)
    }

    func save(
        _ session: SessionFile,
        for folder: URL,
        sequence: UInt64,
        access: AccessContext
    ) async -> SaveResult {
        let sourceFolder = folder
        let folderKey = access.folderIdentity.storageKey
        guard sequence > latestSequenceByFolder[folderKey, default: 0] else {
            return .superseded
        }
        if bothCopiesAlreadyHold(session, folder: sourceFolder, access: access) {
            latestSequenceByFolder[folderKey] = sequence
            return .savedToSidecar
        }

        // Everything in the kept snapshot passed these checks, and unchanged
        // names keep unique IDs unique, so only changed entries need them again.
        let reusable = keptSnapshot.flatMap { kept in
            session.changedEntries(since: kept.session).map { (snapshot: kept, changed: $0) }
        }
        var unchecked = session
        if let reusable { unchecked.entries = reusable.changed.map { session.entries[$0] } }
        guard Self.sessionIsValidForWrite(
            unchecked,
            sourceFolder: sourceFolder
        ) else {
            return .rejectedInvalidSnapshot
        }

        var persistedSession = session
        let assignedGeneration: UInt64?
        if session.version == SessionConstants.currentSchemaVersion {
            let currentGeneration = snapshotGenerationByAccessID[access.id]
                ?? access.initialSnapshotGeneration
            guard currentGeneration < UInt64.max else {
                // Never wrap an ordering counter and make a new snapshot look
                // older than the copy already on disk.
                return .rejectedInvalidSnapshot
            }
            let nextGeneration = currentGeneration + 1
            persistedSession.snapshotGeneration = nextGeneration
            assignedGeneration = nextGeneration
        } else {
            assignedGeneration = nil
        }

        let data: Data
        do {
            let encoded = try Self.encodeSnapshot(persistedSession, reusing: reusable)
            data = encoded.data
            keptSnapshot = data.count <= Self.maximumKeptBytes ? encoded : nil
        } catch {
            return .failed(SaveFailure(sidecar: .encoding, backup: .encoding))
        }

        // `read` would refuse a larger file. Sequence and generation stay free
        // for Retry.
        guard data.count <= maximumSnapshotBytes else {
            return .failed(SaveFailure(
                sidecar: .snapshotTooLarge,
                backup: .snapshotTooLarge
            ))
        }

        let sidecar = Self.sidecarURL(for: sourceFolder)
        let expectedRevision = revisionByAccessID[access.id]
            ?? access.sidecarRevision
        let expectedBackupRevision = backupRevisionByAccessID[access.id]
            ?? access.backupRevision

        do {
            // The first lock excludes a process that opened the folder before
            // iCloud rounded its date; the second, versions that take only it.
            // Such a version shares no lock with this session if the date was
            // rounded between their two openings.
            return try DurableFileIO.withExclusiveFileLock(
                at: lockURL(key: access.folderIdentity.undatedStorageKey),
                beforeLock: { [beforeSaveLockForTesting] in
                    beforeSaveLockForTesting?()
                }
            ) {
                try DurableFileIO.withExclusiveFileLock(
                    at: lockURL(key: folderKey)
                ) { [afterSaveLockAcquiredForTesting] in
                    afterSaveLockAcquiredForTesting?()
                    return saveWhileHoldingLock(
                        data,
                        sidecar: sidecar,
                        backup: backupSessionURL(for: access.folderIdentity),
                        sourceFolder: sourceFolder,
                        sequence: sequence,
                        folderKey: folderKey,
                        access: access,
                        expectedRevision: expectedRevision,
                        expectedBackupRevision: expectedBackupRevision,
                        assignedGeneration: assignedGeneration
                    )
                }
            }
        } catch {
            let reason = Self.failureReason(for: error)
            return .failed(SaveFailure(sidecar: reason, backup: reason))
        }
    }

    /// True when opening read this very session from both copies and neither
    /// has changed since. Only the scan date and generation would differ.
    /// Anything else, such as recovery history, an older format or a folder
    /// that turned read-only (which the save reports), saves.
    private func bothCopiesAlreadyHold(_ session: SessionFile, folder: URL, access: AccessContext) -> Bool {
        guard let opened = openedSnapshot, opened.accessID == access.id else { return false }
        openedSnapshot = nil
        return opened.session.snapshotGeneration != nil
            && session.recoveryEntries == nil && opened.session.recoveryEntries == nil
            && session.sourcePath.utf8.elementsEqual(opened.session.sourcePath.utf8)
            && session.changedEntries(since: opened.session) == []
            && FileManager.default.isWritableFile(atPath: folder.path)
            && sidecarRevision(at: Self.sidecarURL(for: folder)) == opened.revision
            && sidecarRevision(at: backupSessionURL(for: access.folderIdentity)) == opened.revision
    }

    /// The lock between processes covers all of this: reading both revisions
    /// again, replacing the sidecar, and updating or keeping the backup.
    private func saveWhileHoldingLock(
        _ data: Data,
        sidecar: URL,
        backup: URL,
        sourceFolder: URL,
        sequence: UInt64,
        folderKey: String,
        access: AccessContext,
        expectedRevision: SidecarRevision,
        expectedBackupRevision: SidecarRevision,
        assignedGeneration: UInt64?
    ) -> SaveResult {
        var effectiveSidecarRevision = expectedRevision
        switch Self.sourceFolderState(
            expected: access.folderIdentity,
            at: sourceFolder
        ) {
        case .matching:
            break
        case .unavailable:
            return saveToBackupWhileSourceUnavailable(
                data,
                backup: backup,
                sourceFolder: sourceFolder,
                sequence: sequence,
                folderKey: folderKey,
                access: access,
                expectedSidecarRevision: effectiveSidecarRevision,
                expectedBackupRevision: expectedBackupRevision,
                assignedGeneration: assignedGeneration
            )
        case .changed:
            return .sourceFolderChanged
        }
        let observedSidecarRevision = self.sidecarRevision(at: sidecar)
        let observedBackupRevision = self.sidecarRevision(at: backup)
        if Self.revisionsMatch(
            expected: effectiveSidecarRevision,
            current: observedSidecarRevision
        ) {
            if let possible = possibleCommittedSidecarRevisionByAccessID[
                access.id
            ], possible != observedSidecarRevision {
                // The old sidecar is still here, so the uncertain rename never
                // happened. Drop the exception before a later save to the backup
                // could keep it.
                possibleCommittedSidecarRevisionByAccessID.removeValue(
                    forKey: access.id
                )
            }
        } else {
            // An earlier save may have renamed the sidecar and lost the volume
            // before the folder flush. Adopt only that exact revision; anything
            // else is another writer's change.
            guard observedSidecarRevision
                    == possibleCommittedSidecarRevisionByAccessID[access.id]
            else {
                return .sidecarChanged
            }
            effectiveSidecarRevision = observedSidecarRevision
            revisionByAccessID[access.id] = observedSidecarRevision
        }
        guard Self.backupLineageAllowsSidecarSave(
            expected: expectedBackupRevision,
            current: observedBackupRevision
        ) else {
            return .sidecarChanged
        }

        let desiredRevision = SidecarRevision.content(Self.digest(data))
        let afterSidecarReplaceHook = afterSidecarReplaceForTesting
        do {
            try DurableFileIO.atomicWrite(
                data,
                to: sidecar,
                fullSync: true,
                sharesFolderSync: true,
                validateBeforeReplace: {
                    switch Self.sourceFolderState(
                        expected: access.folderIdentity,
                        at: sourceFolder
                    ) {
                    case .matching:
                        break
                    case .unavailable:
                        throw SaveGuardError.sourceFolderUnavailable
                    case .changed:
                        throw SaveGuardError.sourceFolderChanged
                    }
                    guard Self.revisionsMatch(
                        expected: effectiveSidecarRevision,
                        current: self.sidecarRevision(at: sidecar)
                    ), Self.backupLineageAllowsSidecarSave(
                        expected: expectedBackupRevision,
                        current: self.sidecarRevision(at: backup)
                    ) else {
                        throw SaveGuardError.sidecarChanged
                    }
                },
                afterReplaceForTesting: {
                    try afterSidecarReplaceHook?()
                }
            )
            let finalBackupRevision = writeBackupBestEffort(
                data,
                to: backup,
                expectedRevision: expectedBackupRevision
            )
            recordSuccessfulSave(
                accessID: access.id,
                sidecarRevision: desiredRevision,
                backupRevision: finalBackupRevision,
                assignedGeneration: assignedGeneration,
                folderKey: folderKey,
                sequence: sequence
            )
            possibleCommittedSidecarRevisionByAccessID.removeValue(
                forKey: access.id
            )
            return .savedToSidecar
        } catch SaveGuardError.sourceFolderUnavailable {
            return saveToBackupWhileSourceUnavailable(
                data,
                backup: backup,
                sourceFolder: sourceFolder,
                sequence: sequence,
                folderKey: folderKey,
                access: access,
                expectedSidecarRevision: effectiveSidecarRevision,
                expectedBackupRevision: expectedBackupRevision,
                assignedGeneration: assignedGeneration
            )
        } catch SaveGuardError.sourceFolderChanged {
            return .sourceFolderChanged
        } catch SaveGuardError.sidecarChanged {
            return .sidecarChanged
        } catch {
            var sidecarFailure = Self.failureReason(for: error)
            switch Self.sourceFolderState(
                expected: access.folderIdentity,
                at: sourceFolder
            ) {
            case .matching:
                break
            case .unavailable:
                // The sidecar can't be inspected any more, so keep its last
                // proven revision and save to the backup.
                return saveToBackupWhileSourceUnavailable(
                    data,
                    backup: backup,
                    sourceFolder: sourceFolder,
                    sequence: sequence,
                    folderKey: folderKey,
                    access: access,
                    expectedSidecarRevision: effectiveSidecarRevision,
                    expectedBackupRevision: expectedBackupRevision,
                    assignedGeneration: assignedGeneration,
                    sidecarMayContainDesiredRevision: true
                )
            case .changed:
                return .sourceFolderChanged
            }
            let observedRevision = self.sidecarRevision(at: sidecar)
            if observedRevision == desiredRevision {
                // The new bytes are visible, which doesn't prove that they are
                // durable. Retry the folder flush; if it fails, only a fully
                // flushed backup counts as success.
                effectiveSidecarRevision = desiredRevision
                recordObservedSave(
                    accessID: access.id,
                    sidecarRevision: desiredRevision,
                    backupRevision: expectedBackupRevision,
                    assignedGeneration: assignedGeneration
                )
                possibleCommittedSidecarRevisionByAccessID.removeValue(
                    forKey: access.id
                )
                do {
                    try retryDirectorySync(at: sidecar) {
                        switch Self.sourceFolderState(
                            expected: access.folderIdentity,
                            at: sourceFolder
                        ) {
                        case .matching: break
                        case .unavailable:
                            throw SaveGuardError.sourceFolderUnavailable
                        case .changed:
                            throw SaveGuardError.sourceFolderChanged
                        }
                        guard self.sidecarRevision(at: sidecar)
                                == desiredRevision else {
                            throw SaveGuardError.sidecarChanged
                        }
                    }
                    let finalBackupRevision = writeBackupBestEffort(
                        data,
                        to: backup,
                        expectedRevision: expectedBackupRevision
                    )
                    recordSuccessfulSave(
                        accessID: access.id,
                        sidecarRevision: desiredRevision,
                        backupRevision: finalBackupRevision,
                        assignedGeneration: assignedGeneration,
                        folderKey: folderKey,
                        sequence: sequence
                    )
                    return .savedToSidecar
                } catch SaveGuardError.sourceFolderUnavailable {
                    return saveToBackupWhileSourceUnavailable(
                        data,
                        backup: backup,
                        sourceFolder: sourceFolder,
                        sequence: sequence,
                        folderKey: folderKey,
                        access: access,
                        expectedSidecarRevision: desiredRevision,
                        expectedBackupRevision: expectedBackupRevision,
                        assignedGeneration: assignedGeneration
                    )
                } catch SaveGuardError.sourceFolderChanged {
                    return .sourceFolderChanged
                } catch SaveGuardError.sidecarChanged {
                    return .sidecarChanged
                } catch {
                    switch Self.sourceFolderState(
                        expected: access.folderIdentity,
                        at: sourceFolder
                    ) {
                    case .matching: break
                    case .changed: return .sourceFolderChanged
                    case .unavailable:
                        return saveToBackupWhileSourceUnavailable(
                            data,
                            backup: backup,
                            sourceFolder: sourceFolder,
                            sequence: sequence,
                            folderKey: folderKey,
                            access: access,
                            expectedSidecarRevision: desiredRevision,
                            expectedBackupRevision: expectedBackupRevision,
                            assignedGeneration: assignedGeneration
                        )
                    }
                    sidecarFailure = Self.failureReason(for: error)
                }
            }
            guard Self.revisionsMatch(
                expected: effectiveSidecarRevision,
                current: self.sidecarRevision(at: sidecar)
            ), Self.backupLineageAllowsSidecarSave(
                expected: expectedBackupRevision,
                current: self.sidecarRevision(at: backup)
            ) else {
                return .sidecarChanged
            }
            guard expectedBackupRevision != .unavailable else {
                return .failed(SaveFailure(
                    sidecar: sidecarFailure,
                    backup: .other
                ))
            }
            do {
                try writeBackup(
                    data,
                    to: backup,
                    expectedRevision: expectedBackupRevision,
                    validateBeforeReplace: {
                        switch Self.sourceFolderState(
                            expected: access.folderIdentity,
                            at: sourceFolder
                        ) {
                        case .unavailable: break
                        case .changed:
                            throw SaveGuardError.sourceFolderChanged
                        case .matching:
                            guard Self.revisionsMatch(
                                expected: effectiveSidecarRevision,
                                current: self.sidecarRevision(at: sidecar)
                            ) else {
                                throw SaveGuardError.sidecarChanged
                            }
                        }
                    }
                )
                recordSuccessfulSave(
                    accessID: access.id,
                    sidecarRevision: effectiveSidecarRevision,
                    backupRevision: desiredRevision,
                    assignedGeneration: assignedGeneration,
                    folderKey: folderKey,
                    sequence: sequence
                )
                return .savedToBackup(sidecarFailure: sidecarFailure)
            } catch SaveGuardError.sourceFolderChanged {
                return .sourceFolderChanged
            } catch SaveGuardError.sidecarChanged {
                return .sidecarChanged
            } catch {
                let backupFailure: FailureReason
                do {
                    if try recordCommittedBackupIfObserved(
                        desiredRevision: desiredRevision,
                        backup: backup,
                        folderIdentity: access.folderIdentity,
                        sourceFolder: sourceFolder,
                        accessID: access.id,
                        sidecarRevision: effectiveSidecarRevision,
                        assignedGeneration: assignedGeneration,
                        folderKey: folderKey,
                        sequence: sequence
                    ) {
                        return .savedToBackup(sidecarFailure: sidecarFailure)
                    }
                    backupFailure = Self.failureReason(for: error)
                } catch SaveGuardError.sourceFolderChanged {
                    return .sourceFolderChanged
                } catch SaveGuardError.sidecarChanged {
                    return .sidecarChanged
                } catch {
                    backupFailure = Self.failureReason(for: error)
                }
                // Keep the request retryable unless one destination flushed.
                return .failed(SaveFailure(
                    sidecar: sidecarFailure,
                    backup: backupFailure
                ))
            }
        }
    }

    /// Saves an ejected card's session to its backup, under the same lock and
    /// without touching the absent path. If another folder appears there first,
    /// this is a conflict, so that it can't inherit the ratings.
    private func saveToBackupWhileSourceUnavailable(
        _ data: Data,
        backup: URL,
        sourceFolder: URL,
        sequence: UInt64,
        folderKey: String,
        access: AccessContext,
        expectedSidecarRevision: SidecarRevision,
        expectedBackupRevision: SidecarRevision,
        assignedGeneration: UInt64?,
        sidecarMayContainDesiredRevision: Bool = false
    ) -> SaveResult {
        guard expectedBackupRevision != .unavailable else {
            return .failed(SaveFailure(
                sidecar: .volumeUnavailable,
                backup: .other
            ))
        }
        let desiredRevision = SidecarRevision.content(Self.digest(data))
        var validatedSidecarRevision = expectedSidecarRevision
        if sidecarMayContainDesiredRevision {
            // Even if the backup fails too, a reconnect may adopt these bytes.
            possibleCommittedSidecarRevisionByAccessID[access.id] =
                desiredRevision
            if let assignedGeneration {
                snapshotGenerationByAccessID[access.id] = assignedGeneration
            }
        }
        do {
            try writeBackup(
                data,
                to: backup,
                expectedRevision: expectedBackupRevision,
                validateBeforeReplace: {
                    switch Self.sourceFolderState(
                        expected: access.folderIdentity,
                        at: sourceFolder
                    ) {
                    case .unavailable:
                        validatedSidecarRevision = expectedSidecarRevision
                    case .changed:
                        throw SaveGuardError.sourceFolderChanged
                    case .matching:
                        let current = self.sidecarRevision(
                            at: Self.sidecarURL(for: sourceFolder)
                        )
                        guard Self.revisionsMatch(
                            expected: expectedSidecarRevision,
                            current: current
                        ) || (
                            sidecarMayContainDesiredRevision
                                && current == desiredRevision
                        ) || current == possibleCommittedSidecarRevisionByAccessID[access.id]
                        else {
                            throw SaveGuardError.sidecarChanged
                        }
                        validatedSidecarRevision = current
                    }
                }
            )
            recordSuccessfulSave(
                accessID: access.id,
                sidecarRevision: validatedSidecarRevision,
                backupRevision: desiredRevision,
                assignedGeneration: assignedGeneration,
                folderKey: folderKey,
                sequence: sequence
            )
            if sidecarMayContainDesiredRevision,
               validatedSidecarRevision != desiredRevision {
                possibleCommittedSidecarRevisionByAccessID[access.id] =
                    desiredRevision
            } else if validatedSidecarRevision == desiredRevision {
                possibleCommittedSidecarRevisionByAccessID.removeValue(
                    forKey: access.id
                )
            }
            return .savedToBackup(sidecarFailure: .volumeUnavailable)
        } catch SaveGuardError.sourceFolderChanged {
            return .sourceFolderChanged
        } catch SaveGuardError.sidecarChanged {
            return .sidecarChanged
        } catch {
            let possibleSidecarRevision = sidecarMayContainDesiredRevision
                    && validatedSidecarRevision != desiredRevision
                ? desiredRevision
                : nil
            let backupFailure: FailureReason
            do {
                if try recordCommittedBackupIfObserved(
                    desiredRevision: desiredRevision,
                    backup: backup,
                    folderIdentity: access.folderIdentity,
                    sourceFolder: sourceFolder,
                    accessID: access.id,
                    sidecarRevision: validatedSidecarRevision,
                    assignedGeneration: assignedGeneration,
                    folderKey: folderKey,
                    sequence: sequence,
                    possibleSidecarRevision: possibleSidecarRevision
                ) {
                    return .savedToBackup(sidecarFailure: .volumeUnavailable)
                }
                backupFailure = Self.failureReason(for: error)
            } catch SaveGuardError.sourceFolderChanged {
                return .sourceFolderChanged
            } catch SaveGuardError.sidecarChanged {
                return .sidecarChanged
            } catch {
                backupFailure = Self.failureReason(for: error)
            }
            return .failed(SaveFailure(
                sidecar: .volumeUnavailable,
                backup: backupFailure
            ))
        }
    }

    /// Convenience boundary for tests and one-shot callers. Production
    /// sessions carry the context returned by `read` through every save.
    func save(
        _ session: SessionFile,
        for folder: URL,
        sequence: UInt64
    ) async -> SaveResult {
        guard let identity = try? SourceFolderIdentity.capture(at: folder) else {
            return .sourceFolderChanged
        }
        let sidecar = Self.sidecarURL(for: folder)
        let backup = backupSessionURL(for: identity)
        let access = AccessContext(
            id: UUID(),
            folderIdentity: identity,
            sidecarRevision: self.sidecarRevision(at: sidecar),
            backupRevision: self.sidecarRevision(at: backup),
            initialSnapshotGeneration: maximumPersistedGeneration(
                for: identity,
                folder: folder
            )
        )
        revisionByAccessID[access.id] = access.sidecarRevision
        backupRevisionByAccessID[access.id] = access.backupRevision
        snapshotGenerationByAccessID[access.id] =
            access.initialSnapshotGeneration
        return await save(
            session,
            for: folder,
            sequence: sequence,
            access: access
        )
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

    private static func decodeSnapshot(_ data: Data) throws -> SessionFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionFile.self, from: data)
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

    func read(for folder: URL) async -> ReadResult {
        guard let identity = try? SourceFolderIdentity.capture(at: folder) else {
            return ReadResult(
                session: nil,
                origin: nil,
                problems: [.sourceFolderChanged]
            )
        }
        return await read(
            for: folder,
            folderIdentity: identity,
            legacySidecarRelocationAuthorization: nil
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

    /// For a sidecar owned by another folder (nested-session merge): the rules of
    /// `readCandidate` without its folder checks.
    static let maximumForeignSnapshotBytes = defaultMaximumSnapshotBytes

    static func decodeForeignSnapshot(_ data: Data) -> SessionFile? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let session = try? decoder.decode(SessionFile.self, from: data),
              SessionConstants.supportedSchemaVersions.contains(session.version),
              session.version < 3 || session.fileIDEncoding == .percentEncodedFileSystemPath,
              entriesAreValid(in: session) else { return nil }
        return normalizingExactFileIDs(in: session)
    }

    /// A snapshot with a generation is newer than one without. Without any, the
    /// scan date decides, as in older versions. Equal generations are the same
    /// save, so the sidecar wins without asking a fallible clock.
    private static func snapshotIsOlder(
        _ lhs: (location: SnapshotLocation, session: SessionFile),
        _ rhs: (location: SnapshotLocation, session: SessionFile)
    ) -> Bool {
        switch (lhs.session.snapshotGeneration, rhs.session.snapshotGeneration) {
        case let (left?, right?):
            if left != right { return left < right }
        case (.none, .some):
            return true
        case (.some, .none):
            return false
        case (.none, .none):
            if lhs.session.scannedAt != rhs.session.scannedAt {
                return lhs.session.scannedAt < rhs.session.scannedAt
            }
        }
        return lhs.location == .backup && rhs.location == .sidecar
    }

    private func maximumPersistedGeneration(
        for folderIdentity: SourceFolderIdentity,
        folder: URL
    ) -> UInt64 {
        let sourceFolder = folder
        let sidecar = Self.sidecarURL(for: sourceFolder)
        let backup = backupSessionURL(for: folderIdentity)
        let sidecarCandidate = readCandidate(
            at: sidecar,
            location: .sidecar,
            sourceFolder: sourceFolder
        ).candidate
        var backupCandidate = readCandidate(
            at: backup,
            location: .backup,
            sourceFolder: sourceFolder,
            allowsVerifiedRelocation: true
        ).candidate
        if case .absent = sidecarCandidate,
           case .absent = backupCandidate {
            backupCandidate = readCandidate(
                at: legacyBackupSessionURL(for: sourceFolder),
                location: .backup,
                sourceFolder: sourceFolder
            ).candidate
        }
        return [sidecarCandidate, backupCandidate].compactMap { candidate in
            guard case .valid(let session) = candidate else { return nil }
            return session.snapshotGeneration
        }.max() ?? 0
    }

    private static func entriesAreValid(in session: SessionFile) -> Bool {
        // Compare UTF-8 bytes: Swift strings treat Unicode spellings as equal
        // that a normalization-sensitive volume keeps as two files.
        let usesExactIDs =
            session.fileIDEncoding == .percentEncodedFileSystemPath
        var physicalFileIDs = Set<Data>()
        guard session.version >= 7 || session.recoveryEntries == nil else { return false }
        var recoveryIDs = Set<UUID>()
        for record in session.recoveryEntries ?? [] {
            guard recoveryIDs.insert(record.id).inserted,
                  record.resolvedFileID.map({ relativeFileIDKey(
                    $0, requiresCanonicalPercentEncoding: usesExactIDs
                  ) != nil }) ?? true else { return false }
            // One at a time, because several may share a filename.
            var historical = session
            historical.entries = [record.entry]
            historical.recoveryEntries = nil
            guard entriesAreValid(in: historical) else { return false }
        }
        for entry in session.entries {
            // Uniqueness uses the scanner's spelling, so the legacy literal
            // `;` and `%3B` cannot give one physical file two entries.
            guard let fileKey = relativeFileIDKey(
                    entry.filename,
                    requiresCanonicalPercentEncoding: usesExactIDs
                  ),
                  Rating(rawValue: entry.rating) != nil,
                  session.version >= 7 || entry.contentSHA256 == nil,
                  entry.contentSHA256.map({ digest in
                    digest.utf8.count == 64 && digest.utf8.allSatisfy {
                        (48...57).contains($0) || (97...102).contains($0)
                    }
                  }) ?? true,
                  session.version >= 5
                    || (entry.stars == nil
                        && entry.starsChangedAt == nil
                        && entry.colorLabel == nil
                        && entry.colorChangedAt == nil),
                  session.version >= 6
                    || entry.organizationOriginFolderPathBytes == nil,
                  entry.organizationOriginFolderPathBytes.map(
                    organizationOriginPathIsValid
                  ) ?? true,
                  session.version < 4 || entry.pairedFilename == nil,
                  session.version < 4
                    || entry.fileIdentity.map(
                        physicalFileIdentityIsValid
                    ) == true,
                  physicalFileIDs.insert(
                    Data(fileKey.utf8)
                  ).inserted else {
                return false
            }
            if let paired = entry.pairedFilename {
                guard !paired.contains("/"),
                      let pairedKey = relativeFileIDKey(
                        paired,
                        requiresCanonicalPercentEncoding: usesExactIDs
                      ) else {
                    return false
                }
                let pairedID: String
                if let separator = fileKey.lastIndex(of: "/") {
                    pairedID =
                        "\(fileKey[..<separator])/\(pairedKey)"
                } else {
                    pairedID = pairedKey
                }
                guard physicalFileIDs.insert(
                    Data(pairedID.utf8)
                ).inserted else {
                    return false
                }
            }
        }
        return true
    }

    private static func organizationOriginPathIsValid(_ path: Data) -> Bool {
        if path.isEmpty { return true }
        guard path.count <= 16_384,
              !path.contains(0),
              path.first != UInt8(ascii: "/"),
              path.last != UInt8(ascii: "/") else {
            return false
        }
        let components = [UInt8](path)
            .split(separator: UInt8(ascii: "/"))
        return !components.isEmpty && components.allSatisfy {
            !$0.isEmpty
                && Data($0) != Data(".".utf8)
                && Data($0) != Data("..".utf8)
        }
    }

    private static func physicalFileIdentityIsValid(
        _ identity: FileOperationJournal.FileIdentity
    ) -> Bool {
        guard (identity.volumeRootPath as NSString).isAbsolutePath,
              identity.volumeUUIDString?.isEmpty != true,
              let logicalSize = identity.logicalSize,
              logicalSize >= 0,
              let modificationTime = identity.modificationTime,
              let statusChangeTime = identity.statusChangeTime,
              let birthTime = identity.birthTime else {
            return false
        }
        return [modificationTime, statusChangeTime, birthTime].allSatisfy {
            (0..<1_000_000_000).contains($0.nanoseconds)
        }
    }

    /// The key that identifies `fileID`'s physical file, or nil when the ID
    /// is invalid. Exact IDs key by the scanner's spelling; legacy IDs by
    /// their own bytes.
    private static func relativeFileIDKey(
        _ fileID: String,
        requiresCanonicalPercentEncoding: Bool
    ) -> String? {
        guard !fileID.isEmpty,
              !fileID.hasPrefix("/"),
              !fileID.hasSuffix("/"),
              !fileID.contains("//") else {
            return nil
        }
        if requiresCanonicalPercentEncoding {
            return canonicalExactFileID(fileID)
        }
        let components = (fileID as NSString).pathComponents
        return !components.contains(".") && !components.contains("..") ? fileID : nil
    }

    /// Rewrites a literal `;` in an exact ID to the scanner's spelling (see
    /// `canonicalExactFileID`), so the scanned file is found by its `file.id`.
    /// Run only on snapshots that passed `entriesAreValid`.
    static func normalizingExactFileIDs(in session: SessionFile) -> SessionFile {
        guard session.fileIDEncoding == .percentEncodedFileSystemPath else { return session }
        func hasSemicolon(_ id: String) -> Bool { id.utf8.contains(0x3B) }
        func canonical(_ id: String) -> String {
            hasSemicolon(id) ? canonicalExactFileID(id) ?? id : id
        }
        func needsRewrite(_ entry: SessionEntry) -> Bool {
            hasSemicolon(entry.filename) || entry.pairedFilename.map(hasSemicolon) == true
        }
        // Usually nothing changes. Writing through `result.entries` would copy the
        // whole array on every open (tens of MB at 100,000 files).
        guard session.entries.contains(where: needsRewrite)
                || session.recoveryEntries?.contains(where: {
                    needsRewrite($0.entry) || $0.resolvedFileID.map(hasSemicolon) == true
                }) == true else { return session }
        func normalize(_ entry: inout SessionEntry) {
            entry.filename = canonical(entry.filename)
            entry.pairedFilename = entry.pairedFilename.map(canonical)
        }
        var result = session
        for index in result.entries.indices { normalize(&result.entries[index]) }
        if let records = result.recoveryEntries {
            result.recoveryEntries = records.map { record in
                var record = record
                normalize(&record.entry)
                record.resolvedFileID = record.resolvedFileID.map(canonical)
                return record
            }
        }
        return result
    }

    /// The scanner's spelling of a schema-3 ID, which is the file's percent-encoded
    /// path below the opened folder (`FolderScanner.scannerURL`), or nil when it is
    /// invalid. Decoding and rebuilding keeps malformed escapes, direct Unicode and
    /// other spellings from naming one file twice.
    ///
    /// Compatibility: 1.7–1.14 validated against Swift's
    /// `URL(fileURLWithFileSystemRepresentation:)`, which on current macOS
    /// leaves `;` literal while the scanner writes `%3B`. That rejected every
    /// save of a folder with such a name. The literal-`;` spelling stays
    /// accepted (keyed, and normalized on read, to `%3B`) so no sidecar the
    /// old reader accepted is now refused.
    static func canonicalExactFileID(_ fileID: String) -> String? {
        let encoded = Array(fileID.utf8)
        guard encoded.allSatisfy({ $0 < 0x80 }) else { return nil }
        // Unreserved bytes and `/` are never escaped, so typical camera names
        // need no URL.
        if encoded.allSatisfy(isUnreservedOrSeparator) {
            return componentsAreValid(encoded[...]) ? fileID : nil
        }

        var raw: [UInt8] = []
        raw.reserveCapacity(encoded.count)
        var index = 0
        while index < encoded.count {
            let byte = encoded[index]
            if byte == 0x25 {
                guard index + 2 < encoded.count,
                      let high = hexadecimalNibble(encoded[index + 1]),
                      let low = hexadecimalNibble(encoded[index + 2]) else {
                    return nil
                }
                raw.append((high << 4) | low)
                index += 3
            } else {
                raw.append(byte)
                index += 1
            }
        }
        // Swift's URL replaced invalid UTF-8 with U+FFFD, so 1.7–1.14 never
        // accepted such names; keep refusing them rather than widen the guard.
        guard !raw.contains(0), String(bytes: raw, encoding: .utf8) != nil else { return nil }
        guard componentsAreValid(raw[...]) else { return nil }

        var representation = [Int8(bitPattern: 0x2F)]
        representation.append(
            contentsOf: raw.map(Int8.init(bitPattern:))
        )
        representation.append(0)
        let canonical = representation.withUnsafeBufferPointer { buffer in
            FolderScanner.scannerURL(
                fileSystemRepresentation: buffer.baseAddress!,
                isDirectory: false
            ).path(percentEncoded: true)
        }
        guard canonical.hasPrefix("/") else { return nil }
        let key = String(canonical.dropFirst())
        if Data(key.utf8) == Data(fileID.utf8) { return key }
        // The 1.7–1.14 spelling: every `%3B` escape as a literal `;`. In a
        // canonical key `%` only starts an escape, so this is exact.
        return Data(key.replacingOccurrences(of: "%3B", with: ";").utf8)
            == Data(fileID.utf8) ? key : nil
    }

    /// Non-empty components other than `.` and `..`, split on `/`.
    private static func componentsAreValid(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.split(separator: 0x2F, omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty
                && !($0.count == 1 && $0.first == 0x2E)
                && !($0.count == 2 && $0.first == 0x2E && $0.last == 0x2E)
        }
    }

    /// ALPHA, DIGIT, `-`, `.`, `_`, `~` (RFC 3986 unreserved) and `/`.
    private static func isUnreservedOrSeparator(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E, 0x2F: return true
        default: return false
        }
    }

    private static func hexadecimalNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    /// The rules of `read`, so that a save never writes what it would refuse.
    private static func sessionIsValidForWrite(
        _ session: SessionFile,
        sourceFolder: URL
    ) -> Bool {
        guard SessionConstants.supportedSchemaVersions.contains(session.version),
              session.version < 3
                || session.fileIDEncoding == .percentEncodedFileSystemPath,
              entriesAreValid(in: session) else {
            return false
        }
        let recordedFolder = URL(fileURLWithPath: session.sourcePath)
            .resolvingSymlinksInPath().standardizedFileURL
        let requestedFolder = sourceFolder
            .resolvingSymlinksInPath().standardizedFileURL
        return recordedFolder.path == requestedFolder.path
    }

    private func recordSuccessfulSave(
        accessID: UUID,
        sidecarRevision: SidecarRevision,
        backupRevision: SidecarRevision,
        assignedGeneration: UInt64?,
        folderKey: String,
        sequence: UInt64
    ) {
        recordObservedSave(
            accessID: accessID,
            sidecarRevision: sidecarRevision,
            backupRevision: backupRevision,
            assignedGeneration: assignedGeneration
        )
        latestSequenceByFolder[folderKey] = sequence
    }

    /// The next save starts from a rename that was seen. Without the sequence,
    /// the request isn't done, so Retry still works.
    private func recordObservedSave(
        accessID: UUID,
        sidecarRevision: SidecarRevision,
        backupRevision: SidecarRevision,
        assignedGeneration: UInt64?
    ) {
        revisionByAccessID[accessID] = sidecarRevision
        backupRevisionByAccessID[accessID] = backupRevision
        if let assignedGeneration {
            snapshotGenerationByAccessID[accessID] = assignedGeneration
        }
    }

    private func retryDirectorySync(
        at snapshot: URL,
        validate: () throws -> Void
    ) throws {
        try beforeDirectorySyncRetryForTesting?(snapshot)
        try validate()
        try DurableFileIO.syncDirectory(
            snapshot.deletingLastPathComponent(),
            fullSync: true
        )
        try validate()
    }

    /// True if the new bytes are at the backup path and the missing flush worked.
    private func recordCommittedBackupIfObserved(
        desiredRevision: SidecarRevision,
        backup: URL,
        folderIdentity: SourceFolderIdentity,
        sourceFolder: URL,
        accessID: UUID,
        sidecarRevision: SidecarRevision,
        assignedGeneration: UInt64?,
        folderKey: String,
        sequence: UInt64,
        possibleSidecarRevision: SidecarRevision? = nil
    ) throws -> Bool {
        guard self.sidecarRevision(at: backup) == desiredRevision else {
            return false
        }
        recordObservedSave(
            accessID: accessID,
            sidecarRevision: sidecarRevision,
            backupRevision: desiredRevision,
            assignedGeneration: assignedGeneration
        )
        if let possibleSidecarRevision {
            possibleCommittedSidecarRevisionByAccessID[accessID] =
                possibleSidecarRevision
        }
        try retryDirectorySync(at: backup) {
            switch Self.sourceFolderState(expected: folderIdentity, at: sourceFolder) {
            case .unavailable: break
            case .changed: throw SaveGuardError.sourceFolderChanged
            case .matching:
                let observed = self.sidecarRevision(at: Self.sidecarURL(for: sourceFolder))
                guard Self.revisionsMatch(expected: sidecarRevision, current: observed)
                        || observed == possibleCommittedSidecarRevisionByAccessID[accessID]
                else { throw SaveGuardError.sidecarChanged }
            }
            guard self.sidecarRevision(at: backup) == desiredRevision else {
                throw SaveGuardError.sidecarChanged
            }
        }
        recordSuccessfulSave(
            accessID: accessID,
            sidecarRevision: sidecarRevision,
            backupRevision: desiredRevision,
            assignedGeneration: assignedGeneration,
            folderKey: folderKey,
            sequence: sequence
        )
        return true
    }

    /// After a durable sidecar the backup may fail. `atomicWrite` can report a
    /// failed folder flush after its rename worked, so the bytes decide.
    private func writeBackupBestEffort(
        _ data: Data,
        to backup: URL,
        expectedRevision: SidecarRevision
    ) -> SidecarRevision {
        // An unreadable backup can't be compared, so it stays as it is.
        guard expectedRevision != .unavailable else { return .unavailable }
        let desiredRevision = SidecarRevision.content(Self.digest(data))
        do {
            try writeBackup(
                data,
                to: backup,
                expectedRevision: expectedRevision
            )
            return desiredRevision
        } catch {
            let observed = self.sidecarRevision(at: backup)
            if observed == desiredRevision || observed == expectedRevision {
                return observed
            }
            // Another writer changed the backup. The next save must fail until
            // the folder is read again.
            return .unavailable
        }
    }

    private func writeBackup(
        _ data: Data,
        to backup: URL,
        expectedRevision: SidecarRevision,
        validateBeforeReplace: () throws -> Void = {}
    ) throws {
        try FileManager.default.createDirectory(
            at: backupDirectory,
            withIntermediateDirectories: true
        )
        let beforeValidationForTesting = beforeBackupValidationForTesting
        let afterReplaceForTesting = afterBackupReplaceForTesting
        try DurableFileIO.atomicWrite(
            data,
            to: backup,
            fullSync: true,
            sharesFolderSync: true,
            validateBeforeReplace: {
                try beforeValidationForTesting?()
                try validateBeforeReplace()
                guard Self.revisionsMatch(
                    expected: expectedRevision,
                    current: self.sidecarRevision(at: backup)
                ) else {
                    throw SaveGuardError.sidecarChanged
                }
            },
            afterReplaceForTesting: {
                try afterReplaceForTesting?()
            }
        )
    }

    /// Tells an ejected folder from another folder at the same path. Only an
    /// absent one may save to the backup without checking its identity.
    private static func sourceFolderState(
        expected: SourceFolderIdentity,
        at folder: URL
    ) -> SourceFolderState {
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
    private func backupSessionURL(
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

    private func lockURL(key: String) -> URL {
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

    private func sidecarRevision(at url: URL) -> SidecarRevision {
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

    private static func revisionsMatch(
        expected: SidecarRevision,
        current: SidecarRevision
    ) -> Bool {
        switch (expected, current) {
        case (.absent, .absent):
            return true
        case (.content(let lhs), .content(let rhs)):
            return lhs == rhs
        case (.unavailable, _), (_, .unavailable),
             (.absent, .content), (.content, .absent):
            return false
        }
    }

    private static func backupLineageAllowsSidecarSave(
        expected: SidecarRevision,
        current: SidecarRevision
    ) -> Bool {
        if expected == .unavailable {
            // The sidecar may be saved only while the backup stays unreadable. If
            // it is readable or gone now, it changed, and a stale generation
            // could outrank a newer save that only the backup holds.
            return current == .unavailable
        }
        return revisionsMatch(expected: expected, current: current)
    }

    private static func digest(_ data: Data) -> String {
        // `equalStorageKeys` makes 2,001 of these; `String(format:)` is 20 times slower.
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: data).flatMap {
            [digits[Int($0 >> 4)], digits[Int($0 & 15)]]
        }, as: UTF8.self)
    }

    private static func failureReason(for error: Error) -> FailureReason {
        if case let DurableFileIO.IOError.system(operation, _, code) = error {
            if operation == "wait for persistence lock" { return .busy }
            return failureReason(forPOSIXCode: Int(code))
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: nsError.code) {
            case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly:
                return .permissionDenied
            case .fileWriteOutOfSpace:
                return .outOfSpace
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return .volumeUnavailable
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return failureReason(forPOSIXCode: nsError.code)
        }
        return .other
    }

    private static func failureReason(forPOSIXCode code: Int) -> FailureReason {
        switch code {
        case Int(EACCES), Int(EPERM), Int(EROFS):
            return .permissionDenied
        case Int(ENOSPC):
            return .outOfSpace
        case Int(ENOENT), Int(ENODEV):
            return .volumeUnavailable
        default:
            return .other
        }
    }
}
