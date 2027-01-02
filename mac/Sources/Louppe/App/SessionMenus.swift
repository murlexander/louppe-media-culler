import Combine
import SwiftUI

/// Everything the menus show of the session. Its names are the store's own.
struct SessionMenuState: Equatable {
    let isSessionCommandPresentationActive, isFileOperationRunning, isProgressFlowLocking: Bool
    let hasSourceFolder, isPhotosReview, isEmpty: Bool
    let canUndo, hasDecisions, canClearArchiveStarsAndLabels: Bool
    let canAddToPhotosAlbum, canOrganizeSource, canRenameSource, canExport, canHandOffSelection, canCleanUp, canFindExactDuplicates, canCompareFiles: Bool
    let viewMode: ViewMode
    let archiveLeadingPane: ArchiveLeadingPane
    let hasArchiveFolders, isLeadingPaneVisible, canExpandAllArchiveFolders, canCollapseAllArchiveFolders: Bool
    let canSelectEnclosingArchiveFolder, canSelectPreviousArchiveFolder, canSelectNextArchiveFolder: Bool
    let canSelectNextUnfinishedArchiveFolder, canRevealCurrentItemArchiveFolder, canSelectAllArchiveMedia: Bool
    let canChangeGalleryImageSize, canZoomView, canOpenWholeFolder: Bool
    let showClippingWarnings, canToggleClippingWarnings, showFocusPeaking, canToggleFocusPeaking: Bool
    let isXMPPublicationRunning, isGroupedReviewActive: Bool

    @MainActor
    init(_ store: SessionStore) {
        isSessionCommandPresentationActive = store.isSessionCommandPresentationActive
        isFileOperationRunning = store.isFileOperationRunning
        isProgressFlowLocking = store.isProgressFlowLocking
        hasSourceFolder = store.sourceFolder != nil
        isPhotosReview = store.photosBatch != nil
        isEmpty = store.items.isEmpty
        canUndo = store.canUndo
        hasDecisions = store.archiveRatedCount != 0
        canClearArchiveStarsAndLabels = store.canClearArchiveStarsAndLabels
        canAddToPhotosAlbum = store.canAddToPhotosAlbum
        canOrganizeSource = store.canOrganizeSource
        canRenameSource = store.canRenameSource
        canExport = store.canExport
        canHandOffSelection = store.canHandOffOriginals(.selection)
        canCleanUp = store.canCleanUp
        canFindExactDuplicates = store.canFindExactDuplicates
        canCompareFiles = store.canCompareFiles
        viewMode = store.viewMode
        archiveLeadingPane = store.archiveLeadingPane
        hasArchiveFolders = store.hasArchiveFolders
        isLeadingPaneVisible = store.isLeadingPaneVisible
        canExpandAllArchiveFolders = store.canExpandAllArchiveFolders
        canCollapseAllArchiveFolders = store.canCollapseAllArchiveFolders
        canSelectEnclosingArchiveFolder = store.canSelectEnclosingArchiveFolder
        canSelectPreviousArchiveFolder = store.canSelectPreviousArchiveFolder
        canSelectNextArchiveFolder = store.canSelectNextArchiveFolder
        canSelectNextUnfinishedArchiveFolder = store.canSelectNextUnfinishedArchiveFolder
        canRevealCurrentItemArchiveFolder = store.canRevealCurrentItemArchiveFolder
        canSelectAllArchiveMedia = store.canSelectAllArchiveMedia
        canChangeGalleryImageSize = store.viewMode == .gallery
            && store.currentItem.map { $0.mediaKind == .photo && $0.isSupported } == true
        canZoomView = store.canZoomView
        canOpenWholeFolder = store.canOpenWholeFolder
        showClippingWarnings = store.showClippingWarnings
        canToggleClippingWarnings = store.canToggleClippingWarnings
        showFocusPeaking = store.showFocusPeaking
        canToggleFocusPeaking = store.canToggleFocusPeaking
        isXMPPublicationRunning = store.isXMPPublicationRunning
        isGroupedReviewActive = store.groupedReview.isActive
    }
}

/// Lets the menus be built again only when something they show has changed, or
/// when the menu bar opens. The store publishes on every step, and most steps
/// change no menu item.
@MainActor
final class SessionMenus: ObservableObject {
    private(set) var state: SessionMenuState
    private let store: SessionStore
    private var subscriptions: Set<AnyCancellable> = []
    private var isUpdateScheduled = false
    /// The store has published since the menus were built.
    private var hasStoreChanged = false

    init(store: SessionStore) {
        self.store = store
        state = SessionMenuState(store)
        // The map reports on its own when its photos appear.
        store.objectWillChange.merge(with: store.reviewWillChange, store.mapReview.objectWillChange).sink { [weak self] in
            self?.hasStoreChanged = true
            self?.scheduleUpdate()
        }.store(in: &subscriptions)
        // AppKit drops some of `MenuShortcutColumns`' hints while other menus
        // open; items that are built again get theirs back.
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { @Sendable [weak self] notification in
                guard Thread.isMainThread else { return }
                let menu = (notification.object as? NSMenu).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self, self.hasStoreChanged, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                    self.build(SessionMenuState(self.store))
                }
            }.store(in: &subscriptions)
    }

    /// The store publishes before it changes, and often several times in a turn.
    private func scheduleUpdate() {
        guard !isUpdateScheduled else { return }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func update() {
        isUpdateScheduled = false
        let new = SessionMenuState(store)
        if new != state { build(new) }
    }

    private func build(_ new: SessionMenuState) {
        hasStoreChanged = false
        objectWillChange.send()
        state = new
    }
}
