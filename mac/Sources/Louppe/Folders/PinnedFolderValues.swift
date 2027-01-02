import AppKit

/// Durable identity, independent of mount point and spelling. UUID-less volumes
/// deliberately require the original device/root; uncertainty never adopts a pin.
struct PinnedFolderIdentity: Codable, Equatable, Sendable {
    let volumeRootPath: String
    let volumeUUIDString: String?
    let systemNumber: UInt64
    let fileNumber: UInt64
    let birthTime: FileOperationJournal.FileIdentity.Timestamp

    init(source: SessionPersistence.SourceFolderIdentity) {
        volumeRootPath = source.volumeRootPath
        volumeUUIDString = source.volumeUUIDString
        systemNumber = source.systemNumber
        fileNumber = source.fileNumber
        birthTime = source.birthTime
    }

    func matches(_ source: SessionPersistence.SourceFolderIdentity) -> Bool {
        self == Self(source: source)
    }

    /// Lets metadata-cache maintenance spare pinned folders. It holds the exact
    /// creation date, so after iCloud rounds that date the cache is not spared.
    var archiveMetadataProtectionKey: String {
        ArchiveMetadataIndex.protectionKey(volumeRootPath: volumeRootPath, volumeUUIDString: volumeUUIDString,
            systemNumber: systemNumber, fileNumber: fileNumber, birthTime: birthTime)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        let sameVolume = lhs.volumeUUIDString.map { rhs.volumeUUIDString == $0 }
            ?? (rhs.volumeUUIDString == nil && lhs.systemNumber == rhs.systemNumber
                && lhs.volumeRootPath == rhs.volumeRootPath)
        return sameVolume && lhs.fileNumber == rhs.fileNumber
            && lhs.birthTime.isSameFolderCreationDate(as: rhs.birthTime)
    }
}

/// Construct from frozen scan evidence, never from a pathname or item index.
/// Include the complete scan revision. An external file rename can change
/// ctime; conservatively fall back unless a later session captured that revision.
struct PinnedFolderFileAnchor: Codable, Equatable, Sendable {
    let physicalFileID: String
    let identity: FileOperationJournal.FileIdentity

    var isValid: Bool {
        !physicalFileID.isEmpty && physicalFileID.utf8.count <= 16_384
            && identity.birthTime != nil && identity.modificationTime != nil && identity.statusChangeTime != nil
            && (identity.logicalSize.map { $0 >= 0 } ?? false)
    }

    func matches(_ other: Self) -> Bool {
        guard isValid, other.isValid else { return false }
        let lhs = identity, rhs = other.identity
        let sameVolume = lhs.volumeUUIDString.map { rhs.volumeUUIDString == $0 }
            ?? (rhs.volumeUUIDString == nil && lhs.systemNumber == rhs.systemNumber
                && lhs.volumeRootPath == rhs.volumeRootPath)
        return sameVolume && lhs.fileNumber == rhs.fileNumber && lhs.birthTime == rhs.birthTime
            && lhs.logicalSize == rhs.logicalSize && lhs.modificationTime == rhs.modificationTime
            && lhs.statusChangeTime == rhs.statusChangeTime
    }
}

struct PinnedFolderViewport: Codable, Equatable, Sendable {
    let anchor: PinnedFolderFileAnchor
    let topOffset: Double

    var isValid: Bool { anchor.isValid && topOffset.isFinite && abs(topOffset) <= 10_000_000 }
}

struct PinnedFolderRestoredViewport: Equatable, Sendable {
    let physicalFileID: String
    let topOffset: Double
}

struct PinnedFolderRestoredPosition: Equatable, Sendable {
    let currentPhysicalFileID: String?
    let browser: PinnedFolderRestoredViewport?
    let grid: PinnedFolderRestoredViewport?
}

struct PinnedFolderPosition: Codable, Equatable, Sendable {
    let current: PinnedFolderFileAnchor?
    let browser: PinnedFolderViewport?
    let grid: PinnedFolderViewport?

    var isValid: Bool {
        (current?.isValid ?? true) && (browser?.isValid ?? true) && (grid?.isValid ?? true)
    }

