import AppKit
import os
import XCTest
@testable import Louppe

/// Share… with a stand-in for the macOS share menu: nothing is ever shown or sent.
@MainActor
final class OriginalFilesSharingTests: XCTestCase {
    private var requests: [OriginalFilesSharer.Request] = []
    private var live: (@MainActor (OriginalFilesSharer.Request) -> Bool)!
    private let existing = OriginalFilesSharer.existing
    private let patience = OriginalFilesSharer.patience

    override func setUp() async throws {
        try await super.setUp()
        requests = []
        live = OriginalFilesSharer.present
        OriginalFilesSharer.present = { [weak self] in self?.requests.append($0); return true }
    }

    override func tearDown() async throws {
        OriginalFilesSharer.present = live
        OriginalFilesSharer.existing = existing
        OriginalFilesSharer.patience = patience
        try await super.tearDown()
    }

    func testShareSendsTheSelectionWithOnlyTheJPEGOfAPair() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 5)
        let jpeg = store.items[2].primaryURL
        let raw = jpeg.deletingPathExtension().appendingPathExtension("CR3")
        try Data("raw".utf8).write(to: raw)
        store.items[2] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: jpeg,
                                   captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 3)
        store.rebuildDerivedDataForTesting()
        store.setIndex(0)
        store.setSelection([0, 2])

        OriginalFilesSharer.share(.selection, from: .window, store: store)
        try await waitUntil { self.requests.count == 1 }
        XCTAssertEqual(requests[0].urls, [store.items[0].primaryURL, jpeg], "A pair sends its JPEG, not the RAW")
        let alone = OriginalFileTargets(files: [OriginalFileTarget(fileID: "A.CR3", url: raw, itemIndex: 0)], leaderFileIndex: 0)
        XCTAssertEqual(alone.forSharing.urls, [raw], "A RAW without a JPEG is still sent")

        // A tile outside the selection sends only itself.
        OriginalFilesSharer.share(.item(index: 4, revision: store.items[4].contentRevision), from: .window, store: store)
        try await waitUntil { self.requests.count == 2 }
        XCTAssertEqual(requests[1].urls, [store.items[4].primaryURL])
        XCTAssertNil(store.originalHandoffAlert)
        XCTAssertEqual(store.selectedIndices, [0, 2], "Sharing leaves the selection alone")
    }

    func testMissingOriginalsAreLeftOutAndReportedAfterTheMenuCloses() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        store.setSelection([0, 1])
        try FileManager.default.removeItem(at: store.items[1].primaryURL)

        OriginalFilesSharer.share(.selection, from: .window, store: store)
        try await waitUntil { self.requests.count == 1 }
        XCTAssertEqual(requests[0].urls, [store.items[0].primaryURL])
        XCTAssertNil(store.originalHandoffAlert, "An alert would cover the share menu")
        requests[0].didChoose(true)
        XCTAssertEqual(store.originalHandoffAlert?.message, L10n.plural(
            "%lld originals are missing or changed since Louppe scanned them, so they weren't shared. Rescan the folder or reconnect its drive.", 1))

        store.originalHandoffAlert = nil
        try FileManager.default.removeItem(at: store.items[0].primaryURL)
        OriginalFilesSharer.share(.selection, from: .window, store: store)
        try await waitUntil { store.originalHandoffAlert != nil }
        XCTAssertEqual(requests.count, 1, "Nothing left to send: no share menu")
    }

    func testExportSharesExactlyItsIncludedItemsAndClosesOnlyAfterSending() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 5)
        store.setSelection([0])
        XCTAssertNil(store.originalFileTargets(forItems: [1, 99]), "A stale index sends nothing")
        let targets = store.originalFileTargets(forItems: [3, 1])
        store.isExportPresented = true
        var alerts: [OriginalHandoffAlert] = [], sent = 0
        func share() {
            OriginalFilesSharer.share(targets, from: .view(ShareAnchor()), store: store,
                                      canPresent: { $0.isExportPresented }, report: { alerts.append($0) },
                                      didShare: { sent += 1 })
        }
        share()
        try await waitUntil { self.requests.count == 1 }
        XCTAssertEqual(requests[0].urls, [store.items[3].primaryURL, store.items[1].primaryURL],
                       "Export's items, not the selection")

        requests[0].didChoose(false)
        requests[0].didFinish(CocoaError(.userCancelled))
        XCTAssertEqual(sent, 0)
        XCTAssertTrue(alerts.isEmpty, "Cancelling is not an error")
        requests[0].didFinish(CocoaError(.fileReadNoPermission))
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(sent, 0)
        requests[0].didFinish(nil)
        XCTAssertEqual(sent, 1)

        // The sheet closed while the files were checked: no menu appears.
        share()
        store.isExportPresented = false
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(requests.count, 1)
    }

    func testExportStaysOpenToNameMissingOriginals() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 2)
        try FileManager.default.removeItem(at: store.items[1].primaryURL)
        var alerts = 0, sent = 0
        OriginalFilesSharer.share(store.originalFileTargets(forItems: [0, 1]), from: .view(ShareAnchor()), store: store,
                                  canPresent: { _ in true }, report: { _ in alerts += 1 }, didShare: { sent += 1 })
        try await waitUntil { self.requests.count == 1 }
        requests[0].didChoose(true)
        requests[0].didFinish(nil)
        XCTAssertEqual(alerts, 1)
        XCTAssertEqual(sent, 0, "Closing the sheet would take the alert with it")
    }

    func testADriveThatDoesNotAnswerHoldsBackOnlyItsOwnFiles() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 3)
        let stuck = store.items[0].primaryURL, answer = DispatchSemaphore(value: 0), live = existing
        let asked = OSAllocatedUnfairLock(initialState: 0)
        OriginalFilesSharer.existing = { targets, check in
            if targets.urls == [stuck] {
                asked.withLock { $0 += 1 }
                answer.wait()
            }
            return live(targets, check)
        }
        func share(_ index: Int) {
            OriginalFilesSharer.share(.item(index: index, revision: store.items[index].contentRevision), from: .window, store: store)
        }
        func waitForChecks() async throws {
            try await waitUntil { OriginalFilesSharer.unanswered.values.allSatisfy { $0 == 0 } }
        }
        share(0)
        try await waitUntil { asked.withLock { $0 } == 1 }
        share(1)
        try await waitUntil { self.requests.count == 1 }
        XCTAssertEqual(requests[0].urls, [store.items[1].primaryURL])
        answer.signal()
        try await waitForChecks()

        OriginalFilesSharer.patience = .milliseconds(50)
        share(0)
        try await waitUntil { store.originalHandoffAlert != nil && asked.withLock { $0 } == 2 }
        answer.signal()
        try await waitForChecks()
        XCTAssertEqual(requests.count, 1, "A late answer opens no menu")
        OriginalFilesSharer.patience = patience

        // Two checks may wait for one drive. The next starts when one of them ends.
        store.originalHandoffAlert = nil
        for count in 3...4 {
            share(0)
            try await waitUntil { asked.withLock { $0 } == count }
        }
        share(0)
        share(1)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(requests.count, 1)
        XCTAssertNil(store.originalHandoffAlert)
        answer.signal()
        try await waitUntil { self.requests.count == 2 }
        XCTAssertEqual(requests[1].urls, [store.items[1].primaryURL])
        XCTAssertEqual(asked.withLock { $0 }, 4)
        answer.signal()
        try await waitForChecks()
    }

    /// Many files on a slow drive take long, but each answer counts.
    func testASlowDriveThatAnswersIsNotCalledSilent() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 1), live = existing
        OriginalFilesSharer.patience = .seconds(1)
        OriginalFilesSharer.existing = { targets, check in
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.1)
                if check.isCancelled { return nil }
            }
            return live(targets, check)
        }
        OriginalFilesSharer.share(.item(index: 0, revision: store.items[0].contentRevision), from: .window, store: store)
        try await waitUntil { self.requests.count == 1 }
        XCTAssertNil(store.originalHandoffAlert)
    }

    func testTheMenuOpensAtThePointerOrBelowTheToolbarsTrailingEnd() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 600),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)

        let menu = try XCTUnwrap(SharePickerAnchor.window.resolve(in: window))
        XCTAssertTrue(menu.view === content)
        XCTAssertGreaterThan(menu.rect.minX, content.bounds.maxX - 60)
        let top = content.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        XCTAssertEqual(menu.rect.minY, top, accuracy: 2)

        let inside = window.convertPoint(toScreen: NSPoint(x: 300, y: 250))
        let pointer = try XCTUnwrap(SharePickerAnchor.pointer(inside).resolve(in: window))
        XCTAssertEqual(content.convert(pointer.rect.origin, to: nil).x, 300, accuracy: 1)
        XCTAssertEqual(content.convert(pointer.rect.origin, to: nil).y, 250, accuracy: 1)
        // A context menu can reach past the window's edge.
        let outside = window.convertPoint(toScreen: NSPoint(x: 5_000, y: -400))
        let clamped = try XCTUnwrap(SharePickerAnchor.pointer(outside).resolve(in: window))
        XCTAssertTrue(content.bounds.contains(clamped.rect.origin))

        XCTAssertNil(SharePickerAnchor.window.resolve(in: nil))
        XCTAssertNil(SharePickerAnchor.view(ShareAnchor()).resolve(in: window), "A button that left the window")
    }

    func testShareIsUnavailableWithoutAFolderSession() {
        let store = SessionStore()
        XCTAssertFalse(store.canHandOffOriginals(.selection))
        XCTAssertNil(store.originalFileTargets(forItems: []))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
