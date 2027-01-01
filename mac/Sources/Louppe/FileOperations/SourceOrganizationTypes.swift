import Foundation

struct SourceOrganizationProgress: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case organizing
        case restoring
    }

    let action: Action
    let done: Int
    let total: Int

    var title: String {
        action == .organizing
            ? L10n.text("Organizing source folder…")
            : L10n.text("Restoring previous folders…")
    }
}

struct SourceOrganizationOutcome: Equatable, Sendable {
    let movedFiles: Int
    let failedItems: Int
    let message: String?
    let wasUndo: Bool
    /// The undo step this change created (nil for a restore or when nothing
    /// moved): its result offers Undo only while that step is next.
    var undoRecordID: UUID? = nil

    var succeeded: Bool { failedItems == 0 && message == nil }
    /// The panel and the problem sheet offer Undo when something moved and
    /// this isn't itself a restore, while its step is next (`isNextUndo`).
    var offersUndo: Bool { movedFiles > 0 && !wasUndo }

    func title(for kind: SourceFileChangeKind) -> String {
        if wasUndo {
            guard succeeded else { return L10n.text("Restore finished with problems") }
            return kind == .rename
                ? L10n.text("Previous filenames restored") : L10n.text("Previous folders restored")
        }
        if kind == .rename {
            return succeeded ? L10n.text("Files renamed") : L10n.text("Rename finished with problems")
        }
        return succeeded ? L10n.text("Source folder organized") : L10n.text("Organization finished with problems")
    }

    func fileCountDescription(for kind: SourceFileChangeKind) -> String {
        if wasUndo {
            return L10n.plural("%lld files restored", movedFiles)
        }
        if kind == .rename {
            return L10n.plural("%lld files renamed", movedFiles)
        }
        return L10n.plural("%lld files moved", movedFiles)
    }
}

struct SourceOrganizationPlanningSnapshot: Sendable {
    let sourceFolder: URL
    let selectedItems: [PhotoItem]
    let familyContextItems: [PhotoItem]
    let pairedFiles: [SourceOrganizationPairedFiles]
    let knownOriginFolderPathBytesByFileID: [String: Data]
}

/// A RAW+JPEG pair found by the scanner. The review may show its two files as
/// separate items, so a rename carries the pair along.
struct SourceOrganizationPairedFiles: Equatable, Hashable, Sendable {
    let rawFileID: String
    let jpegFileID: String
}

enum SourceFileChangeKind: Equatable, Sendable {
    case organization
    case rename
}

enum SourceOrganizationDestinationMode: Equatable, Sendable {
    case organizedFolders
    case keepExistingFolders
}

enum SourceFileNaming: Equatable, Sendable {
    case unchanged
    case customBaseName(String)
    case metadata(FileRenamingConfiguration)
}

enum SourceOrganizationScope: String, CaseIterable, Hashable, Sendable {
    case all
    case filtered
    case selected

    var label: String {
        switch self {
        case .all: return L10n.text("All Media")
        case .filtered: return L10n.text("Filtered")
        case .selected: return L10n.text("Selected")
        }
    }
}

enum SourceOrganizationLevelKind: String, CaseIterable, Codable, Hashable,
    Identifiable, Sendable {
    case existingFolder
    case decision
    case dateTaken
    case starRating
    case colorLabel
    case camera
    case lens
    case fileType
    case mediaType

    var id: Self { self }

    var label: String {
        switch self {
        case .existingFolder: return L10n.text("Existing folder")
        case .decision: return L10n.text("Decision")
        case .dateTaken: return L10n.text("Date taken")
        case .starRating: return L10n.text("Star rating")
        case .colorLabel: return L10n.text("Color label")
        case .camera: return L10n.text("Camera")
        case .lens: return L10n.text("Lens")
        case .fileType: return L10n.text("File type")
        case .mediaType: return L10n.text("Media type")
        }
    }

    var isAdditionalMetadata: Bool {
        switch self {
        case .camera, .lens, .fileType, .mediaType: return true
        default: return false
        }
    }
}

struct SourceOrganizationLevel: Codable, Equatable, Hashable, Identifiable,
    Sendable {
    let kind: SourceOrganizationLevelKind
    var isEnabled: Bool
    var id: SourceOrganizationLevelKind { kind }
}

