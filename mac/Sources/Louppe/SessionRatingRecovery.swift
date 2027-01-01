import Foundation
import CryptoKit
import Darwin

struct SessionContentProof: Sendable {
    let identity: FileOperationJournal.FileIdentity
    let sha256: String
}

enum SessionVerifiedFile: Sendable {
    case identity(FileOperationJournal.FileIdentity)
    case content(SessionContentProof)

    var identity: FileOperationJournal.FileIdentity {
        switch self {
        case .identity(let identity): return identity
        case .content(let proof): return proof.identity
        }
    }
    var proof: SessionContentProof? {
        if case .content(let proof) = self { return proof }
        return nil
    }
}

enum SessionContentCheckState: Equatable {
    case idle
    case checking(done: Int, total: Int)
    case paused
    case finished
}

enum SessionRecoveryPolicy {
    /// Something the photographer would miss. A cleared mark only has a date.
    static func hasMarks(_ entry: SessionEntry) -> Bool {
        entry.rating != Rating.undecided.rawValue || entry.stars != nil || entry.colorLabel != nil
    }

    static func lastMarked(_ entry: SessionEntry) -> Date? {
        [entry.ratedAt, entry.starsChangedAt, entry.colorChangedAt].compactMap { $0 }.max()
    }

    /// Whether another app only rewrote details inside the file, as a location
    /// or caption editor does when it keeps the modification date. A file that
    /// replaced another under its name has a date of its own.
    static func isSamePhotoRewritten(
        from saved: FileOperationJournal.FileIdentity?, to current: FileOperationJournal.FileIdentity?
    ) -> Bool {
        guard let date = saved?.modificationTime, date.seconds > 0 else { return false }
        return current?.modificationTime == date
    }

    /// Files of one type in one folder that share a date can't be told apart by
    /// it: a renumbered burst, or a ZIP that gives every file the same date.
    struct SharedDate: Hashable {
        let folder: Substring, type: String, seconds: Int64, nanoseconds: Int64

        init?(filename: String, identity: FileOperationJournal.FileIdentity?) {
            guard let date = identity?.modificationTime else { return nil }
            folder = filename.lastIndex(of: "/").map { filename[..<$0] } ?? ""
            type = (filename as NSString).pathExtension.lowercased()
            seconds = Int64(date.seconds)
            nanoseconds = Int64(date.nanoseconds)
        }
    }

    /// Set or cleared: a later clear also wins over older stars.
    static func settlesStarsOrColor(_ entry: SessionEntry) -> Bool {
        entry.stars != nil || entry.starsChangedAt != nil
            || entry.colorLabel != nil || entry.colorChangedAt != nil
    }

    /// Stars and color follow the name when the contents changed: an edit or a
    /// new export. Yes and No don't, because Clean Up deletes by them. A camera
    /// reuses its names, so a card or a photo taken after the marks gets nothing.
    static func carriesStarsAndColor(_ entry: SessionEntry, to file: PhotoFile) -> Bool {
        guard entry.stars != nil || entry.colorLabel != nil,
              !file.url.pathComponents.contains(where: { $0.uppercased() == "DCIM" }) else { return false }
        // Only the camera's own date says when a photo was taken. Cameras often
        // leave out the time zone: allow a day.
        if let evidence = file.captureDateEvidence,
           evidence.source == .exifOriginal || evidence.source == .exifDigitized,
           let marked = lastMarked(entry), evidence.date.timeIntervalSince(marked) > 86_400 { return false }
        return true
    }

    /// History worth keeping. A later clear also settles the older marks it
    /// replaced under that name, so they can't return. A file that never had a
    /// mark settles nothing: the marked original can still come back.
    static func withoutCleared(_ records: [SessionRecoveryEntry]) -> [SessionRecoveryEntry] {
        guard records.contains(where: { !hasMarks($0.entry) }) else { return records }
        var clearedLater = Set<SessionRatingIndex.ExactName>()
        var kept: [SessionRecoveryEntry] = []
        for var record in records.reversed() {
            let name = SessionRatingIndex.ExactName(record.entry.filename)
            guard hasMarks(record.entry) else {
                if lastMarked(record.entry) != nil { clearedLater.insert(name) }
                continue
            }
            if record.resolvedFileID == nil, clearedLater.contains(name) {
                record.resolvedFileID = record.entry.filename
            }
            kept.append(record)
        }
        return kept.reversed()
    }

    static func isUntouched(_ metadata: PhotoFileMetadataSnapshot) -> Bool {
        metadata.rating == .undecided && metadata.ratedAt == nil
            && metadata.starRating == nil && metadata.starsChangedAt == nil
            && metadata.colorLabel == nil && metadata.colorChangedAt == nil
    }
}

/// One sequential utility lane, bounded to 1 MiB. The held descriptor and path
/// must still identify the scan's regular file before and after reading. Never
/// hash a replacement or accept a symlink. Cancellation is checked per chunk.
enum SessionContentVerifier {
    enum VerificationError: Error { case changedOrUnavailable }

    /// A fresh identity check without a full read of the RAW or video.
    static func validateIdentity(_ file: PhotoFile) throws -> FileOperationJournal.FileIdentity {
        try Task.checkCancellation()
        guard let expected = file.scannedIdentity,
              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
            throw VerificationError.changedOrUnavailable
        }
        let descriptor = file.url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw VerificationError.changedOrUnavailable }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              UInt64(info.st_dev) == expected.systemNumber,
              UInt64(info.st_ino) == expected.fileNumber,
              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
            throw VerificationError.changedOrUnavailable
        }
        try Task.checkCancellation()
        return expected
    }

    static func verify(
        _ file: PhotoFile,
        knownProof: SessionContentProof? = nil
    ) throws -> SessionContentProof {
        try Task.checkCancellation()
        guard let expected = file.scannedIdentity,
              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
            throw VerificationError.changedOrUnavailable
        }
        let descriptor = file.url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw VerificationError.changedOrUnavailable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0,
              before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              UInt64(before.st_dev) == expected.systemNumber,
              UInt64(before.st_ino) == expected.fileNumber else {
            throw VerificationError.changedOrUnavailable
        }
        let digest: String
        if let proof = knownProof, proof.identity == expected {
            digest = proof.sha256
        } else {
            var hash = SHA256()
            var count: Int64 = 0
            while true {
                try Task.checkCancellation()
                let data = try handle.read(upToCount: 1_048_576) ?? Data()
                if data.isEmpty { break }
                count += Int64(data.count)
                guard count <= before.st_size else { throw VerificationError.changedOrUnavailable }
                hash.update(data: data)
            }
            guard count == before.st_size else { throw VerificationError.changedOrUnavailable }
            digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        try Task.checkCancellation()
        var after = stat()
        guard fstat(descriptor, &after) == 0,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
            throw VerificationError.changedOrUnavailable
        }
        return SessionContentProof(identity: expected, sha256: digest)
    }
}

/// Keeps canceled/restarted sessions from overlapping physical reads. A canceled
/// queued request exits before opening its file, even if an earlier read was slow.
actor SessionContentVerificationLane {
    static let shared = SessionContentVerificationLane()

    func verify(_ file: PhotoFile, knownProof: SessionContentProof?) async throws -> SessionContentProof {
        try SessionContentVerifier.verify(file, knownProof: knownProof)
    }

    /// Identity-only checks open the file too, so they share the lane.
    func validateIdentity(_ file: PhotoFile) throws -> FileOperationJournal.FileIdentity {
        try SessionContentVerifier.validateIdentity(file)
    }
}
