import Foundation

enum SessionConstants {
    static let sidecarName = ".louppe_session.json"
    static let currentSchemaVersion = 7
    static let supportedSchemaVersions = 1...currentSchemaVersion
}

struct SessionEntry: Codable, Equatable, Sendable {
    var filename: String
    var pairedFilename: String?
    var rating: String
    var ratedAt: Date?
    /// Schema 5. Older files decode as nil.
    var stars: StarRating? = nil
    var starsChangedAt: Date? = nil
    var colorLabel: PhotoColorLabel? = nil
    var colorChangedAt: Date? = nil
    /// Required by schema 4: ratings return only to this exact physical file,
    /// not to whichever file now owns the path.
    var fileIdentity: FileOperationJournal.FileIdentity? = nil
    /// Schema 7: SHA-256 of all bytes, captured against this exact identity.
    var contentSHA256: String? = nil
    /// Schema 6. Exact relative parent-directory bytes from before Louppe first
    /// organized this file.
    var organizationOriginFolderPathBytes: Data? = nil

    /// Whether both write the same bytes into a session file. `==` alone calls
    /// two Unicode spellings of one name equal.
    func encodesLike(_ other: SessionEntry) -> Bool {
        self == other && namesFileLike(other)
            && Self.sameBytes(rating, other.rating)
            && Self.sameBytes(contentSHA256, other.contentSHA256)
            && Self.sameBytes(fileIdentity?.volumeRootPath, other.fileIdentity?.volumeRootPath)
            && Self.sameBytes(fileIdentity?.volumeUUIDString, other.fileIdentity?.volumeUUIDString)
    }

    func namesFileLike(_ other: SessionEntry) -> Bool {
        Self.sameBytes(filename, other.filename) && Self.sameBytes(pairedFilename, other.pairedFilename)
    }

    private static func sameBytes(_ a: String?, _ b: String?) -> Bool {
        guard var a, var b else { return a == nil && b == nil }
        return a.withUTF8 { a in
            b.withUTF8 { b in
                a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0)
            }
        }
    }
}

/// Keeps the old decision even after a restoration. A new file can own the same
/// path without erasing it.
struct SessionRecoveryEntry: Codable, Sendable, Identifiable {
    var id: UUID = UUID()
    var entry: SessionEntry
    var resolvedFileID: String? = nil
}

struct SessionFile: Codable, Sendable {
    enum FileIDEncoding: String, Codable, Sendable {
        case percentEncodedFileSystemPath
    }

    var version: Int
    var sourcePath: String
    var scannedAt: Date
    var entries: [SessionEntry]
    /// Required by schema 3 and newer. Schemas 1 and 2 used decoded paths. The
    /// marker makes a downgrade fail safely.
    var fileIDEncoding: FileIDEncoding? = nil
    /// Durable order of snapshots. Older sidecars omit it; once present it
    /// outranks wall-clock dates when choosing between sidecar and backup.
    var snapshotGeneration: UInt64? = nil
    /// Schema 7: unresolved decisions and resolved history survive every save.
    var recoveryEntries: [SessionRecoveryEntry]? = nil

    /// Positions of the entries that `old` writes differently. Nil when files
    /// were added, removed, renamed or reordered, or the format differs.
    func changedEntries(since old: SessionFile) -> [Int]? {
        guard version == old.version, fileIDEncoding == old.fileIDEncoding,
              entries.count == old.entries.count else { return nil }
        var changed: [Int] = []
        for index in entries.indices where !entries[index].encodesLike(old.entries[index]) {
            guard entries[index].namesFileLike(old.entries[index]) else { return nil }
            changed.append(index)
        }
        return changed
    }
}
