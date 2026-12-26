import XCTest
@testable import Louppe

final class ConnectionSpeedTests: XCTestCase {
    private typealias Device = ConnectionSpeed.Device

    func testOnlyAUSB3DeviceOnAUSB2LinkIsSlow() {
        let cases: [(name: String, speed: Int64?, version: Int?, isSlow: Bool)] = [
            ("X-T50 on a USB 2 cable", 480_000_000, 0x0210, true),
            ("USB 3 version on a USB 2 link", 480_000_000, 0x0320, true),
            ("USB 2 device", 480_000_000, 0x0200, false),
            ("USB 2 device with power management", 480_000_000, 0x0201, false),
            ("USB 1 device", 12_000_000, 0x0110, false),
            ("5 Gbps", 5_000_000_000, 0x0320, false),
            ("T9 at 10 Gbps", 10_000_000_000, 0x0320, false),
            ("unknown version", 480_000_000, nil, false),
            ("unknown speed", nil, 0x0320, false),
            ("no speed yet", 0, 0x0320, false),
            ("nothing known", nil, nil, false),
        ]
        for example in cases {
            XCTAssertEqual(Device(linkSpeed: example.speed, usbVersion: example.version).isSlow, example.isSlow, example.name)
        }
    }

    func testLocationTellsIdenticalCamerasApart() {
        let slow = camera(at: 0x0010_0000, speed: 480_000_000, version: 0x0210)
        let fast = camera(at: 0x0220_0000, speed: 10_000_000_000, version: 0x0320)
        XCTAssertTrue(isSlow(at: 0x0010_0000, among: [fast, slow]))
        XCTAssertFalse(isSlow(at: 0x0220_0000, among: [slow, fast]))
        XCTAssertFalse(isSlow(at: 0, among: [slow, fast]), "either of them could be meant")
        XCTAssertTrue(isSlow(at: 0, among: [slow]))
    }

    func testLocationMayBeSignedOrUnsigned() {
        let slow = camera(at: 0x8010_0000, speed: 480_000_000, version: 0x0210)
        let fast = camera(at: 0x0220_0000, speed: 10_000_000_000, version: 0x0320)
        XCTAssertTrue(isSlow(at: Int(Int32(bitPattern: 0x8010_0000)), among: [fast, slow]))
    }

    func testAnUnknownCameraIsNotSlow() {
        XCTAssertFalse(isSlow(at: 1, among: []))
        var other = camera(at: 1, speed: 480_000_000, version: 0x0210)
        other.product = 1
        XCTAssertFalse(isSlow(at: 1, among: [other]))
        XCTAssertFalse(isSlow(at: 1, among: [Device()]))
    }

    private func camera(at location: Int, speed: Int64, version: Int) -> Device {
        Device(vendor: 0x04cb, product: 0x0306, location: location, linkSpeed: speed, usbVersion: version)
    }

    private func isSlow(at location: Int, among devices: [Device]) -> Bool {
        ConnectionSpeed.isSlow(vendor: 0x04cb, product: 0x0306, location: location, among: devices)
    }
}
