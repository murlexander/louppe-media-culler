import CryptoKit
import Darwin
import Foundation

extension FileOperationJournal {
    struct FileIdentity: Codable, Equatable, Sendable {
        struct Timestamp: Codable, Equatable, Sendable {
            let seconds: Int64
            let nanoseconds: Int64

            /// While iCloud Drive uploads a new folder it can write the creation
            /// date back through a floating-point date, up to a few hundred
            /// nanoseconds off. Volume and inode carry a folder's identity; the
            /// date only rules out a reused inode, so 1 µs of tolerance is enough.
            func isSameFolderCreationDate(as other: Self) -> Bool {
                let difference = seconds - other.seconds
                guard (-1...1).contains(difference) else { return false }
                return abs(difference * 1_000_000_000 + nanoseconds - other.nanoseconds)
                    <= Self.folderCreationDateTolerance
            }

            static let folderCreationDateTolerance: Int64 = 1_000
        }

        let volumeRootPath: String
        /// Stable volume UUID when the filesystem exposes one. Older journals
        /// omit it and continue to use the mount-root path conservatively.
        let volumeUUIDString: String?
        let systemNumber: UInt64
        let fileNumber: UInt64
        /// Optional for compatibility with journals written before these
        /// content/change guards were added.
        let logicalSize: Int64?
        let modificationTime: Timestamp?
        let statusChangeTime: Timestamp?
        let birthTime: Timestamp?
    }

    /// Returns the identity the file has now.
    @discardableResult
    static func requireIdentity(
        _ expected: FileIdentity,
        at url: URL,
        includeStatusChange: Bool = false
    ) throws -> FileIdentity {
        let actual = try captureIdentity(at: url)
        guard identitiesMatch(
            expected: expected,
            actual: actual,
            includeStatusChange: includeStatusChange
        ) else {
            throw RecoveryError.unverifiedOwnedFile(url)
        }
        return actual
    }

    static func identitiesMatch(
        expected: FileIdentity,
        actual: FileIdentity,
        includeStatusChange: Bool
    ) -> Bool {
        let volumeMatches: Bool
        if let expectedUUID = expected.volumeUUIDString {
            volumeMatches = actual.volumeUUIDString == expectedUUID
        } else {
            volumeMatches = actual.volumeRootPath == expected.volumeRootPath
                && actual.systemNumber == expected.systemNumber
        }
        return volumeMatches
            && actual.fileNumber == expected.fileNumber
            && (expected.logicalSize.map { actual.logicalSize == $0 } ?? true)
            && (
                expected.modificationTime.map {
                    actual.modificationTime == $0
                } ?? true
            )
            && (expected.birthTime.map { actual.birthTime == $0 } ?? true)
            && (
                !includeStatusChange
                    || (
                        expected.statusChangeTime.map {
                            actual.statusChangeTime == $0
                        } ?? true
                    )
            )
    }

    /// Captures the same physical-file identity used by operation plans.
    /// FolderScanner supplies already-prefetched volume facts to avoid a
    /// mounted-volume lookup for every media file.
    static func captureIdentity(
        at url: URL,
        volumeRoot: URL? = nil,
        volumeUUIDString: String? = nil
    ) throws -> FileIdentity {
        guard let info = try? DurableFileIO.status(of: url) else {
            throw JournalError.missingFileIdentity(url)
        }
        // The scanner already knows both facts.
        let resourceValues: URLResourceValues?
        if volumeRoot != nil, volumeUUIDString != nil {
            resourceValues = nil
        } else {
            resourceValues = try? url.resourceValues(forKeys: [
                .volumeURLKey,
                .volumeUUIDStringKey,
            ])
        }
        // The mounted-volume scan needs a FileManager only as a last resort.
        guard let volume = volumeRoot
                ?? resourceValues?.volume
                ?? Self.volumeRoot(containing: url, fileManager: FileManager()) else {
            throw JournalError.missingFileIdentity(url)
        }
        return identity(
            from: info,
            volumeRootPath: volume.standardizedFileURL.path,
            volumeUUIDString: volumeUUIDString ?? resourceValues?.volumeUUIDString
        )
    }

