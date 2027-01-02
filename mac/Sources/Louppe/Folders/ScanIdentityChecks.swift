import Darwin
import Foundation
import OSLog

/// Files and folders are still the scanned ones.
extension FolderScanner {
    /// One `lstat` of a folder, the identity `validateDirectories` compares.
    /// Nil unless the last component is a directory; ancestors are followed.
    static func directoryIdentity(at url: URL,
                                  volumes: FileOperationJournal.VolumeLookup) -> FileOperationJournal.FileIdentity? {
        var info = Darwin.stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.lstat($0, &info) } ?? -1
        }
        guard result == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return volumes.volume(device: info.st_dev, containing: url).map {
            FileOperationJournal.identity(from: info, volumeRootPath: $0.rootPath, volumeUUIDString: $0.uuid)
        } ?? (try? FileOperationJournal.captureIdentity(at: url))
    }

    /// Empty directories need identity validation too: otherwise a same-path
    /// replacement could inherit a remembered folder/viewport after opening.
    /// Directory contents and timestamps may legitimately change; only stable
    /// directory identity participates, never the optional navigation state.
    /// One `lstat` per directory; volumes come from a fresh per-pass lookup.
    static func validateDirectories(in inventory: Inventory,
                                    isCancelled: @Sendable () -> Bool = { false },
                                    volumes: FileOperationJournal.VolumeLookup? = nil) throws {
        let volumes = volumes ?? FileOperationJournal.VolumeLookup()
        let directories = inventory.directories
        do {
            try forEachInParallel(count: directories.count, minimumChunk: 64, isCancelled: isCancelled) { index in
                let directory = directories[index]
                guard let expected = directory.identity,
                      let url = directoryURL(of: directory.id, under: inventory.root) else {
                    throw IdentityMismatch(url: nil, expected: directory.identity, actual: nil)
                }
                let current = directoryIdentity(at: url, volumes: volumes)
                guard let current, ArchiveFolderIndex.sameDirectoryIdentity(expected, current) else {
                    throw IdentityMismatch(url: url, expected: expected, actual: current)
                }
            }
        } catch let mismatch as IdentityMismatch {
            mismatch.log()
            throw ScanError.filesChangedDuringScan
        }
    }

    /// Metadata decoding can take seconds for a large card. Re-stat every
    /// pathname after that work so an atomic replacement cannot combine old
    /// identity/rating state with newly substituted bytes.
    ///
    /// Up to eight workers check contiguous item ranges (inputs under 256
    /// items stay serial and in order). Cancellation is polled before every
    /// file and before an empty pass; the first mismatch wins and is the
    /// only one logged. `beforeIdentityProbeForTesting` may run concurrently.
    static func validateScannedIdentities(
        _ items: [PhotoItem],
        isCancelled: @Sendable () -> Bool = { false },
        volumes: FileOperationJournal.VolumeLookup? = nil,
        beforeIdentityProbeForTesting: ((PhotoFile) -> Void)? = nil
    ) throws {
        let volumes = volumes ?? FileOperationJournal.VolumeLookup()
        let probe = UncheckedProbe(body: beforeIdentityProbeForTesting)
        do {
            try forEachInParallel(count: items.count, minimumChunk: 256, isCancelled: isCancelled) { index in
                for file in items[index].individualFiles {
                    if isCancelled() { throw CancellationError() }
                    probe.body?(file)
                    let expected = file.scannedIdentity
                    let current = try? FileOperationJournal.captureIdentity(at: file.url, volumes: volumes)
                    guard let expected,
                          let current,
                          FileOperationJournal.identitiesMatch(
                            expected: expected,
                            actual: current,
                            includeStatusChange: true
                          ) else {
                        throw IdentityMismatch(url: file.url, expected: expected, actual: current)
                    }
                }
            }
        } catch let mismatch as IdentityMismatch {
            mismatch.log()
            throw ScanError.filesChangedDuringScan
        }
    }

    /// Test-only probe; callers accept that it may run concurrently.
    private struct UncheckedProbe: @unchecked Sendable {
        let body: ((PhotoFile) -> Void)?
    }

    /// A file or folder that isn't the scanned one any more. Log only this,
    /// never the normal pass: paths and identities stay private.
    struct IdentityMismatch: Error {
        let url: URL?
        let expected: FileOperationJournal.FileIdentity?
        let actual: FileOperationJournal.FileIdentity?

        func log() {
            FolderScanner.logger.error(
                "Media identity mismatch at \(url?.path ?? "<invalid>", privacy: .private); expected \(String(reflecting: expected), privacy: .private); actual \(String(reflecting: actual), privacy: .private)"
            )
        }
    }
}
