import AppKit
import SwiftUI

struct WelcomeView: View {
    @ObservedObject var store: SessionStore
    private let availableScreenWidth: CGFloat
    private let scrollsVertically: Bool
    // Preserve the minimum height and keep scrolling rows clear of Help.
    private let helpFooterHeight: CGFloat = 16 + 28 + 24
    @StateObject private var connectedDrives: ConnectedDrivesStore
    @ObservedObject private var connectedCameras: ConnectedCamerasStore
    @Environment(\.openWindow) private var openWindow
    var isFolderDropTarget = false
    /// Receives the padded intrinsic content size, measured before the outer
    /// fill frame, so it describes the space needed, not the current window.
    private let onContentSizeChange: (CGSize) -> Void
    @State private var isNewSessionConfirmationPresented = false

    init(
        store: SessionStore,
        availableScreenWidth: CGFloat = NSScreen.main?.visibleFrame.width ?? 1280,
        connectedDrives: ConnectedDrivesStore = ConnectedDrivesStore(),
        connectedCameras: ConnectedCamerasStore = .none,
        scrollsVertically: Bool = false,
        isFolderDropTarget: Bool = false,
        onContentSizeChange: @escaping (CGSize) -> Void = { _ in }
    ) {
        self.store = store
        self.availableScreenWidth = availableScreenWidth
        self.scrollsVertically = scrollsVertically
        self.isFolderDropTarget = isFolderDropTarget
        self.onContentSizeChange = onContentSizeChange
        self.connectedCameras = connectedCameras
        _connectedDrives = StateObject(wrappedValue: connectedDrives)
    }

    // Keep the common case to two quiet columns. Additional drive columns
    // fit the available width: the display on launch, the retained window on Back.
    private var driveColumnCount: Int {
        let recentWidth: CGFloat = showsRecents ? 300 : 0
        let available = availableScreenWidth - 64 - recentWidth
        let fittingColumns = max(1, Int((available + 16) / 296))
        return min(fittingColumns, max(1, (connectedCameras.cameras.count + connectedDrives.drives.count + 5) / 6))
    }

    private var sourcesWidth: CGFloat {
        let drivesWidth = CGFloat(driveColumnCount) * 280 + CGFloat(driveColumnCount - 1) * 16
        return hasConnectedDrives && showsRecents ? 300 + drivesWidth : max(392, drivesWidth)
    }

    // Without recent folders, drive columns stretch to the full section width
    // so a single column lines up with Pinned folders instead of floating.
    private var driveColumnWidth: CGFloat {
        guard !showsRecents else { return 280 }
        let gaps = CGFloat(driveColumnCount - 1) * 16
        return max(280, (sourcesWidth - gaps) / CGFloat(driveColumnCount))
    }

    /// Also while a slow list resolves, so the drives don't move under the pointer when it arrives.
    private var showsRecents: Bool {
        !store.recentFolders.isEmpty || store.pendingRecentCount > 0
    }

    private var hasConnectedDrives: Bool {
        !connectedCameras.cameras.isEmpty || !connectedDrives.drives.isEmpty || connectedDrives.statusMessage != nil
    }

