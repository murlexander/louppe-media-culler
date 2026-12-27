import SwiftUI
import AppKit
import Combine
#if !APP_STORE
import Sparkle
#endif

@main
struct LouppeApp: App {
    @NSApplicationDelegateAdaptor(LouppeApplicationDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var folderOpening = FolderOpening()
    #if LOUPPE_TEST_SEAMS
    // macOS asks about each app that looks for cameras, a driven test copy too.
    @StateObject private var cameras = ConnectedCamerasStore(finder: AppSceneDriver.isRunning ? nil : CameraFinder())
    #else
    @StateObject private var cameras = ConnectedCamerasStore(finder: CameraFinder())
    #endif
    #if APP_STORE
    @StateObject private var owner = SessionStoreOwner(
        store: SessionStore(automaticallyRecoversInterruptedOperations: false)
    )
    #else
    @StateObject private var owner = SessionStoreOwner(
        store: SessionStore(automaticallyRecoversInterruptedOperations: true)
    )
    #endif
    private var store: SessionStore { owner.store }
    #if APP_STORE
    @StateObject private var tipStore = TipStore()
    #endif
    #if !APP_STORE
    private let updaterController: SPUStandardUpdaterController
    /// Not observed here: only the menu item and Settings follow it.
    private let updates: CheckForUpdatesViewModel
    #endif

    init() {
        #if LOUPPE_TEST_SEAMS
        AppSceneDriver.prepare()
        #endif
        // Initialize the bundled XMPCore runtime once before any explicit
        // Metadata (XMP), Copy-with-XMP, or Move-with-XMP request reaches it.
        _ = XMPFieldMapping.runtimeIsAvailable
        #if LOUPPE_TEST_SEAMS
        let isDriven = AppSceneDriver.isRunning
        #else
        let isDriven = false
        #endif
        // What an interrupted Louppe read from a camera can take gigabytes.
        if !isDriven { DispatchQueue.global(qos: .utility).async { CameraStandIns.clearStores() } }
        #if !APP_STORE
        updaterController = SPUStandardUpdaterController(
            startingUpdater: !AppBuildInfo.isReviewBuild,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        updates = CheckForUpdatesViewModel(updater: updaterController.updater)
        #endif
    }

    var body: some Scene {
        #if LOUPPE_TEST_SEAMS
        let _ = AppSceneDriver.noteSceneUpdate()
        #endif
        // Configure from the scene lifecycle, before a document-open launch
        // can suppress the default window and prevent RootView.onAppear.
        let _ = appDelegate.configure(
            store: store, folderOpening: folderOpening,
            showMainWindow: { openWindow(id: "main") }
        )
        Window(AppBuildInfo.displayName, id: "main") {
            RootView(store: store, folderOpening: folderOpening, cameras: cameras)
                .localizedInterface()
                .onAppear {
                    #if LOUPPE_TEST_SEAMS
                    AppSceneDriver.start(store: store)
                    #endif
                    #if APP_STORE
                    // Initialize the listener even when the tip window stays closed.
                    tipStore.onTip = { store.supportAsks.endLetters() }
                    #endif
                    // Background smoke launches must leave the user's focus alone.
                    if !LouppeLaunchEnvironment.isBackgroundLaunch() {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    // Optional launch argument for testing:
                    //   open Louppe.app --args -openFolder /path/to/photos
                    // Keep test launches explicit. Dock/Finder document-open
                    // requests use the application delegate's folder path.
                    #if !APP_STORE
                    if let path = UserDefaults.standard.string(forKey: "openFolder"),
                       FileManager.default.fileExists(atPath: path) {
                        store.openFolder(URL(fileURLWithPath: path))
                    }
                    #endif
                }
        }
        // Keep the system-owned macOS window chrome. This adopts the current
        // platform appearance (including macOS 26 window geometry) instead of
        // freezing a custom or plain style in the app.
        .windowStyle(.automatic)
        .defaultSize(width: 456, height: 220)
        .commands {
            // Standard About panel reads its version from the release bundle
            // and adds credits plus a link to the complete release history.
            CommandGroup(replacing: .appInfo) {
                Button(L10n.text("About Louppe")) {
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: Self.aboutCredits])
                }
            }
            CommandGroup(after: .appInfo) {
                #if APP_STORE
                Button(L10n.text("Support Louppe…")) {
                    openWindow(id: TipView.windowID)
                }
                #else
                Button(L10n.text("Support Louppe…")) {
                    store.supportAsks.didOpenSupportPage()
                    NSWorkspace.shared.open(AppBuildInfo.directTipURL)
                }
                #endif
            }
            #if APP_STORE
            AppStateCommands(store: store, menus: owner.menus)
            #else
            AppStateCommands(store: store, menus: owner.menus, updates: updates)
            #endif
            FocusedLouppeSessionCommands(store: store, menus: owner.menus)
            CommandGroup(replacing: .help) {
                Button(L10n.text("Louppe Help")) {
                    openWindow(id: LouppeHelpWindow.id)
                }
                Link(L10n.text("Privacy Policy"), destination: AppBuildInfo.privacyPolicyURL)
            }
        }

        Window(L10n.text("\(AppBuildInfo.displayName) Help"), id: LouppeHelpWindow.id) {
            LouppeHelpView()
                .localizedInterface()
        }
        .defaultSize(width: 630, height: 620)

        #if APP_STORE
        Window(L10n.text("Support Louppe"), id: TipView.windowID) {
            TipView(store: tipStore)
                .localizedInterface()
        }
        .windowResizability(.contentSize)
        #endif

        Settings {
            Group {
            #if !APP_STORE
            LouppeSettingsView(store: store, updates: updates)
            #else
            LouppeSettingsView(store: store)
            #endif
            }
            .localizedInterface()
        }
        .windowResizability(.contentSize)
        .windowToolbarStyle(.expanded)
    }

    /// Credits block for the About panel. Links are clickable.
    private static var aboutCredits: NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.lineSpacing = 2
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center,
        ]
        var link = base
        let credits = NSMutableAttributedString()

