@preconcurrency import ImageCaptureCore
import ObjectiveC

/// A camera on a cable that speaks PTP, the camera protocol. It never appears as a drive.
struct ConnectedCamera: Identifiable {
    let id: UUID
    let name: String
    /// A better cable or port would make it faster.
    var isSlow = false
    let connect: @MainActor () -> any CameraSource
}

@MainActor protocol CameraFinding: AnyObject {
    func start(changed: @escaping @MainActor ([ConnectedCamera]) -> Void)
    func stop()
}

/// Looks for cameras while the start screen shows.
@MainActor final class ConnectedCamerasStore: ObservableObject {
    @Published private(set) var cameras: [ConnectedCamera] = []
    private let finder: (any CameraFinding)?

    static let none = ConnectedCamerasStore(finder: nil)

    init(finder: (any CameraFinding)?) { self.finder = finder }

    func start() { finder?.start { [weak self] in self?.cameras = $0 } }

    func stop() {
        finder?.stop()
        cameras = []
    }
}

/// Finds cameras through ImageCaptureCore, as Image Capture does. The system names a connected camera
/// only once to each app, so after the first start the search goes on until Louppe quits.
@MainActor final class CameraFinder: NSObject, CameraFinding {
    private var browser: ICDeviceBrowser?
    private var found: [(device: ICCameraDevice, camera: ConnectedCamera)] = []
    private var changed: (@MainActor ([ConnectedCamera]) -> Void)?

    func start(changed: @escaping @MainActor ([ConnectedCamera]) -> Void) {
        self.changed = changed
        changed(found.map(\.camera))
        guard browser == nil else { return }
        let browser = ICDeviceBrowser()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
        self.browser = browser
    }

    func stop() { changed = nil }

    private func listed(_ device: ICCameraDevice, id: UUID) -> ConnectedCamera {
        let name = device.name.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.text("Camera")
        // The folder chooser may stay open long after the cable was pulled.
        return ConnectedCamera(id: id, name: name) { [weak self] in
            CameraConnection(device, isGone: self?.found.contains { $0.device === device } != true)
        }
    }

    private func checkSpeed(of device: ICCameraDevice) {
        let vendor = Int(device.usbVendorID), product = Int(device.usbProductID), location = Int(device.usbLocationID)
        Task {
            let isSlow = await Task.detached { ConnectionSpeed.isSlow(vendor: vendor, product: product, location: location) }.value
            guard isSlow, let index = found.firstIndex(where: { $0.device === device }) else { return }
            found[index].camera.isSlow = true
            changed?(found.map(\.camera))
        }
    }

    /// A card reader or a camera in its card-reader mode is a drive and already listed as one.
    /// Photos on an iPhone or iPad open from Apple Photos.
    private static func isCamera(_ device: ICCameraDevice) -> Bool {
        device.transportType != ICDeviceTransport.transportTypeMassStorage.rawValue && device.usbVendorID != 0x05ac
    }
}

extension CameraFinder: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            guard let camera = device as? ICCameraDevice, Self.isCamera(camera),
                  !found.contains(where: { $0.device === camera }) else { return }
            found.append((camera, listed(camera, id: UUID())))
            changed?(found.map(\.camera))
            checkSpeed(of: camera)
        }
    }

    /// The model may be known only a moment after the camera appeared.
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, deviceDidChangeName device: ICDevice) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            guard let index = found.firstIndex(where: { $0.device === device }) else { return }
            let isSlow = found[index].camera.isSlow
            found[index].camera = listed(found[index].device, id: found[index].camera.id)
            found[index].camera.isSlow = isSlow
            changed?(found.map(\.camera))
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            found.removeAll { $0.device === device }
            changed?(found.map(\.camera))
        }
    }
}

/// ImageCaptureCore promises the main thread for these messages. Should it break that once, the app goes on.
private func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}

/// One session with a camera. It opens, lists and reads, one request at a time, and each request ends
/// when the camera answers, falls silent, is unplugged, or the copying is stopped.
@MainActor final class CameraConnection: CameraSource {
    private typealias Answer = Result<Data, any Error>

