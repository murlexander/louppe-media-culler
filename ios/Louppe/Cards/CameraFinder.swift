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

    func cameBack() {
        take(browser.contentsAuthorizationStatus)
        // Something unplugged while the app was away, of which iOS says nothing. It gets a moment to say so.
        let pauses = Foreground.shared.pauses
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard Foreground.shared.pauses == pauses else { return }
            for card in cards.values { (card.inner as? CameraCard)?.dropIfGone() }
        }
    }

    func knows(_ device: ICDevice) -> Bool { browser.devices?.contains { $0 === device } ?? false }

    func lost(_ device: ICDevice) {
        log.write("lost “\(device.name ?? "")”")
        guard let card = cards.removeValue(forKey: ObjectIdentifier(device)) else { return }
        (card.inner as? CameraCard)?.gone()
        center?.disconnect(card)
    }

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

extension CameraFinder: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in
            log.write("found “\(device.name ?? "")”, kind \(device.productKind ?? "?"), transport \(device.transportType ?? "?"), USB \(String(format: "%04X:%04X", device.usbVendorID, device.usbProductID)), capabilities \(device.capabilities.joined(separator: " "))")
            guard let camera = device as? ICCameraDevice, cards[ObjectIdentifier(device)] == nil else { return }
            let reader = ICCamera(camera, self), inner = CameraCard(name: camera.name ?? "Camera", isCamera: camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue, maker: Int(device.usbVendorID), reader)
            reader.tell(inner)
            let card = LoggedCard(inner)
            cards[ObjectIdentifier(device)] = card
            // `Drives` gives the same number for a card reader.
            center?.connect(card, needsAccess: true).drive = device.uuidString.map { Drive(id: $0.uppercased(), name: device.name ?? "") }
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { [self] in lost(device) }
    }

    nonisolated func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) { CardLog.shared.write("suspended in the background") }
    nonisolated func deviceBrowserDidResumeOperations(_ browser: ICDeviceBrowser) { CardLog.shared.write("resumed") }
}
