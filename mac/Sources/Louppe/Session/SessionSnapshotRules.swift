import CryptoKit
import Foundation

extension SessionPersistence {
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

    static func decodeSnapshot(_ data: Data) throws -> SessionFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionFile.self, from: data)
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
    static func snapshotIsOlder(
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

    static func entriesAreValid(in session: SessionFile) -> Bool {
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
    static func sessionIsValidForWrite(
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
}
