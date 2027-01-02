import Foundation

extension ExportWorker {
    enum ExportFileLocation {
        case none
        case temporary(URL)
        case destination
        case ambiguous
    }

    struct TouchedExportFile {
        let file: PlannedFile
        /// Its photo's place in the plan, and its own in the journal.
        let item: Int
        let index: Int
        /// Whether the journal may hold a record for it.
        var attempted = false
        var isReported = false
        var countsBytes = false
        var location = ExportFileLocation.none
        var identity: FileOperationJournal.FileIdentity?
        var isIncompleteCopy = false
        /// Held open while a Move is under way, so an original can go home even
        /// when its folder's path changed.
        typealias MoveFolders = (
            source: DurableFileIO.BoundDirectory,
            temporary: DurableFileIO.BoundDirectory,
            target: DurableFileIO.BoundDirectory
        )
        var folders: MoveFolders?
        /// The lock its source has, put back once the whole photo is copied.
        var lock: UInt32 = 0

        var needsSourceIdentityRefresh: Bool {
            guard file.role == .media else { return false }
            switch location {
            case .none, .ambiguous:
                return false
            case .temporary, .destination:
                return true
            }
        }
    }

    /// Removes the old source packet once every file of its family has a durable
    /// completed checkpoint and the merged packet is at the destination. Launch
    /// recovery repeats this if the process stops on the way.
    static func removeRetiredXMPSource(
        _ touched: TouchedExportFile,
        temporary: URL?
    ) -> Bool {
        guard touched.file.role == .retiredXMPSource,
              case .destination = touched.location,
              let temporary,
              let identity = touched.identity else {
            return false
        }
        do {
            if try XMPFamilyMembership.retainPacketIfOwned(
                packet: XMPExactFileSystemPath(url: touched.file.source),
                artifact: touched.file.target, identity: identity,
                digest: touched.file.expectedSourceDigest) { return true }
        } catch { return false }
        return removeOwnedCopy(touched.file.target, via: temporary, identity: identity)
    }

    private static func removeOwnedCopy(
        _ copy: URL,
        via reserved: URL,
        identity: FileOperationJournal.FileIdentity
    ) -> Bool {
        do {
            try FileRetirement.retireOwnedCopy(copy, via: reserved, identity: identity)
            return !isVisible(copy) && !isVisible(reserved)
        } catch {
            return false
        }
    }

    static func rollbackCopy(
        _ touched: TouchedExportFile,
        temporary: URL?
    ) -> Bool {
        let artifact: URL
        let quarantine: URL?
        switch touched.location {
        case .none:
            return true
        case .temporary(let url):
            artifact = url
            quarantine = touched.file.target
        case .destination:
            artifact = touched.file.target
            quarantine = temporary
        case .ambiguous:
            return false
        }
        guard let quarantine,
              let artifactIdentity = touched.identity,
              let sourceIdentity = touched.file.scannedIdentity else {
            return false
        }
        // A copy that failed late may still carry its source's lock.
        _ = try? FileOperationJournal.setLock(0, onCopy: artifact, identity: artifactIdentity)
        guard touched.isIncompleteCopy || touched.file.role == .preparedXMP else {
            return removeVerifiedCopy(
                source: touched.file.source,
                artifact: artifact,
                quarantine: quarantine,
                sourceIdentity: sourceIdentity,
                artifactIdentity: artifactIdentity
            )
        }
        return removeOwnedCopy(artifact, via: quarantine, identity: artifactIdentity)
    }

    /// Removes a complete copy only while its original is still exact: a byte
    /// comparison before the copy leaves its path, and another before it goes.
    static func removeVerifiedCopy(
        source: URL,
        artifact: URL,
        quarantine: URL,
        sourceIdentity: FileOperationJournal.FileIdentity,
        artifactIdentity: FileOperationJournal.FileIdentity,
        afterComparison: () -> Void = {}
    ) -> Bool {
        func requireExactSource() throws {
            try FileOperationJournal.requireIdentity(
                sourceIdentity,
                at: source,
                includeStatusChange: true
            )
        }
        do {
            try requireExactSource()
            try FileOperationJournal.requireIdentity(artifactIdentity, at: artifact)
            guard FileOperationJournal.contentsEqual(source, artifact) else { return false }
            afterComparison()
            // Either file may have changed during a long comparison.
            try requireExactSource()
            try FileRetirement.retireOwnedCopy(
                artifact, via: quarantine, identity: artifactIdentity
            ) { retired in
                guard FileOperationJournal.contentsEqual(source, quarantine) else {
                    throw ExportWorkerError.copiedFileChanged
                }
                try requireExactSource()
                try FileOperationJournal.requireIdentity(retired, at: quarantine)
            }
            return !isVisible(artifact) && !isVisible(quarantine)
        } catch {
            return false
        }
    }

    /// False if the moved file isn't where it was put: its folder may have been
    /// renamed or swapped, so the journal has to stay.
    static func rollbackMove(
        _ touched: TouchedExportFile,
        directorySyncPolicy: DurableFileIO.DirectorySyncPolicy = .required,
        renameStrategy: DurableFileIO.NoOverwriteRenameStrategy =
            .exclusivePOSIX
    ) -> Bool {
        let movedURL: URL
        switch touched.location {
        case .none:
            return true
        case .temporary(let url):
            movedURL = url
        case .destination:
            movedURL = touched.file.target
        case .ambiguous:
            return false
        }
        guard let identity = touched.identity else { return false }
        do {
            try FileRetirement.bringHome(
                movedURL,
                to: touched.file.source,
                identity: identity,
                includeStatusChange: true,
                flushing: .both,
                rename: renameStrategy,
                sync: directorySyncPolicy
            )
            return !isVisible(movedURL)
        } catch {
            return false
        }
    }

    static func verifiedIdentity(
        matching expected: FileOperationJournal.FileIdentity,
        at url: URL
    ) throws -> FileOperationJournal.FileIdentity {
        let actual = try FileOperationJournal.captureIdentity(at: url)
        guard FileOperationJournal.identitiesMatch(
            expected: expected,
            actual: actual,
            includeStatusChange: false
        ) else {
            throw ExportWorkerError.copiedFileChanged
        }
        return actual
    }

    /// A drive that has gone away answers with an error, and the wait for it
    /// needs that to count as absent.
    static func isVisible(_ url: URL) -> Bool {
        (try? DurableFileIO.status(of: url)) != nil
    }

    static func retirementURL(beside source: URL) throws -> URL {
        for _ in 0..<16 {
            let name = ".louppe-xmp-\(UUID().uuidString.lowercased()).retired"
            let candidate = try FileOperationJournal
                .appendingPathComponentExactly(
                    name,
                    to: source.deletingLastPathComponent()
                )
            if !isVisible(candidate) { return candidate }
        }
        throw ExportWorkerError.couldNotReserveRetirementPath
    }
}
