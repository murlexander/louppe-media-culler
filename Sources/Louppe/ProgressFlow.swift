import Foundation

/// A job reported by the glass progress panel (`ProgressPanelLayer`) that
/// locks the window while it runs: no clicks, review keys, menus or toolbar
/// reach the session until it ends. Sheets set a job up; the panel reports
/// it. The store holds at most one (`SessionStore.progressFlow`).
struct ProgressFlow: Equatable {
    enum Kind: Equatable {
        case cleanUp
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
}

extension SessionStore {
    /// The window lock: part of `isSessionCommandPresentationActive`, so
    /// menus, ⌘O, the Command Palette, the key monitor, Finder opens, drops,
    /// pins and Open With wait for the job, as they do for a sheet.
    var isProgressFlowLocking: Bool { progressFlow?.showsPanel == true }

    var progressPanelState: ProgressPanelState? {
        guard let flow = progressFlow, flow.showsPanel else { return nil }
        switch flow.kind {
        case .cleanUp: return cleanUpProgress.map(ProgressPanelState.cleanUp)
        }
    }
}
