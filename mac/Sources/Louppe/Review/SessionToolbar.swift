import AppKit
import SwiftUI

/// Which toolbar controls accept input. Pure so tests can check the opening
/// contract without a live NSToolbar.
struct SessionToolbarAvailability: Equatable {
    let folder: Bool
    let filter: Bool
    let sort: Bool
    let viewPicker: Bool
    let undo: Bool
    let clearAll: Bool
    /// Visibility, not enablement: Grid shows it only with a folder tree.
    let leadingPaneToggle: Bool
    let info: Bool
    let cleanUp: Bool
    let export: Bool
}

extension SessionView {
    func toolbarShortcutHint(
        for action: ReviewShortcutAction,
        command: CommandShortcutAction? = nil,
        shortcutPreferences: ReviewShortcutPreferences? = nil,
        commandShortcutPreferences: CommandShortcutPreferences? = nil
    ) -> String {
        let reviewHint = (shortcutPreferences ?? shortcuts).hint(for: action, context: reviewShortcutContext)
        let commandHint = command.map { (commandShortcutPreferences ?? commandShortcuts).hint(for: $0) } ?? ""
        return [reviewHint, commandHint].filter { !$0.isEmpty }.joined(separator: " / ")
    }

    /// While a folder opens, only Folder (cancel), the view picker, Browser and Info
    /// work. While a job's progress panel locks the window, nothing does.
    var toolbarAvailability: SessionToolbarAvailability {
        let opening = isOpening
        let live = !store.isProgressFlowLocking
        let frame = store.drawWindowFrame()
        return SessionToolbarAvailability(
            folder: live && !store.isFileOperationRunning,
            filter: live && !opening,
            sort: live && !opening,
            viewPicker: live,
            undo: live && !opening && !store.isFileOperationRunning && frame.canUndo,
            clearAll: live && !opening && !store.isFileOperationRunning && frame.hasDecisions,
            leadingPaneToggle: effectiveViewMode.hasBrowser || hasLeadingPaneFolders || openingHasFolders,
            info: live,
            cleanUp: live && !opening && store.canCleanUp,
            export: live && !opening && store.canExport
        )
    }

    // MARK: - Toolbar

    private var folderButtonTitle: String {
        if let batch = store.photosBatch { return batch.snapshot.title }
        guard let folder = store.sourceFolder?.lastPathComponent else { return L10n.text("Folder") }
        return store.fileSelection == nil ? folder : L10n.text("Selected in \(folder)")
    }

