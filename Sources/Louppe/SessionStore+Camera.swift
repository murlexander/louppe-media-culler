import Foundation

extension SessionStore {
    /// Opens the camera's photos like a folder. They stay on the camera.
    func openCamera(_ camera: ConnectedCamera, root: URL = CameraStandIns.root) {
        guard case .welcome = phase, !isFileOperationRunning, !isSessionCommandPresentationActive else { return }
        closeCamera()
        beginProgressFlow(.cameraOpening, origin: .command)
        cameraOpening.start(camera, root: root) { [weak self] opened in
            guard let self else { opened?.close(); return }
            endProgressFlow()
            guard let opened, let folder = opened.folder?.url else {
                if let notice = cameraOpening.notice { announce(notice) }
                return
            }
            opened.lost = { [weak self, weak opened] error in
                guard let self, let opened, self.camera === opened else { return }
                showCameraNotice(Self.notice(error, from: opened.name))
            }
            self.camera = opened
            usageCounts.recordFirst(\.firstCamera)
            openFolder(folder)
            if let notice = opened.unusableNotice { showCameraNotice(notice) }
        }
    }

    /// A camera that comes back goes on where it was.
    func cameraDidConnect(_ found: ConnectedCamera) {
        guard let camera, !camera.isConnected, camera.key == found.key else { return }
        refreshCamera(camera, reconnecting: found) { [weak self] in self?.rescanSource() }
    }

    private static func notice(_ error: any Error, from name: String) -> String {
        switch error as? CameraError {
        case .disconnected: L10n.text("“\(name)” is disconnected. Photos that already loaded stay visible, and your ratings are safe. Connect it again to go on.")
        case .noAnswer: L10n.text("“\(name)” stopped answering. Photos that already loaded stay visible, and your ratings are safe. Switch it off and on. If Louppe doesn’t go on by itself, use Rescan Folder.")
        default: error.localizedDescription
        }
    }

    /// Lists the camera again before the folder is scanned again.
    func refreshCamera(_ camera: CameraSession, reconnecting found: ConnectedCamera? = nil, then scan: @escaping @MainActor () -> Void) {
        guard !isRefreshingCamera else {
            if let found { cameraThatCameBack = found }
            return
        }
        isRefreshingCamera = true
        cameraThatCameBack = nil
        // One that fell silent may still be plugged in. It needs a new connection.
        var found = found ?? (camera.isConnected ? nil : listedCamera?(camera.key))
        Task {
            // Photos must not change under a copy or Clean Up, and a rescan is refused while one runs.
            @MainActor func waitForFileOperation() async {
                while isFileOperationRunning, self.camera === camera { try? await Task.sleep(for: .milliseconds(200)) }
            }
            await waitForFileOperation()
            repeat {
                do {
                    if let found { try await camera.reconnect(found) } else { try await camera.refresh() }
                    if self.camera === camera {
                        // Said once: a rescan repeats it on screen but not aloud.
                        cameraNotice = camera.unusableNotice
                    }
                } catch { if self.camera === camera { showCameraNotice(Self.notice(error, from: camera.name)) } }
                // The cable may have been pulled and put back while it was listed.
                found = camera.isConnected ? nil : cameraThatCameBack
                cameraThatCameBack = nil
            } while found != nil && self.camera === camera
            await waitForFileOperation()
            if self.camera === camera { scan() }
            isRefreshingCamera = false
        }
    }

    /// Why Clean Up is grayed out on this camera.
    var cameraCleanUpReason: String? {
        guard let camera, !camera.canDelete else { return nil }
        return camera.isConnected ? L10n.text("This camera doesn’t let a computer delete photos.") : L10n.text("Connect the camera again or use Rescan Folder first.")
    }

    /// Also a camera that is still opening.
    func closeCameraForQuit() async {
        await cameraOpening.closeForQuit()
        await camera?.closeAndClear()
    }

    func closeCamera() {
        camera?.close()
        camera = nil
        cameraNotice = nil
    }

    private func showCameraNotice(_ message: String) {
        cameraNotice = message
        announce(message)
    }
}

// MARK: - Clean Up

extension SessionStore {
    /// What Clean Up runs instead of its worker while a camera is open. It can be stopped but not undone:
    /// a camera takes no photos back.
    func cameraCleanUp(_ photos: [CleanUpPhotoSnapshot], progress: @escaping CleanUpWorker.Progress) -> (@Sendable () -> TrashBatchResult)? {
        guard let camera, let folder = camera.folder else { return nil }
        let stop = ExportWorker.CancelFlag(), staging = camera.staging
        cameraCleanUpStop = stop
        #if LOUPPE_TEST_SEAMS
        let trash = cameraTrashForTesting ?? CameraStandIns.trash
        #else
        let trash = CameraStandIns.trash
        #endif
        return { CameraCleanUp.run(photos, in: folder, staging: staging, trash: trash, isStopped: { stop.isSet }, progress: progress) }
    }
}