    /// Opening-barrier variant: one `lstat`, with the volume taken from a
    /// per-pass lookup memoized by device number. Produces the same identity
    /// as `captureIdentity(at:)`; a failed lookup falls back to it.
    static func captureIdentity(at url: URL, volumes: VolumeLookup) throws -> FileIdentity {
        guard let info = try? DurableFileIO.status(of: url) else {
            throw JournalError.missingFileIdentity(url)
        }
        guard let volume = volumes.volume(device: info.st_dev, containing: url) else {
            return try captureIdentity(at: url)
        }
        return identity(from: info, volumeRootPath: volume.rootPath, volumeUUIDString: volume.uuid)
    }

    /// Builds an identity from an `lstat` the caller already made. The volume
    /// facts must describe that `stat`'s device.
    static func identity(
        from info: Darwin.stat,
        volumeRootPath: String,
        volumeUUIDString: String?
    ) -> FileIdentity {
        return FileIdentity(
            volumeRootPath: volumeRootPath,
            volumeUUIDString: volumeUUIDString,
            systemNumber: UInt64(info.st_dev),
            fileNumber: UInt64(info.st_ino),
            logicalSize: info.st_size,
            modificationTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_mtimespec.tv_sec),
                nanoseconds: Int64(info.st_mtimespec.tv_nsec)
            ),
            statusChangeTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_ctimespec.tv_sec),
                nanoseconds: Int64(info.st_ctimespec.tv_nsec)
            ),
            birthTime: FileIdentity.Timestamp(
                seconds: Int64(info.st_birthtimespec.tv_sec),
                nanoseconds: Int64(info.st_birthtimespec.tv_nsec)
            )
        )
    }

    /// Volume facts for one identity pass, looked up once per device number.
    /// Create a new lookup for every pass: a device number can be reused by
    /// another volume after a remount, and only a fresh lookup sees that.
    final class VolumeLookup: @unchecked Sendable {
        struct Volume: Equatable, Sendable {
            /// `volumeURL.standardizedFileURL.path`, as `captureIdentity` stores it.
            let rootPath: String
            let uuid: String?
        }

        /// Returns the volume URL and UUID containing a URL, or nil if unknown.
        typealias Resolver = @Sendable (URL) -> (root: URL, uuid: String?)?

        private let lock = NSLock()
        private var volumes: [UInt64: Volume] = [:]
        private let resolver: Resolver

        init(resolver: Resolver? = nil) {
            self.resolver = resolver ?? Self.resolveFresh
        }

        func volume(device: dev_t, containing url: URL) -> Volume? {
            let key = UInt64(device)
            lock.lock()
            defer { lock.unlock() }
            if let known = volumes[key] { return known }
            // Resolving under the lock keeps it to one lookup per device.
            guard let resolved = resolver(url) else { return nil }
            let volume = Volume(rootPath: resolved.root.standardizedFileURL.path, uuid: resolved.uuid)
            volumes[key] = volume
            return volume
        }

        /// A new URL object, so no resource value cached on `url` is reused.
        private static func resolveFresh(_ url: URL) -> (root: URL, uuid: String?)? {
            let fresh: URL? = url.withUnsafeFileSystemRepresentation { path in
                path.map { NSURL(fileURLWithFileSystemRepresentation: $0, isDirectory: url.hasDirectoryPath,
                                 relativeTo: nil) as URL }
            }
            guard let values = try? fresh?.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey]),
                  let root = values.volume else { return nil }
            return (root, values.volumeUUIDString)
        }
    }

    static func requireRegularEntry(at url: URL) throws {
        guard let info = try? DurableFileIO.status(of: url),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw JournalError.missingFileIdentity(url)
        }
    }

    static func linkCount(at url: URL) throws -> UInt64 {
        UInt64(try DurableFileIO.requiredStatus(of: url, operation: "read link count").st_nlink)
    }

    private static func volumeRoot(
        containing url: URL,
        fileManager: FileManager
    ) -> URL? {
        let filePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: []
        )?
        .map { $0.resolvingSymlinksInPath().standardizedFileURL }
        .filter {
            let root = $0.path
            return filePath == root
                || filePath.hasPrefix(root == "/" ? "/" : root + "/")
        }
        .max(by: { $0.path.count < $1.path.count })
    }

    /// Byte comparison that opens the exact URL representations instead of
    /// routing through `String` paths, which can normalize to a sibling.
    static func contentsEqual(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhs = try? CameraFolder.readable(lhs).url, let left = openExactRegularFileForReading(lhs) else {
            return false
        }
        defer { Darwin.close(left.descriptor) }
        guard let right = openExactRegularFileForReading(rhs) else {
            return false
        }
        defer { Darwin.close(right.descriptor) }
        guard left.info.st_size == right.info.st_size else { return false }
        if left.info.st_dev == right.info.st_dev,
           left.info.st_ino == right.info.st_ino {
            return true
        }

        var leftBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        var rightBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let leftCount = readRetryingInterrupts(
                descriptor: left.descriptor,
                into: &leftBuffer
            )
            let rightCount = readRetryingInterrupts(
                descriptor: right.descriptor,
                into: &rightBuffer
            )
            guard leftCount >= 0, leftCount == rightCount else { return false }
            if leftCount == 0 { return true }
            guard leftBuffer[..<leftCount] == rightBuffer[..<rightCount] else {
                return false
            }
        }
    }

    private static func openExactRegularFileForReading(
        _ url: URL
    ) -> (descriptor: Int32, info: Darwin.stat)? {
        var descriptor: Int32 = -1
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return }
            repeat {
                descriptor = Darwin.open(
                    pointer,
                    O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
                )
            } while descriptor < 0 && errno == EINTR
        }
        guard descriptor >= 0 else { return nil }
        var info = Darwin.stat()
        var status: Int32
        repeat {
            status = Darwin.fstat(descriptor, &info)
        } while status != 0 && errno == EINTR
        guard status == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            Darwin.close(descriptor)
            return nil
        }
        return (descriptor, info)
    }

    private static func readRetryingInterrupts(
        descriptor: Int32,
        into buffer: inout [UInt8]
    ) -> Int {
        var count: Int
        repeat {
            count = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(
                    descriptor,
                    rawBuffer.baseAddress,
                    rawBuffer.count
                )
            }
        } while count < 0 && errno == EINTR
        return count
    }

    static func contentDigest(at url: URL) throws -> Data {
        Data(SHA256.hash(data: try DurableFileIO.readRegularFile(
            at: url,
            maximumBytes: maximumXMPPacketBytes
        )))
    }

    private static let maximumXMPPacketBytes = 64 * 1024 * 1024

    private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// A copy of a locked photo is locked as well, as in Finder, and nothing can
    /// rename or remove a locked file. Copy and recovery take the lock off (0)
    /// while they handle the file and put it back last. Only the exact file in
    /// `identity` is changed. Returns the lock it had.
    @discardableResult
    static func setLock(_ lock: UInt32, onCopy url: URL, identity: FileIdentity) throws -> UInt32 {
        let named = try DurableFileIO.requiredStatus(of: url, operation: "inspect copy")
        guard named.st_flags & lockFlags != lock else { return lock }
        let descriptor = url.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw POSIXError.last }
        defer { Darwin.close(descriptor) }
        try requireIdentity(identity, at: url)
        var opened = Darwin.stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == named.st_dev, opened.st_ino == named.st_ino,
              UInt64(opened.st_ino) == identity.fileNumber else { throw POSIXError(.ESTALE) }
        guard fchflags(descriptor, opened.st_flags & ~lockFlags | lock) == 0 else {
            throw POSIXError.last
        }
        return opened.st_flags & lockFlags
    }
}
