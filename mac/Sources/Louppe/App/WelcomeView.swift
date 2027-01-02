import AppKit
import SwiftUI

/// The start screen: pick a folder (or a recent one) to begin a session.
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

/// The bookmark, availability and error publications belong to the pins owner,
/// rather than depending on SessionStore to forward nested object changes.
private struct PinnedFoldersSection: View {
    @ObservedObject var pins: PinnedFoldersStore
    let open: (PinnedFolder) -> Void
    let reconnect: (PinnedFolder) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.text("Pinned folders"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if pins.isWorking {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel(L10n.text("Updating pinned folders"))
                }
                Spacer(minLength: 0)
                Button(action: chooseFolderToPin) {
                    Label(L10n.text("Pin Folder…"), systemImage: "pin")
                }
                .controlSize(.small)
                .help(L10n.text("Choose a folder to pin without opening it."))
            }
            if pins.folders.isEmpty {
                Text(L10n.text("Choose Pin Folder… to add a shortcut."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(pins.folders) { pin in
                HStack(spacing: 8) {
                    Button {
                        if pin.availability.opensDirectly { open(pin) }
                        else { reconnect(pin) }
                    } label: {
                        WelcomeSourceRow(
                            name: pin.name,
                            detail: pin.availability.opensDirectly ? pin.path : pin.availability.status,
                            symbol: pin.availability.opensDirectly ? "pin.fill" : "externaldrive.badge.exclamationmark"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(pins.openingPinID == pin.id)
                    .accessibilityLabel(pin.availability.opensDirectly
                        ? L10n.text("Open \(pin.name)") : L10n.text("Locate \(pin.name)…"))
                    .accessibilityValue(pin.availability.status)
                    .help(pin.path + "\n" + pin.availability.status)

                    Menu {
                        if pin.availability.opensDirectly {
                            Button(L10n.text("Open Folder")) { open(pin) }
                                .disabled(pins.openingPinID == pin.id)
                        }
                        Button(L10n.text("Locate Folder…")) { reconnect(pin) }
                        Divider()
                        Button(L10n.text("Unpin Folder")) {
                            Task { await pins.unpin(id: pin.id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .tint(Color.secondary)
                    .fixedSize()
                    .accessibilityLabel(L10n.text("Actions for \(pin.name)"))
                    .help(L10n.text("Open, locate, or unpin this folder"))
                }
                .opacity(isHeldBack(pin) ? 0 : 1)
                .disabled(isHeldBack(pin))
                .accessibilityHidden(isHeldBack(pin))
            }
            if let message = pins.statusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Pinned folders"))
    }

    private func isHeldBack(_ pin: PinnedFolder) -> Bool {
        pins.awaitsFirstCheck && pin.availability == .unchecked
    }

    private func chooseFolderToPin() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = L10n.text("Choose a folder to pin without opening it.")
        panel.prompt = L10n.text("Pin Folder")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await pins.pinSelectedFolder(url: url) }
        }
    }
}

/// Why a camera didn't open. It observes the opening itself, since SessionStore doesn't forward it.
private struct CameraNotice: View {
    @ObservedObject var opening: CameraOpening

    var body: some View {
        if let notice = opening.notice {
            StatusBanner(systemImage: "exclamationmark.triangle", emphasis: .warning, placement: .column) { Text(notice) }
        }
    }
}

/// The line under the source section, unless a camera notice already ends it with one.
private struct SourceDivider: View {
    @ObservedObject var opening: CameraOpening
    var body: some View { if opening.notice == nil { Divider() } }
}

/// Compact source shortcuts, shown only while cameras or physical drives are connected. The native
/// chooser gives the photographer control of the folder to review; a camera opens at once.
struct ConnectedDrivesView: View {
    private enum Source: Identifiable {
        case camera(ConnectedCamera)
        case drive(ConnectedDrive)

        var id: AnyHashable {
            switch self {
            case .camera(let camera): AnyHashable(camera.id)
            case .drive(let drive): AnyHashable(drive.id)
            }
        }
    }

    @ObservedObject var drives: ConnectedDrivesStore
    @ObservedObject var cameras: ConnectedCamerasStore
    var columnCount: Int = 1
    var columnWidth: CGFloat = 280
    let chooseFolder: (URL) -> Void
    let openCamera: (ConnectedCamera) -> Void

    private var sources: [Source] { cameras.cameras.map(Source.camera) + drives.drives.map(Source.drive) }

    var body: some View {
        let sources = sources, rowsPerColumn = max(1, (sources.count + columnCount - 1) / columnCount)
        if !sources.isEmpty || drives.statusMessage != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(cameras.cameras.isEmpty ? L10n.text("Connected drives") : L10n.text("Cameras and drives"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 16) {
                    ForEach(0..<columnCount, id: \.self) { column in
                        VStack(spacing: 4) {
                            ForEach(Array(sources.dropFirst(column * rowsPerColumn).prefix(rowsPerColumn))) { source in
                                switch source {
                                case .camera(let camera): cameraButton(camera)
                                case .drive(let drive): driveButton(drive)
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                if let message = drives.statusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func withWarning(_ text: String, isSlow: Bool) -> String {
        isSlow ? text + "\n" + ConnectionSpeed.warning : text
    }

    private func cameraButton(_ camera: ConnectedCamera) -> some View {
        Button { openCamera(camera) } label: {
            WelcomeSourceRow(name: camera.name, detail: L10n.text("Connected camera"), symbol: "camera", isSlow: camera.isSlow)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Open \(camera.name)"))
        .accessibilityValue(camera.isSlow ? ConnectionSpeed.warning : "")
        .help(withWarning(L10n.text("Open the photos and videos on \(camera.name)"), isSlow: camera.isSlow))
    }

    private func driveButton(_ drive: ConnectedDrive) -> some View {
        Button {
            Task { @MainActor in
                if let directory = await drives.directoryForOpening(drive) {
                    chooseFolder(directory)
                }
            }
        } label: {
            WelcomeSourceRow(
                name: drive.name,
                detail: drive.capacityDescription,
                symbol: "externaldrive",
                isOpening: drives.openingDriveID == drive.id,
                isSlow: drive.isSlow
            )
        }
        .buttonStyle(.plain)
        .disabled(drives.openingDriveID != nil)
        .accessibilityLabel(L10n.text("Choose a media folder on \(drive.name)"))
        .accessibilityValue(withWarning(drive.capacityDescription, isSlow: drive.isSlow))
        .help(withWarning(L10n.text("Choose a folder on \(drive.name)…\n\(drive.capacityDescription)"), isSlow: drive.isSlow))
    }
}

/// Folder and drive shortcuts share one compact, keyboard-accessible row.
private struct WelcomeSourceRow: View {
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

/// Shown while a folder scan is in progress.
struct ScanningView: View {
    @ObservedObject var store: SessionStore
    let found: Int

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(L10n.text("Scanning media"))
                .accessibilityValue(progressText)

            Text(L10n.text("Scanning “\(folderName)”…"))
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(folderPath)
                .accessibilityLabel(L10n.text("Scanning \(folderPath)"))

            Text(progressText)
                .foregroundStyle(.secondary)

        }
        .padding(.horizontal, 40)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    store.cancelScan()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .accessibilityHidden(true)
                        Text(L10n.text("Cancel Scan"))
                    }
                }
                .keyboardShortcut(escapeCancels ? .cancelAction : nil)
                .help(L10n.text("Cancel scanning and return to the start screen (Esc)"))
            }
            LaunchToolbarTitle()
        }
        .navigationTitle("")
        .onExitCommand {
            if store.hasStatusNotice { store.dismissStatusNotice() } else if escapeCancels { store.cancelScan() }
        }
    }

    /// Not while a result panel is up, which Esc closes, nor while the refresh
    /// after Rename or Organize still holds its Undo: closing the folder loses it.
    private var escapeCancels: Bool { !store.hasStatusNotice && !store.isHoldingUndoForRefresh }

    private var folderName: String {
        guard let folder = store.sourceFolder else { return L10n.text("Folder") }
        return folder.lastPathComponent.isEmpty ? folder.path : folder.lastPathComponent
    }

    private var folderPath: String {
        store.sourceFolder?.path ?? ""
    }

    private var progressText: String {
        guard found > 0 else { return L10n.text("Looking for media…") }
        return L10n.plural("%lld items found", found)
    }
}

/// Welcome and Scanning deliberately use a real unified toolbar rather than a
/// custom rounded window. On macOS 26 this gives the launch window Apple's
/// larger native toolbar-window corners while preserving the centered title.
private struct LaunchToolbarTitle: ToolbarContent {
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
