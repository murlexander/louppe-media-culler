import CryptoKit
@preconcurrency import ImageCaptureCore

/// A camera on a cable that speaks PTP, the camera protocol. It never appears as a drive.
struct ConnectedCamera: Identifiable {
    let id: UUID
    let name: String
    /// The same for this camera every time, and different for another one of its model.
    let key: String
    /// A better cable or port would make it faster.
    var isSlow = false
    let connect: @MainActor () -> any CameraSource
}

@MainActor protocol CameraFinding: AnyObject {
    func start(changed: @escaping @MainActor ([ConnectedCamera]) -> Void)
}

/// Looks for cameras once the start screen has shown.
@MainActor final class ConnectedCamerasStore: ObservableObject {
    @Published private(set) var cameras: [ConnectedCamera] = []
    private let finder: (any CameraFinding)?

    static let none = ConnectedCamerasStore(finder: nil)

    init(finder: (any CameraFinding)?) { self.finder = finder }

    /// Told of each camera that is plugged in from now on.
    var connected: ((ConnectedCamera) -> Void)?

    /// Goes on until Louppe quits, so an open camera is noticed when it comes back.
    func start() {
        finder?.start { [weak self] found in
            guard let self else { return }
            // A camera without a serial number has its final key only once its name is known.
            let known = Dictionary(uniqueKeysWithValues: cameras.map { ($0.id, $0.key) })
            cameras = found
            for camera in found where known[camera.id] != camera.key { connected?(camera) }
        }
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

    private func listed(_ device: ICCameraDevice, id: UUID) -> ConnectedCamera {
        let name = device.name.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.text("Camera")
        let facts = [device.usbVendorID.description, device.usbProductID.description,
                     device.serialNumberString.flatMap { $0.isEmpty ? nil : $0 } ?? name]
        let key = SHA256.hash(data: Data(facts.joined(separator: ":").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return ConnectedCamera(id: id, name: name, key: key) { [weak self] in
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
func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}
