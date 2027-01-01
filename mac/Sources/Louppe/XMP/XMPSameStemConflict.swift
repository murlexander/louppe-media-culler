import Foundation

/// One same-name conflict. SessionStore applies a resolution by file ID and scan
/// identity, never by path.
struct XMPSameStemConflictDescriptor: Equatable, Sendable, Identifiable {
    enum Role: String, Equatable, Sendable {
        case raw
        /// The RAW's same-stem companion: JPEG, HEIF or JPEG XL.
        case jpeg
        case other
    }

    enum Ineligibility: Equatable, Sendable {
        case ambiguousFamily
        case unsupportedMembers
        case missingSessionIdentity
    }

    enum ResolutionEligibility: Equatable, Sendable {
        case eligible
        case ineligible(Ineligibility)
    }

    struct Member: Equatable, Sendable, Identifiable {
        let id: String
        let exactPath: XMPExactFileSystemPath
        let role: Role
        let metadata: PhotoFileMetadataSnapshot
        let scannedIdentity: FileOperationJournal.FileIdentity
        let wasSelectedForExport: Bool

        var filename: String { exactPath.url.lastPathComponent }
    }

    let id: String
    let sessionGeneration: UInt64
    let members: [Member]
    let differingDimensions: Set<XMPMetadataDimension>
    let resolutionEligibility: ResolutionEligibility

    var rawMember: Member? { members.first(where: { $0.role == .raw }) }
    var jpegMember: Member? { members.first(where: { $0.role == .jpeg }) }

    /// Checked again before ratings change, so that a malformed request can't pick
    /// the wrong winner.
    var isStructurallyResolvable: Bool {
        guard resolutionEligibility == .eligible,
              members.count == 2,
              members.count(where: { $0.role == .raw }) == 1,
              members.count(where: { $0.role == .jpeg }) == 1,
              let raw = rawMember,
              let jpeg = jpegMember,
              raw.id != jpeg.id,
              raw.exactPath != jpeg.exactPath,
              raw.metadata.fileID == raw.id,
              jpeg.metadata.fileID == jpeg.id,
              FolderScanner.rawExtensions.contains(
                raw.exactPath.url.pathExtension.lowercased()
              ),
              FolderScanner.isRAWCompanionExtension(
                jpeg.exactPath.url.pathExtension
              ) else { return false }

        var actualDifferences: Set<XMPMetadataDimension> = []
        if raw.metadata.rating != jpeg.metadata.rating {
            actualDifferences.insert(.decision)
        }
        if raw.metadata.starRating != jpeg.metadata.starRating {
            actualDifferences.insert(.stars)
        }
        if raw.metadata.colorLabel != jpeg.metadata.colorLabel {
            actualDifferences.insert(.color)
        }
        return !actualDifferences.isEmpty
            && actualDifferences == differingDimensions
    }

    static func make(
        id: String,
        sessionGeneration: UInt64,
        family: XMPSidecarFamilyPlan,
        selectedMediaPaths: Set<XMPExactFileSystemPath>
    ) -> XMPSameStemConflictDescriptor {
        let completeMembers = family.members.compactMap { member -> Member? in
            guard let fileID = member.sessionFileID,
                  let metadata = member.sessionMetadata,
                  let identity = member.scannedIdentity else { return nil }
            let ext = member.mediaPath.url.pathExtension.lowercased()
            let role: Role
            if FolderScanner.rawExtensions.contains(ext) {
                role = .raw
            } else if FolderScanner.isRAWCompanionExtension(ext) {
                role = .jpeg
            } else {
                role = .other
            }
            return Member(
                id: fileID,
                exactPath: member.mediaPath,
                role: role,
                metadata: metadata,
                scannedIdentity: identity,
                wasSelectedForExport: selectedMediaPaths.contains(
                    member.mediaPath
                )
            )
        }.sorted {
            $0.exactPath.bytes.lexicographicallyPrecedes($1.exactPath.bytes)
        }

        let eligibility: ResolutionEligibility
        if completeMembers.count != family.members.count {
            eligibility = .ineligible(.missingSessionIdentity)
        } else if completeMembers.count != 2 {
            eligibility = .ineligible(.ambiguousFamily)
        } else if completeMembers.count(where: { $0.role == .raw }) != 1
                    || completeMembers.count(where: { $0.role == .jpeg }) != 1 {
            eligibility = .ineligible(.unsupportedMembers)
        } else {
            eligibility = .eligible
        }

        var differing: Set<XMPMetadataDimension> = []
        if let first = completeMembers.first {
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.rating != first.metadata.rating
            }) { differing.insert(.decision) }
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.starRating != first.metadata.starRating
            }) { differing.insert(.stars) }
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.colorLabel != first.metadata.colorLabel
            }) { differing.insert(.color) }
        }
        return XMPSameStemConflictDescriptor(
            id: id,
            sessionGeneration: sessionGeneration,
            members: completeMembers,
            differingDimensions: differing,
            resolutionEligibility: eligibility
        )
    }
}
