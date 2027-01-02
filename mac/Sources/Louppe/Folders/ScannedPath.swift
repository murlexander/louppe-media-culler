import Foundation

/// File IDs and how the scanner spells URLs.
extension FolderScanner {
    /// A folder ID's URL under the opened root, spelled as discovery and
    /// `validateDirectories` spell it.
    static func directoryURL(of id: String, under root: URL) -> URL? {
        let base = root.absoluteString
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return id.isEmpty ? root : URL(string: prefix + id)
    }

    /// `relativeFileIdentity` and `relativeDisplayPath` for many files under
    /// one root, with the root prefixes computed once. Paths outside the
    /// prefix take the original functions, including their symlink fallback.
    struct RelativePaths {
        let root: URL
        private let identityPrefix: String
        private let displayPrefix: String

        init(root: URL) {
            self.root = root
            identityPrefix = Self.rootedPrefix(FolderScanner.fileSystemIdentityPath(for: root))
            displayPrefix = Self.rootedPrefix(root.path)
        }

        func identity(of url: URL, identityPath: String) -> String {
            identityPath.hasPrefix(identityPrefix)
                ? String(identityPath.dropFirst(identityPrefix.count))
                : FolderScanner.relativeFileIdentity(of: url, under: root)
        }

        func display(of url: URL) -> String {
            let path = url.path
            return path.hasPrefix(displayPrefix)
                ? String(path.dropFirst(displayPrefix.count))
                : FolderScanner.relativeDisplayPath(of: url, under: root)
        }

        /// The first prefix `relativePath` tries.
        fileprivate static func rootedPrefix(_ rootPath: String) -> String {
            let root = rootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return root.isEmpty ? "/" : "/\(root)/"
        }
    }

    /// Lossless, persistence-friendly path identity. Foundation `String`
    /// equality treats canonically equivalent Unicode spellings as equal,
    /// while a normalization-sensitive filesystem can store both. Percent-
    /// encoded URL paths remain ASCII and retain their exact filesystem bytes.
    static func fileSystemIdentityPath(for url: URL) -> String {
        url.path(percentEncoded: true)
    }

    /// The scanner's file URL for exact filesystem bytes: CoreFoundation's
    /// constructor, as `FileManager`'s enumerator uses. Swift's
    /// `URL(fileURLWithFileSystemRepresentation:)` leaves `;` unescaped where
    /// this writes `%3B`. File IDs, sidecar validation and nested-session keys
    /// all derive their spelling here so they cannot diverge.
    static func scannerURL(fileSystemRepresentation path: UnsafePointer<CChar>, isDirectory: Bool) -> URL {
        NSURL(fileURLWithFileSystemRepresentation: path, isDirectory: isDirectory, relativeTo: nil) as URL
    }

    /// A path for display when its bytes aren't valid UTF-8, with each
    /// undecodable byte shown as U+FFFD; nil for every other path.
    ///
    /// Such names come from other systems, for example a Windows name with an
    /// unpaired UTF-16 surrogate on a FAT or exFAT card. macOS lists them but
    /// `lstat`/`opendir` refuse them (ENOENT, EINVAL), and HFS+ and FAT store
    /// new non-UTF-8 names as literal `%XX` text. Files never get a file ID:
    /// `URL.pathExtension` is empty for such paths, so discovery doesn't
    /// recognize them, and sidecar validation keeps refusing `%XX` escapes that
    /// aren't UTF-8. Discovery leaves out folders and media files with such a
    /// name and the review names them (`Inventory.leftOut`); every other
    /// unreadable folder still fails the scan. This names a folder that is
    /// opened itself, or one item when nothing else is there to review.
    static func displayPathIfNotUnicode(_ url: URL) -> String? {
        let encoded = Array(url.path(percentEncoded: true).utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(encoded.count)
        var index = 0
        while index < encoded.count {
            if encoded[index] == 0x25, index + 2 < encoded.count,
               let byte = UInt8(String(decoding: encoded[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                bytes.append(byte)
                index += 3
            } else {
                bytes.append(encoded[index])
                index += 1
            }
        }
        guard String(bytes: bytes, encoding: .utf8) == nil else { return nil }
        // A folder URL ends in `/`; `URL.path` drops it, and so does this.
        if bytes.count > 1, bytes.last == 0x2F { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `url` re-spelled as discovery would produce it, for IDs predicted from
    /// URLs that Louppe constructed itself (for example a rename target).
    static func scannerSpelledURL(_ url: URL) -> URL {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { scannerURL(fileSystemRepresentation: $0, isDirectory: url.hasDirectoryPath) }
        } ?? url
    }

    static func relativeFileIdentity(of url: URL, under root: URL) -> String {
        let path = fileSystemIdentityPath(for: url)
        let rootPath = fileSystemIdentityPath(for: root)
        if let relative = relativePath(path, under: rootPath) {
            return relative
        }
        // FileManager can enumerate the physical spelling of a path while a
        // user-selected root retains its logical spelling (for example
        // /tmp versus /private/tmp). Compare both resolved paths only as a
        // containment fallback; the returned name still comes from the
        // original percent-encoded filesystem path.
        let resolvedPath = fileSystemIdentityPath(
            for: url.resolvingSymlinksInPath()
        )
        let resolvedRootPath = fileSystemIdentityPath(
            for: root.resolvingSymlinksInPath()
        )
        if let relative = relativePath(
            resolvedPath,
            under: resolvedRootPath
        ) {
            return relative
        }
        return path.split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init)
            ?? path
    }

    fileprivate static func relativeDisplayPath(
        of url: URL,
        under root: URL
    ) -> String {
        let path = url.path
        let rootPath = root.path
        if let relative = relativePath(path, under: rootPath) {
            return relative
        }
        let resolvedPath = url.resolvingSymlinksInPath().path
        let resolvedRootPath = root.resolvingSymlinksInPath().path
        if let relative = relativePath(
            resolvedPath,
            under: resolvedRootPath
        ) {
            return relative
        }
        return url.lastPathComponent
    }

    private static func relativePath(
        _ path: String,
        under rootPath: String
    ) -> String? {
        let root = rootPath.trimmingCharacters(
            in: CharacterSet(charactersIn: "/")
        )
        let prefix = root.isEmpty ? "/" : "/\(root)/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }
}
