import Foundation
import CryptoKit
import Darwin

/// Disposable observations, never session/decision or file-operation authority.
/// One compact binary snapshot per folder keeps this optional cache independent
/// of source sidecars. Readers open one bounded snapshot; successful complete
/// scans replace it once.
final class ArchiveMetadataIndex: @unchecked Sendable {
    static let maximumSnapshotBytes = 32 * 1_024 * 1_024
    static let maximumEntries = 250_000
    static let maximumEntryBytes = 16 * 1_024
    /// Count ceiling for unpinned folders. Pinned folders are exempt from it.
    static let maximumFolderSnapshots = 256
    /// Byte ceiling for all snapshots; pinned folders are evicted last.
    static let maximumTotalBytes = 256 * 1_024 * 1_024
    static let maximumProtectedFolders = 512
    static let snapshotExtension = "lmi"
    static let protectedListName = "pinned-folders"
    private static let maximumProtectedListBytes = 64 * 1_024
    private static let maintenanceLock = NSLock()
    static let magic: [UInt8] = [0x4C, 0x50, 0x4D, 0x49] // "LPMI"
    static let formatVersion: UInt8 = 2
    static let fixedEntryCost = 256

    static var defaultDirectory: URL? {
        RebuildableCacheLocation.root?.appendingPathComponent(
            "com.alexandermarkin.louppe/archive-metadata-v2", isDirectory: true)
    }

