@preconcurrency import ImageCaptureCore
import UIKit

/// Finds cameras and card readers on the USB port.
@MainActor final class CameraFinder: NSObject, CardFinder {
    private let browser = ICDeviceBrowser()
    private weak var center: CardCenter?
    private var cards: [ObjectIdentifier: LoggedCard] = [:]
    private let log = CardLog.shared

    func start(center: CardCenter) {
        self.center = center
        // Without a delegate `start` is ignored, and the browser does not keep it.
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        log.write("start: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion), permission \(browser.contentsAuthorizationStatus.rawValue)")
        take(browser.contentsAuthorizationStatus)
    }

    private func take(_ status: ICAuthorizationStatus) {
        let access: CardCenter.Access = switch status {
        case .authorized: .allowed
        case .denied: .denied
        case .restricted: .restricted
        default: .unknown
        }
        center?.accessChanged(access)
        // Browsing before the permission is there finds nothing on some versions of iOS.
        if access == .allowed, !browser.isBrowsing { browser.start() }
    }

    func askForAccess() async {
        let answer: ICAuthorizationStatus? = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            // It answers on any thread, where a closure of the main actor would end the app.
            browser.requestContentsAuthorization { @Sendable in once.answer($0) }
            // The question stays on screen for as long as he likes, and the app is inactive meanwhile.
            Task {
                var quiet = 0
                while quiet < 10 {
                    try? await Task.sleep(for: .seconds(1))
                    quiet = UIApplication.shared.applicationState == .active ? quiet + 1 : 0
                }
                once.answer(nil)
            }
        }
        log.write("permission asked: \(answer?.rawValue ?? "no answer")")
        take(answer ?? browser.contentsAuthorizationStatus)
    }

    func cameBack() { take(browser.contentsAuthorizationStatus) }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<ICAuthorizationStatus?, Never>?
        init(_ continuation: CheckedContinuation<ICAuthorizationStatus?, Never>) { self.continuation = continuation }
        func answer(_ status: ICAuthorizationStatus?) {
            let waiting = lock.withLock { defer { continuation = nil }; return continuation }
            waiting?.resume(returning: status)
        }
    }
}

/// ImageCaptureCore promises the main thread for its delegates. Should it break that once, the app
/// goes on instead of ending.
private func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}

extension CameraFinder: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            log.write("found “\(device.name ?? "")”, kind \(device.productKind ?? "?"), transport \(device.transportType ?? "?"), capabilities \(device.capabilities.joined(separator: " "))")
            guard let camera = device as? ICCameraDevice, cards[ObjectIdentifier(device)] == nil else { return }
            let card = LoggedCard(CameraCard(camera))
            cards[ObjectIdentifier(device)] = card
            center?.connect(card, needsAccess: true)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            log.write("lost “\(device.name ?? "")”")
            guard let card = cards.removeValue(forKey: ObjectIdentifier(device)) else { return }
            (card.inner as? CameraCard)?.gone()
            center?.disconnect(card)
        }
    }

    nonisolated func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) { CardLog.shared.write("suspended in the background") }
    nonisolated func deviceBrowserDidResumeOperations(_ browser: ICDeviceBrowser) { CardLog.shared.write("resumed") }
}

/// A camera or a card reader as ImageCaptureCore gives it. Nothing here deletes, renames, sends or
/// ejects anything, and a download never asks for the original to be removed.
final class CameraCard: NSObject, Card, @unchecked Sendable {
    let name: String
    /// A camera on a cable speaks PTP. Everything else is a disk of some kind.
    let isCamera: Bool
    var isPresent: Bool { !lock.withLock { isGone } }
    let isFolder = false

    private let camera: ICCameraDevice
    private let log = CardLog.shared
    private let lock = NSLock()
    // Everything below is touched only under the lock.
    private var files: [String: ICCameraFile] = [:]
    /// Files met so far. One may show its folder only later, and must not count as a second file then.
    private var met: Set<ObjectIdentifier> = []
    private var listing: AsyncThrowingStream<[CardFile], any Error>.Continuation?
    private var isReady = false
    private var isGone = false
    /// The session was lost and could not be opened again.
    private var isLost = false
    /// Whether files have addresses here, once that is known.
    private var hasAddresses: Bool?
    private var addresses: [String: URL] = [:]

