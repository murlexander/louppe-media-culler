import Foundation

extension SessionStore {
    /// Opens the camera's photos like a folder. They stay on the camera.
    func openCamera(_ camera: ConnectedCamera) {
        guard case .welcome = phase, !isNewFileOperationBlocked, !isSessionCommandPresentationActive else { return }
        beginProgressFlow(.cameraOpening, origin: .command)
        cameraOpening.start(camera) { [weak self] opened in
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
            do {
                if let found { try await camera.reconnect(found) } else { try await camera.refresh() }
                if self.camera === camera { cameraNotice = nil }
            } catch { if self.camera === camera { showCameraNotice(error.localizedDescription) } }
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
