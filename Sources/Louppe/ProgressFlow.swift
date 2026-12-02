import Foundation

/// A job reported by the glass progress panel (`ProgressPanelLayer`) that
/// locks the window while it runs: no clicks, review keys, menus or toolbar
/// reach the session until it ends. Sheets set a job up; the panel reports
/// it. The store holds at most one (`SessionStore.progressFlow`).
struct ProgressFlow: Equatable {
    enum Kind: Equatable {
        case cleanUp
        case rename
        case organize

        init(_ change: SourceFileChangeKind) {
            self = change == .rename ? .rename : .organize
        }
    }

    /// Where the job started. The Info pencil's rename shows no panel and
    /// doesn't lock, as before.
    enum Origin: Equatable {
        case sheet
        case pencil
        case undo
    }

    let kind: Kind
    /// Increases with every job, so a late callback from an earlier one is
    /// recognized and ignored.
    let generation: UInt64
    let origin: Origin

    var showsPanel: Bool { origin != .pencil }
}

/// A Rename, Organize or restore result with problems: its own sheet at
/// Root, after the panel and any recovery overlay and alert.
struct SourceOperationProblem: Identifiable, Equatable {
    let id = UUID()
    let kind: SourceFileChangeKind
    let outcome: SourceOrganizationOutcome
}

/// Undo's save failed before its restore began: nothing moved, the step
/// stays next for ⌘Z, and an alert offers Retry.
struct SourceRestoreSaveFailure: Identifiable, Equatable {
    let id = UUID()
    let kind: SourceFileChangeKind
    let recordID: UUID
}

/// What the progress panel shows for the running job, derived from its
/// worker's state: headline, bar or moving bar, count, notes and the ✕.
struct ProgressPanelState {
    let headline: String
    let progress: OperationProgress
    /// The bar's spoken name.
    let accessibilityLabel: String
    var stop: OperationProgressStop? = nil
    var notes: [String] = []

    static func cleanUp(_ progress: CleanUpProgress) -> ProgressPanelState {
        let count = L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)])
        return ProgressPanelState(
            headline: progress.title,
            progress: .determinate(value: Double(progress.done), total: Double(max(progress.total, 1)),
                                   summary: count),
            accessibilityLabel: progress.title
        )
    }

    /// Rename, Organize and their restore can't be stopped: no ✕, and a note
    /// to keep Louppe open.
    static func sourceOperation(_ kind: SourceFileChangeKind, _ progress: SourceOrganizationProgress) -> ProgressPanelState {
        let headline = switch (kind, progress.action) {
        case (.rename, .organizing): L10n.text("Renaming files…")
        case (.rename, .restoring): L10n.text("Restoring previous filenames…")
        case (.organization, _): progress.title
        }
        let count = L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)])
        return ProgressPanelState(
            headline: headline,
            progress: .determinate(value: Double(progress.done), total: Double(max(progress.total, 1)),
                                   summary: count),
            accessibilityLabel: headline,
            notes: [KeepOpenNote.sourceOperation(kind, action: progress.action)]
        )
    }
}

extension SessionStore {
    /// The window lock: part of `isSessionCommandPresentationActive`, so
    /// menus, ⌘O, the Command Palette, the key monitor, Finder opens, drops,
    /// pins and Open With wait for the job, as they do for a sheet.
    /// Also held from a job's end until its problem sheet is done, through
    /// recovery, its alert and the sheet handoff; the problem sheet is its
    /// own window, so its Done and Undo still work.
    var isProgressFlowLocking: Bool { progressFlow?.showsPanel == true || sourceOperationProblem != nil }

    /// The problem sheet once recovery and its alert are done, so the
    /// order is panel, recovery overlay, alert, problem sheet.
    var presentableSourceOperationProblem: SourceOperationProblem? {
        guard !isRecoveringInterruptedOperations,
              !operationRecoveryReportRequiresAcknowledgement else { return nil }
        return sourceOperationProblem
    }

    var progressPanelState: ProgressPanelState? {
        guard let flow = progressFlow, flow.showsPanel else { return nil }
        switch flow.kind {
        case .cleanUp: return cleanUpProgress.map(ProgressPanelState.cleanUp)
        case .rename: return organizationProgress.map { .sourceOperation(.rename, $0) }
        case .organize: return organizationProgress.map { .sourceOperation(.organization, $0) }
        }
    }
}
