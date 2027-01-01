import Darwin
import Foundation

// Darwin exposes both `struct flock` and `flock(2)` under the same C name;
// Swift imports the struct but cannot spell the function unambiguously.
@_silgen_name("flock")
private func louppeFlock(_ descriptor: Int32, _ operation: Int32) -> Int32

/// Small POSIX durability boundary shared by session persistence and file
/// transactions. Foundation's `.atomic` option protects readers from partial
/// JSON, but it does not express the required file-sync -> rename ->
/// directory-sync ordering for sudden power loss.
enum DurableFileIO {
    /// Stable destination selected by the user. Directory timestamps are not
    /// identity: ordinary file creation changes them during every export.
    struct DirectoryBinding: Equatable, Sendable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let birthTime: FileOperationJournal.FileIdentity.Timestamp

        init(url: URL) throws {
            let descriptor = try openDescriptor(url,
                flags: O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
                operation: "open export folder")
            defer { Darwin.close(descriptor) }
            var status = stat()
            guard fstat(descriptor, &status) == 0 else {
                throw POSIXError(.EIO)
            }
            self.init(url: url, status: status)
        }

        fileprivate init(url: URL, status: stat) {
            self.url = url
            device = status.st_dev
            inode = status.st_ino
            birthTime = .init(seconds: Int64(status.st_birthtimespec.tv_sec),
                              nanoseconds: Int64(status.st_birthtimespec.tv_nsec))
        }

        func matches(_ status: stat) -> Bool {
            status.st_mode & S_IFMT == S_IFDIR && self == Self(url: url, status: status)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.url == rhs.url && lhs.device == rhs.device && lhs.inode == rhs.inode
                && lhs.birthTime.isSameFolderCreationDate(as: rhs.birthTime)
        }

