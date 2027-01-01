extension SessionPersistence.SaveResult {
    /// What the window says about this save; nil hides the warning. `isRepair`
    /// means that every rating of the request was already saved somewhere, so only
    /// the folder's own file is behind. Then, and for a backup, newer changes hide
    /// the warning until their own save ends.
    func warning(isRepair: Bool, hasNewerChanges: Bool) -> String? {
        switch self {
        case .savedToSidecar, .superseded:
            return nil
        case .rejectedInvalidSnapshot:
            return L10n.text("Louppe rejected an inconsistent snapshot before it could replace either saved copy. Keep this session open and report the problem.")
        case .savedToBackup(let sidecarFailure):
            return hasNewerChanges ? nil : Self.backupText(sidecarFailure)
        case .failed(let failure):
            if isRepair { return hasNewerChanges ? nil : Self.repairText(failure.sidecar) }
            return Self.failureText(failure)
        case .sourceFolderChanged:
            if isRepair {
                return hasNewerChanges ? nil : L10n.text("No new ratings are waiting to be saved. The folder or card changed; its session file remains untouched. Reconnect the original to repair it.")
            }
            return L10n.text("The folder or card changed before saving. Both saved copies remain untouched. Reconnect the original, then retry saving.")
        case .sidecarChanged:
            if isRepair {
                return hasNewerChanges ? nil : L10n.text("No new ratings are waiting to be saved. The session file changed outside Louppe and remains untouched. Restore the version you want before repair.")
            }
            return L10n.text("The session file changed outside Louppe. Both versions remain untouched. Restore the version you want, then retry saving.")
        }
    }

    private static func backupText(_ sidecarFailure: SessionPersistence.FailureReason) -> String {
        switch sidecarFailure {
        case .permissionDenied:
            L10n.text("This folder is read-only. Your ratings are safe in Louppe's backup, but not beside the photos. Restore write access, then retry.")
        case .outOfSpace:
            L10n.text("The media volume is out of space. Your ratings are safe in Louppe's backup, but not beside the photos. Free some space, then retry.")
        case .volumeUnavailable:
            L10n.text("The media volume is unavailable. Your ratings are safe in Louppe's backup. Reconnect it, then retry.")
        case .busy:
            L10n.text("Another Louppe window is saving this folder. Your ratings are safe in Louppe's backup. Retry in a moment.")
        case .encoding, .snapshotTooLarge, .other:
            L10n.text("Your ratings are safe in Louppe's backup, but the folder session file couldn't be updated. Retry when the folder is available.")
        }
    }

    private static func failureText(_ failure: SessionPersistence.SaveFailure) -> String {
        let either = { (reason: SessionPersistence.FailureReason) in failure.sidecar == reason || failure.backup == reason }
        let both = { (reason: SessionPersistence.FailureReason) in failure.sidecar == reason && failure.backup == reason }
        return if either(.snapshotTooLarge) {
            L10n.text("Your latest ratings are not saved: the session is too large to reopen. Both saved copies remain untouched. Keep this session open and contact Alex.")
        } else if either(.busy) {
            L10n.text("Another Louppe window is saving this folder. Your latest ratings are not saved yet. Retry in a moment.")
        } else if either(.outOfSpace) {
            L10n.text("Your latest ratings are not saved because the disk is full. Free some space and retry before closing Louppe.")
        } else if both(.permissionDenied) {
            L10n.text("Your latest ratings are not saved because Louppe cannot write to the folder or its backup location. Fix the permissions and retry.")
        } else if both(.volumeUnavailable) {
            L10n.text("Your latest ratings are not saved because the storage volume is unavailable. Reconnect it and retry before closing Louppe.")
        } else {
            L10n.text("Your latest ratings are not saved. Retry before closing Louppe.")
        }
    }

    private static func repairText(_ sidecarFailure: SessionPersistence.FailureReason) -> String {
        switch sidecarFailure {
        case .permissionDenied:
            L10n.text("No new ratings are waiting to be saved. The folder session file is still read-only; restore write access to repair it.")
        case .outOfSpace:
            L10n.text("No new ratings are waiting to be saved. The folder session file couldn't be repaired because the media volume is full.")
        case .volumeUnavailable:
            L10n.text("No new ratings are waiting to be saved. Reconnect the media volume to repair its folder session file.")
        case .busy:
            L10n.text("No new ratings are waiting to be saved. Another Louppe window is using this folder; retry the sidecar repair in a moment.")
        case .encoding, .snapshotTooLarge, .other:
            L10n.text("No new ratings are waiting to be saved. The folder session file still couldn't be repaired.")
        }
    }
}
