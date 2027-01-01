import Foundation

/// Freeze mutable file metadata at the save boundary. The heavier entry and
/// retained-file reconciliation can then run without occupying the UI actor.
struct SessionSnapshotCapture: Sendable {
    struct File: Sendable {
        let metadata: PhotoFileMetadataSnapshot
        let identity: FileOperationJournal.FileIdentity?
    }

    let sourcePath: String
    let files: [File]
    let retainedEntries: [SessionEntry]
    let originPaths: [String: Data]
    let contentProofs: [String: SessionContentProof]
    let recoveryEntries: [SessionRecoveryEntry]

    @MainActor init(
        sourcePath: String,
        items: [PhotoItem],
        retainedEntries: [SessionEntry],
        originPaths: [String: Data],
        contentProofs: [String: SessionContentProof] = [:],
        recoveryEntries: [SessionRecoveryEntry] = []
    ) {
        var files = [File]()
        files.reserveCapacity(items.count)
        for item in items {
            files.append(File(
                metadata: item.primaryFile.metadataSnapshot,
                identity: item.primaryFile.scannedIdentity
            ))
            if let paired = item.pairedFile {
                files.append(File(
                    metadata: paired.metadataSnapshot,
                    identity: paired.scannedIdentity
                ))
            }
        }
        self.sourcePath = sourcePath
        self.files = files
        self.retainedEntries = retainedEntries
        self.originPaths = originPaths
        self.contentProofs = contentProofs
        self.recoveryEntries = recoveryEntries
    }

    func makeSession() -> SessionFile {
        var entries = [SessionEntry]()
        entries.reserveCapacity(files.count + retainedEntries.count)
        var currentIDs = Set<String>()
        currentIDs.reserveCapacity(files.count)
        for file in files {
            let metadata = file.metadata
            currentIDs.insert(metadata.fileID)
            entries.append(SessionEntry(
                filename: metadata.fileID,
                pairedFilename: nil,
                rating: metadata.rating.rawValue,
                ratedAt: metadata.ratedAt,
                stars: metadata.starRating,
                starsChangedAt: metadata.starsChangedAt,
                colorLabel: metadata.colorLabel,
                colorChangedAt: metadata.colorChangedAt,
                fileIdentity: file.identity,
                contentSHA256: contentProofs[metadata.fileID].flatMap {
                    $0.identity == file.identity ? $0.sha256 : nil
                },
                organizationOriginFolderPathBytes: originPaths[metadata.fileID]
            ))
        }
        for entry in retainedEntries where !currentIDs.contains(entry.filename) {
            entries.append(entry)
        }
        return SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: sourcePath,
            scannedAt: Date(),
            entries: entries,
            fileIDEncoding: .percentEncodedFileSystemPath,
            recoveryEntries: recoveryEntries.isEmpty ? nil : recoveryEntries
        )
    }
}
