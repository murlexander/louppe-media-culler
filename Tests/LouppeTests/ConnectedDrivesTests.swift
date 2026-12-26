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

    func testDiskArbitrationIdentityUsesMountedVolumeAndMediaUUIDs() throws {
        let mount = URL(fileURLWithPath: "/Volumes/Camera Card")
        let volume = try XCTUnwrap(CFUUIDCreate(kCFAllocatorDefault))
        let media = try XCTUnwrap(CFUUIDCreate(kCFAllocatorDefault))
        let identity = try XCTUnwrap(ConnectedDrive.ID.diskArbitrationIdentity(
            description: [
                kDADiskDescriptionVolumePathKey as String: mount,
                kDADiskDescriptionVolumeUUIDKey as String: volume,
                kDADiskDescriptionMediaUUIDKey as String: media,
            ], bsdName: "disk4s1", enumeratedURL: mount
        ))
        XCTAssertEqual(identity.volumeUUID, CFUUIDCreateString(kCFAllocatorDefault, volume) as String?)
        XCTAssertEqual(identity.mediaUUID, CFUUIDCreateString(kCFAllocatorDefault, media) as String?)
        XCTAssertEqual(identity.bsdName, "disk4s1")
        XCTAssertEqual(identity.mountURL, mount)
    }

    func testDiskArbitrationIdentityAcceptsOneKnownUUIDAndWholeMediaFallback() throws {
        let mount = URL(fileURLWithPath: "/Volumes/Camera Card")
        let uuid = try XCTUnwrap(CFUUIDCreate(kCFAllocatorDefault))
        let mounted = [kDADiskDescriptionVolumePathKey as String: mount] as [String: Any]
        let volumeOnly = ConnectedDrive.ID.diskArbitrationIdentity(
            description: mounted.merging([kDADiskDescriptionVolumeUUIDKey as String: uuid]) { _, new in new },
            bsdName: "disk4s1", enumeratedURL: mount
        )
        XCTAssertNotNil(volumeOnly)
        XCTAssertNil(volumeOnly?.mediaUUID)
        let mediaOnly = ConnectedDrive.ID.diskArbitrationIdentity(
            description: mounted,
            wholeDescription: [kDADiskDescriptionMediaUUIDKey as String: uuid],
            bsdName: "disk4s1", enumeratedURL: mount
        )
        XCTAssertNotNil(mediaOnly)
        XCTAssertNil(mediaOnly?.volumeUUID)
        XCTAssertEqual(mediaOnly?.mediaUUID, CFUUIDCreateString(kCFAllocatorDefault, uuid) as String?)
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

    func testCapacityKeepsMissingInvalidAndZeroValuesDistinct() {
        XCTAssertEqual(drive(available: nil, total: nil).capacityDescription, "Capacity unavailable")
        XCTAssertTrue(drive(available: nil).capacityDescription.contains("Available space unknown"))
        XCTAssertTrue(drive(available: 0).capacityDescription.contains("available of"))
        XCTAssertFalse(drive(available: 0).capacityDescription.contains("unknown"))
        XCTAssertTrue(drive(available: -1).capacityDescription.contains("Available space unknown"))
        XCTAssertTrue(drive(available: 20, total: 10).capacityDescription.contains("Available space unknown"))
        XCTAssertTrue(drive(available: 10, total: nil).capacityDescription.contains("Capacity unknown"))
        XCTAssertEqual(drive(available: nil, total: 0).capacityDescription, "Capacity unavailable")
        XCTAssertTrue(drive(available: 32_000_000_000, total: 128_000_000_000)
            .capacityDescription.contains("32 GB available of 128 GB"))
    }

    func testFullSnapshotKeepsEveryDistinctDriveBeyondFiveAndOpensLastDrive() async throws {
        let allDrives = (0..<12).map { index in
            ConnectedDrive(
                id: .init(
                    volumeUUID: "fixture-volume-\(index)",
                    mediaUUID: "fixture-media-\(index)",
                    bsdName: "disk\(20 + index)s1",
                    mountURL: URL(fileURLWithPath: "/Volumes/Card-\(index)")
                ),
                // Separate volumes may share their user-visible label.
                name: index.isMultiple(of: 2) ? "Camera Card" : "Travel SSD",
                availableBytes: index.isMultiple(of: 3) ? nil : 32_000_000_000,
                totalBytes: 128_000_000_000,
                isRemovable: index.isMultiple(of: 2)
            )
        }
        let model = ConnectedDrivesStore { allDrives }
        model.start()
        defer { model.stop() }
        try await eventually { model.drives.count == allDrives.count }
        XCTAssertEqual(Set(model.drives.map(\.id)), Set(allDrives.map(\.id)))
        XCTAssertEqual(model.drives.filter { $0.name == "Camera Card" }.count, 6)
        let lastDrive = try XCTUnwrap(allDrives.last)
        let directory = await model.directoryForOpening(lastDrive)
        XCTAssertEqual(directory, lastDrive.url)
        XCTAssertEqual(model.drives.count, 12, "activation revalidation must preserve the full list")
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

    func testStopAndRestartDiscardsSuspendedRefreshAndLoadsAgain() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let oldCard = drive(uuid: "old")
        let newCard = drive(uuid: "new")
        model.start()
        defer { model.stop() }
        try await waitForRequest(reader, 0)
        model.stop()
        model.start()
        await reader.complete(0, with: [oldCard])
        try await waitForRequest(reader, 1)
        XCTAssertTrue(model.drives.isEmpty)
        await reader.complete(1, with: [newCard])
        try await eventually { model.drives == [newCard] }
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

    func testStopAndRestartDoesNotLetOldClickClearNewClick() async throws {
        let reader = ControlledDriveReader()
        let model = ConnectedDrivesStore { await reader.read() }
        let card = drive()
        model.start()
        defer { model.stop() }
        try await respond(reader, request: 0, with: [card])
        try await eventually { model.drives == [card] }
        let oldOpen = Task { await model.directoryForOpening(card) }
        try await waitForRequest(reader, 1)
        model.stop()
        XCTAssertNil(model.openingDriveID)
        model.start()
        try await respond(reader, request: 2, with: [card])
        try await eventually { model.drives == [card] }
        let newOpen = Task { await model.directoryForOpening(card) }
        try await waitForRequest(reader, 3)
        await reader.complete(1, with: [card])
        let oldResult = await oldOpen.value
        XCTAssertNil(oldResult)
        XCTAssertEqual(model.openingDriveID, card.id)
        await reader.complete(3, with: [card])
        let newResult = await newOpen.value
        XCTAssertEqual(newResult, card.url)
        XCTAssertNil(model.openingDriveID)
    }

    /// The rows as VoiceOver reads them, in an offscreen window that is never
    /// ordered in. Each row is one button with its own capacity, and pressing
    /// it chooses that drive's folder.
    func testHostedDriveRowsExposeCapacityAndNativeChooseAction() async throws {
        _ = NSApplication.shared
        let card = drive()
        let ssd = drive(uuid: "ssd", mediaUUID: "ssd-media", name: "Travel SSD", available: nil, total: nil,
                        mount: "/Volumes/Travel SSD", bsd: "disk5s1")
        XCTAssertNotEqual(card.url, ssd.url)
        XCTAssertEqual(ssd.capacityDescription, L10n.text("Capacity unavailable"))
        let model = ConnectedDrivesStore { [card, ssd] }
        model.start()
        defer { model.stop() }
        try await eventually { model.drives.count == 2 }
        var chosen: URL?
        var copied: [String] = []
        let cameras = ConnectedCamerasStore(finder: FakeCameraFinder(["X-T50"]))
        cameras.start()
        let content = ConnectedDrivesView(drives: model, cameras: cameras, chooseFolder: { chosen = $0 }, copyPhotos: { copied.append($0.name) })
            .padding(24)
            .frame(width: 420, height: 220)
            .background(Color.appBackground)
            .accessibilityElement(children: .contain)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 420, height: 220),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()

        var rows: [String: NSObject] = [:]
        try await eventually {
            host.layoutSubtreeIfNeeded()
            rows = [:]
            for drive in [card, ssd] {
                let matches = self.accessibilityElements(in: host,
                                                         label: L10n.text("Choose a media folder on \(drive.name)"))
                guard matches.count == 1 else { return false }
                rows[drive.name] = matches[0]
            }
            return true
        }
        for drive in [card, ssd] {
            let row = try XCTUnwrap(rows[drive.name], drive.name)
            XCTAssertEqual(accessibilityValue(row, "accessibilityRole") as? String,
                           NSAccessibility.Role.button.rawValue, drive.name)
            XCTAssertEqual(accessibilityValue(row, "accessibilityValue") as? String, drive.capacityDescription, drive.name)
            if let element = row as? any NSAccessibilityProtocol {
                XCTAssertTrue(element.isAccessibilityEnabled(), drive.name)
            }
        }
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(NSApp.isActive)

        try press(XCTUnwrap(rows[card.name]))
        try await eventually { chosen != nil && model.openingDriveID == nil }
        XCTAssertEqual(chosen, card.url)
        XCTAssertNotEqual(chosen, ssd.url)

        chosen = nil
        try await eventually {
            host.layoutSubtreeIfNeeded()
            return self.accessibilityElements(in: host, label: L10n.text("Choose a media folder on \(ssd.name)")).count == 1
        }
        try press(XCTUnwrap(accessibilityElements(in: host, label: L10n.text("Choose a media folder on \(ssd.name)")).first))
        try await eventually { chosen != nil && model.openingDriveID == nil }
        XCTAssertEqual(chosen, ssd.url)

        let camera = accessibilityElements(in: host, label: L10n.text("Copy photos and videos from \("X-T50")"))
        XCTAssertEqual(camera.count, 1)
        try press(XCTUnwrap(camera.first))
        try await eventually { copied == ["X-T50"] }
        XCTAssertEqual(chosen, ssd.url)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(NSApp.isActive)
    }

    func testOnlySlowDevicesExplainTheirConnection() async throws {
        _ = NSApplication.shared
        let card = drive(isSlow: true)
        let ssd = drive(uuid: "ssd", mediaUUID: "ssd-media", name: "Travel SSD", mount: "/Volumes/Travel SSD", bsd: "disk5s1")
        let model = ConnectedDrivesStore { [card, ssd] }
        model.start()
        defer { model.stop() }
        try await eventually { model.drives.count == 2 }
        let cameras = ConnectedCamerasStore(finder: FakeCameraFinder(["X-T50", "GFX100"], slow: ["X-T50"]))
        cameras.start()
        let host = NSHostingView(rootView: ConnectedDrivesView(drives: model, cameras: cameras, chooseFolder: { _ in }, copyPhotos: { _ in })
            .frame(width: 420, height: 320)
            .accessibilityElement(children: .contain)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 420, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        let expected = [
            (L10n.text("Choose a media folder on \(card.name)"), card.capacityDescription + "\n" + ConnectionSpeed.warning),
            (L10n.text("Choose a media folder on \(ssd.name)"), ssd.capacityDescription),
            (L10n.text("Copy photos and videos from \("X-T50")"), ConnectionSpeed.warning),
            (L10n.text("Copy photos and videos from \("GFX100")"), ""),
        ]
        for (label, value) in expected {
            var rows: [NSObject] = []
            try await eventually {
                host.layoutSubtreeIfNeeded()
                rows = self.accessibilityElements(in: host, label: label)
                return rows.count == 1
            }
            XCTAssertEqual(accessibilityValue(try XCTUnwrap(rows.first), "accessibilityValue") as? String ?? "", value, label)
        }
        XCTAssertFalse(window.isVisible)
    }

    /// Every distinct accessibility object under `root` whose label matches,
    /// walking SwiftUI's nodes by selector (they need not cast to
    /// `NSAccessibilityProtocol`) as well as AppKit's unignored children and subviews.
    private func accessibilityElements(in root: NSView, label: String) -> [NSObject] {
        var visited = Set<ObjectIdentifier>()
        var matches: [NSObject] = []
        func visit(_ object: NSObject, depth: Int) {
            guard depth < 40, visited.insert(ObjectIdentifier(object)).inserted else { return }
            if accessibilityValue(object, "accessibilityLabel") as? String == label { matches.append(object) }
            if let children = accessibilityValue(object, "accessibilityChildren") as? [NSObject] {
                for child in children { visit(child, depth: depth + 1) }
            }
            if let view = object as? NSView {
                for child in NSAccessibility.unignoredChildren(from: [view]) {
                    if let child = child as? NSObject { visit(child, depth: depth + 1) }
                }
                for child in view.subviews { visit(child, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        return matches
    }

    /// An object-returning accessibility getter, called by selector.
    private func accessibilityValue(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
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