    private let device: ICCameraDevice
    private var pending: (id: Int, continuation: CheckedContinuation<Data, any Error>)?
    private var requests = 0
    private var lastSign = ContinuousClock.now
    private var isGone: Bool
    private var isOpen = false
    fileprivate private(set) var isClosed = false
    private var found: (@MainActor (Int) -> Void)?
    private var count = 0
    private nonisolated(unsafe) static let key = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
    /// Longer than any answer of a working camera.
    private static let silence: Duration = .seconds(30)

    init(_ device: ICCameraDevice, isGone: Bool) {
        self.device = device
        self.isGone = isGone
    }

    func files(found: @escaping @MainActor (Int) -> Void) async throws -> [any CameraFile] {
        self.found = found
        defer { self.found = nil }
        // The device doesn't keep its delegate and still talks to it for a moment after it was
        // unplugged, so the delegate lives exactly as long as the device.
        let ears = CameraEars(self)
        objc_setAssociatedObject(device, Self.key, ears, .OBJC_ASSOCIATION_RETAIN)
        device.delegate = ears
        // Some devices offer a converted copy instead of the photo they took.
        if device.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) { device.mediaPresentation = .originalAssets }
        // Once open, some cameras say nothing for minutes while they list a full card. Stop works all the while.
        _ = try await ask(silence: self.isOpen ? .seconds(900) : .seconds(120), sign: { [device] in Int(device.contentCatalogPercentCompleted) }) { [device] _ in device.requestOpenSession() }
        return Self.files(in: (device.mediaFiles ?? []) + (device.contents ?? [])).map { PTPFile($0, connection: self) }
    }

    /// A session left open hides some cameras until they are plugged in again.
    func close() {
        isClosed = true
        finish(requests, .failure(CancellationError()))
        if !isGone { device.requestCloseSession() }
    }

    fileprivate func read(_ file: ICCameraFile, at offset: Int64, count: Int) async throws -> Data {
        do {
            return try await ask(silence: Self.silence) { answer in
                file.requestReadData(atOffset: off_t(offset), length: off_t(count)) { @Sendable data, error in
                    answer(data.map(Answer.success) ?? .failure(Self.explained(error)))
                }
            }
        } catch { throw try await settled(error) }
    }

    /// Pulling the cable fails a request a moment before the camera is reported gone.
    private func settled(_ error: any Error) async throws -> any Error {
        if error is CancellationError { return error }
        if !isGone { try await Task.sleep(for: .seconds(1)) }
        return isGone ? CameraError.disconnected : error
    }

    /// ImageCaptureCore writes the file itself.
    fileprivate func download(_ file: ICCameraFile, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let writing = Writing()
        var transfer: Progress?, hasStarted = false
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: url.deletingLastPathComponent(), .saveAsFilename: url.lastPathComponent,
            .overwrite: false, .deleteAfterSuccessfulDownload: false, .sidecarFiles: false,
        ]
        do {
            _ = try await ask(silence: Self.silence, sign: {
                var status = stat()
                guard stat(url.path, &status) == 0 else { return 0 }
                progress(Int64(status.st_size))
                return Int(status.st_size)
            }) { answer in
                hasStarted = true
                transfer = file.requestDownload(options: options) { @Sendable name, error in
                    writing.end()
                    answer(name == nil || error != nil ? .failure(Self.explained(error)) : .success(Data()))
                }
            }
        } catch {
            // It may still be writing after a stop. The caller removes the file, so wait for the end.
            if let transfer, !writing.hasEnded, !isGone {
                transfer.cancel()
                device.cancelDownload()
            }
            for _ in 0..<50 where hasStarted && !writing.hasEnded { await Task { try? await Task.sleep(for: .milliseconds(100)) }.value }
            throw try await settled(error)
        }
    }

    /// `sign` is looked at every second. A new value shows that the camera is still busy with the request.
    private func ask(silence: @escaping @autoclosure @MainActor () -> Duration, sign: (@MainActor () -> Int)? = nil,
                     _ request: (@escaping @Sendable (Answer) -> Void) -> Void) async throws -> Data {
        try Task.checkCancellation()
        guard !isGone else { throw CameraError.disconnected }
        requests += 1
        let id = requests
        lastSign = .now
        let watch = Task { [weak self] in
            var last = sign?()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, pending?.id == id else { return }
                let now = sign?()
                if now != last { lastSign = .now }
                last = now
                if lastSign.duration(to: .now) > silence() { finish(id, .failure(CameraError.noAnswer)) }
            }
        }
        defer { watch.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = (id, continuation)
                request { [weak self] answer in onMain { self?.finish(id, answer) } }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
        }
    }

    private func finish(_ id: Int, _ answer: Answer) {
        guard let waiting = pending, waiting.id == id else { return }
        pending = nil
        waiting.continuation.resume(with: answer)
    }

    private nonisolated static func explained(_ error: (any Error)?) -> CameraError {
        .refused(error?.localizedDescription ?? "")
    }

    // MARK: What the camera says

    fileprivate func opened(_ error: (any Error)?) {
        lastSign = .now
        if let error { finish(requests, .failure(CameraError.unopened(error.localizedDescription))) } else { isOpen = true }
    }

    /// macOS may take the session away, as when another app needs the camera.
    fileprivate func closed() { if isOpen { gone() } }

    fileprivate func added(_ items: Int) {
        lastSign = .now
        count += items
        found?(count)
    }

    /// The whole list is there.
    fileprivate func ready() { if found != nil { finish(requests, .success(Data())) } }

    fileprivate func gone() {
        isGone = true
        finish(requests, .failure(CameraError.disconnected))
    }

    /// Folders opened up, with the partners a pair may hide.
    private static func files(in items: [ICCameraItem]) -> [ICCameraFile] {
        var files: [ICCameraFile] = [], met: Set<ObjectIdentifier> = []
        func look(_ item: ICCameraItem) {
            guard met.insert(ObjectIdentifier(item)).inserted else { return }
            if let folder = item as? ICCameraFolder { for inside in folder.contents ?? [] { look(inside) } }
            guard let file = item as? ICCameraFile else { return }
            files.append(file)
            for beside in (file.sidecarFiles ?? []) + [file.pairedRawImage].compactMap(\.self) { look(beside) }
        }
        for item in items { look(item) }
        return files
    }
}

