import Foundation
import IOKit

/// Tells whether a better cable or port would make a USB camera or drive faster. It only reads what
/// macOS already knows about the device (the IORegistry), and anything unknown counts as fast enough.
/// The lookups can wait on a drive, so call them off the main thread.
enum ConnectionSpeed {
    static var warning: String {
        L10n.text("This connection is slow, but the device supports a faster one. With a USB 3 or USB-C 10 Gbps cable, or another port, photos load faster.")
    }

    /// What a USB device says about itself.
    struct Device: Equatable, Sendable {
        var vendor: Int?
        var product: Int?
        var location: Int?
        /// Bits a second between the device and the port or hub it is plugged into.
        var linkSpeed: Int64?
        /// `bcdUSB`: 0x0200 is a USB 2 device. A USB 3 device says 0x0300 or more, and 0x0210 while
        /// its link has fallen back to USB 2.
        var usbVersion: Int?

        /// A USB 3 device on a USB 2 link.
        var isSlow: Bool { linkSpeed == 480_000_000 && (usbVersion ?? 0) >= 0x0210 }
    }

    /// The location tells identical cameras apart. Without a match, all of them must be slow.
    static func isSlow(vendor: Int, product: Int, location: Int, among devices: [Device]) -> Bool {
        let same = devices.filter { $0.vendor == vendor && $0.product == product }
        // The same 32 bits may arrive signed or unsigned.
        let here = same.filter { $0.location.map(UInt32.init(truncatingIfNeeded:)) == UInt32(truncatingIfNeeded: location) }
        let candidates = here.isEmpty ? same : here
        return !candidates.isEmpty && candidates.allSatisfy(\.isSlow)
    }

    /// The USB camera with these numbers.
    static func isSlow(vendor: Int, product: Int, location: Int) -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(usbDevice), &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        var devices: [Device] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            devices.append(device(entry))
            IOObjectRelease(entry)
        }
        return isSlow(vendor: vendor, product: product, location: location, among: devices)
    }

    /// The drive that holds this folder or volume. Only the drive's own USB device counts, not a hub
    /// above it. A drive without one (Thunderbolt, SD slot, network) is never slow.
    static func isSlow(volumeAt url: URL) -> Bool {
        var status = statfs()
        guard statfs(url.path, &status) == 0 else { return false }
        let source = withUnsafeBytes(of: status.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard source.hasPrefix("/dev/"), let media = IOBSDNameMatching(kIOMainPortDefault, 0, String(source.dropFirst(5))) else { return false }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, media)
        while case let current = entry, current != 0 {
            defer { IOObjectRelease(current) }
            if IOObjectConformsTo(current, usbDevice) != 0 { return device(current).isSlow }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
            entry = parent
        }
        return false
    }

    private static let usbDevice = "IOUSBHostDevice"

    private static func device(_ entry: io_registry_entry_t) -> Device {
        func number(_ key: String) -> NSNumber? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        }
        return Device(vendor: number("idVendor")?.intValue, product: number("idProduct")?.intValue,
                      location: number("locationID")?.intValue, linkSpeed: number("UsbLinkSpeed")?.int64Value,
                      usbVersion: number("bcdUSB")?.intValue)
    }
}
