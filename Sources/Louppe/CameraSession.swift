import Foundation

/// The camera whose photos are open. It keeps the connection until the folder closes.
@MainActor final class CameraSession {
    let name: String
    let key: String
    private(set) var folder: CameraFolder?
    private(set) var unusable: [String] = []
    private(set) var isConnected = false
    /// Whether this camera lets the Mac delete a photo.
    var canDelete: Bool { isConnected && source.canDelete }
    private var source: any CameraSource
    private let root: URL
    /// Called when the camera is unplugged or switched off.
    var lost: (@MainActor () -> Void)?

    init(_ camera: ConnectedCamera, root: URL = CameraStandIns.root) {
        name = camera.name
        key = camera.key
        source = camera.connect()
        self.root = root
    }

    /// Lists the camera and brings the folder up to date. Also for new photos, and after a reconnection.
    func refresh(found: @escaping @MainActor (Int) -> Void = { _ in }) async throws {
        let source = source
        source.lost = { [weak self] in
            guard let self, self.source === source else { return }
            isConnected = false
            lost?()
        }
        let files = try await source.files(found: found)
        try Task.checkCancellation()
        let (name, key, root) = (name, key, root)
        let result = try await Task.detached(priority: .userInitiated) {
            try CameraStandIns.sync(files, name: name, key: key, root: root)
        }.value
        try Task.checkCancellation()
        unusable = result.unusable
        isConnected = true
        if let folder {
            folder.update(result.files)
        } else {
            let folder = try CameraFolder(url: result.folder, store: CameraStandIns.store(for: key, root: root), files: result.files)
            folder.failed = { [weak self] in
                Task { @MainActor in
                    guard let self, self.isConnected else { return }
                    self.isConnected = false
                    self.lost?()
                }
            }
            folder.register()
            self.folder = folder
        }
    }

    func reconnect(_ camera: ConnectedCamera) async throws {
        source.close()
        source = camera.connect()
        try await refresh()
    }

    /// Where a photo waits for a moment on its way to the Trash.
    var staging: URL { CameraStandIns.store(for: key, root: root).appendingPathComponent(".leaving", isDirectory: true) }

    func close() {
        lost = nil
        folder?.close()
        source.close()
    }
}

/// Opening a camera, for the progress panel and the start screen.
@MainActor final class CameraOpening: ObservableObject {
    @Published private(set) var cameraName = ""
    /// The files listed so far. Nil when no camera is being opened.
    @Published private(set) var found: Int?
    @Published private(set) var isStopping = false
    /// Why the last camera didn't open.
    @Published var notice: String?
    private var task: Task<Void, Never>?

    func start(_ camera: ConnectedCamera, root: URL = CameraStandIns.root, finish: @escaping @MainActor (CameraSession?) -> Void) {
        guard task == nil else { return }
        cameraName = camera.name
        notice = nil
        isStopping = false
        found = 0
        task = Task {
            let session = CameraSession(camera, root: root)
            var opened: CameraSession?
            do {
                try await session.refresh { self.found = $0 }
                if session.folder?.isEmpty == false { opened = session } else {
                    notice = L10n.text("“\(cameraName)” shows no photos or videos. If it has some, open the USB setting in the camera’s menu and choose MTP, PTP or Card Reader, then connect it again.")
                }
            } catch is CancellationError {
            } catch { notice = L10n.text("“\(cameraName)” didn’t open. \(error.localizedDescription)") }
            if opened == nil { session.close() }
            task = nil
            found = nil
            isStopping = false
            finish(opened)
        }
    }

    func stop() {
        guard let task, !isStopping else { return }
        isStopping = true
        task.cancel()
    }

    #if LOUPPE_TEST_SEAMS
    func showForTesting(name: String, found: Int) { cameraName = name; self.found = found }
    #endif
}
