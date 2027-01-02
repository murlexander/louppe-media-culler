import Foundation

/// Resolves sidecar ratings by byte-exact file ID. Sidecars from before
/// percent-encoded IDs are read through a fallback and never written.
final class SessionRatingIndex {
    /// A saved name compared and hashed by its exact bytes. Swift String
    /// equality folds NFC/NFD equivalents that can be distinct filesystem names.
    struct ExactName: Hashable {
        let name: String

        init(_ name: String) {
            var name = name
            name.makeContiguousUTF8()
            self.name = name
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8)
        }

        func hash(into hasher: inout Hasher) {
            name.utf8.withContiguousStorageIfAvailable { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }

        /// The same percent-encoded name in any Unicode form.
        func isSameText(as other: Self) -> Bool {
            self == other || name.removingPercentEncoding.map { $0 == other.name.removingPercentEncoding } == true
        }

        /// Whether a percent-encoded name has a character that isn't ASCII.
        static func hasNonASCIIEscape(_ id: String) -> Bool {
            var bytes = id.utf8.makeIterator()
            while let byte = bytes.next() {
                if byte == 0x25, let digit = bytes.next(), digit > 0x37 { return true }
            }
            return false
        }
    }

    struct Value: Equatable {
        let rating: Rating
        let ratedAt: Date?
        let starRating: StarRating?
        let starsChangedAt: Date?
        let colorLabel: PhotoColorLabel?
        let colorChangedAt: Date?
        let fileIdentity: FileOperationJournal.FileIdentity?
        let organizationOriginFolderPathBytes: Data?
    }

    struct Match: Equatable {
        let value: Value
        /// May differ from the live file ID when the same physical file was renamed.
        let persistedFileID: String
        var persistedName: ExactName { ExactName(persistedFileID) }
    }

    /// A missing entry is a new file. A conflict means a saved rating belongs to a
    /// different physical file, and the sidecar must not be rewritten automatically.
    enum Lookup: Equatable {
        case absent
        case match(Match)
        case identityConflict(Match)
    }

    struct PersistedIdentityKey: Hashable {
        enum Volume: Hashable {
            case uuid(String)
            case legacy(root: String, systemNumber: UInt64)
        }

        let volume: Volume
        let fileNumber: UInt64
        let logicalSize: Int64?
        let modificationSeconds: Int64?
        let modificationNanoseconds: Int64?
        let birthSeconds: Int64?
        let birthNanoseconds: Int64?

        init(_ identity: FileOperationJournal.FileIdentity) {
            if let uuid = identity.volumeUUIDString {
                volume = .uuid(uuid)
            } else {
                volume = .legacy(
                    root: identity.volumeRootPath,
                    systemNumber: identity.systemNumber
                )
            }
            fileNumber = identity.fileNumber
            logicalSize = identity.logicalSize
            modificationSeconds = identity.modificationTime?.seconds
            modificationNanoseconds = identity.modificationTime?.nanoseconds
            birthSeconds = identity.birthTime?.seconds
            birthNanoseconds = identity.birthTime?.nanoseconds
        }
    }

    private enum IdentityCandidate {
        case unique(Match)
        case ambiguous
    }

    private let exactValuesByFileID: [String: Value]
    private let legacyValuesByName: [ExactName: Value]
    private let session: SessionFile
    /// Only a renamed or replaced file needs these.
    private lazy var valuesByPhysicalIdentity = makeValuesByPhysicalIdentity()
    private let allowsLegacyAliases: Bool
    private let requiresPhysicalIdentity: Bool

    init(session: SessionFile) {
        let usesExactIDs =
            session.fileIDEncoding == .percentEncodedFileSystemPath
        var exactValues: [String: Value] = [:]
        exactValues.reserveCapacity(usesExactIDs ? session.entries.count : 0)
        var legacyValues: [ExactName: Value] = [:]
        for entry in session.entries {
            let value = Self.value(of: entry, version: session.version)
            if usesExactIDs {
                // Exact IDs are ASCII, so String equality can't merge them.
                exactValues[entry.filename] = value
            } else {
                // Decoded paths: NFC and NFD names can coexist and need
                // independent ratings.
                legacyValues[ExactName(entry.filename)] = value
            }
            if let pairedID = Self.pairedID(of: entry) {
                if usesExactIDs {
                    exactValues[pairedID] = value
                } else {
                    legacyValues[ExactName(pairedID)] = value
                }
            }
        }
        exactValuesByFileID = exactValues
        legacyValuesByName = legacyValues
        self.session = session
        allowsLegacyAliases = !usesExactIDs
        requiresPhysicalIdentity = session.version >= 4
    }