    @MainActor init(_ camera: ICCameraDevice) {
        self.camera = camera
        name = camera.name ?? "Camera"
        isCamera = camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue
        super.init()
        camera.delegate = self
    }

    /// Unplugged. Whatever still waits sees it.
    func gone() {
        lock.withLock { isGone = true }
        end(CardError.disconnected)
    }

    func close() {
        gone()
        nonisolated(unsafe) let camera = camera
        DispatchQueue.main.async {
            camera.delegate = nil
            // A session left open hides some cameras until they are plugged in again.
            if camera.hasOpenSession { camera.requestCloseSession() }
        }
    }

    @MainActor private func reopen() {
        if isPresent, !camera.hasOpenSession { camera.requestOpenSession() }
    }

    // MARK: Listing

    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [CardFile].self)
        let isReady = lock.withLock {
            listing = continuation
            (files, met, isLost) = ([:], [], false)
            return self.isReady
        }
        nonisolated(unsafe) let camera = camera
        DispatchQueue.main.async { [self] in
            if isReady { return finishList() }
            if camera.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) { camera.mediaPresentation = .originalAssets }
            if camera.hasOpenSession { return }
            camera.requestOpenSession()
            // It answers with `didOpenSessionWithError`, or not at all.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, !camera.hasOpenSession else { return }
                end(CardError.closed("It does not answer. Unplug it, unlock this \(UIDevice.current.model), and plug it in again."))
            }
        }
        return stream
    }

    private func end(_ error: (any Error)?) {
        let listing = lock.withLock { defer { self.listing = nil }; return self.listing }
        guard let listing else { return }
        listing.finish(throwing: error)
    }

    @MainActor private func finishList() {
        // Pairs may show only one of their files until now.
        take((camera.mediaFiles ?? []) + (camera.contents ?? []))
        lock.withLock { (isReady, isLost) = (true, false) }
        end(nil)
    }

    @MainActor private func take(_ items: [ICCameraItem]) {
        var found: [CardFile] = []
        func look(_ item: ICCameraItem) {
            if let folder = item as? ICCameraFolder { for inside in folder.contents ?? [] { look(inside) }; return }
            guard let file = item as? ICCameraFile, let name = file.name ?? file.originalFilename else { return }
            defer { for beside in (file.sidecarFiles ?? []) + [file.pairedRawImage].compactMap(\.self) where beside !== file { look(beside) } }
            if lock.withLock({ met.contains(ObjectIdentifier(file)) }) { return }
            var parts = [name], folder = file.parentFolder
            while let one = folder { parts.insert(one.name ?? "", at: 0); folder = one.parentFolder }
            let path = parts.filter { !$0.isEmpty }.joined(separator: "/")
            if let entry = CardFile(path: path, size: file.fileSize, modified: file.fileModificationDate ?? file.modificationDate ?? file.creationDate) {
                // Kept with the file, so that its identity cannot pass to another one.
                let isNew = lock.withLock { met.insert(ObjectIdentifier(file)); return files.updateValue(file, forKey: path) == nil }
                if isNew { found.append(entry) }
            }
        }
        for item in items { look(item) }
        guard !found.isEmpty else { return }
        _ = lock.withLock { listing }?.yield(found)
    }

    // MARK: Reading

    // ImageCaptureCore answers these requests on any thread, so no answer may belong to the main actor.

    private func item(_ file: CardFile) throws -> ICCameraFile {
        try lock.withLock {
            if isGone { throw CardError.disconnected }
            guard let item = files[file.path] else { throw CardError.unreadable(file.name) }
            return item
        }
    }

    /// Waits for the list to be complete, or for the news that it never will be. Stop ends it too.
    private func untilReady() async throws {
        while lock.withLock({ !isReady && !isGone && !isLost }) { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// A request made while the camera still lists its files may fail for that reason alone.
    private func patiently<T>(_ file: CardFile, _ work: () async throws -> T) async throws -> T {
        let wasReady = lock.withLock { isReady }
        do { return try await work() } catch {
            if error is CancellationError { throw error }
            // The session may have closed under the request, and is being opened again.
            if !wasReady || !lock.withLock({ isReady }) {
                try await untilReady()
                do { return try await work() } catch { throw plain(error, file) }
            }
            throw plain(error, file)
        }
    }

    /// ImageCaptureCore’s own numbers say little to anyone.
    private func plain(_ error: any Error, _ file: CardFile) -> any Error {
        if error is CardError || error is CancellationError { return error }
        if lock.withLock({ isGone }) { return CardError.disconnected }
        log.write("ImageCaptureCore: \(CardLog.describe(error))")
        let code = (error as NSError).code
        // Driver gone, session closed, ejected; communication lost, no device, device not open; no session.
        if [-21350, -21349, -21348, -9900, -9901, -9902, -9958].contains(code) { return CardError.disconnected }
        return CardError.unreadable(file.name)
    }

    /// Card readers give out an address for each file, and reading there is many times faster.
    /// Whether this one does is found out with the first file.
    func address(of file: CardFile) async throws -> URL? {
        let item = try item(file)
        if lock.withLock({ hasAddresses }) == false { return nil }
        if let known = lock.withLock({ addresses[file.path] }) { return known }
        do {
            let url: URL = try await withCheckedThrowingContinuation { continuation in
                let once = Answer<URL>(continuation)
                item.requestSecurityScopedURL { @Sendable url, error in
                    if let url { once.succeed(url) } else { once.fail(error ?? CardError.unreadable(file.name)) }
                }
                once.expire(after: 5)
            }
            let isFirst = lock.withLock { defer { hasAddresses = true; addresses[file.path] = url }; return hasAddresses == nil }
            if isFirst { log.write("files have addresses") }
            return url
        } catch {
            let isFirst = lock.withLock { hasAddresses == nil }
            if isFirst, lock.withLock({ isReady }) { lock.withLock { hasAddresses = false } }
            if isFirst { log.write("no address for a file: \(CardLog.describe(error))") }
            if lock.withLock({ hasAddresses }) == true { throw plain(error, file) }
            return nil
        }
    }

    /// Opens the file at its address for as long as the work takes. Nil when there is no address.
    private func opened<T>(_ file: CardFile, _ work: (Int32) async throws -> T) async throws -> T? {
        guard let url = try await address(of: file) else { return nil }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let handle = Darwin.open(url.path, O_RDONLY)
        guard handle >= 0 else {
            log.write("open failed with errno \(errno), scope \(isScoped)")
            throw CardError.unreadable(file.name)
        }
        defer { Darwin.close(handle) }
        return try await work(handle)
    }

    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        try await patiently(file) {
            if let data = try await opened(file, { handle in
                var data = Data(count: count)
                let got = data.withUnsafeMutableBytes { pread(handle, $0.baseAddress!, count, offset) }
                guard got == count else { throw got < 0 ? CardError.unreadable(file.name) : CardError.incomplete(file.name) }
                return data
            }) { return data }
            let item = try item(file)
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                let once = Answer<Data>(continuation)
                item.requestReadData(atOffset: off_t(offset), length: off_t(count)) { @Sendable data, error in
                    if let error { once.fail(error) } else { once.succeed(data ?? Data()) }
                }
                once.expire(after: 30)
            }
            // Too large a read is answered with nothing, and without an error.
            guard data.count == count else { throw CardError.incomplete(file.name) }
            return data
        }
    }

    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if try await opened(file, { handle in
            try await FileCopy.run(to: place, next: { buffer in
                let got = Darwin.read(handle, buffer.baseAddress, buffer.count)
                if got < 0 { throw lock.withLock { isGone } ? CardError.disconnected : CardError.unreadable(file.name) }
                return got
            }, progress: progress)
            return true
        }) != nil { return }
        try await patiently(file) { try await download(file, to: place, progress: progress) }
    }

    private func download(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let item = try item(file), folder = place.deletingLastPathComponent(), running = Running()
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: folder, .saveAsFilename: place.lastPathComponent, .overwrite: true,
            .deleteAfterSuccessfulDownload: false, .sidecarFiles: false,
        ]
        let watch = Task {
            // Seconds that count only while the app runs: in the background the camera is silent by design.
            var last = -1.0, still = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let part = running.progress?.fractionCompleted ?? 0
                progress(Int64(part * Double(file.size)))
                still = part == last ? still + 1 : 0
                last = part
                if still > 120 { running.stall(); return }
            }
        }
        defer { watch.cancel() }
        let saved: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = Answer<String>(continuation)
                running.stalled = { once.fail(CardError.incomplete(file.name)) }
                running.progress = item.requestDownload(options: options) { @Sendable name, error in
                    if let error { once.fail(error) } else { once.succeed(name ?? "") }
                }
            }
        } onCancel: { running.progress?.cancel() }
        try Task.checkCancellation()
        // The answer is a name on some versions of iOS and a whole path on others.
        let found = folder.appending(path: (saved as NSString).lastPathComponent)
        if found.lastPathComponent != place.lastPathComponent, FileManager.default.fileExists(atPath: found.path) { try FileManager.default.moveItem(at: found, to: place) }
        guard FileManager.default.fileExists(atPath: place.path) else {
            log.write("download answered “\((saved as NSString).lastPathComponent)” and left no file")
            throw CardError.unreadable(file.name)
        }
        progress(file.size)
    }

    func thumbnail(of file: CardFile, side: Int) async throws -> Data? {
        try await patiently(file) {
            let item = try item(file)
            return try await withCheckedThrowingContinuation { continuation in
                let once = Answer<Data?>(continuation)
                // The small picture the camera keeps. A larger one would be made from the whole file.
                item.requestThumbnailData(options: nil) { @Sendable data, error in
                    if let data { once.succeed(data) } else { once.fail(error ?? CardError.unreadable(file.name)) }
                }
                once.expire(after: 30)
            }
        }
    }

    /// Resumes exactly once, whichever comes first: the answer, or the end of patience.
    private final class Answer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = continuation }
        private func take() -> CheckedContinuation<T, any Error>? { lock.withLock { defer { continuation = nil }; return continuation } }
        func succeed(_ value: T) { take()?.resume(returning: value) }
        func fail(_ error: any Error) { take()?.resume(throwing: error) }
        func expire(after seconds: Double) {
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.fail(CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "no answer in \(Int(seconds)) seconds"])) }
        }
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Progress?
        var stalled: @Sendable () -> Void = {}
        var progress: Progress? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
        func stall() { progress?.cancel(); stalled() }
    }
}

