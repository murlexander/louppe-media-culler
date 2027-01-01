import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Top-level switch between the three app phases:
/// welcome screen → scanning progress → the culling session.
struct RootView: View {
    @ObservedObject var store: SessionStore
    @StateObject var folderOpening: FolderOpening
    /// Only the app itself looks for cameras; tests and captures bring their own or none.
    private let cameras: ConnectedCamerasStore
    @State private var isFolderDropTarget = false
    @State private var welcomeContentSize: CGSize = .zero
    @State private var warningHeight: CGFloat = 0
    @State private var availableContentSize: CGSize?
    @StateObject private var windowSheet = WindowSheetState()
    @State var isProgressPanelShowing = false
    /// The problem sheet requested once the window had no sheet, so it never
    /// races a closing Rename or Organize sheet or the recovery alert.
    @State private var requestedSourceProblemID: UUID?

    init(store: SessionStore, folderOpening: FolderOpening? = nil, cameras: ConnectedCamerasStore = .none) {
        self.store = store
        self.cameras = cameras
        _folderOpening = StateObject(wrappedValue: folderOpening ?? FolderOpening())
    }

    var body: some View {
        Group {
            // A large folder's opening and Ready share one SessionView, so the
            // toolbar, panes and key monitor stay mounted across publication.
            if windowLayout == .session {
                SessionView(store: store)
            } else if case .scanning(let found) = store.phase {
                // A Rename or Organize result stays up through its refresh,
                // below the scanning status rather than over it.
                VStack(spacing: 32) {
                    ScanningView(store: store, found: found)
                    statusNoticeOverlay
                }
            } else {
                WelcomeView(
                    store: store,
                    availableScreenWidth: welcomeLayoutWidth,
                    connectedCameras: cameras,
                    scrollsVertically: MainWindowLayout.welcome.needsVerticalScrolling(
                        measuredWelcome: welcomeContentSize,
                        warningHeight: warningHeight,
                        availableContentSize: availableContentSize
                    ),
                    isFolderDropTarget: isFolderDropTarget,
                    onContentSizeChange: { welcomeContentSize = $0 }
                )
            }
        }
        // The progress panel's lock: nothing under it takes clicks or focus,
        // and once the panel shows, VoiceOver reaches only the panel.
        .disabled(store.isProgressFlowLocking)
        .allowsHitTesting(!store.isProgressFlowLocking)
        .accessibilityHidden(isProgressPanelShowing)
        .environment(\.isCoveredByProgressPanel, isProgressPanelShowing)
        .onAppear {
            folderOpening.store = store
            cameras.connected = { [weak store = self.store] in store?.cameraDidConnect($0) }
            store.listedCamera = { [weak cameras = self.cameras] key in cameras?.cameras.first { $0.key == key } }
        }
        .contentShape(Rectangle())
        .onDrop(
            of: [UTType.fileURL.identifier],
            isTargeted: $isFolderDropTarget,
            perform: { providers in
                // Louppe's own drag-out carries photos, not a folder to open.
                guard !OriginalFileDragSource.hasActiveSession else { return false }
                return folderOpening.openDroppedFolder(providers)
            }
        )
        .overlay {
            // A locked window offers no drop target; a drop still explains why.
            if isFolderDropTarget, !OriginalFileDragSource.hasActiveSession, !store.isProgressFlowLocking {
                FolderDropTargetOverlay()
            }
        }
        // Hosted here rather than in SessionView, which the refresh after a
        // Rename or Organize replaces with the scanning view (shown there).
        .overlay {
            if windowLayout != .scanning {
                // A result panel already showing when a job starts is locked too.
                statusNoticeOverlay
                    .disabled(store.isProgressFlowLocking)
                    .allowsHitTesting(!store.isProgressFlowLocking)
                    .accessibilityHidden(isProgressPanelShowing)
            }
        }
        // Each result panel shows, times and is spoken only once the window
        // has no sheet (a closing sheet would cover it and own VoiceOver).
        .modifier(StatusNoticeHosting(store: store, sheetState: windowSheet))
        #if APP_STORE
        // A queued review prompt waits for any result panel to close.
        .onChange(of: store.statusNotice == nil) { _, isCleared in
            if isCleared { store.appStoreReviewPrompt.jobDidSettle(store: store) }
        }
        #endif
        // Not presented by SessionView either, which the refresh after a move
        // swaps for the scanning view: a result with problems stays up through it.
        .sheet(isPresented: $store.isOrganizePresented) {
            OrganizeSourceView(store: store)
        }
        .sheet(isPresented: $store.isRenamePresented) {
            RenameFilesView(store: store)
        }
        .sheet(item: sourceOperationProblem) { problem in
            SourceOperationProblemSheet(store: store, problem: problem)
        }
        .sheet(isPresented: $store.isPhotosLibraryPresented) {
            PhotosLibraryView(store: store, browser: store.photosBrowser)
        }
        // Export and Add to Album are presented here too: a result that
        // reopens after its job stays up through the refresh that follows
        // recovery, and a lost session retires it (`retireSessionSheets`).
        .sheet(isPresented: $store.isExportPresented, onDismiss: { store.exportSheetDidDismiss() }) {
            ExportView(store: store)
        }
        .sheet(isPresented: $store.isPhotosOrganizationPresented, onDismiss: { store.dismissPhotosOrganization() }) {
            PhotosOrganizationView(
                model: store.photosOrganizationModel,
                onConfirm: { store.confirmPhotosOrganization($0) },
                onDismiss: { store.dismissPhotosOrganization() },
                onReload: { store.reloadPhotosOrganization() })
        }
        // A job's follow-up sheet (a problem result, the album count report,
        // the Photos chooser after Cancel or a failure, the Export result)
        // opens once the window has no sheet, and the lock passes to it once
        // it attaches.
        .onChange(of: PendingSheets(problem: store.presentableSourceOperationProblem?.id,
                                    albumResult: store.isPhotosOrganizationResultPending,
                                    photosChooser: store.isPhotosChooserReturnPending,
                                    exportResult: store.isExportResultPresentable,
                                    isSheetFree: windowSheet.isSheetFree), initial: true) { _, pending in
            if pending.problem == nil { requestedSourceProblemID = nil }
            guard pending.isSheetFree else {
                store.followUpSheetDidAttach()
                return
            }
            if let problem = pending.problem { requestedSourceProblemID = problem }
            if pending.albumResult { store.presentPendingPhotosOrganizationResult() }
            if pending.photosChooser { store.presentPendingPhotosChooser() }
            if pending.exportResult { store.presentPendingExportResult() }
        }
        // Copy's ✕ on the panel asks here; the dialog owns Escape meanwhile.
        .background { CopyStopConfirmation(store: store, relay: store.exportPanelRelay) }
        .modifier(SupportLetterHosting(store: store, asks: store.supportAsks,
                                       isWindowQuiet: windowSheet.isSheetFree && folderOpening.error == nil))
        .accessibilityHidden(store.isRecoveringInterruptedOperations)
        .tint(Color.louppeAccent)
        .toggleStyle(LouppeToggleStyle())
        // Info's container takes the whole window whatever is reserved above
        // it, so a session moves down and Welcome keeps its safe area.
        .padding(.top, windowLayout == .session ? warningHeight : 0)
        .overlay(alignment: .top) { if windowLayout == .session { banners } }
        .safeAreaInset(edge: .top, spacing: 0) { if windowLayout != .session { banners } }
        .frame(
            minWidth: minimumContentSize.width,
            minHeight: minimumContentSize.height
        )
        .onChange(of: windowLayout, initial: true) { _, layout in
            // Let Welcome measure its current sources again on Back.
            if layout != .welcome { welcomeContentSize = .zero }
        }
        .onPreferenceChange(WindowWarningSizeKey.self) { warningHeight = $0.height }
        // After the inset, like the recovery overlay, so the panel centers
        // on the whole window; recovery follows the job and sits above it.
        .overlay {
            ProgressPanelLayer(store: store, sheetState: windowSheet, isShowing: $isProgressPanelShowing)
        }
        .overlay {
            if store.isRecoveringInterruptedOperations {
                InterruptedOperationRecoveryOverlay()
            }
        }
        .alert(
            L10n.text("Interrupted operation recovered"),
            isPresented: operationRecoveryReportIsPresented
        ) {
            Button(L10n.text("OK")) {
                store.dismissOperationRecoveryReport()
            }
        } message: {
            Text(recoveryMessage)
        }
        // Undo's save failed before the restore began: nothing moved.
        .alert(
            store.sourceRestoreSaveFailure?.kind == .organization
                ? L10n.text("The previous folder layout could not be restored.")
                : L10n.text("The previous filenames could not be restored."),
            isPresented: .presence({ store.sourceRestoreSaveFailure != nil },
                                   onDismiss: { store.dismissSourceRestoreSaveFailure() })
        ) {
            Button(L10n.text("Retry")) { store.retrySourceRestore() }
            Button(L10n.text("Cancel"), role: .cancel) { store.dismissSourceRestoreSaveFailure() }
        } message: {
            Text(L10n.text("Louppe could not save the current ratings safely, so nothing was restored. Retry, or restore later with ⌘Z."))
        }
        // The same NSWindow survives all three phases. Welcome/Scanning use a
        // compact full-size-content layout; the active session expands and
        // opts out so photos cannot scroll behind the glass toolbar.
        .background(WindowContentLayout(
            layout: windowLayout,
            minimumContentSize: minimumContentSize,
            locksClose: store.isProgressFlowLocking,
            onAvailableContentSizeChange: { availableContentSize = $0 }
        ))
    }

