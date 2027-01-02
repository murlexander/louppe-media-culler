import Foundation

/// The file work of Export, without UI state. Copy never touches originals.
/// Copy and Move reserve one shared collision suffix per photo, so RAW+JPEG
/// partners keep matching names. A photo that fails halfway is rolled back; the
/// result reports if the rollback failed too.
enum ExportWorker {
    typealias Progress = CleanUpWorker.Progress
    typealias ByteProgress = @Sendable (_ completedBytes: Int64, _ totalBytes: Int64) -> Void
    typealias FileCopier = @Sendable (_ source: URL, _ destination: URL) throws -> Void

    /// Lets tests act between two steps of a transfer.
    struct TransferTestHooks {
        var fileCopier: FileCopier?
        var afterStagedFile: (Int) -> Void = { _ in }
        var afterMoveDirectoriesOpened: () -> Void = {}
        var beforeXMPSourceRetirement: () throws -> Void = {}
    }

    struct CopyResult: Sendable {
        var copiedFiles = 0
        /// Photos for which at least one member could not be copied. Any
        /// members already copied for that photo were removed again.
        var failedPhotos = 0
        /// Photos whose partial destination copy could not be removed fully.
        var inconsistentPhotos = 0
        /// The photographer stopped Copy. Photos completed before cancellation
        /// remain at the destination; the in-progress photo is rolled back.
        var cancelled = false
        var cancellationReason: CopyCancellationReason?
        /// Stopped because a recovery checkpoint could not be written.
        var journalFailure = false
        /// An active journal remains, and recovery has to reconcile it before
        /// another file operation starts.
        var requiresRecovery = false
        /// Shown to the photographer: why the first file failed.
        var failureMessage: String?
        var xmpSummary: XMPResultSummary?
    }

    enum CopyCancellationReason: Equatable, Sendable {
        case userConfirmed
        /// An app defect worth surfacing, never an assumption about the card.
        case unrecorded

        var userMessage: String {
            switch self {
            case .userConfirmed:
                return L10n.text("You chose to stop copying.")
            case .unrecorded:
                return L10n.text("Copy stopped without a recorded reason. Send Alex the diagnostic log with this report.")
            }
        }
    }

    struct MoveResult: Sendable {
        /// Photos whose files *all* reached the destination — SessionStore
        /// drops exactly these ids from the session.
        var movedItemIDs: [String] = []
        var movedFiles = 0
        /// Photos rolled back and left untouched in the source folder.
        var failedPhotos = 0
        /// Rollback also failed — a pair may be split across both folders.
        var inconsistentPhotos = 0
        var journalFailure = false
        var requiresRecovery = false
        var failureMessage: String?
        var xmpSummary: XMPResultSummary?
        /// What this worker verified at the destination. Undo needs it, so that
        /// it never adopts a later occupant by name.
        var completedFileIdentities: [Data: FileOperationJournal.FileIdentity] = [:]
    }

    struct XMPResultSummary: Equatable, Sendable {
        var mediaFiles = 0
        var created = 0
        var updated = 0
        var alreadyCurrent = 0
        var copiedUnchanged = 0
        var unsupported = 0
        var skipped = 0
        var conflicts = 0
        var failed = 0

        init(plan: XMPExportPreparedPlan) {
            for family in plan.issueFamilies {
                if family.category == .unsupportedMedia {
                    unsupported += 1
                } else if family.category.isConflict {
                    conflicts += 1
                } else if family.category.isFailure {
                    failed += 1
                } else {
                    skipped += 1
                }
            }
        }

        mutating func record(_ file: PlannedFile) {
            switch file.role {
            case .media:
                mediaFiles += 1
            case .applicationXMP:
                copiedUnchanged += 1
            case .preparedXMP:
                switch file.xmpCategory {
                case .create: created += 1
                case .update: updated += 1
                case .alreadyCurrent: alreadyCurrent += 1
                default: skipped += 1
                }
            case .retiredXMPSource:
                break
            }
        }

        /// Families the collision planner could not name. Their media still
        /// exports; only the shared packet is left behind.
        mutating func recordUnplannedFamilies(_ count: Int) {
            skipped += count
        }

        mutating func recordFailures(in items: some Sequence<PlannedItem>) {
            failed += items.reduce(0) { count, item in
                count + item.files.count(where: {
                    $0.role == .preparedXMP
                        || $0.role == .applicationXMP
                })
            }
        }
    }

    /// Stops a Copy from another thread. Move has to finish or roll back before
    /// session state can change.
    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var storedReason: CopyCancellationReason?

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return storedReason != nil
        }

        var reason: CopyCancellationReason? {
            lock.lock()
            defer { lock.unlock() }
            return storedReason
        }

        /// The first request wins, so the result names what stopped Copy.
        @discardableResult
        func request(_ reason: CopyCancellationReason) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard storedReason == nil else { return false }
            storedReason = reason
            return true
        }
    }
}
