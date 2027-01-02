import Foundation

/// The only saved-decision restoration policy. It runs against worker-owned
/// files before publication, so a failed opening changes nothing.
struct SessionOpeningRestoration: Sendable {
    private(set) var items: [PhotoItem]
    let sessionRecoveryEntries: [SessionRecoveryEntry]
    let sessionContentProofs: [String: SessionContentProof]
    let retainedMissingSessionEntries: [SessionEntry]
    let restoredOrganizationOrigins: [String: Data]
    /// Nothing can be restored here: only Open as New Session goes on.
    let relocatedLegacySessionHasNoFilenameMatch: Bool
    let unmatchedLegacyPhysicalFileCount: Int
    let legacySessionNeedsConfirmation: Bool
    let hasIdentityConflicts: Bool
    /// Photos another app rewrote, whose date belongs to them alone. Newer
    /// marks in other folders' sessions still match them by it.
    var rewrittenFileIDs = Set<String>()
    /// What `NestedSessionMerge` applied on top of this restoration.
    var nestedSessionMerge = NestedSessionMerge.Summary()

    /// Other folders' sidecars merge only into a session that can save without a
    /// prompt.
    func permitsNestedSessionMerge(persistenceResult: SessionPersistence.ReadResult) -> Bool {
        persistenceResult.blockingMessage == nil && persistenceResult.access != nil
            && !relocatedLegacySessionHasNoFilenameMatch && !legacySessionNeedsConfirmation
    }

    func permitsPreview(persistenceResult: SessionPersistence.ReadResult) -> Bool {
        persistenceResult.blockingMessage == nil && persistenceResult.access != nil
            && !items.isEmpty && !relocatedLegacySessionHasNoFilenameMatch
            && !legacySessionNeedsConfirmation && !hasIdentityConflicts
    }

    /// Enrichment keeps each file's review metadata, so restoration doesn't
    /// run again.
    func replacingItems(_ items: [PhotoItem]) -> Self {
        var replaced = self
        replaced.items = items
        return replaced
    }

