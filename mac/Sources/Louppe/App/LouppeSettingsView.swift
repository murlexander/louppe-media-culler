import AppKit
import SwiftUI

struct LouppeSettingsView: View {
    @ObservedObject var store: SessionStore
    @Environment(\.openWindow) private var openWindow
    #if !APP_STORE
    let updates: CheckForUpdatesViewModel
    #endif

    @State private var selectedPage: SettingsPage = .general

    var body: some View {
        pages
            .frame(width: 620, height: 600)
            .tint(Color.louppeAccent)
            .toggleStyle(LouppeToggleStyle())
            .navigationTitle(selectedPage.title)
    }

    @ViewBuilder
    private var pages: some View {
        if #available(macOS 15.0, *) {
            TabView(selection: $selectedPage) {
                Tab(L10n.text("General"), systemImage: "gearshape", value: SettingsPage.general) {
                    generalSettings
                }
                Tab(L10n.text("Keyboard shortcuts"), systemImage: "keyboard", value: SettingsPage.shortcuts) {
                    shortcutSettings
                }
                Tab(L10n.text("Permissions"), systemImage: "hand.raised", value: SettingsPage.permissions) {
                    PermissionsSettingsView(store: store)
                }
            }
        } else {
            TabView(selection: $selectedPage) {
                generalSettings
                    .tabItem { Label(L10n.text("General"), systemImage: "gearshape") }
                    .tag(SettingsPage.general)
                shortcutSettings
                    .tabItem { Label(L10n.text("Keyboard shortcuts"), systemImage: "keyboard") }
                    .tag(SettingsPage.shortcuts)
                PermissionsSettingsView(store: store)
                    .tabItem { Label(L10n.text("Permissions"), systemImage: "hand.raised") }
                    .tag(SettingsPage.permissions)
            }
        }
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
                    Link(L10n.text("Contact Alex"), destination: AppBuildInfo.contactURL)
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

private enum SettingsPage: Hashable {
    case general, shortcuts, permissions

    var title: String {
        switch self {
        case .general: L10n.text("General")
        case .shortcuts: L10n.text("Keyboard shortcuts")
        case .permissions: L10n.text("Permissions")
        }
    }
}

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

/// The draft stays local, so that clamping can't rewrite a half-typed number.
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
            .onChange(of: store.burstGroupingInterval) { _, _ in
                if !isFocused { refreshDraft() }
            }
            .onChange(of: locale) { _, _ in
                if !isFocused { refreshDraft() }
            }
    }

    private func commit() {
        if hasEdits, let value = CaptureBurstIntervalInput.parse(draft, locale: locale) {
            store.setBurstGroupingInterval(value)
        }
        refreshDraft()
    }

    private func refreshDraft() {
        draft = CaptureBurstIntervalInput.format(store.burstGroupingInterval, locale: locale)
        hasEdits = false
    }
}
