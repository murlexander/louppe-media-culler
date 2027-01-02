import Darwin
import Foundation

extension FolderScanner {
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
    final class DiscoveryWalk: @unchecked Sendable {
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
                    // is safe to skip; the rest fails visibly.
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
            // own per-entry fallback.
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