enum SourceOrganizationDateGranularity: String, CaseIterable, Codable,
    Hashable, Sendable {
    case day
    case month
    case year

    var label: String {
        switch self {
        case .day: return L10n.text("Full date")
        case .month: return L10n.text("Year and month")
        case .year: return L10n.text("Year")
        }
    }
}

enum SourceOrganizationExistingFolderDepth: String, CaseIterable, Codable,
    Hashable, Sendable {
    case topLevel
    case fullPath

    var label: String {
        switch self {
        case .topLevel: return L10n.text("Top level")
        case .fullPath: return L10n.text("Full path")
        }
    }
}

struct SourceOrganizationConfiguration: Equatable, Sendable {
    var levels: [SourceOrganizationLevel]
    var dateGranularity: SourceOrganizationDateGranularity
    var existingFolderDepth: SourceOrganizationExistingFolderDepth
    var containerName: String
    var destinationMode: SourceOrganizationDestinationMode = .organizedFolders
    var fileNaming: SourceFileNaming = .unchanged

    var changeKind: SourceFileChangeKind {
        destinationMode == .keepExistingFolders ? .rename : .organization
    }

    static func initial(hasMultipleTopLevelFolders: Bool) -> Self {
        Self(
            levels: [
                SourceOrganizationLevel(
                    kind: .existingFolder,
                    isEnabled: hasMultipleTopLevelFolders
                ),
                SourceOrganizationLevel(kind: .decision, isEnabled: true),
                SourceOrganizationLevel(kind: .dateTaken, isEnabled: true),
                SourceOrganizationLevel(kind: .starRating, isEnabled: false),
                SourceOrganizationLevel(kind: .colorLabel, isEnabled: false),
            ],
            dateGranularity: .day,
            existingFolderDepth: .topLevel,
            containerName: L10n.text("Organized")
        )
    }

    static var dateTakenOnly: Self {
        Self(
            levels: [
                SourceOrganizationLevel(
                    kind: .existingFolder,
                    isEnabled: false
                ),
                SourceOrganizationLevel(kind: .decision, isEnabled: false),
                SourceOrganizationLevel(kind: .dateTaken, isEnabled: true),
                SourceOrganizationLevel(
                    kind: .starRating,
                    isEnabled: false
                ),
                SourceOrganizationLevel(
                    kind: .colorLabel,
                    isEnabled: false
                ),
            ],
            dateGranularity: .day,
            existingFolderDepth: .topLevel,
            containerName: L10n.text("Organized")
        )
    }

    var enabledLevels: [SourceOrganizationLevel] {
        levels.filter(\.isEnabled)
    }
}

struct SourceOrganizationCollision: Identifiable, Equatable, Sendable {
    let id: String
    let destination: URL
    let sources: [URL]
    let message: String
}

struct SourceOrganizationPreviewGroup: Identifiable, Equatable, Sendable {
    let path: String
    let itemCount: Int
    let mediaFileCount: Int
    var id: String { path }
}

struct SourceOrganizationFileMapping: Equatable, Sendable {
    let itemID: String
    let source: URL
    let destination: URL
    let isMedia: Bool
}

struct SourceOrganizationPlan: Sendable {
    let sourceFolder: URL
    let sourceFolderIdentity: SessionPersistence.SourceFolderIdentity
    let storageSafety: SourceOrganizationStorageSafety
    let configuration: SourceOrganizationConfiguration
    let sourceItems: [PhotoItem]
    let workerPlan: ExportWorker.Plan
    let destinationDirectories: [URL]
    let mappings: [SourceOrganizationFileMapping]
    let destinationItemIDBySourceItemID: [String: String]
    let originFolderPathBytesByFileID: [String: Data]
    let previewGroups: [SourceOrganizationPreviewGroup]
    let collisions: [SourceOrganizationCollision]
    let itemCount: Int
    let mediaFileCount: Int
    let movingItemCount: Int
    let movingFileCount: Int
    let alreadyOrganizedItemCount: Int
    let sidecarFileCount: Int
    let excludedACRCompanionCount: Int
    /// Media files whose generated name received a conflict number.
    var autoNumberedFileCount = 0

    var changeKind: SourceFileChangeKind { configuration.changeKind }

    var canExecute: Bool {
        !sourceItems.isEmpty
            && !workerPlan.items.isEmpty
            && collisions.isEmpty
    }
}
