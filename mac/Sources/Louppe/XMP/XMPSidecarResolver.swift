import Foundation

struct XMPStemFamilyMember: Equatable, Sendable {
    let mediaPath: XMPExactFileSystemPath
    let mediaKind: MediaKind
    let metadata: XMPPublicationMetadata
    let sessionFileID: String?
    let sessionMetadata: PhotoFileMetadataSnapshot?
    let scannedIdentity: FileOperationJournal.FileIdentity?

    init(
        mediaURL: URL,
        mediaKind: MediaKind = .photo,
        metadata: XMPPublicationMetadata,
        sessionFileID: String? = nil,
        sessionMetadata: PhotoFileMetadataSnapshot? = nil,
        scannedIdentity: FileOperationJournal.FileIdentity? = nil
    ) throws {
        mediaPath = try XMPExactFileSystemPath(url: mediaURL)
        self.mediaKind = mediaKind
        self.metadata = metadata
        self.sessionFileID = sessionFileID
        self.sessionMetadata = sessionMetadata
        self.scannedIdentity = scannedIdentity
    }
}

extension PhotoItem {
    func xmpFamilyMembers(
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool? = nil,
        allowExternalLabelRemoval: Bool = false
    ) throws -> [XMPStemFamilyMember] {
        try individualFiles.map { file in
            let snapshot = file.metadataSnapshot
            return try XMPStemFamilyMember(
                mediaURL: file.url,
                mediaKind: file.mediaKind,
                metadata: XMPPublicationMetadata(
                    snapshot: snapshot,
                    profile: profile,
                    visibleDecisionKeywords: visibleDecisionKeywords,
                    allowExternalLabelRemoval: allowExternalLabelRemoval
                ),
                sessionFileID: file.id,
                sessionMetadata: snapshot,
                scannedIdentity: file.scannedIdentity
            )
        }
    }
}

struct XMPSidecarFamilyPlan: Equatable, Sendable {
    enum Disposition: Equatable, Sendable {
        case publish
        case unsupportedMedia
        case metadataConflict
        case filenameCollision
    }

    let members: [XMPStemFamilyMember]
    let canonicalSidecar: XMPExactFileSystemPath?
    /// Another application's packets, such as IMG_0001.NEF.xmp. Louppe may copy
    /// them but never writes its fields into them.
    let extensionQualifiedSidecars: [XMPExactFileSystemPath]
    /// Lightroom Classic 15+ may keep heavy edits in a separate `.acr` file. Louppe
    /// never reads, edits or transfers it, only warns about it.
    let excludedACRCompanions: [XMPExactFileSystemPath]
    let metadata: XMPPublicationMetadata?
    let disposition: Disposition
}

enum XMPSidecarResolver {
    enum Purpose {
        case publication
        case transferExisting
    }

    enum ResolverError: LocalizedError {
        case mediaFromDifferentDirectories
        case unreadableFilename(XMPExactFileSystemPath)

        var errorDescription: String? {
            switch self {
            case .mediaFromDifferentDirectories:
                return L10n.text("A sidecar family must be resolved within one directory.")
            case .unreadableFilename:
                return L10n.text("A filename is not valid UTF-8 and cannot be matched safely.")
            }
        }
    }

    /// Resolves members from any number of folders, one folder at a time.
    static func resolveFolders(
        of members: [XMPStemFamilyMember],
        isCancelled: () -> Bool = { false },
        resolveDirectory: ([XMPStemFamilyMember]) throws -> [XMPSidecarFamilyPlan]
    ) throws -> [XMPSidecarFamilyPlan] {
        var grouped: [XMPExactFileSystemPath: [XMPStemFamilyMember]] = [:]
        for (index, member) in members.enumerated() {
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            grouped[member.mediaPath.parent, default: []].append(member)
        }
        var families: [XMPSidecarFamilyPlan] = []
        for directory in grouped.keys.sorted(by: { $0.bytes.lexicographicallyPrecedes($1.bytes) }) {
            try checkCancellation(isCancelled)
            families.append(contentsOf: try resolveDirectory(grouped[directory] ?? []))
        }
        try checkCancellation(isCancelled)
        return families
    }

    /// `transferTargets` maps every selected media file. A shared packet may move
    /// only if all its possible owners move with it under unchanged names;
    /// publication ignores it.
    static func resolve(
        members: [XMPStemFamilyMember],
        purpose: Purpose = .publication,
        transferTargets: [XMPExactFileSystemPath: XMPExactFileSystemPath] = [:],
        isCancelled: () -> Bool = { false }
    ) throws -> [XMPSidecarFamilyPlan] {
        try checkCancellation(isCancelled)
        guard let directory = members.first?.mediaPath.parent else { return [] }
        let caseSensitive = try XMPFamilyMembership.caseSensitivity(in: directory)
        try checkCancellation(isCancelled)
        let enumerated = try FileManager.default.contentsOfDirectory(
            at: directory.url,
            includingPropertiesForKeys: nil,
            options: []
        )
        try checkCancellation(isCancelled)
        // Foundation may list /var as /private/var, so take only the exact
        // filenames and keep the caller's folder path.
        let entries: [XMPExactFileSystemPath] = try enumerated.enumerated().compactMap { index, url in
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            guard hasUnicodeName(url) else { return nil }
            let path = try XMPExactFileSystemPath(url: url)
            return try directory.appending(componentBytes: path.lastComponentBytes)
        }
        return try resolve(
            members: members,
            directoryEntries: entries,
            caseSensitiveNames: caseSensitive,
            requireLiveEntries: true,
            purpose: purpose,
            transferTargets: transferTargets,
            isCancelled: isCancelled
        )
    }