        credits.append(NSAttributedString(
            string: L10n.text("Fast photo, video, and audio culling for creators.\n\n"), attributes: base))

        link[.link] = URL(string: "https://louppe.eu")!
        credits.append(NSAttributedString(string: "louppe.eu", attributes: link))
        credits.append(NSAttributedString(string: "\n", attributes: base))

        link[.link] = AppBuildInfo.privacyPolicyURL
        credits.append(NSAttributedString(string: L10n.text("Privacy Policy"), attributes: link))
        credits.append(NSAttributedString(string: "\n", attributes: base))

        link[.link] = URL(string: "https://github.com/murlexander/louppe-media-culler/releases")!
        credits.append(NSAttributedString(string: L10n.text("Version History"), attributes: link))
        credits.append(NSAttributedString(string: "\n\n", attributes: base))

        credits.append(NSAttributedString(
            string: L10n.text("Created by Alex Markin\n"), attributes: base))

        link[.link] = URL(string: "mailto:a@alex-markin.com")!
        credits.append(NSAttributedString(string: "a@alex-markin.com", attributes: link))
        credits.append(NSAttributedString(string: "\n", attributes: base))

        link[.link] = URL(string: "https://github.com/murlexander/louppe-media-culler")!
        credits.append(NSAttributedString(string: "GitHub", attributes: link))

        return credits
    }
}

/// Keeps the store for the life of the app and never publishes. An app scene
/// that observes the store is updated on every step and mark, and its update
/// draws the whole window again. Views and `Commands` observe the store
/// themselves; the scene must not read state from it.
@MainActor
final class SessionStoreOwner: ObservableObject {
    let store: SessionStore
    let menus: SessionMenus
    init(store: SessionStore) { self.store = store; menus = SessionMenus(store: store) }
}

