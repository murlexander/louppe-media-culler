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
        /// Adding to an Apple Photos album, once PhotoKit work begins.
        case addToAlbum
        /// Clean Up in an Apple Photos review: asking what can go, then deleting it.
        case photosDeletion
        /// Opening an Apple Photos selection: saving decisions, then
        /// preparing its items.
        case photosOpen
        /// Export's Copy or Move, once files start to change.
        case export
        /// Metadata (XMP) writing sidecars, after its review.
        case xmp
        /// Listing a camera's photos, from Welcome.
        case cameraOpening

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
        /// A command with no setup sheet (Rescan continuing a Photos review).
        case command
    }

    let kind: Kind
    let origin: Origin
    /// This job, not an earlier one that ended in the same update: the
    /// panel's delay and latch belong to it.
    let id = UUID()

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
struct SourceRestoreSaveFailure: Equatable {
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
    /// What the job is doing now, above the notes ("Finishing and checking…").
    var statuses: [String] = []
    var notes: [String] = []
    /// Identifies the step for VoiceOver, which hears each step's headline
    /// once; a headline that carries a count names its step here.
    var step: String?

    var announcedStep: String { step ?? headline }

    /// `stop` is there on a camera, where every photo is copied first.
    static func cleanUp(_ progress: CleanUpProgress, stop: CancelFlag? = nil, stopping: @escaping () -> Void = {}) -> ProgressPanelState {
        let count = L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)])
        return ProgressPanelState(
            headline: progress.title,
            progress: .determinate(value: Double(progress.done), total: Double(max(progress.total, 1)),
                                   summary: count),
            accessibilityLabel: progress.title,
            stop: stop.map { stop in
                OperationProgressStop(title: stop.isSet ? L10n.text("Stopping…") : L10n.text("Stop"), isEnabled: !stop.isSet, action: stopping)
            },
            notes: stop == nil ? [] : [L10n.text("Each photo is copied to this Mac’s Trash before it is deleted from the camera.")]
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

extension ProgressPanelState {
    /// Adding to an album: the worker's step and count, and Cancel, which
    /// finishes and checks the current update.
    static func album(message: String, completed: Int, total: Int, cancelling: Bool,
                      cancel: @escaping () -> Void) -> ProgressPanelState {
        ProgressPanelState(
            headline: message,
            progress: total > 0
                ? .determinate(value: Double(max(0, min(completed, total))), total: Double(total),
                               summary: L10n.plural("%@ of %lld items processed", total,
                                                    arguments: [L10n.number(max(0, completed))]))
                : .indeterminate,
            accessibilityLabel: L10n.text("Album update progress"),
            stop: OperationProgressStop(title: cancelling ? L10n.text("Cancelling…") : L10n.text("Cancel"),
                                        isEnabled: !cancelling, action: cancel),
            statuses: cancelling ? [L10n.text("Finishing and checking the current update…")] : [],
            notes: [L10n.text("Cancel finishes and checks the current update. Completed additions remain in Photos.")]
        )
    }

    /// Clean Up in a Photos review. Only the check before the question can be cancelled; macOS asks the rest.
    static func photosDeletion(check: CancelFlag?, cancel: @escaping () -> Void) -> ProgressPanelState {
        let headline = check == nil ? L10n.text("Deleting from Photos…") : L10n.text("Checking what can be deleted…")
        return ProgressPanelState(
            headline: headline, progress: .indeterminate, accessibilityLabel: headline,
            stop: check.map { OperationProgressStop(title: L10n.text("Cancel"), isEnabled: !$0.isSet, action: cancel) },
            notes: check == nil ? [L10n.text("macOS asks before anything is deleted.")] : [])
    }

    /// Opening a Photos selection: saving decisions (moving bar), then
    /// preparing items, whose count is the headline.
    static func photosOpening(_ progress: PhotosBatchProgress?, cancel: @escaping () -> Void) -> ProgressPanelState {
        let stop = OperationProgressStop(title: L10n.text("Cancel"), action: cancel)
        let note = L10n.text("Opening the selection does not download its originals.")
        guard let progress else {
            let saving = L10n.text("Saving decisions before opening Photos…")
            return ProgressPanelState(headline: saving, progress: .indeterminate, accessibilityLabel: saving,
                                      stop: stop, notes: [note])
        }
        let preparing = L10n.plural("Preparing %@ of %lld items…", progress.total, arguments: [L10n.number(progress.completed)])
        // The headline is the count, so there is no separate count line.
        return ProgressPanelState(
            headline: preparing,
            progress: .determinate(value: Double(progress.completed) + progress.downloadFraction,
                                   total: Double(max(1, progress.total)), summary: nil),
            accessibilityLabel: preparing, stop: stop, notes: [note], step: "photos.preparing")
    }
}

extension ProgressPanelState {
    /// Copy or Move. Copy's ✕ asks first ("Stop copying?"); while that
    /// dialog is open Escape belongs to it. Move can't stop: no ✕.
    static func export(mode: ExportMode, completedBytes: Int64, totalBytes: Int64, isPhotos: Bool,
                       photosOriginalProgress: Double, isStopping: Bool, isConfirmingStop: Bool,
                       requestStop: @escaping () -> Void) -> ProgressPanelState {
        let completed = isPhotos ? completedBytes.formatted(.number.locale(L10n.locale))
            : ByteCountFormatter.string(fromByteCount: max(0, completedBytes), countStyle: .file)
        let total = isPhotos ? totalBytes.formatted(.number.locale(L10n.locale))
            : ByteCountFormatter.string(fromByteCount: max(0, totalBytes), countStyle: .file)
        let value = Double(max(0, completedBytes)) + (isPhotos ? photosOriginalProgress : 0)
        let working = isPhotos ? L10n.text("Downloading and copying originals…")
            : mode == .copy ? L10n.text("Copying media…") : L10n.text("Moving media…")
        let stopping = mode == .copy && isStopping
        var notes: [String] = []
        if isPhotos { notes.append(L10n.text("Progress counts original files. iCloud downloads may take longer.")) }
        notes.append(KeepOpenNote.export(mode))
        return ProgressPanelState(
            headline: stopping ? L10n.text("Stopping…") : working,
            progress: .determinate(value: value, total: Double(max(totalBytes, 1)),
                                   summary: mode == .copy ? L10n.text("\(completed) of \(total) copied")
                                       : L10n.text("\(completed) of \(total) moved")),
            accessibilityLabel: mode == .copy ? L10n.text("Copying media") : L10n.text("Moving media"),
            stop: mode == .copy
                ? OperationProgressStop(title: stopping ? L10n.text("Stopping…") : L10n.text("Stop Copying…"),
                                        isEnabled: !stopping, focusesOnAppear: !stopping,
                                        handlesEscape: !isConfirmingStop, action: requestStop)
                : nil,
            notes: notes)
    }

    /// Metadata (XMP) writing its sidecars; after Stop, the current sidecar
    /// finishes first and nothing can be stopped again.
    static func xmp(_ state: XMPPublicationLifecycleState, stop: @escaping () -> Void) -> ProgressPanelState? {
        switch state {
        case .publishing(let done, let total):
            let title = L10n.text("Writing Metadata (XMP)…")
            // Until the worker knows its total, a moving bar rather than "0 of 0".
            return ProgressPanelState(
                headline: title,
                progress: total > 0
                    ? .determinate(value: Double(done), total: Double(total),
                                   summary: L10n.plural("%@ of %lld sidecar families", total,
                                                        arguments: [L10n.number(done)]))
                    : .indeterminate,
                accessibilityLabel: title,
                stop: OperationProgressStop(title: L10n.text("Stop Writing"), action: stop))
        case .cancelling:
            return ProgressPanelState(
                headline: L10n.text("Stopping at a safe boundary…"), progress: .indeterminate,
                accessibilityLabel: L10n.text("Stopping metadata work"),
                notes: [L10n.text("The current sidecar finishes safely first.")])
        default:
            return nil
        }
    }
}

extension ProgressPanelState {
    /// A full card's list can take a while, so it counts files.
    static func cameraOpening(_ found: Int, camera: String, isStopping: Bool, stop: @escaping () -> Void) -> ProgressPanelState {
        let headline = L10n.text("Opening “\(camera)”…")
        return ProgressPanelState(headline: headline, progress: .indeterminate, accessibilityLabel: headline,
                                  stop: OperationProgressStop(title: L10n.text("Cancel"), isEnabled: !isStopping,
                                                              focusesOnAppear: !isStopping, action: stop),
                                  statuses: [found > 0 ? L10n.plural("%lld items found", found) : L10n.text("A full card can take a few minutes.")])
    }
}

extension SessionStore {
    /// The window lock: part of `isSessionCommandPresentationActive`, so
    /// menus, ⌘O, the Command Palette, the key monitor, Finder opens, drops,
    /// pins and Open With wait for the job, as they do for a sheet.
    /// Also held from a job's end until its follow-up sheet (a problem, the
    /// album report, the Photos chooser) attaches, and through a problem
    /// sheet, recovery and its alert; a sheet is its own window, so its
    /// buttons still work.
    var isProgressFlowLocking: Bool {
        progressFlow?.showsPanel == true || sourceOperationProblem != nil
            || isPhotosOrganizationResultPending || isPhotosChooserReturnPending || isExportResultPending
    }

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
        case .cleanUp:
            return cleanUpProgress.map {
                .cleanUp($0, stop: cameraCleanUpStop) { [weak self] in
                    self?.cameraCleanUpStop?.set()
                    self?.objectWillChange.send()
                }
            }
        case .rename: return organizationProgress.map { .sourceOperation(.rename, $0) }
        case .organize: return organizationProgress.map { .sourceOperation(.organization, $0) }
        case .addToAlbum:
            guard case .working(let message, let completed, let total) = photosOrganizationModel.phase else { return nil }
            return .album(message: message, completed: completed, total: total,
                          cancelling: isPhotosOrganizationCancelling) { [weak self] in self?.cancelPhotosOrganization() }
        case .photosDeletion:
            return .photosDeletion(check: photosDeletionCheck) { [weak self] in
                self?.photosDeletionCheck?.set()
                self?.objectWillChange.send()
            }
        case .photosOpen:
            return .photosOpening(photosBrowser.progress) { [weak self] in self?.cancelPhotosOpening() }
        case .export:
            guard let exporter = exportFlow?.exporter,
                  case .working(let mode, let completed, let total) = exporter.state else { return nil }
            return .export(mode: mode, completedBytes: completed, totalBytes: total,
                           isPhotos: photosBatch?.mediaSession != nil,
                           photosOriginalProgress: exporter.photosOriginalProgress,
                           isStopping: exporter.isCancellingCopy,
                           isConfirmingStop: exporter.isCopyStopConfirmationPresented) { [weak exporter] in
                exporter?.requestCopyStopConfirmation()
            }
        case .xmp:
            return .xmp(xmpPublicationState) { [weak self] in self?.cancelXMPPublication() }
        case .cameraOpening:
            return cameraOpening.found.map {
                .cameraOpening($0, camera: cameraOpening.cameraName, isStopping: cameraOpening.isStopping) { [weak cameraOpening] in cameraOpening?.stop() }
            }
        }
    }
}