    /// {folder} {filter · sort · view picker} = status = {undo · clear all}
    /// {browser or folders · info} {clean up} {export}. Fixed spacers part the glass groups.
    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        FolderToolbarItem(status: statusWidth, room: toolbarWidth - toolbarButtonsWidth) { nameWidth in
            // Returns to the start screen; the session is saved first.
            ToolbarButton(look: folderLook(nameWidth: nameWidth)) { look in
                Button {
                    if isOpening { store.cancelScan() } else { store.closeSession() }
                } label: {
                    Label(look.name, systemImage: look.symbol)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: look.nameWidth)
                }
            }
            .equatable()
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .navigation)
        }

        ToolbarItemGroup(placement: .navigation) {
            FilterToolbarButton(store: store, isEnabled: toolbarAvailability.filter)
            .popover(isPresented: $store.isFilterPresented, arrowEdge: .bottom) {
                // Toolbar popovers follow the Mac's language, not the window's, and
                // take the direction only from inside their content.
                FilterView(store: store).localizedInterface()
            }
            .disabled(!toolbarAvailability.filter)

            ToolbarButton(look: sortLook) { look in
                Button { store.isSortPresented.toggle() } label: {
                    ToolbarStateIcon(symbol: look.symbol, isActive: look.isActive)
                }
                .accessibilityValue(look.isActive ? L10n.text("Active") : L10n.text("Not active"))
            }
            .equatable()
            .popover(isPresented: $store.isSortPresented, arrowEdge: .bottom) {
                SortView(store: store).localizedInterface()
            }
            .disabled(!toolbarAvailability.sort)

            ViewModePicker(
                selection: viewModeSelection, mode: effectiveViewMode, owner: ObjectIdentifier(opening ?? store),
                help: L10n.text("Switch between Gallery and Grid (\(toolbarShortcutHint(for: .grid))) or show the map (\(toolbarShortcutHint(for: .map)))"),
                isEnabled: toolbarAvailability.viewPicker
            )
            .equatable()
        }

        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                principalStatus
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                principalStatus
            }
        }

        ToolbarItemGroup {
            ToolbarButton(look: undoLook) { look in
                Button { store.undo() } label: { Image(systemName: look.symbol) }
            }
            .equatable()
            ToolbarButton(look: clearLook) { look in
                Button { store.requestClearAllRatings() } label: { Image(systemName: look.symbol) }
            }
            .equatable()
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        panelToolbarContent

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        trailingActionToolbarContent
    }

    /// The buttons for the two side panels share one capsule, each on its
    /// panel's side, and each keeps its own overflow command. One group: macOS
    /// slides a new item of its own in, laying out the toolbar for half a second.
    private var panelToolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            if toolbarAvailability.leadingPaneToggle && paneUsesNativeLeadingEdge { leadingPaneButton }
            ToolbarButton(look: infoLook) { look in
                Button { store.showMetadataPanel.toggle() } label: { Image(systemName: look.symbol) }
            }
            .equatable()
            if toolbarAvailability.leadingPaneToggle && !paneUsesNativeLeadingEdge { leadingPaneButton }
        }
    }

    // The AppKit toolbar follows the system direction even when Louppe's
    // language puts the SwiftUI pane on the opposite edge.
    private var paneUsesNativeLeadingEdge: Bool {
        (layoutDirection == .rightToLeft) == (NSApp.userInterfaceLayoutDirection == .rightToLeft)
    }

    private var leadingPaneButton: some View {
        ToolbarButton(look: leadingPaneLook) { look in
            Button {
                withAnimation(look.isAnimated ? .default : nil) {
                    if isOpening { store.toggleOpeningBrowser() } else { store.toggleLeadingPane() }
                }
            } label: {
                Label(look.title, systemImage: look.symbol)
                    .labelStyle(.iconOnly)
            }
        }
        .equatable()
    }

    // MARK: - What the toolbar buttons show

    func folderLook(nameWidth: CGFloat) -> ToolbarButtonLook {
        // A camera's folder on the Mac is Louppe's own.
        let path = store.camera?.name ?? store.sourceFolder?.path
        var look = ToolbarButtonLook(
            isEnabled: toolbarAvailability.folder,
            symbol: store.photosBatch != nil ? "photo.on.rectangle"
                : store.fileSelection != nil ? "checkmark.rectangle.stack" : "folder",
            title: store.photosBatch != nil || store.fileSelection != nil ? folderButtonTitle
                : L10n.text("Current folder: \(path ?? L10n.text("none"))"),
            help: isOpening
                ? L10n.text("Cancel scanning and return to the start screen (Esc)")
                : store.fileSelection != nil
                ? L10n.text("Only the files you selected in \(path ?? ""). To review everything in it, choose File → Open Whole Folder.")
                : store.photosBatch == nil ? (path ?? L10n.text("Choose another media folder (⌘O)")) : L10n.text("Close Photos review")
        )
        look.name = folderButtonTitle
        look.nameWidth = nameWidth
        return look
    }

    var sortLook: ToolbarButtonLook {
        ToolbarButtonLook(isEnabled: toolbarAvailability.sort, symbol: ToolbarStateIcon.sortSymbol,
                          title: L10n.text("Sort Media"),
                          help: L10n.text("Sort media by date, name, type, duration, or metadata"),
                          isActive: store.isSortActive)
    }

    var undoLook: ToolbarButtonLook {
        ToolbarButtonLook(isEnabled: toolbarAvailability.undo, symbol: "arrow.uturn.backward", title: L10n.text("Undo"),
                          help: L10n.text("Undo the last decision, stars, color label, or clean-up (\(toolbarShortcutHint(for: .undo, command: .undo)))"))
    }

    var clearLook: ToolbarButtonLook {
        ToolbarButtonLook(isEnabled: toolbarAvailability.clearAll, symbol: "eraser", title: L10n.text("Clear All Decisions"),
                          help: store.archiveScopeIndices == nil
                              ? L10n.text("Clear all Yes/No decisions (\(toolbarShortcutHint(for: .clear)))")
                              : L10n.text("Clear Yes/No decisions in this folder (\(toolbarShortcutHint(for: .clear)))"))
    }

    var infoLook: ToolbarButtonLook {
        ToolbarButtonLook(isEnabled: toolbarAvailability.info, symbol: "info.circle",
                          title: store.showMetadataPanel ? L10n.text("Hide Info") : L10n.text("Show Info"),
                          help: L10n.text("Show or hide media information (\(toolbarShortcutHint(for: .info)))"))
    }

    var exportLook: ToolbarButtonLook {
        ToolbarButtonLook(isEnabled: toolbarAvailability.export, symbol: "square.and.arrow.up", title: L10n.text("Export"),
                          help: store.photosBatch == nil
                              ? L10n.text("Copy or move selected media, or write Metadata (XMP) sidecars (\(toolbarShortcutHint(for: .export, command: .export)))")
                              : L10n.text("Copy photos and videos to a folder (\(toolbarShortcutHint(for: .export, command: .export)))"))
    }

    var leadingPaneLook: ToolbarButtonLook {
        let showsFolders = (hasLeadingPaneFolders && store.archiveLeadingPane == .folders)
            || effectiveViewMode == .grid || openingHasFolders
        let title = showsFolders
            ? (isLeadingPaneVisible ? L10n.text("Hide Folders") : L10n.text("Show Folders"))
            : (isLeadingPaneVisible ? L10n.text("Hide Browser") : L10n.text("Show Browser"))
        let side = layoutDirection == .rightToLeft ? "right" : "left"
        var look = ToolbarButtonLook(
            // Visible as before; locked like the rest while a job runs.
            isEnabled: !store.isProgressFlowLocking,
            symbol: isLeadingPaneVisible ? "sidebar.squares.\(side)" : "sidebar.\(side)",
            title: title,
            help: showsFolders
                ? L10n.text("Show or hide Folders (\(toolbarShortcutHint(for: .folders)))")
                : L10n.text("Show or hide the Browser in the Gallery view (\(toolbarShortcutHint(for: .browser)))"))
        look.isAnimated = !reduceMotion
        return look
    }

    @ToolbarContentBuilder
    private var trailingActionToolbarContent: some ToolbarContent {
        ToolbarItem {
            Menu {
                CleanUpMenuItems(store: store)
            } label: {
                Image(systemName: "trash")
            }
            .disabled(!toolbarAvailability.cleanUp)
            .menuIndicator(.hidden)
            .tint(Color.primary)
            .accessibilityLabel(L10n.text("Clean Up"))
            .help(store.cameraCleanUpReason ?? L10n.text("Choose items to trash"))
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        // A bare Image: a Label with hidden text keeps room for it and pushes the
        // icon off the circle's center.
        ToolbarItem {
            ToolbarButton(look: exportLook) { look in
                Button { store.presentExport() } label: {
                    Image(systemName: look.symbol)
                        // Centers the share glyph by eye.
                        .offset(y: -1)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.louppeFilledAccent)
                .buttonBorderShape(.circle)
            }
            .equatable()
        }
    }
}
