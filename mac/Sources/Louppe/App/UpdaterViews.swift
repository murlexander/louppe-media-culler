import SwiftUI
import AppKit

#if !APP_STORE
import Combine
import Sparkle

/// Turns the menu command off while a check runs. The app keeps one: the menus are
/// built again as they open, and a new one could show the item wrongly until they close.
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

/// Sparkle owns the update window and the download. The app delegate also stops
/// an automatic installation while an operation runs.
struct CheckForUpdatesView: View {
    @ObservedObject var updates: CheckForUpdatesViewModel
    let isFileOperationRunning: Bool

    var body: some View {
        Button(L10n.text("Check for Updates…"), action: updates.updater.checkForUpdates)
            .disabled(!updates.canCheckForUpdates || isFileOperationRunning)
    }
}

/// Written only when a toggle changes, so Sparkle's defaults and earlier choices stay.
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