    var anchorIDs: Set<String> {
        Set([current, browser?.anchor, grid?.anchor].compactMap { $0?.physicalFileID })
    }

    /// Candidates must be the complete freshly scanned physical files (including
    /// hidden pair partners), projected back to displayed items by SessionStore.
    /// Ambiguous hard links and changed revisions are intentionally not restored.
    func restored(
        for folder: PinnedFolderIdentity,
        expectedFolder: PinnedFolderIdentity,
        candidates: [PinnedFolderFileAnchor]
    ) -> PinnedFolderRestoredPosition? {
        guard folder == expectedFolder, isValid else { return nil }
        func matching(_ anchor: PinnedFolderFileAnchor?) -> String? {
            guard let anchor else { return nil }
            var result: String?
            for candidate in candidates where anchor.matches(candidate) {
                guard result == nil else { return nil }
                result = candidate.physicalFileID
            }
            return result
        }
        func viewport(_ receipt: PinnedFolderViewport?) -> PinnedFolderRestoredViewport? {
            guard let receipt, let id = matching(receipt.anchor) else { return nil }
            return .init(physicalFileID: id, topOffset: receipt.topOffset)
        }
        let browser = viewport(self.browser), grid = viewport(self.grid)
        return .init(currentPhysicalFileID: matching(current) ?? browser?.physicalFileID ?? grid?.physicalFileID,
                     browser: browser, grid: grid)
    }
}

enum PinnedFolderAvailability: Equatable, Sendable {
    /// `unchecked` is a stored pin no check has reached since launch. It reads
    /// and opens like an available one, so nothing changes on screen or in
    /// VoiceOver when the check confirms it; opening verifies it either way.
    case available, unavailable, needsReconnect, unchecked

    var opensDirectly: Bool { self == .available || self == .unchecked }

    var status: String {
        switch self {
        case .available, .unchecked: L10n.text("Available")
        case .unavailable: L10n.text("Unavailable — reconnect the drive or locate the folder")
        case .needsReconnect: L10n.text("Access needed — locate the folder")
        }
    }
}

struct PinnedFolder: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let identity: PinnedFolderIdentity
    let availability: PinnedFolderAvailability
}

struct PinnedFolderOpenRequest: Sendable {
    let pinID: UUID
    /// Keep this exact bookmark/picker URL for scope authority. Never rebuild it
    /// from `path`. The opening worker must recheck expectedIdentity before read.
    let authorityURL: URL
    let expectedIdentity: PinnedFolderIdentity
}

/// Read authority for background preparation. Unlike `PinnedFolderOpenRequest`
/// it comes with no bookmark refresh or document write.
struct PinnedFolderPreparationAccess: Sendable {
    let authorityURL: URL
    let expectedIdentity: PinnedFolderIdentity
}

/// A mount, unmount or volume rename reported by `NSWorkspace`.
enum PinnedFolderVolumeEvent: Sendable, Equatable {
    case mounted(volumeURL: URL?)
    case unmounted(volumeURL: URL?)
    case renamed(oldVolumeURL: URL?, volumeURL: URL?)

    init?(_ notification: Notification) {
        let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        switch notification.name {
        case NSWorkspace.didMountNotification: self = .mounted(volumeURL: url)
        case NSWorkspace.didUnmountNotification: self = .unmounted(volumeURL: url)
        case NSWorkspace.didRenameVolumeNotification:
            self = .renamed(oldVolumeURL: notification.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL,
                            volumeURL: url)
        default: return nil
        }
    }
}

enum PinnedFolderError: LocalizedError {
    case changedIdentity, bookmarkUnavailable, capacity, invalidStorage, invalidPosition

    var errorDescription: String? {
        switch self {
        case .changedIdentity:
            L10n.text("This is a different folder or drive. Locate the original pinned folder.")
        case .bookmarkUnavailable:
            L10n.text("Folder access could not be saved. Locate the folder and try again.")
        case .capacity:
            L10n.text("Pinned-folder storage is full. Unpin a folder and try again.")
        case .invalidStorage:
            L10n.text("Pinned folders could not be read. Previous records are retained. Try again.")
        case .invalidPosition:
            L10n.text("The browsing position could not be saved. Previous positions are retained.")
        }
    }
}
