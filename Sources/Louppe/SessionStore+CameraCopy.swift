import AppKit

extension SessionStore {
    /// Asks for a folder, copies the camera's photos and videos there and opens it.
    func promptForCameraCopy(from camera: ConnectedCamera) {
        guard !isNewFileOperationBlocked, !isSessionCommandPresentationActive else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L10n.text("Choose or make a folder for the photos and videos on “\(camera.name)”. Louppe copies them there, then opens the folder.")
        panel.prompt = L10n.text("Copy Here")
        if panel.runModal() == .OK, let url = panel.url { copyPhotos(from: camera, to: url) }
    }

    func copyPhotos(from camera: ConnectedCamera, to folder: URL) {
        guard cameraCopyWillStart() else { return }
        cameraCopy.start(name: camera.name, source: camera.connect(), destination: folder) { [weak self] finished in
            guard let self else { return }
            cameraCopyDidEnd()
            if let finished { openFolder(finished) } else if let notice = cameraCopy.notice { announce(notice.message) }
        }
    }
}