    // MARK: - Status notice

    private var statusNoticeOverlay: some View {
        StatusNoticeLayer(store: store, sheetState: windowSheet)
    }

    private var welcomeLayoutWidth: CGFloat {
        // The display, not the previous review frame, sets Welcome's opening size.
        return availableContentSize?.width ?? NSScreen.main?.visibleFrame.width ?? 1280
    }

    private var windowLayout: MainWindowLayout {
        switch store.phase {
        case .welcome:
            return .welcome
        case .scanning:
            return store.openingSession == nil ? .scanning : .session
        case .ready:
            return .session
        }
    }

    private var minimumContentSize: CGSize {
        windowLayout.minimumContentSize(
            measuredWelcome: welcomeContentSize,
            warningHeight: warningHeight,
            availableContentSize: availableContentSize
        )
    }

    private var sourceOperationProblem: Binding<SourceOperationProblem?> {
        Binding(
            get: {
                store.presentableSourceOperationProblem.flatMap { $0.id == requestedSourceProblemID ? $0 : nil }
            },
            set: { if $0 == nil { store.dismissSourceOperationProblem() } }
        )
    }

    private struct PendingSheets: Equatable {
        let problem: UUID?
        let albumResult: Bool
        let photosChooser: Bool
        let exportResult: Bool
        let isSheetFree: Bool
    }