        func requireCurrentPath() throws {
            var status = stat()
            let result = url.withUnsafeFileSystemRepresentation {
                $0.map { lstat($0, &status) } ?? -1
            }
            guard result == 0, matches(status) else {
                throw DestinationChanged()
            }
        }
    }

    struct DestinationChanged: LocalizedError {
        var errorDescription: String? {
            L10n.text("The destination folder changed or disconnected. Choose the folder again and retry. Your originals are unchanged.")
        }
    }

    /// The caller's copy-progress handler asked a descriptor copy to stop.
    struct CopyStopped: Error, Equatable {}

    private final class CopyProgressContext {
        let handler: (Int64) -> Bool
        var stopRequested = false
        var reportedError: Int32 = 0

        init(handler: @escaping (Int64) -> Bool) { self.handler = handler }
    }

    /// libcopyfile calls this on the copying thread after each data write.
    /// Errors must return QUIT: without a callback they fail the copy, while
    /// CONTINUE would retry a failed data write or silently drop an xattr.
    private static let copyProgressCallback: copyfile_callback_t = {
        what, stage, state, _, _, context in
        guard let context else { return COPYFILE_CONTINUE }
        let box = Unmanaged<CopyProgressContext>.fromOpaque(context)
            .takeUnretainedValue()
        if stage == COPYFILE_ERR {
            if box.reportedError == 0 { box.reportedError = errno }
            return COPYFILE_QUIT
        }
        guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS,
              let state else { return COPYFILE_CONTINUE }
        var copied: off_t = 0
        guard copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 else {
            return COPYFILE_CONTINUE
        }
        if box.handler(Int64(copied)) { return COPYFILE_CONTINUE }
        box.stopRequested = true
        return COPYFILE_QUIT
    }

    /// `fcopyfile(..., COPYFILE_ALL)` with an optional per-write progress
    /// and stop handler. The data path, metadata, xattrs and resource forks
    /// are unchanged by the callback.
    static func copyDescriptor(
        _ sourceFD: Int32,
        to targetFD: Int32,
        progress: ((Int64) -> Bool)?
    ) throws {
        let flags = copyfile_flags_t(COPYFILE_ALL)
        guard let progress else {
            guard fcopyfile(sourceFD, targetFD, nil, flags) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        let context = CopyProgressContext(handler: progress)
        let retained = Unmanaged.passRetained(context)
        defer { retained.release() }
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB),
                  unsafeBitCast(copyProgressCallback, to: UnsafeRawPointer.self)) == 0,
              copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX),
                  UnsafeRawPointer(retained.toOpaque())) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard fcopyfile(sourceFD, targetFD, state, flags) == 0 else {
            let code = errno
            if context.stopRequested { throw CopyStopped() }
            // QUIT from an error callback reports ECANCELED; keep the
            // underlying failure so it is never mistaken for a Stop.
            let failure = code == ECANCELED && context.reportedError != 0
                ? context.reportedError : (code == ECANCELED ? EIO : code)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
    }

    /// Gives a clone what `copyDescriptor` gives a copy: a new file's creation
    /// date, then the same call for permissions, ACL, flags, dates and attributes.
    /// That call moves the creation date back to an older modification date and
    /// may apply an ACL that forbids date changes, so it comes second. A folder
    /// that passes on such an ACL keeps the source's creation date instead.
    static func copyMetadata(_ sourceFD: Int32, toClone targetFD: Int32) throws {
        var created = timespec()
        clock_gettime(CLOCK_REALTIME, &created)
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        _ = fsetattrlist(targetFD, &attributes, &created, MemoryLayout<timespec>.size, 0)
        guard fchmod(targetFD, 0o600) == 0,
              fcopyfile(sourceFD, targetFD, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Keeps writes attached to the selected directory even if another process
    /// replaces a path component after our check. No polling or global lock.
    final class BoundDirectory: @unchecked Sendable {
        let binding: DirectoryBinding
        private let descriptor: Int32
        private let ancestors: [DirectoryBinding]
        var pathBindings: [DirectoryBinding] { ancestors + [binding] }

        init(_ binding: DirectoryBinding) throws {
            ancestors = []
            self.binding = binding
            descriptor = try openDescriptor(binding.url,
                flags: O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
                operation: "open export folder")
            var status = stat()
            guard fstat(descriptor, &status) == 0, binding.matches(status) else {
                Darwin.close(descriptor)
                throw DestinationChanged()
            }
        }

        private init(binding: DirectoryBinding, descriptor: Int32,
                     ancestors: [DirectoryBinding]) {
            self.binding = binding
            self.descriptor = descriptor
            self.ancestors = ancestors
        }

        deinit { Darwin.close(descriptor) }

        func requireCurrentPath() throws {
            for ancestor in ancestors { try ancestor.requireCurrentPath() }
            try binding.requireCurrentPath()
        }

        /// Open each exact component relative to an already verified parent.
        /// O_NOFOLLOW applies at every level, including existing directories.
        func openChildDirectory(
            component: Data,
            createIfMissing: Bool = false,
            syncPolicy: DirectorySyncPolicy = .required
        ) throws -> BoundDirectory {
            let child = try XMPExactFileSystemPath(url: binding.url)
                .appending(componentBytes: component).url
            try requireCurrentPath()
            let fd = try withName(child) { name in
                func openChild() -> Int32 {
                    var result: Int32
                    repeat {
                        result = openat(descriptor, name,
                            O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
                    } while result < 0 && errno == EINTR
                    return result
                }
                var result = openChild()
                if result < 0, errno == ENOENT, createIfMissing {
                    var created: Int32
                    repeat { created = mkdirat(descriptor, name, 0o755) }
                    while created != 0 && errno == EINTR
                    guard created == 0 || errno == EEXIST else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    if created == 0 { try sync(policy: syncPolicy) }
                    result = openChild()
                }
                guard result >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                return result
            }
            var status = stat()
            guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
                Darwin.close(fd)
                throw DestinationChanged()
            }
            let opened = BoundDirectory(binding: .init(url: child, status: status),
                descriptor: fd, ancestors: pathBindings)
            try opened.requireCurrentPath()
            return opened
        }

        func openDescendantDirectory(at url: URL) throws -> BoundDirectory {
            let root = try XMPExactFileSystemPath(url: binding.url)
            let target = try XMPExactFileSystemPath(url: url)
            if target.bytes == root.bytes {
                try requireCurrentPath()
                return self
            }
            var prefix = root.bytes
            if prefix.last != UInt8(ascii: "/") { prefix.append(UInt8(ascii: "/")) }
            guard target.bytes.starts(with: prefix) else {
                // Scanner URLs may use /private/var while the selected root
                // uses /var. Resolve only that root, never target descendants,
                // and prove the alternate root names the held directory.
                let resolved = try FileOperationJournal.resolvingSymlinksExactly(binding.url)
                guard try XMPExactFileSystemPath(url: resolved).bytes != root.bytes else {
                    throw DestinationChanged()
                }
                var status = stat()
                guard fstat(descriptor, &status) == 0 else { throw DestinationChanged() }
                let alias = DirectoryBinding(url: resolved, status: status)
                try alias.requireCurrentPath()
                try requireCurrentPath()
                let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
                guard duplicate >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                return try BoundDirectory(binding: alias, descriptor: duplicate,
                    ancestors: pathBindings).openDescendantDirectory(at: url)
            }
            var current = self
            for component in target.bytes.dropFirst(prefix.count).split(separator: UInt8(ascii: "/")) {
                current = try current.openChildDirectory(component: Data(component))
            }
            return current
        }

        private func withName<T>(_ url: URL, _ body: (UnsafePointer<CChar>) throws -> T) throws -> T {
            let path = try XMPExactFileSystemPath(url: url)
            guard path.parent.bytes == FileOperationJournal.exactPathBytes(for: binding.url) else {
                throw DestinationChanged()
            }
            let name = path.lastComponentBytes
            guard !name.contains(0), !name.contains(UInt8(ascii: "/")),
                  name != Data(".".utf8), name != Data("..".utf8) else {
                throw DestinationChanged()
            }
            return try (Array(name) + [0]).withUnsafeBytes {
                try body($0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
        }

        private func create(_ url: URL) throws -> Int32 {
            try requireCurrentPath()
            let fd = try withName(url) {
                openat(descriptor, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return fd
        }

        /// `progress` receives the data bytes written so far after each
        /// write and returns `false` to stop; the copy then throws
        /// `CopyStopped` and leaves its partial temporary for the caller's
        /// identity-checked cleanup. Without `flushes` the copy is only written
        /// out; `flush(_:)` then makes it durable together with others.
        func copy(from source: URL, to temporary: URL,
                  expectedSourceIdentity: FileOperationJournal.FileIdentity,
                  flushes: Bool = true,
                  afterSourceOpened: () throws -> Void = {},
                  afterDestinationOpened: () -> Void = {},
                  progress: ((Int64) -> Bool)? = nil) throws {
            if let camera = CameraFolder.containing(source) {
                return try copy(from: source, on: camera, to: temporary, expectedSourceIdentity: expectedSourceIdentity, progress: progress)
            }
            let sourceFD = try openDescriptor(source,
                flags: O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
                operation: "open source for copy")
            defer { Darwin.close(sourceFD) }
            try afterSourceOpened()
            // Resolve volume facts through the granted source, never its volume
            // root (which a sandbox grant need not permit). The fresh path's
            // device and identity must match the descriptor below; a raced
            // replacement cannot lend its volume facts to the opened file.
            let volume = try FileOperationJournal.captureIdentity(at: source)
            func requireOpenedSource() throws {
                var status = stat()
                guard fstat(sourceFD, &status) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard status.st_mode & S_IFMT == S_IFREG,
                      UInt64(status.st_dev) == volume.systemNumber,
                      UInt64(status.st_ino) == volume.fileNumber,
                      FileOperationJournal.identitiesMatch(
                        expected: expectedSourceIdentity,
                        actual: FileOperationJournal.identity(
                            from: status, volumeRootPath: volume.volumeRootPath,
                            volumeUUIDString: volume.volumeUUIDString
                        ),
                        includeStatusChange: true
                      ) else { throw POSIXError(.ESTALE) }
            }
            try requireOpenedSource()
            let clone = try cloneFile(sourceFD, to: temporary)
            let targetFD = try clone ?? create(temporary)
            defer { Darwin.close(targetFD) }
            afterDestinationOpened()
            if clone != nil {
                try DurableFileIO.copyMetadata(sourceFD, toClone: targetFD)
                if progress?(expectedSourceIdentity.logicalSize ?? 0) == false { throw CopyStopped() }
            } else {
                // Apple's descriptor copy preserves file metadata and resource
                // forks while never resolving the destination path again.
                try DurableFileIO.copyDescriptor(sourceFD, to: targetFD, progress: progress)
            }
            try requireOpenedSource()
            if flushes {
                try syncNewFile(targetFD, path: temporary.path)
            } else {
                try syncDescriptor(targetFD, path: temporary.path, fullSync: false)
            }
            try requireCurrentPath()
        }

        /// Clones the opened source into this held folder, or returns nil for
        /// an ordinary copy: another volume or file system, a system refusal, or
        /// a file flag (locked, compressed, not downloaded) that a clone would keep.
        private func cloneFile(_ sourceFD: Int32, to temporary: URL) throws -> Int32? {
            try requireCurrentPath()
            var source = stat()
            guard fstat(sourceFD, &source) == 0, DurableFileIO.isClonable(source),
                  onSameAPFSVolume(sourceFD, descriptor),
                  // The clone shares the source's blocks, so they must be written out too.
                  fsync(sourceFD) == 0,
                  try withName(temporary, { fclonefileat(sourceFD, descriptor, $0, UInt32(CLONE_NOOWNERCOPY)) }) == 0
            else { return nil }
            let fd = try withName(temporary) {
                openat(descriptor, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            }
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            // A fresh clone still has its source's size and dates. Anything else
            // at this name isn't ours to change.
            var clone = stat()
            guard fstat(fd, &clone) == 0, clone.st_mode & S_IFMT == S_IFREG, clone.st_dev == source.st_dev,
                  clone.st_size == source.st_size,
                  clone.st_mtimespec.tv_sec == source.st_mtimespec.tv_sec,
                  clone.st_mtimespec.tv_nsec == source.st_mtimespec.tv_nsec,
                  clone.st_birthtimespec.tv_sec == source.st_birthtimespec.tv_sec,
                  clone.st_birthtimespec.tv_nsec == source.st_birthtimespec.tv_nsec else {
                Darwin.close(fd)
                throw POSIXError(.ESTALE)
            }
            return fd
        }

        /// The camera sends the file, and its stand-in the date.
        private func copy(from source: URL, on camera: CameraFolder, to temporary: URL,
                          expectedSourceIdentity: FileOperationJournal.FileIdentity, progress: ((Int64) -> Bool)?) throws {
            func requireSource() throws -> FileOperationJournal.FileIdentity {
                let identity = try FileOperationJournal.captureIdentity(at: source)
                guard FileOperationJournal.identitiesMatch(expected: expectedSourceIdentity, actual: identity, includeStatusChange: true)
                else { throw POSIXError(.ESTALE) }
                return identity
            }
            _ = try requireSource()
            let targetFD = try create(temporary)
            defer { Darwin.close(targetFD) }
            var copied: Int64 = 0
            try camera.copy(source) { data in
                try writeAll(data, descriptor: targetFD, path: temporary.path)
                copied += Int64(data.count)
                if progress?(copied) == false { throw CopyStopped() }
            }
            guard copied == expectedSourceIdentity.logicalSize else { throw CameraError.incomplete }
            if let date = try requireSource().modificationTime {
                let time = timespec(tv_sec: Int(date.seconds), tv_nsec: Int(date.nanoseconds))
                guard futimens(targetFD, [time, time]) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            guard fchmod(targetFD, 0o644) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try syncNewFile(targetFD, path: temporary.path)
            try requireCurrentPath()
        }

        /// `syncsEntry` also makes the file's name in this folder durable. Without
        /// `flushes` the file is only written out, as in `copy`.
        func write(_ data: Data, to temporary: URL, syncsEntry: Bool = false, flushes: Bool = true) throws {
            let fd = try create(temporary)
            defer { Darwin.close(fd) }
            try writeAll(data, descriptor: fd, path: temporary.path)
            if syncsEntry && flushes {
                try syncNewFile(fd, path: temporary.path)
            } else {
                try syncDescriptor(fd, path: temporary.path, fullSync: flushes)
            }
            try requireCurrentPath()
        }

        /// Returns only once the contents, then the name in this folder, are durable.
        private func syncNewFile(_ fd: Int32, path: String) throws {
            if try DurableFileIO.syncTogether(fd, then: descriptor, path: path) { return }
            try syncDescriptor(fd, path: path, fullSync: true)
            try syncDescriptor(descriptor, path: binding.url.path, fullSync: true)
        }

        /// Makes everything written out before, and the changes in these folders,
        /// durable with one full flush. The folders must share one APFS volume.
        static func flush(_ directories: [BoundDirectory]) throws {
            guard let last = directories.last else { return }
            for directory in directories {
                let command = directory === last ? F_FULLFSYNC : F_BARRIERFSYNC
                if try !issue(command, directory.descriptor, path: directory.binding.url.path) {
                    try syncDescriptor(directory.descriptor, path: directory.binding.url.path, fullSync: true)
                }
            }
        }

        /// Without `flushes` the new name isn't durable until `flush(_:)`.
        func publish(from temporary: URL, to target: URL, flushes: Bool = true) throws {
            try requireCurrentPath()
            let result = try withName(temporary) { sourceName in
                try withName(target) { targetName in
                    renameatx_np(descriptor, sourceName, descriptor, targetName, UInt32(RENAME_EXCL))
                }
            }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard flushes else { return }
            try syncDescriptor(descriptor, path: binding.url.path, fullSync: true)
            try requireCurrentPath()
        }

        /// XMP publication holds the original parent through temporary write,
        /// final source/packet validation, rename, cleanup, and directory flush.
        func atomicWrite(_ data: Data, to target: URL, exclusive: Bool,
                         validateBeforePublish: () throws -> Void) throws {
            let temporary = binding.url.appendingPathComponent(
                ".louppe-write-\(UUID().uuidString.lowercased()).tmp"
            )
            let fd = try create(temporary)
            defer { Darwin.close(fd) }
            var owned = stat()
            guard fstat(fd, &owned) == 0 else { throw POSIXError(.EIO) }
            var shouldRemoveTemporary = true
            defer {
                if shouldRemoveTemporary {
                    // Inspect and unlink through the held directory. A replaced
                    // pathname must never redirect cleanup into another folder.
                    _ = try? withName(temporary) { name in
                        var live = stat()
                        guard fstatat(descriptor, name, &live, AT_SYMLINK_NOFOLLOW) == 0,
                              live.st_mode & S_IFMT == S_IFREG,
                              live.st_dev == owned.st_dev, live.st_ino == owned.st_ino else { return }
                        _ = unlinkat(descriptor, name, 0)
                    }
                }
            }
            try writeAll(data, descriptor: fd, path: temporary.path)
            try syncDescriptor(fd, path: temporary.path, fullSync: true)
            var flushed = stat()
            guard fstat(fd, &flushed) == 0 else { throw POSIXError(.EIO) }
            try validateBeforePublish()
            try requireCurrentPath()
            let result = try withName(temporary) { sourceName in
                var named = stat()
                guard fstatat(descriptor, sourceName, &named, AT_SYMLINK_NOFOLLOW) == 0,
                      named.st_mode & S_IFMT == S_IFREG,
                      named.st_dev == flushed.st_dev, named.st_ino == flushed.st_ino,
                      named.st_size == flushed.st_size,
                      named.st_birthtimespec.tv_sec == flushed.st_birthtimespec.tv_sec,
                      named.st_birthtimespec.tv_nsec == flushed.st_birthtimespec.tv_nsec,
                      named.st_mtimespec.tv_sec == flushed.st_mtimespec.tv_sec,
                      named.st_mtimespec.tv_nsec == flushed.st_mtimespec.tv_nsec,
                      named.st_ctimespec.tv_sec == flushed.st_ctimespec.tv_sec,
                      named.st_ctimespec.tv_nsec == flushed.st_ctimespec.tv_nsec else {
                    throw DestinationChanged()
                }
                return try withName(target) { targetName in
                    renameatx_np(descriptor, sourceName, descriptor, targetName,
                                 exclusive ? UInt32(RENAME_EXCL) : 0)
                }
            }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            shouldRemoveTemporary = false
            try syncDescriptor(descriptor, path: binding.url.path, fullSync: true)
            try requireCurrentPath()
        }

        /// Rename through held parent directories. A path component swapped
        /// after these descriptors were opened cannot redirect the move.
        func move(
            _ source: URL,
            to target: URL,
            in targetDirectory: BoundDirectory,
            strategy: NoOverwriteRenameStrategy
        ) throws {
            try requireCurrentPath()
            try targetDirectory.requireCurrentPath()
            switch strategy {
            case .exclusivePOSIX:
                let result = try withName(source) { sourceName in
                    try targetDirectory.withName(target) { targetName in
                        renameatx_np(
                            descriptor, sourceName,
                            targetDirectory.descriptor, targetName,
                            UInt32(RENAME_EXCL)
                        )
                    }
                }
                guard result == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            case .foundation:
                // ExFAT lacks RENAME_EXCL. Its probed Foundation fallback is
                // still path-based, so refuse a known parent replacement.
#if LOUPPE_TEST_SEAMS
                DurableFileIO.foundationRenameWillStartForTesting()
#endif
                try DurableFileIO.renameWithoutOverwrite(
                    from: source, to: target, strategy: strategy
                )
            }
            // The caller records the side effect immediately after return.
            // A post-rename path check here would throw before it could know
            // that the source entry has already moved.
        }

        /// Whether this name in this folder is the recorded file, wherever the
        /// folder's path leads by now. A rename changes only its change time.
        private func holds(_ url: URL, _ identity: FileOperationJournal.FileIdentity) -> Bool {
            var live = stat()
            guard (try? withName(url) { fstatat(descriptor, $0, &live, AT_SYMLINK_NOFOLLOW) }) == 0,
                  live.st_mode & S_IFMT == S_IFREG, UInt64(live.st_dev) == identity.systemNumber else { return false }
            return FileOperationJournal.identitiesMatch(
                expected: identity,
                actual: FileOperationJournal.identity(from: live, volumeRootPath: identity.volumeRootPath,
                                                      volumeUUIDString: identity.volumeUUIDString),
                includeStatusChange: false
            )
        }

        /// Brings an original back to its name in this folder from whichever of
        /// `places` has it, through the held folders. True once it is here, durably.
        func takeBack(_ original: URL, identity: FileOperationJournal.FileIdentity,
                      from places: [(folder: BoundDirectory, url: URL)], policy: DirectorySyncPolicy) -> Bool {
            do {
                if let place = places.first(where: { $0.folder.holds($0.url, identity) }) {
                    let result = try place.folder.withName(place.url) { name in
                        try withName(original) {
                            renameatx_np(place.folder.descriptor, name, descriptor, $0, UInt32(RENAME_EXCL))
                        }
                    }
                    guard result == 0 else { return false }
                }
                guard holds(original, identity) else { return false }
                // Also when it was here already: that rename may not be durable yet.
                for (index, place) in places.enumerated()
                where !places[..<index].contains(where: { $0.folder === place.folder }) {
                    try place.folder.syncRename(to: self, policy: policy)
                }
                return true
            } catch { return false }
        }

        func syncRename(
            to targetDirectory: BoundDirectory,
            policy: DirectorySyncPolicy
        ) throws {
            // Durability order is destination, then source. Keep syncing the
            // held folders even if one of their pathnames was replaced.
            if targetDirectory.binding != binding,
               try DurableFileIO.syncTogether(targetDirectory.descriptor, then: descriptor,
                                              path: targetDirectory.binding.url.path) { return }
            try targetDirectory.sync(policy: policy)
            if targetDirectory.binding != binding {
                try sync(policy: policy)
            }
        }

        private func sync(policy: DirectorySyncPolicy) throws {
            do {
                try DurableFileIO.syncDescriptor(
                    descriptor, path: binding.url.path, fullSync: true
                )
            } catch {
                guard DurableFileIO.shouldIgnoreUnsupportedDirectorySync(
                    error, policy: policy
                ) else { throw error }
            }
        }
    }


    /// Some removable filesystems implement atomic renames but reject fsync
    /// on directory descriptors. Source Organization may opt into the weaker
    /// boundary only after identifying that exact filesystem and warning the
    /// photographer. Every other file operation remains strict by default.
    enum DirectorySyncPolicy: Equatable, Sendable {
        case required
        case allowUnsupported
    }

    enum NoOverwriteRenameStrategy: Equatable, Sendable {
        case exclusivePOSIX
        case foundation
    }

    enum IOError: LocalizedError {
        case system(operation: String, path: String, code: Int32)

        var errorDescription: String? {
            switch self {
            case .system(let operation, let path, let code):
                let message = String(cString: strerror(code))
                return L10n.text("\(operation) failed for \(path) (\(code): \(message)).")
            }
        }
    }

    /// Serializes a filesystem transaction across every Louppe process that
    /// uses the same lock-file path. The descriptor stays open for the entire
    /// body, so process exit also releases the advisory lock automatically.
    ///
    /// Keep the lock file outside the photographer's folder: a read-only card
    /// must still be able to serialize a fallback save in Application Support.
    static func withExclusiveFileLock<Result>(
        at lockFile: URL,
        timeout: TimeInterval = 2,
        beforeLock: () -> Void = {},
        perform body: () throws -> Result
    ) throws -> Result {
        let parent = lockFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true
        )

        let descriptor = try openLockFile(lockFile)
        defer { Darwin.close(descriptor) }
        try requireDescriptorType(
            descriptor,
            type: mode_t(S_IFREG),
            path: lockFile.path,
            operation: "verify persistence lock"
        )

        // This hook exists solely so the two-persistence-instance durability
        // test can prove that its second writer reached the actual lock wait.
        beforeLock()
        // Never let a stale or wedged second Louppe process freeze saving,
        // folder changes, or Quit forever. The transaction remains exclusive,
        // but a contended caller gets a normal retryable save failure after a
        // short bounded wait.
        let boundedTimeout: TimeInterval
        if timeout.isFinite {
            boundedTimeout = min(max(0, timeout), 60)
        } else {
            boundedTimeout = 2
        }
        let timeoutNanoseconds = UInt64(
            boundedTimeout * 1_000_000_000
        )
        let deadline = DispatchTime.now().uptimeNanoseconds
            + timeoutNanoseconds
        while true {
            if louppeFlock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                break
            }
            let failure = errno
            guard failure == EINTR
                    || failure == EWOULDBLOCK
                    || failure == EAGAIN else {
                throw IOError.system(
                    operation: "acquire persistence lock",
                    path: lockFile.path,
                    code: failure
                )
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else {
                throw IOError.system(
                    operation: "wait for persistence lock",
                    path: lockFile.path,
                    code: EWOULDBLOCK
                )
            }
            if failure == EINTR {
                continue
            }
            let remainingMicroseconds = (deadline - now) / 1_000
            usleep(useconds_t(max(1, min(25_000, remainingMicroseconds))))
        }
        defer {
            while louppeFlock(descriptor, LOCK_UN) != 0 && errno == EINTR {}
        }
        return try body()
    }

    /// Writes a new file in the destination directory, flushes its contents,
    /// atomically replaces the destination, then flushes the directory entry.
    /// `fullSync` additionally asks macOS to push device write caches before
    /// returning; use it for commit records and photographer-visible state.
    /// `sharesFolderSync` lets a full sync of the folder also cover the contents
    /// (see `syncTogether`). Operation journals and session files ask for it.
    static func atomicWrite(
        _ data: Data,
        to destination: URL,
        fullSync: Bool,
        sharesFolderSync: Bool = false,
        validateBeforeReplace: () throws -> Void = {},
        afterReplaceForTesting: () throws -> Void = {}
    ) throws {
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(
            ".louppe-write-\(UUID().uuidString.lowercased()).tmp"
        )
        var shouldRemoveTemporary = false
        defer {
            if shouldRemoveTemporary {
                try? unlinkRegularFile(at: temporary)
            }
        }

        let descriptor = try openFileForCreation(temporary)
        shouldRemoveTemporary = true
        var closeNeeded = true
        defer {
            if closeNeeded { Darwin.close(descriptor) }
        }
        try writeAll(data, descriptor: descriptor, path: temporary.path)
        let folder = fullSync && sharesFolderSync ? try? openDescriptor(
            parent,
            flags: O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
            operation: "open directory for sync"
        ) : nil
        defer { if let folder { Darwin.close(folder) } }
        let awaitsFolderSync = try folder.map {
            try onSameAPFSVolume(descriptor, $0) && issue(F_BARRIERFSYNC, descriptor, path: temporary.path)
        } ?? false
        if !awaitsFolderSync {
            try syncDescriptor(
                descriptor,
                path: temporary.path,
                fullSync: fullSync
            )
            let closeResult = Darwin.close(descriptor)
            let closeFailure = errno
            closeNeeded = false
            guard closeResult == 0 else {
                throw IOError.system(
                    operation: "close",
                    path: temporary.path,
                    code: closeFailure
                )
            }
        }

        // Run compare-and-swap guards only after the potentially slow write
        // and hardware flush. This narrows an external-edit race to the final
        // validation/rename syscall boundary while still leaving the existing
        // destination untouched when validation fails.
        try validateBeforeReplace()
        try replaceByRename(from: temporary, to: destination)
        shouldRemoveTemporary = false
        // Deterministic tests use this boundary to model an error after rename
        // committed but before the parent-directory sync returned.
        try afterReplaceForTesting()
        if awaitsFolderSync, let folder {
            if try issue(F_FULLFSYNC, folder, path: parent.path) { return }
            try syncDescriptor(descriptor, path: destination.path, fullSync: true)
        }
        try syncDirectory(parent, fullSync: fullSync)
    }

    /// Writes `data` beside `destination` and out to the drive, for `replace(_:)`.
    static func prepareReplacement(_ data: Data, for destination: URL) throws -> (temporary: URL, destination: URL) {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".louppe-write-\(UUID().uuidString.lowercased()).tmp")
        let descriptor = try openFileForCreation(temporary)
        defer { Darwin.close(descriptor) }
        try writeAll(data, descriptor: descriptor, path: temporary.path)
        try syncDescriptor(descriptor, path: temporary.path, fullSync: false)
        return (temporary, destination)
    }

    /// Gives prepared files of one APFS folder their final names and makes them
    /// durable with one full flush. The barrier keeps every file's contents ahead
    /// of all the names, so a name never appears with torn contents (`fcntl(2)`).
    /// Stops at the first name that fails; `count` files before it are durable.
    /// Without `flushes` they only stay ahead of whatever is written next.
    static func replace(_ prepared: [(temporary: URL, destination: URL)],
                        flushes: Bool = true) throws -> (count: Int, failure: (any Error)?) {
        guard let last = prepared.last else { return (0, nil) }
        let folder = last.destination.deletingLastPathComponent()
        let directory = try openDescriptor(folder, flags: O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
                                           operation: "open directory for sync")
        defer { Darwin.close(directory) }
        if try !issue(F_BARRIERFSYNC, directory, path: folder.path) {
            try syncDescriptor(directory, path: folder.path, fullSync: true)
        }
        var count = 0, failure: (any Error)?
        for file in prepared {
            do { try replaceByRename(from: file.temporary, to: file.destination) } catch {
                failure = error
                break
            }
            count += 1
        }
        if try !issue(flushes ? F_FULLFSYNC : F_BARRIERFSYNC, directory, path: folder.path) {
            try syncDescriptor(directory, path: folder.path, fullSync: true)
        }
        return (count, failure)
    }

    static func isClonable(_ status: Darwin.stat) -> Bool {
        status.st_flags & ~UInt32(UF_HIDDEN) == 0 && status.st_mode & S_IRUSR != 0
    }

    /// The APFS volume that holds this file or folder; nil anywhere else.
    static func apfsVolume(of url: URL) -> UInt64? {
        var status = statfs()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { statfs($0, &status) } ?? -1 }) == 0,
              withUnsafeBytes(of: status.f_fstypename, { $0.starts(with: "apfs\0".utf8) }) else { return nil }
        return withUnsafeBytes(of: status.f_fsid) { $0.loadUnaligned(as: UInt64.self) }
    }

    /// Whether this volume is on a drive that can't be pulled out or ejected.
    /// Disk images and unknown answers count as ones that can.
    static func isInternalDrive(_ url: URL) -> Bool {
#if LOUPPE_TEST_SEAMS
        if let answer = syncObserverLock.withLock({ internalDrive }) { return answer }
#endif
        let volume = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey])
        return volume?.volumeIsInternal == true && volume?.volumeIsRemovable == false && volume?.volumeIsEjectable == false
    }

    /// Publishes a brand-new file without ever replacing an entry that appears
    /// after preflight. XMP sidecar creation uses this instead of
    /// `atomicWrite`, because a concurrent application may create the packet
    /// between planning and the final rename.
    static func atomicCreate(
        _ data: Data,
        at destination: URL,
        fullSync: Bool,
        validateBeforePublish: () throws -> Void = {}
    ) throws {
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(
            ".louppe-write-\(UUID().uuidString.lowercased()).tmp"
        )
        var shouldRemoveTemporary = false
        defer {
            if shouldRemoveTemporary {
                try? unlinkRegularFile(at: temporary)
            }
        }

        let descriptor = try openFileForCreation(temporary)
        shouldRemoveTemporary = true
        var closeNeeded = true
        defer {
            if closeNeeded { Darwin.close(descriptor) }
        }
        try writeAll(data, descriptor: descriptor, path: temporary.path)
        try syncDescriptor(
            descriptor,
            path: temporary.path,
            fullSync: fullSync
        )
        let closeResult = Darwin.close(descriptor)
        let closeFailure = errno
        closeNeeded = false
        guard closeResult == 0 else {
            throw IOError.system(
                operation: "close",
                path: temporary.path,
                code: closeFailure
            )
        }

        try validateBeforePublish()
        try atomicExclusiveRename(from: temporary, to: destination)
        shouldRemoveTemporary = false
        try syncDirectory(parent, fullSync: fullSync)
    }

    /// Capability probes are disposable and deliberately do not claim power-
    /// loss durability. They exist only to prove the volume's rename behavior
    /// before any photographer-owned file is touched.
    static func writeCapabilityProbeFile(
        _ data: Data,
        to destination: URL
    ) throws {
        let descriptor = try openFileForCreation(destination)
        var closeNeeded = true
        defer {
            if closeNeeded { Darwin.close(descriptor) }
        }
        try writeAll(data, descriptor: descriptor, path: destination.path)
        let closeResult = Darwin.close(descriptor)
        let closeFailure = errno
        closeNeeded = false
        guard closeResult == 0 else {
            throw IOError.system(
                operation: "close capability probe",
                path: destination.path,
                code: closeFailure
            )
        }
    }

    static func syncFile(at url: URL, fullSync: Bool) throws {
        let descriptor = try openDescriptor(
            url,
            flags: O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            operation: "open file for sync"
        )
        defer { Darwin.close(descriptor) }
        try requireDescriptorType(
            descriptor,
            type: mode_t(S_IFREG),
            path: url.path,
            operation: "verify regular file"
        )
        try syncDescriptor(
            descriptor,
            path: url.path,
            fullSync: fullSync
        )
    }

    @discardableResult
    static func syncDirectory(
        _ url: URL,
        fullSync: Bool = false,
        policy: DirectorySyncPolicy = .required
    ) throws -> Bool {
        let descriptor = try openDescriptor(
            url,
            flags: O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW,
            operation: "open directory for sync"
        )
        defer { Darwin.close(descriptor) }
        try requireDescriptorType(
            descriptor,
            type: mode_t(S_IFDIR),
            path: url.path,
            operation: "verify directory"
        )
        do {
            try syncDescriptor(
                descriptor,
                path: url.path,
                fullSync: fullSync
            )
            return true
        } catch {
            guard shouldIgnoreUnsupportedDirectorySync(
                error,
                policy: policy
            ) else { throw error }
            return false
        }
    }

    /// Persists both directory-entry changes made by a successful rename.
    /// Call this immediately after the rename syscall and before checkpointing
    /// the new journal state.
    @discardableResult
    static func syncRenameDirectories(
        from source: URL,
        to destination: URL,
        fullSync: Bool = false,
        policy: DirectorySyncPolicy = .required
    ) throws -> Bool {
        let sourceParent = source.deletingLastPathComponent()
        let destinationParent = destination.deletingLastPathComponent()
        if destinationParent.path(percentEncoded: true)
            == sourceParent.path(percentEncoded: true) {
            return try syncDirectory(
                destinationParent,
                fullSync: fullSync,
                policy: policy
            )
        } else {
            // Make the new name durable before the old name's removal. If
            // sudden power loss lands between these flushes, two names are a
            // recoverable ambiguity; zero names could lose the only path to an
            // original photograph.
            let destinationSynced = try syncDirectory(
                destinationParent,
                fullSync: fullSync,
                policy: policy
            )
            let sourceSynced = try syncDirectory(
                sourceParent,
                fullSync: fullSync,
                policy: policy
            )
            return destinationSynced && sourceSynced
        }
    }

    @discardableResult
    static func syncRemoval(
        of url: URL,
        fullSync: Bool = false,
        policy: DirectorySyncPolicy = .required
    ) throws -> Bool {
        try syncDirectory(
            url.deletingLastPathComponent(),
            fullSync: fullSync,
            policy: policy
        )
    }

    static func shouldIgnoreUnsupportedDirectorySync(
        _ error: Error,
        policy: DirectorySyncPolicy
    ) -> Bool {
        guard policy == .allowUnsupported else { return false }
        let unsupportedCodes = [Int(EINVAL), Int(ENOTSUP), Int(ENOTTY)]
        if case IOError.system(_, _, let code) = error {
            return unsupportedCodes.contains(Int(code))
        }
        let cocoa = error as NSError
        return cocoa.domain == NSPOSIXErrorDomain
            && unsupportedCodes.contains(cocoa.code)
    }

    /// Exclusive, same-volume rename syscall, and the Move correctness
    /// boundary: unlike `FileManager.moveItem`, it can never fall back to
    /// copy-then-delete. `RENAME_EXCL` also closes the collision-plan race: if
    /// anything appears at the target (including a rollback source), both
    /// files stay intact. A changed mount fails with `EXDEV`. Directory syncing stays
    /// separate so callers can record that the side effect happened even if a
    /// later flush fails.
    static func atomicExclusiveRename(from source: URL, to destination: URL) throws {
        var failure: Int32 = 0
        let result: Int32 = source.withUnsafeFileSystemRepresentation {
            sourcePath in
            destination.withUnsafeFileSystemRepresentation {
                destinationPath in
                guard let sourcePath, let destinationPath else {
                    failure = EINVAL
                    return Int32(-1)
                }
                var status: Int32
                repeat {
                    status = Darwin.renamex_np(
                        sourcePath,
                        destinationPath,
                        UInt32(RENAME_EXCL)
                    )
                } while status != 0 && errno == EINTR
                if status != 0 { failure = errno }
                return status
            }
        }
        guard result == 0 else {
            throw POSIXError(
                POSIXErrorCode(rawValue: failure) ?? .EIO
            )
        }
    }

    /// Moves one same-volume entry without replacing an existing destination.
    /// APFS and other capable filesystems use the race-free POSIX primitive.
    /// ExFAT uses Foundation's documented no-overwrite move contract after a
    /// disposable probe has proved that it is an inode-preserving rename on
    /// the exact mounted volume.
    static func renameWithoutOverwrite(
        from source: URL,
        to destination: URL,
        strategy: NoOverwriteRenameStrategy
    ) throws {
        switch strategy {
        case .exclusivePOSIX:
            try atomicExclusiveRename(from: source, to: destination)
        case .foundation:
            let sourceDevice = try deviceNumber(
                at: source,
                expectedType: mode_t(S_IFREG)
            )
            let destinationDevice = try deviceNumber(
                at: destination.deletingLastPathComponent(),
                expectedType: mode_t(S_IFDIR)
            )
            guard sourceDevice == destinationDevice else {
                throw IOError.system(
                    operation: "verify same-volume move",
                    path: destination.path,
                    code: EXDEV
                )
            }
            try FileManager().moveItem(at: source, to: destination)
        }
    }

    /// Reads a bounded regular file without following a leaf symlink. Journal
    /// recovery uses this instead of `Data(contentsOf:)` so a malformed entry
    /// cannot redirect the reader or allocate unbounded memory at launch.
    static func readRegularFile(
        at url: URL,
        maximumBytes: Int
    ) throws -> Data {
        guard maximumBytes >= 0 else {
            throw IOError.system(
                operation: "validate read limit",
                path: url.path,
                code: EINVAL
            )
        }
        let descriptor = try openDescriptor(
            url,
            flags: O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            operation: "open regular file for read"
        )
        defer { Darwin.close(descriptor) }
        let info = try requireDescriptorType(
            descriptor,
            type: mode_t(S_IFREG),
            path: url.path,
            operation: "verify regular file"
        )
        guard info.st_size >= 0,
              info.st_size <= Int64(maximumBytes) else {
            throw IOError.system(
                operation: "bound regular-file read",
                path: url.path,
                code: EFBIG
            )
        }

        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let result = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
            }
            if result == 0 { return data }
            if result < 0 {
                if errno == EINTR { continue }
                throw IOError.system(
                    operation: "read",
                    path: url.path,
                    code: errno
                )
            }
            let count = Int(result)
            guard count <= maximumBytes - data.count else {
                throw IOError.system(
                    operation: "bound regular-file read",
                    path: url.path,
                    code: EFBIG
                )
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    /// Removes exactly one regular-file directory entry. Unlike
    /// `FileManager.removeItem`, this can never recurse through a directory if
    /// a recovery candidate is swapped after it was first inspected.
    static func unlinkRegularFile(at url: URL) throws {
        var info = Darwin.stat()
        var status: Int32 = -1
        var failure: Int32 = 0
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                failure = EINVAL
                return
            }
            repeat {
                status = Darwin.lstat(path, &info)
            } while status != 0 && errno == EINTR
            if status != 0 {
                failure = errno
                return
            }
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                failure = EFTYPE
                status = -1
                return
            }
            repeat {
                status = Darwin.unlink(path)
            } while status != 0 && errno == EINTR
            if status != 0 { failure = errno }
        }
        guard status == 0 else {
            throw IOError.system(
                operation: "unlink regular file",
                path: url.path,
                code: failure
            )
        }
    }

    private static func openFileForCreation(_ url: URL) throws -> Int32 {
        try openDescriptor(
            url,
            flags: O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode: 0o600,
            operation: "create temporary file"
        )
    }

    private static func deviceNumber(
        at url: URL,
        expectedType: mode_t
    ) throws -> dev_t {
        var info = Darwin.stat()
        var failure: Int32 = 0
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                failure = EINVAL
                return Int32(-1)
            }
            var value: Int32
            repeat {
                value = Darwin.lstat(path, &info)
            } while value != 0 && errno == EINTR
            if value != 0 { failure = errno }
            return value
        }
        guard result == 0 else {
            throw IOError.system(
                operation: "inspect move volume",
                path: url.path,
                code: failure
            )
        }
        guard info.st_mode & mode_t(S_IFMT) == expectedType else {
            throw IOError.system(
                operation: "verify move entry type",
                path: url.path,
                code: EFTYPE
            )
        }
        return info.st_dev
    }

    private static func openLockFile(_ url: URL) throws -> Int32 {
        try openDescriptor(
            url,
            flags: O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
            mode: 0o600,
            operation: "open persistence lock"
        )
    }

    private static func openDescriptor(
        _ url: URL,
        flags: Int32,
        mode: mode_t = 0,
        operation: String
    ) throws -> Int32 {
        var failure: Int32 = 0
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                failure = EINVAL
                return Int32(-1)
            }
            var value: Int32
            repeat {
                value = Darwin.open(path, flags, mode)
            } while value < 0 && errno == EINTR
            if value < 0 { failure = errno }
            return value
        }
        guard descriptor >= 0 else {
            throw IOError.system(
                operation: operation,
                path: url.path,
                code: failure
            )
        }
        return descriptor
    }

    @discardableResult
    private static func requireDescriptorType(
        _ descriptor: Int32,
        type: mode_t,
        path: String,
        operation: String
    ) throws -> Darwin.stat {
        var info = Darwin.stat()
        var result: Int32
        repeat {
            result = Darwin.fstat(descriptor, &info)
        } while result != 0 && errno == EINTR
        guard result == 0 else {
            throw IOError.system(
                operation: operation,
                path: path,
                code: errno
            )
        }
        guard info.st_mode & mode_t(S_IFMT) == type else {
            throw IOError.system(
                operation: operation,
                path: path,
                code: EFTYPE
            )
        }
        return info
    }

    private static func writeAll(
        _ data: Data,
        descriptor: Int32,
        path: String
    ) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(
                    descriptor,
                    base.advanced(by: written),
                    rawBuffer.count - written
                )
                if result > 0 {
                    written += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    let code = result == 0 ? EIO : errno
                    throw IOError.system(
                        operation: "write",
                        path: path,
                        code: code
                    )
                }
            }
        }
    }

