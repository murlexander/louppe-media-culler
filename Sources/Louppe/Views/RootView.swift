import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Top-level switch between the three app phases:
/// welcome screen → scanning progress → the culling session.
struct RootView: View {
    @ObservedObject var store: SessionStore
    @StateObject private var folderOpening: FolderOpening
    @State private var isFolderDropTarget = false
    @AppStorage(EarlyUserFeedback.shownKey) private var hasShownEarlyUserFeedback = false
    @State private var welcomeContentSize: CGSize = .zero
    @State private var warningHeight: CGFloat = 0
    @State private var availableContentSize: CGSize?
    @StateObject private var windowSheet = WindowSheetState()
    @State private var isProgressPanelShowing = false
    /// The problem sheet requested once the window had no sheet, so it never
    /// races a closing Rename or Organize sheet or the recovery alert.
    @State private var requestedSourceProblemID: UUID?

    init(store: SessionStore, folderOpening: FolderOpening? = nil) {
        self.store = store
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
                    scrollsVertically: MainWindowLayout.welcome.needsVerticalScrolling(
                        measuredWelcome: welcomeContentSize,
                        warningHeight: warningHeight,
                        availableContentSize: availableContentSize
                    ),
                    isFolderDropTarget: isFolderDropTarget
                )
            }
        }
        // The progress panel's lock: nothing under it takes clicks or focus,
        // and once the panel shows, VoiceOver reaches only the panel.
        .disabled(store.isProgressFlowLocking)
        .allowsHitTesting(!store.isProgressFlowLocking)
        .accessibilityHidden(isProgressPanelShowing)
        .environment(\.isCoveredByProgressPanel, isProgressPanelShowing)
        .onAppear { folderOpening.store = store }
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
            if isCleared { store.appStoreReviewPrompt.exportDidDismiss(store: store) }
        }
        #endif
        // Rename and Organize are presented here, not by SessionView: the
        // refresh after a move swaps SessionView for the scanning view, and a
        // result with problems must stay up through it.
        .sheet(isPresented: $store.isOrganizePresented) {
            OrganizeSourceView(store: store)
        }
        .sheet(isPresented: $store.isRenamePresented) {
            RenameFilesView(store: store)
        }
        // A result with problems, after the panel, recovery and its alert.
        .sheet(item: sourceOperationProblem) { problem in
            SourceOperationProblemSheet(store: store, problem: problem)
        }
        .onChange(of: SourceProblemRequest(id: store.presentableSourceOperationProblem?.id,
                                           isSheetFree: windowSheet.isSheetFree),
                  initial: true) { _, request in
            if request.id == nil {
                requestedSourceProblemID = nil
            } else if request.isSheetFree {
                requestedSourceProblemID = request.id
            }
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
        .sheet(isPresented: $store.isPhotosOrganizationPresented,
               onDismiss: { store.photosOrganizationSheetDidDismiss() }) {
            PhotosOrganizationView(
                model: store.photosOrganizationModel,
                onConfirm: { store.confirmPhotosOrganization($0) },
                onDismiss: { store.dismissPhotosOrganization() },
                onReload: { store.reloadPhotosOrganization() })
        }
        // A job's follow-up sheet (the album count report, the Photos chooser
        // after Cancel or a failure) opens once the window has no sheet, and
        // the lock passes to it once it attaches.
        .onChange(of: PendingSheets(albumResult: store.isPhotosOrganizationResultPresentable,
                                    photosChooser: store.isPhotosChooserReturnPending,
                                    exportResult: store.isExportResultPresentable,
                                    isSheetFree: windowSheet.isSheetFree), initial: true) { _, pending in
            guard pending.isSheetFree else {
                store.followUpSheetDidAttach()
                return
            }
            if pending.albumResult { store.presentPendingPhotosOrganizationResult() }
            if pending.photosChooser { store.presentPendingPhotosChooser() }
            if pending.exportResult { store.presentPendingExportResult() }
        }
        // Copy's ✕ on the panel asks here; the dialog owns Escape meanwhile.
        .background { CopyStopConfirmation(store: store, relay: store.exportPanelRelay) }
        .sheet(isPresented: $store.isEarlyUserFeedbackPresented) {
            EarlyUserFeedbackView()
                .onAppear { hasShownEarlyUserFeedback = true }
        }
        .task(id: canPresentEarlyUserFeedback) {
            if canPresentEarlyUserFeedback {
                store.isEarlyUserFeedbackPresented = true
            }
        }
        .accessibilityHidden(store.isRecoveringInterruptedOperations)
        // Give native selection and active controls the app accent.
        .tint(Color.louppeAccent)
        .toggleStyle(LouppeToggleStyle())
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let error = folderOpening.error {
                    StatusBanner(
                        systemImage: "folder.badge.questionmark",
                        emphasis: .warning,
                        dismissal: .init(label: L10n.text("Dismiss"), action: { folderOpening.error = nil })
                    ) {
                        Text(error)
                    }
                }
                if store.recoveryNeedsAttention {
                    RecoveryWarningBanner(
                        message: store.recoveryAttentionMessage
                            ?? L10n.text("Some interrupted files are still untouched."),
                        canRetry: store.canRetryInterruptedOperationRecovery,
                        retry: store.retryInterruptedOperationRecovery,
                        keepFilesAsTheyAre: store.keepInterruptedFilesAsTheyAre
                    )
                }
                if case .ready = store.phase, store.showsSessionRecoveryNotice {
                    SessionRecoveryBanner(store: store)
                }
                if let notice = store.nestedSessionMergeNotice {
                    StatusBanner(systemImage: "checkmark.circle",
                                 dismissal: .init(label: L10n.text("Dismiss notification"),
                                                  action: store.dismissNestedSessionMergeNotice)) {
                        Text(notice)
                    }
                }
                if let warning = store.persistenceWarning {
                    PersistenceWarningBanner(
                        message: warning,
                        showsRetry: store.canRetryPersistence,
                        retry: store.retryPersistence
                    )
                }
            }
            .accessibilityHidden(store.isRecoveringInterruptedOperations || isProgressPanelShowing)
            // The banners' Retry and Restore are part of the locked window.
            .disabled(store.isProgressFlowLocking)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: WindowWarningSizeKey.self,
                        value: geometry.size
                    )
                }
            }
        }
        .frame(
            minWidth: minimumContentSize.width,
            minHeight: minimumContentSize.height
        )
        .onChange(of: windowLayout, initial: true) { _, layout in
            // Let Welcome measure its current sources again on Back.
            if layout != .welcome { welcomeContentSize = .zero }
        }
        .onPreferenceChange(WelcomeContentSizeKey.self) { welcomeContentSize = $0 }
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
            isPresented: Binding(
                get: { store.sourceRestoreSaveFailure != nil },
                set: { if !$0 { store.dismissSourceRestoreSaveFailure() } }
            )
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
        // Use the display for source-column layout on both launch and Back.
        // The previous review frame must not set Welcome's opening size.
        return availableContentSize?.width ?? NSScreen.main?.visibleFrame.width ?? 1280
    }

    private var canPresentEarlyUserFeedback: Bool {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? ""
        guard EarlyUserFeedback.shouldPresent(
            version: version,
            hasBeenShown: hasShownEarlyUserFeedback
        ), !store.isFileOperationRunning,
           !store.isXMPPublicationRunning,
           !store.isSessionCommandPresentationActive else { return false }
        if case .scanning = store.phase { return false }
        return true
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
        let albumResult: Bool
        let photosChooser: Bool
        let exportResult: Bool
        let isSheetFree: Bool
    }

    private struct SourceProblemRequest: Equatable {
        let id: UUID?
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
        return interruptionPrefix
            + L10n.text("Louppe \(actions.joined(separator: L10n.text(" and "))). No existing file was overwritten.")
    }
}

