import Darwin
import Foundation

extension SessionPersistence {
    private enum SaveGuardError: Error {
        case sourceFolderUnavailable
        case sourceFolderChanged
        case sidecarChanged
    }

    /// Everything one save works with, fixed once it holds the lock.
    private struct SaveTransaction {
        let data: Data
        /// What a copy has once `data` is in it.
        let newRevision: SidecarRevision
        let access: AccessContext
        let folder: URL
        let sidecar: URL
        let backup: URL
        let sequence: UInt64
        let generation: UInt64?
        /// The only contents this save may replace.
        var sidecarRevision: SidecarRevision
        let backupRevision: SidecarRevision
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
                    return try saveWhileHoldingLock(SaveTransaction(
                        data: data,
                        newRevision: .content(Self.digest(data)),
                        access: access,
                        folder: sourceFolder,
                        sidecar: Self.sidecarURL(for: sourceFolder),
                        backup: backupSessionURL(for: access.folderIdentity),
                        sequence: sequence,
                        generation: assignedGeneration,
                        sidecarRevision: revisionByAccessID[access.id] ?? access.sidecarRevision,
                        backupRevision: backupRevisionByAccessID[access.id] ?? access.backupRevision
                    ))
                }
            }
        } catch SaveGuardError.sourceFolderChanged {
            return .sourceFolderChanged
        } catch SaveGuardError.sidecarChanged {
            return .sidecarChanged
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
    private func saveWhileHoldingLock(_ transaction: SaveTransaction) throws -> SaveResult {
        var save = transaction
        do {
            return try saveToSidecar(&save)
        } catch SaveGuardError.sourceFolderUnavailable {
            // An ejected card's session goes to its backup, without touching the
            // absent path. What its sidecar may hold counts again when it is back.
            return try saveToBackup(save, sidecarFailure: .volumeUnavailable)
        }
    }

    private func requireFolder(of save: SaveTransaction) throws {
        switch Self.sourceFolderState(expected: save.access.folderIdentity, at: save.folder) {
        case .matching: break
        case .unavailable: throw SaveGuardError.sourceFolderUnavailable
        case .changed: throw SaveGuardError.sourceFolderChanged
        }
    }

    private func requireReplaceableCopies(_ save: SaveTransaction) throws {
        guard Self.revisionsMatch(
            expected: save.sidecarRevision,
            current: sidecarRevision(at: save.sidecar)
        ), Self.backupLineageAllowsSidecarSave(
            expected: save.backupRevision,
            current: sidecarRevision(at: save.backup)
        ) else {
            throw SaveGuardError.sidecarChanged
        }
    }

    private func saveToSidecar(_ save: inout SaveTransaction) throws -> SaveResult {
        let accessID = save.access.id
        try requireFolder(of: save)
        let observed = sidecarRevision(at: save.sidecar)
        // Again, so that a card that vanishes in between goes to the backup and
        // doesn't look like one without a sidecar.
        try requireFolder(of: save)
        let observedBackup = sidecarRevision(at: save.backup)
        let possible = possibleCommittedSidecarRevisionByAccessID[accessID]
        if Self.revisionsMatch(expected: save.sidecarRevision, current: observed) {
            if possible != observed, observed != .absent {
                // The old sidecar is still here, so the uncertain rename never
                // happened. Drop the exception before a later save to the backup
                // could keep it. A missing one proves nothing: the card may have
                // been away for just that moment.
                possibleCommittedSidecarRevisionByAccessID[accessID] = nil
            }
        } else {
            // An earlier save may have renamed the sidecar and lost the volume
            // before the folder flush. Adopt only that exact revision; anything
            // else is another writer's change.
            guard observed == possible else { throw SaveGuardError.sidecarChanged }
            save.sidecarRevision = observed
            revisionByAccessID[accessID] = observed
        }
        guard Self.backupLineageAllowsSidecarSave(
            expected: save.backupRevision,
            current: observedBackup
        ) else {
            throw SaveGuardError.sidecarChanged
        }

        var reachedRename = false
        do {
            try DurableFileIO.atomicWrite(
                save.data,
                to: save.sidecar,
                fullSync: true,
                sharesFolderSync: true,
                validateBeforeReplace: {
                    try requireFolder(of: save)
                    try requireReplaceableCopies(save)
                    reachedRename = true
                },
                afterReplaceForTesting: { [afterSidecarReplaceForTesting] in
                    try afterSidecarReplaceForTesting?()
                }
            )
        } catch let error where !(error is SaveGuardError) {
            return try finishFailedSidecarWrite(&save, error: error, reachedRename: reachedRename)
        }
        return finishSidecarSave(save)
    }

    private func finishSidecarSave(_ save: SaveTransaction) -> SaveResult {
        recordSuccessfulSave(
            save,
            sidecar: save.newRevision,
            backup: writeBackupBestEffort(save)
        )
        possibleCommittedSidecarRevisionByAccessID[save.access.id] = nil
        return .savedToSidecar
    }

    private func finishFailedSidecarWrite(
        _ save: inout SaveTransaction,
        error: Error,
        reachedRename: Bool
    ) throws -> SaveResult {
        var sidecarFailure = Self.failureReason(for: error)
        let accessID = save.access.id
        // Read before the folder check: if the card vanishes in between, a
        // missing sidecar must not pass for one that was really inspected.
        let visible = sidecarRevision(at: save.sidecar)
        let oldIsVisible = visible != .absent && visible == save.sidecarRevision
        if reachedRename && !oldIsVisible {
            // The new bytes may be in place, and no later check can rule it out
            // while a card is failing. Another save may adopt exactly them, and
            // needs a higher generation. If they can't be there, a raised one
            // would let this backup outrank newer ratings from another Mac.
            possibleCommittedSidecarRevisionByAccessID[accessID] = save.newRevision
            if let generation = save.generation { snapshotGenerationByAccessID[accessID] = generation }
        }
        try requireFolder(of: save)
        try afterFailedSaveFolderCheckForTesting?()
        if visible == save.newRevision {
            // The new bytes are visible, which doesn't prove that they are
            // durable. Retry the folder flush; if it fails, only a fully
            // flushed backup counts as success.
            save.sidecarRevision = save.newRevision
            recordObservedSave(save, sidecar: save.newRevision, backup: save.backupRevision)
            possibleCommittedSidecarRevisionByAccessID[accessID] = nil
            do {
                try retryDirectorySync(at: save.sidecar) {
                    try requireFolder(of: save)
                    guard sidecarRevision(at: save.sidecar) == save.newRevision else {
                        throw SaveGuardError.sidecarChanged
                    }
                }
                return finishSidecarSave(save)
            } catch let error where !(error is SaveGuardError) {
                try requireFolder(of: save)
                sidecarFailure = Self.failureReason(for: error)
            }
        }
        try requireReplaceableCopies(save)
        return try saveToBackup(save, sidecarFailure: sidecarFailure)
    }

    /// Makes the backup the newest copy. If another folder is at the path now,
    /// this is a conflict, so that it can't inherit the ratings.
    private func saveToBackup(
        _ save: SaveTransaction,
        sidecarFailure: FailureReason
    ) throws -> SaveResult {
        guard save.backupRevision != .unavailable else {
            return .failed(SaveFailure(sidecar: sidecarFailure, backup: .other))
        }
        var sidecar = save.sidecarRevision
        do {
            try writeBackup(save) {
                sidecar = try requireSidecar(save.sidecarRevision, of: save)
            }
            recordSuccessfulSave(save, sidecar: sidecar, backup: save.newRevision)
            if sidecar == save.newRevision {
                possibleCommittedSidecarRevisionByAccessID[save.access.id] = nil
            }
            return .savedToBackup(sidecarFailure: sidecarFailure)
        } catch let error where !(error is SaveGuardError) {
            var backupError = error
            do {
                if try finishVisibleBackup(save, sidecar: sidecar) {
                    return .savedToBackup(sidecarFailure: sidecarFailure)
                }
            } catch let error where !(error is SaveGuardError) {
                backupError = error
            }
            // Keep the request retryable unless one destination flushed.
            return .failed(SaveFailure(
                sidecar: sidecarFailure,
                backup: Self.failureReason(for: backupError)
            ))
        }
    }

    /// The revision of a sidecar that is still the expected one. An absent folder
    /// can't be inspected, so the expected revision stands. If it came back, its
    /// sidecar may also be the one that an earlier save perhaps left there.
    private func requireSidecar(
        _ expected: SidecarRevision,
        of save: SaveTransaction
    ) throws -> SidecarRevision {
        do {
            try requireFolder(of: save)
        } catch SaveGuardError.sourceFolderUnavailable {
            return expected
        }
        let current = sidecarRevision(at: save.sidecar)
        guard Self.revisionsMatch(expected: expected, current: current)
                || current == possibleCommittedSidecarRevisionByAccessID[save.access.id]
        else {
            throw SaveGuardError.sidecarChanged
        }
        return current
    }

    private func recordSuccessfulSave(
        _ save: SaveTransaction,
        sidecar: SidecarRevision,
        backup: SidecarRevision
    ) {
        recordObservedSave(save, sidecar: sidecar, backup: backup)
        latestSequenceByFolder[save.access.folderIdentity.storageKey] = save.sequence
    }

    /// The next save starts from a rename that was seen. Without the sequence,
    /// the request isn't done, so Retry still works.
    private func recordObservedSave(
        _ save: SaveTransaction,
        sidecar: SidecarRevision,
        backup: SidecarRevision
    ) {
        revisionByAccessID[save.access.id] = sidecar
        backupRevisionByAccessID[save.access.id] = backup
        if let generation = save.generation {
            snapshotGenerationByAccessID[save.access.id] = generation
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
    private func finishVisibleBackup(_ save: SaveTransaction, sidecar: SidecarRevision) throws -> Bool {
        guard sidecarRevision(at: save.backup) == save.newRevision else { return false }
        recordObservedSave(save, sidecar: sidecar, backup: save.newRevision)
        try retryDirectorySync(at: save.backup) {
            _ = try requireSidecar(sidecar, of: save)
            guard sidecarRevision(at: save.backup) == save.newRevision else {
                throw SaveGuardError.sidecarChanged
            }
        }
        recordSuccessfulSave(save, sidecar: sidecar, backup: save.newRevision)
        return true
    }

    /// After a durable sidecar the backup may fail. `atomicWrite` can report a
    /// failed folder flush after its rename worked, so the bytes decide.
    private func writeBackupBestEffort(_ save: SaveTransaction) -> SidecarRevision {
        // An unreadable backup can't be compared, so it stays as it is.
        guard save.backupRevision != .unavailable else { return .unavailable }
        do {
            try writeBackup(save)
            return save.newRevision
        } catch {
            let observed = sidecarRevision(at: save.backup)
            // Another writer changed the backup. The next save must fail until
            // the folder is read again.
            return observed == save.newRevision || observed == save.backupRevision ? observed : .unavailable
        }
    }

    private func writeBackup(
        _ save: SaveTransaction,
        validateBeforeReplace: () throws -> Void = {}
    ) throws {
        try FileManager.default.createDirectory(
            at: backupDirectory,
            withIntermediateDirectories: true
        )
        try DurableFileIO.atomicWrite(
            save.data,
            to: save.backup,
            fullSync: true,
            sharesFolderSync: true,
            validateBeforeReplace: {
                try beforeBackupValidationForTesting?()
                try validateBeforeReplace()
                guard Self.revisionsMatch(
                    expected: save.backupRevision,
                    current: sidecarRevision(at: save.backup)
                ) else {
                    throw SaveGuardError.sidecarChanged
                }
            },
            afterReplaceForTesting: { [afterBackupReplaceForTesting] in
                try afterBackupReplaceForTesting?()
            }
        )
    }

    static func revisionsMatch(
        expected: SidecarRevision,
        current: SidecarRevision
    ) -> Bool {
        expected == current && expected != .unavailable
    }

    static func backupLineageAllowsSidecarSave(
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

    static func failureReason(for error: Error) -> FailureReason {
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

    static func failureReason(forPOSIXCode code: Int) -> FailureReason {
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
