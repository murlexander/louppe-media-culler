import SwiftUI
import AppKit

#if !APP_STORE
import Combine
import Sparkle

/// Publishes Sparkle's KVO state so the application-menu command is disabled
/// while another check is already running. The app keeps one: the menus are built
/// again as they open, and a new one could show the item wrongly until they close.
@MainActor
final class CheckForUpdatesViewModel: ObservableObject {
    let updater: SPUUpdater
    @Published private(set) var canCheckForUpdates: Bool

    convenience init(updater: SPUUpdater) {
        self.init(updater: updater, canCheckForUpdates: updater.canCheckForUpdates,
                  changes: updater.publisher(for: \.canCheckForUpdates, options: .new))
    }

    init(updater: SPUUpdater, canCheckForUpdates: Bool, changes: some Publisher<Bool, Never>) {
        self.updater = updater
        self.canCheckForUpdates = canCheckForUpdates
        // The main queue also delivers while a menu is open; RunLoop.main waits until it closes.
        changes.receive(on: DispatchQueue.main).assign(to: &$canCheckForUpdates)
    }
}

/// Sparkle owns the update window and download/install flow. Louppe only
/// supplies a native menu command and keeps it out of the way of active file
/// operations. Automatic installation is also stopped by the app delegate's
/// termination guard while an operation is running.
struct CheckForUpdatesView: View {
    @ObservedObject var updates: CheckForUpdatesViewModel
    let isFileOperationRunning: Bool

    var body: some View {
        Button(L10n.text("Check for Updates…"), action: updates.updater.checkForUpdates)
            .disabled(!updates.canCheckForUpdates || isFileOperationRunning)
    }
}

/// Sparkle persists these choices in Louppe's existing defaults domain. The
/// state is only written when the photographer changes a toggle, preserving
/// both Sparkle's defaults and any earlier preference.
struct UpdaterSettingsView: View {
    private let updater: SPUUpdater
    @State private var automaticallyChecksForUpdates: Bool
    @State private var automaticallyDownloadsUpdates: Bool

    init(updater: SPUUpdater) {
        self.updater = updater
        _automaticallyChecksForUpdates = State(
            initialValue: updater.automaticallyChecksForUpdates)
        _automaticallyDownloadsUpdates = State(
            initialValue: updater.automaticallyDownloadsUpdates)
    }

    var body: some View {
        Group {
            Toggle(L10n.text("Automatically check for updates"), isOn: $automaticallyChecksForUpdates)
                .onChange(of: automaticallyChecksForUpdates) { _, newValue in
                    updater.automaticallyChecksForUpdates = newValue
                    if !newValue {
                        automaticallyDownloadsUpdates = false
                        updater.automaticallyDownloadsUpdates = false
                    }
                }

            Toggle(L10n.text("Automatically download and install updates"),
                   isOn: $automaticallyDownloadsUpdates)
                .disabled(!automaticallyChecksForUpdates)
                .onChange(of: automaticallyDownloadsUpdates) { _, newValue in
                    updater.automaticallyDownloadsUpdates = newValue
                }
        }
        .tint(Color.louppeAccent)
    }
}
#endif

/// Native macOS settings pages, with one scrolling form per page.
struct LouppeSettingsView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.openWindow) private var openWindow
    #if !APP_STORE
    let updates: CheckForUpdatesViewModel
    #endif

    @State var selectedPage: SettingsPage = .general

    var body: some View {
        Group {
            switch selectedPage {
            case .general: generalSettings
            case .shortcuts: shortcutSettings
            case .permissions: PermissionsSettingsView(store: store)
            }
        }
        .frame(width: 620, height: 600)
        .background(SettingsWindowStyle())
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .principal) { SettingsTabs(selection: $selectedPage) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { SettingsTabs(selection: $selectedPage) }
            }
        }
        .tint(Color.louppeAccent)
        .toggleStyle(LouppeToggleStyle())
        .navigationTitle(selectedPage.title)
    }

    private var shortcutSettings: some View {
        LouppeSettingsForm {
            ReviewShortcutsSettingsView()
        }
        .accessibilityIdentifier("louppe.settings.shortcuts")
    }

    private var generalSettings: some View {
        LouppeSettingsForm {
            ReviewPreferencesSettingsView()

            AppearanceSettingsView()

            // Settings that change the open session wait for a running job.
            CameraQualityWarningsSettingsView()
                .disabled(store.isProgressFlowLocking)

            Section {
                HStack {
                    Text(L10n.text("Burst interval"))
                    Spacer()
                    CaptureBurstIntervalField(store: store)
                    Text(L10n.text("s"))
                        .foregroundStyle(.secondary)
                }
                .help(L10n.text("0.5–10 seconds between photos. Separate shutter presses or cameras may be grouped together."))
            } header: {
                Text(L10n.text("Capture bursts"))
            }
            .disabled(store.isProgressFlowLocking)

            Section {
                LabeledContent(L10n.text("Version"), value: AppBuildInfo.versionDescription)
                #if APP_STORE
                Button(L10n.text("Open App Store")) {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AppStore") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Text(L10n.text("Updates are managed by the App Store."))
                    .foregroundStyle(.secondary)
                #else
                if AppBuildInfo.isReviewBuild {
                    Text(L10n.text("Updates are disabled in this review build."))
                        .foregroundStyle(.secondary)
                } else {
                    CheckForUpdatesView(updates: updates,
                                        isFileOperationRunning: store.isFileOperationRunning || store.isProgressFlowLocking)
                    UpdaterSettingsView(updater: updates.updater)
                }
                #endif
                Link(L10n.text("Version History"), destination: AppBuildInfo.releaseHistoryURL)
                    .tint(Color.primary)
            } header: {
                Text(L10n.text("Updates"))
            }

            LouppeGetStartedSettingsView { id in
                openWindow(id: id)
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    #if APP_STORE
                    Button(L10n.text("Support Louppe…")) {
                        openWindow(id: TipView.windowID)
                    }
                    #else
                    Link(L10n.text("Support Louppe…"), destination: AppBuildInfo.directTipURL)
                        .tint(Color.primary)
                        .environment(\.openURL, OpenURLAction { _ in
                            store.supportAsks.didOpenSupportPage()
                            return .systemAction
                        })
                    #endif
                    Text(L10n.paragraph(L10n.text("I made Louppe to pick the good photos quickly, and it’s free for everyone. If it saves you time, a tip supports my work.")))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 0) {
                    Link(L10n.text("Source code"), destination: AppBuildInfo.sourceCodeURL)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Link(L10n.text("Contact Alex"), destination: URL(string: "mailto:alex@louppe.eu")!)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Link(L10n.text("Privacy Policy"), destination: AppBuildInfo.privacyPolicyURL)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.callout)
                .tint(Color.primary)
            } header: {
                Text(L10n.text("Louppe info"))
            }
        }
        .accessibilityIdentifier("louppe.settings.general")
    }
}

