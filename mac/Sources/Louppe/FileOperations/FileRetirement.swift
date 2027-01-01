import Foundation

/// The two renames after which a photo's only name may have changed. Every path
/// they use is in the operation's plan, so a crash between any two steps leaves
/// the file where recovery looks.
enum FileRetirement {
    typealias FileIdentity = FileOperationJournal.FileIdentity

    /// Removes a copy that the operation owns. The copy first moves to the
    /// operation's other reserved path and is proved again there, so a file that
    /// takes over its name at the last moment is never the one removed.
    /// `prove` gets the identity at the reserved path, right before the removal.
    static func retireOwnedCopy(
        _ copy: URL,
        via reserved: URL,
        identity: FileIdentity,
        rename: DurableFileIO.NoOverwriteRenameStrategy = .exclusivePOSIX,
        sync: DurableFileIO.DirectorySyncPolicy = .required,
        prove: (FileIdentity) throws -> Void = { _ in }
    ) throws {
        guard !FileOperationJournal.isOccupiedOrUnknown(reserved) else {
            throw FileOperationJournal.RecoveryError.multipleRecoveryCandidates(copy)
        }
        try FileOperationJournal.requireIdentity(identity, at: copy)
        try DurableFileIO.renameWithoutOverwrite(from: copy, to: reserved, strategy: rename)
        try DurableFileIO.syncRenameDirectories(from: copy, to: reserved, policy: sync)
        // The rename changed the status date, so it can't count here.
        let retired = try FileOperationJournal.captureIdentity(at: reserved)
        guard FileOperationJournal.identitiesMatch(
            expected: identity, actual: retired, includeStatusChange: false
        ) else {
            throw FileOperationJournal.RecoveryError.unverifiedOwnedFile(reserved)
        }
        try prove(retired)
        try DurableFileIO.unlinkRegularFile(at: reserved)
        try DurableFileIO.syncRemoval(of: reserved, fullSync: true, policy: sync)
    }

    enum FlushedFolders {
        case both
        /// For the Trash: macOS can refuse to open its folder. A crash before the
        /// removal from the Trash is durable leaves at worst a second name, which
        /// the still-active journal reports.
        case originalOnly
    }

    /// Gives a moved file its original name back.
    static func bringHome(
        _ moved: URL,
        to original: URL,
        identity: FileIdentity,
        includeStatusChange: Bool = false,
        creatingFolder: Bool = false,
        flushing folders: FlushedFolders,
        rename: DurableFileIO.NoOverwriteRenameStrategy = .exclusivePOSIX,
        sync: DurableFileIO.DirectorySyncPolicy = .required
    ) throws {
        guard !FileOperationJournal.isOccupiedOrUnknown(original) else {
            throw FileOperationJournal.RecoveryError.refusesOverwrite(original)
        }
        try FileOperationJournal.requireIdentity(
            identity, at: moved, includeStatusChange: includeStatusChange
        )
        let folder = original.deletingLastPathComponent()
        if creatingFolder {
            try FileManager().createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try DurableFileIO.renameWithoutOverwrite(from: moved, to: original, strategy: rename)
        switch folders {
        case .both:
            try DurableFileIO.syncRenameDirectories(from: moved, to: original, policy: sync)
        case .originalOnly:
            try DurableFileIO.syncDirectory(folder, fullSync: true, policy: sync)
        }
        try FileOperationJournal.requireIdentity(identity, at: original)
    }
}
