import Foundation

/// RAW and JPEG files of one shot, shown together or separately.
extension FolderScanner {
    /// The folder part of a `fileSystemIdentityPath`.
    fileprivate static func parentIdentityPath(_ identityPath: String) -> Substring {
        identityPath[..<(identityPath.lastIndex(of: "/") ?? identityPath.startIndex)]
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

    /// Global pairing and lightweight items from the facts of the walk.
    /// `facts[i]` belongs to `files[i]`. Each file's path, extension and IDs
    /// are computed once; lightweight records are built in parallel into
    /// fixed slots, so the result never depends on worker timing.
    static func pairInventory(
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
        filenamePolicy: PairingFilenamePolicy
    ) -> [(primary: URL, paired: URL?)] {
        let candidates = files.map(PairingCandidate.init)
        return pairCandidates(candidates, pairingMode: pairingMode, filenamePolicy: filenamePolicy)
            .map { (files[$0.primary], $0.paired.map { files[$0] }) }
    }

    /// One file's pairing facts, computed once: the stable sort path and the
    /// classification that `pairFiles` and `lightweightFile` both use.
    struct PairingCandidate {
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
            mediaKind = FolderScanner.mediaKind(ofExtension: lowered)
            if mediaKind != .photo {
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
}