/// How far a running operation has come.
enum OperationProgress {
    /// A bar, read by VoiceOver as `summary`, with `summary` shown below it.
    /// A nil summary is for a headline that already gives the count.
    case determinate(value: Double, total: Double, summary: String?)
    /// A moving bar, until the step knows its total.
    case indeterminate
}

/// The ✕ that stops or cancels a running step. Escape runs every ✕;
/// Copy's still asks first ("Stop copying?").
struct OperationProgressStop {
    /// The action's name ("Stop Copying…", "Cancel"); its accessibility
    /// label and tooltip.
    let title: String
    var isEnabled = true
    /// VoiceOver lands on it when the step appears.
    var focusesOnAppear = false
    /// False while a dialog it opened ("Stop copying?") owns Escape.
    var handlesEscape = true
    let action: () -> Void
}

/// The progress line that asks to keep Louppe open, naming the operation.
enum KeepOpenNote {
    static func export(_ mode: ExportMode) -> String {
        mode == .move
            ? L10n.text("Keep Louppe open until moving finishes.")
            : L10n.text("Keep Louppe open until copying finishes.")
    }

    static func sourceOperation(_ kind: SourceFileChangeKind, action: SourceOrganizationProgress.Action) -> String {
        if action == .restoring { return L10n.text("Keep Louppe open until restoring finishes.") }
        return kind == .rename
            ? L10n.text("Keep Louppe open until renaming finishes.")
            : L10n.text("Keep Louppe open until moving finishes.")
    }
}
