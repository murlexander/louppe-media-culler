import Foundation
import Darwin
import OSLog

/// Recursively discovers photos in a folder and turns them into `PhotoItem`s:
/// pairs RAW+JPEG shots, reads capture dates, and sorts chronologically.
/// Pure file-system work with no UI state — safe to run on any thread.
enum FolderScanner {
    static let logger = Logger(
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

    struct FileFacts: Sendable {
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
    /// once and runs `lstat` only for folders and recognized media files. It
    /// spells URLs and orders entries as FileManager's enumerator does, because
    /// saved decisions key on them. App-managed cache folders
    /// (`isAppManagedCacheFolder`) are skipped and folders whose name isn't
    /// valid UTF-8 are left out (`leftOut`).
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
            facts.append(FileFacts(size: entry.identity.logicalSize ?? 0,
                creationDate: entry.identity.birthTime.map(DiscoveryWalk.date),
                modificationDate: entry.identity.modificationTime.map(DiscoveryWalk.date),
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

    /// One `lightweightFile` per candidate, in candidate order. Small inputs
    /// run on the calling thread.
    static func buildLightweightFiles(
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

    /// `PreparedSessionIndex` validates and caches this chronological order.
    /// Keep the scanner and UI comparator shared, including exact name/ID ties.
    static func sortItems(_ items: [PhotoItem]) -> [PhotoItem] {
        let defaultSort = PhotoSort()
        return items.sorted(by: defaultSort.areInOrder)
    }

    /// A hidden JPEG needs only facts already returned by folder enumeration.
    /// Its EXIF remains unopened until the user asks to review the files
    /// separately.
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
}
