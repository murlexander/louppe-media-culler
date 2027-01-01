import Darwin
import Foundation

extension SessionPersistence {
    private enum SaveGuardError: Error {
        case sourceFolderUnavailable
        case sourceFolderChanged
        case sidecarChanged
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

    static func revisionsMatch(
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
