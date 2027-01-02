import Darwin
import Foundation

/// Captured alongside the cache key, so workers cannot read a replacement file
/// and publish its bytes under the folder scan's earlier content revision.
/// Cache hits remain filesystem-free. Only uncached source reads validate.
struct MediaSourceRevision: Sendable {
    let url: URL
    private let identity: FileOperationJournal.FileIdentity?

    init(_ item: PhotoItem) {
        url = item.primaryURL
        identity = item.primaryFile.scannedIdentity
    }

    /// Any physical file (a pair's companion too) with its scanned identity.
    init(url: URL, identity: FileOperationJournal.FileIdentity?) {
        self.url = url
        self.identity = identity
    }

    func matchesCurrentFile() -> Bool {
        // Synthetic/legacy items have no scan identity; preserve their API.
        guard let identity else { return true }
        var current = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.lstat(path, &current)
        }
        guard result == 0,
              current.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              UInt64(current.st_dev) == identity.systemNumber,
              UInt64(current.st_ino) == identity.fileNumber,
              identity.logicalSize.map({ $0 == Int64(current.st_size) }) ?? true
        else { return false }
        func matches(_ expected: FileOperationJournal.FileIdentity.Timestamp?,
                     _ actual: timespec) -> Bool {
            expected.map {
                $0.seconds == Int64(actual.tv_sec)
                    && $0.nanoseconds == Int64(actual.tv_nsec)
            } ?? true
        }
        // The inode change time is deliberately not compared, as in
        // `FileOperationJournal.identitiesMatch(includeStatusChange: false)`:
        // Launch Services writes `com.apple.lastuseddate#PS`/`com.apple.macl`
        // when another app opens the file (Open With), and permission changes
        // bump it too, without changing content. Inode, size, modification and
        // birth time still detect a replacement or rewrite. Cache keys keep the
        // scanned identity, so nothing is invalidated by such a change.
        return matches(identity.modificationTime, current.st_mtimespec)
            && matches(identity.birthTime, current.st_birthtimespec)
    }

    func read<Result>(_ body: () -> Result?) -> Result? {
        guard matchesCurrentFile() else { return nil }
        let result = body()
        guard matchesCurrentFile() else { return nil }
        return result
    }

    static let changedMessage =
        L10n.text("This file changed since the folder was scanned. Rescan the folder to use the current file.")
}
