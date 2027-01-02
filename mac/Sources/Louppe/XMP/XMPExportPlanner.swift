import Foundation

/// The export as confirmed; rating changes after this don't alter it.
struct XMPExportPreparationInput: Sendable {
    let sessionGeneration: UInt64
    let selectedItemCount: Int
    let selectedPhysicalFileCount: Int
    let selectedMediaPaths: Set<XMPExactFileSystemPath>
    /// The files of each selected item. See `skippingCrossFolderPair`.
    let selectedItemMediaPaths: [Set<XMPExactFileSystemPath>]
    let members: [XMPStemFamilyMember]

    init(
        selected: [PhotoItem],
        familyContextItems: [PhotoItem],
        sessionGeneration: UInt64 = 0,
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool
    ) throws {
        self.sessionGeneration = sessionGeneration
        selectedItemCount = selected.count
        selectedItemMediaPaths = try selected.map { item in
            try Set(item.individualFiles.map {
                try XMPExactFileSystemPath(url: $0.url)
            })
        }
        let selectedFiles = selected.flatMap(\.individualFiles)
        selectedPhysicalFileCount = selectedFiles.count
        selectedMediaPaths = Set(selectedItemMediaPaths.flatMap { $0 })
        members = try familyContextItems.flatMap {
            try $0.xmpFamilyMembers(
                profile: profile,
                visibleDecisionKeywords: visibleDecisionKeywords,
                allowExternalLabelRemoval: allowExternalLabelReplacement
            )
        }
    }
}

struct XMPExportApplicationPacket: Equatable, Sendable {
    let source: XMPExactFileSystemPath
    let ownerMediaPath: XMPExactFileSystemPath
    let identity: FileOperationJournal.FileIdentity
    let sourceDigest: Data
}

struct XMPExportPreparedFamily: Equatable, Sendable {
    let id: String
    let filenames: [String]
    let selectedMediaPaths: Set<XMPExactFileSystemPath>
    let allMediaPaths: Set<XMPExactFileSystemPath>
    var category: XMPPublicationCategory
    var message: String
    var changeCounts = XMPPublicationChangeCounts()
    let bestEffortFilenames: [String]
    let excludedACRCompanionCount: Int
    var canonicalSourceWasPresent = false
    var recognizedApplicationPacketCount = 0
    var canonicalSource: XMPExactFileSystemPath?
    var canonicalSourceIdentity: FileOperationJournal.FileIdentity?
    var canonicalSourceDigest: Data?
    var finalPacket: Data?
    var applicationPackets: [XMPExportApplicationPacket] = []
    var sameStemConflict: XMPSameStemConflictDescriptor?
    var membership: XMPFamilyMembership?

    var allFamilyMediaSelected: Bool {
        allMediaPaths.isSubset(of: selectedMediaPaths)
    }

    var recognizedSourcePacketCount: Int {
        (canonicalSourceWasPresent ? 1 : 0)
            + recognizedApplicationPacketCount
    }
}

struct XMPExportPreparedPlan: Equatable, Sendable {
    let selectedItemCount: Int
    let physicalFileCount: Int
    let families: [XMPExportPreparedFamily]

    var existingRecognizedPacketCount: Int {
        families.reduce(0) { $0 + $1.recognizedSourcePacketCount }
    }

    var familyByMediaPath: [XMPExactFileSystemPath: XMPExportPreparedFamily] {
        var result: [XMPExactFileSystemPath: XMPExportPreparedFamily] = [:]
        for family in families where family.category != .crossFolderPair {
            for path in family.selectedMediaPaths { result[path] = family }
        }
        return result
    }

    var changeCounts: XMPPublicationChangeCounts {
        families.reduce(XMPPublicationChangeCounts()) {
            $0 + $1.changeCounts
        }
    }

    var bestEffortFilenames: [String] {
        Array(Set(families.flatMap(\.bestEffortFilenames))).sorted()
    }

    var excludedACRCompanionCount: Int {
        families.reduce(0) { $0 + $1.excludedACRCompanionCount }
    }

    var applicationPacketCount: Int {
        families.reduce(0) { $0 + $1.applicationPackets.count }
    }

    var issueFamilies: [XMPExportPreparedFamily] {
        families.filter { !$0.category.canPublish }
    }

    var resolvableSameStemConflicts: [XMPSameStemConflictDescriptor] {
        families.compactMap(\.sameStemConflict).filter {
            $0.isStructurallyResolvable
        }
    }

