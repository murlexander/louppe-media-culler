import AppKit
import SwiftUI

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