struct PTPFile: CameraFile, @unchecked Sendable {
    let storage: String, folder: String, name: String, size: Int64, modified: Date?
    private let file: ICCameraFile
    private let connection: CameraConnection

    @MainActor init(_ file: ICCameraFile, connection: CameraConnection) {
        var parents: [String] = [], parent = file.parentFolder
        while let folder = parent {
            parents.insert(folder.name ?? "", at: 0)
            parent = folder.parentFolder
        }
        // DCIM itself says nothing about its photos.
        folder = parents.last.flatMap { $0.uppercased() == "DCIM" ? nil : $0 } ?? ""
        storage = parents.dropLast().joined(separator: "/")
        name = file.name ?? file.originalFilename ?? ""
        size = Int64(file.fileSize)
        modified = Self.date(of: [file.fileModificationDate, file.modificationDate, file.fileCreationDate, file.creationDate])
        self.file = file
        self.connection = connection
    }

    /// The first believable one. A Fujifilm X-T50 answers with a modification date billions of years
    /// ahead and keeps the capture time in the creation date.
    static func date(of answers: [Date?]) -> Date? {
        answers.compactMap(\.self).first { (315_532_800..<7_258_118_400).contains($0.timeIntervalSince1970) }
    }

    func read(at offset: Int64, count: Int) async throws -> Data {
        try await connection.read(file, at: offset, count: count)
    }

    func download(to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await connection.download(file, to: url, progress: progress)
    }
}

private final class Writing: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var hasEnded: Bool { lock.withLock { ended } }
    func end() { lock.withLock { ended = true } }
}

private final class CameraEars: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    private weak var connection: CameraConnection?
    init(_ connection: CameraConnection) { self.connection = connection }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        nonisolated(unsafe) let device = device
        onMain { [connection] in
            // Allowed only after the copying was stopped.
            guard let connection, !connection.isClosed else { return device.requestCloseSession() }
            connection.opened(error)
        }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { onMain { [connection] in connection?.closed() } }
    func didRemove(_ device: ICDevice) { onMain { [connection] in connection?.gone() } }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { onMain { [connection] in connection?.ready() } }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        let count = items.count { $0 is ICCameraFile }
        onMain { [connection] in connection?.added(count) }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}

    // Fetching these for every file takes most of the time on the cable.
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool { false }
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }
}