#if LOUPPE_TEST_SEAMS
    /// Test-only flush log. Tests install it around one synchronous worker
    /// call to prove flush order and count; production builds omit it.
    struct SyncEventForTesting: Equatable, Sendable {
        let path: String
        let isDirectory: Bool
        let kind: Kind

        enum Kind { case plain, barrier, full, refused }
    }

    private static let syncObserverLock = NSLock()
    nonisolated(unsafe) private static var syncObserver: (@Sendable (SyncEventForTesting) -> Void)?

    nonisolated(unsafe) private static var sharedSyncError: Int32 = 0

    nonisolated(unsafe) private static var internalDrive: Bool?

    /// `sharedSyncError` fails the full flush that would cover two items.
    /// `onInternalDrive` answers `isInternalDrive`, whatever machine tests run on.
    static func observingSyncsForTesting<T>(
        _ observer: @escaping @Sendable (SyncEventForTesting) -> Void,
        sharedSyncError: Int32 = 0,
        onInternalDrive: Bool = true,
        perform body: () throws -> T
    ) rethrows -> T {
        syncObserverLock.withLock { syncObserver = observer; self.sharedSyncError = sharedSyncError; internalDrive = onInternalDrive }
        defer { syncObserverLock.withLock { syncObserver = nil; self.sharedSyncError = 0; internalDrive = nil } }
        return try body()
    }

    nonisolated(unsafe) private static var foundationRenameHook: (() -> Void)?

    /// Runs `hook` inside the path-based ExFAT rename window: after the bound
    /// parents were rechecked and immediately before Foundation's move.
    static func interceptingFoundationRenameForTesting<T>(
        _ hook: @escaping () -> Void,
        perform body: () throws -> T
    ) rethrows -> T {
        syncObserverLock.withLock { foundationRenameHook = hook }
        defer { syncObserverLock.withLock { foundationRenameHook = nil } }
        return try body()
    }

    fileprivate static func foundationRenameWillStartForTesting() {
        syncObserverLock.withLock { foundationRenameHook }?()
    }

    private static func recordSyncForTesting(_ descriptor: Int32, _ kind: SyncEventForTesting.Kind) {
        guard let observer = syncObserverLock.withLock({ syncObserver }) else { return }
        var status = Darwin.stat()
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(descriptor, &status) == 0,
              fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        observer(SyncEventForTesting(
            path: path,
            isDirectory: status.st_mode & S_IFMT == S_IFDIR,
            kind: kind
        ))
    }
