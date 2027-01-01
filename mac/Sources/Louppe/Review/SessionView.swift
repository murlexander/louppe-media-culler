import SwiftUI
import AppKit

/// The open session: Gallery, Grid or Map, the toolbar, and every single-key shortcut
/// (`ReviewShortcuts` has the default keys).
///
/// While a large folder opens, the same view draws the read-only opening state, so
/// the toolbar and panes stay put at Ready. Until then it only reads
/// `store.openingSession` and writes nothing but the view mode, Browser and Info:
/// `store.items` is empty, and ratings, files, sorting, filters and saving wait
/// for the validated publication.
struct SessionView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.isCoveredByProgressPanel) private var isCoveredByProgressPanel
    @Environment(\.layoutDirection) var layoutDirection
    /// The window's width, in steps of ten points.
    @State var toolbarWidth: CGFloat = 900
    @State var statusWidth = ToolbarStatusWidth()
    @AppStorage(ReviewShortcutPreferences.preferenceKey) private var shortcutSettings = ""
    @AppStorage(CommandShortcutPreferences.preferenceKey) private var commandShortcutSettings = ""

    var shortcuts: ReviewShortcutPreferences {
        ReviewShortcutPreferences.decode(shortcutSettings)
    }

    var commandShortcuts: CommandShortcutPreferences {
        CommandShortcutPreferences.decode(commandShortcutSettings)
    }

    var opening: OpeningSessionState? { store.openingSession }
    var isOpening: Bool { opening != nil }

    /// The opening state owns Gallery/Grid until Ready adopts it.
    var effectiveViewMode: ViewMode { opening?.viewMode ?? store.viewMode }

    /// The archive folder index is published only at Ready.
    var hasLeadingPaneFolders: Bool { !isOpening && store.hasArchiveFolders }

    /// A remembered folder shown during opening has Ready's Folders pane.
    var openingHasFolders: Bool { opening?.scope != nil }

    var isLeadingPaneVisible: Bool {
        guard let opening else { return store.isLeadingPaneVisible }
        return store.showBrowser && (opening.viewMode.hasBrowser || openingHasFolders)
    }

    var viewModeSelection: Binding<ViewMode> {
        guard let opening else { return $store.viewMode }
        return Binding(get: { opening.viewMode }, set: { opening.viewMode = $0 })
    }

    var reviewShortcutContext: ReviewShortcutContext {
        if let opening {
            // No playback or seeking starts before Ready.
            return ReviewShortcutContext(viewMode: opening.viewMode,
                                         mediaKind: opening.currentItem?.mediaKind,
                                         isPlayable: false)
        }
        let frame = store.drawWindowFrame()
        return ReviewShortcutContext(viewMode: store.viewMode, mediaKind: frame.mediaKind, isPlayable: frame.isPlayable)
    }

    var body: some View {
        // One view for the inspector's split. It replaces a view of another kind, as
        // Ready is to the opening, and then the whole toolbar is made again.
        ZStack { mainContent }
            // Does nothing before Ready; the phase change starts it after opening.
            .onAppear { store.startQualityCueAnalysis() }
            .toolbar { toolbarContent }
            // One inspector host for Opening and Ready, outside the Gallery/Grid switch.
            .inspector(isPresented: infoPresented) {
                infoContent
                    // The inspector has its own hosting view: hide it under
                    // the progress panel explicitly.
                    .accessibilityHidden(isCoveredByProgressPanel)
                    // A minimum of its own, or the window's asks Info for one.
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .background(Color.appBackground)
                    .inspectorColumnWidth(min: 260, ideal: 280, max: 380)
            }
            .onGeometryChange(for: CGFloat.self, of: { ($0.size.width / 10).rounded(.down) * 10 }, action: { toolbarWidth = $0 })
            .navigationTitle("")
            // Menu commands stay unavailable until Ready.
            .focusedSceneValue(\.louppeSessionStore, isOpening ? nil : store)
            .background {
                SessionKeyEventMonitor { event, sessionWindow in
                    handleKey(event, context: liveKeyRoutingContext(for: event, sessionWindow: sessionWindow))
                }
            }
            .sheet(
                isPresented: $store.isActionPalettePresented,
                onDismiss: { store.finishActionPaletteDismissal() }
            ) {
                ActionPaletteView(store: store)
            }
            .alert(L10n.text("Clear All Decisions?"), isPresented: $store.isClearAllRatingsConfirmationPresented) {
                Button(L10n.text("Clear All Decisions"), role: .destructive) {
                    store.clearAllRatings()
                }
                .keyboardShortcut(.defaultAction)
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(clearAllRatingsMessage)
            }
            .alert(L10n.text("Clear Stars and Labels?"), isPresented: $store.isClearStarsAndLabelsConfirmationPresented) {
                Button(L10n.text("Clear Stars and Labels"), role: .destructive) {
                    store.clearStarsAndLabels()
                }
                .keyboardShortcut(.defaultAction)
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(clearStarsAndLabelsMessage)
            }
            .alert(
                legacyMigrationTitle,
                isPresented: legacyMigrationConfirmationPresented
            ) {
                if store.leftOutFoldersBlockLegacySessionMigration {
                    // Close Folder only.
                } else if store.legacySessionMigrationMissingFileCount > 0 {
                    Button(legacyMissingFilesActionTitle, role: .destructive) {
                        store.confirmLegacySessionMigration()
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(L10n.text("Use Saved Decisions")) {
                        store.confirmLegacySessionMigration()
                    }
                    .keyboardShortcut(.defaultAction)
                }
                Button(L10n.text("Close Folder"), role: .cancel) {
                    store.closeLegacySessionWithoutMigrating()
                }
            } message: {
                Text(legacyMigrationMessage)
            }
            .confirmationDialog(
                cleanUpTitle,
                isPresented: .presence({ store.pendingCleanUp != nil }, onDismiss: { store.pendingCleanUp = nil }),
                titleVisibility: .visible,
                presenting: store.pendingCleanUp
            ) { mode in
                Button(store.photosDeletionPlan == nil ? L10n.text("Trash") : L10n.text("Delete"), role: .destructive) {
                    store.performCleanUp(mode)
                }
                .keyboardShortcut(.defaultAction)
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: { mode in
                Text(cleanUpMessage(for: mode))
            }
            .environment(\.mediaReadAccess, store.mediaReadAccess)
            .alert("RAW + JPEG", isPresented: .presence({ store.pairingMetadataError != nil }, onDismiss: { store.pairingMetadataError = nil })) {
                Button(L10n.text("Rescan Folder")) {
                    store.pairingMetadataError = nil
                    store.rescan()
                }
                Button(L10n.text("Cancel"), role: .cancel) { store.pairingMetadataError = nil }
            } message: {
                Text(store.pairingMetadataError ?? "")
            }
            .alert(store.originalHandoffAlert?.title ?? "", isPresented: .presence({ store.originalHandoffAlert != nil }, onDismiss: { store.originalHandoffAlert = nil }),
                   presenting: store.originalHandoffAlert) { _ in
                Button(L10n.text("OK")) { store.originalHandoffAlert = nil }
            } message: { alert in
                Text(alert.message)
            }
            .alert(store.pendingOpenWith?.title ?? "", isPresented: isOpenWithConfirmationPresented,
                   presenting: store.pendingOpenWith) { pending in
                Button(L10n.text("Open")) { OriginalFilesOpener.confirm(pending, store: store) }
                    .keyboardShortcut(.defaultAction)
                Button(L10n.text("Cancel"), role: .cancel) { OriginalFilesOpener.cancelPending(store: store) }
            } message: { pending in
                Text(pending.message)
            }
            .alert(L10n.text("Clean Up"), isPresented: .presence({ store.cleanUpError != nil }, onDismiss: { store.dismissCleanUpError() })) {
                if !store.cleanUpStalePhotos.isEmpty {
                    Button(L10n.text("Rescan Folder")) {
                        store.rescanAfterCleanUpStaleScan()
                    }
                }
                Button(L10n.text("OK")) { store.dismissCleanUpError() }
            } message: {
                Text(store.cleanUpError ?? "")
            }
    }

    var principalStatus: some View {
        Group {
            if let opening {
                OpeningSessionStatus(state: opening, progress: store.openingProgress, isNarrow: toolbarWidth < 1040)
            } else {
                ReviewStatus(store: store, activity: store.saveActivity, maxTextWidth: statusTextWidth)
            }
        }
        // Steps of twenty points, so a growing count does not nudge the label.
        .onGeometryChange(for: CGFloat.self, of: { ($0.size.width / 20).rounded(.up) * 20 }, action: { statusWidth.points = $0 })
    }

    /// With the name at its shortest, a long status ends in "…" too. The
    /// spinner and the arrow take 44 points.
    private var statusTextWidth: CGFloat { toolbarWidth - toolbarButtonsWidth - 64 - 44 }

    /// Everything but the name and the status, with the gaps between groups.
    var toolbarButtonsWidth: CGFloat { toolbarAvailability.leadingPaneToggle ? 590 : 550 }

    @ViewBuilder
    private var mainContent: some View {
        if let opening {
            OpeningSessionContent(state: opening,
                                  showsBrowser: isLeadingPaneVisible,
                                  gridThumbnailSize: store.gridThumbSize,
                                  foldersPaneWidth: store.archiveFolderPaneWidth)
        } else {
            readyContent
        }
    }

    private var hasInfoItem: Bool {
        if let opening { return opening.currentItem != nil }
        return store.drawWindowFrame().mediaKind != nil
    }

    private var infoPresented: Binding<Bool> {
        Binding(
            get: { hasInfoItem && store.showMetadataPanel },
            set: { if hasInfoItem { store.showMetadataPanel = $0 } }
        )
    }

    @ViewBuilder
    private var infoContent: some View {
        if let opening {
            OpeningSessionInfo(state: opening)
        } else {
            CurrentItemInfo(store: store)
        }
    }

    private var readyContent: some View {
        VStack(spacing: 0) {
            if store.isGroupedReviewActive {
                groupedReviewBanner
            }
            HStack(spacing: 0) {
                if store.isLeadingPaneVisible {
                    ArchiveLeadingPaneView(store: store)
                    Divider()
                }
                VStack(spacing: 0) {
                    if store.hasArchiveFolders, !store.archiveSelectedFolderID.isEmpty,
                       !(store.isLeadingPaneVisible && store.archiveLeadingPane == .folders) {
                        ArchiveBreadcrumbView(store: store)
                        Divider()
                    }
                    ArchiveNavigationWarningView(store: store)
                    Group {
                        switch store.viewMode {
                        case .gallery:
                            GalleryView(store: store)
                        case .grid:
                            GridView(store: store,
                                initialViewportReceipt: store.pendingOpeningViewportReceipt(for: .grid)
                                    .map(ReviewCollectionViewportReceipt.init),
                                onViewportRestored: { _ in store.consumeOpeningViewportReceipt(for: .grid) })
                                .id(store.archiveViewportGeneration)
                        case .map:
                            MapReviewView(store: store)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                if store.isArchiveFoldersVisible { ArchivePaneResizeOverlay(store: store) }
            }
        }
    }

    private var groupedReviewBanner: some View {
        StatusBanner(systemImage: groupedReviewSymbol) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.groupedReviewMode.displayName)
                    .font(.subheadline.weight(.semibold))
                Group {
                    if store.groupedReviewMode == .captureBursts {
                        Text(L10n.plural("%lld groups", store.groupedReviewGroupCount))
                            .help(store.groupedReviewExplanation)
                    } else {
                        Text(
                            L10n.plural("%@ %lld groups are visible. Review only — nothing is changed automatically.", store.groupedReviewGroupCount, arguments: [store.groupedReviewExplanation])
                        )
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
        } actions: {
            Button(L10n.text("Normal Review")) {
                store.exitGroupedReview()
            }
            .buttonStyle(.bordered)
            .accessibilityHint(L10n.text("Return to the normal filtered and sorted media list"))
        }
    }

    private var groupedReviewSymbol: String {
        switch store.groupedReviewMode {
        case .exactDuplicates: return "doc.on.doc"
        case .likelySimilarPhotos: return "photo.on.rectangle.angled"
        case .captureBursts: return "rectangle.stack"
        case .off: return "rectangle.3.group"
        }
    }

}


/// Info of the current photo, followed here and not by the window.
private struct CurrentItemInfo: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        if let item = store.currentItem { MetadataPanel(store: store, item: item) }
    }
}
