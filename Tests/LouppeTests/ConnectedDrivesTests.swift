import AppKit
import DiskArbitration
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ConnectedDrivesTests: XCTestCase {
    func testOnlyKnownPhysicalExternalOrRemovableMediaAreSuggested() {
        XCTAssertTrue(eligible(internal: false, removable: false, transport: "USB"))
        XCTAssertTrue(eligible(internal: true, removable: true, transport: "Secure Digital"))
        XCTAssertTrue(eligible(internal: false, removable: false, transport: "PCI-Express"))
        XCTAssertFalse(eligible(internal: true, removable: false, transport: "Apple Fabric"))
        XCTAssertFalse(eligible(internal: false, removable: true, transport: "Disk Image"))
        XCTAssertFalse(eligible(internal: false, removable: false, transport: "USB", model: "Disk Image"))
        XCTAssertFalse(eligible(local: false, internal: false, removable: true, transport: "USB"))
        XCTAssertFalse(eligible(local: nil, internal: false, removable: true, transport: "USB"))
        XCTAssertFalse(eligible(internal: nil, removable: nil, transport: "USB"))
        XCTAssertFalse(eligible(internal: false, removable: true, transport: nil))
    }

    func testDiskArbitrationIdentityRejectsMissingInvalidOrUnmountedMetadata() throws {
        let mount = URL(fileURLWithPath: "/Volumes/Camera Card")
        let uuid = try XCTUnwrap(CFUUIDCreate(kCFAllocatorDefault))
        var description: [String: Any] = [kDADiskDescriptionVolumePathKey as String: mount]
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "disk4s1", enumeratedURL: mount
        ))
        description[kDADiskDescriptionVolumeUUIDKey as String] = "not a DA UUID"
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "disk4s1", enumeratedURL: mount
        ))
        description[kDADiskDescriptionVolumeUUIDKey as String] = uuid
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "", enumeratedURL: mount
        ))
        description[kDADiskDescriptionVolumePathKey as String] = nil
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "disk4s1", enumeratedURL: mount
        ))
        description[kDADiskDescriptionVolumePathKey as String] = URL(fileURLWithPath: "/Volumes/Replacement")
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "disk4s1", enumeratedURL: mount
        ))
        description[kDADiskDescriptionVolumePathKey as String] = URL(string: "https://example.invalid/card")!
        XCTAssertNil(ConnectedDrive.ID.diskArbitrationIdentity(
            description: description, bsdName: "disk4s1", enumeratedURL: mount
        ))
    }

    func testUnmountImmediatelyRemovesRowAndLateSnapshotCannotRestoreIt() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let card = drive()
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [card])
        try await eventually { model.drives == [card] }
        model.refresh()
        try await waitForRequest(reader, 1)
        model.mountedVolumesChanged(unmountedURL: card.url)
        XCTAssertTrue(model.drives.isEmpty)
        await reader.complete(1, with: [card])
        try await respond(reader, request: 2, with: [])
        try await eventually { model.drives.isEmpty }
        let unavailable = await model.directoryForOpening(card)
        XCTAssertNil(unavailable)
    }

    func testReplacementAtSameMountPathDoesNotOpenOldCard() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let oldCard = drive(uuid: "old-card")
        let replacement = drive(uuid: "new-card")
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [oldCard])
        try await eventually { model.drives == [oldCard] }
        let open = Task { await model.directoryForOpening(oldCard) }
        try await respond(reader, request: 1, with: [replacement])
        let directory = await open.value
        XCTAssertNil(directory)
        XCTAssertEqual(model.drives, [replacement])
        XCTAssertNotNil(model.statusMessage)
    }

    func testReplacementMediaWithSameVolumeUUIDBSDNameAndPathRejectsStaleClick() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let oldCard = drive(uuid: "cloned-volume", mediaUUID: "old-media")
        let replacement = drive(uuid: "cloned-volume", mediaUUID: "new-media")
        XCTAssertEqual(oldCard.id.bsdName, replacement.id.bsdName)
        XCTAssertEqual(oldCard.url, replacement.url)
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [oldCard])
        try await eventually { model.drives == [oldCard] }
        let open = Task { await model.directoryForOpening(oldCard) }
        try await respond(reader, request: 1, with: [replacement])
        let directory = await open.value
        XCTAssertNil(directory)
        XCTAssertEqual(model.drives, [replacement])
        XCTAssertNotNil(model.statusMessage)
    }

    func testLateRefreshCannotReplaceNewerValidatedSnapshot() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let old = drive(available: 100)
        let fresh = drive(available: 50)
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [old])
        try await eventually { model.drives == [old] }
        model.refresh()
        try await waitForRequest(reader, 1)
        let open = Task { await model.directoryForOpening(old) }
        try await respond(reader, request: 2, with: [fresh])
        let directory = await open.value
        XCTAssertEqual(directory, old.url)
        XCTAssertEqual(model.drives, [fresh])
        await reader.complete(1, with: [old])
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(model.drives, [fresh])
    }

    func testMountChangeDuringClickInvalidatesOpening() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let card = drive()
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [card])
        try await eventually { model.drives == [card] }
        let open = Task { await model.directoryForOpening(card) }
        try await waitForRequest(reader, 1)
        model.mountedVolumesChanged(unmountedURL: card.url)
        await reader.complete(1, with: [card])
        let directory = await open.value
        XCTAssertNil(directory)
        XCTAssertTrue(model.drives.isEmpty)
        try await respond(reader, request: 2, with: [])
    }

    private func press(_ row: NSObject) throws {
        if let element = row as? any NSAccessibilityProtocol {
            XCTAssertTrue(element.accessibilityPerformPress())
        } else {
            let press = NSSelectorFromString("accessibilityPerformPress")
            XCTAssertTrue(row.responds(to: press))
            row.perform(press)
        }
    }

    private func eligible(
        local: Bool? = true, internal isInternal: Bool?, removable: Bool?,
        transport: String?, model: String? = nil
    ) -> Bool {
        ConnectedDriveEligibility(
            isLocal: local, isInternal: isInternal, isRemovable: removable,
            deviceProtocol: transport, deviceModel: model
        ).isEligible
    }

    private func drive(
        uuid: String = "camera-card", mediaUUID: String? = "camera-media",
        name: String = "Camera Card", available: Int64? = 32_000_000_000, total: Int64? = 128_000_000_000,
        mount: String = "/Volumes/Camera Card", bsd: String = "disk4s1",
        isSlow: Bool = false
    ) -> ConnectedDrive {
        ConnectedDrive(
            id: .init(volumeUUID: uuid, mediaUUID: mediaUUID,
                      bsdName: bsd, mountURL: URL(fileURLWithPath: mount)),
            name: name, availableBytes: available, totalBytes: total, isRemovable: true,
            isSlow: isSlow
        )
    }

    private func respond(
        _ reader: ControlledDriveReader, request: Int, with drives: [ConnectedDrive]
    ) async throws {
        try await waitForRequest(reader, request)
        await reader.complete(request, with: drives)
    }

    private func waitForRequest(_ reader: ControlledDriveReader, _ request: Int) async throws {
        let deadline = Date().addingTimeInterval(3)
        while await !reader.hasRequest(request) {
            guard Date() < deadline else { throw TestFailure.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            guard Date() < deadline else { throw TestFailure.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum TestFailure: Error { case timeout }
}

private actor ControlledDriveReader {
    private var nextRequest = 0
    private var continuations: [Int: CheckedContinuation<[ConnectedDrive], Never>] = [:]

    func read() async -> [ConnectedDrive] {
        let request = nextRequest
        nextRequest += 1
        return await withCheckedContinuation { continuations[request] = $0 }
    }

    func hasRequest(_ request: Int) -> Bool { continuations[request] != nil }

    func complete(_ request: Int, with drives: [ConnectedDrive]) {
        continuations.removeValue(forKey: request)?.resume(returning: drives)
    }
}
