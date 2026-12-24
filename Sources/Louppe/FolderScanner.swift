import Foundation
import Darwin
import OSLog
import UniformTypeIdentifiers

/// Recursively discovers photos in a folder and turns them into `PhotoItem`s:
/// pairs RAW+JPEG shots, reads capture dates, and sorts chronologically.
/// Pure file-system work with no UI state — safe to run on any thread.
enum FolderScanner {
    private static let logger = Logger(
        subsystem: "com.alexandermarkin.louppe",
        category: "Folder scanner"
    )

    enum ScanError: LocalizedError {
        case filesChangedDuringScan
        case fileChangedDuringMetadataLoad
        case unreadableFolder(URL, Error)

        var errorDescription: String? {
            switch self {
            case .filesChangedDuringScan:
                return L10n.text("A media file changed while Louppe was scanning. Nothing was saved; scan the folder again.")
            case .fileChangedDuringMetadataLoad:
                return L10n.text("A media file changed after scanning. Use Rescan Folder before reviewing the files separately.")
            case .unreadableFolder(let url, let error):
                // Foundation's own message names the wrong item for such paths.
                if let path = FolderScanner.displayPathIfNotUnicode(url) {
                    return L10n.text("macOS can't open \(LeftOutText.name(path)): its name isn't valid Unicode, probably because another computer named it. Rename it there and scan again. Nothing was saved.")
                }
                return L10n.text("Couldn't read \(url.path). Nothing was saved. Check folder access and rescan. \(error.localizedDescription)")
            }
        }
    }

    /// What Welcome shows when an opening fails. A file or folder that changed
    /// meanwhile asks for a new scan, since Rescan Folder needs an open folder;
    /// a folder that is gone (a pulled drive) asks to reconnect it. One stat.
    static func openingFailureMessage(_ error: Error, folder: URL) -> String {
        guard let error = error as? ScanError else { return error.localizedDescription }
        if (try? folder.checkResourceIsReachable()) != true {
            return L10n.text("The selected folder changed while Louppe was reading it. Nothing was saved; reconnect the original folder and try again.")
        }
        if case .fileChangedDuringMetadataLoad = error { return ScanError.filesChangedDuringScan.localizedDescription }
        return error.localizedDescription
    }

    /// Camera RAW formats macOS's ImageIO can decode (verified against
    /// CGImageSourceCopyTypeIdentifiers on this machine).
    static let rawExtensions: Set<String> = [
        "nef", "nrw",               // Nikon
        "raf",                      // Fujifilm
        "dng",                      // Adobe / many cameras
        "cr2", "cr3", "crw",        // Canon
        "arw", "sr2", "srf",        // Sony
        "orf",                      // Olympus
        "rw2", "raw",               // Panasonic / Leica
        "pef",                      // Pentax
        "srw",                      // Samsung
        "3fr", "fff",               // Hasselblad
        "dcr",                      // Kodak
        "mos",                      // Leaf
        "iiq",                      // Phase One
        "mrw",                      // Konica Minolta
        "erf",                      // Epson
        "rwl",                      // Leica
    ]

    /// Same-stem files a RAW pairs with, in order of preference: JPEG, then
    /// HEIF (Canon and Sony write `.hif`), then JPEG XL. Only the first tier
    /// present in a stem group may pair; while a camera's RAW + JPEG + HEIF
    /// all exist, the JPEG pairs and the HEIF stays independent. A JPEG may
    /// sit anywhere in the opened folder (cameras that write RAW and JPEG to
    /// separate cards); HEIF and JPEG XL count only in the RAW's own folder,
    /// because phones reuse camera names such as `IMG_1234.HEIC`.
    static let rawCompanionExtensionTiers: [Set<String>] = [
        ["jpg", "jpeg"],
        ["heic", "heif", "hif"],
        ["jxl"],
    ]

    /// The preference tier of a RAW companion extension (0 is JPEG), or nil.
    static func rawCompanionTier(_ ext: String) -> Int? {
        let lowered = ext.lowercased()
        return rawCompanionExtensionTiers.firstIndex { $0.contains(lowered) }
    }

    static func isRAWCompanionExtension(_ ext: String) -> Bool {
        rawCompanionTier(ext) != nil
    }

    /// The folder part of a `fileSystemIdentityPath`.
    fileprivate static func parentIdentityPath(_ identityPath: String) -> Substring {
        identityPath[..<(identityPath.lastIndex(of: "/") ?? identityPath.startIndex)]
    }

