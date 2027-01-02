import Darwin
import Foundation

extension FileOperationJournal {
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

    /// Reconciles every *active* operation without overwriting an existing
    /// path. Move restores its conservative source state. Copy keeps every
    /// identity-verified staged or completed file, except a staged one whose final
    /// name another app took: that one goes if its original is still exact. An
    /// intentional Clean Up accepts the files exactly where they are. Only explicit
    /// Trash undo recovery moves a trashed file back to its source path.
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

        /// Louppe's file at either reserved path, for the caller to prove. Two are
        /// ambiguous, and neither is touched, unless the final name is another app's.
        private func ownedFile(reportedAs name: URL) throws -> URL? {
            let hasTemporary = isOccupiedOrUnknown(temporary)
            if !isOccupiedOrUnknown(destination) || isDestinationForeign {
                return hasTemporary ? temporary : nil
            }
            guard !hasTemporary else { throw RecoveryError.multipleRecoveryCandidates(name) }
            return destination
        }

        /// Another app took the final name before Louppe's rename. Louppe's file
        /// keeps its inode there, so a different one is never Louppe's.
        private var isDestinationForeign: Bool {
            switch state?.state {
            case .rolledBack:
                // Written only once Louppe's file is durably gone from both names.
                return true
            case .completed:
                // It was seen there. What replaced it is the photographer's to judge.
                return false
            case .started, .staged, nil:
                guard let ours = state?.resolvedIdentity ?? (try? captureIdentity(at: temporary)),
                      let taken = try? DurableFileIO.status(of: destination) else { return false }
                return UInt64(taken.st_ino) != ours.fileNumber
            }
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
                if isOccupiedOrUnknown(destination) {
                    return try removePartialCopy(copy, identity: identity)
                }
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
                if isOccupiedOrUnknown(destination) {
                    // Another app has the final name. The copy goes only while its
                    // original is still exact: otherwise it may be the last one.
                    guard completedCopyMatchesSource(copy, identity: identity) else {
                        throw RecoveryError.multipleRecoveryCandidates(source)
                    }
                    try setLock(0, onCopy: copy, identity: identity)
                    return try removePartialCopy(copy, identity: identity)
                }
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
            try FileRetirement.retireOwnedCopy(copy, via: temporary, identity: identity)
            guard !isOccupiedOrUnknown(temporary) else {
                throw RecoveryError.unverifiedOwnedFile(temporary)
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
            try FileRetirement.retireOwnedCopy(
                url, via: temporary, identity: identity, rename: rename, sync: sync
            ) { retired in
                guard contentsEqual(source, temporary) else {
                    throw RecoveryError.contentMismatch(source, temporary)
                }
                try requireUnchanged(retired, at: temporary)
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
}