    /// macOS lists names another system wrote that aren't valid UTF-8 (a
    /// Windows name with an unpaired surrogate on FAT or exFAT) but can't open
    /// them. Scanned media and their packets always have UTF-8 names, so such
    /// an entry can own or share no packet here, and matching passes over it.
    private static func hasUnicodeName(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { $0.map { String(validatingCString: $0) != nil } ?? true }
    }

    static func resolve(
        members: [XMPStemFamilyMember],
        directoryEntries: [XMPExactFileSystemPath],
        caseSensitiveNames: Bool,
        requireLiveEntries: Bool = false,
        purpose: Purpose = .publication,
        transferTargets: [XMPExactFileSystemPath: XMPExactFileSystemPath] = [:],
        isCancelled: () -> Bool = { false }
    ) throws -> [XMPSidecarFamilyPlan] {
        try checkCancellation(isCancelled)
        guard let directory = members.first?.mediaPath.parent else { return [] }
        for (index, member) in members.enumerated() {
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            guard member.mediaPath.parent == directory else {
                throw ResolverError.mediaFromDifferentDirectories
            }
        }

        struct ParsedMember {
            let member: XMPStemFamilyMember
            let filename: String
            let stem: String
            let stemBytes: Data
            let familyKey: String
        }
        let parsed = try members.enumerated().map { index, member in
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            let filename = try decodedName(member.mediaPath)
            let stem = Filename.stem(filename)
            return ParsedMember(
                member: member,
                filename: filename,
                stem: stem,
                stemBytes: Filename.stem(
                    member.mediaPath.lastComponentBytes
                ),
                familyKey: Filename.key(
                    stem,
                    caseSensitive: caseSensitiveNames
                )
            )
        }
        // Index the listing once: looking through it per family is quadratic
        // in a folder with a packet for every photo.
        var xmpEntriesByKey: [String: Set<XMPExactFileSystemPath>] = [:]
        var acrEntriesByKey: [String: Set<XMPExactFileSystemPath>] = [:]
        // A canonical stem can itself be another media file's full name:
        // IMG.NEF.jpg must never adopt IMG.NEF.xmp from IMG.NEF.
        var mediaByFilename: [String: Set<XMPExactFileSystemPath>] = [:]
        var mediaByStem: [String: Set<XMPExactFileSystemPath>] = [:]
        for (index, path) in directoryEntries.enumerated() {
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            let entryName = try decodedName(path)
            let isXMP = hasExtension("xmp", entryName, caseSensitiveNames)
            let isACR = !isXMP
                && hasExtension("acr", entryName, caseSensitiveNames)
            if FolderScanner.isRecognizedExtension(path.url.pathExtension) {
                mediaByFilename[Filename.key(entryName, caseSensitive: caseSensitiveNames), default: []].insert(path)
                mediaByStem[Filename.key(Filename.stem(entryName), caseSensitive: caseSensitiveNames), default: []].insert(path)
            }
            guard isXMP || isACR else { continue }
            let key = Filename.key(
                entryName,
                caseSensitive: caseSensitiveNames
            )
            if isXMP {
                xmpEntriesByKey[key, default: []].insert(path)
            } else {
                acrEntriesByKey[key, default: []].insert(path)
            }
        }

        /// Entries matching any candidate spelling, ordered by exact bytes.
        func matchedEntries(
            for candidateNames: Set<String>,
            in index: [String: Set<XMPExactFileSystemPath>]
        ) -> [XMPExactFileSystemPath] {
            var matches: Set<XMPExactFileSystemPath> = []
            for candidate in candidateNames {
                let key = Filename.key(
                    candidate,
                    caseSensitive: caseSensitiveNames
                )
                if let entries = index[key] { matches.formUnion(entries) }
            }
            return matches.sorted {
                $0.bytes.lexicographicallyPrecedes($1.bytes)
            }
        }

        let reviewedPaths = Set(members.map(\.mediaPath))
        func sharedPacketCanTransfer(_ packet: XMPExactFileSystemPath) throws -> Bool {
            guard purpose == .transferExisting else { return false }
            let key = Filename.key(Filename.stem(try decodedName(packet)),
                                    caseSensitive: caseSensitiveNames)
            let owners = (mediaByStem[key] ?? []).union(mediaByFilename[key] ?? [])
            guard !owners.isEmpty, owners.isSubset(of: reviewedPaths) else { return false }
            var targetParents = Set<XMPExactFileSystemPath>()
            for (index, owner) in owners.enumerated() {
                if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
                guard let target = transferTargets[owner],
                      target.lastComponentBytes == owner.lastComponentBytes else { return false }
                if requireLiveEntries { try XMPFamilyMembership.requireRegular(owner) }
                targetParents.insert(target.parent)
            }
            return targetParents.count == 1
        }

        var groups: [String: [ParsedMember]] = [:]
        for (index, member) in parsed.enumerated() {
            if index.isMultiple(of: 32) { try checkCancellation(isCancelled) }
            groups[member.familyKey, default: []].append(member)
        }
        return try groups.keys.sorted().map { key in
            try checkCancellation(isCancelled)
            let group = groups[key]!.sorted {
                $0.member.mediaPath.bytes.lexicographicallyPrecedes(
                    $1.member.mediaPath.bytes
                )
            }
            let exactStemBytes = Set(group.map(\.stemBytes))
            let media = group.map(\.member)

            let canonicalNames = Set(group.flatMap {
                ["\($0.stem).xmp", "\($0.stem).XMP"]
            })
            let uniqueCanonical = matchedEntries(
                for: canonicalNames,
                in: xmpEntriesByKey
            )

            let qualifiedNames = Set(group.flatMap {
                ["\($0.filename).xmp", "\($0.filename).XMP"]
            })
            let qualifiedMatches = matchedEntries(
                for: qualifiedNames,
                in: xmpEntriesByKey
            )

            // Adobe doesn't document one spelling for every media type.
            let acrNames = Set(group.flatMap {
                [
                    "\($0.stem).acr", "\($0.stem).ACR",
                    "\($0.filename).acr", "\($0.filename).ACR",
                ]
            })
            let uniqueACRCompanions = matchedEntries(
                for: acrNames,
                in: acrEntriesByKey
            )

            let canonical: XMPExactFileSystemPath
            if let existing = uniqueCanonical.first {
                canonical = existing
            } else {
                let stemBytes = Filename.stem(
                    group[0].member.mediaPath.lastComponentBytes
                )
                canonical = try directory.appending(
                    componentBytes: stemBytes + Data(".xmp".utf8)
                )
            }

            let actualMedia = mediaByStem[key] ?? []
            let complete = actualMedia == Set(media.map(\.mediaPath))
            let safe = !requireLiveEntries || actualMedia.allSatisfy {
                (try? XMPFamilyMembership.requireRegular($0)) != nil
            }
            // Organize and Rename only move existing packets, so without a
            // canonical packet nothing can be lost. Publication always needs
            // the whole family, checked on disk.
            let canonicalOwnershipMatters = purpose == .publication || !uniqueCanonical.isEmpty
            let canonicalCollision = try canonicalOwnershipMatters
                && (!complete || !safe || exactStemBytes.count > 1 || uniqueCanonical.count > 1
                    || (mediaByFilename[key]?.isEmpty == false
                        && !(try sharedPacketCanTransfer(canonical))))
            // IMG.NEF.xmp is also canonical for IMG.NEF.jpg, including when
            // that possible owner was skipped by the scanner.
            let qualifiedCollision = try purpose == .transferExisting && qualifiedMatches.contains { packet in
                let packetStem = Filename.stem(try decodedName(packet))
                let owners = mediaByStem[Filename.key(packetStem, caseSensitive: caseSensitiveNames)]
                return try owners?.isEmpty == false && !sharedPacketCanTransfer(packet)
            }
            let metadataValues = Set(media.map(\.metadata))
            let disposition: XMPSidecarFamilyPlan.Disposition
            if media.contains(where: { $0.mediaKind != .photo }) {
                disposition = .unsupportedMedia
            } else if canonicalCollision || qualifiedCollision {
                disposition = .filenameCollision
            } else if metadataValues.count != 1 {
                disposition = .metadataConflict
            } else {
                disposition = .publish
            }
            return XMPSidecarFamilyPlan(
                members: media,
                // Report a unique existing packet even if the family can't be
                // published, because Export counts it. Only publication may
                // name a packet that doesn't exist yet.
                canonicalSidecar: purpose == .publication && disposition == .publish
                    ? canonical
                    : (uniqueCanonical.count == 1 ? uniqueCanonical[0] : nil),
                extensionQualifiedSidecars: qualifiedMatches,
                excludedACRCompanions: uniqueACRCompanions,
                metadata: disposition == .publish ? metadataValues.first : nil,
                disposition: disposition
            )
        }
    }

    static func checkCancellation(_ isCancelled: () -> Bool) throws {
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
    }

    private static func decodedName(
        _ path: XMPExactFileSystemPath
    ) throws -> String {
        guard let name = String(
            data: path.lastComponentBytes,
            encoding: .utf8
        ) else {
            throw ResolverError.unreadableFilename(path)
        }
        return name
    }

    /// On a case-sensitive volume only the two usual spellings count.
    private static func hasExtension(_ suffix: String, _ filename: String, _ caseSensitiveNames: Bool) -> Bool {
        caseSensitiveNames
            ? filename.hasSuffix(".\(suffix)") || filename.hasSuffix(".\(suffix.uppercased())")
            : filename.lowercased().hasSuffix(".\(suffix)")
    }
}