enum SettingsPage: CaseIterable {
    case general, shortcuts, permissions

    var title: String {
        switch self {
        case .general: L10n.text("General")
        case .shortcuts: L10n.text("Keyboard shortcuts")
        case .permissions: L10n.text("Permissions")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .permissions: "hand.raised"
        }
    }
}

/// The native settings look, with a centered title; SwiftUI has no name for it.
private struct SettingsWindowStyle: NSViewRepresentable {
    final class Configurator: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.toolbarStyle = .preference
        }
    }

    func makeNSView(context: Context) -> NSView { Configurator() }
    func updateNSView(_ view: NSView, context: Context) { view.window?.toolbarStyle = .preference }
}

/// The pages' tabs in the window's toolbar, shaped like the native ones. macOS colors
/// those with the accent it read when Louppe opened, never with the user's own.
private struct SettingsTabs: View {
    @Binding var selection: SettingsPage

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SettingsPage.allCases, id: \.self) { page in
                let isSelected = page == selection
                Button { selection = page } label: {
                    VStack(spacing: 4) {
                        Image(systemName: page.symbol)
                            .font(.system(size: 18))
                            .frame(height: 22)
                        Text(page.title).font(.system(size: 11))
                    }
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.louppeAccent) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 6)
                    .frame(minWidth: 54, minHeight: 48)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.quaternary)
                                .strokeBorder(.quaternary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }
}

/// Keep the guide in Help while its review preference stays in Settings.
struct LouppeGetStartedSettingsView: View {
    let openWindow: (String) -> Void
    @AppStorage("louppe.showQuickStart") private var showQuickStart = true

    var body: some View {
        Section {
            Button(L10n.text("Get started")) {
                openWindow(LouppeHelpWindow.id)
            }
            .buttonStyle(.borderless)
            .tint(Color.primary)
            .accessibilityIdentifier("louppe.settings.getStarted")
            Toggle(L10n.text("Show quick-start tips while reviewing"), isOn: $showQuickStart)
                .accessibilityIdentifier("louppe.settings.quickStartTips")
        } header: {
            Text(L10n.text("Louppe Help"))
        }
    }
}

/// Keep incomplete edits local so clamping cannot rewrite a number mid-entry.
private struct CaptureBurstIntervalField: View {
    @ObservedObject var store: SessionStore
    @Environment(\.locale) private var locale
    @FocusState private var isFocused: Bool
    @State private var draft = ""
    @State private var hasEdits = false

    var body: some View {
        TextField("", text: Binding(
            get: { draft },
            set: {
                draft = $0
                hasEdits = true
            }
        ))
            .settingsNumericFieldAppearance()
            .focused($isFocused)
            .accessibilityLabel(L10n.text("Capture burst interval"))
            .onAppear { refreshDraft() }
            .onSubmit { commit() }
            .onDisappear { commit() }
            .onExitCommand { refreshDraft() }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            .onChange(of: store.groupedReview.burstInterval) { _, _ in
                if !isFocused { refreshDraft() }
            }
            .onChange(of: locale) { _, _ in
                if !isFocused { refreshDraft() }
            }
    }

    private func commit() {
        if hasEdits, let value = CaptureBurstIntervalInput.parse(draft, locale: locale) {
            store.groupedReview.setBurstInterval(value)
        }
        refreshDraft()
    }

    private func refreshDraft() {
        draft = CaptureBurstIntervalInput.format(store.groupedReview.burstInterval, locale: locale)
        hasEdits = false
    }
}