    private var measuredContent: some View {
        VStack(spacing: 0) {
            welcomeContent
            footer
        }
        .frame(width: sourcesWidth)
        .padding(.horizontal, 32)
        .padding(.top, 20)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            onContentSizeChange(size)
        }
    }

    /// Space under the sources for Help, and for the usage-counts panel while
    /// it floats there, so neither ever covers a folder or drive.
    private var footer: some View {
        ZStack(alignment: .bottom) {
            Color.clear.frame(height: helpFooterHeight)
            UsageCountsConsentGate(usageCounts: store.usageCounts, asks: store.supportAsks) {
                UsageCountsConsentPanel { _ in }
                    .hidden()
                    .padding(.top, 16)
                    .padding(.bottom, 24)
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if scrollsVertically {
                ScrollView(.vertical) {
                    measuredContent
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, helpFooterHeight)
            } else {
                measuredContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomTrailing) {
            HelpLink {
                openWindow(id: LouppeHelpWindow.id)
            }
            .frame(width: 28, height: 28)
            .accessibilityLabel(L10n.text("Quick Start and supported formats"))
            .help(L10n.text("Quick Start and supported formats"))
            .padding(24)
        }
        .overlay(alignment: .bottom) {
            UsageCountsConsentGate(usageCounts: store.usageCounts, asks: store.supportAsks) {
                UsageCountsConsentPanel { store.usageCounts.choose($0) }
                    .onAppear { store.supportAsks.consentRowDidAppear() }
                    .padding(.bottom, 24)
            }
        }
        .onAppear {
            connectedDrives.start()
            connectedCameras.start()
        }
        .task { await store.pinnedFolders.refresh() }
        .onDisappear {
            connectedDrives.stop()
            store.cameraOpening.notice = nil
        }
        .contentShape(Rectangle())
        .alert(
            L10n.text("Open as a New Session?"),
            isPresented: $isNewSessionConfirmationPresented
        ) {
            Button(L10n.text("Open as New Session"), role: .destructive) {
                store.openIdentityConflictAsNewSession()
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.text("This replaces this folder’s saved decisions and opens its files as Unmarked. Photos and videos stay unchanged.")
            )
        }
        .toolbar { LaunchToolbarTitle() }
        .navigationTitle("")
    }

    private var welcomeContent: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Button {
                    store.promptForSourceFolder()
                } label: {
                    Label(L10n.text("Open Folder…"), systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.louppeFilledAccent)
                .controlSize(.large)
                .frame(maxWidth: 320)
                .keyboardShortcut("o")

                Button { store.presentPhotosLibrary() } label: {
                    Label(L10n.text("Open Apple Photos…"), systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .frame(maxWidth: 320)

                Label(
                    isFolderDropTarget
                        ? L10n.text("Release to open in Louppe")
                        : L10n.text("or drag a media folder in this window"),
                    systemImage: isFolderDropTarget
                        ? "folder.badge.plus"
                        : "arrow.down.doc"
                )
                .font(.callout)
                .foregroundStyle(
                    isFolderDropTarget ? Color.louppeAccent : .secondary
                )
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("Source"))

            if let error = store.scanError {
                StatusBanner(systemImage: "exclamationmark.triangle", emphasis: .warning, placement: .column) {
                    Text(error)
                } actions: {
                    if store.canOpenMismatchedSessionAnyway {
                        Button(L10n.text("Open Anyway")) {
                            store.openMismatchedSessionAnyway()
                        }
                        .accessibilityHint(
                            L10n.text("Loads saved ratings after checking they match the files in this folder")
                        )
                    } else if store.canOpenIdentityConflictAsNewSession {
                        Button(L10n.text("Open as New Session")) {
                            isNewSessionConfirmationPresented = true
                        }
                        .accessibilityHint(
                            L10n.text("Forgets saved decisions for this folder and opens the current files as Unmarked")
                        )
                    } else if store.canOpenWholeFolder {
                        Button(L10n.text("Open Whole Folder")) { store.openWholeFolder() }
                    }
                }
            }
            CameraNotice(opening: store.cameraOpening)
            // A banner above already ends the source section with a line.
            if store.scanError == nil { SourceDivider(opening: store.cameraOpening) }

            PinnedFoldersSection(
                pins: store.pinnedFolders,
                open: store.openPinnedFolder,
                reconnect: store.reconnectPinnedFolder
            )

            if showsRecents || hasConnectedDrives {
                Divider()
                HStack(alignment: .top, spacing: 20) {
                    if showsRecents {
                        recentFolders
                            .frame(width: hasConnectedDrives ? 280 : 392)
                    }
                    if hasConnectedDrives {
                        ConnectedDrivesView(
                            drives: connectedDrives,
                            cameras: connectedCameras,
                            columnCount: driveColumnCount,
                            columnWidth: driveColumnWidth,
                            chooseFolder: { store.promptForSourceFolder(initialDirectory: $0) },
                            openCamera: { store.openCamera($0) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }

        }
    }

    private var recentFolders: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("Recent folders"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 4) {
                ForEach(store.recentFolders.prefix(5), id: \.path) { url in
                    Button {
                        store.openFolder(url)
                    } label: {
                        WelcomeSourceRow(
                            name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                            detail: abbreviatedParentPath(url),
                            symbol: "clock"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Open \(url.path)"))
                    .help(url.path)
                }
                ForEach(0..<min(store.pendingRecentCount, max(0, 5 - store.recentFolders.count)), id: \.self) { _ in
                    WelcomeSourceRow(name: " ", detail: " ", symbol: "clock").hidden()
                }
            }
        }
    }

    private func abbreviatedParentPath(_ url: URL) -> String {
        let path = url.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// The line under the source section, unless a camera notice already ends it with one.
private struct SourceDivider: View {
    @ObservedObject var opening: CameraOpening
    var body: some View { if opening.notice == nil { Divider() } }
}

struct WelcomeSourceRow: View {
    let name: String
    let detail: String
    let symbol: String
    var isOpening = false
    var isSlow = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if isOpening {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isSlow {
                        Spacer(minLength: 0)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.orange)
                            Text(L10n.text("Slow connection")).foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        .fixedSize()
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A real unified toolbar, which gives the launch window Apple's larger
/// toolbar-window corners on macOS 26 and a centered title.
struct LaunchToolbarTitle: ToolbarContent {
    @ToolbarContentBuilder
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                Text("Louppe")
                    .font(.headline)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                Text("Louppe")
                    .font(.headline)
            }
        }
    }
}