/// Everything the menus show of the session. Its names are the store's own.
struct SessionMenuState: Equatable {
    let isSessionCommandPresentationActive, isFileOperationRunning, isProgressFlowLocking: Bool
    let hasSourceFolder, isPhotosReview, isEmpty: Bool
    let canUndo, hasDecisions, canClearArchiveStarsAndLabels, hasSessionRecoveryEntries: Bool
    let canAddToPhotosAlbum, canOrganizeSource, canRenameSource, canExport, canHandOffSelection, canCleanUp, canFindExactDuplicates: Bool
    let viewMode: ViewMode
    let archiveLeadingPane: ArchiveLeadingPane
    let hasArchiveFolders, isLeadingPaneVisible, canExpandAllArchiveFolders, canCollapseAllArchiveFolders: Bool
    let canSelectEnclosingArchiveFolder, canSelectPreviousArchiveFolder, canSelectNextArchiveFolder: Bool
    let canSelectNextUnfinishedArchiveFolder, canRevealCurrentItemArchiveFolder, canSelectAllArchiveMedia: Bool
    let canChangeGalleryImageSize, canZoomView, canOpenWholeFolder: Bool
    let showClippingWarnings, canToggleClippingWarnings, showFocusPeaking, canToggleFocusPeaking: Bool
    let isXMPPublicationRunning, isGroupedReviewActive: Bool

    @MainActor
    init(_ store: SessionStore) {
        isSessionCommandPresentationActive = store.isSessionCommandPresentationActive
        isFileOperationRunning = store.isFileOperationRunning
        isProgressFlowLocking = store.isProgressFlowLocking
        hasSourceFolder = store.sourceFolder != nil
        isPhotosReview = store.photosBatch != nil
        isEmpty = store.items.isEmpty
        canUndo = store.canUndo
        hasDecisions = store.archiveRatedCount != 0
        canClearArchiveStarsAndLabels = store.canClearArchiveStarsAndLabels
        hasSessionRecoveryEntries = !store.sessionRecoveryEntries.isEmpty
        canAddToPhotosAlbum = store.canAddToPhotosAlbum
        canOrganizeSource = store.canOrganizeSource
        canRenameSource = store.canRenameSource
        canExport = store.canExport
        canHandOffSelection = store.canHandOffOriginals(.selection)
        canCleanUp = store.canCleanUp
        canFindExactDuplicates = store.canFindExactDuplicates
        viewMode = store.viewMode
        archiveLeadingPane = store.archiveLeadingPane
        hasArchiveFolders = store.hasArchiveFolders
        isLeadingPaneVisible = store.isLeadingPaneVisible
        canExpandAllArchiveFolders = store.canExpandAllArchiveFolders
        canCollapseAllArchiveFolders = store.canCollapseAllArchiveFolders
        canSelectEnclosingArchiveFolder = store.canSelectEnclosingArchiveFolder
        canSelectPreviousArchiveFolder = store.canSelectPreviousArchiveFolder
        canSelectNextArchiveFolder = store.canSelectNextArchiveFolder
        canSelectNextUnfinishedArchiveFolder = store.canSelectNextUnfinishedArchiveFolder
        canRevealCurrentItemArchiveFolder = store.canRevealCurrentItemArchiveFolder
        canSelectAllArchiveMedia = store.canSelectAllArchiveMedia
        canChangeGalleryImageSize = store.viewMode == .gallery
            && store.currentItem.map { $0.mediaKind == .photo && $0.isSupported } == true
        canZoomView = store.canZoomView
        canOpenWholeFolder = store.canOpenWholeFolder
        showClippingWarnings = store.showClippingWarnings
        canToggleClippingWarnings = store.canToggleClippingWarnings
        showFocusPeaking = store.showFocusPeaking
        canToggleFocusPeaking = store.canToggleFocusPeaking
        isXMPPublicationRunning = store.isXMPPublicationRunning
        isGroupedReviewActive = store.isGroupedReviewActive
    }
}

/// Lets the menus be built again only when something they show has changed, or
/// when the menu bar opens. The store publishes on every step, and most steps
/// change no menu item.
@MainActor
final class SessionMenus: ObservableObject {
    private(set) var state: SessionMenuState
    private let store: SessionStore
    private var subscriptions: Set<AnyCancellable> = []
    private var isUpdateScheduled = false
    /// The store has published since the menus were built.
    private var hasStoreChanged = false