    static var currentContext: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = BinarySnapshot.operatingSystemBuild ?? ProcessInfo.processInfo.operatingSystemVersionString
        return "\(MetadataExtractor.archiveSchemaVersion)|\(TimeZone.current.identifier)|\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)|\(build)"
    }

    struct Entry: Equatable, Sendable {
        let path: String
        let identity: FileOperationJournal.FileIdentity
        let metadata: Metadata
    }

    /// Explicitly excludes ratings, review timestamps, recovery and lineage.
    struct Metadata: Equatable, Sendable {
        let capture: Capture?
        let camera: String?
        let lens: String?
        let film: String?
        let aperture: Double?
        let shutter: Double?
        let iso: Double?
        let duration: Double?
        let width: Double?
        let height: Double?
        let videoCodec: String?
        let frameRate: Double?
        let videoPlayable: Bool
        let audioCodec: String?
        let audioPlayable: Bool
        let latitude: Double?
        let longitude: Double?

        init(capture: Capture?, camera: String?, lens: String?, film: String?, aperture: Double?,
             shutter: Double?, iso: Double?, duration: Double?, width: Double?, height: Double?,
             videoCodec: String?, frameRate: Double?, videoPlayable: Bool, audioCodec: String?,
             audioPlayable: Bool, latitude: Double? = nil, longitude: Double? = nil) {
            self.capture = capture
            self.camera = camera
            self.lens = lens
            self.film = film
            // As a fresh read gives them, or the recheck calls an older index's file changed.
            self.aperture = MediaNumeric.aperture(aperture)
            self.shutter = MediaNumeric.shutterSpeed(shutter)
            self.iso = iso
            self.duration = duration
            self.width = width
            self.height = height
            self.videoCodec = videoCodec
            self.frameRate = frameRate
            self.videoPlayable = videoPlayable
            self.audioCodec = audioCodec
            self.audioPlayable = audioPlayable
            self.latitude = latitude
            self.longitude = longitude
        }

        init(_ file: PhotoFile) {
            capture = file.captureDateEvidence.map(Capture.init)
            camera = file.cameraModel
            lens = file.lensModel
            film = file.filmSimulation?.rawValue
            aperture = file.aperture
            shutter = file.shutterSpeed
            iso = file.iso
            duration = file.duration
            width = file.videoDimensions.map { Double($0.width) }
            height = file.videoDimensions.map { Double($0.height) }
            videoCodec = file.videoCodec
            frameRate = file.videoFrameRate
            videoPlayable = file.videoIsPlayable
            audioCodec = file.audioCodec
            audioPlayable = file.audioIsPlayable
            latitude = file.location?.latitude
            longitude = file.location?.longitude
        }

        /// Everything that orders, groups or filters outside the map is equal.
        func differsOnlyInLocation(from other: Metadata) -> Bool {
            capture == other.capture && camera == other.camera && lens == other.lens && film == other.film
                && aperture == other.aperture && shutter == other.shutter && iso == other.iso
                && duration == other.duration && width == other.width && height == other.height
                && videoCodec == other.videoCodec && frameRate == other.frameRate
                && videoPlayable == other.videoPlayable && audioCodec == other.audioCodec
                && audioPlayable == other.audioPlayable
        }

        func applying(to file: PhotoFile) -> PhotoFile {
            photoFile(id: file.id, url: file.url, displayRelativePath: file.legacyPersistenceID,
                      captureDate: file.captureDate, captureDateEvidence: file.captureDateEvidence,
                      mediaKind: file.mediaKind, modificationDate: file.modificationDate,
                      fileSize: file.fileSize, scannedIdentity: file.scannedIdentity,
                      decision: file.metadataSnapshot)
        }

        /// Path, type, filesystem fallback dates, size, identity and all
        /// decisions always come from this opening's fresh physical record.
        func photoFile(id: String, url: URL, displayRelativePath: String,
                       captureDate: Date?, captureDateEvidence: CaptureDateEvidence?,
                       mediaKind: MediaKind, modificationDate: Date?, fileSize: Int64,
                       scannedIdentity: FileOperationJournal.FileIdentity?,
                       decision: PhotoFileMetadataSnapshot? = nil) -> PhotoFile {
            let evidence = capture?.evidence
            let refreshedEvidence = evidence?.source == .fileCreation
                ? captureDateEvidence : evidence
            let dimensions: CGSize?
            if let width, let height {
                dimensions = VideoMetadataExtractor.sanitizedDimensions(width: CGFloat(width), height: CGFloat(height))
            } else { dimensions = nil }
            return PhotoFile(
                id: id, url: url, displayRelativePath: displayRelativePath,
                captureDate: refreshedEvidence?.date ?? captureDate,
                captureDateEvidence: refreshedEvidence ?? captureDateEvidence,
                cameraModel: camera, lensModel: lens,
                filmSimulation: film.flatMap(FujiFilmSimulation.init(rawValue:)),
                aperture: MediaNumeric.aperture(aperture), shutterSpeed: MediaNumeric.shutterSpeed(shutter),
                iso: MediaNumeric.iso(iso), mediaKind: mediaKind,
                duration: MediaNumeric.duration(duration), videoDimensions: dimensions,
                videoCodec: videoCodec, videoFrameRate: MediaNumeric.frameRate(frameRate),
                videoIsPlayable: videoPlayable, audioCodec: audioCodec, audioIsPlayable: audioPlayable,
                modificationDate: modificationDate, fileSize: fileSize,
                scannedIdentity: scannedIdentity, metadataIsLoaded: true,
                rating: decision?.rating ?? .undecided, ratedAt: decision?.ratedAt,
                starRating: decision?.starRating, starsChangedAt: decision?.starsChangedAt,
                colorLabel: decision?.colorLabel, colorChangedAt: decision?.colorChangedAt,
                location: PhotoGPSCoordinate(latitude: latitude, latitudeRef: nil,
                                             longitude: longitude, longitudeRef: nil)
            )
        }
    }

    struct Capture: Equatable, Sendable {
        /// Index order is the v2 on-disk source code. Append only.
        static let sources = ["exifOriginal", "exifDigitized", "tiff", "fileCreation",
                                          "photosLibrary", "unspecified"]
        let date: Date
        let source: String
        let rawDateTime: String?
        let subsecondDigits: String?
        let utcOffset: String?

        init(date: Date, source: String, rawDateTime: String?, subsecondDigits: String?,
             utcOffset: String?) {
            self.date = date
            self.source = source
            self.rawDateTime = rawDateTime
            self.subsecondDigits = subsecondDigits
            self.utcOffset = utcOffset
        }

        init(_ evidence: CaptureDateEvidence) {
            date = evidence.date
            switch evidence.source {
            case .exifOriginal: source = "exifOriginal"
            case .exifDigitized: source = "exifDigitized"
            case .tiff: source = "tiff"
            case .fileCreation: source = "fileCreation"
            case .photosLibrary: source = "photosLibrary"
            case .unspecified: source = "unspecified"
            }
            rawDateTime = evidence.rawDateTime
            subsecondDigits = evidence.subsecondDigits
            utcOffset = evidence.utcOffset
        }

        var evidence: CaptureDateEvidence? {
            let kind: CaptureDateEvidence.Source
            switch source {
            case "exifOriginal": kind = .exifOriginal
            case "exifDigitized": kind = .exifDigitized
            case "tiff": kind = .tiff
            case "fileCreation": kind = .fileCreation
            case "photosLibrary": kind = .photosLibrary
            case "unspecified": kind = .unspecified
            default: return nil
            }
            guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
            return CaptureDateEvidence(date: date, source: kind, rawDateTime: rawDateTime,
                subsecondDigits: subsecondDigits, utcOffset: utcOffset)
        }
    }

    enum MissReason: String, Sendable, Hashable {
        /// `noLocations`: written before locations were read (2). `priorSchema`:
        /// while a date with an offset was moved to the Mac's zone (3), or before
        /// the camera's facts of movies were read (4). The rest is still right, so
        /// it is reused and re-read after Ready like osBuild.
        case hit, none, schema, zone, osBuild, noLocations, priorSchema, identity

        var needsRecheck: Bool { [.osBuild, .noLocations, .priorSchema].contains(self) }
    }

    private(set) var snapshotReason: MissReason = .none
    /// The snapshot is usable now, but its headers are read once more after
    /// Ready: another OS build, or an earlier schema.
    private(set) var needsOSBuildRecheck = false

    static func contextDifference(_ saved: String, _ current: String) -> MissReason {
        if saved == current { return .hit }
        let old = saved.components(separatedBy: "|")
        let new = current.components(separatedBy: "|")
        let isPriorSchema = ["2", "3", "4"].contains(old.first) && new.first == "5"
        guard old.first == new.first || isPriorSchema else { return .schema }
        guard old.count >= 2, new.count >= 2, old[1] == new[1] else { return .zone }
        // Only the stable four-field context is eligible; other layouts stay cold.
        guard old.count == 4, new.count == 4 else { return .schema }
        return !isPriorSchema ? .osBuild : old.first == "2" ? .noLocations : .priorSchema
    }

    let cacheURL: URL
    /// `PinnedFolderIdentity` equality, with the exact date; also the snapshot filename prefix.
    let protectionKey: String
    private let folder: URL
    private let folderPath: String
    /// Volume/folder evidence that owns the bucket; see `folderBinding(for:path:)`.
    private let folderBinding: String
    private let folderIdentity: SessionPersistence.SourceFolderIdentity
    private let context: String
    private let entries: [String: Entry]
    private let extractionLock = NSLock()
    private var failedExtractions: Set<String> = []
    private var failureTrackingOverflowed = false
    /// The snapshot file this instance read (nil: absent). A commit writes only if
    /// it is still that file, so an older producer never replaces a newer
    /// snapshot. Guarded by `maintenanceLock` after initialization.
    private var loadedRevision: SnapshotRevision?
    #if LOUPPE_TEST_SEAMS
    private(set) var maintenanceRunsForTesting = 0
    #endif

    private struct SnapshotRevision: Equatable {
        let device: Int64, inode: UInt64, size: Int64
        let modified: Int64, modifiedNanoseconds: Int
        let changed: Int64, changedNanoseconds: Int

        /// `lstat`: a symlink at the cache path is its own revision, never followed.
        init?(at url: URL) {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ $0.map { Darwin.lstat($0, &info) } ?? -1 }) == 0
            else { return nil }
            self.init(info)
        }

        init(_ info: stat) {
            device = Int64(info.st_dev); inode = UInt64(info.st_ino); size = Int64(info.st_size)
            modified = Int64(info.st_mtimespec.tv_sec); modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changed = Int64(info.st_ctimespec.tv_sec); changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    init?(folder: URL,
          folderIdentity: SessionPersistence.SourceFolderIdentity? = nil,
          cacheDirectory: URL? = nil,
          interpretationContext: String? = nil,
          allowsOSBuildReuse: Bool = false,
          isCancelled: @Sendable () -> Bool = { false }) {
        guard !isCancelled(),
              let identity = folderIdentity ?? (try? SessionPersistence.SourceFolderIdentity.capture(at: folder)),
              let directory = cacheDirectory ?? Self.defaultDirectory
        else { return nil }
        self.folder = folder
        self.folderIdentity = identity
        let folderPath = FolderScanner.fileSystemIdentityPath(for: folder)
        self.folderPath = folderPath
        let folderBinding = Self.folderBinding(volumeRootPath: identity.volumeRootPath,
            volumeUUIDString: identity.volumeUUIDString, systemNumber: identity.systemNumber,
            fileNumber: identity.fileNumber, birthTime: identity.birthTime, path: folderPath)
        self.folderBinding = folderBinding
        let digest = BinarySnapshot.hex(SHA256.hash(data: Data(folderBinding.utf8)))
        protectionKey = Self.protectionKey(volumeRootPath: identity.volumeRootPath,
            volumeUUIDString: identity.volumeUUIDString, systemNumber: identity.systemNumber,
            fileNumber: identity.fileNumber, birthTime: identity.birthTime)
        cacheURL = directory.appendingPathComponent("\(protectionKey)-\(digest).\(Self.snapshotExtension)")
        let context = interpretationContext ?? Self.currentContext
        self.context = context
        // Taken before reading: a replacement during the read only makes a
        // later commit skip conservatively.
        loadedRevision = SnapshotRevision(at: cacheURL)
        let snapshot = BinarySnapshot.read(cacheURL, limit: Self.maximumSnapshotBytes, isCancelled: isCancelled).map {
            Self.loadSnapshot($0, context: context, folderPath: folderPath, folderBinding: folderBinding,
                              allowsOSBuildReuse: allowsOSBuildReuse, isCancelled: isCancelled)
        }
        snapshotReason = snapshot?.reason ?? .none
        entries = snapshot?.entries ?? [:]
        needsOSBuildRecheck = snapshot?.entries != nil && snapshot?.reason.needsRecheck == true
    }

    func metadata(for file: PhotoFile) -> Metadata? {
        file.scannedIdentity.flatMap {
            metadata(path: FolderScanner.fileSystemIdentityPath(for: file.url), identity: $0)
        }
    }

    func metadata(path: String, identity: FileOperationJournal.FileIdentity) -> Metadata? {
        guard let entry = entries[path], Self.cachedIdentity(entry.identity, matches: identity) else { return nil }
        return entry.metadata
    }

    func missReason(for file: PhotoFile) -> MissReason {
        if metadata(for: file) != nil { return .hit }
        if snapshotReason != .hit && !needsOSBuildRecheck { return snapshotReason }
        return entries[FolderScanner.fileSystemIdentityPath(for: file.url)] == nil ? .none : .identity
    }

    /// A disposable browse projection, possibly incomplete or out of date.
    /// It never supplies inventory, decisions or identity evidence to Ready.
    func openingItems(pairingMode: RawJPEGPairingMode,
                      isCancelled: @Sendable () -> Bool) throws -> [PhotoItem] {
        try FolderScanner.cachedOpeningItems(Array(entries.values), root: folder,
            pairingMode: pairingMode, isCancelled: isCancelled)
    }

    // MARK: - Volume-stable identity

    /// Folder timestamps change when its sidecar is saved, so stable folder
    /// identity owns the bucket. macOS may remount a UUID volume with another
    /// device number or at `/Volumes/<name> 1`; the UUID, folder inode and
    /// birth time then supersede both and the path. UUID-less volumes keep
    /// the exact path, mount root and device number.
    static func folderBinding(volumeRootPath: String, volumeUUIDString: String?, systemNumber: UInt64,
                              fileNumber: UInt64, birthTime: FileOperationJournal.FileIdentity.Timestamp,
                              path: String) -> String {
        let folder = "\(fileNumber)\n\(birthTime.seconds)\n\(birthTime.nanoseconds)"
        if let volumeUUIDString {
            return "louppe-archive-folder-v2\nuuid\n\(volumeUUIDString)\n\(folder)"
        }
        // Length prefixes keep arbitrary mount-root bytes unambiguous.
        return "louppe-archive-folder-v2\ndevice\n\(systemNumber)\n\(volumeRootPath.utf8.count):\(volumeRootPath)"
            + "\n\(path.utf8.count):\(path)\n\(folder)"
    }

    /// Mirrors `FileOperationJournal.identitiesMatch` for volumes, but every
    /// recorded content guard, including ctime, must be exactly equal. A UUID
    /// replaces the transient device number and mount root.
    static func cachedIdentity(_ cached: FileOperationJournal.FileIdentity,
                               matches current: FileOperationJournal.FileIdentity) -> Bool {
        let sameVolume: Bool
        if let uuid = current.volumeUUIDString {
            sameVolume = cached.volumeUUIDString == uuid
        } else {
            sameVolume = cached.volumeUUIDString == nil
                && cached.volumeRootPath == current.volumeRootPath
                && cached.systemNumber == current.systemNumber
        }
        return sameVolume
            && cached.fileNumber == current.fileNumber
            && cached.logicalSize == current.logicalSize
            && cached.modificationTime == current.modificationTime
            && cached.statusChangeTime == current.statusChangeTime
            && cached.birthTime == current.birthTime
    }

    /// Readiness means the scan attempted the read, not that a failed decoder
    /// produced reusable evidence. Keep this state in the per-scan cache owner
    /// rather than adding cache policy to physical files or session decisions.
    func recordExtraction(for file: PhotoFile, succeeded: Bool) {
        let path = FolderScanner.fileSystemIdentityPath(for: file.url)
        extractionLock.lock()
        defer { extractionLock.unlock() }
        if succeeded {
            failedExtractions.remove(path)
        } else if failedExtractions.count < Self.maximumEntries {
            failedExtractions.insert(path)
        } else {
            // Excess failures make this optional commit unavailable; tracking
            // must not grow with an unbounded source inventory.
            failureTrackingOverflowed = true
        }
    }

    /// Optional cache errors must never alter a successful source scan. Caller
    /// invokes only after its complete validation barrier, off the main actor.
    /// Returns whether cache filesystem work was attempted (even if it failed),
    /// requiring another source identity barrier. False never replaces the
    /// caller's original final file/folder validation or cancellation checks.
    @discardableResult
    func commit(_ items: [PhotoItem], isCancelled: @Sendable () -> Bool = { false }) -> Bool {
        prepareCommit(items, isCancelled: isCancelled)?.commit(isCancelled: isCancelled) ?? false
    }

    struct PreparedCommit: Sendable {
        fileprivate let index: ArchiveMetadataIndex
        fileprivate let data: Data

        /// True includes optional I/O failure: validate source identities again.
        @discardableResult
        func commit(isCancelled: @Sendable () -> Bool = { false }) -> Bool {
            index.commit(data: data, isCancelled: isCancelled)
        }
    }

    /// Preparation belongs BEFORE the caller's final file/folder barrier and
    /// is pure by default. Only post-Ready callers may touch via `onUnchanged`.
    /// Nil means unchanged/unavailable/cancelled; it never grants publication.
    /// Keeping comparison and encoding here prevents an unvalidated O(n) gap
    /// after that barrier on warm opens that need no cache filesystem work.
    func prepareCommit(_ items: [PhotoItem], isCancelled: @Sendable () -> Bool = { false },
                       onUnchanged: () -> Void = {},
                       recheckedOSBuild: Bool = false) -> PreparedCommit? {
        guard !needsOSBuildRecheck || recheckedOSBuild else { return nil }
        guard !isCancelled() else { return nil }
        extractionLock.lock()
        let failed = failedExtractions
        let overflowed = failureTrackingOverflowed
        extractionLock.unlock()
        guard !overflowed else { return nil }
        var candidates: [Entry] = []
        candidates.reserveCapacity(min(items.count, Self.maximumEntries))
        var seen: Set<String> = []
        var unchanged = true
        scan: for item in items {
            for file in item.individualFiles {
                if isCancelled() { return nil }
                guard seen.count < Self.maximumEntries else { break scan }
                guard let identity = file.scannedIdentity else { continue }
                let path = FolderScanner.fileSystemIdentityPath(for: file.url)
                guard seen.insert(path).inserted, !failed.contains(path) else { continue }
                // Keep already-known hidden JPEGs without ever opening them.
                guard let metadata = file.metadataIsLoaded ? Metadata(file) : self.metadata(for: file) else { continue }
                let entry = Entry(path: path, identity: identity, metadata: metadata)
                if entries[path] != entry { unchanged = false }
                candidates.append(entry)
            }
        }
        guard !isCancelled() else { return nil }
        // Loaded snapshots already obey the snapshot/entry-count ceilings.
        // No encoding or maintenance for an unchanged set. Post-Ready callers
        // may refresh its use date; pre-barrier preparation remains pure.
        // A snapshot that needed a recheck is rewritten once even when unchanged.
        if unchanged && candidates.count == entries.count && !needsOSBuildRecheck {
            onUnchanged()
            return nil
        }
        guard let data = Self.encode(candidates, context: context, folderPath: folderPath,
                                     folderBinding: folderBinding, isCancelled: isCancelled) else { return nil }
        guard !isCancelled() else { return nil }
        return PreparedCommit(index: self, data: data)
    }

    private func commit(data: Data, isCancelled: @Sendable () -> Bool) -> Bool {
        guard !isCancelled() else { return false }
        Self.maintenanceLock.lock()
        defer { Self.maintenanceLock.unlock() }
        guard !isCancelled() else { return false }
        guard folderIdentity.matches(folder: folder) else { return true }
        // The identity check is I/O: a cancellation during it still writes nothing.
        guard !isCancelled() else { return false }
        // Another producer (an opening's post-Ready commit or background pin
        // preparation) replaced the snapshot after this one was read: its
        // entries may be newer, so skip. A skipped write costs only misses.
        guard SnapshotRevision(at: cacheURL) == loadedRevision else { return false }
        do {
            let directory = cacheURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // No fsync/sidecar lock: this is rebuildable data, never a durable decision.
            try data.write(to: cacheURL, options: .atomic)
            loadedRevision = SnapshotRevision(at: cacheURL)
            #if LOUPPE_TEST_SEAMS
            maintenanceRunsForTesting += 1
            #endif
            Self.maintain(directory: directory, preserving: cacheURL.lastPathComponent)
            return true
        } catch { return true } // Failed optional I/O still requires source revalidation.
    }

    /// Refresh eviction age at most daily without encoding or maintenance.
    /// A descriptor and revision check keep stale producers and symlinks inert.
    @discardableResult
    func noteUsed(isCancelled: @Sendable () -> Bool = { false }) -> Bool {
        guard !isCancelled() else { return false }
        Self.maintenanceLock.lock()
        defer { Self.maintenanceLock.unlock() }
        guard !isCancelled(), let revision = loadedRevision,
              Date().timeIntervalSince1970 - (Double(revision.modified)
                + Double(revision.modifiedNanoseconds) / 1e9) >= 24 * 60 * 60 else { return false }
        let descriptor = cacheURL.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0,
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              SnapshotRevision(status) == revision, !isCancelled() else { return false }
        var now = timeval()
        guard gettimeofday(&now, nil) == 0 else { return false }
        var times = [timeval(tv_sec: status.st_atimespec.tv_sec,
                             tv_usec: Int32(status.st_atimespec.tv_nsec / 1_000)), now]
        guard futimes(descriptor, &times) == 0, fstat(descriptor, &status) == 0 else { return false }
        loadedRevision = SnapshotRevision(status)
        return true
    }

    // MARK: - Pinned-folder protection

    /// Mirrors `PinnedFolderIdentity` equality, with the exact date: UUID volumes ignore
    /// mount point and device; UUID-less volumes require both. 128 bits of SHA-256.
    static func protectionKey(volumeRootPath: String, volumeUUIDString: String?, systemNumber: UInt64,
                              fileNumber: UInt64, birthTime: FileOperationJournal.FileIdentity.Timestamp) -> String {
        let volume = volumeUUIDString.map { "uuid\n\($0)" } ?? "device\n\(systemNumber)\n\(volumeRootPath)"
        let key = "louppe-pin-v1\n\(volume)\n\(fileNumber)\n\(birthTime.seconds)\n\(birthTime.nanoseconds)"
        return BinarySnapshot.hex(SHA256.hash(data: Data(key.utf8)).prefix(16))
    }

    private final class ProtectionRegistry: @unchecked Sendable {
        let lock = NSLock()
        var published: [String: Set<String>] = [:]
    }
    private static let protection = ProtectionRegistry()
    private static let protectionQueue = DispatchQueue(label: "louppe.archive-metadata.protection", qos: .utility)

    /// Publishes the complete pinned set. In-memory comparison only; changed
    /// sets are written asynchronously to a tiny list beside the snapshots so
    /// maintenance in a later launch honours pins before Pinned Folders loads.
    static func publishProtectedFolders(_ keys: Set<String>, in directory: URL? = defaultDirectory) {
        guard let directory else { return }
        let valid = Set(keys.filter(isProtectionKey).sorted().prefix(maximumProtectedFolders))
        let id = directory.standardizedFileURL.path
        let changed = protection.lock.withLock { () -> Bool in
            guard protection.published[id] != valid else { return false }
            protection.published[id] = valid
            return true
        }
        guard changed else { return }
        protectionQueue.async {
            // A newer publication supersedes this one and writes its own set.
            guard protection.lock.withLock({ protection.published[id] }) == valid else { return }
            let text = (["LPIN1"] + valid.sorted()).joined(separator: "\n")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: directory.appendingPathComponent(protectedListName), options: .atomic)
        }
    }

    static func protectedKeys(in directory: URL) -> Set<String> {
        let id = directory.standardizedFileURL.path
        if let published = protection.lock.withLock({ protection.published[id] }) { return published }
        guard let data = BinarySnapshot.read(directory.appendingPathComponent(protectedListName),
                                             limit: maximumProtectedListBytes) else { return [] }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first == "LPIN1" else { return [] }
        return Set(lines.dropFirst().prefix(maximumProtectedFolders).map(String.init).filter(isProtectionKey))
    }

    private static func isProtectionKey(_ key: String) -> Bool {
        key.utf8.count == 32 && key.utf8.allSatisfy(BinarySnapshot.isLowerHex)
    }

    /// `<32 hex protection>-<64 hex bucket>.lmi`; nil for every other name.
    static func snapshotProtectionKey(fileName name: String) -> String? {
        let bytes = Array(name.utf8)
        let suffix = Array(".\(snapshotExtension)".utf8)
        guard bytes.count == 32 + 1 + 64 + suffix.count, bytes[32] == 45,
              Array(bytes[(97)...]) == suffix,
              bytes[0..<32].allSatisfy(BinarySnapshot.isLowerHex), bytes[33..<97].allSatisfy(BinarySnapshot.isLowerHex) else { return nil }
        return String(decoding: bytes[0..<32], as: UTF8.self)
    }

    #if LOUPPE_TEST_SEAMS
    func storedEntriesForTesting() -> [Entry]? {
        BinarySnapshot.read(cacheURL, limit: Self.maximumSnapshotBytes)
            .flatMap { Self.decode($0, context: context, folderPath: folderPath, folderBinding: folderBinding,
                                   isCancelled: { false }) }
            .map { $0.values.sorted { $0.path < $1.path } }
    }
    #endif

    // MARK: - Maintenance

    /// Runs only after a snapshot write. Unpinned snapshots obey the count
    /// ceiling oldest-first; bytes evict unpinned first, then the oldest pins.
    private static func maintain(directory: URL, preserving current: String) {
        let protected = protectedKeys(in: directory)
        BinarySnapshot.cleanUp(directory, isOurs: { snapshotProtectionKey(fileName: $0) != nil }) { files, remove in
            // A moved or remounted UUID-less pin gets a new bucket with the same key; only its
            // newest snapshot stays protected, so stale copies age out normally.
            var newestKeys: Set<String> = [], pinned: Set<String> = []
            for file in files.reversed() {
                guard let key = snapshotProtectionKey(fileName: file.name), protected.contains(key),
                      newestKeys.insert(key).inserted else { continue }
                pinned.insert(file.name)
            }
            var unpinnedCount = files.count - pinned.count
            var bytes = files.reduce(Int64(0)) { $0 + $1.size }
            for pass in [false, true] {
                for file in files where pinned.contains(file.name) == pass && file.name != current {
                    let overCount = !pass && unpinnedCount > maximumFolderSnapshots
                    guard overCount || bytes > Int64(maximumTotalBytes) else { continue }
                    if remove(file) {
                        if !pass { unpinnedCount -= 1 }
                        bytes -= file.size
                    }
                }
            }
        }
    }
}
