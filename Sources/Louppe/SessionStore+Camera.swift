import Foundation

extension SessionStore {
    /// Opens the camera's photos like a folder. They stay on the camera.
    func openCamera(_ camera: ConnectedCamera, root: URL = CameraStandIns.root) {
        guard case .welcome = phase, !isNewFileOperationBlocked, !isSessionCommandPresentationActive else { return }
        closeCamera()
        beginProgressFlow(.cameraOpening, origin: .command)
        cameraOpening.start(camera, root: root) { [weak self] opened in
            guard let self else { opened?.close(); return }
            endProgressFlow()
            guard let opened, let folder = opened.folder?.url else {
                if let notice = cameraOpening.notice { announce(notice) }
                return
            }
            opened.lost = { [weak self, weak opened] in
                guard let self, let opened, self.camera === opened else { return }
                showCameraNotice(L10n.text("“\(opened.name)” is disconnected. Photos that already loaded stay visible, and your ratings are safe. Connect it again to go on."))
            }
            self.camera = opened
            usageCounts.recordFirst(\.firstCamera)
            openFolder(folder)
            if !opened.unusable.isEmpty {
                showCameraNotice(L10n.text("“\(opened.name)” can’t send these files over USB, so they aren’t shown: \(opened.unusable.prefix(3).joined(separator: ", ")). Use a card reader for them."))
            }
        }
    }

    /// A camera that comes back goes on where it was.
    func cameraDidConnect(_ found: ConnectedCamera) {
        guard let camera, !camera.isConnected, camera.key == found.key else { return }
        refreshCamera(camera, reconnecting: found) { [weak self] in self?.rescan() }
    }

    /// Lists the camera again before the folder is scanned again.
    func refreshCamera(_ camera: CameraSession, reconnecting found: ConnectedCamera? = nil, then scan: @escaping @MainActor () -> Void) {
        guard !isRefreshingCamera else { return }
        isRefreshingCamera = true
        Task {
            // Photos must not change under a copy or Clean Up, and a rescan is refused while one runs.
            @MainActor func waitForFileOperation() async {
                while isFileOperationRunning, self.camera === camera { try? await Task.sleep(for: .milliseconds(200)) }
            }
            await waitForFileOperation()
            do {
                if let found { try await camera.reconnect(found) } else { try await camera.refresh() }
                if self.camera === camera { cameraNotice = nil }
            } catch { if self.camera === camera { showCameraNotice(error.localizedDescription) } }
            await waitForFileOperation()
            if self.camera === camera { scan() }
            isRefreshingCamera = false
        }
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