extension CameraCard: ICCameraDeviceDelegate {
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        guard let error else { return log.write("session open") }
        log.write("session failed: \(CardLog.describe(error))")
        lock.withLock { isLost = true }
        let why = switch (error as NSError).code {
        case -9943: "It is locked. Unlock it, tap Trust if it asks, and try again."
        case -21343: "iOS does not let Louppe Pocket open it."
        default: "It can’t be opened. Unplug it and plug it in again."
        }
        end(CardError.closed(why))
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        log.write("session closed" + (error.map { ": " + CardLog.describe($0) } ?? ""))
        let (isListing, isOver) = lock.withLock { isReady = false; return (listing != nil, isGone) }
        if isOver { return }
        if isListing { return end(CardError.closed("It closed the connection. Unplug it and plug it in again.")) }
        // It is still plugged in. Requests underway wait until it is ready again.
        Task { @MainActor in
            await Foreground.shared.wait()
            log.write("opening the session again")
            reopen()
        }
    }

    func didRemove(_ device: ICDevice) { gone() }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        nonisolated(unsafe) let items = items
        onMain { [self] in take(items) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        log.write("ready, \(device.mediaFiles?.count ?? 0) media files, \(device.contents?.count ?? 0) storages, locked \(device.isLocked), permission \(ICDeviceBrowser().contentsAuthorizationStatus.rawValue)")
        onMain { [self] in finishList() }
    }

    func device(_ device: ICDevice, didEncounterError error: (any Error)?) { if let error { log.write("device error: \(CardLog.describe(error))") } }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        log.write("locked")
        end(CardError.closed("It is locked. Unlock it, tap Trust if it asks, and try again."))
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { log.write("unlocked") }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}

    /// Only what is asked for. Fetching for every file by itself takes most of the time on the cable.
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool { false }
}