private struct FolderDropTargetOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.louppeAccent, lineWidth: 3)
            .padding(4)
            .overlay {
                Label(L10n.text("Release to open this folder"), systemImage: "folder.badge.plus")
                    .font(.headline)
                    .padding(14)
                    .modifier(FloatingControlSurface(
                        shape: RoundedRectangle(cornerRadius: 10),
                        reduceTransparency: reduceTransparency,
                        contrast: contrast,
                        role: .panel
                    ))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct InterruptedOperationRecoveryOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @AccessibilityFocusState private var isAccessibilityFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(L10n.text("Recovering interrupted files"))
            Text(L10n.text("Making interrupted file operations safe…"))
                .font(.headline)
            Text(L10n.text("Checking files before opening the folder."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .modifier(FloatingControlSurface(
            shape: RoundedRectangle(cornerRadius: 14),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            role: .panel
        ))
        .shadow(radius: 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.18))
        .accessibilityElement(children: .combine)
        .accessibilityFocused($isAccessibilityFocused)
        .onAppear { isAccessibilityFocused = true }
    }
}

private struct RecoveryWarningBanner: View {
    let message: String
    let canRetry: Bool
    let retry: () -> Void
    let keepFilesAsTheyAre: () -> Void

    var body: some View {
        StatusBanner(
            systemImage: "exclamationmark.triangle.fill",
            emphasis: .warning,
            voiceOverLabel: L10n.text("Interrupted operation warning. \(message)"),
            focusOnAppear: true
        ) {
            Text(message)
        } actions: {
            Button(L10n.text("Keep Files As They Are"), action: keepFilesAsTheyAre)
                .disabled(!canRetry)
            Button(L10n.text("Retry Recovery"), action: retry)
                .disabled(!canRetry)
        }
    }
}

