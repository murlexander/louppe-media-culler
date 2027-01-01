import SwiftUI

/// Settings → Permissions: what Louppe may use, and how to take it back.
struct PermissionsSettingsView: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        LouppeSettingsForm {
            PhotosPermissionSection(store: store, browser: store.photosBrowser)

            Section {
                LabeledContent(L10n.text("Files & Folders")) { SystemSettingsButton(page: .filesAndFolders) }
            } header: {
                Text(L10n.text("Folders, drives and cameras"))
            } footer: {
                Text(L10n.text("macOS asks the first time Louppe opens a camera, card or external drive. You can change your answer in System Settings."))
                    .fixedSize(horizontal: false, vertical: true)
            }

            MapSettingsSection(state: store.mapReview)

            UsageCountsSettingsSection(usageCounts: store.usageCounts)
        }
        .accessibilityIdentifier("louppe.settings.permissions")
    }
}

private struct PhotosPermissionSection: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var browser: PhotosLibraryBrowser

    var body: some View {
        Section {
            LabeledContent(L10n.text("Library access")) {
                HStack(spacing: 12) {
                    if let access = browser.access { Text(access.title) }
                    // Until macOS has asked, its Photos page doesn't list Louppe.
                    if browser.access != .notAsked { SystemSettingsButton(page: .photos) }
                }
            }
            // A choice that changes the open review waits for a running job.
            Toggle(L10n.text("Download from iCloud"), isOn: Binding(
                get: { store.photosDownloadsFromICloud },
                set: { store.setPhotosDownloads(allowed: $0) }))
                .disabled(store.isProgressFlowLocking)
                .accessibilityIdentifier("louppe.settings.photosDownloads")
        } header: {
            Text(L10n.text("Apple Photos"))
        } footer: {
            PhotosDownloadsDescription()
        }
        .task { await browser.refreshAccess() }
        // A window becomes key again on the way back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await browser.refreshAccess() }
        }
    }
}

/// What “Download from iCloud” does, the same in the chooser and in Settings.
struct PhotosDownloadsDescription: View {
    static var text: String { L10n.text("Photos and videos that aren’t on this Mac download when you view, play or copy them.") }
    var body: some View {
        Text(Self.text)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Opens one page of System Settings → Privacy & Security.
struct SystemSettingsButton: View {
    enum Page: String {
        case photos = "Privacy_Photos"
        case filesAndFolders = "Privacy_FilesAndFolders"
    }
    let page: Page
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(L10n.text("Open System Settings…")) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(page.rawValue)") {
                openURL(url)
            }
        }
    }
}

private extension PhotosLibraryAccess {
    var title: String {
        switch self {
        case .allPhotos: L10n.text("All photos")
        case .selectedPhotos: L10n.text("Selected photos")
        case .notAllowed: L10n.text("Not allowed")
        case .notAsked: L10n.text("Not asked yet")
        }
    }
}