#endif

    /// Makes two items durable with one full flush of the drive. The barrier
    /// writes `first` out and keeps it ahead of everything later; the full flush
    /// of `second` then drains the whole drive, so it covers both (`fcntl(2)`).
    /// Only APFS is trusted: ExFAT answers "done" to both calls, yet the system
    /// documents neither for it. After `false`, flush each item on its own.
    private static func syncTogether(_ first: Int32, then second: Int32, path: String) throws -> Bool {
        try onSameAPFSVolume(first, second) && issue(F_BARRIERFSYNC, first, path: path)
            && issue(F_FULLFSYNC, second, path: path)
    }

    private static func onSameAPFSVolume(_ first: Int32, _ second: Int32) -> Bool {
        var a = statfs(), b = statfs()
        guard fstatfs(first, &a) == 0, fstatfs(second, &b) == 0 else { return false }
        return a.f_fsid.val == b.f_fsid.val
            && withUnsafeBytes(of: a.f_fstypename) { $0.starts(with: "apfs\0".utf8) }
    }

    /// The file system doesn't implement the call. Any other error is real.
    private static let unsupportedSyncCodes = [EINVAL, ENOTSUP, ENOTTY]

    /// False only where the call isn't supported.
    private static func issue(_ command: Int32, _ descriptor: Int32, path: String) throws -> Bool {
        var code: Int32 = 0
#if LOUPPE_TEST_SEAMS
        if command == F_FULLFSYNC { code = syncObserverLock.withLock { sharedSyncError } }
        recordSyncForTesting(descriptor, code != 0 ? .refused : command == F_FULLFSYNC ? .full : .barrier)
#endif
        if code == 0 {
            repeat { code = Darwin.fcntl(descriptor, command) == 0 ? 0 : errno } while code == EINTR
        }
        guard code != 0 else { return true }
        guard unsupportedSyncCodes.contains(code) else {
            throw IOError.system(operation: "full sync", path: path, code: code)
        }
        return false
    }

    private static func syncDescriptor(
        _ descriptor: Int32,
        path: String,
        fullSync: Bool
    ) throws {
#if LOUPPE_TEST_SEAMS
        recordSyncForTesting(descriptor, fullSync ? .full : .plain)
#endif
        if fullSync {
            var result: Int32
            repeat {
                result = Darwin.fcntl(descriptor, F_FULLFSYNC)
            } while result != 0 && errno == EINTR
            if result == 0 { return }
            let code = errno
            // Some filesystems and directory descriptors do not implement
            // F_FULLFSYNC. `fsync` is still the strongest available contract.
            if !unsupportedSyncCodes.contains(code) {
                throw IOError.system(
                    operation: "full sync",
                    path: path,
                    code: code
                )
            }
        }
        while Darwin.fsync(descriptor) != 0 {
            if errno == EINTR { continue }
            throw IOError.system(
                operation: "sync",
                path: path,
                code: errno
            )
        }
    }

    private static func replaceByRename(from source: URL, to destination: URL) throws {
        var failure: Int32 = 0
        let result: Int32 = source.withUnsafeFileSystemRepresentation {
            sourcePath in
            destination.withUnsafeFileSystemRepresentation {
                destinationPath in
                guard let sourcePath, let destinationPath else {
                    failure = EINVAL
                    return Int32(-1)
                }
                var status: Int32
                repeat {
                    status = Darwin.rename(sourcePath, destinationPath)
                } while status != 0 && errno == EINTR
                if status != 0 { failure = errno }
                return status
            }
        }
        guard result == 0 else {
            throw IOError.system(
                operation: "atomic replace",
                path: destination.path,
                code: failure
            )
        }
    }
}
