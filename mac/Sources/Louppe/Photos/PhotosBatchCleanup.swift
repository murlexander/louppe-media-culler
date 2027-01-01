import Foundation

/// Only marked, immediate UUID children of this Photos cache are disposable.
/// All recursive traversal/unlinking is relative to held no-follow descriptors.
/// This prevents parent redirection; it does not authenticate forged markers or
/// atomically exclude arbitrary same-user namespace edits.
enum PhotosBatchCleanup {
    static func remove(_ folders: [URL], cacheRoot: URL, operationJournalDirectory: URL?,
                       afterChunk: () throws -> Void = {},
                       beforeRemoval: () throws -> Void = {}) {
        guard !folders.isEmpty,
              let binding = try? DurableFileIO.DirectoryBinding(url: cacheRoot),
              let rootFD = try? openRoot(FileOperationJournal.resolvingSymlinksExactly(cacheRoot)) else { return }
        defer { Darwin.close(rootFD) }
        guard matches(rootFD, binding) else { return }
        let candidates = folders.filter {
            FileOperationJournal.exactPathsEqual($0.deletingLastPathComponent(), cacheRoot)
                && UUID(uuidString: $0.lastPathComponent) != nil
        }
        guard !candidates.isEmpty else { return }
        for folder in candidates {
            var finished = false
            while !finished {
                do {
                    try Task.checkCancellation()
                    // Revalidate all journals under the lock for every bounded
                    // chunk. A newly referenced batch must retain its remainder.
                    try FileOperationJournal.withUnreferencedPhotosBatches([folder], directory: operationJournalDirectory) { unreferenced in
                        guard !unreferenced.isEmpty else { finished = true; return }
                        try binding.requireCurrentPath()
                        try beforeRemoval()
                        let name = folder.lastPathComponent
                        let fd = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard fd >= 0 else { finished = true; return }
                        defer { Darwin.close(fd) }
                        guard marked(fd) else { finished = true; return }
                        var remaining = 64
                        finished = try removeContents(fd, remaining: &remaining, preservingBatchMarker: true)
                        if finished {
                            guard unlinkat(fd, ".louppe-photos-batch", 0) == 0 else { throw POSIXError(.EIO) }
                            _ = unlinkat(rootFD, name, AT_REMOVEDIR)
                        }
                    }
                    try afterChunk()
                } catch {
                    // Preserve the marker on contention, uncertainty or failed
                    // I/O. Ordinary pruning retries after the command retires.
                    return
                }
            }
        }
    }

    private static func matches(_ fd: Int32, _ binding: DurableFileIO.DirectoryBinding) -> Bool {
        var status = stat()
        return fstat(fd, &status) == 0 && binding.matches(status)
    }

    private static func openRoot(_ url: URL) throws -> Int32 {
        // Opening the permitted cache needs search access, not directory-read
        // access, to its ancestors. The caller verifies this descriptor against
        // the captured binding before any descriptor-relative cleanup.
        let fd = url.withUnsafeFileSystemRepresentation {
            $0.map { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else { throw POSIXError(.EIO) }
        return fd
    }

    private static func marked(_ directory: Int32) -> Bool {
        let fd = openat(directory, ".louppe-photos-batch", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        let expected = Array("louppe-photos-review-v1".utf8)
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_size == expected.count else { return false }
        var bytes = [UInt8](repeating: 0, count: expected.count + 1)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        return count == expected.count && Array(bytes.prefix(count)) == expected
    }

    private static func removeContents(_ directory: Int32, remaining: inout Int,
                                       preservingBatchMarker: Bool = false) throws -> Bool {
        let copy = dup(directory)
        guard copy >= 0 else { throw POSIXError(.EIO) }
        guard let stream = fdopendir(copy) else { Darwin.close(copy); throw POSIXError(.EIO) }
        defer { closedir(stream) }
        while true {
            try Task.checkCancellation()
            if remaining == 0 { return false }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw POSIXError(.EIO) }
                return true
            }
            let complete = try withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                try tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { name -> Bool in
                    if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return true }
                    // Failure or cancellation must leave a populated batch
                    // discoverable by the next ordinary pruning pass.
                    if preservingBatchMarker && strcmp(name, ".louppe-photos-batch") == 0 { return true }
                    var status = stat()
                    guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.EIO) }
                    let isDirectory = status.st_mode & S_IFMT == S_IFDIR
                    if isDirectory {
                        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard child >= 0 else { throw POSIXError(.EIO) }
                        defer { Darwin.close(child) }
                        guard try removeContents(child, remaining: &remaining) else { return false }
                        if remaining == 0 { return false }
                    }
                    guard unlinkat(directory, name, isDirectory ? AT_REMOVEDIR : 0) == 0 else { throw POSIXError(.EIO) }
                    remaining -= 1
                    return true
                }
            }
            if !complete { return false }
        }
    }
}
