import AppKit
import SwiftUI

struct AppStateCommands: Commands {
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
struct FocusedLouppeSessionCommands: Commands {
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
            Button(L10n.text("Command Palette…")) {
                actionableStore?.presentActionPalette()
            }
            .disabled(
                actionable?.isFileOperationRunning != false
            )

            Divider()

            Button(L10n.text("Rescan Folder")) {
                actionableStore?.rescan()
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
            Button(L10n.text("Undo Louppe Action")) {
                actionableStore?.undo()
            }
            .disabled(
                actionable?.isFileOperationRunning != false
                    || actionable?.canUndo != true
            )

            Button(L10n.text("Clear All Decisions…")) {
                actionableStore?.requestClearAllRatings()
            }
            .disabled(
                actionable?.hasDecisions != true
                    || actionable?.isFileOperationRunning != false
            )

            Button(L10n.text("Clear Stars and Labels…")) {
                actionableStore?.requestClearStarsAndLabels()
            }
            .disabled(actionable?.canClearArchiveStarsAndLabels != true)
        }

        CommandGroup(after: .saveItem) {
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

            Button(L10n.text("Export…")) {
                actionableStore?.presentExport()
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

            // SessionView asks for confirmation once pendingCleanUp is set.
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

            Button(L10n.text("Zoom In")) {
                actionableStore?.zoomView(larger: true)
            }
            .disabled(actionable?.canZoomView != true)

            Button(L10n.text("Zoom Out")) {
                actionableStore?.zoomView(larger: false)
            }
            .disabled(actionable?.canZoomView != true)

            Divider()

            Button(L10n.text("Fit Photo in Gallery")) {
                actionableStore?.zoomToFit()
            }
            .disabled(actionable?.canChangeGalleryImageSize != true)

            Button(L10n.text("View Photo at 100%")) {
                if actionableStore?.isAtActualSize != true {
                    actionableStore?.toggleZoom(.actual)
                }
            }
            .disabled(actionable?.canChangeGalleryImageSize != true)

            Button(L10n.text("View Photo at Phone Size")) {
                if actionableStore?.zoomMode != .small {
                    actionableStore?.toggleZoom(.small)
                }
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
                        || actionable?.canCompareFiles == false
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
                    .disabled(actionable?.canCompareFiles == false)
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
                .disabled(actionable?.isFileOperationRunning != false || actionable?.canCompareFiles == false)
            }
        }
    }
}

extension FocusedValues {
    @Entry var louppeSessionStore: SessionStore?
}
