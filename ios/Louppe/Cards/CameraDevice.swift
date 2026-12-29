@preconcurrency import ImageCaptureCore
import ObjectiveC

/// What a camera or card reader does for CameraCard. ImageCaptureCore does it in the app, and a
/// script does it in the tests.
protocol CameraDevice: AnyObject {
    @MainActor var hasSession: Bool { get }
    /// Answers with `opened`, or never.
    @MainActor func openSession()
    /// Closes the session and answers with `closed`, or never.
    @MainActor func endSession()
    /// Nothing is heard of the device afterwards.
    @MainActor func close()
    /// Every file listed so far.
    @MainActor var items: [any CameraItem] { get }
    /// Whether iOS still knows it.
    @MainActor var isPluggedIn: Bool { get }
    /// It is gone, and iOS did not say so.
    @MainActor func vanished()
}

/// One file as the device lists it. Every answer comes on any thread, or never.
protocol CameraItem: AnyObject {
    /// Folders and name.
    var place: String { get }
    var length: Int64 { get }
    var changed: Date? { get }
    func read(at offset: Int64, count: Int, then: @escaping @Sendable (Data?, (any Error)?) -> Void)
    /// The small picture the camera keeps.
    func fetchThumbnail(then: @escaping @Sendable (Data?, (any Error)?) -> Void)
    func fetchAddress(then: @escaping @Sendable (URL?, (any Error)?) -> Void)
    /// Copies the file into a folder and answers with its name there.
    func save(to place: URL, then: @escaping @Sendable (String?, (any Error)?) -> Void) -> Progress?
}

/// A device of ImageCaptureCore. Nothing here deletes, renames, sends or ejects anything, and a
/// download never asks for the original to be removed.
final class ICCamera: CameraDevice {
    private let camera: ICCameraDevice
    private weak var finder: CameraFinder?
    private nonisolated(unsafe) static let key = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

    init(_ camera: ICCameraDevice, _ finder: CameraFinder? = nil) { (self.camera, self.finder) = (camera, finder) }

    var isPluggedIn: Bool { finder?.knows(camera) ?? true }
    func vanished() { finder?.lost(camera) }

    /// The device does not keep its delegate and still talks to it for a moment after it was
    /// unplugged. So the delegate is an object of its own that lives exactly as long as the device.
    @MainActor func tell(_ card: CameraCard) {
        let ears = CameraEars(card)
        objc_setAssociatedObject(camera, Self.key, ears, .OBJC_ASSOCIATION_RETAIN)
        camera.delegate = ears
    }

    var hasSession: Bool { camera.hasOpenSession }

    func openSession() {
        if camera.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) { camera.mediaPresentation = .originalAssets }
        #if DEBUG
        // `POCKET_CAMERA_ORDER` asks for the list by date, to try on a real camera. In macOS 27.3 1 is the
        // newest first and -1, the default, the oldest. Apple says nothing of it, and iOS was not tried.
        // Another order of the list also changes which of two copies gets the plain name, and marks are
        // kept by name.
        if let order = ProcessInfo.processInfo.environment["POCKET_CAMERA_ORDER"].flatMap({ Int($0) }) {
            CardLog.shared.write("asking for the list in order \(order)")
            nonisolated(unsafe) let camera = camera
            // It answers on any thread, and does not tell the delegate.
            return camera.requestOpenSession(options: [.enumerationChronologicalOrder: order]) { @Sendable error in
                onMain { camera.delegate?.device(camera, didOpenSessionWithError: error) }
            }
        }
        #endif
        camera.requestOpenSession()
    }

    func endSession() { camera.requestCloseSession() }

    func close() {
        camera.delegate = nil
        // A session left open hides some cameras until they are plugged in again.
        if camera.hasOpenSession { camera.requestCloseSession() }
    }

    var items: [any CameraItem] { Self.files((camera.mediaFiles ?? []) + (camera.contents ?? [])) }

    /// Folders opened up, and with the partners that a pair may hide.
    static func files(_ items: [ICCameraItem]) -> [any CameraItem] {
        var files: [any CameraItem] = [], met: Set<ObjectIdentifier> = []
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

extension ICCameraFile: CameraItem {
    var place: String {
        var parts = [name ?? originalFilename ?? ""], folder = parentFolder
        while let one = folder { parts.insert(one.name ?? "", at: 0); folder = one.parentFolder }
        return parts.filter { !$0.isEmpty }.joined(separator: "/")
    }

    var length: Int64 { Int64(fileSize) }
    var changed: Date? { fileModificationDate ?? modificationDate ?? creationDate }

    func read(at offset: Int64, count: Int, then: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        requestReadData(atOffset: off_t(offset), length: off_t(count)) { @Sendable data, error in then(data, error) }
    }

    func fetchThumbnail(then: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        // A larger one would be made from the whole file.
        requestThumbnailData(options: nil) { @Sendable data, error in then(data, error) }
    }

    func fetchAddress(then: @escaping @Sendable (URL?, (any Error)?) -> Void) {
        requestSecurityScopedURL { @Sendable url, error in then(url, error) }
    }

    func save(to place: URL, then: @escaping @Sendable (String?, (any Error)?) -> Void) -> Progress? {
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: place.deletingLastPathComponent(), .saveAsFilename: place.lastPathComponent, .overwrite: true,
            .deleteAfterSuccessfulDownload: false, .sidecarFiles: false,
        ]
        return requestDownload(options: options) { @Sendable name, error in then(name, error) }
    }
}

/// Passes on what ImageCaptureCore says of one device. It promises the main thread for this. Should
/// it break that once, the app goes on instead of ending.
func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}

final class CameraEars: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    private weak var card: CameraCard?
    init(_ card: CameraCard) { self.card = card }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) { onMain { [card] in card?.opened(error) } }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { onMain { [card] in card?.closed(error) } }
    func didRemove(_ device: ICDevice) { card?.gone() }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        nonisolated(unsafe) let items = items
        onMain { [card] in card?.added(ICCamera.files(items)) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        CardLog.shared.write("ready, \(device.mediaFiles?.count ?? 0) media files, \(device.contents?.count ?? 0) storages, locked \(device.isLocked), permission \(ICDeviceBrowser().contentsAuthorizationStatus.rawValue)")
        onMain { [card] in card?.ready() }
    }

    func device(_ device: ICDevice, didEncounterError error: (any Error)?) { if let error { CardLog.shared.write("device error: \(CardLog.describe(error))") } }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) { onMain { [card] in card?.locked() } }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { onMain { [card] in card?.unlocked() } }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}

    /// Only what the app asked for. Fetching for every file by itself takes most of the time on the
    /// cable, and a No here also refuses the app’s own request, with error -20098.
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool { card?.wantsThumbnail(item) ?? false }
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }
}