    static func prepare(
        scanned: [PhotoItem],
        url: URL,
        persistenceResult: SessionPersistence.ReadResult,
        replaceSavedSession: Bool,
        isSelection: Bool = false,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> Self {
        if isCancelled() { throw CancellationError() }
        let loaded = scanned
        var sessionContentProofs: [String: SessionContentProof] = [:]
        var retainedMissingSessionEntries: [SessionEntry] = []
        var sessionRecoveryEntries = replaceSavedSession ? []
            : persistenceResult.session?.recoveryEntries ?? []
        // `index` is the item that now has the saved name, if it may be the same photo.
        var pendingConflictEntries: [(entry: SessionEntry, index: Int?, file: PhotoFile)] = []
        var unmatchedFiles: [PhotoFile] = []
        var rewrittenFileIDs = Set<String>()
        var consumedPersistedFileIDs = Set<SessionRatingIndex.ExactName>()
        var restoredOrganizationOrigins: [String: Data] = [:]
        var relocatedLegacySessionHasNoFilenameMatch = false
        var unmatchedLegacyPhysicalFileCount = 0
        var legacySessionNeedsConfirmation = false
        if !replaceSavedSession, var session = persistenceResult.session {
            var ratingIndex = SessionRatingIndex(session: session)
            if ratingIndex.mayNameFilesInAnotherUnicodeForm(loaded),
               let respelled = session.respellingNames(toMatch: loaded) {
                session = respelled
                ratingIndex = SessionRatingIndex(session: session)
                sessionRecoveryEntries = session.recoveryEntries ?? []
            }
            let isOnCamera = loaded.first.map { CameraFolder.containing($0.primaryFile.url) != nil } ?? false
            let savedEntries = Dictionary(uniqueKeysWithValues: session.entries.map {
                (SessionRatingIndex.ExactName($0.filename), $0)
            })
            lazy var scannedNames = Set(scanned.flatMap(\.individualFiles).map { SessionRatingIndex.ExactName($0.id) })
            for i in loaded.indices {
                if isCancelled() { throw CancellationError() }
                for file in loaded[i].individualFiles {
                    switch ratingIndex.lookup(for: file) {
                    case .match(let match):
                        let persistedName = match.persistedName
                        if let saved = savedEntries[persistedName],
                           let digest = saved.contentSHA256,
                           let savedIdentity = saved.fileIdentity,
                           let identity = file.scannedIdentity,
                           SessionRatingIndex.persistedIdentityMatches(expected: savedIdentity, actual: identity),
                           savedIdentity.statusChangeTime == identity.statusChangeTime {
                            // Rating matching permits rename-related ctime changes;
                            // cached content proof requires the full saved revision.
                            sessionContentProofs[file.id] = SessionContentProof(
                                identity: identity, sha256: digest
                            )
                        }
                        consumedPersistedFileIDs.insert(
                            persistedName
                        )
                        let place = SessionRatingIndex.ExactName(file.id)
                        // With one of two cards out, a photo can take the place of one that comes back later.
                        // Earlier versions could save one file under both Unicode forms of its name.
                        if place != persistedName, let displaced = savedEntries[place],
                           isOnCamera || session.version >= 4 && place.isSameText(as: persistedName)
                               && !scannedNames.contains(persistedName) {
                            pendingConflictEntries.append((displaced, nil, file))
                        }
                        file.restoreMetadata(PhotoFileMetadataSnapshot(
                            fileID: file.id,
                            rating: match.value.rating,
                            ratedAt: match.value.ratedAt,
                            starRating: match.value.starRating,
                            starsChangedAt: match.value.starsChangedAt,
                            colorLabel: match.value.colorLabel,
                            colorChangedAt: match.value.colorChangedAt
                        ))
                        if let origin = match.value
                            .organizationOriginFolderPathBytes {
                            restoredOrganizationOrigins[file.id] = origin
                        }
                    case .identityConflict(let conflict):
                        if let old = savedEntries[conflict.persistedName] {
                            // A selection can't tell whether the original is still in the folder.
                            pendingConflictEntries.append((old, isOnCamera || isSelection ? nil : i, file))
                        }
                        unmatchedFiles.append(file)
                    case .absent:
                        unmatchedFiles.append(file)
                    }
                }
            }
            var namesByDate: [SessionRecoveryPolicy.SharedDate: Set<SessionRatingIndex.ExactName>] = [:]
            if pendingConflictEntries.contains(where: {
                $0.index != nil && SessionRecoveryPolicy.isSamePhotoRewritten(
                    from: $0.entry.fileIdentity, to: $0.file.scannedIdentity)
            }) {
                func note(_ name: String, _ identity: FileOperationJournal.FileIdentity?) {
                    guard let date = SessionRecoveryPolicy.SharedDate(filename: name, identity: identity) else { return }
                    namesByDate[date, default: []].insert(SessionRatingIndex.ExactName(name))
                }
                for file in unmatchedFiles { note(file.id, file.scannedIdentity) }
                for entry in session.entries
                    where !consumedPersistedFileIDs.contains(SessionRatingIndex.ExactName(entry.filename)) {
                    note(entry.filename, entry.fileIdentity)
                }
            }
            for (old, index, file) in pendingConflictEntries
                where !consumedPersistedFileIDs.contains(SessionRatingIndex.ExactName(old.filename)) {
                if isCancelled() { throw CancellationError() }
                consumedPersistedFileIDs.insert(SessionRatingIndex.ExactName(old.filename))
                if index != nil, SessionRecoveryPolicy.isSamePhotoRewritten(
                    from: old.fileIdentity, to: file.scannedIdentity),
                   let date = SessionRecoveryPolicy.SharedDate(filename: file.id, identity: file.scannedIdentity),
                   namesByDate[date]?.count == 1 {
                    rewrittenFileIDs.insert(file.id)
                    file.restoreMetadata(PhotoFileMetadataSnapshot(
                        fileID: file.id, rating: Rating(rawValue: old.rating) ?? .undecided,
                        ratedAt: old.ratedAt, starRating: old.stars,
                        starsChangedAt: old.starsChangedAt, colorLabel: old.colorLabel,
                        colorChangedAt: old.colorChangedAt
                    ))
                    if let origin = old.organizationOriginFolderPathBytes {
                        restoredOrganizationOrigins[file.id] = origin
                    }
                } else {
                    sessionRecoveryEntries.append(SessionRecoveryEntry(entry: old))
                }
            }
            if session.version >= 4,
               session.fileIDEncoding == .percentEncodedFileSystemPath {
                retainedMissingSessionEntries = session.entries.filter {
                    !consumedPersistedFileIDs.contains(
                        SessionRatingIndex.ExactName($0.filename)
                    )
                }
            } else {
                unmatchedLegacyPhysicalFileCount = ratingIndex
                    .persistedPhysicalNames
                    .subtracting(consumedPersistedFileIDs)
                    .count
            }
            legacySessionNeedsConfirmation = session.version < 4
                && (unmatchedLegacyPhysicalFileCount > 0
                    || persistenceResult.requiresPhysicalIdentityProof)
            if !session.entries.isEmpty, consumedPersistedFileIDs.isEmpty {
                let recordedFolder = URL(fileURLWithPath: session.sourcePath)
                    .resolvingSymlinksInPath().standardizedFileURL
                let isRelocated = recordedFolder.path != url.resolvingSymlinksInPath().standardizedFileURL.path
                if session.version < 4 {
                    relocatedLegacySessionHasNoFilenameMatch = isRelocated
                } else if isRelocated || persistenceResult.requiresPhysicalIdentityProof {
                    sessionRecoveryEntries += retainedMissingSessionEntries.map { SessionRecoveryEntry(entry: $0) }
                    retainedMissingSessionEntries = []
                }
            }
        }
        sessionRecoveryEntries = SessionRecoveryPolicy.withoutCleared(sessionRecoveryEntries)
        if isCancelled() { throw CancellationError() }
        var restoration = Self(
            items: loaded,
            sessionRecoveryEntries: sessionRecoveryEntries,
            sessionContentProofs: sessionContentProofs,
            retainedMissingSessionEntries: retainedMissingSessionEntries,
            restoredOrganizationOrigins: restoredOrganizationOrigins,
            relocatedLegacySessionHasNoFilenameMatch: relocatedLegacySessionHasNoFilenameMatch,
            unmatchedLegacyPhysicalFileCount: unmatchedLegacyPhysicalFileCount,
            legacySessionNeedsConfirmation: legacySessionNeedsConfirmation,
            hasIdentityConflicts: !pendingConflictEntries.isEmpty
        )
        restoration.rewrittenFileIDs = rewrittenFileIDs
        return restoration
    }
}

extension SessionFile {
    /// This session with names that differ from the scanned ones only in Unicode
    /// form respelled as scanned, or nil when there are none. The same file can
    /// get either form: é as one character, or as e and an accent, depending on
    /// how its folder was opened or copied. A name that the folder or the session
    /// holds in both forms stays as it is, because some volumes keep two files.
    func respellingNames(toMatch items: [PhotoItem]) -> SessionFile? {
        guard version >= 4, fileIDEncoding == .percentEncodedFileSystemPath else { return nil }
        let isAccented = SessionRatingIndex.ExactName.hasNonASCIIEscape
        let scanned = Set(items.lazy.flatMap(\.individualFiles).map(\.id).filter(isAccented))
        let saved = Set(entries.lazy.map(\.filename).filter(isAccented))
        let missing = saved.subtracting(scanned)
        let history = Set((recoveryEntries ?? []).lazy.map(\.entry.filename).filter(isAccented)).subtracting(scanned)
        guard !missing.isEmpty || !history.isEmpty else { return nil }

        // String equality ignores the Unicode form. A nil value means several names.
        func text(_ id: String) -> String { id.removingPercentEncoding ?? id }
        func index(_ ids: Set<String>, into index: inout [String: String?]) {
            for id in ids {
                let text = text(id)
                index.updateValue(index[text] == nil ? id : nil, forKey: text)
            }
        }
        var scannedByText: [String: String?] = [:], savedByText: [String: String?] = [:]
        index(scanned.subtracting(saved), into: &scannedByText)
        // New files beside deleted ones are common; only a likely match reads every name.
        guard !history.isSubset(of: saved)
                || (!scannedByText.isEmpty && missing.contains { scannedByText[text($0)] != nil }) else { return nil }
        index(missing, into: &savedByText)
        let found = scanned.intersection(saved)
        index(found, into: &scannedByText)
        index(found, into: &savedByText)

        var scannedIDs: [String: String] = [:]
        for id in missing.union(history) {
            let text = text(id)
            if let scannedID = scannedByText[text] ?? nil, savedByText[text] ?? nil != nil { scannedIDs[id] = scannedID }
        }
        guard !scannedIDs.isEmpty else { return nil }
        var result = self
        for index in result.entries.indices {
            if let id = scannedIDs[result.entries[index].filename] { result.entries[index].filename = id }
        }
        result.recoveryEntries = recoveryEntries?.map { record in
            var record = record
            if let id = scannedIDs[record.entry.filename] { record.entry.filename = id }
            return record
        }
        return result
    }
}