    init(store: SessionStore) {
        self.store = store
        state = SessionMenuState(store)
        // The map reports on its own when its photos appear.
        store.objectWillChange.merge(with: store.mapReview.objectWillChange).sink { [weak self] in
            self?.hasStoreChanged = true
            self?.scheduleUpdate()
        }.store(in: &subscriptions)
        // AppKit drops some of `MenuShortcutColumns`' hints while other menus
        // open; items that are built again get theirs back.
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { @Sendable [weak self] notification in
                guard Thread.isMainThread else { return }
                let menu = (notification.object as? NSMenu).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, self.hasStoreChanged, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                    self.build(SessionMenuState(self.store))
                }
            }.store(in: &subscriptions)
    }

    /// The store publishes before it changes, and often several times in a turn.
    private func scheduleUpdate() {
        guard !isUpdateScheduled else { return }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func update() {
        isUpdateScheduled = false
        let new = SessionMenuState(store)
        if new != state { build(new) }
    }

    private func build(_ new: SessionMenuState) {
        hasStoreChanged = false
        objectWillChange.send()
        state = new
    }
}

/// The app's own menu items that depend on the store, whichever window is focused.
private struct AppStateCommands: Commands {
    let store: SessionStore
    @ObservedObject var menus: SessionMenus
    #if !APP_STORE
    let updates: CheckForUpdatesViewModel
    #endif

    var body: some Commands {
        #if !APP_STORE
        CommandGroup(after: .appInfo) {
            if !AppBuildInfo.isReviewBuild {
                CheckForUpdatesView(
                    updates: updates,
                    isFileOperationRunning: menus.state.isFileOperationRunning || menus.state.isProgressFlowLocking
                )
            }
        }
        #endif
        CommandGroup(replacing: .newItem) {
            Button(L10n.text("Open Folder…")) {
                store.promptForSourceFolder()
            }
            .keyboardShortcut("o")
            .disabled(
                menus.state.isFileOperationRunning
                    || menus.state.isSessionCommandPresentationActive
            )
        }
        CommandGroup(after: .newItem) {
            Button(L10n.text("Open Whole Folder")) { store.openWholeFolder() }
                .disabled(!menus.state.canOpenWholeFolder || menus.state.isSessionCommandPresentationActive)
            Button(L10n.text("Open Apple Photos…")) { store.presentPhotosLibrary() }
                .disabled(menus.state.isFileOperationRunning || menus.state.isSessionCommandPresentationActive)
        }
    }
}

/// Session commands are available only while Louppe's photo window is the
/// focused scene. `SessionView` owns their key equivalents because it can prove
/// the live window and responder context; keeping duplicate equivalents out of
/// the menu prevents them from bypassing text selection or AppKit's Undo.
private struct FocusedLouppeSessionCommands: Commands {
    let store: SessionStore
    @ObservedObject var menus: SessionMenus
    @FocusedValue(\.louppeSessionStore) private var sceneStore

    private var focusedStore: SessionStore? {
        #if LOUPPE_TEST_SEAMS
        // Its window never takes the focus; answer as if it had it.
        if AppSceneDriver.isRunning { return store }
        #endif
        guard sceneStore === store else { return nil }
        return sceneStore
    }

    private var actionableStore: SessionStore? {
        guard let focusedStore,
              !focusedStore.isSessionCommandPresentationActive else {
            return nil
        }
        return focusedStore
    }

    /// What the items show. Reading the store here instead would miss its changes.
    private var focused: SessionMenuState? { focusedStore == nil ? nil : menus.state }

    private var actionable: SessionMenuState? {
        focused?.isSessionCommandPresentationActive == false ? focused : nil
    }

