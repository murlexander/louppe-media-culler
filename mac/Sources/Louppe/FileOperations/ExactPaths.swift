import Darwin
import Foundation

extension FileOperationJournal {
    /// The exact bytes the filesystem gets for this path. On nil, never
    /// substitute `URL.path`: its Unicode normalization can name another file.
    static func exactPathBytes(for url: URL) -> Data? {
        try? validatedPathBytes(for: url)
    }

    static func exactPathsEqual(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsBytes = exactPathBytes(for: lhs),
              let rhsBytes = exactPathBytes(for: rhs) else {
            return false
        }
        return lhsBytes == rhsBytes
    }

    /// POSIX `realpath`, because Foundation's `resolvingSymlinksInPath()` can
    /// decompose a Unicode folder name.
    static func resolvingSymlinksExactly(_ url: URL) throws -> URL {
        try exactURL(
            fromFileSystemPathBytes: resolvedFileSystemPathBytes(
                try validatedPathBytes(for: url)
            )
        )
    }

    /// `URL.appendingPathComponent` also normalizes the existing base path.
    /// Build export targets from raw directory bytes so the selected folder
    /// remains byte-for-byte unchanged.
    static func appendingPathComponentExactly(
        _ component: String,
        to directory: URL
    ) throws -> URL {
        let componentBytes = Data(component.utf8)
        guard !componentBytes.isEmpty,
              !componentBytes.contains(0),
              !componentBytes.contains(UInt8(ascii: "/")),
              componentBytes != Data(".".utf8),
              componentBytes != Data("..".utf8) else {
            throw JournalError.invalidFileSystemPath
        }
        var pathBytes = try validatedPathBytes(for: directory)
        if pathBytes.count > 1 {
            pathBytes.append(UInt8(ascii: "/"))
        }
        pathBytes.append(componentBytes)
        return try exactURL(fromFileSystemPathBytes: pathBytes)
    }

    static func validatedPathBytes(for url: URL) throws -> Data {
        guard let bytes = XMPExactFileSystemPath.captureBytes(url),
              rawPathIsLexicallyAbsoluteAndCanonical(bytes),
              let roundTripped = try? exactURL(
                fromFileSystemPathBytes: bytes
              ),
              XMPExactFileSystemPath.captureBytes(roundTripped) == bytes else {
            throw JournalError.invalidFileSystemPath
        }
        return bytes
    }

    static func exactURL(
        fromFileSystemPathBytes bytes: Data
    ) throws -> URL {
        guard rawPathIsLexicallyAbsoluteAndCanonical(bytes) else {
            throw JournalError.invalidFileSystemPath
        }
        let url = try XMPExactFileSystemPath.makeURL(bytes: bytes)
        // Foundation cannot represent every byte sequence on every supported
        // filesystem. Never accept its U+FFFD replacement as authority for the
        // original raw name: leave such a journal retryable and untouched.
        guard XMPExactFileSystemPath.captureBytes(url) == bytes else {
            throw JournalError.invalidFileSystemPath
        }
        return url
    }

    static func rawPathIsLexicallyAbsoluteAndCanonical(
        _ bytes: Data
    ) -> Bool {
        let slash = UInt8(ascii: "/")
        guard bytes.first == slash,
              !bytes.contains(0) else {
            return false
        }
        if bytes.count == 1 { return true }
        guard bytes.last != slash else { return false }
        var component = Data()
        for byte in bytes.dropFirst() {
            if byte == slash {
                guard !component.isEmpty,
                      component != Data(".".utf8),
                      component != Data("..".utf8) else {
                    return false
                }
                component.removeAll(keepingCapacity: true)
            } else {
                component.append(byte)
            }
        }
        return !component.isEmpty
            && component != Data(".".utf8)
            && component != Data("..".utf8)
    }

    /// Resolves every existing symlink component and keeps the raw bytes of a
    /// suffix that doesn't exist.
    static func resolvedFileSystemPathBytes(
        _ bytes: Data
    ) throws -> Data {
        guard rawPathIsLexicallyAbsoluteAndCanonical(bytes) else {
            throw JournalError.invalidFileSystemPath
        }
        let slash = UInt8(ascii: "/")
        var candidate = bytes
        var missingComponents: [Data] = []
        while true {
            let resolved = rawRealPath(candidate)
            if let path = resolved.path {
                var result = path
                for component in missingComponents {
                    if result.count > 1 { result.append(slash) }
                    result.append(component)
                }
                guard rawPathIsLexicallyAbsoluteAndCanonical(result) else {
                    throw JournalError.invalidFileSystemPath
                }
                return result
            }
            guard resolved.error == ENOENT || resolved.error == ENOTDIR,
                  candidate.count > 1,
                  let separator = candidate.lastIndex(of: slash) else {
                throw JournalError.invalidFileSystemPath
            }
            missingComponents.insert(
                Data(candidate[candidate.index(after: separator)...]),
                at: 0
            )
            candidate = separator == candidate.startIndex
                ? Data([slash])
                : Data(candidate[..<separator])
        }
    }

    private static func rawRealPath(
        _ bytes: Data
    ) -> (path: Data?, error: Int32) {
        var terminated = bytes
        terminated.append(0)
        var failure: Int32 = 0
        let pointer: UnsafeMutablePointer<CChar>? =
            terminated.withUnsafeBytes { rawBuffer in
                errno = 0
                let result = Darwin.realpath(
                    rawBuffer.baseAddress!.assumingMemoryBound(to: CChar.self),
                    nil
                )
                if result == nil { failure = errno }
                return result
            }
        guard let pointer else { return (nil, failure) }
        defer { free(pointer) }
        return (Data(bytes: pointer, count: strlen(pointer)), 0)
    }

    /// A path that can't be inspected counts as occupied, so that recovery never
    /// writes over something it couldn't see.
    static func isOccupiedOrUnknown(_ url: URL) -> Bool {
        do { return try DurableFileIO.status(of: url) != nil } catch { return true }
    }
}
