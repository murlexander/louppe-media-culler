import Darwin
import Foundation

// Darwin exposes both `struct flock` and `flock(2)` under the same C name;
// Swift imports the struct but cannot spell the function unambiguously.
@_silgen_name("flock")
private func louppeFlock(_ descriptor: Int32, _ operation: Int32) -> Int32

extension POSIXError {
    /// What the last failed system call left in `errno`.
    static var last: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

/// Foundation's `.atomic` option protects readers from partial JSON, but not
/// from a power loss: that takes file sync, rename, directory sync, in order.
enum DurableFileIO {
    /// Some removable filesystems reject fsync on directory descriptors. Only
    /// Source Organization may accept that, after identifying the filesystem
    /// and warning the photographer.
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
    /// uses the same lock-file path. A process that exits releases the lock.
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

        beforeLock()
        // A wedged second Louppe process must not freeze saving or Quit: after
        // a short wait the caller gets a retryable save failure.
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

        // Validate after the slow write and flush, so an external edit can only
        // slip in between this check and the rename.
        try validateBeforeReplace()
        try replaceByRename(from: temporary, to: destination)
        shouldRemoveTemporary = false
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
        guard let info = fileSystemInfo(at: url),
              withUnsafeBytes(of: info.f_fstypename, { $0.starts(with: "apfs\0".utf8) }) else { return nil }
        return withUnsafeBytes(of: info.f_fsid) { $0.loadUnaligned(as: UInt64.self) }
    }

    static func fileSystemInfo(at url: URL) -> Darwin.statfs? {
        var info = Darwin.statfs()
        let result = url.withUnsafeFileSystemRepresentation { $0.map { statfs($0, &info) } ?? -1 }
        return result == 0 ? info : nil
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

    /// Writes, without a flush, a disposable file that proves how the volume
    /// Writes, without a flush, a disposable file that proves how the volume
    /// renames before any photo is touched.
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

    static func syncFile(at url: URL) throws {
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
            fullSync: true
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

    /// Persists both directory-entry changes of a rename. Call it right after
    /// the rename and before checkpointing the new journal state.
    @discardableResult
    static func syncRenameDirectories(
        from source: URL,
        to destination: URL,
        policy: DirectorySyncPolicy = .required
    ) throws -> Bool {
        let sourceParent = source.deletingLastPathComponent()
        let destinationParent = destination.deletingLastPathComponent()
        if destinationParent.path(percentEncoded: true)
            == sourceParent.path(percentEncoded: true) {
            return try syncDirectory(
                destinationParent,
                fullSync: true,
                policy: policy
            )
        } else {
            // Make the new name durable before the old name's removal. If
            // sudden power loss lands between these flushes, two names are a
            // recoverable ambiguity; zero names could lose the only path to an
            // original photograph.
            let destinationSynced = try syncDirectory(
                destinationParent,
                fullSync: true,
                policy: policy
            )
            let sourceSynced = try syncDirectory(
                sourceParent,
                fullSync: true,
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
    /// files stay intact. Directory syncing stays separate so callers can record
    /// that the rename happened even if a later flush fails.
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
        let info = try requiredStatus(of: url, operation: "unlink regular file")
        var failure: Int32 = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) ? 0 : EFTYPE
        if failure == 0 {
            failure = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return EINVAL }
                while Darwin.unlink(path) != 0 {
                    if errno != EINTR { return errno }
                }
                return 0
            }
        }
        guard failure == 0 else {
            throw IOError.system(
                operation: "unlink regular file",
                path: url.path,
                code: failure
            )
        }
    }

    /// The entry itself, never what a symlink leads to. Nil only when nothing is
    /// there; any other error means the path could not be inspected.
    static func status(of url: URL) throws -> Darwin.stat? {
        do {
            return try requiredStatus(of: url, operation: "inspect")
        } catch IOError.system(_, _, ENOENT), IOError.system(_, _, ENOTDIR) {
            return nil
        }
    }

    static func requiredStatus(of url: URL, operation: String) throws -> Darwin.stat {
        var info = Darwin.stat()
        let failure: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            while Darwin.lstat(path, &info) != 0 {
                if errno != EINTR { return errno }
            }
            return 0
        }
        guard failure == 0 else {
            throw IOError.system(operation: operation, path: url.path, code: failure)
        }
        return info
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
        let info = try requiredStatus(of: url, operation: "inspect move volume")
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

    static func openDescriptor(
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

    static func writeAll(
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
    /// Flush log that tests install around one synchronous worker call.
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

    static func foundationRenameWillStartForTesting() {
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
    static func syncTogether(_ first: Int32, then second: Int32, path: String) throws -> Bool {
        try onSameAPFSVolume(first, second) && issue(F_BARRIERFSYNC, first, path: path)
            && issue(F_FULLFSYNC, second, path: path)
    }

    static func onSameAPFSVolume(_ first: Int32, _ second: Int32) -> Bool {
        var a = statfs(), b = statfs()
        guard fstatfs(first, &a) == 0, fstatfs(second, &b) == 0 else { return false }
        return a.f_fsid.val == b.f_fsid.val
            && withUnsafeBytes(of: a.f_fstypename) { $0.starts(with: "apfs\0".utf8) }
    }

    /// The file system doesn't implement the call. Any other error is real.
    private static let unsupportedSyncCodes = [EINVAL, ENOTSUP, ENOTTY]

    /// False only where the call isn't supported.
    static func issue(_ command: Int32, _ descriptor: Int32, path: String) throws -> Bool {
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

    static func syncDescriptor(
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
            // Without F_FULLFSYNC, `fsync` is the strongest contract there is.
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
