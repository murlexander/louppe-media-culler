import Darwin
import Foundation

extension SessionPersistence {
    struct SourceFolderIdentity: Hashable, Sendable {
        let volumeRootPath: String
        let volumeUUIDString: String?
        let systemNumber: UInt64
        let fileNumber: UInt64
        let birthTime: FileOperationJournal.FileIdentity.Timestamp
        /// Every path component as it was when this access began. It only tells
        /// an absent path from a replaced one; equality doesn't use it.
        private let pathEntries: [PathEntry]

        private struct PathEntry: Hashable, Sendable {
            let pathBytes: Data
            let systemNumber: UInt64
            let fileNumber: UInt64
            let fileType: UInt32
        }

        enum PathState {
            case matching
            case unavailable
            case changed
        }

        static func capture(at folder: URL) throws -> Self {
            // Inspect the scanner's exact URL. `.path`, standardization and
            // symlink resolution can lead from an NFC spelling to its NFD
            // sibling on a normalization-sensitive volume.
            let values = try folder.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            guard values.isDirectory == true,
                  values.isSymbolicLink != true else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let identity = try FileOperationJournal.captureIdentity(at: folder)
            guard let birthTime = identity.birthTime else {
                throw CocoaError(.fileReadUnknown)
            }
            return Self(
                volumeRootPath: identity.volumeRootPath,
                volumeUUIDString: identity.volumeUUIDString,
                systemNumber: identity.systemNumber,
                fileNumber: identity.fileNumber,
                birthTime: birthTime,
                pathEntries: try capturePathEntries(for: folder)
            )
        }

        private static func fileSystemPathBytes(
            for folder: URL
        ) throws -> Data {
            try folder.withUnsafeFileSystemRepresentation { pointer in
                guard let pointer else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                return Data(bytes: pointer, count: strlen(pointer))
            }
        }

        private static func capturePathEntries(
            for folder: URL
        ) throws -> [PathEntry] {
            let path = try fileSystemPathBytes(for: folder)
            let bytes = [UInt8](path)
            guard bytes.first == UInt8(ascii: "/"),
                  bytes.count > 1 else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            var prefixes = [Data([UInt8(ascii: "/")])]
            for index in 1..<bytes.count where bytes[index] == UInt8(ascii: "/") {
                prefixes.append(Data(bytes[..<index]))
            }
            prefixes.append(path)
            return try prefixes.map { prefix in
                let (status, _) = lstatPath(prefix)
                guard let status else {
                    throw CocoaError(.fileReadUnknown)
                }
                return PathEntry(
                    pathBytes: prefix,
                    systemNumber: UInt64(status.st_dev),
                    fileNumber: UInt64(status.st_ino),
                    fileType: UInt32(status.st_mode & mode_t(S_IFMT))
                )
            }
        }

        private static func lstatPath(
            _ path: Data
        ) -> (Darwin.stat?, Int32) {
            var terminated = [UInt8](path)
            terminated.append(0)
            var info = Darwin.stat()
            var failure: Int32 = 0
            let result = terminated.withUnsafeMutableBufferPointer { buffer in
                buffer.baseAddress!.withMemoryRebound(
                    to: CChar.self,
                    capacity: buffer.count
                ) { pointer in
                    var status: Int32
                    repeat {
                        status = Darwin.lstat(pointer, &info)
                    } while status != 0 && errno == EINTR
                    if status != 0 { failure = errno }
                    return status
                }
            }
            return result == 0 ? (info, 0) : (nil, failure)
        }

