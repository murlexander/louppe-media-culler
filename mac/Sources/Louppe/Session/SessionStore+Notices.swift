import Foundation

/// The status panel, the support letter, the command palette and the progress panel.
extension SessionStore {
    /// A notice is showing; the Store review prompt waits.
    var hasStatusNotice: Bool { statusNotice != nil }
    var exportCompletionNotice: ExportCompletionNotice? {
        if case .export(let notice) = statusNotice { return notice }
        return nil
    }
    var sourceOperationNotice: SourceOperationNotice? {
        if case .sourceOperation(let notice) = statusNotice { return notice }
        return nil
    }

    @discardableResult
    func beginProgressFlow(_ kind: ProgressFlow.Kind, origin: ProgressFlow.Origin) -> ProgressFlow {
        let flow = ProgressFlow(kind: kind, origin: origin)
        progressFlow = flow
        return flow
    }

    func endProgressFlow() {
        progressFlow = nil
    }

    /// For the Store build's rating request and the first-job usage count. Call it
    /// before the job publishes its result.
    func recordFinishedJob(_ job: ReviewPromptJob) {
        if job.counts { usageCounts.recordFirst(\.firstFinish) }
        #if APP_STORE
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            appStoreReviewPrompt.recordCompletion(job, version: version)
        }
        #endif
    }

    /// `StatusNoticeHosting` speaks it once the window has no sheet.
    func publishStatusNotice(_ notice: SessionStatusNotice) {
        statusNotice = notice
        statusNoticeFolder = sourceFolder?.standardizedFileURL
    }

    func postponeSupportLetter() {
        if supportLetter != nil { supportLetter = nil }
        supportAsks.postponeLetter()
    }

    /// The only place Alex's letter opens, so it never shares the window with a
    /// result or a problem.
    var isWelcomeQuiet: Bool {
        guard case .welcome = phase else { return false }
        return statusNotice == nil && scanError == nil && persistenceWarning == nil
            && cameraOpening.notice == nil && pinnedFolders.statusMessage == nil
            && nestedSessionMergeNotice == nil && operationRecoveryReport == nil
            && !recoveryNeedsAttention && !isRecoveringInterruptedOperations
            && !isFileOperationRunning && !isXMPPublicationRunning && !isProgressFlowLocking
            && !isSessionCommandPresentationActive
    }

    /// Today counts as a sorting day.
    func userDidMark() {
        usageCounts.recordUserMark()
        supportAsks.recordSorting()
    }

    /// Once per launch, before any folder opens: classifies the install for usage
    /// counts, sends anything pending and picks the support letter, if one is due.
    /// A background smoke launch (`LOUPPE_BACKGROUND_LAUNCH=1`) uses the real
    /// preferences, so it must not classify the install or record a mark.
    func prepareUserAsksForLaunch(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = .now
    ) {
        guard !supportAsks.isActive, !LouppeLaunchEnvironment.isBackgroundLaunch(in: environment) else { return }
        ReviewPromptHistory.dateRequestWithoutDate(in: reviewDefaults, now: now)
        usageCounts.prepareForLaunch {
            UsageCountsInstallSignals.isExistingInstall(defaults: reviewDefaults)
        }
        supportAsks.activate(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            isExistingInstall: usageCounts.state.isExistingInstall == true,
            lastRatingRequest: reviewDefaults.object(forKey: ReviewPromptHistory.lastRequestDateKey) as? Date)
    }

    /// A Rename or Organize reminder is spoken only while its Undo is available.
    func announceStatusNoticeIfNeeded() {
        guard let notice = statusNotice, announcedStatusNoticeID != notice.id else { return }
        announcedStatusNoticeID = notice.id
        switch notice {
        case .export(let export):
            announce(export.announcement)
        case .sourceOperation(let source):
            announce(source.announcement(includingReminder: isNextUndo(of: source)))
        case .countReport(let report):
            announce(report.announcement)
        }
    }

    func dismissStatusNotice() {
        statusNotice = nil
        statusNoticeFolder = nil
    }

    /// Root's sheets belong to their folder: Welcome or another folder retires
    /// them, their results and the lock a requested result holds.
    func retireSessionSheets() {
        supportLetter = nil
        if !isChangingSourceFiles {
            isRenamePresented = false
            isOrganizePresented = false
            sourceOperationProblem = nil
            organizationError = nil
        }
        if exportJobFlow == nil {
            isExportPresented = false
            endExportFlow()
        }
        isExportResultPending = false
        if activeFileOperation != .photosOrganization {
            isPhotosOrganizationResultPending = false
            if isPhotosOrganizationPresented { dismissPhotosOrganization() }
        }
    }

    /// A setup sheet closes with the refreshed session; a result that reopened
    /// after its job stays up.
    func closeSetupSheetsForRefresh() {
        if isExportPresented, exportFlow?.showsHandedOffResult != true {
            isExportPresented = false
        }
        if isPhotosOrganizationPresented, activeFileOperation != .photosOrganization {
            if case .finished = photosOrganizationModel.phase {} else { dismissPhotosOrganization() }
        }
    }

    func dismissSourceOperationProblem() {
        guard sourceOperationProblem != nil else { return }
        sourceOperationProblem = nil
        guard !isChangingSourceFiles else { return }
        organizationError = nil
    }

    /// `SessionView` owns ⌘K. A menu key equivalent would bypass its text-focus and
    /// window checks.
    func presentActionPalette() {
        guard case .ready = phase,
              !isFileOperationRunning,
              !isSessionCommandPresentationActive else { return }
        isActionPalettePresented = true
    }

    /// Closes without running an action.
    func dismissActionPalette() {
        actionPaletteFollowUp = nil
        isActionPalettePresented = false
    }

    /// The sheet must be gone before another sheet, popover or dialog opens, so the
    /// action waits for its `onDismiss`.
    func dismissActionPalette(then action: @escaping @MainActor () -> Void) {
        guard isActionPalettePresented else { return }
        actionPaletteFollowUp = action
        isActionPalettePresented = false
    }

    func finishActionPaletteDismissal() {
        guard !isActionPalettePresented else { return }
        let action = actionPaletteFollowUp
        actionPaletteFollowUp = nil
        action?()
    }
}
