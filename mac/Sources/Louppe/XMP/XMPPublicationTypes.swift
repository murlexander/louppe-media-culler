import Foundation

enum XMPPublicationCategory: String, CaseIterable, Sendable {
    case create
    case update
    case alreadyCurrent
    case unsupportedMedia
    case crossFolderPair
    case sameStemMetadataConflict
    case destinationCollision
    case malformedXMP
    case readOnlyPermissionFailure
    case unsafeFileType
    case externalModificationConflict

    var label: String {
        switch self {
        case .create: return L10n.text("Create")
        case .update: return L10n.text("Update")
        case .alreadyCurrent: return L10n.text("Already current")
        case .unsupportedMedia: return L10n.text("Unsupported media")
        case .crossFolderPair: return L10n.text("Cross-folder pair sidecars skipped")
        case .sameStemMetadataConflict: return L10n.text("Same-stem metadata conflict")
        case .destinationCollision: return L10n.text("Destination collision")
        case .malformedXMP: return L10n.text("Malformed XMP")
        case .readOnlyPermissionFailure: return L10n.text("Read-only or permission failure")
        case .unsafeFileType: return L10n.text("Symlink or unsafe file type")
        case .externalModificationConflict: return L10n.text("External modification conflict")
        }
    }

    var canPublish: Bool {
        self == .create || self == .update || self == .alreadyCurrent
    }

    var isConflict: Bool {
        self == .sameStemMetadataConflict
            || self == .destinationCollision
            || self == .externalModificationConflict
    }

    var isFailure: Bool {
        self == .malformedXMP
            || self == .readOnlyPermissionFailure
            || self == .unsafeFileType
    }
}

struct XMPPublicationChangeCounts: Equatable, Sendable {
    var stars = 0
    var colors = 0
    var flags = 0
    var keywords = 0

    static func + (
        lhs: XMPPublicationChangeCounts,
        rhs: XMPPublicationChangeCounts
    ) -> XMPPublicationChangeCounts {
        XMPPublicationChangeCounts(
            stars: lhs.stars + rhs.stars,
            colors: lhs.colors + rhs.colors,
            flags: lhs.flags + rhs.flags,
            keywords: lhs.keywords + rhs.keywords
        )
    }
}

enum XMPMetadataDimension: String, CaseIterable, Hashable, Sendable {
    case decision
    case stars
    case color
}

struct XMPPublicationPlanEntry: Equatable, Sendable, Identifiable {
    let id: String
    let filenames: [String]
    var canonicalSidecar: XMPExactFileSystemPath?
    var metadata: XMPPublicationMetadata?
    var category: XMPPublicationCategory
    var message: String
    var fingerprint: XMPPreflightFingerprint?
    var changeCounts = XMPPublicationChangeCounts()
    let bestEffortFilenames: [String]
    let applicationPacketCount: Int
    let excludedACRCompanionCount: Int
    var sameStemConflict: XMPSameStemConflictDescriptor?
    var sourceValidation: XMPPublicationSourceValidation?
    /// A failed *create* carries a path too, so the path can't answer this.
    var canonicalSidecarExisted: Bool
}

struct XMPPublicationPlan: Equatable, Sendable {
    let id: UUID
    let profile: XMPApplicationProfile
    let selectedItemCount: Int
    let physicalFileCount: Int
    let entries: [XMPPublicationPlanEntry]

    var publishableCount: Int {
        entries.count(where: { $0.category.canPublish })
    }

    var existingRecognizedSidecarCount: Int {
        entries.count(where: \.canonicalSidecarExisted)
    }

    var bestEffortFilenames: [String] {
        Array(Set(entries.flatMap(\.bestEffortFilenames))).sorted()
    }

    var applicationPacketCount: Int {
        entries.reduce(0) { $0 + $1.applicationPacketCount }
    }

    var excludedACRCompanionCount: Int {
        entries.reduce(0) { $0 + $1.excludedACRCompanionCount }
    }

    var changeCounts: XMPPublicationChangeCounts {
        entries.reduce(XMPPublicationChangeCounts()) {
            $0 + $1.changeCounts
        }
    }

    func count(_ category: XMPPublicationCategory) -> Int {
        entries.count(where: { $0.category == category })
    }

    var resolvableSameStemConflicts: [XMPSameStemConflictDescriptor] {
        entries.compactMap(\.sameStemConflict).filter {
            $0.isStructurallyResolvable
        }
    }
}

struct XMPPublicationResult: Equatable, Sendable {
    let created: Int
    let updated: Int
    let alreadyCurrent: Int
    let skipped: Int
    let conflicts: Int
    let failed: Int
    let cancelled: Bool
    let details: [XMPPublicationPlanEntry]

    var completed: Int { created + updated + alreadyCurrent }
    var isClean: Bool {
        !cancelled && skipped == 0 && conflicts == 0 && failed == 0
    }
}

struct XMPPublicationInput: Sendable {
    let sourceFolder: URL?
    let sourceFolderIdentity: SessionPersistence.SourceFolderIdentity?
    let sessionGeneration: UInt64
    let selectedItemCount: Int
    let selectedPhysicalFileCount: Int
    let selectedMediaPaths: Set<XMPExactFileSystemPath>
    let members: [XMPStemFamilyMember]
    let profile: XMPApplicationProfile

    init(
        items: [PhotoItem],
        familyContextItems: [PhotoItem]? = nil,
        sessionGeneration: UInt64 = 0,
        sourceFolder: URL? = nil,
        sourceFolderIdentity: SessionPersistence.SourceFolderIdentity? = nil,
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool = false
    ) throws {
        self.sessionGeneration = sessionGeneration
        self.sourceFolder = sourceFolder
        self.sourceFolderIdentity = sourceFolderIdentity
        if sourceFolder != nil && sourceFolderIdentity == nil {
            throw XMPPublicationSourceChanged()
        }
        selectedItemCount = items.count
        let selectedFiles = items.flatMap(\.individualFiles)
        selectedPhysicalFileCount = selectedFiles.count(where: {
            $0.mediaKind == .photo
        })
        selectedMediaPaths = try Set(selectedFiles.map {
            try XMPExactFileSystemPath(url: $0.url)
        })
        self.profile = profile
        // A sidecar describes every file with its stem, so take the whole
        // session; planning keeps the families that touch the selection.
        let context = familyContextItems ?? items
        members = try context.flatMap {
            try $0.xmpFamilyMembers(
                profile: profile,
                visibleDecisionKeywords: visibleDecisionKeywords,
                allowExternalLabelRemoval: allowExternalLabelReplacement
            )
        }
    }
}