        func pathState(
            at folder: URL,
            allowSourceVolumeDeviceRemapping: Bool
        ) -> PathState {
            guard let requestedPath = try? Self.fileSystemPathBytes(
                for: folder
            ), requestedPath == pathEntries.last?.pathBytes else {
                return .changed
            }
            for expected in pathEntries {
                let (current, failure) = Self.lstatPath(expected.pathBytes)
                guard let current else {
                    switch failure {
                    case ENOENT, ENODEV, ENXIO, ESTALE:
                        return .unavailable
                    default:
                        return .changed
                    }
                }
                // A removable volume can get a new st_dev number on remount. If
                // it has a UUID, `sourceFolderState` checks that, so allow it
                // here. Folders outside that volume keep the strict check.
                let sourceVolumeCanRemount =
                    allowSourceVolumeDeviceRemapping
                    && volumeUUIDString != nil
                    && expected.systemNumber == systemNumber
                guard (sourceVolumeCanRemount
                        || UInt64(current.st_dev) == expected.systemNumber),
                      UInt64(current.st_ino) == expected.fileNumber,
                      UInt32(current.st_mode & mode_t(S_IFMT))
                        == expected.fileType else {
                    return .changed
                }
            }
            return .matching
        }

        func matches(folder: URL) -> Bool {
            guard let current = try? Self.capture(at: folder) else { return false }
            guard self == current else { return false }
            return pathState(
                at: folder,
                allowSourceVolumeDeviceRemapping: true
            ) == .matching
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            let sameVolume: Bool
            if let uuid = lhs.volumeUUIDString {
                sameVolume = rhs.volumeUUIDString == uuid
            } else {
                sameVolume = rhs.volumeUUIDString == nil
                    && rhs.volumeRootPath == lhs.volumeRootPath
                    && rhs.systemNumber == lhs.systemNumber
            }
            return sameVolume
                && rhs.fileNumber == lhs.fileNumber
                && rhs.birthTime.isSameFolderCreationDate(as: lhs.birthTime)
        }

        func hash(into hasher: inout Hasher) {
            if let volumeUUIDString {
                hasher.combine(0)
                hasher.combine(volumeUUIDString)
            } else {
                hasher.combine(1)
                hasher.combine(volumeRootPath)
                hasher.combine(systemNumber)
            }
            // `==` tolerates iCloud's creation-date rounding, so equal values
            // may differ there; leave the date out of the hash.
            hasher.combine(fileNumber)
        }

#if LOUPPE_TEST_SEAMS
        /// Stands in for a card that got another st_dev after a remount.
        func remappingSourceSystemNumberForTesting(
            to replacement: UInt64
        ) -> Self {
            let previous = systemNumber
            let remappedEntries = pathEntries.map { entry in
                guard entry.systemNumber == previous else { return entry }
                return PathEntry(
                    pathBytes: entry.pathBytes,
                    systemNumber: replacement,
                    fileNumber: entry.fileNumber,
                    fileType: entry.fileType
                )
            }
            return Self(
                volumeRootPath: volumeRootPath,
                volumeUUIDString: volumeUUIDString,
                systemNumber: replacement,
                fileNumber: fileNumber,
                birthTime: birthTime,
                pathEntries: remappedEntries
            )
        }
#endif

        /// Holds the exact creation date, so it can differ between identities
        /// that are `==`.
        var storageKey: String {
            SessionPersistence.digest(Data("\(undatedKey)|\(birthTime.seconds)|\(birthTime.nanoseconds)".utf8))
        }

        /// The `storageKey` of every identity that is `==` to this one.
        var equalStorageKeys: [String] {
            let prefix = undatedKey, tolerance = type(of: birthTime).folderCreationDateTolerance, second: Int64 = 1_000_000_000
            return (birthTime.nanoseconds - tolerance...birthTime.nanoseconds + tolerance).map { nanoseconds in
                let carry: Int64 = nanoseconds < 0 ? -1 : nanoseconds / second
                return SessionPersistence.digest(Data(
                    "\(prefix)|\(birthTime.seconds + carry)|\(nanoseconds - carry * second)".utf8))
            }
        }

        /// One key for all identities that are `==`.
        var undatedStorageKey: String {
            SessionPersistence.digest(Data(undatedKey.utf8))
        }

        private var undatedKey: String {
            let volume = volumeUUIDString.map { "uuid:\($0)" }
                ?? "legacy:\(volumeRootPath):\(systemNumber)"
            return "\(volume)|\(fileNumber)"
        }
    }
}
