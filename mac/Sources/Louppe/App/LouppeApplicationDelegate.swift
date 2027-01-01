import AppKit
import Combine
import SwiftUI

/// Keep the process alive until file operations are safe and the newest rating
/// snapshot reaches stable storage. AppKit's terminate-later handshake avoids
/// freezing the main thread during the final save.
@MainActor
final class LouppeApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var store: SessionStore?
    var showMainWindow: (() -> Void)?
    private var folderOpening: FolderOpening?
    private var menuShortcuts: MenuShortcutColumns?
    private var pendingFolderURLs: [URL]?
    private var hasFinishedLaunching = false
    private var isPreparingToTerminate = false

    func configure(
        store: SessionStore,
        folderOpening: FolderOpening,
        showMainWindow: @escaping () -> Void
    ) {
        self.store = store
        self.folderOpening = folderOpening
        folderOpening.store = store
        if menuShortcuts == nil {
            menuShortcuts = MenuShortcutColumns(store: store)
        }
        self.showMainWindow = showMainWindow
        // Before any folder opens, so usage counts classify the install
        // from its state before this launch.
        store.prepareUserAsksForLaunch()
        openPendingFolderIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        hasFinishedLaunching = true
        menuShortcuts?.refresh()
        openPendingFolderIfNeeded()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingFolderURLs = urls
        openPendingFolderIfNeeded()
    }

    @objc(openMediaFolder:userData:error:)
    func openMediaFolder(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        if let message = FolderOpening.requestError(for: urls) {
            error.pointee = message as NSString
            return
        }
        if hasFinishedLaunching, let folderOpening {
            if let message = folderOpening.open(urls) {
                error.pointee = message as NSString
            }
            presentMainWindow()
        } else {
            pendingFolderURLs = urls
            openPendingFolderIfNeeded()
        }
    }

    func openPendingFolderIfNeeded() {
        guard hasFinishedLaunching, folderOpening != nil,
              pendingFolderURLs != nil else { return }
        // The hop also handles Finder events delivered during startup,
        // before the scene has mounted.
        DispatchQueue.main.async { [weak self] in
            guard let self, let urls = self.pendingFolderURLs,
                  let folderOpening = self.folderOpening else { return }
            self.pendingFolderURLs = nil
            self.presentMainWindow()
            folderOpening.open(urls)
        }
    }

    private func presentMainWindow() {
        showMainWindow?()
        if !LouppeLaunchEnvironment.isBackgroundLaunch() {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store?.isRecoveringInterruptedOperations == true {
            let alert = NSAlert()
            alert.messageText = L10n.text("File recovery is still running")
            alert.informativeText = L10n.text("Wait for recovery to finish, then quit.")
            alert.alertStyle = .warning
            alert.runModal()
            return .terminateCancel
        }
        if let operation = store?.activeFileOperation {
            let alert = NSAlert()
            switch operation {
            case .exportCopy:
                alert.messageText = L10n.text("Export is still copying files")
                alert.informativeText = L10n.text("Stop Copy or wait for it to finish, then quit.")
            case .exportMove:
                alert.messageText = L10n.text("Export is still moving files")
                alert.informativeText = L10n.text("Wait for Move to finish, then quit.")
            case .organizeSource:
                alert.messageText = L10n.text("The source folder is still being organized")
                alert.informativeText = L10n.text("Wait for moving or restoring to finish, then quit.")
            case .renameSource:
                alert.messageText = L10n.text("Files are still being renamed")
                alert.informativeText = L10n.text("Wait for renaming or restoring to finish, then quit.")
            case .photosOrganization:
                alert.messageText = L10n.text("Photos albums are still being updated")
                alert.informativeText = L10n.text("Cancel the album update or wait for verification to finish, then quit.")
            case .photosDeletion where store?.photosDeletionCheck != nil:
                alert.messageText = L10n.text("Louppe is checking what can be deleted")
                alert.informativeText = L10n.text("Cancel the check or wait for it to finish, then quit.")
            case .photosDeletion:
                alert.messageText = L10n.text("Items are still being deleted from Photos")
                alert.informativeText = L10n.text("Answer the question from macOS or wait for Photos to finish, then quit.")
            case .cleanUp:
                alert.messageText = L10n.text("Clean Up is still running")
                alert.informativeText = L10n.text("Wait for Trash or restore to finish, then quit.")
            }
            alert.alertStyle = .warning
            alert.runModal()
            return .terminateCancel
        }
        guard let store else { return .terminateNow }
        guard !isPreparingToTerminate else { return .terminateLater }
        isPreparingToTerminate = true
        // `.terminateLater` leaves AppKit interactive while persistence runs.
        // Freeze rating/navigation commands before taking the final snapshot
        // so a last key press cannot land after the data that authorizes Quit.
        store.beginTerminationPreparation()
        attemptFinalSave(store: store, application: sender)
        return .terminateLater
    }

    private func attemptFinalSave(
        store: SessionStore,
        application: NSApplication
    ) {
        Task { @MainActor [weak self, weak store] in
            guard let self, let store else {
                application.reply(toApplicationShouldTerminate: true)
                return
            }
            // Metadata publication is independently cancellable. Wait for a
            // safe between-file/atomic-replacement boundary before saving or
            // allowing AppKit to terminate the process.
            await store.cancelAndAwaitXMPPublication()
            let result = await store.saveSessionForTermination()
            // AppKit remains interactive during `.terminateLater`. No file
            // reconciliation may begin after the initial Quit check and then
            // be cut off by the final persistence reply.
            if store.isRecoveringInterruptedOperations
                || store.activeFileOperation != nil
                || store.isXMPPublicationRunning {
                self.isPreparingToTerminate = false
                store.cancelTerminationPreparation()
                application.reply(toApplicationShouldTerminate: false)
                return
            }
            if result?.canDiscardInMemoryState != false {
                await store.closeCameraForQuit()
                self.isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
                return
            }
            if result == .rejectedInvalidSnapshot {
                self.presentInvalidSnapshotFailure(
                    store: store,
                    application: application
                )
                return
            }
            self.presentSaveFailure(store: store, application: application)
        }
    }

    private func presentInvalidSnapshotFailure(
        store: SessionStore,
        application: NSApplication
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Session data failed a safety check")
        alert.informativeText = L10n.text("Louppe kept your saved ratings: the new snapshot failed a safety check. Cancel Quit to keep this session open. Quit without saving discards your latest changes.")
        alert.alertStyle = .critical
        alert.addButton(withTitle: L10n.text("Cancel Quit"))
        alert.addButton(withTitle: L10n.text("Quit Without Saving"))

        if alert.runModal() == .alertSecondButtonReturn {
            Task {
                await store.closeCameraForQuit()
                isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
            }
        } else {
            isPreparingToTerminate = false
            store.cancelTerminationPreparation()
            application.reply(toApplicationShouldTerminate: false)
        }
    }

    private func presentSaveFailure(
        store: SessionStore,
        application: NSApplication
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Your latest ratings aren't saved")
        alert.informativeText = store.persistenceWarning
            ?? L10n.text("Couldn’t save to the media folder or backup. Retry.")
        alert.alertStyle = .critical
        alert.addButton(withTitle: L10n.text("Retry Saving"))
        alert.addButton(withTitle: L10n.text("Cancel Quit"))
        alert.addButton(withTitle: L10n.text("Quit Without Saving"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            attemptFinalSave(store: store, application: application)
        case .alertThirdButtonReturn:
            Task {
                await store.closeCameraForQuit()
                isPreparingToTerminate = false
                application.reply(toApplicationShouldTerminate: true)
            }
        default:
            isPreparingToTerminate = false
            store.cancelTerminationPreparation()
            application.reply(toApplicationShouldTerminate: false)
        }
    }
}
