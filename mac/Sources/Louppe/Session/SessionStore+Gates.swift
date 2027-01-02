import Foundation

/// What may run now: one file operation at a time, and nothing while a sheet, a transition or a recovery holds the window.
extension SessionStore {
    /// True while Louppe changes files or checks an interrupted operation. An
    /// unresolved recovery warning is left out: review and sessions stay usable.
    var isFileOperationRunning: Bool {
        activeFileOperation != nil
            || isSessionTransitioning
            || isPreparingForTermination
            || isRecoveringInterruptedOperations
    }
    /// An unresolved journal reserves file changes for Recovery, but not
    /// reviewing, navigation or saving.
    var isNewFileOperationBlocked: Bool {
        isFileOperationRunning || isXMPPublicationRunning
            || recoveryNeedsAttention
    }
    /// A sheet, popover, confirmation or recovery alert owns keyboard and menu
    /// input. Every session command surface asks here, so that none can change
    /// state behind another.
    var isSessionCommandPresentationActive: Bool {
        isActionPalettePresented || isSessionCommandPresentationActiveExcludingActionPalette
    }

    var isSessionCommandPresentationActiveExcludingActionPalette: Bool {
        isPhotosLibraryPresented
            || isPhotosOrganizationPresented
            || isExportPresented
            || isOrganizePresented
            || isRenamePresented
            || supportLetter != nil
            || isFilterPresented
            || isSortPresented
            || isReviewStatusPresented
            || isClearAllRatingsConfirmationPresented
            || isClearStarsAndLabelsConfirmationPresented
            || isLegacySessionMigrationConfirmationPresented
            || pendingCleanUp != nil
            || cleanUpError != nil
            || pairingMetadataError != nil
            || originalHandoffAlert != nil
            || pendingOpenWith != nil
            || isRecoveringInterruptedOperations
            || operationRecoveryReportRequiresAcknowledgement
            || isProgressFlowLocking
            || sourceRestoreSaveFailure != nil
    }
    var isCleaningUp: Bool { activeFileOperation == .cleanUp }
    var isCopyingExport: Bool { activeFileOperation == .exportCopy }
    var isMovingExport: Bool { activeFileOperation == .exportMove }
    var isOrganizingSource: Bool { activeFileOperation == .organizeSource }
    var isRenamingSource: Bool { activeFileOperation == .renameSource }
    var isChangingSourceFiles: Bool {
        isOrganizingSource || isRenamingSource
    }
    var isXMPPublicationRunning: Bool {
        switch xmpPublicationState {
        case .preflighting, .publishing, .cancelling:
            return true
        default:
            return false
        }
    }
    var hasXMPPublicationSessionState: Bool {
        xmpPublicationState != .idle
    }
    var canRate: Bool {
        return !items.isEmpty
            && !isFileOperationRunning
            && !isLegacySessionMigrationConfirmationPresented
    }
    /// `canRate` for the current photo or selection.
    var canRateSelection: Bool { canRate && (viewMode != .map || mapHasTarget) }
    var canExport: Bool {
        !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    var canCleanUp: Bool {
        if photosBatch != nil { return canAddToPhotosAlbum }
        return camera?.canDelete != false && !isRefreshingCamera && !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    var canOrganizeSource: Bool {
        // Rename and Organize plan against the whole folder.
        photosBatch == nil && camera == nil && fileSelection == nil && !items.isEmpty
            && !isNewFileOperationBlocked
            && !isLegacySessionMigrationConfirmationPresented
    }
    /// Why Rename and Organize are off for a reason the photographer can change.
    var wholeFolderToolsUnavailableReason: String? {
        if camera != nil { return CameraSession.unavailable }
        if reviewsApplePhotos { return PhotosReviewBatch.unavailable }
        return fileSelection == nil ? nil : L10n.text("Needs the whole folder: choose File → Open Whole Folder")
    }
    var canAddToPhotosAlbum: Bool {
        guard case .ready = phase else { return false }
        return photosBatch?.mediaSession != nil && !items.isEmpty
            && !isNewFileOperationBlocked && !isLegacySessionMigrationConfirmationPresented
    }
    var canRenameSource: Bool { canOrganizeSource }
    /// Photos gives dates, places and kinds. The rest is in files that may still be in iCloud.
    var reviewsApplePhotos: Bool { photosBatch?.mediaSession != nil }
    /// Duplicates and similar photos are found by reading the files.
    var canCompareFiles: Bool { !reviewsApplePhotos }
    /// It reads every byte of every file, which a cable is too slow for.
    var canFindExactDuplicates: Bool { camera == nil && canCompareFiles }
}