    /// Every file the sidecar names, hidden pair partners included.
    var persistedPhysicalNames: Set<ExactName> {
        var names = Set<ExactName>()
        for entry in session.entries {
            names.insert(ExactName(entry.filename))
            if let pairedID = Self.pairedID(of: entry) { names.insert(ExactName(pairedID)) }
        }
        return names
    }

    /// False, without building an index, when every scanned and remembered
    /// name that isn't ASCII has its own entry.
    func mayNameFilesInAnotherUnicodeForm(_ items: [PhotoItem]) -> Bool {
        func isUnknown(_ id: String) -> Bool { ExactName.hasNonASCIIEscape(id) && exactValuesByFileID[id] == nil }
        return items.contains { isUnknown($0.primaryFile.id) || $0.pairedFile.map { isUnknown($0.id) } == true }
            || session.recoveryEntries?.contains { isUnknown($0.entry.filename) } == true
    }

    private static func pairedID(of entry: SessionEntry) -> String? {
        entry.pairedFilename.map { paired in
            entry.filename.lastIndex(of: "/").map { "\(entry.filename[..<$0])/\(paired)" } ?? paired
        }
    }

    private static func value(of entry: SessionEntry, version: Int) -> Value {
        // Ignore keys that the declared schema doesn't own.
        let supportsNativeMetadata = version >= 5
        return Value(
            rating: Rating(rawValue: entry.rating) ?? .undecided,
            ratedAt: entry.ratedAt,
            starRating: supportsNativeMetadata ? entry.stars : nil,
            starsChangedAt: supportsNativeMetadata ? entry.starsChangedAt : nil,
            colorLabel: supportsNativeMetadata ? entry.colorLabel : nil,
            colorChangedAt: supportsNativeMetadata ? entry.colorChangedAt : nil,
            fileIdentity: entry.fileIdentity,
            organizationOriginFolderPathBytes: version >= 6 ? entry.organizationOriginFolderPathBytes : nil
        )
    }

    private func makeValuesByPhysicalIdentity() -> [PersistedIdentityKey: IdentityCandidate] {
        guard !allowsLegacyAliases, requiresPhysicalIdentity else { return [:] }
        var values: [PersistedIdentityKey: IdentityCandidate] = [:]
        values.reserveCapacity(session.entries.count)
        for entry in session.entries {
            guard let identity = entry.fileIdentity else { continue }
            let key = PersistedIdentityKey(identity)
            // Hard links share an identity. They are safe by exact path, but
            // never drive a rename.
            values[key] = values[key] == nil
                ? .unique(Match(value: Self.value(of: entry, version: session.version), persistedFileID: entry.filename))
                : .ambiguous
        }
        return values
    }

    func lookup(for file: PhotoFile) -> Lookup {
        if let value = exactValuesByFileID[file.id] {
            let exact = Match(value: value, persistedFileID: file.id)
            guard requiresPhysicalIdentity else { return .match(exact) }
            guard let expected = value.fileIdentity, let actual = file.scannedIdentity else {
                return .identityConflict(exact)
            }
            if Self.persistedIdentityMatches(expected: expected, actual: actual) { return .match(exact) }
            if let renamed = identityMatch(for: actual), renamed.persistedFileID != file.id {
                return .match(renamed)
            }
            return .identityConflict(exact)
        }
        if requiresPhysicalIdentity, let actual = file.scannedIdentity, let renamed = identityMatch(for: actual) {
            return .match(renamed)
        }
        guard allowsLegacyAliases,
              let legacy = legacyValuesByName[ExactName(file.legacyPersistenceID)] else { return .absent }
        return .match(Match(value: legacy, persistedFileID: file.legacyPersistenceID))
    }

    func value(for file: PhotoFile) -> Value? {
        guard case .match(let match) = lookup(for: file) else { return nil }
        return match.value
    }

    private func identityMatch(
        for identity: FileOperationJournal.FileIdentity
    ) -> Match? {
        guard case .unique(let match) = valuesByPhysicalIdentity[
            PersistedIdentityKey(identity)
        ] else {
            return nil
        }
        return match
    }

    /// A volume UUID supersedes mount path and device number. ctime is ignored
    /// because moving a file can change it without changing its content.
    static func persistedIdentityMatches(
        expected: FileOperationJournal.FileIdentity,
        actual: FileOperationJournal.FileIdentity
    ) -> Bool {
        let sameVolume: Bool
        if let expectedUUID = expected.volumeUUIDString {
            sameVolume = actual.volumeUUIDString == expectedUUID
        } else {
            sameVolume = actual.volumeRootPath == expected.volumeRootPath
                && actual.systemNumber == expected.systemNumber
        }
        return sameVolume
            && actual.fileNumber == expected.fileNumber
            && actual.logicalSize == expected.logicalSize
            && actual.modificationTime == expected.modificationTime
            && actual.birthTime == expected.birthTime
    }
}
