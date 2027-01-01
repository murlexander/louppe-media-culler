import Foundation

/// Identity of the physical bytes behind a scanned item. Item IDs survive a
/// rescan, so media work and caches use this instead: a same-path replacement
/// gets a different revision even with the same name and modification date.
struct PhotoContentRevision: Hashable, Sendable {
    let pathIdentity: String
    let modificationTimeBits: UInt64?
    let fileSize: Int64
    let mediaKind: MediaKind
    let stableFileIdentity: FileOperationJournal.FileIdentity?

    init(
        pathIdentity: String,
        modificationDate: Date?,
        fileSize: Int64,
        mediaKind: MediaKind,
        scannedIdentity: FileOperationJournal.FileIdentity?
    ) {
        self.pathIdentity = pathIdentity
        self.modificationTimeBits = modificationDate?
            .timeIntervalSince1970.bitPattern
        self.fileSize = fileSize
        self.mediaKind = mediaKind
        self.stableFileIdentity = scannedIdentity
    }

    /// An older cache file could belong to a replaced file.
    var compatibilityCacheFloorDate: Date? {
        if let identityDate = stableFileIdentity?.latestSourceTimestamp {
            return identityDate
        }
        return modificationTimeBits.map {
            Date(timeIntervalSince1970: TimeInterval(bitPattern: $0))
        }
    }

    /// Part of the hashed disk-cache key: these bytes must not change.
    var cacheIdentity: String {
        cacheIdentity(fileIdentity: stableFileIdentity?.cacheIdentity)
    }

    /// The text inside v5 disk keys. At least as specific as `cacheIdentity`, so
    /// a v5 file may be promoted to the current key.
    var v5CacheIdentity: String {
        cacheIdentity(fileIdentity: stableFileIdentity?.v5CacheIdentity)
    }

    private func cacheIdentity(fileIdentity: String?) -> String {
        [
            "path=\(Self.encode(pathIdentity))",
            "mtime=\(modificationTimeBits.map(String.init) ?? "-")",
            "size=\(fileSize)",
            "kind=\(mediaKind.rawValue)",
            "identity=\(fileIdentity ?? "-")",
        ].joined(separator: "|")
    }

    fileprivate static func encode(_ value: String?) -> String {
        guard let value else { return "-" }
        return "\(value.utf8.count):\(value)"
    }
}

/// These texts are part of thumbnail disk keys: their bytes must not change.
private extension FileOperationJournal.FileIdentity {
    var latestSourceTimestamp: Date? {
        [modificationTime, statusChangeTime, birthTime]
            .compactMap { $0.map {
                Date(timeIntervalSince1970: TimeInterval($0.seconds) + TimeInterval($0.nanoseconds) / 1_000_000_000)
            } }
            .max()
    }

    /// A remounted volume can get a new device number or mount point, so a volume
    /// UUID supersedes both. Without one, mount root and device number count.
    var cacheIdentity: String {
        let volume = volumeUUIDString.map { "volume=uuid:\(PhotoContentRevision.encode($0))" }
            ?? "volume=device:\(systemNumber):\(PhotoContentRevision.encode(volumeRootPath))"
        return "\(volume)|\(fileCacheIdentity)"
    }

    /// The older v5 text. Read only to promote an existing thumbnail; never
    /// write it.
    var v5CacheIdentity: String {
        "root=\(PhotoContentRevision.encode(volumeRootPath))|uuid=\(PhotoContentRevision.encode(volumeUUIDString))"
            + "|system=\(systemNumber)|\(fileCacheIdentity)"
    }

    private var fileCacheIdentity: String {
        func text(_ time: Timestamp?) -> String { time.map { "\($0.seconds):\($0.nanoseconds)" } ?? "-" }
        return "file=\(fileNumber)|size=\(logicalSize.map(String.init) ?? "-")"
            + "|mtime=\(text(modificationTime))|ctime=\(text(statusChangeTime))|birth=\(text(birthTime))"
    }
}