    /// Types we can actually decode and preview: RAWs above, plus the
    /// still-image formats ImageIO handles.
    static let supportedExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "tif", "tiff",
        "png", "gif", "bmp", "heic", "heif", "hif",
        "webp", "avif", "jxl", "jp2", "psd", "tga", "ico",
    ])

    /// Movie extensions commonly found on cameras, phones, drones, and web
    /// downloads. `isVideoExtension` also asks Uniform Type Identifiers, so
    /// formats added by macOS media extensions are discovered automatically.
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg", "wmv", "flv",
        "webm", "3gp", "3g2", "mts", "m2ts", "m2v", "hevc", "insv",
    ]

    /// Common sound recordings and audio exports. `isAudioExtension` also
    /// consults Uniform Type Identifiers so formats supplied by macOS media
    /// extensions appear without a Louppe update.
    static let audioExtensions: Set<String> = [
        "aac", "aif", "aiff", "alac", "amr", "caf", "flac", "m4a", "m4b",
        "mp3", "oga", "ogg", "opus", "wav", "wma",
    ]

    /// Explicit document formats; XMP remains a metadata companion, never a review item.
    static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "xml", "json", "csv", "tsv",
        "log", "yaml", "yml",
    ]

    static func isTextExtension(_ ext: String) -> Bool {
        textExtensions.contains(ext.lowercased())
    }

    /// Visual files we recognise but can't preview — RAW formats ImageIO
    /// doesn't decode. They show up in the session as a grey
    /// "file isn't supported" placeholder instead of being silently dropped.
    static let unsupportedVisualExtensions: Set<String> = [
        // RAW formats ImageIO can't decode
        "x3f", "kdc", "mef", "gpr",
    ]

    /// Everything we surface in a session — previewable or placeholder.
    static let recognizedExtensions: Set<String> = supportedExtensions
        .union(unsupportedVisualExtensions)
        .union(videoExtensions)
        .union(audioExtensions)
        .union(textExtensions)

    static func isVideoExtension(_ ext: String) -> Bool {
        isVideoExtension(lowercased: ext.lowercased())
    }

    private static func isVideoExtension(lowercased normalized: String) -> Bool {
        if videoExtensions.contains(normalized) { return true }
        // Known still-image formats never need a Uniform Type Identifier
        // lookup. Pairing and metadata construction ask this repeatedly, so
        // keep their common photo path to two in-memory Set lookups.
        if supportedExtensions.contains(normalized)
            || unsupportedVisualExtensions.contains(normalized)
            || audioExtensions.contains(normalized)
            || textExtensions.contains(normalized) {
            return false
        }
        return UTType(filenameExtension: normalized)?.conforms(to: .movie) == true
    }

    static func isAudioExtension(_ ext: String) -> Bool {
        isAudioExtension(lowercased: ext.lowercased())
    }

    private static func isAudioExtension(lowercased normalized: String) -> Bool {
        if audioExtensions.contains(normalized) { return true }
        if supportedExtensions.contains(normalized)
            || unsupportedVisualExtensions.contains(normalized)
            || videoExtensions.contains(normalized)
            || textExtensions.contains(normalized) {
            return false
        }
        guard let type = UTType(filenameExtension: normalized) else {
            return false
        }
        return type.conforms(to: .audio) && !type.conforms(to: .movie)
    }

    static func isRecognizedExtension(_ ext: String) -> Bool {
        recognizedExtensions.contains(ext.lowercased())
            || isVideoExtension(ext)
            || isAudioExtension(ext)
    }

    fileprivate struct FileFacts: Sendable {
        let size: Int64
        let creationDate: Date?
        let modificationDate: Date?
        let identity: FileOperationJournal.FileIdentity
    }

    /// Complete traversal and globally resolved pairing, before metadata I/O.
    /// The same physical pairs are reused by the opening projection and UI
    /// commands; ambiguous stems never acquire a provisional partner.
    struct Inventory: Sendable {
        let root: URL
        let items: [PhotoItem]
        let rawJPEGFileIDs: [(raw: String, jpeg: String)]
        let directories: [ArchiveFolderIndex.Directory]
        /// Included descendant folders whose listing held an exact
        /// `.louppe_session.json` name, in walk order. Only the name was seen;
        /// `NestedSessionMerge` opens and validates each one. Never the root.
        let sessionSidecarFolders: [SessionSidecarFolder]
        /// Folders and media files macOS lists under a name it can't open. The
        /// review names them; nothing here is ever saved.
        let leftOut: LeftOutItems

        init(root: URL, items: [PhotoItem], rawJPEGFileIDs: [(raw: String, jpeg: String)],
             directories: [ArchiveFolderIndex.Directory] = [],
             sessionSidecarFolders: [SessionSidecarFolder] = [], leftOut: LeftOutItems = LeftOutItems()) {
            self.root = root
            self.items = items
            self.rawJPEGFileIDs = rawJPEGFileIDs
            self.directories = directories
            self.sessionSidecarFolders = sessionSidecarFolders
            self.leftOut = leftOut
        }
        var physicalFileCount: Int {
            items.reduce(0) { $0 + $1.individualFiles.count }
        }

        func physicalPairs(in preparedItems: [PhotoItem]) -> [(raw: PhotoFile, jpeg: PhotoFile)] {
            var files: [String: PhotoFile] = [:]
            files.reserveCapacity(physicalFileCount)
            for item in preparedItems {
                for file in item.individualFiles { files[file.id] = file }
            }
            return rawJPEGFileIDs.compactMap { pair in
                guard let raw = files[pair.raw], let jpeg = files[pair.jpeg] else { return nil }
                return (raw, jpeg)
            }
        }
    }

    /// A descendant folder that listed a session sidecar during discovery.
    struct SessionSidecarFolder: Sendable {
        /// The folder's exact percent-encoded ID relative to the opened root.
        let directoryID: String
        let url: URL
        let identity: FileOperationJournal.FileIdentity
    }

    /// Thread-safe cancellation signal for a scan. `Task.isCancelled` only
    /// reflects cancellation on the task's own thread; the scan's parallel
    /// metadata workers run on GCD threads, so callers bridge task
    /// cancellation through this flag (see `SessionStore.openFolder`).
    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func set() {
            lock.lock()
            defer { lock.unlock() }
            value = true
        }
    }

    struct PairingProjection: Sendable {
        let items: [PhotoItem]
        /// Every physical file id resolves to the displayed item that owns it.
        /// This keeps the current photo and selection stable when a JPEG item
        /// is folded into its RAW partner.
        let itemIDByFileID: [String: String]
        /// Number of hidden partner files whose metadata had to be opened.
        /// Exposed for deterministic regression checks and progress decisions.
        let enrichedFileCount: Int
    }

    /// Filename-stem equality used only for RAW+JPEG pairing.
    ///
    /// A case-insensitive volume may equate `SHOT` and `shot`, but it does not
    /// equate genuinely different accented names such as `cafe` and `café`.
    /// Unknown volume capabilities deliberately use case-sensitive matching:
    /// failing to form a real pair is safer than grouping unrelated originals.
    struct PairingFilenamePolicy: Equatable, Sendable {
        let caseSensitiveNames: Bool

        fileprivate struct Key: Hashable, Comparable {
            /// Conservative stem equality across the whole opened folder:
            /// exact bytes on case-sensitive or unknown volumes, ASCII case
            /// folding only when the volume explicitly reports
            /// case-insensitive names. A group is paired only when it contains
            /// exactly one RAW and one JPEG, so repeated camera filenames in
            /// different subfolders remain safely independent.
            let stemBytes: Data

            /// Unsigned byte order, shorter prefix first: the same order as
            /// `lexicographicallyPrecedes`, compared with `memcmp`.
            static func < (lhs: Key, rhs: Key) -> Bool {
                lhs.stemBytes.withUnsafeBytes { left in
                    rhs.stemBytes.withUnsafeBytes { right in
                        let shared = min(left.count, right.count)
                        let order = shared == 0 ? 0 : memcmp(left.baseAddress!, right.baseAddress!, shared)
                        return order != 0 ? order < 0 : left.count < right.count
                    }
                }
            }
        }

        init(caseSensitiveNames: Bool) {
            self.caseSensitiveNames = caseSensitiveNames
        }

        init(volumeSupportsCaseSensitiveNames: Bool?) {
            caseSensitiveNames = volumeSupportsCaseSensitiveNames ?? true
        }

        /// The stem of the URL's filesystem representation (its
        /// percent-encoded path when it has none), read in place.
        fileprivate func key(for url: URL) -> Key {
            url.withUnsafeFileSystemRepresentation { pointer in
                guard let pointer else {
                    return key(stemOf: Array(url.path(percentEncoded: true).utf8))
                }
                return key(stemOf: UnsafeRawBufferPointer(start: pointer, count: strlen(pointer)))
            }
        }

        private func key<Path: BidirectionalCollection>(stemOf path: Path) -> Key
        where Path.Element == UInt8, Path.Index == Int {
            let filenameStart = path.lastIndex(of: 47).map { $0 + 1 } ?? path.startIndex
            let stemEnd = path[filenameStart...].lastIndex(of: 46) ?? path.endIndex
            var stem = Data(path[filenameStart..<stemEnd])
            if !caseSensitiveNames {
                for index in stem.indices where (65...90).contains(stem[index]) { stem[index] += 32 }
            }
            return Key(stemBytes: stem)
        }
    }

    /// `progress` is called periodically with the running file count. The
    /// cancellation hook lets a superseded scan stop before it walks or opens
    /// the rest of a large card; it is polled from concurrent metadata
    /// workers too, so it must be safe to call from any thread.
    static func scan(
        _ root: URL,
        pairingMode: RawJPEGPairingMode = .separate,
        isCancelled: @Sendable () -> Bool = { false },
        beforeFinalIdentityValidation: () throws -> Void = {},
        progress: (Int) -> Void
    ) throws -> [PhotoItem] {
        let recorder = SessionOpeningRecorder()
        let inventory = try discoverInventory(
            root, pairingMode: pairingMode, isCancelled: isCancelled,
            recorder: recorder, progress: progress
        )
        return try prepareMetadata(
            in: inventory, isCancelled: isCancelled,
            beforeFinalIdentityValidation: beforeFinalIdentityValidation,
            recorder: recorder
        )
    }

    /// Walks `root` and pairs its media without reading metadata.
    ///
    /// A bounded parallel name-first walk (`DiscoveryWalk`) lists each folder
    /// once and runs `lstat` only for folders and recognized media files. Its
    /// result matches the FileManager enumerator it replaced (see
    /// `legacyEnumeratorInventoryForTesting`) byte for byte: URLs, IDs,
    /// display paths, facts, identities, folder order and pairing, except that
    /// app-managed cache folders (`isAppManagedCacheFolder`) are skipped and
    /// folders whose name isn't valid UTF-8 are left out (`leftOut`).
    /// `beforeEnumeratingURLForTesting` sees each included folder and media
    /// file in traversal order after the walk and before pairing.
    /// `walkWorkers` and `walkQoS` bound background callers (pinned-folder
    /// preparation); they never change the result.
    /// With a `metadataIndex`, a primary file it holds is built with that
    /// metadata at once, not built bare and then again in `prepareMetadata`.
    static func discoverInventory(
        _ root: URL,
        pairingMode: RawJPEGPairingMode = .separate,
        metadataIndex: ArchiveMetadataIndex? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        recorder: SessionOpeningRecorder? = nil,
        beforeEnumeratingURLForTesting: ((URL) throws -> Void)? = nil,
        stageWillBegin: (SessionOpeningStage) throws -> Void = { _ in },
        walkWorkers: Int? = nil,
        walkQoS: DispatchQoS.QoSClass = .userInitiated,
        onlyNames: Set<String>? = nil,
        progress: (Int) -> Void = { _ in }
    ) throws -> Inventory {
        try stageWillBegin(.discovery)
        let discoveryStart = ProcessInfo.processInfo.systemUptime
        recorder?.progress(.discovery, completed: 0)
        if isCancelled() { throw CancellationError() }
        let rootDirectory = ArchiveFolderIndex.Directory(id: "", parentID: nil,
            name: root.lastPathComponent, identity: try FileOperationJournal.captureIdentity(at: root))
        let walk = DiscoveryWalk(root: root, workers: walkWorkers ?? DiscoveryWalk.maximumWorkers, qos: walkQoS)
        try walk.run(onlyNames: onlyNames, isCancelled: isCancelled) { count in
            progress(count)
            recorder?.progress(.discovery, completed: count)
        }
        var files: [URL] = []
        var facts: [FileFacts?] = []
        var directories = [rootDirectory]
        var sidecarFolders: [SessionSidecarFolder] = []
        try walk.assemble(isCancelled: isCancelled) { entry in
            try beforeEnumeratingURLForTesting?(entry.url)
            switch entry {
            case .directory(let url, let identity, let hasSessionSidecar):
                let record = directoryRecord(url: url, identity: identity, root: root)
                directories.append(record)
                if hasSessionSidecar {
                    sidecarFolders.append(.init(directoryID: record.id, url: url, identity: identity))
                }
            case .file(let url, let fileFacts):
                files.append(url)
                facts.append(fileFacts)
            }
        }
        if isCancelled() { throw CancellationError() }
        let leftOut = walk.leftOutPaths()
        // Nothing to review: name what was left out instead of reporting an empty folder.
        if files.isEmpty, let first = leftOut.folders.first.first ?? leftOut.files.first.first {
            let url = DiscoveryWalk.url(first, isDirectory: !leftOut.folders.first.isEmpty)
            throw ScanError.unreadableFolder(url, DiscoveryWalk.readError(EILSEQ, url: url))
        }
        let paired = try pairInventory(
            root: root, files: files, facts: facts, directories: directories,
            pairingMode: pairingMode, metadataIndex: metadataIndex, isCancelled: isCancelled, recorder: recorder,
            discoveryStart: discoveryStart, stageWillBegin: stageWillBegin, progress: progress
        )
        return Inventory(root: paired.root, items: paired.items, rawJPEGFileIDs: paired.rawJPEGFileIDs,
                         directories: paired.directories, sessionSidecarFolders: sidecarFolders,
                         leftOut: walk.displayNames(of: leftOut))
    }

    /// The FileManager-enumerator discovery used before 30 October 2026.
    /// Test-only reference for proving `discoverInventory` equivalent; it is
    /// slow on FSKit volumes and does not skip app-managed cache folders.
    /// `usesLegacyPairing` also replaces pairing with the code used before
    /// the 30 October 2026 pairing optimization (`legacyPairInventory`).
    static func legacyEnumeratorInventoryForTesting(
        _ root: URL,
        pairingMode: RawJPEGPairingMode = .separate,
        isCancelled: @Sendable () -> Bool = { false },
        recorder: SessionOpeningRecorder? = nil,
        usesLegacyPairing: Bool = false
    ) throws -> Inventory {
        let discoveryStart = ProcessInfo.processInfo.systemUptime
        let fm = FileManager.default
        var enumerationError: ScanError?
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .isPackageKey,
                .fileSizeKey,
                .creationDateKey,
                .contentModificationDateKey,
                .volumeURLKey,
                .volumeUUIDStringKey,
            ],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                enumerationError = .unreadableFolder(url, error)
                return false
            }
        ) else {
            throw NSError(domain: "Louppe", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.text("Could not read that folder.")])
        }
        if isCancelled() { throw CancellationError() }

        var files: [URL] = []
        var facts: [FileFacts?] = []
        var directories = [ArchiveFolderIndex.Directory(id: "", parentID: nil,
            name: root.lastPathComponent, identity: try FileOperationJournal.captureIdentity(at: root))]
        for case let url as URL in enumerator {
            if isCancelled() { throw CancellationError() }
            let navigationValues = try? url.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .isPackageKey,
            ])
            // DirectoryEnumerator does not descend symbolic links and already
            // excludes package descendants through its options. Calling
            // skipDescendants() for either of these already-skipped entries
            // can suppress the next real sibling directory's children.
            if navigationValues?.isSymbolicLink == true {
                continue
            }
            if navigationValues?.isDirectory == true {
                if navigationValues?.isPackage == true {
                    continue
                }
                let values = try url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey])
                let identity = try FileOperationJournal.captureIdentity(at: url,
                    volumeRoot: values.volume, volumeUUIDString: values.volumeUUIDString)
                directories.append(directoryRecord(url: url, identity: identity, root: root))
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard isRecognizedExtension(ext) else { continue }
            guard let values = try? url.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .fileSizeKey,
                    .creationDateKey,
                    .contentModificationDateKey,
                    .volumeURLKey,
                    .volumeUUIDStringKey,
                  ]) else {
                throw ScanError.filesChangedDuringScan
            }
            guard values.isRegularFile == true else { continue }
            guard let identity = try? FileOperationJournal.captureIdentity(
                    at: url,
                    volumeRoot: values.volume,
                    volumeUUIDString: values.volumeUUIDString
                  ) else {
                throw ScanError.filesChangedDuringScan
            }
            files.append(url)
            facts.append(FileFacts(
                size: Int64(values.fileSize ?? 0),
                creationDate: values.creationDate,
                modificationDate: values.contentModificationDate,
                identity: identity
            ))
        }
        if isCancelled() { throw CancellationError() }
        if let enumerationError { throw enumerationError }
        if usesLegacyPairing {
            return legacyPairInventory(root: root, files: files, facts: facts, directories: directories,
                                       pairingMode: pairingMode)
        }
        return try pairInventory(
            root: root, files: files, facts: facts, directories: directories,
            pairingMode: pairingMode, isCancelled: isCancelled, recorder: recorder,
            discoveryStart: discoveryStart, stageWillBegin: { _ in }, progress: { _ in }
        )
    }

    /// Test-only reference: the pairing and lightweight-record code exactly as
    /// it was before the 30 October 2026 optimization (URL-keyed facts,
    /// per-call path work, serial construction), with the current RAW
    /// companion tiers. Equivalence tests compare `pairInventory` against it.
    private static func legacyPairInventory(
        root: URL, files: [URL], facts: [FileFacts?], directories: [ArchiveFolderIndex.Directory],
        pairingMode: RawJPEGPairingMode
    ) -> Inventory {
        var factsByURL: [URL: FileFacts] = [:]
        for (url, fact) in zip(files, facts) { factsByURL[url] = fact }
        let filenamePolicy = pairingFilenamePolicy(at: root)
        var pairIDs: [(raw: String, jpeg: String)] = []
        func key(for url: URL) -> Data {
            let path: [UInt8] = url.withUnsafeFileSystemRepresentation { pointer in
                guard let pointer else { return Array(url.path(percentEncoded: true).utf8) }
                var count = 0
                while pointer[count] != 0 { count += 1 }
                return UnsafeBufferPointer(start: pointer, count: count).map(UInt8.init(bitPattern:))
            }
            let filenameStart = path.lastIndex(of: 47).map { $0 + 1 } ?? path.startIndex
            let stemEnd = path[filenameStart...].lastIndex(of: 46) ?? path.endIndex
            let stem = Array(path[filenameStart..<stemEnd])
            return filenamePolicy.caseSensitiveNames ? Data(stem)
                : Data(stem.map { (65...90).contains($0) ? $0 + 32 : $0 })
        }
        var groups: [Data: [URL]] = [:]
        for url in files { groups[key(for: url), default: []].append(url) }
        var pairs: [(primary: URL, paired: URL?)] = []
        for groupKey in groups.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let grouped = groups[groupKey] else { continue }
            let urls = grouped.sorted(by: stableURLOrder)
            var independentMedia: [URL] = []
            var images: [URL] = []
            for url in urls {
                if isVideoExtension(url.pathExtension)
                    || isAudioExtension(url.pathExtension)
                    || isTextExtension(url.pathExtension) {
                    independentMedia.append(url)
                } else {
                    images.append(url)
                }
            }
            for media in independentMedia { pairs.append((media, nil)) }
            let raws = images.filter { rawExtensions.contains($0.pathExtension.lowercased()) }
            let rawParent = raws.count == 1 ? parentIdentityPath(fileSystemIdentityPath(for: raws[0])) : nil
            let jpegs = rawCompanionExtensionTiers.enumerated().lazy.map { tier, extensions in
                images.filter {
                    extensions.contains($0.pathExtension.lowercased())
                        && (tier == 0 || parentIdentityPath(fileSystemIdentityPath(for: $0)) == rawParent)
                }
            }.first { !$0.isEmpty } ?? []
            if raws.count == 1, jpegs.count == 1, let raw = raws.first, let jpeg = jpegs.first {
                pairIDs.append((relativeFileIdentity(of: raw, under: root),
                                relativeFileIdentity(of: jpeg, under: root)))
            }
            if pairingMode == .together, raws.count == 1, jpegs.count == 1,
               let raw = raws.first, let jpeg = jpegs.first {
                pairs.append((raw, jpeg))
                for extra in images where extra != raw && extra != jpeg { pairs.append((extra, nil)) }
            } else {
                for url in images { pairs.append((url, nil)) }
            }
        }
        func lightweight(_ url: URL) -> PhotoFile {
            let facts = factsByURL[url]
            return PhotoFile(
                id: relativeFileIdentity(of: url, under: root),
                url: url,
                displayRelativePath: relativeDisplayPath(of: url, under: root),
                captureDate: facts?.creationDate,
                captureDateEvidence: facts?.creationDate.map { CaptureDateEvidence(date: $0, source: .fileCreation) },
                cameraModel: nil,
                lensModel: nil,
                mediaKind: isTextExtension(url.pathExtension) ? .text
                    : (isVideoExtension(url.pathExtension) ? .video
                        : (isAudioExtension(url.pathExtension) ? .audio : .photo)),
                modificationDate: facts?.modificationDate,
                fileSize: facts?.size ?? 0,
                scannedIdentity: facts?.identity,
                metadataIsLoaded: false
            )
        }
        let items = pairs.map { PhotoItem(primaryFile: lightweight($0.primary), pairedFile: $0.paired.map(lightweight)) }
        return Inventory(root: root, items: items, rawJPEGFileIDs: pairIDs, directories: directories)
    }

    private static func directoryRecord(url: URL, identity: FileOperationJournal.FileIdentity,
                                        root: URL) -> ArchiveFolderIndex.Directory {
        var id = relativeFileIdentity(of: url, under: root)
        // Directory URL spellings may carry a trailing separator;
        // IDs use the same parent spelling as physical-file IDs.
        while id.hasSuffix("/") { id.removeLast() }
        let parent = id.lastIndex(of: "/").map { String(id[..<$0]) } ?? ""
        return .init(id: id, parentID: parent, name: url.lastPathComponent, identity: identity)
    }

    /// Reconstructs only a read-only opening projection from cached facts.
    /// No enumeration, file checks or metadata reads; discovery still runs in full.
    static func cachedOpeningItems(
        _ entries: [ArchiveMetadataIndex.Entry], root: URL,
        pairingMode: RawJPEGPairingMode, isCancelled: @Sendable () -> Bool
    ) throws -> [PhotoItem] {
        if isCancelled() { throw CancellationError() }
        guard !entries.isEmpty else { return [] }
        let prefix = fileSystemIdentityPath(for: root).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rootedPrefix = "/" + prefix + "/"
        var files: [URL] = []
        var facts: [FileFacts?] = []
        var metadata: [String: ArchiveMetadataIndex.Metadata] = [:]
        for entry in entries {
            if isCancelled() { throw CancellationError() }
            guard entry.path.hasPrefix(rootedPrefix),
                  let url = URL(string: "file://" + entry.path), url.isFileURL,
                  fileSystemIdentityPath(for: url) == entry.path,
                  entry.path.split(separator: "/").allSatisfy({ part in
                      guard let decoded = String(part).removingPercentEncoding else { return false }
                      return decoded != "." && decoded != ".." && !decoded.contains("/") && !decoded.contains("\0")
                  }),
                  isRecognizedExtension(url.pathExtension) else { continue }
            files.append(url)
            func date(_ time: FileOperationJournal.FileIdentity.Timestamp?) -> Date? {
                time.map { Date(timeIntervalSince1970: Double($0.seconds) + Double($0.nanoseconds) / 1e9) }
            }
            facts.append(FileFacts(size: entry.identity.logicalSize ?? 0,
                creationDate: date(entry.identity.birthTime), modificationDate: date(entry.identity.modificationTime),
                identity: entry.identity))
            metadata[entry.path] = entry.metadata
        }
        let inventory = try pairInventory(root: root, files: files, facts: facts, directories: [],
            pairingMode: pairingMode, isCancelled: isCancelled, recorder: nil,
            discoveryStart: 0, stageWillBegin: { _ in }, progress: { _ in })
        func enriched(_ file: PhotoFile) -> PhotoFile {
            metadata[fileSystemIdentityPath(for: file.url)]?.applying(to: file) ?? file
        }
        if isCancelled() { throw CancellationError() }
        return sortItems(inventory.items.map {
            PhotoItem(primaryFile: enriched($0.primaryFile), pairedFile: $0.pairedFile.map(enriched))
        })
    }

    /// Shared tail of both discovery implementations: global pairing and
    /// lightweight items from the facts captured during traversal.
    /// `facts[i]` belongs to `files[i]`. Each file's path, extension and IDs
    /// are computed once; lightweight records are built in parallel into
    /// fixed slots, so the result never depends on worker timing.
    private static func pairInventory(
        root: URL,
        files: [URL],
        facts: [FileFacts?],
        directories: [ArchiveFolderIndex.Directory],
        pairingMode: RawJPEGPairingMode,
        metadataIndex: ArchiveMetadataIndex? = nil,
        isCancelled: @Sendable () -> Bool,
        recorder: SessionOpeningRecorder?,
        discoveryStart: TimeInterval,
        stageWillBegin: (SessionOpeningStage) throws -> Void,
        progress: (Int) -> Void
    ) throws -> Inventory {
        try stageWillBegin(.pairing)
        recorder?.progress(.pairing, completed: files.count, total: files.count)
        recorder?.record(.discovery, seconds: ProcessInfo.processInfo.systemUptime - discoveryStart)
        let pairingStart = ProcessInfo.processInfo.systemUptime
        let filenamePolicy = pairingFilenamePolicy(at: root)

        let candidates = files.map(PairingCandidate.init)
        var physicalPairs: [(raw: Int, jpeg: Int)] = []
        let pairs = pairCandidates(candidates, pairingMode: pairingMode, filenamePolicy: filenamePolicy,
                                   physicalPair: { physicalPairs.append(($0, $1)) })
        if isCancelled() { throw CancellationError() }

        let paths = RelativePaths(root: root)
        // A hidden pair partner stays bare, except for a location below.
        var partners = Set<Int>()
        for case let (_, partner?) in pairs { partners.insert(partner) }
        let built = try buildLightweightFiles(candidates, facts: facts, paths: paths, metadataIndex: metadataIndex,
                                              partners: partners, isCancelled: isCancelled)
        var items: [PhotoItem] = []
        items.reserveCapacity(pairs.count)
        for pair in pairs {
            let primary = built[pair.primary], partner = pair.paired.map { built[$0] }
            // `prepareMetadata` never sees a primary that is already loaded.
            items.append(PhotoItem(primaryFile: primary, pairedFile: primary.metadataIsLoaded
                ? partnerWithKnownLocation(partner, of: primary, in: metadataIndex) : partner))
        }
        let pairIDs = physicalPairs.map { (raw: built[$0.raw].id, jpeg: built[$0.jpeg].id) }
        recorder?.record(.pairing, seconds: ProcessInfo.processInfo.systemUptime - pairingStart)
        recorder?.setCounts(physical: files.count, items: items.count)
        progress(files.count)
        if isCancelled() { throw CancellationError() }
        return Inventory(root: root, items: items, rawJPEGFileIDs: pairIDs, directories: directories)
    }

    /// One `lightweightFile` per candidate, in candidate order. Small inputs
    /// run on the calling thread.
    private static func buildLightweightFiles(
        _ candidates: [PairingCandidate],
        facts: [FileFacts?],
        paths: RelativePaths,
        metadataIndex: ArchiveMetadataIndex?,
        partners: Set<Int>,
        isCancelled: @Sendable () -> Bool
    ) throws -> [PhotoFile] {
        let slots = PhotoFileSlots(count: candidates.count)
        try forEachInParallel(count: candidates.count, minimumChunk: 512, isCancelled: isCancelled) { index in
            let candidate = candidates[index], facts = facts[index]
            if let metadataIndex, let identity = facts?.identity, !partners.contains(index),
               let metadata = metadataIndex.metadata(path: candidate.identityPath, identity: identity) {
                slots.set(metadata.photoFile(
                    id: paths.identity(of: candidate.url, identityPath: candidate.identityPath),
                    url: candidate.url, displayRelativePath: paths.display(of: candidate.url),
                    captureDate: facts?.creationDate, captureDateEvidence: facts?.creationDate.map {
                        CaptureDateEvidence(date: $0, source: .fileCreation)
                    },
                    mediaKind: candidate.mediaKind, modificationDate: facts?.modificationDate,
                    fileSize: facts?.size ?? 0, scannedIdentity: identity), at: index)
            } else {
                slots.set(lightweightFile(candidate, facts: facts, paths: paths), at: index)
            }
        }
        return slots.files()
    }

    /// Folders written by photo applications for their own caches. Their
    /// contents are previews and settings, never originals, and listing them
    /// dominated opening on large Capture One archives.
    ///
    /// - Lightroom Classic `*.lrdata` folders hold previews and smart-preview
    ///   DNGs that would otherwise appear as photos.
    /// - Capture One's per-folder `CaptureOne` folder, only when every visible
    ///   entry is a `Cache` or `Settings<digits>` folder. Anything else inside,
    ///   such as photos a user saved there, keeps the folder visible.
    static func isAppManagedCacheFolder(name: String, visibleChildren: [(name: String, isDirectory: Bool)]?) -> Bool {
        if (name as NSString).pathExtension.caseInsensitiveCompare("lrdata") == .orderedSame {
            return true
        }
        guard name.caseInsensitiveCompare("CaptureOne") == .orderedSame,
              let visibleChildren, !visibleChildren.isEmpty else {
            return false
        }
        return visibleChildren.allSatisfy { child in
            guard child.isDirectory else { return false }
            if child.name.caseInsensitiveCompare("Cache") == .orderedSame { return true }
            let prefix = "settings"
            guard child.name.count > prefix.count,
                  child.name.lowercased().hasPrefix(prefix) else { return false }
            return child.name.dropFirst(prefix.count).allSatisfy { ("0"..."9").contains($0) }
        }
    }

    /// Bounded long-lived workers claim deterministic slots. Cancellation
    /// stops new reads; results remain private until both identity barriers.
    ///
    /// Cache hits do no filesystem I/O; misses check identity before and
    /// after their read. A complete file and folder barrier must therefore
    /// follow before results gain any authority. `validatesIdentities` runs
    /// it here; pass false only when the caller runs its own final barrier
    /// after all later slow work (`SessionOpeningWorker`).
    static func prepareMetadata(
        in inventory: Inventory,
        isCancelled: @Sendable () -> Bool = { false },
        beforeFinalIdentityValidation: () throws -> Void = {},
        recorder: SessionOpeningRecorder? = nil,
        stageWillBegin: (SessionOpeningStage) throws -> Void = { _ in },
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil,
        metadataIndex: ArchiveMetadataIndex? = nil,
        commitsMetadataIndex: Bool = true,
        validatesIdentities: Bool = true,
        metadataReady: (@Sendable (OpeningMetadataUpdate) -> Void)? = nil,
        metadataInterest: OpeningMetadataInterest? = nil,
        metadataWorkers: Int? = nil,
        admissionFloor: Int = 0,
        foregroundWork: ForegroundWorkCoordinator = .shared
    ) throws -> [PhotoItem] {
        try stageWillBegin(.metadata)
        let workers = min(maxMetadataConcurrency, max(1, metadataWorkers ?? maxMetadataConcurrency))
        // Injected readers stay isolated from application caches by default.
        let index = metadataIndex ?? (metadataReaderForTesting == nil
            ? ArchiveMetadataIndex(folder: inventory.root, isCancelled: isCancelled) : nil)
        let result: [PhotoItem]
        if let recorder {
            result = try recorder.measure(.metadata) {
                try makeItems(for: inventory.items, isCancelled: isCancelled,
                              recorder: recorder, metadataReaderForTesting: metadataReaderForTesting,
                              metadataIndex: index, metadataReady: metadataReady, metadataInterest: metadataInterest,
                              workers: workers, admissionFloor: admissionFloor, foregroundWork: foregroundWork)
            }
        } else {
            result = try makeItems(for: inventory.items, isCancelled: isCancelled,
                                   recorder: nil, metadataReaderForTesting: metadataReaderForTesting,
                                   metadataIndex: index, metadataReady: metadataReady, metadataInterest: metadataInterest,
                                   workers: workers, admissionFloor: admissionFloor, foregroundWork: foregroundWork)
        }
        try stageWillBegin(.chronologicalSort)
        let sorted = recorder.map { $0.measure(.chronologicalSort) { sortItems(result) } } ?? sortItems(result)
        let metadataCommit = commitsMetadataIndex ? index?.prepareCommit(sorted, isCancelled: isCancelled) : nil
        try beforeFinalIdentityValidation()
        try stageWillBegin(.metadataIdentityValidation)
        if !validatesIdentities {
            precondition(metadataCommit == nil, "a cache commit needs this function's identity barrier")
            if isCancelled() { throw CancellationError() }
            return sorted
        }
        if let recorder {
            try recorder.measure(.metadataIdentityValidation) {
                try validateScannedIdentities(sorted, isCancelled: isCancelled)
                try validateDirectories(in: inventory, isCancelled: isCancelled)
            }
        } else {
            try validateScannedIdentities(sorted, isCancelled: isCancelled)
            try validateDirectories(in: inventory, isCancelled: isCancelled)
        }
        if isCancelled() { throw CancellationError() }
        if metadataCommit?.commit(isCancelled: isCancelled) == true {
            // Optional cache I/O must not move the publication boundary ahead
            // of a source replacement that happens while the JSON is written.
            try validateScannedIdentities(sorted, isCancelled: isCancelled)
            try validateDirectories(in: inventory, isCancelled: isCancelled)
        }
        if isCancelled() { throw CancellationError() }
        return sorted
    }

    /// A folder ID's URL under the opened root, spelled as discovery and
    /// `validateDirectories` spell it.
    static func directoryURL(of id: String, under root: URL) -> URL? {
        let base = root.absoluteString
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return id.isEmpty ? root : URL(string: prefix + id)
    }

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

    /// The failed boundary of a parallel identity pass, logged once.
    private struct IdentityMismatch: Error {
        let url: URL?
        let expected: FileOperationJournal.FileIdentity?
        let actual: FileOperationJournal.FileIdentity?

        func log() {
            FolderScanner.logger.error(
                "Media identity mismatch at \(url?.path ?? "<invalid>", privacy: .private); expected \(String(reflecting: expected), privacy: .private); actual \(String(reflecting: actual), privacy: .private)"
            )
        }
    }

    /// Deterministic RAW+JPEG pairing independent of filesystem enumerator and
    /// Dictionary iteration order. Internal so the ordering contract can be
    /// regression tested without scanning real media.
    static func pairFiles(
        _ files: [URL],
        pairingMode: RawJPEGPairingMode,
        caseSensitiveNames: Bool
    ) -> [(primary: URL, paired: URL?)] {
        pairFiles(
            files,
            pairingMode: pairingMode,
            filenamePolicy: PairingFilenamePolicy(
                caseSensitiveNames: caseSensitiveNames
            )
        )
    }

    static func pairFiles(
        _ files: [URL],
        pairingMode: RawJPEGPairingMode,
        filenamePolicy: PairingFilenamePolicy,
        physicalPair: ((URL, URL) -> Void)? = nil
    ) -> [(primary: URL, paired: URL?)] {
        let candidates = files.map(PairingCandidate.init)
        return pairCandidates(candidates, pairingMode: pairingMode, filenamePolicy: filenamePolicy,
                              physicalPair: physicalPair.map { report in { report(files[$0], files[$1]) } })
            .map { (files[$0.primary], $0.paired.map { files[$0] }) }
    }

    /// One file's pairing facts, computed once: the stable sort path and the
    /// classification that `pairFiles` and `lightweightFile` both use.
    fileprivate struct PairingCandidate {
        enum Role { case independent, raw, companion(tier: Int), otherImage }

        let url: URL
        /// `fileSystemIdentityPath(for: url)`.
        let identityPath: String
        let role: Role
        let mediaKind: MediaKind

        init(url: URL) {
            self.url = url
            identityPath = FolderScanner.fileSystemIdentityPath(for: url)
            let lowered = url.pathExtension.lowercased()
            let isText = FolderScanner.textExtensions.contains(lowered)
            let isVideo = FolderScanner.isVideoExtension(lowercased: lowered)
            let isAudio = FolderScanner.isAudioExtension(lowercased: lowered)
            mediaKind = isText ? .text : (isVideo ? .video : (isAudio ? .audio : .photo))
            if isVideo || isAudio || isText {
                role = .independent
            } else {
                role = FolderScanner.rawExtensions.contains(lowered) ? .raw
                    : (FolderScanner.rawCompanionTier(lowered).map { .companion(tier: $0) } ?? .otherImage)
            }
        }
    }

    /// Index form of `pairFiles`: results and callbacks name positions in
    /// `candidates`.
    private static func pairCandidates(
        _ candidates: [PairingCandidate],
        pairingMode: RawJPEGPairingMode,
        filenamePolicy: PairingFilenamePolicy,
        physicalPair: ((Int, Int) -> Void)? = nil
    ) -> [(primary: Int, paired: Int?)] {
        var groups: [PairingFilenamePolicy.Key: [Int]] = [:]
        groups.reserveCapacity(candidates.count)
        // Sorted stem keys and per-group paths completely determine output.
        // Sorting the whole input first repeats work without changing a group.
        for index in candidates.indices {
            groups[filenamePolicy.key(for: candidates[index].url), default: []].append(index)
        }

        var pairs: [(primary: Int, paired: Int?)] = []
        pairs.reserveCapacity(candidates.count)
        for key in groups.keys.sorted() {
            guard let grouped = groups[key] else { continue }
            let members = grouped.count == 1 ? grouped
                : grouped.sorted { candidates[$0].identityPath < candidates[$1].identityPath }
            // Video and audio are always independent media, even when a
            // camera gives them the same base name as a RAW. Only a RAW and
            // its preferred companion (JPEG, else HEIF, else JPEG XL) form a
            // pair; grouping any other format would hide an original from
            // the review session.
            var images: [Int] = []
            var raws: [Int] = []
            var companionsByTier = Array(repeating: [Int](), count: rawCompanionExtensionTiers.count)
            for index in members {
                switch candidates[index].role {
                case .independent: pairs.append((index, nil))
                case .raw: images.append(index); raws.append(index)
                case .companion(let tier): images.append(index); companionsByTier[tier].append(index)
                case .otherImage: images.append(index)
                }
            }
            let rawParent = raws.count == 1 ? parentIdentityPath(candidates[raws[0]].identityPath) : nil
            let jpegs = companionsByTier.enumerated().lazy.map { tier, members in
                tier == 0 ? members
                    : members.filter { parentIdentityPath(candidates[$0].identityPath) == rawParent }
            }.first { !$0.isEmpty } ?? []

            if raws.count == 1, jpegs.count == 1 {
                physicalPair?(raws[0], jpegs[0])
            }

            // A shared stem is not enough evidence when more than one file
            // could fill either side. Never let sort order arbitrarily decide
            // which original owns a companion: ambiguous groups stay
            // independent, and a lower tier never replaces an ambiguous one.
            if pairingMode == .together, raws.count == 1, jpegs.count == 1 {
                let raw = raws[0], jpeg = jpegs[0]
                pairs.append((raw, jpeg))
                // Other image formats sharing the stem remain independent.
                for extra in images where extra != raw && extra != jpeg {
                    pairs.append((extra, nil))
                }
            } else {
                for index in images { pairs.append((index, nil)) }
            }
        }
        return pairs
    }

    /// Resolves the same unambiguous one-RAW/one-companion relationships used by
    /// the grouped review projection while retaining the complete scanned
    /// physical-file records needed by pair-member Clean Up.
    static func rawJPEGPairs(
        from items: [PhotoItem],
        root: URL
    ) -> [(raw: PhotoFile, jpeg: PhotoFile)] {
        var filesByPath: [String: PhotoFile] = [:]
        for file in items.flatMap(\.individualFiles) {
            filesByPath[fileSystemIdentityPath(for: file.url)] = file
        }
        return pairFiles(
            filesByPath.values.map(\.url),
            pairingMode: .together,
            filenamePolicy: pairingFilenamePolicy(at: root)
        ).compactMap { pair in
            guard let jpegURL = pair.paired,
                  let raw = filesByPath[fileSystemIdentityPath(for: pair.primary)],
                  let jpeg = filesByPath[fileSystemIdentityPath(for: jpegURL)]
            else { return nil }
            return (raw, jpeg)
        }
    }

    /// Reprojects the already-discovered physical files without walking the
    /// source folder again. Separating a paired session opens metadata only
    /// for lightweight JPEG partners; every later toggle reuses those records.
    /// A completed file operation may preserve prior identity-bound placeholder
    /// records without reading metadata when a survivor changed; it supplies
    /// `loadMissingMetadata: false` and presents a Rescan remedy.
    static func projectPairingMode(
        _ pairingMode: RawJPEGPairingMode,
        from items: [PhotoItem],
        root: URL,
        isCancelled: @Sendable () -> Bool = { false },
        loadMissingMetadata: Bool = true,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil
    ) throws -> PairingProjection {
        var fileByPath: [String: PhotoFile] = [:]
        for item in items {
            for file in item.individualFiles {
                fileByPath[fileSystemIdentityPath(for: file.url)] = file
            }
        }
        var files = fileByPath.values.sorted { stableURLOrder($0.url, $1.url) }
        let missingMetadataCount: Int
        if pairingMode == .separate && loadMissingMetadata {
            missingMetadataCount = files.count { !$0.metadataIsLoaded }
            files = try prepareMissingMetadata(
                in: files,
                isCancelled: isCancelled,
                metadataReaderForTesting: metadataReaderForTesting,
                metadataIndex: metadataReaderForTesting == nil ? ArchiveMetadataIndex(folder: root, isCancelled: isCancelled) : nil
            )
        } else {
            missingMetadataCount = 0
        }
        if isCancelled() { throw CancellationError() }

        let filesByPath = Dictionary(
            uniqueKeysWithValues: files.map {
                (fileSystemIdentityPath(for: $0.url), $0)
            }
        )
        let pairs = pairFiles(
            files.map(\.url),
            pairingMode: pairingMode,
            filenamePolicy: pairingFilenamePolicy(at: root)
        )
        var projected: [PhotoItem] = []
        projected.reserveCapacity(pairs.count)
        var itemIDByFileID: [String: String] = [:]
        for pair in pairs {
            guard let primary = filesByPath[
                fileSystemIdentityPath(for: pair.primary)
            ] else {
                continue
            }
            let paired = pair.paired.flatMap {
                filesByPath[fileSystemIdentityPath(for: $0)]
            }
            let item = PhotoItem(primaryFile: primary, pairedFile: paired)
            projected.append(item)
            for file in item.individualFiles {
                itemIDByFileID[file.id] = item.id
            }
        }
        return PairingProjection(
            items: sortItems(projected),
            itemIDByFileID: itemIDByFileID,
            enrichedFileCount: missingMetadataCount
        )
    }

    private static func stableURLOrder(_ lhs: URL, _ rhs: URL) -> Bool {
        fileSystemIdentityPath(for: lhs)
            < fileSystemIdentityPath(for: rhs)
    }

    private static func pairingFilenamePolicy(
        at root: URL
    ) -> PairingFilenamePolicy {
        let capability = try? root.resourceValues(
            forKeys: [.volumeSupportsCaseSensitiveNamesKey]
        ).volumeSupportsCaseSensitiveNames
        return PairingFilenamePolicy(
            volumeSupportsCaseSensitiveNames: capability
        )
    }

    /// `PreparedSessionIndex` validates and caches this chronological order.
    /// Keep the scanner and UI comparator shared, including exact name/ID ties.
    static func sortItems(_ items: [PhotoItem]) -> [PhotoItem] {
        let defaultSort = PhotoSort()
        return items.sorted(by: defaultSort.areInOrder)
    }

    /// How many EXIF readers run at once during a scan. Header parsing mixes
    /// file I/O with CPU work, so a handful of workers saturates it without
    /// competing with the rest of the system.
    private static let maxMetadataConcurrency = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))

    /// Each long-lived worker claims the next inventory slot, avoiding slow
    /// chunks on mixed-media folders. One writer fills each slot; chronological
    /// sorting sees the same deterministic input as a serial metadata pass.
    private static func makeItems(
        for inventoryItems: [PhotoItem],
        isCancelled: @Sendable () -> Bool,
        recorder: SessionOpeningRecorder?,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
        metadataIndex: ArchiveMetadataIndex?,
        metadataReady: (@Sendable (OpeningMetadataUpdate) -> Void)?,
        metadataInterest: OpeningMetadataInterest?,
        workers: Int = maxMetadataConcurrency,
        admissionFloor: Int = 0,
        foregroundWork: ForegroundWorkCoordinator = .shared
    ) throws -> [PhotoItem] {
        if isCancelled() { throw CancellationError() }
        guard !inventoryItems.isEmpty else { return [] }
        let results = MetadataSlots(inventoryItems)
        let loaded = results.loadedCount
        recorder?.recordMetadataHits(loaded)
        guard loaded < inventoryItems.count else {
            recorder?.progress(.metadata, completed: loaded, total: loaded)
            return inventoryItems
        }
        let slotByPhysicalID = metadataInterest.map { _ in
            Dictionary(uniqueKeysWithValues: inventoryItems.enumerated().flatMap { slot, item in
                item.individualFiles.map { ($0.id, slot) }
            })
        }
        recorder?.progress(.metadata, completed: loaded, total: inventoryItems.count)
        DispatchQueue.concurrentPerform(iterations: min(workers, inventoryItems.count)) { worker in
            while !isCancelled() {
                let deferredSince = ContinuousClock.now
                var slot: Int?
                repeat {
                    let preferred = metadataInterest?.currentPhysicalFileID.flatMap { slotByPhysicalID?[$0] }
                    let admitsRead = worker < admissionFloor || metadataReaderForTesting != nil
                        || foregroundWork.shouldAdmitBackgroundWork(deferredSince: deferredSince)
                    slot = results.claim(prioritizing: preferred, allowing: {
                        admitsRead || metadataIndex?.metadata(for: inventoryItems[$0].primaryFile) != nil
                    })
                    if slot != nil { break }
                    // Wait before claiming: the floor workers must be able
                    // to finish every file while demand stays held.
                    if isCancelled() || !results.hasUnclaimedWork { return }
                    Thread.sleep(forTimeInterval: 0.015)
                } while !isCancelled()
                guard let slot else { return }
                do {
                    let source = inventoryItems[slot]
                    recorder?.recordMetadataLookup(metadataIndex?.missReason(for: source.primaryFile) ?? .none)
                    let file = try autoreleasepool {
                        try enrichMetadata(for: source.primaryFile, metadataReaderForTesting: metadataReaderForTesting,
                                           metadataIndex: metadataIndex, checksCacheHits: false,
                                           worker: worker, foregroundWork: foregroundWork, isCancelled: isCancelled)
                    }
                    if isCancelled() { return }
                    let item = PhotoItem(primaryFile: file, pairedFile: partnerWithKnownLocation(
                        source.pairedFile, of: file, in: metadataIndex))
                    let completed = results.store(item, at: slot)
                    metadataReady?(OpeningMetadataUpdate(item: item))
                    if completed % 25 == 0 || completed == inventoryItems.count {
                        recorder?.progress(.metadata, completed: completed, total: inventoryItems.count)
                    }
                } catch {
                    results.record(error)
                    return
                }
            }
        }
        if isCancelled() { throw CancellationError() }
        return try results.finished()
    }

    /// A RAW without a location may have a JPEG with one. Take it when an
    /// earlier opening read it, never by opening it.
    private static func partnerWithKnownLocation(
        _ partner: PhotoFile?, of primary: PhotoFile, in metadataIndex: ArchiveMetadataIndex?
    ) -> PhotoFile? {
        guard primary.location == nil, let partner, !partner.metadataIsLoaded,
              let known = metadataIndex?.metadata(for: partner), known.latitude != nil else { return partner }
        return known.applying(to: partner)
    }

    /// A hidden JPEG needs only facts already returned by folder enumeration.
    /// Its EXIF remains unopened until the user asks to review the files
    /// separately, keeping the common paired scan as fast as before.
    private static func lightweightFile(
        _ candidate: PairingCandidate,
        facts: FileFacts?,
        paths: RelativePaths
    ) -> PhotoFile {
        PhotoFile(
            id: paths.identity(of: candidate.url, identityPath: candidate.identityPath),
            url: candidate.url,
            displayRelativePath: paths.display(of: candidate.url),
            captureDate: facts?.creationDate,
            captureDateEvidence: facts?.creationDate.map {
                CaptureDateEvidence(date: $0, source: .fileCreation)
            },
            cameraModel: nil,
            lensModel: nil,
            mediaKind: candidate.mediaKind,
            modificationDate: facts?.modificationDate,
            fileSize: facts?.size ?? 0,
            scannedIdentity: facts?.identity,
            metadataIsLoaded: false
        )
    }

    /// `relativeFileIdentity` and `relativeDisplayPath` for many files under
    /// one root, with the root prefixes computed once. Paths outside the
    /// prefix take the original functions, including their symlink fallback.
    fileprivate struct RelativePaths {
        let root: URL
        private let identityPrefix: String
        private let displayPrefix: String

        init(root: URL) {
            self.root = root
            identityPrefix = Self.rootedPrefix(FolderScanner.fileSystemIdentityPath(for: root))
            displayPrefix = Self.rootedPrefix(root.path)
        }

        func identity(of url: URL, identityPath: String) -> String {
            identityPath.hasPrefix(identityPrefix)
                ? String(identityPath.dropFirst(identityPrefix.count))
                : FolderScanner.relativeFileIdentity(of: url, under: root)
        }

        func display(of url: URL) -> String {
            let path = url.path
            return path.hasPrefix(displayPrefix)
                ? String(path.dropFirst(displayPrefix.count))
                : FolderScanner.relativeDisplayPath(of: url, under: root)
        }

        /// The first prefix `relativePath` tries.
        fileprivate static func rootedPrefix(_ rootPath: String) -> String {
            let root = rootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return root.isEmpty ? "/" : "/\(root)/"
        }
    }

    /// Fixed result slots for `buildLightweightFiles`; each index is written
    /// by exactly one worker before `files()` reads them all.
    private final class PhotoFileSlots: @unchecked Sendable {
        private let storage: UnsafeMutablePointer<PhotoFile?>
        private let count: Int

        init(count: Int) {
            self.count = count
            storage = .allocate(capacity: max(count, 1))
            storage.initialize(repeating: nil, count: count)
        }

        deinit {
            storage.deinitialize(count: count)
            storage.deallocate()
        }

        func set(_ file: PhotoFile, at index: Int) { storage[index] = file }

        func files() -> [PhotoFile] {
            UnsafeBufferPointer(start: storage, count: count).map { $0! }
        }
    }

    /// Runs `body` for `0..<count` on at most `maxMetadataConcurrency`
    /// workers, each over one contiguous range of at least `minimumChunk`
    /// indices, so small inputs stay on the calling thread in order.
    /// Cancellation is polled before every index and before an empty pass.
    /// The first error wins and stops the other workers at their next index.
    private static func forEachInParallel(
        count: Int,
        minimumChunk: Int,
        isCancelled: @Sendable () -> Bool,
        _ body: @Sendable (Int) throws -> Void
    ) throws {
        if isCancelled() { throw CancellationError() }
        guard count > 0 else { return }
        let chunkSize = max(minimumChunk, (count + maxMetadataConcurrency - 1) / maxMetadataConcurrency)
        let chunks = (count + chunkSize - 1) / chunkSize
        let failure = FirstFailure()
        if chunks == 1 {
            runChunk(0, chunkSize: chunkSize, count: count, failure: failure, isCancelled: isCancelled, body)
        } else {
            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                runChunk(chunk, chunkSize: chunkSize, count: count, failure: failure, isCancelled: isCancelled, body)
            }
        }
        if let error = failure.error { throw error }
        if isCancelled() { throw CancellationError() }
    }

    private static func runChunk(_ chunk: Int, chunkSize: Int, count: Int, failure: FirstFailure,
                                 isCancelled: @Sendable () -> Bool, _ body: @Sendable (Int) throws -> Void) {
        for index in (chunk * chunkSize)..<min(count, (chunk + 1) * chunkSize) {
            if failure.hasFailed { return }
            if isCancelled() { failure.record(CancellationError()); return }
            do { try body(index) } catch { failure.record(error); return }
        }
    }

    private final class FirstFailure: @unchecked Sendable {
        private let lock = NSLock()
        private var first: Error?

        var hasFailed: Bool { lock.lock(); defer { lock.unlock() }; return first != nil }
        var error: Error? { lock.lock(); defer { lock.unlock() }; return first }

        /// Returns true for the first error only.
        @discardableResult
        func record(_ error: Error) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard first == nil else { return false }
            first = error
            return true
        }
    }

    private static func prepareMissingMetadata(
        in files: [PhotoFile],
        isCancelled: @Sendable () -> Bool,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil,
        metadataIndex: ArchiveMetadataIndex? = nil
    ) throws -> [PhotoFile] {
        guard files.contains(where: { !$0.metadataIsLoaded }) else {
            return files
        }
        let chunkSize = max(
            1,
            (files.count + maxMetadataConcurrency - 1) / maxMetadataConcurrency
        )
        let chunkStarts = Array(stride(from: 0, to: files.count, by: chunkSize))
        let results = FileChunkResults(count: chunkStarts.count)
        DispatchQueue.concurrentPerform(iterations: chunkStarts.count) { chunkIndex in
            let start = chunkStarts[chunkIndex]
            let end = min(start + chunkSize, files.count)
            var prepared: [PhotoFile] = []
            prepared.reserveCapacity(end - start)
            for file in files[start..<end] {
                if isCancelled() { return }
                do {
                    prepared.append(
                        file.metadataIsLoaded ? file : try enrichMetadata(
                            for: file,
                            metadataReaderForTesting: metadataReaderForTesting,
                            metadataIndex: metadataIndex, isCancelled: isCancelled
                        )
                    )
                } catch {
                    results.record(error)
                    return
                }
            }
            results.store(prepared, at: chunkIndex)
        }
        if isCancelled() { throw CancellationError() }
        return try results.flattened()
    }

    /// Prepares a previously lightweight JPEG partner to become a visible
    /// standalone item after its RAW counterpart is removed. Callers run this
    /// off the main actor because it may read image metadata from disk.
    static func prepareStandaloneFiles(
        _ files: [PhotoFile]
    ) throws -> [PhotoFile] {
        try prepareMissingMetadata(in: files, isCancelled: { false })
    }

    /// Serial post-Ready re-check: no opening admission floor, including
    /// injected readers. The fresh inventory supplies filesystem date fallbacks.
    static func recheckMetadata(for file: PhotoFile, index: ArchiveMetadataIndex,
                                metadataReader: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
                                foregroundWork: ForegroundWorkCoordinator,
                                isCancelled: @Sendable () -> Bool) throws -> PhotoFile {
        let deferredSince = ContinuousClock.now
        while !foregroundWork.shouldAdmitBackgroundWork(deferredSince: deferredSince) {
            if isCancelled() { throw CancellationError() }
            Thread.sleep(forTimeInterval: 0.015)
        }
        return try enrichMetadata(for: file, metadataReaderForTesting: metadataReader, metadataIndex: index,
                                  usesCachedMetadata: false, worker: 0, isCancelled: isCancelled)
    }

    /// A miss waits for admission, then checks identity, reads, and checks
    /// again: the bytes read belong to the scanned file. A cache hit is keyed
    /// by the scanned identity and reads nothing; with `checksCacheHits`
    /// false it does no I/O at all, so the caller's later complete barrier
    /// must reject a replacement (opening and `prepareMetadata`). Lazy
    /// enrichment has no later barrier and checks hits before and after.
    private static func enrichMetadata(
        for file: PhotoFile,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
        metadataIndex: ArchiveMetadataIndex? = nil,
        checksCacheHits: Bool = true,
        usesCachedMetadata: Bool = true,
        worker: Int? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> PhotoFile {
        if isCancelled() { throw CancellationError() }
        if usesCachedMetadata, let cached = metadataIndex?.metadata(for: file) {
            if checksCacheHits { try validateMetadataSource(file) }
            let ready = cached.applying(to: file)
            if checksCacheHits { try validateMetadataSource(file) }
            if isCancelled() { throw CancellationError() }
            return ready
        }
        if metadataReaderForTesting == nil, worker == nil {
            // Scan workers handle admission before claiming a slot. Lazy
            // enrichment still yields here before its independent read.
            let deferredSince = ContinuousClock.now
            while !foregroundWork.shouldAdmitBackgroundWork(deferredSince: deferredSince) {
                if isCancelled() { throw CancellationError() }
                Thread.sleep(forTimeInterval: 0.015)
            }
            if isCancelled() { throw CancellationError() }
        }
        try validateMetadataSource(file)
        let metadata = file.metadataSnapshot
        let isVideo = isVideoExtension(file.url.pathExtension)
        let isAudio = isAudioExtension(file.url.pathExtension)
        let isText = isTextExtension(file.url.pathExtension)
        let info: MetadataExtractor.ScanInfo
        if isVideo || isAudio || isText {
            info = MetadataExtractor.ScanInfo()
        } else if let metadataReaderForTesting {
            info = try metadataReaderForTesting(file.url)
        } else {
            info = MetadataExtractor.scanInfo(for: file.url)
        }
        let videoInfo = isVideo
            ? VideoMetadataExtractor.scanInfo(for: file.url, isCancelled: isCancelled)
            : nil
        let audioInfo = isAudio
            ? AudioMetadataExtractor.scanInfo(for: file.url, isCancelled: isCancelled)
            : nil
        if isCancelled() { throw CancellationError() }
        try validateMetadataSource(file)
        if isCancelled() { throw CancellationError() }
        metadataIndex?.recordExtraction(for: file,
            succeeded: info.extractionSucceeded
                && (videoInfo?.extractionSucceeded ?? true)
                && (audioInfo?.extractionSucceeded ?? true))
        return PhotoFile(
            id: file.id,
            url: file.url,
            displayRelativePath: file.legacyPersistenceID,
            captureDate: info.captureDate ?? file.captureDate,
            captureDateEvidence: info.captureDateEvidence
                ?? (info.captureDate == nil ? file.captureDateEvidence : nil),
            cameraModel: info.cameraModel,
            lensModel: info.lensModel,
            filmSimulation: info.filmSimulation,
            aperture: info.aperture,
            shutterSpeed: info.shutterSpeed,
            iso: info.iso,
            mediaKind: isText ? .text : (isVideo ? .video : (isAudio ? .audio : .photo)),
            duration: videoInfo?.duration ?? audioInfo?.duration,
            videoDimensions: videoInfo?.dimensions,
            videoCodec: videoInfo?.codec,
            videoFrameRate: videoInfo?.frameRate,
            videoIsPlayable: videoInfo?.isPlayable ?? false,
            audioCodec: audioInfo?.codec,
            audioIsPlayable: audioInfo?.isPlayable ?? false,
            modificationDate: file.modificationDate,
            fileSize: file.fileSize,
            scannedIdentity: file.scannedIdentity,
            metadataIsLoaded: true,
            rating: metadata.rating,
            ratedAt: metadata.ratedAt,
            starRating: metadata.starRating,
            starsChangedAt: metadata.starsChangedAt,
            colorLabel: metadata.colorLabel,
            colorChangedAt: metadata.colorChangedAt,
            location: info.location ?? videoInfo?.location
        )
    }

    /// A cached physical-file record must never adopt metadata from a
    /// replacement at the same path. Synthetic/legacy records retain their
    /// existing identity-less API; production scans always capture identity.
    private static func validateMetadataSource(_ file: PhotoFile) throws {
        guard let expected = file.scannedIdentity else { return }
        let actual = try? FileOperationJournal.captureIdentity(at: file.url)
        guard let actual,
              FileOperationJournal.identitiesMatch(
                expected: expected,
                actual: actual,
                includeStatusChange: true
              ) else {
            logIdentityMismatch(file, expected: expected, actual: actual)
            throw ScanError.fileChangedDuringMetadataLoad
        }
    }

    /// Log only the failed boundary, never the normal per-file scan loop.
    /// Paths and exact filesystem metadata remain private in unified logging.
    private static func logIdentityMismatch(
        _ file: PhotoFile,
        expected: FileOperationJournal.FileIdentity?,
        actual: FileOperationJournal.FileIdentity?
    ) {
        logger.error(
            "Media identity mismatch at \(file.url.path, privacy: .private); expected \(String(reflecting: expected), privacy: .private); actual \(String(reflecting: actual), privacy: .private)"
        )
    }

    /// Fixed slots and at most eight workers, with no task per photo and no
    /// chunk imbalance when videos/RAWs take longer than JPEG headers.
    private final class MetadataSlots: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [PhotoItem?]
        private var next = 0
        private var claimed: [Bool]
        private var completed: Int
        private var firstError: Error?
        /// Files discovery already built from the metadata index.
        let loadedCount: Int

        init(_ items: [PhotoItem]) {
            claimed = items.map(\.primaryFile.metadataIsLoaded)
            values = items.map { $0.primaryFile.metadataIsLoaded ? $0 : nil }
            loadedCount = claimed.count { $0 }
            completed = loadedCount
        }

        func claim(prioritizing preferred: Int?, allowing: (Int) -> Bool) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard firstError == nil else { return nil }
            if let preferred, values.indices.contains(preferred), !claimed[preferred], allowing(preferred) {
                claimed[preferred] = true
                return preferred
            }
            while next < values.count, claimed[next] { next += 1 }
            guard next < values.count, allowing(next) else { return nil }
            claimed[next] = true
            defer { next += 1 }
            return next
        }

        var hasUnclaimedWork: Bool {
            lock.withLock {
                while next < values.count, claimed[next] { next += 1 }
                return firstError == nil && next < values.count
            }
        }

        func store(_ item: PhotoItem, at index: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            values[index] = item
            completed += 1
            return completed
        }

        func record(_ error: Error) {
            lock.lock()
            defer { lock.unlock() }
            if firstError == nil { firstError = error }
        }

        func finished() throws -> [PhotoItem] {
            lock.lock()
            defer { lock.unlock() }
            if let firstError { throw firstError }
            guard completed == values.count else { throw CancellationError() }
            return values.compactMap { $0 }
        }
    }

    private final class FileChunkResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [[PhotoFile]]
        private var firstError: Error?

        init(count: Int) {
            values = [[PhotoFile]](repeating: [], count: count)
        }

        func store(_ files: [PhotoFile], at index: Int) {
            lock.lock()
            values[index] = files
            lock.unlock()
        }

        func record(_ error: Error) {
            lock.lock()
            defer { lock.unlock() }
            if firstError == nil { firstError = error }
        }

        func flattened() throws -> [PhotoFile] {
            lock.lock()
            defer { lock.unlock() }
            if let firstError { throw firstError }
            return values.flatMap { $0 }
        }
    }

    /// Lossless, persistence-friendly path identity. Foundation `String`
    /// equality treats canonically equivalent Unicode spellings as equal,
    /// while a normalization-sensitive filesystem can store both. Percent-
    /// encoded URL paths remain ASCII and retain their exact filesystem bytes.
    static func fileSystemIdentityPath(for url: URL) -> String {
        url.path(percentEncoded: true)
    }

    /// The scanner's file URL for exact filesystem bytes: CoreFoundation's
    /// constructor, as `FileManager`'s enumerator uses. Swift's
    /// `URL(fileURLWithFileSystemRepresentation:)` leaves `;` unescaped where
    /// this writes `%3B`. File IDs, sidecar validation and nested-session keys
    /// all derive their spelling here so they cannot diverge again.
    static func scannerURL(fileSystemRepresentation path: UnsafePointer<CChar>, isDirectory: Bool) -> URL {
        NSURL(fileURLWithFileSystemRepresentation: path, isDirectory: isDirectory, relativeTo: nil) as URL
    }

    /// A path for display when its bytes aren't valid UTF-8, with each
    /// undecodable byte shown as U+FFFD; nil for every other path.
    ///
    /// Such names come from other systems, for example a Windows name with an
    /// unpaired UTF-16 surrogate on a FAT or exFAT card. macOS lists them but
    /// `lstat`/`opendir` refuse them (ENOENT, EINVAL), and HFS+ and FAT store
    /// new non-UTF-8 names as literal `%XX` text. Files never get a file ID:
    /// `URL.pathExtension` is empty for such paths, so discovery doesn't
    /// recognize them, and sidecar validation keeps refusing `%XX` escapes that
    /// aren't UTF-8. Discovery leaves out folders and media files with such a
    /// name and the review names them (`Inventory.leftOut`); every other
    /// unreadable folder still fails the scan. This names a folder that is
    /// opened itself, or one item when nothing else is there to review.
    static func displayPathIfNotUnicode(_ url: URL) -> String? {
        let encoded = Array(url.path(percentEncoded: true).utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(encoded.count)
        var index = 0
        while index < encoded.count {
            if encoded[index] == 0x25, index + 2 < encoded.count,
               let byte = UInt8(String(decoding: encoded[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                bytes.append(byte)
                index += 3
            } else {
                bytes.append(encoded[index])
                index += 1
            }
        }
        guard String(bytes: bytes, encoding: .utf8) == nil else { return nil }
        // A folder URL ends in `/`; `URL.path` drops it, and so does this.
        if bytes.count > 1, bytes.last == 0x2F { bytes.removeLast() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// `url` re-spelled as discovery would produce it, for IDs predicted from
    /// URLs that Louppe constructed itself (for example a rename target).
    static func scannerSpelledURL(_ url: URL) -> URL {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { scannerURL(fileSystemRepresentation: $0, isDirectory: url.hasDirectoryPath) }
        } ?? url
    }

    static func relativeFileIdentity(of url: URL, under root: URL) -> String {
        let path = fileSystemIdentityPath(for: url)
        let rootPath = fileSystemIdentityPath(for: root)
        if let relative = relativePath(path, under: rootPath) {
            return relative
        }
        // FileManager can enumerate the physical spelling of a path while a
        // user-selected root retains its logical spelling (for example
        // /tmp versus /private/tmp). Compare both resolved paths only as a
        // containment fallback; the returned name still comes from the
        // original percent-encoded filesystem path.
        let resolvedPath = fileSystemIdentityPath(
            for: url.resolvingSymlinksInPath()
        )
        let resolvedRootPath = fileSystemIdentityPath(
            for: root.resolvingSymlinksInPath()
        )
        if let relative = relativePath(
            resolvedPath,
            under: resolvedRootPath
        ) {
            return relative
        }
        return path.split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init)
            ?? path
    }

    fileprivate static func relativeDisplayPath(
        of url: URL,
        under root: URL
    ) -> String {
        let path = url.path
        let rootPath = root.path
        if let relative = relativePath(path, under: rootPath) {
            return relative
        }
        let resolvedPath = url.resolvingSymlinksInPath().path
        let resolvedRootPath = root.resolvingSymlinksInPath().path
        if let relative = relativePath(
            resolvedPath,
            under: resolvedRootPath
        ) {
            return relative
        }
        return url.lastPathComponent
    }

    private static func relativePath(
        _ path: String,
        under rootPath: String
    ) -> String? {
        let root = rootPath.trimmingCharacters(
            in: CharacterSet(charactersIn: "/")
        )
        let rootedPrefix = root.isEmpty ? "/" : "/\(root)/"
        if path.hasPrefix(rootedPrefix) {
            return String(path.dropFirst(rootedPrefix.count))
        }
        let absoluteRoot = root.isEmpty ? "/" : "/\(root)"
        if path.hasPrefix(absoluteRoot + "/") {
            return String(path.dropFirst(absoluteRoot.count + 1))
        }
        return nil
    }
}

#if LOUPPE_TEST_SEAMS
extension FolderScanner {
    /// Directory entries a listing reports after the real ones. APFS and exFAT
    /// refuse to create names that aren't UTF-8, so tests add them here.
    final class ExtraEntries: @unchecked Sendable {
        private let lock = NSLock()
        private var byFolder: [[UInt8]: [(name: [UInt8], type: Int32)]] = [:]

        func set(_ entries: [(name: [UInt8], type: Int32)], in folder: URL) {
            let path = folder.withUnsafeFileSystemRepresentation { path in
                path.flatMap { realpath($0, nil) }.map { resolved in
                    defer { free(resolved) }
                    return Array(UnsafeBufferPointer(start: resolved, count: strlen(resolved))).map(UInt8.init(bitPattern:))
                }
            }
            lock.withLock { byFolder[path ?? []] = entries }
        }

        func removeAll() { lock.withLock { byFolder = [:] } }

        fileprivate func entries(in folder: [UInt8]) -> [(name: [UInt8], type: Int32)] {
            lock.withLock { byFolder[folder] ?? [] }
        }
    }

    static let extraEntriesForTesting = ExtraEntries()
}
#endif

// MARK: - Discovery walk

extension FolderScanner {
    /// Bounded parallel, name-first folder walk for `discoverInventory`.
    ///
    /// FileManager's enumerator asks for every entry's attributes. On
    /// FSKit-mounted exFAT that bulk listing took 14–16 s for an archive whose
    /// names alone list in about half a second. This walk reads names with
    /// `readdir` and inspects only folders and recognized media files.
    ///
    /// Equivalence with `.skipsHiddenFiles`, `.skipsPackageDescendants` and
    /// the enumerator's URLs:
    /// - Hidden means a leading dot, `UF_HIDDEN`, or the Finder invisible bit.
    ///   APFS and HFS+ mirror that bit into `UF_HIDDEN`, so `lstat` decides.
    ///   Volumes that emulate extended attributes (exFAT, FAT) keep Finder
    ///   info only in a `._name` sibling; only entries with one are asked for
    ///   `isHiddenKey`. On any other filesystem every entry is asked.
    /// - A folder is a package only through a package-type extension or the
    ///   Finder bundle bit. `isPackageKey` is asked unless the folder has no
    ///   extension and, on an emulating volume, no `._name` sibling.
    /// - Symbolic links are never followed, including the root.
    /// - Unlike the enumerator, which fails on it, a folder whose name bytes
    ///   aren't UTF-8 is left out by name, never by error code: any other
    ///   folder that can't be read still fails the walk. A media file with
    ///   such a name is left out by name too.
    /// - URLs are the root's physical path (`F_GETPATH`, as the enumerator
    ///   resolves `/tmp` and letter case) plus exact on-disk name bytes, built
    ///   with CoreFoundation's constructor and a trailing slash for folders.
    /// - Output follows the enumerator's pre-order and each folder's on-disk
    ///   order, independent of worker timing.
    fileprivate final class DiscoveryWalk: @unchecked Sendable {
        enum Entry {
            case directory(URL, FileOperationJournal.FileIdentity, hasSessionSidecar: Bool)
            case file(URL, FileFacts)

            var url: URL {
                switch self {
                case .directory(let url, _, _), .file(let url, _): return url
                }
            }
        }

        private enum Child {
            case directory(Int)
            case file(Int)
        }

        private struct Node {
            let path: [UInt8]
            var included = false
            var url: URL?
            var identity: FileOperationJournal.FileIdentity?
            var children: [Child] = []
            var hasSessionSidecar = false
        }

        private struct FileResult {
            let url: URL
            let facts: FileFacts
        }

        private struct ListedEntry {
            let path: [UInt8]
            let url: URL
            var appleDoubleSibling = false
        }

        /// A directory to inspect and list, or a batch of media files to stat.
        private enum Work {
            case directory(index: Int, entry: ListedEntry, parentDevice: dev_t)
            case files(slots: [(slot: Int, entry: ListedEntry)], parentDevice: dev_t)
        }

        private struct Listing {
            var directories: [ListedEntry] = []
            var files: [ListedEntry] = []
            /// Visible children in on-disk order, for building `Node.children`.
            var order: [(isDirectory: Bool, index: Int)] = []
            /// Visible files, links and other non-folder entries of any kind.
            var visibleNonDirectoryCount = 0
            /// The exact sidecar name was listed (hidden; never a child).
            var hasSessionSidecar = false
            var leftOut = LeftOutPaths()

            func keepingFiles(named names: Set<String>) -> Listing {
                var kept = Listing()
                kept.files = files.filter { names.contains(String(decoding: $0.path.lastComponent, as: UTF8.self)) }
                kept.order = kept.files.indices.map { (false, $0) }
                return kept
            }

            var visibleChildren: [(name: String, isDirectory: Bool)] {
                (directories.map(\.path) + leftOut.folders.first).map { (String(decoding: $0.lastComponent, as: UTF8.self), true) }
                    + Array(repeating: ("", false), count: visibleNonDirectoryCount)
            }
        }

        /// Folders and media files left out because their name isn't UTF-8.
        struct LeftOutPaths {
            /// The first paths in byte order, whichever worker found them.
            struct Kind {
                private(set) var first: [[UInt8]] = []
                private(set) var count = 0

                mutating func add(_ path: [UInt8]) {
                    count += 1
                    keep(path)
                }

                mutating func add(_ other: Kind) {
                    count += other.count
                    other.first.forEach { keep($0) }
                }

                private mutating func keep(_ path: [UInt8]) {
                    let index = first.firstIndex { path.lexicographicallyPrecedes($0) } ?? first.count
                    guard index < LeftOutItems.Names.limit else { return }
                    first.insert(path, at: index)
                    if first.count > LeftOutItems.Names.limit { first.removeLast() }
                }
            }

            var folders = Kind()
            var files = Kind()
        }

        /// Where a volume keeps the Finder flags that `lstat` cannot see.
        private enum FinderInfoStorage {
            /// APFS and HFS+ report the invisible bit as `UF_HIDDEN`.
            case invisibleBitInFileFlags
            /// Emulated extended attributes: only in a `._name` sibling.
            case appleDoubleSibling
            /// Anything else: ask Foundation for every entry.
            case unknown
        }

        private struct Volume {
            let root: URL?
            /// `root.standardizedFileURL.path`, as `captureIdentity` stores it.
            let rootPath: String?
            let uuid: String?
            let finderInfo: FinderInfoStorage
        }

        static let maximumWorkers = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))
        private static let sessionSidecarName = Array(SessionConstants.sidecarName.utf8)
        private static let filesPerBatch = 64
        private static let progressInterval: TimeInterval = 0.02

        private let root: URL
        private let workerCount: Int
        private let workerQoS: DispatchQoS.QoSClass
        private let condition = NSCondition()
        // Guarded by `condition`.
        private var nodes: [Node] = []
        private var fileResults: [FileResult?] = []
        private var pending: [Work] = []
        private var activeUnits = 0
        private var liveWorkers = 0
        private var stopping = false
        private var discoveredFiles = 0
        private var failures: [(path: [UInt8], error: Error)] = []
        private var leftOut = LeftOutPaths()
        // Guarded by `volumeLock`.
        private let volumeLock = NSLock()
        private var volumes: [dev_t: Volume] = [:]

        init(root: URL, workers: Int = maximumWorkers, qos: DispatchQoS.QoSClass = .userInitiated) {
            self.root = root
            workerCount = min(Self.maximumWorkers, max(1, workers))
            workerQoS = qos
        }

        // MARK: Coordinator

        /// Lists the root on the calling thread, then lets bounded workers
        /// finish the tree. The calling thread alone polls `isCancelled` and
        /// reports progress, so neither closure escapes to a worker.
        /// `onlyNames` keeps those files of the root and no folder at all.
        func run(onlyNames: Set<String>? = nil, isCancelled: @Sendable () -> Bool, progress: (Int) -> Void) throws {
            let rootPath = try openRoot()
            var rootInfo = stat()
            guard Self.lstat(rootPath, &rootInfo) == 0 else {
                throw ScanError.unreadableFolder(root, Self.readError(errno, url: root))
            }
            nodes.append(Node(path: rootPath, included: true))
            let rootListing: Listing
            do {
                rootListing = try list(directory: rootPath, isCancelled: isCancelled)
            } catch let failure as ListingFailure {
                // FileManager reports root failures with the caller's URL.
                throw ScanError.unreadableFolder(root, failure.error)
            }
            if isCancelled() { throw CancellationError() }
            condition.lock()
            schedule(onlyNames.map(rootListing.keepingFiles) ?? rootListing, into: 0, device: rootInfo.st_dev)
            let workers = workerCount
            liveWorkers = workers
            condition.unlock()
            for _ in 0..<workers {
                DispatchQueue.global(qos: workerQoS).async { self.workerLoop() }
            }

            var reported = 0
            var cancelled = false
            condition.lock()
            while liveWorkers > 0 {
                _ = condition.wait(until: Date(timeIntervalSinceNow: Self.progressInterval))
                let count = discoveredFiles
                condition.unlock()
                if !cancelled, isCancelled() {
                    cancelled = true
                    condition.lock()
                    stopping = true
                    condition.broadcast()
                    condition.unlock()
                }
                let milestone = count - count % 25
                if milestone > reported {
                    reported = milestone
                    progress(milestone)
                }
                condition.lock()
            }
            // With several failures, report the first by path so the message
            // does not depend on worker timing.
            let failure = failures.min { $0.path.lexicographicallyPrecedes($1.path) }?.error
            condition.unlock()
            if cancelled || isCancelled() { throw CancellationError() }
            if let failure { throw failure }
        }

        /// Visits included folders and files in the enumerator's pre-order.
        func assemble(isCancelled: @Sendable () -> Bool, _ visit: (Entry) throws -> Void) throws {
            condition.lock()
            let nodes = self.nodes
            let files = self.fileResults
            condition.unlock()
            var stack: [(node: Int, next: Int)] = [(0, 0)]
            while let top = stack.last {
                let children = nodes[top.node].children
                guard top.next < children.count else {
                    stack.removeLast()
                    continue
                }
                stack[stack.count - 1].next += 1
                switch children[top.next] {
                case .directory(let index):
                    let node = nodes[index]
                    guard node.included, let url = node.url, let identity = node.identity else { continue }
                    if isCancelled() { throw CancellationError() }
                    try visit(.directory(url, identity, hasSessionSidecar: node.hasSessionSidecar))
                    stack.append((index, 0))
                case .file(let slot):
                    guard let result = files[slot] else { continue }
                    if isCancelled() { throw CancellationError() }
                    try visit(.file(result.url, result.facts))
                }
            }
        }

        /// What was left out of included folders.
        func leftOutPaths() -> LeftOutPaths {
            condition.lock()
            defer { condition.unlock() }
            return leftOut
        }

        /// The same, with paths for display relative to the root.
        func displayNames(of paths: LeftOutPaths) -> LeftOutItems {
            condition.lock()
            defer { condition.unlock() }
            let prefix = nodes.first.map { $0.path.last == 47 ? $0.path.count : $0.path.count + 1 } ?? 0
            func names(_ kind: LeftOutPaths.Kind) -> LeftOutItems.Names {
                .init(first: kind.first.map { String(decoding: $0.dropFirst(prefix), as: UTF8.self) }, count: kind.count)
            }
            return LeftOutItems(folders: names(paths.folders), files: names(paths.files))
        }

        /// The enumerator lists the root's physical path: `/tmp` becomes
        /// `/private/tmp` and a differently cased spelling takes the on-disk
        /// case. A symbolic-link root is not followed.
        private func openRoot() throws -> [UInt8] {
            let descriptor = root.withUnsafeFileSystemRepresentation { path in
                path.map { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
            }
            guard descriptor >= 0 else {
                throw ScanError.unreadableFolder(root, Self.readError(errno, url: root))
            }
            defer { close(descriptor) }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else {
                throw ScanError.unreadableFolder(root, Self.readError(errno, url: root))
            }
            return buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        }

        // MARK: Workers

        private func workerLoop() {
            while let work = take() {
                let outcome: Result<Void, Error>
                let path: [UInt8]
                switch work {
                case .directory(let index, let entry, let parentDevice):
                    path = entry.path
                    outcome = Result { try visitDirectory(index: index, entry: entry, parentDevice: parentDevice) }
                case .files(let slots, let parentDevice):
                    path = slots.first?.entry.path ?? []
                    outcome = Result { try statFiles(slots, parentDevice: parentDevice) }
                }
                condition.lock()
                if case .failure(let error) = outcome, !(error is CancellationError) {
                    failures.append((path, error))
                    stopping = true
                }
                activeUnits -= 1
                condition.broadcast()
                condition.unlock()
            }
            condition.lock()
            liveWorkers -= 1
            condition.broadcast()
            condition.unlock()
        }

        private func take() -> Work? {
            condition.lock()
            defer { condition.unlock() }
            while pending.isEmpty, activeUnits > 0, !stopping {
                condition.wait()
            }
            guard !stopping, let work = pending.popLast() else {
                condition.broadcast()
                return nil
            }
            activeUnits += 1
            return work
        }

        private var shouldStop: Bool {
            condition.lock()
            defer { condition.unlock() }
            return stopping
        }

        private func visitDirectory(index: Int, entry: ListedEntry, parentDevice: dev_t) throws {
            let path = entry.path
            let url = entry.url
            var info = stat()
            guard Self.lstat(path, &info) == 0 else {
                throw Self.entryFailure(errno, path: path)
            }
            // Replaced by a link or file since listing: the enumerator would
            // not have descended either.
            guard info.st_mode & S_IFMT == S_IFDIR,
                  info.st_flags & UInt32(UF_HIDDEN) == 0 else { return }
            let name = String(decoding: path.lastComponent, as: UTF8.self)
            if isAppManagedCacheFolder(name: name, visibleChildren: nil) { return }
            let volume = self.volume(for: info.st_dev, url: url)
            // A mount point's Finder info belongs to the mounted volume.
            let finderInfoUnknown = info.st_dev != parentDevice
                || Self.mayHaveHiddenFinderInfo(entry, on: volume)
            var keys: Set<URLResourceKey> = []
            if finderInfoUnknown || volume.finderInfo == .invisibleBitInFileFlags
                || entry.appleDoubleSibling || path.lastComponent.contains(46) {
                keys.insert(.isPackageKey)
            }
            if finderInfoUnknown { keys.insert(.isHiddenKey) }
            if !keys.isEmpty {
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isPackage == true || values?.isHidden == true { return }
            }
            let identity = try Self.identity(from: info, url: url, volume: volume)
            let listing: Listing
            do {
                listing = try list(directory: path, isCancelled: { self.shouldStop })
            } catch let failure as ListingFailure {
                throw ScanError.unreadableFolder(Self.url(path, isDirectory: false), failure.error)
            }
            if name.caseInsensitiveCompare("CaptureOne") == .orderedSame,
               isAppManagedCacheFolder(name: name, visibleChildren: listing.visibleChildren) {
                return
            }
            condition.lock()
            nodes[index].included = true
            nodes[index].url = url
            nodes[index].identity = identity
            schedule(listing, into: index, device: info.st_dev)
            condition.unlock()
        }

        /// Records a listed folder's children and queues their work. Called
        /// with `condition` held.
        private func schedule(_ listing: Listing, into parent: Int, device: dev_t) {
            var directoryNodes: [Int] = []
            directoryNodes.reserveCapacity(listing.directories.count)
            for directory in listing.directories {
                directoryNodes.append(nodes.count)
                nodes.append(Node(path: directory.path))
            }
            let firstSlot = fileResults.count
            fileResults.append(contentsOf: repeatElement(nil, count: listing.files.count))
            nodes[parent].hasSessionSidecar = listing.hasSessionSidecar
            leftOut.folders.add(listing.leftOut.folders)
            leftOut.files.add(listing.leftOut.files)
            nodes[parent].children = listing.order.map { entry in
                entry.isDirectory ? .directory(directoryNodes[entry.index]) : .file(firstSlot + entry.index)
            }
            var batchStart = 0
            while batchStart < listing.files.count {
                let end = min(batchStart + Self.filesPerBatch, listing.files.count)
                pending.append(.files(slots: (batchStart..<end).map { (firstSlot + $0, listing.files[$0]) },
                                      parentDevice: device))
                batchStart = end
            }
            // Folders are queued last so workers take them first (LIFO): the
            // walk stays wide while file batches fill idle workers.
            for (offset, directory) in listing.directories.enumerated().reversed() {
                pending.append(.directory(index: directoryNodes[offset], entry: directory, parentDevice: device))
            }
            condition.broadcast()
        }

        private func statFiles(_ slots: [(slot: Int, entry: ListedEntry)], parentDevice: dev_t) throws {
            var results: [(Int, FileResult)] = []
            results.reserveCapacity(slots.count)
            for (slot, entry) in slots {
                if shouldStop { throw CancellationError() }
                var info = stat()
                guard Self.lstat(entry.path, &info) == 0 else {
                    let code = errno
                    if code == EACCES || code == EPERM { throw Self.entryFailure(code, path: entry.path) }
                    throw ScanError.filesChangedDuringScan
                }
                guard info.st_mode & S_IFMT == S_IFREG,
                      info.st_flags & UInt32(UF_HIDDEN) == 0 else { continue }
                let volume = self.volume(for: info.st_dev, url: entry.url)
                // Only Finder info that `lstat` cannot see needs Foundation.
                // Later identity barriers use their own per-pass volume lookup.
                if info.st_dev != parentDevice || Self.mayHaveHiddenFinderInfo(entry, on: volume),
                   (try? entry.url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true {
                    continue
                }
                guard let identity = try? Self.identity(from: info, url: entry.url, volume: volume) else {
                    throw ScanError.filesChangedDuringScan
                }
                results.append((slot, FileResult(url: entry.url, facts: Self.facts(for: entry.url, identity: identity))))
            }
            condition.lock()
            for (slot, result) in results { fileResults[slot] = result }
            discoveredFiles += results.count
            condition.unlock()
        }

        /// The identity `captureIdentity(at:)` would return, from the `lstat`
        /// the walk already made. Without known volume facts it asks
        /// `captureIdentity` itself, which looks them up.
        private static func identity(from info: stat, url: URL, volume: Volume) throws -> FileOperationJournal.FileIdentity {
            guard let rootPath = volume.rootPath, volume.root != nil else {
                return try FileOperationJournal.captureIdentity(at: url)
            }
            return FileOperationJournal.identity(from: info, volumeRootPath: rootPath, volumeUUIDString: volume.uuid)
        }

        /// Whether a Finder invisible bit could hide this entry without
        /// showing in `st_flags`.
        private static func mayHaveHiddenFinderInfo(_ entry: ListedEntry, on volume: Volume) -> Bool {
            switch volume.finderInfo {
            case .invisibleBitInFileFlags: return false
            case .appleDoubleSibling: return entry.appleDoubleSibling
            case .unknown: return true
            }
        }

        /// FileFacts come from the identity's own `lstat`, converted exactly
        /// as Foundation converts `timespec` values for resource keys. A zero
        /// timestamp may mean the filesystem lacks that field, so those rare
        /// files ask Foundation directly.
        private static func facts(for url: URL, identity: FileOperationJournal.FileIdentity) -> FileFacts {
            let zero = FileOperationJournal.FileIdentity.Timestamp(seconds: 0, nanoseconds: 0)
            if identity.birthTime ?? zero == zero || identity.modificationTime ?? zero == zero {
                let values = try? url.resourceValues(
                    forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
                return FileFacts(size: Int64(values?.fileSize ?? Int(identity.logicalSize ?? 0)),
                                 creationDate: values?.creationDate,
                                 modificationDate: values?.contentModificationDate, identity: identity)
            }
            return FileFacts(size: identity.logicalSize ?? 0,
                             creationDate: identity.birthTime.map(date),
                             modificationDate: identity.modificationTime.map(date),
                             identity: identity)
        }

        /// Matches Foundation's resource-value dates bit for bit (verified
        /// against random nanosecond timestamps on APFS and exFAT).
        static func date(_ time: FileOperationJournal.FileIdentity.Timestamp) -> Date {
            Date(timeIntervalSinceReferenceDate:
                (Double(time.seconds) - Date.timeIntervalBetween1970AndReferenceDate)
                    + 1.0e-9 * Double(time.nanoseconds))
        }

        // MARK: Listing

        private struct ListingFailure: Error {
            let error: NSError
        }

        /// Reads one folder's names. Leading-dot names are hidden; other
        /// hiding needs `lstat` or Finder info and is checked per child.
        private func list(directory path: [UInt8], isCancelled: () -> Bool) throws -> Listing {
            let descriptor = Self.withCPath(path) { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else {
                throw ListingFailure(error: Self.readError(errno, url: Self.url(path, isDirectory: false)))
            }
            guard let stream = fdopendir(descriptor) else {
                let code = errno
                close(descriptor)
                throw ListingFailure(error: Self.readError(code, url: Self.url(path, isDirectory: false)))
            }
            defer { closedir(stream) }
            var listing = Listing()
            var appleDoubleNames = Set<String>()
            var count = 0
            #if LOUPPE_TEST_SEAMS
            var extraEntries = FolderScanner.extraEntriesForTesting.entries(in: path)
            #endif
            while true {
                errno = 0
                var listed = readdir(stream).map { (name: Self.name(of: $0), type: Int32($0.pointee.d_type)) }
                if listed == nil, errno != 0 {
                    throw ListingFailure(error: Self.readError(errno, url: Self.url(path, isDirectory: false)))
                }
                #if LOUPPE_TEST_SEAMS
                if listed == nil { listed = extraEntries.popLast() }
                #endif
                guard let (name, listedType) = listed else { break }
                count += 1
                // Frequent enough for slow network listings; the check is a flag read.
                if count % 32 == 0, isCancelled() { throw CancellationError() }
                guard let first = name.first else { continue }
                if first == 46 { // "."
                    if name.count > 2, name[1] == 95 { // "._"
                        appleDoubleNames.insert(Self.foldedName(name.dropFirst(2)))
                    } else if name.elementsEqual(Self.sessionSidecarName) {
                        // Recorded by name only; the merge reader opens it.
                        listing.hasSessionSidecar = true
                    }
                    continue
                }
                let childPath = path.appendingComponent(name)
                var type = listedType
                if type == DT_UNKNOWN {
                    var info = stat()
                    // Never classify an uninspected entry: it could be a
                    // folder of originals. Only a vanished unrecognized name
                    // is safe to skip; the rest fails visibly, as before.
                    guard Self.lstat(childPath, &info) == 0 else {
                        let code = errno
                        if code == EACCES || code == EPERM { throw Self.entryFailure(code, path: childPath) }
                        // It may be a folder of originals, whatever its extension.
                        if !Self.isUnicode(name) {
                            listing.leftOut.folders.add(childPath)
                            continue
                        }
                        let ext = String(decoding: childPath.lastComponent, as: UTF8.self)
                        if code == ENOENT, !isRecognizedExtension((ext as NSString).pathExtension.lowercased()) {
                            continue
                        }
                        throw ScanError.filesChangedDuringScan
                    }
                    switch info.st_mode & S_IFMT {
                    case S_IFDIR: type = DT_DIR
                    case S_IFREG: type = DT_REG
                    default: type = DT_LNK
                    }
                }
                if type == DT_DIR {
                    guard Self.isUnicode(name) else {
                        let folder = String(decoding: name, as: UTF8.self)
                        if !isAppManagedCacheFolder(name: folder, visibleChildren: nil) { listing.leftOut.folders.add(childPath) }
                        continue
                    }
                    listing.order.append((true, listing.directories.count))
                    listing.directories.append(ListedEntry(path: childPath, url: Self.url(childPath, isDirectory: true)))
                    continue
                }
                listing.visibleNonDirectoryCount += 1
                guard type == DT_REG else { continue }
                let url = Self.url(childPath, isDirectory: false)
                let ext = url.pathExtension
                guard isRecognizedExtension(ext.lowercased()) else {
                    if ext.isEmpty, Self.isMediaNameNotUnicode(name) { listing.leftOut.files.add(childPath) }
                    continue
                }
                listing.order.append((false, listing.files.count))
                listing.files.append(ListedEntry(path: childPath, url: url))
            }
            if !appleDoubleNames.isEmpty {
                for index in listing.directories.indices
                where appleDoubleNames.contains(Self.foldedName(listing.directories[index].path.lastComponent)) {
                    listing.directories[index].appleDoubleSibling = true
                }
                for index in listing.files.indices
                where appleDoubleNames.contains(Self.foldedName(listing.files[index].path.lastComponent)) {
                    listing.files[index].appleDoubleSibling = true
                }
            }
            return listing
        }

        // MARK: Volumes

        /// One volume and capability lookup per device, shared by folders and
        /// files. A device number names one mounted volume during the walk.
        private func volume(for device: dev_t, url: URL) -> Volume {
            volumeLock.lock()
            if let known = volumes[device] {
                volumeLock.unlock()
                return known
            }
            volumeLock.unlock()
            let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey])
            let volume = Volume(root: values?.volume, rootPath: values?.volume?.standardizedFileURL.path,
                                uuid: values?.volumeUUIDString, finderInfo: Self.finderInfoStorage(at: url))
            // A failed lookup is not cached; captureIdentity then performs its
            // own per-entry fallback exactly as before.
            guard values?.volume != nil else { return volume }
            volumeLock.lock()
            defer { volumeLock.unlock() }
            if let known = volumes[device] { return known }
            volumes[device] = volume
            return volume
        }

        private static func finderInfoStorage(at url: URL) -> FinderInfoStorage {
            var fileSystem = statfs()
            let typeName: String? = url.withUnsafeFileSystemRepresentation { path in
                guard let path, statfs(path, &fileSystem) == 0 else { return nil }
                return withUnsafeBytes(of: fileSystem.f_fstypename) { bytes in
                    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
            }
            if typeName == "apfs" || typeName == "hfs" { return .invisibleBitInFileFlags }
            var request = attrlist()
            request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
            struct Reply {
                var length: UInt32
                var capabilities: vol_capabilities_attr_t
            }
            var reply = Reply(length: 0, capabilities: vol_capabilities_attr_t())
            let status = url.withUnsafeFileSystemRepresentation { path in
                path.map { getattrlist($0, &request, &reply, MemoryLayout<Reply>.size, 0) } ?? -1
            }
            guard status == 0 else { return .unknown }
            let flag = UInt32(VOL_CAP_INT_EXTENDED_ATTR)
            let offset = Int(VOL_CAPABILITIES_INTERFACES) * MemoryLayout<UInt32>.size
            let valid = withUnsafeBytes(of: reply.capabilities.valid) { $0.load(fromByteOffset: offset, as: UInt32.self) }
            let native = withUnsafeBytes(of: reply.capabilities.capabilities) { $0.load(fromByteOffset: offset, as: UInt32.self) }
            return valid & flag != 0 && native & flag == 0 ? .appleDoubleSibling : .unknown
        }

        // MARK: Paths and errors

        private static func name(of entry: UnsafeMutablePointer<dirent>) -> [UInt8] {
            let length = Int(entry.pointee.d_namlen)
            return withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(length)) }
        }

        private static func isUnicode(_ name: [UInt8]) -> Bool {
            String(bytes: name, encoding: .utf8) != nil
        }

        /// A photo, video or audio file whose name isn't UTF-8, or a file whose
        /// extension itself isn't, since that could be one. Text files don't
        /// count. `URL.pathExtension` is empty for such a name, so this reads bytes.
        private static func isMediaNameNotUnicode(_ name: [UInt8]) -> Bool {
            guard let dot = name.lastIndex(of: 46) else { return false }
            guard let ext = String(bytes: name[(dot + 1)...], encoding: .utf8)?.lowercased() else { return true }
            return isRecognizedExtension(ext) && !isTextExtension(ext) && !isUnicode(name)
        }

        /// Conservative name match for AppleDouble siblings: case and Unicode
        /// normalization differences only add a query, never skip one.
        private static func foldedName(_ bytes: ArraySlice<UInt8>) -> String {
            String(decoding: bytes, as: UTF8.self).decomposedStringWithCanonicalMapping.lowercased()
        }

        /// The enumerator's spelling (`FolderScanner.scannerURL`), which owns file IDs.
        static func url(_ path: [UInt8], isDirectory: Bool) -> URL {
            withCPath(path) { FolderScanner.scannerURL(fileSystemRepresentation: $0, isDirectory: isDirectory) }
        }

        private static func lstat(_ path: [UInt8], _ info: inout stat) -> Int32 {
            withCPath(path) { Darwin.lstat($0, &info) }
        }

        private static func withCPath<T>(_ path: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
            var terminated = path
            terminated.append(0)
            return terminated.withUnsafeBufferPointer { buffer in
                buffer.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) }
            }
        }

        /// The same Cocoa error FileManager's enumerator reports.
        static func readError(_ code: Int32, url: URL) -> NSError {
            let cocoaCode: Int
            switch code {
            case ENOENT: cocoaCode = NSFileReadNoSuchFileError
            case EACCES, EPERM: cocoaCode = NSFileReadNoPermissionError
            default: cocoaCode = NSFileReadUnknownError
            }
            return NSError(domain: NSCocoaErrorDomain, code: cocoaCode, userInfo: [
                NSFilePathErrorKey: url.path,
                NSURLErrorKey: url,
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(code)),
            ])
        }

        /// A child that cannot be inspected. Permission errors belong to the
        /// unsearchable parent folder, as the enumerator reports them; a
        /// vanished child is reported like a failed descent.
        private static func entryFailure(_ code: Int32, path: [UInt8]) -> Error {
            let reported = url(code == EACCES || code == EPERM ? path.dropLastComponent : path, isDirectory: false)
            return ScanError.unreadableFolder(reported, readError(code, url: reported))
        }
    }
}

private extension Array where Element == UInt8 {
    var lastComponent: ArraySlice<UInt8> {
        let start = lastIndex(of: 47).map { $0 + 1 } ?? startIndex
        return self[start...]
    }

    var dropLastComponent: [UInt8] {
        guard let slash = lastIndex(of: 47) else { return [] }
        return slash == startIndex ? [47] : Array(self[..<slash])
    }

    func appendingComponent(_ name: [UInt8]) -> [UInt8] {
        var path = self
        if path.last != 47 { path.append(47) }
        path.append(contentsOf: name)
        return path
    }
}
