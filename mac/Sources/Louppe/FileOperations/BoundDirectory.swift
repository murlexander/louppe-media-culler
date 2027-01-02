import Darwin
import Foundation

extension DurableFileIO {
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
            guard let status = try? DurableFileIO.status(of: url), matches(status) else {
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
                throw POSIXError.last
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
            throw POSIXError.last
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
            throw POSIXError.last
        }
    }

    /// Keeps writes attached to the selected directory even if another process
    /// replaces a path component after our check. No polling or global lock.
    final class BoundDirectory: @unchecked Sendable {
        let binding: DirectoryBinding
        let descriptor: Int32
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
                        throw POSIXError.last
                    }
                    if created == 0 { try sync(policy: syncPolicy) }
                    result = openChild()
                }
                guard result >= 0 else {
                    throw POSIXError.last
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
            guard let relative = XMPExactFileSystemPath.relativeBytes(of: target.bytes, under: root.bytes) else {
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
                    throw POSIXError.last
                }
                return try BoundDirectory(binding: alias, descriptor: duplicate,
                    ancestors: pathBindings).openDescendantDirectory(at: url)
            }
            var current = self
            for component in relative.split(separator: UInt8(ascii: "/")) {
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
            guard fd >= 0 else { throw POSIXError.last }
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
                    throw POSIXError.last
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
            guard fd >= 0 else { throw POSIXError.last }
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
                guard futimens(targetFD, [time, time]) == 0 else { throw POSIXError.last }
            }
            guard fchmod(targetFD, 0o644) == 0 else { throw POSIXError.last }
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
            guard result == 0 else { throw POSIXError.last }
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
            guard result == 0 else { throw POSIXError.last }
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
                    throw POSIXError.last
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
}