/// Visible but non-modal: review can continue while a read-only folder uses
/// the backup, and an unsafe save can be retried without dismissing an alert.
private struct PersistenceWarningBanner: View {
    let message: String
    let showsRetry: Bool
    let retry: () -> Void

    var body: some View {
        StatusBanner(
            systemImage: "exclamationmark.triangle.fill",
            emphasis: .warning,
            voiceOverLabel: L10n.text("Session save warning. \(message)"),
            focusOnAppear: true
        ) {
            Text(message)
        } actions: {
            if showsRetry {
                Button(L10n.text("Retry Saving"), action: retry)
            }
        }
    }
}

/// Welcome reports its padded intrinsic content before its outer fill frame.
/// The measurement therefore describes needed space, not the current window.
struct WelcomeContentSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value.width = max(value.width, next.width)
        value.height = max(value.height, next.height)
    }
}

private struct WindowWarningSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value.width = max(value.width, next.width)
        value.height = max(value.height, next.height)
    }
}

enum MainWindowLayout: Equatable {
    case welcome
    case scanning
    case session

    var usesFullSizeContent: Bool { self != .session }

    var minimumContentSize: CGSize {
        switch self {
        case .welcome:
            return CGSize(width: 456, height: 180)
        case .scanning:
            return CGSize(width: 520, height: 520)
        case .session:
            return CGSize(width: 900, height: 600)
        }
    }

    func minimumContentSize(
        measuredWelcome: CGSize,
        warningHeight: CGFloat,
        availableContentSize: CGSize? = nil
    ) -> CGSize {
        let measured = self == .welcome ? measuredWelcome : .zero
        let requiredHeight = ceil(max(minimumContentSize.height, measured.height)
            + max(0, warningHeight))
        return CGSize(
            width: ceil(max(minimumContentSize.width, measured.width)),
            height: self == .welcome
                ? min(requiredHeight, availableContentSize?.height ?? requiredHeight)
                : requiredHeight
        )
    }

    func needsVerticalScrolling(
        measuredWelcome: CGSize,
        warningHeight: CGFloat,
        availableContentSize: CGSize?
    ) -> Bool {
        guard self == .welcome, let availableContentSize else { return false }
        return ceil(measuredWelcome.height + max(0, warningHeight))
            > availableContentSize.height
    }

    var preferredContentSize: CGSize {
        switch self {
        case .welcome:
            return minimumContentSize
        case .scanning:
            return CGSize(width: 560, height: 560)
        case .session:
            return CGSize(width: 1100, height: 700)
        }
    }
}