    private var operationRecoveryReportIsPresented: Binding<Bool> {
        Binding(
            get: {
                store.operationRecoveryReportRequiresAcknowledgement
            },
            set: {
                if !$0 { store.dismissOperationRecoveryReport() }
            }
        )
    }

    private var recoveryMessage: String {
        guard let report = store.operationRecoveryReport else { return "" }
        let interruptionPrefix = store.operationRecoveryCause.map {
            $0.hasSuffix(".") ? "\($0) " : "\($0). "
        } ?? ""
        var actions: [String] = []
        if report.preservedCopies > 0 {
            actions.append(L10n.plural("kept %lld completed copies at the destination", report.preservedCopies))
        }
        if report.preservedMoves > 0 {
            actions.append(L10n.plural("kept %lld completed Move files at the destination", report.preservedMoves))
        }
        if report.restoredFiles > 0 {
            actions.append(L10n.plural("restored %lld original files", report.restoredFiles))
        }
        if report.removedPartialCopies > 0 {
            actions.append(L10n.plural("removed %lld incomplete copies", report.removedPartialCopies))
        }
        // The Arabic sentence can start with the Latin word "Louppe".
        return L10n.paragraph(interruptionPrefix
            + L10n.text("Louppe \(actions.joined(separator: L10n.text(" and "))). No existing file was overwritten."))
    }
}

struct WindowWarningSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value.width = max(value.width, next.width)
        value.height = max(value.height, next.height)
    }
}