    func count(_ category: XMPPublicationCategory) -> Int {
        families.count(where: { $0.category == category })
    }
}

enum XMPExportPlanner {
    enum PlannerError: LocalizedError {
        case ambiguousApplicationPacket(String)

        var errorDescription: String? {
            switch self {
            case .ambiguousApplicationPacket(let name):
                return L10n.text("Louppe could not associate \(name) with exactly one media file. Nothing was changed.")
            }
        }
    }

    static func inspectSources(
        selected: [PhotoItem],
        familyContextItems: [PhotoItem],
        resolveDirectory: ([XMPStemFamilyMember]) throws -> [XMPSidecarFamilyPlan] = {
            try XMPSidecarResolver.resolve(members: $0)
        }
    ) throws -> XMPExportSourceInspection {
        try Task.checkCancellation()
        var selectedPaths = Set<XMPExactFileSystemPath>()
        for (index, item) in selected.enumerated() {
            if index.isMultiple(of: 32) { try Task.checkCancellation() }
            for file in item.individualFiles {
                selectedPaths.insert(try XMPExactFileSystemPath(url: file.url))
            }
        }
        var recognizedPacketCount = 0
        var acrCompanions = Set<XMPExactFileSystemPath>()
        var caseSensitivity = VolumeCaseSensitivity()
        let members = try familyContextItems.enumerated().flatMap { index, item in
            if index.isMultiple(of: 32) { try Task.checkCancellation() }
            return try item.xmpFamilyMembers(profile: .universal, visibleDecisionKeywords: false)
        }
        for family in try XMPSidecarResolver.resolveFolders(of: members, resolveDirectory: resolveDirectory) {
            // The Export sheet runs this again on every change, so an abandoned
            // pass must stop.
            try Task.checkCancellation()
            guard family.members.contains(where: { selectedPaths.contains($0.mediaPath) }) else { continue }
            // Sidecars of video and audio are neither created nor transferred.
            guard family.disposition != .unsupportedMedia else { continue }
            if family.canonicalSidecar?.entryExists == true {
                recognizedPacketCount += 1
            }
            let caseSensitiveNames = try familyDirectory(family).map {
                try caseSensitivity.namesAreCaseSensitive(in: $0)
            } ?? true
            for packet in family.extensionQualifiedSidecars {
                try Task.checkCancellation()
                guard let owner = try applicationPacketOwner(
                    packet,
                    members: family.members,
                    caseSensitiveNames: caseSensitiveNames
                ), selectedPaths.contains(owner.mediaPath) else { continue }
                recognizedPacketCount += 1
            }
            for packet in family.excludedACRCompanions {
                try Task.checkCancellation()
                if acrCompanion(packet, belongsToAny: selectedPaths, among: family.members,
                                caseSensitiveNames: caseSensitiveNames) {
                    acrCompanions.insert(packet)
                }
            }
        }
        return XMPExportSourceInspection(
            recognizedPacketCount: recognizedPacketCount,
            excludedACRCompanionCount: acrCompanions.count
        )
    }

    static func prepare(
        selected: [PhotoItem],
        familyContextItems: [PhotoItem],
        sessionGeneration: UInt64 = 0,
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool
    ) async throws -> XMPExportPreparedPlan {
        try await prepare(XMPExportPreparationInput(
            selected: selected,
            familyContextItems: familyContextItems,
            sessionGeneration: sessionGeneration,
            profile: profile,
            visibleDecisionKeywords: visibleDecisionKeywords,
            allowExternalLabelReplacement: allowExternalLabelReplacement
        ))
    }