/// Keeps the persistent app window's size and content layout in sync with the
/// current SwiftUI phase. Window corner geometry remains entirely system-owned.
struct WindowContentLayout: NSViewRepresentable {
    let layout: MainWindowLayout
    /// Required usable area, excluding the native titlebar and toolbar.
    let minimumContentSize: CGSize
    /// A running job's lock disables the close button, so neither it nor ⌘W
    /// (`performClose`) closes the window mid-job.
    var locksClose = false
    var onAvailableContentSizeChange: (CGSize) -> Void = { _ in }
    var onCurrentContentSizeChange: (CGSize) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = Configurator()
        view.windowLayout = layout
        view.minimumContentSize = minimumContentSize
        view.locksClose = locksClose
        view.onAvailableContentSizeChange = onAvailableContentSizeChange
        view.onCurrentContentSizeChange = onCurrentContentSizeChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? Configurator else { return }
        view.windowLayout = layout
        view.minimumContentSize = minimumContentSize
        view.locksClose = locksClose
        view.onAvailableContentSizeChange = onAvailableContentSizeChange
        view.onCurrentContentSizeChange = onCurrentContentSizeChange
        view.apply()
    }

    final class Configurator: NSView {
        var windowLayout = MainWindowLayout.welcome
        var minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        var locksClose = false
        private var appliedLayout: MainWindowLayout?
        private var hasPresentedSession = false
        private var sessionFrame: CGRect?
        private var hasManuallyResizedWelcome = false
        var onAvailableContentSizeChange: (CGSize) -> Void = { _ in }
        var onCurrentContentSizeChange: (CGSize) -> Void = { _ in }
        private var reportedCurrentContentSize: CGSize?
        private var isApplying = false
        private var reportedAvailableContentSize: CGSize?
        private var shouldFitToCurrentScreen = false

        deinit { NotificationCenter.default.removeObserver(self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeScreenNotification, object: nil
            )
            NotificationCenter.default.removeObserver(
                self, name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.willStartLiveResizeNotification, object: nil
            )
            if let window {
                window.autorecalculatesKeyViewLoop = true
                NotificationCenter.default.addObserver(
                    self, selector: #selector(screenChanged),
                    name: NSWindow.didChangeScreenNotification, object: window
                )
                // Resolution, scaling, and display arrangement can change
                // while this window remains on the same NSScreen instance.
                NotificationCenter.default.addObserver(
                    self, selector: #selector(screenChanged),
                    name: NSApplication.didChangeScreenParametersNotification, object: nil
                )
                NotificationCenter.default.addObserver(
                    self, selector: #selector(liveResizeStarted),
                    name: NSWindow.willStartLiveResizeNotification, object: window
                )
            }
            apply()
            // SwiftUI may install the native toolbar after attaching this
            // bridge. Recheck once then; later layout passes track its inset.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layout() {
            super.layout()
            apply()
        }

        @objc private func screenChanged() {
            shouldFitToCurrentScreen = true
            apply()
        }

        @objc private func liveResizeStarted() {
            guard windowLayout == .welcome, appliedLayout == .welcome else { return }
            hasManuallyResizedWelcome = true
        }

        private func reportAvailableContentSize(_ size: CGSize) {
            guard size != reportedAvailableContentSize else { return }
            reportedAvailableContentSize = size
            // Defer SwiftUI state changes out of native layout; retain only
            // the newest display/toolbar measurement during reflow.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedAvailableContentSize == size,
                      self.window != nil else { return }
                self.onAvailableContentSizeChange(size)
            }
        }

        private func reportCurrentContentSize(_ size: CGSize) {
            guard size != reportedCurrentContentSize else { return }
            reportedCurrentContentSize = size
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedCurrentContentSize == size,
                      self.window != nil else { return }
                self.onCurrentContentSizeChange(size)
            }
        }


        func apply() {
            guard let window, !isApplying else { return }
            isApplying = true
            defer { isApplying = false }
            if let close = window.standardWindowButton(.closeButton), close.isEnabled == locksClose {
                close.isEnabled = !locksClose
            }
            // Full-screen geometry belongs to AppKit. Retain the phase so
            // replacing a folder cannot resize or leave the full-screen space.
            if window.styleMask.contains(.fullScreen) {
                appliedLayout = windowLayout
                hasPresentedSession = hasPresentedSession || windowLayout == .session
                return
            }
            let previousFrame = window.frame
            let changedPhase = appliedLayout != windowLayout
            if changedPhase {
                if appliedLayout == .session { sessionFrame = previousFrame }
                if windowLayout == .welcome { hasManuallyResizedWelcome = false }
            }
            let preservedFrame: CGRect? = hasPresentedSession && changedPhase
                ? (windowLayout == .session ? sessionFrame ?? previousFrame : previousFrame)
                : nil
            if window.styleMask.contains(.fullSizeContentView) != windowLayout.usesFullSizeContent {
                if windowLayout.usesFullSizeContent {
                    window.styleMask.insert(.fullSizeContentView)
                } else {
                    window.styleMask.remove(.fullSizeContentView)
                }
            }

            // An empty but visible native title still reserves leading toolbar
            // space, pushing the principal title right in compact windows.
            let titleVisibility: NSWindow.TitleVisibility =
                windowLayout.usesFullSizeContent ? .hidden : .visible
            if window.titleVisibility != titleVisibility {
                window.titleVisibility = titleVisibility
            }

            let current = window.contentRect(forFrameRect: window.frame).size
            let usable = window.contentLayoutRect.size
            reportCurrentContentSize(usable)
            let covered = CGSize(
                width: max(0, current.width - usable.width),
                height: max(0, current.height - usable.height)
            )
            let available = window.screen.map {
                window.contentRect(forFrameRect: $0.visibleFrame).size
            }
            if let available {
                reportAvailableContentSize(CGSize(
                    width: max(1, available.width - covered.width),
                    height: max(1, available.height - covered.height)
                ))
            }
            let nativeMinimum = CGSize(
                width: minimumContentSize.width + covered.width,
                height: windowLayout == .welcome
                    ? min(minimumContentSize.height + covered.height,
                          available?.height ?? .greatestFiniteMagnitude)
                    : minimumContentSize.height + covered.height
            )
            window.contentMinSize = nativeMinimum

            appliedLayout = windowLayout
            var target = current
            if changedPhase {
                let preferred = CGSize(
                    width: windowLayout.preferredContentSize.width + covered.width,
                    height: windowLayout.preferredContentSize.height + covered.height
                )
                if windowLayout == .session && !hasPresentedSession {
                    target = available ?? preferred
                    hasPresentedSession = true
                } else {
                    // Switching full-size content changes the content rect.
                    // Convert the old frame using the new style to preserve
                    // the chosen review frame across new folders, even after
                    // Welcome temporarily uses a smaller window.
                    target = window.contentRect(forFrameRect: preservedFrame ?? previousFrame).size
                }
            }
            if windowLayout == .welcome && !hasManuallyResizedWelcome && !window.inLiveResize {
                // Keep fitting through deferred content measurement, toolbar
                // installation and native frame restoration. Only a real edge
                // drag opts out, for this presentation of Welcome.
                target = nativeMinimum
            }
            target.width = max(target.width, nativeMinimum.width)
            target.height = max(target.height, nativeMinimum.height)
            if windowLayout == .session, shouldFitToCurrentScreen, let available {
                target.width = max(available.width, nativeMinimum.width)
                target.height = max(available.height, nativeMinimum.height)
                shouldFitToCurrentScreen = false
            }
            if windowLayout == .welcome, let available {
                // Vertical overflow remains reachable through the welcome
                // scroll fallback. Width waits for the columns to reflow.
                target.height = min(target.height, available.height)
                if shouldFitToCurrentScreen, nativeMinimum.width <= available.width {
                    target.width = min(target.width, available.width)
                    shouldFitToCurrentScreen = false
                }
            }
            guard target != current || preservedFrame != nil else { return }
            if target != current { window.setContentSize(target) }
            // AppKit can shift the origin when toggling full-size content or
            // resizing content around a new titlebar. Restore the chosen
            // position even if the final content size already matches.
            if let preservedFrame {
                window.setFrameOrigin(preservedFrame.origin)
            }
            keepWindowOnScreen(window)
        }

        private func keepWindowOnScreen(_ window: NSWindow) {
            guard let visible = window.screen?.visibleFrame,
                  window.frame.width <= visible.width,
                  window.frame.height <= visible.height else { return }
            let origin = CGPoint(
                x: min(max(window.frame.minX, visible.minX), visible.maxX - window.frame.width),
                y: min(max(window.frame.minY, visible.minY), visible.maxY - window.frame.height)
            )
            if window.frame.origin != origin { window.setFrameOrigin(origin) }
        }
    }
}
