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
    @StateObject private var tipStore = TipStore()
    #else
    @StateObject private var owner = SessionStoreOwner(
        store: SessionStore(automaticallyRecoversInterruptedOperations: true)
    )
    private let updaterController: SPUStandardUpdaterController
    /// Not observed here: only the menu item and Settings follow it.
    private let updates: CheckForUpdatesViewModel
    #endif
    private var store: SessionStore { owner.store }

    init() {
        #if LOUPPE_TEST_SEAMS
        AppSceneDriver.prepare()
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
                    // For testing: open Louppe.app --args -openFolder /path/to/photos
                    // Dock and Finder opening use the application delegate instead.
                    #if !APP_STORE
                    if let path = UserDefaults.standard.string(forKey: "openFolder"),
                       FileManager.default.fileExists(atPath: path) {
                        store.openFolder(URL(fileURLWithPath: path))
                    }
                    #endif
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 456, height: 220)
        .commands {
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
                #if APP_STORE
                LouppeSettingsView(store: store)
                #else
                LouppeSettingsView(store: store, updates: updates)
                #endif
            }
            .localizedInterface()
        }
        .windowResizability(.contentSize)
        .windowToolbarStyle(.expanded)
    }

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

        link[.link] = AppBuildInfo.releaseHistoryURL
        credits.append(NSAttributedString(string: L10n.text("Version History"), attributes: link))
        credits.append(NSAttributedString(string: "\n\n", attributes: base))

        credits.append(NSAttributedString(
            string: L10n.text("Created by Alex Markin\n"), attributes: base))

        link[.link] = AppBuildInfo.contactURL
        credits.append(NSAttributedString(string: "alex@louppe.eu", attributes: link))
        credits.append(NSAttributedString(string: "\n", attributes: base))

        link[.link] = AppBuildInfo.sourceCodeURL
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