    static func prepare(
        _ input: XMPExportPreparationInput
    ) async throws -> XMPExportPreparedPlan {
        let selectedPaths = input.selectedMediaPaths
        let families = try XMPSidecarResolver.resolveFolders(of: input.members) {
            try XMPSidecarResolver.resolve(members: $0)
        }.filter { family in
            try Task.checkCancellation()
            return family.members.contains { selectedPaths.contains($0.mediaPath) }
        }

        let store = XMPMetadataStore()
        var preparedFamilies: [XMPExportPreparedFamily] = []
        var caseSensitivity = VolumeCaseSensitivity()
        preparedFamilies.reserveCapacity(families.count)
        for family in families {
            try Task.checkCancellation()
            let caseSensitiveNames = try familyDirectory(family).map {
                try caseSensitivity.namesAreCaseSensitive(in: $0)
            } ?? true
            preparedFamilies.append(try await prepareFamily(
                family, input: input, caseSensitiveNames: caseSensitiveNames, store: store
            ))
        }
        let familyIDBySelectedPath = Dictionary(
            preparedFamilies.flatMap { family in
                family.selectedMediaPaths.map { ($0, family.id) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let splitPairFamilyIDs = input.selectedItemMediaPaths.reduce(
            into: Set<String>()
        ) { result, itemPaths in
            let familyIDs = Set(itemPaths.compactMap {
                familyIDBySelectedPath[$0]
            })
            if familyIDs.count > 1 {
                result.formUnion(familyIDs)
            }
        }
        let resolvedByID = Dictionary(uniqueKeysWithValues: families.map { (familyID($0), $0) })
        let exportableFamilies = try preparedFamilies.map { family in
            if splitPairFamilyIDs.contains(family.id) { return family.skippingCrossFolderPair() }
            var family = family
            if family.category.canPublish || !family.applicationPackets.isEmpty,
               let resolved = resolvedByID[family.id] {
                family.membership = try XMPFamilyMembership(members: resolved.members,
                    applicationOwnerPaths: family.applicationPackets.map(\.ownerMediaPath))
            }
            return family
        }
        return XMPExportPreparedPlan(
            selectedItemCount: input.selectedItemCount,
            physicalFileCount: input.selectedPhysicalFileCount,
            families: exportableFamilies
        )
    }

    private static func prepareFamily(
        _ family: XMPSidecarFamilyPlan,
        input: XMPExportPreparationInput,
        caseSensitiveNames: Bool,
        store: XMPMetadataStore
    ) async throws -> XMPExportPreparedFamily {
        let selectedPaths = input.selectedMediaPaths
        let selectedMembers = family.members.filter { selectedPaths.contains($0.mediaPath) }
        let ownedPackets = try family.extensionQualifiedSidecars.compactMap { packet in
            try applicationPacketOwner(
                packet, members: family.members, caseSensitiveNames: caseSensitiveNames
            ).map { (packet: packet, owner: $0.mediaPath) }
        }.filter { selectedPaths.contains($0.owner) }
        var result = XMPExportPreparedFamily(
            id: familyID(family),
            filenames: family.members.map(\.mediaPath.url.lastPathComponent).sorted(),
            selectedMediaPaths: Set(selectedMembers.map(\.mediaPath)),
            allMediaPaths: Set(family.members.map(\.mediaPath)),
            category: .unsupportedMedia,
            message: L10n.text("Video and audio media export without XMP."),
            bestEffortFilenames: XMPPublicationPlanner.bestEffortFilenames(of: selectedMembers),
            excludedACRCompanionCount: family.excludedACRCompanions.count(where: {
                acrCompanion(
                    $0,
                    belongsToAny: selectedPaths,
                    among: family.members,
                    caseSensitiveNames: caseSensitiveNames
                )
            })
        )
        guard family.disposition != .unsupportedMedia else { return result }
        result.canonicalSourceWasPresent = family.canonicalSidecar?.entryExists == true
        result.recognizedApplicationPacketCount = ownedPackets.count
        do {
            result.applicationPackets = try ownedPackets.map { packet, owner in
                XMPExportApplicationPacket(
                    source: packet,
                    ownerMediaPath: owner,
                    identity: try FileOperationJournal.captureIdentity(at: packet.url),
                    sourceDigest: try FileOperationJournal.contentDigest(at: packet.url)
                )
            }
            switch family.disposition {
            case .unsupportedMedia:
                break
            case .metadataConflict:
                result.category = .sameStemMetadataConflict
                result.message = L10n.text("Files sharing this stem have different Louppe metadata. Their shared XMP will be skipped.")
                result.sameStemConflict = .make(
                    id: result.id,
                    sessionGeneration: input.sessionGeneration,
                    family: family,
                    selectedMediaPaths: selectedPaths
                )
            case .filenameCollision:
                result.category = .destinationCollision
                result.message = L10n.text("More than one filesystem name resolves to this sidecar. Its shared XMP will be skipped.")
            case .publish:
                guard let canonical = family.canonicalSidecar,
                      let metadata = family.metadata else {
                    result.category = .destinationCollision
                    result.message = L10n.text("Louppe could not determine one safe sidecar path. Its shared XMP will be skipped.")
                    break
                }
                let prepared = try await store.prepareWrite(path: canonical, metadata: metadata)
                if prepared.action != .create {
                    result.canonicalSourceIdentity = try FileOperationJournal.captureIdentity(at: canonical.url)
                    result.canonicalSource = canonical
                }
                result.canonicalSourceDigest = prepared.preflightFingerprint.originalDigest
                result.finalPacket = prepared.finalPacket
                result.changeCounts = prepared.changeCounts
                result.category = prepared.category
                result.message = switch prepared.action {
                case .create: L10n.text("The destination packet is ready to create.")
                case .update: L10n.text("The destination packet is ready to update.")
                case .alreadyCurrent: L10n.text("The destination packet will carry current Louppe metadata.")
                }
            }
        } catch {
            result.category = XMPPublicationPlanner.category(for: error)
            result.message = error.localizedDescription
        }
        return result
    }

    private static func familyID(_ family: XMPSidecarFamilyPlan) -> String {
        family.members.first?.mediaPath.bytes.base64EncodedString()
            ?? UUID().uuidString
    }

    /// Asks each directory's volume once.
    private struct VolumeCaseSensitivity {
        private var byDirectory: [XMPExactFileSystemPath: Bool] = [:]

        mutating func namesAreCaseSensitive(
            in directory: XMPExactFileSystemPath
        ) throws -> Bool {
            if let cached = byDirectory[directory] { return cached }
            // Assuming case sensitivity only narrows which packets Louppe adopts.
            let resolved = try directory.url.resourceValues(
                forKeys: [.volumeSupportsCaseSensitiveNamesKey]
            ).volumeSupportsCaseSensitiveNames ?? true
            byDirectory[directory] = resolved
            return resolved
        }
    }

    private static func familyDirectory(
        _ family: XMPSidecarFamilyPlan
    ) -> XMPExactFileSystemPath? {
        family.members.first?.mediaPath.parent
    }

    private static func applicationPacketOwner(
        _ packet: XMPExactFileSystemPath,
        members: [XMPStemFamilyMember],
        caseSensitiveNames: Bool
    ) throws -> XMPStemFamilyMember? {
        guard packet.lastComponentBytes.count > 4 else {
            throw PlannerError.ambiguousApplicationPacket(
                packet.url.lastPathComponent
            )
        }
        let ownerBytes = Data(packet.lastComponentBytes.dropLast(4))
        let matches = members.filter {
            namesEqual(
                $0.mediaPath.lastComponentBytes,
                ownerBytes,
                caseSensitive: caseSensitiveNames
            )
        }
        guard matches.count <= 1 else {
            throw PlannerError.ambiguousApplicationPacket(
                packet.url.lastPathComponent
            )
        }
        return matches.first
    }

    private static func acrCompanion(
        _ packet: XMPExactFileSystemPath,
        belongsToAny selectedPaths: Set<XMPExactFileSystemPath>,
        among members: [XMPStemFamilyMember],
        caseSensitiveNames: Bool
    ) -> Bool {
        guard packet.lastComponentBytes.count > 4 else { return false }
        let ownerBytes = Data(packet.lastComponentBytes.dropLast(4))
        return members.contains { member in
            guard selectedPaths.contains(member.mediaPath) else { return false }
            return namesEqual(
                member.mediaPath.lastComponentBytes,
                ownerBytes,
                caseSensitive: caseSensitiveNames
            ) || namesEqual(
                Filename.stem(member.mediaPath.lastComponentBytes),
                ownerBytes,
                caseSensitive: caseSensitiveNames
            )
        }
    }

    private static func namesEqual(_ lhs: Data, _ rhs: Data, caseSensitive: Bool) -> Bool {
        guard let left = String(data: lhs, encoding: .utf8),
              let right = String(data: rhs, encoding: .utf8) else {
            return lhs == rhs
        }
        return Filename.key(left, caseSensitive: caseSensitive) == Filename.key(right, caseSensitive: caseSensitive)
    }
}

private extension XMPExportPreparedFamily {
    /// The two halves of a pair from two folders have two packets with the same
    /// name, which can't both go into one destination. Keep the facts for the
    /// confirmation and drop every packet, so that only the media are exported.
    func skippingCrossFolderPair() -> XMPExportPreparedFamily {
        var skipped = self
        skipped.category = .crossFolderPair
        skipped.message = L10n.text("This pair spans source folders. Both sidecars stay at the source because they cannot safely share one destination name.")
        skipped.changeCounts = .init()
        skipped.canonicalSource = nil
        skipped.canonicalSourceIdentity = nil
        skipped.canonicalSourceDigest = nil
        skipped.finalPacket = nil
        skipped.applicationPackets = []
        skipped.sameStemConflict = nil
        return skipped
    }
}
