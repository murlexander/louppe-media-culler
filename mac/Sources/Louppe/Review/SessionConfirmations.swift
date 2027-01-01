import SwiftUI

extension SessionView {
    // MARK: - Clean up confirmation

    var clearAllRatingsMessage: String {
        L10n.plural("Clear Yes/No decisions from %lld items. Stars and color labels stay unchanged. Undo with ⌘Z.",
                    store.clearAllRatingsConfirmationCount)
    }

    var clearStarsAndLabelsMessage: String {
        L10n.plural("Clear stars and color labels from %lld items. Yes and No decisions stay unchanged. Undo with ⌘Z.",
                    store.clearStarsAndLabelsConfirmationCount)
    }

    var legacyMigrationConfirmationPresented: Binding<Bool> {
        Binding(
            get: { store.isLegacySessionMigrationConfirmationPresented },
            // Only the two explicit alert actions may resolve this gate.
            set: { _ in }
        )
    }

    var legacyMigrationTitle: String {
        let count = store.legacySessionMigrationMissingFileCount
        return count == 0 ? L10n.text("Use Saved Decisions?") : L10n.plural("legacy-missing-files-title", count)
    }

    var legacyMissingFilesActionTitle: String {
        L10n.plural("legacy-forget-missing-items", store.legacySessionMigrationMissingFileCount)
    }

    var legacyMigrationMessage: String {
        let count = store.legacySessionMigrationMissingFileCount
        guard count > 0 else {
            return L10n.text("These older decisions use filenames only. All saved filenames are present, but original files cannot be verified. Use Saved Decisions upgrades the session and binds decisions to current physical files. Close Folder changes nothing.")
        }
        if store.leftOutFoldersBlockLegacySessionMigration {
            return LeftOutText.savedDecisionsMessage(for: store.leftOut.folders)
        }
        var message = L10n.plural("Older decisions refer to %lld files missing from this folder. Louppe cannot tell whether they were deleted intentionally or are temporarily unavailable. Open Folder and Forget Missing Items discards only those old saved decisions, keeps present-file decisions, and upgrades the session. Close Folder changes nothing.", count)
        if store.legacySessionMigrationUsesUnownedBackup {
            message += L10n.text(" These decisions came from an older local backup not tied to this folder. Opening binds surviving filenames to the files currently here.")
        }
        return message
    }

    /// Internal so tests drive the same binding the alert dismisses through.
    var isOpenWithConfirmationPresented: Binding<Bool> {
        .presence({ store.pendingOpenWith != nil }, onDismiss: { OriginalFilesOpener.cancelPending(store: store) })
    }

    var cleanUpTitle: String {
        guard let mode = store.pendingCleanUp else { return "" }
        if let plan = store.photosDeletionPlan { return plan.title }
        let counts = store.cleanUpCounts(for: mode)
        switch mode {
        case .selection:
            return L10n.plural("Trash %lld items?", counts.photos)
        case .trashNo:
            return L10n.plural("Trash %lld items marked No?", counts.photos)
        case .keepOnlyYes:
            return L10n.plural("Trash %lld No or Unmarked items?", counts.photos)
        case .pairedJPEGs:
            return L10n.plural("Trash JPEG from %lld RAW + JPEG pairs?", counts.photos)
        case .pairedRAWs:
            return L10n.plural("Trash RAW from %lld RAW + JPEG pairs?", counts.photos)
        }
    }

    private func cameraCleanUpMessage(files: Int, space: String) -> String {
        L10n.plural("%lld files (about %@) will be copied to this Mac’s Trash and then deleted from the camera. Undo can’t put them back on the camera.", files, arguments: [space])
    }

    func cleanUpMessage(for mode: CleanUpMode) -> String {
        if let plan = store.photosDeletionPlan { return store.photosDeletionMessage(plan) }
        let counts = store.cleanUpCounts(for: mode)
        let space = ByteCountFormatter.string(fromByteCount: counts.bytes, countStyle: .file)
        if mode == .pairedJPEGs || mode == .pairedRAWs {
            let removed = mode == .pairedJPEGs ? "JPEG" : "RAW"
            let retained = mode == .pairedJPEGs ? "RAW" : "JPEG"
            var parts = store.camera != nil ? [cameraCleanUpMessage(files: counts.files, space: space)] : [
                L10n.plural("%lld files (about %@) will be moved to the Trash. The matching %@ files will stay in the folder.", counts.files, arguments: [space, retained]),
                L10n.text("Undo with ⌘Z before closing this session, while files remain in Trash. Emptying Trash permanently deletes them and may free that space.")
            ]
            switch store.cleanUpScope {
            case .all:
                break
            case .filtered:
                parts.append(L10n.text("Only paired \(removed) files shown by the current filter are included."))
            case .selected:
                parts.append(L10n.text("Only paired \(removed) files in the current selection are included."))
            }
            if let context = store.archiveScopeDescription { parts.append(context) }
            return parts.joined(separator: "\n")
        }
        var parts = [
            store.camera != nil ? cameraCleanUpMessage(files: counts.files, space: space) :
            L10n.plural("%lld files will be moved to the Trash (a RAW+JPEG pair counts as two), totaling about %@. Undo with ⌘Z before closing this session, while files remain in Trash. Emptying Trash permanently deletes them and may free that space.", counts.files, arguments: [space])
        ]
        switch mode {
        case .selection:
            parts.append(L10n.text("Only selected items leave the folder."))
        case .trashNo:
            parts.append(L10n.text("Within this scope, Yes and Unmarked items stay in the folder."))
        case .keepOnlyYes:
            let decisions = store.cleanUpDecisionBreakdown(for: mode)
            parts.insert(L10n.plural("Includes %lld No and %lld Unmarked items. Stars and color labels do not protect these items. Mixed RAW + JPEG decisions stay in the folder.", counts: [decisions.no, decisions.undecided]), at: 0)
        case .pairedJPEGs, .pairedRAWs:
            break // These modes return through their dedicated message above.
        }
        // Spell out the rating-based scope so nothing outside it is trashed
        // (or spared) by surprise. A direct selection is already explicit.
        if mode != .selection {
            switch store.cleanUpScope {
            case .all:
                if store.isFilterActive {
                    parts.append(L10n.plural("All %lld folder items are considered, even those hidden by filters.", store.archiveScopeCount))
                }
            case .filtered:
                if store.isFilterActive {
                    let hidden = store.archiveScopeCount - store.visibleIndices.count
                    parts.append(L10n.plural("Only %lld visible items are considered; %lld hidden items stay untouched.", counts: [store.visibleIndices.count, hidden]))
                }
            case .selected:
                let count = store.cleanUpScopeCount(for: .selected)
                parts.append(L10n.plural("Only %lld selected items are considered — every unselected item stays in the folder.", count))
            }
        }
        if let context = store.archiveScopeDescription { parts.append(context) }
        return parts.joined(separator: "\n")
    }
}