    var body: some Commands {
        #if LOUPPE_TEST_SEAMS
        let _ = AppSceneDriver.noteMenuUpdate()
        #endif
        CommandGroup(after: .newItem) {
            Button {
                actionableStore?.presentActionPalette()
            } label: {
                Text(L10n.text("Command Palette…"))
            }
            .disabled(
                actionable?.isFileOperationRunning != false
            )

            Divider()

            Button {
                actionableStore?.rescan()
            } label: {
                Text(L10n.text("Rescan Folder"))
            }
            .disabled(
                actionable?.hasSourceFolder != true
                    || actionable?.isFileOperationRunning != false
            )

            Button(menus.state.isPhotosReview ? L10n.text("Close Photos review") : L10n.text("Close Folder")) {
                actionableStore?.closeSession()
            }
            .disabled(
                actionable?.hasSourceFolder != true
                    || actionable?.isFileOperationRunning != false
            )
        }

        CommandGroup(after: .undoRedo) {
            Button {
                actionableStore?.undo()
            } label: {
                Text(L10n.text("Undo Louppe Action"))
            }
            .disabled(
                actionable?.isFileOperationRunning != false
                    || actionable?.canUndo != true
            )

            Button {
                actionableStore?.requestClearAllRatings()
            } label: {
                Text(L10n.text("Clear All Decisions…"))
            }
            .disabled(
                actionable?.hasDecisions != true
                    || actionable?.isFileOperationRunning != false
            )

            Button {
                actionableStore?.requestClearStarsAndLabels()
            } label: {
                Text(L10n.text("Clear Stars and Labels…"))
            }
            .disabled(actionable?.canClearArchiveStarsAndLabels != true)
        }

        CommandGroup(after: .saveItem) {
            Button(L10n.text("Check Saved Decisions…")) {
                actionableStore?.isSessionRecoveryPresented = true
            }
            .disabled(actionable?.hasSessionRecoveryEntries != true)

            Divider()
            Button(L10n.text("Add to Album…")) { actionableStore?.presentPhotosOrganization() }
                .disabled(actionable?.canAddToPhotosAlbum != true)

            Button(L10n.text("Organize Source Folder…")) {
                actionableStore?.presentSourceOrganization()
            }
            .disabled(
                actionable?.canOrganizeSource != true
            )

            Button(L10n.text("Rename Files…")) {
                actionableStore?.presentMetadataFileRenaming()
            }
            .disabled(actionable?.canRenameSource != true)

            Button {
                actionableStore?.presentExport()
            } label: {
                Text(L10n.text("Export…"))
            }
            .disabled(
                actionable?.canExport != true
            )

            // The selection's originals, sent or opened in place; no key equivalents.
            ShareOriginalsButton(store: store, origin: .selection)
                .disabled(actionable?.canHandOffSelection != true)
            OpenWithMenu(store: store, origin: .selection)
                .disabled(actionable?.canHandOffSelection != true)

            Divider()

            // Clean Up asks for confirmation in the session window
            // (SessionView presents the dialog when pendingCleanUp is set).
            Menu(L10n.text("Clean Up")) {
                CleanUpMenuItems(store: store)
            }
            .disabled(
                actionable?.canCleanUp != true
            )
        }

        CommandGroup(after: .toolbar) {
            Picker(L10n.text("View"), selection: Binding(
                get: { focused?.viewMode ?? .gallery },
                set: { actionableStore?.viewMode = $0 }
            )) {
                Text(L10n.text("Gallery")).tag(ViewMode.gallery)
                Text(L10n.text("Grid")).tag(ViewMode.grid)
                Text(L10n.text("Map")).tag(ViewMode.map)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(actionable == nil)

            Divider()
            Picker(L10n.text("Sidebar"), selection: Binding(
                get: { focused?.archiveLeadingPane ?? .browser },
                set: { actionableStore?.showLeadingPane($0) }
            )) {
                Text(L10n.text("Browser")).tag(ArchiveLeadingPane.browser)
                Text(L10n.text("Folders")).tag(ArchiveLeadingPane.folders)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            // Pane content and visibility are view-only, like Q and the
            // toolbar button, so file operations do not disable them.
            .disabled(actionable?.hasArchiveFolders != true)
            Button(focused?.isLeadingPaneVisible == true ? L10n.text("Hide Sidebar") : L10n.text("Show Sidebar")) {
                actionableStore?.toggleLeadingPane()
            }
            .disabled(actionable.map { $0.viewMode.hasBrowser || $0.hasArchiveFolders } != true)
            Button(L10n.text("Expand All Folders")) { actionableStore?.expandAllArchiveFolders() }
                .disabled(actionable?.canExpandAllArchiveFolders != true)
            Button(L10n.text("Collapse All Folders")) { actionableStore?.collapseAllArchiveFolders() }
                .disabled(actionable?.canCollapseAllArchiveFolders != true)

            Divider()
            Button(L10n.text("Enclosing Folder")) { actionableStore?.selectEnclosingArchiveFolder() }
                .disabled(actionable?.canSelectEnclosingArchiveFolder != true)
            Button(L10n.text("Previous Folder")) { actionableStore?.selectPreviousArchiveFolder() }
                .disabled(actionable?.canSelectPreviousArchiveFolder != true)
            Button(L10n.text("Next Folder")) { actionableStore?.selectNextArchiveFolder() }
                .disabled(actionable?.canSelectNextArchiveFolder != true)
            Button(L10n.text("Next Folder with Unmarked Items")) { actionableStore?.selectNextUnfinishedArchiveFolder() }
                .disabled(actionable?.canSelectNextUnfinishedArchiveFolder != true)
            Button(L10n.text("Show Current Item’s Folder")) { actionableStore?.revealCurrentItemArchiveFolder() }
                .disabled(actionable?.canRevealCurrentItemArchiveFolder != true)
            Button(L10n.text("All Media")) { actionableStore?.selectArchiveFolder("") }
                .disabled(actionable?.canSelectAllArchiveMedia != true)

            Divider()

            Button {
                actionableStore?.zoomView(larger: true)
            } label: {
                Text(L10n.text("Zoom In"))
            }
            .disabled(actionable?.canZoomView != true)

            Button {
                actionableStore?.zoomView(larger: false)
            } label: {
                Text(L10n.text("Zoom Out"))
            }
            .disabled(actionable?.canZoomView != true)

            Divider()

            Button(L10n.text("Fit Photo in Gallery")) {
                actionableStore?.zoomToFit()
            }
            .disabled(actionable?.canChangeGalleryImageSize != true)

            Button {
                if actionableStore?.isAtActualSize != true {
                    actionableStore?.toggleZoom(.actual)
                }
            } label: {
                Text(L10n.text("View Photo at 100%"))
            }
            .disabled(actionable?.canChangeGalleryImageSize != true)

            Button {
                if actionableStore?.zoomMode != .small {
                    actionableStore?.toggleZoom(.small)
                }
            } label: {
                Text(L10n.text("View Photo at Phone Size"))
            }
            .disabled(actionable?.canChangeGalleryImageSize != true)

            Divider()

            // Checkmarks show the state; the X and P keys stay owned by
            // SessionView's monitor, so neither item has a key equivalent.
            Toggle(isOn: Binding(
                get: { focused?.showClippingWarnings == true },
                set: { _ in _ = actionableStore?.toggleClippingWarnings() }
            )) {
                Text(L10n.text("Clipping Overlay"))
            }
            .disabled(actionable?.canToggleClippingWarnings != true)

            Toggle(isOn: Binding(
                get: { focused?.showFocusPeaking == true },
                set: { _ in _ = actionableStore?.toggleFocusPeaking() }
            )) {
                Text(L10n.text("Focus Peaking"))
            }
            .disabled(actionable?.canToggleFocusPeaking != true)

            Divider()

            Menu(L10n.text("Review Groups")) {
                Button(L10n.text("Analyze Folder Locally")) {
                    actionableStore?.analyzeDuplicateAndBurstGroups()
                }
                .disabled(
                    actionable?.isEmpty != false
                        || actionable?.isFileOperationRunning != false
                        || actionable?.isXMPPublicationRunning == true
                )

                Divider()

                Group {
                    Button(L10n.text("Exact Duplicates")) {
                        actionableStore?.enterGroupedReview(.exactDuplicates)
                    }
                    .disabled(actionable?.canFindExactDuplicates == false)
                    Button(L10n.text("Likely Similar Photos")) {
                        actionableStore?.enterGroupedReview(.likelySimilarPhotos)
                    }
                    Button(L10n.text("Capture Bursts")) {
                        actionableStore?.enterGroupedReview(.captureBursts)
                    }
                }
                .disabled(
                    actionable?.isEmpty != false
                        || actionable?.isFileOperationRunning != false
                        || actionable?.isXMPPublicationRunning == true
                )

                Divider()

                Button(L10n.text("Return to Normal Review")) {
                    actionableStore?.exitGroupedReview()
                }
                .disabled(actionable?.isGroupedReviewActive != true)

                Button(L10n.text("Review Group Settings…")) {
                    actionableStore?.isSortPresented = true
                }
                .disabled(actionable?.isFileOperationRunning != false)
            }
        }
    }
}

private struct LouppeSessionStoreFocusedValueKey: FocusedValueKey {
    typealias Value = SessionStore
}

extension FocusedValues {
    var louppeSessionStore: SessionStore? {
        get { self[LouppeSessionStoreFocusedValueKey.self] }
        set { self[LouppeSessionStoreFocusedValueKey.self] = newValue }
    }
}

/// Keep the process alive until file operations are safe and the newest rating
/// snapshot reaches stable storage. AppKit's terminate-later handshake avoids
/// freezing the main thread during the final save.
@MainActor
final class LouppeApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var store: SessionStore?
    var showMainWindow: (() -> Void)?
    private var folderOpening: FolderOpening?
    private var menuShortcuts: MenuShortcutColumns?
    private var pendingFolderURLs: [URL]?
    private var hasFinishedLaunching = false
    private var isPreparingToTerminate = false

    func configure(
        store: SessionStore,
        folderOpening: FolderOpening,
        showMainWindow: @escaping () -> Void
    ) {
        self.store = store
        self.folderOpening = folderOpening
        folderOpening.store = store
        if menuShortcuts == nil {
            menuShortcuts = MenuShortcutColumns(store: store)
        }
        self.showMainWindow = showMainWindow
        // Before any folder opens, so usage counts classify the install
        // from its state before this launch.
        store.prepareUserAsksForLaunch()
        openPendingFolderIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        hasFinishedLaunching = true
        menuShortcuts?.refresh()
        openPendingFolderIfNeeded()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingFolderURLs = urls
        openPendingFolderIfNeeded()
    }

    @objc(openMediaFolder:userData:error:)
    func openMediaFolder(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        if let message = FolderOpening.requestError(for: urls) {
            error.pointee = message as NSString
            return
        }
        if hasFinishedLaunching, let folderOpening {
            if let message = folderOpening.open(urls) {
                error.pointee = message as NSString
            }
            presentMainWindow()
        } else {
            pendingFolderURLs = urls
            openPendingFolderIfNeeded()
        }
    }

    func openPendingFolderIfNeeded() {
        guard hasFinishedLaunching, folderOpening != nil,
              pendingFolderURLs != nil else { return }
        // Opening a SwiftUI window is valid once the scene has mounted. The
        // main-queue hop also handles Finder events delivered during startup.
        DispatchQueue.main.async { [weak self] in
            guard let self, let urls = self.pendingFolderURLs,
                  let folderOpening = self.folderOpening else { return }
            self.pendingFolderURLs = nil
            self.presentMainWindow()
            folderOpening.open(urls)
        }
    }

    private func presentMainWindow() {
        showMainWindow?()
        // Background test launches must leave the user's focus alone.
        if !LouppeLaunchEnvironment.isBackgroundLaunch() {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store?.isRecoveringInterruptedOperations == true {
            let alert = NSAlert()
            alert.messageText = L10n.text("File recovery is still running")
            alert.informativeText = L10n.text("Wait for recovery to finish, then quit.")
            alert.alertStyle = .warning
            alert.runModal()
            return .terminateCancel
        }
        if let operation = store?.activeFileOperation {
            let alert = NSAlert()
            switch operation {
            case .exportCopy:
                alert.messageText = L10n.text("Export is still copying files")
                alert.informativeText = L10n.text("Stop Copy or wait for it to finish, then quit.")
            case .exportMove:
                alert.messageText = L10n.text("Export is still moving files")
                alert.informativeText = L10n.text("Wait for Move to finish, then quit.")
            case .organizeSource:
                alert.messageText = L10n.text("The source folder is still being organized")
                alert.informativeText = L10n.text("Wait for moving or restoring to finish, then quit.")
            case .renameSource:
                alert.messageText = L10n.text("Files are still being renamed")
                alert.informativeText = L10n.text("Wait for renaming or restoring to finish, then quit.")
            case .photosOrganization:
                alert.messageText = L10n.text("Photos albums are still being updated")
                alert.informativeText = L10n.text("Cancel the album update or wait for verification to finish, then quit.")
            case .cleanUp:
                alert.messageText = L10n.text("Clean Up is still running")
                alert.informativeText = L10n.text("Wait for Trash or restore to finish, then quit.")
            }
            alert.alertStyle = .warning
            alert.runModal()
            return .terminateCancel
        }
        guard let store else { return .terminateNow }
        guard !isPreparingToTerminate else { return .terminateLater }
        isPreparingToTerminate = true
        // `.terminateLater` leaves AppKit interactive while persistence runs.
        // Freeze rating/navigation commands before taking the final snapshot
        // so a last key press cannot land after the data that authorizes Quit.
        store.beginTerminationPreparation()
        attemptFinalSave(store: store, application: sender)
        return .terminateLater
    }

    private func attemptFinalSave(
        store: SessionStore,
        application: NSApplication
    ) {
        Task { @MainActor [weak self, weak store] in
            guard let self, let store else {
                application.reply(toApplicationShouldTerminate: true)
                return
            }
            // Metadata publication is independently cancellable. Wait for a
            // safe between-file/atomic-replacement boundary before saving or
            // allowing AppKit to terminate the process.
            await store.cancelAndAwaitXMPPublication()
            let result = await store.saveSessionForTermination()
            // AppKit remains interactive during `.terminateLater`. No file
            // reconciliation may begin after the initial Quit check and then
            // be cut off by the final persistence reply.
            if store.isRecoveringInterruptedOperations
                || store.activeFileOperation != nil
                || store.isXMPPublicationRunning {
                self.isPreparingToTerminate = false
                store.cancelTerminationPreparation()
                application.reply(toApplicationShouldTerminate: false)
                return
            }
            if result?.canDiscardInMemoryState != false {
                await store.camera?.closeAndClear()
                self.isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
                return
            }
            if result == .rejectedInvalidSnapshot {
                self.presentInvalidSnapshotFailure(
                    store: store,
                    application: application
                )
                return
            }
            self.presentSaveFailure(store: store, application: application)
        }
    }

    private func presentInvalidSnapshotFailure(
        store: SessionStore,
        application: NSApplication
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Session data failed a safety check")
        alert.informativeText = L10n.text("Louppe kept your saved ratings: the new snapshot failed a safety check. Cancel Quit to keep this session open. Quit without saving discards your latest changes.")
        alert.alertStyle = .critical
        alert.addButton(withTitle: L10n.text("Cancel Quit"))
        alert.addButton(withTitle: L10n.text("Quit Without Saving"))

        if alert.runModal() == .alertSecondButtonReturn {
            Task {
                await store.camera?.closeAndClear()
                isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
            }
        } else {
            isPreparingToTerminate = false
            store.cancelTerminationPreparation()
            application.reply(toApplicationShouldTerminate: false)
        }
    }

    private func presentSaveFailure(
        store: SessionStore,
        application: NSApplication
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Your latest ratings aren't saved")
        alert.informativeText = store.persistenceWarning
            ?? L10n.text("Couldn’t save to the media folder or backup. Retry.")
        alert.alertStyle = .critical
        alert.addButton(withTitle: L10n.text("Retry Saving"))
        alert.addButton(withTitle: L10n.text("Cancel Quit"))
        alert.addButton(withTitle: L10n.text("Quit Without Saving"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            attemptFinalSave(store: store, application: application)
        case .alertThirdButtonReturn:
            Task {
                await store.camera?.closeAndClear()
                isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
            }
        default:
            isPreparingToTerminate = false
            store.cancelTerminationPreparation()
            application.reply(toApplicationShouldTerminate: false)
        }
    }
}
