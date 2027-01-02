import Foundation
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ReviewGuidanceTests: XCTestCase {
    func testCleanUpCountsKeepMixedPairsProtected() {
        let store = SessionStore()
        store.items = [
            item("YES.JPG", decision: .yes),
            item("NO.JPG", decision: .no),
            item("PENDING.JPG"),
            PhotoItem(
                primaryFile: file("MIXED.NEF", decision: .yes),
                pairedFile: file("MIXED.JPG", decision: .no)
            ),
        ]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.cleanUpScope = .all

        XCTAssertEqual(store.yesCount, 1)
        XCTAssertEqual(store.noCount, 1)
        XCTAssertEqual(store.undecidedCount, 2)
        XCTAssertEqual(store.mixedCount, 1)
        let breakdown = store.cleanUpDecisionBreakdown(for: .keepOnlyYes)
        XCTAssertEqual(breakdown.no, 1)
        XCTAssertEqual(breakdown.undecided, 1)
        XCTAssertEqual(store.cleanUpCounts(for: .keepOnlyYes).photos, 2)

        store.rate(.yes, at: 2)
        XCTAssertEqual(store.mixedCount, 1)
        store.rate(.yes, at: 3)
        XCTAssertEqual(store.mixedCount, 0, "Yes on a Mixed pair marks both files")
        XCTAssertEqual(store.yesCount + store.noCount, store.items.count)
        XCTAssertEqual(store.cleanUpDecisionBreakdown(for: .keepOnlyYes).undecided, 0)
    }

    func testStatusPopoverOwnsReviewKeysUntilDismissed() throws {
        let store = SessionStore()
        store.items = [item("PENDING.JPG")]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        let view = SessionView(store: store)
        let rateYes = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))

        store.isReviewStatusPresented = true
        XCTAssertFalse(view.handleKey(rateYes))
        XCTAssertEqual(store.items[0].rating, .undecided)
        store.presentActionPalette()
        XCTAssertFalse(store.isActionPalettePresented, "Commands must not run behind status details")
        store.isReviewStatusPresented = false
        XCTAssertTrue(view.handleKey(rateYes))
        XCTAssertEqual(store.items[0].rating, .yes)
    }

    func testAFailedSaveShowsRetryUntilItSucceeds() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount the window") }
        let root = try temporaryFolder("FailedSave")
        let photos = root.appendingPathComponent("Photos"), backup = root.appendingPathComponent("Backup")
        func allowWriting(_ isAllowed: Bool) throws {
            for folder in [photos, backup] {
                try FileManager.default.setAttributes([.posixPermissions: isAllowed ? 0o755 : 0o555], ofItemAtPath: folder.path)
            }
        }
        for folder in [photos, backup] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? allowWriting(true) }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png"),
                                         to: photos.appendingPathComponent("A.png"))
        let store = SessionStore(persistence: SessionPersistence(backupDirectory: backup),
                                 saveTrailingDelay: 0.3, saveMaximumDelay: 1, reviewDefaults: temporaryDefaults())
        store.openFolder(photos)
        try await waitUntil { if case .ready = store.phase { true } else { false } }
        defer { store.beginTerminationPreparation() }
        let isSaved = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(isSaved)

        let window = PinnedOffscreenWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 760),
                                           styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RootView(store: store).environment(\.accessibilityEnabled, true))
        window.contentView = host
        window.setFrameOrigin(.zero)
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        func showsRetry() -> Bool {
            host.layoutSubtreeIfNeeded()
            return SelectionInteractionFixture.elements(host).contains { SelectionInteractionFixture.label($0) == L10n.text("Retry Saving") }
        }
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(showsRetry())

        try allowWriting(false)
        store.rate(.no, at: 0)
        try await waitUntil("Retry Saving") { showsRetry() }
        try allowWriting(true)
        store.retryPersistence()
        try await waitUntil("a saved session") { store.persistenceWarning == nil && !showsRetry() }
        XCTAssertEqual(store.sessionSaveStatus, L10n.text("Saved"))
    }

    func testSaveLabelDoesNotCallAChangedSessionSavedUntilWriteCompletes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeReviewGuidance-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png")
        try Data(contentsOf: source).write(to: photos.appendingPathComponent("A.png"))

        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: backup),
            saveTrailingDelay: 5,
            saveMaximumDelay: 10
        )
        store.openFolder(photos)
        let sidecar = photos.appendingPathComponent(SessionConstants.sidecarName)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .ready = store.phase,
               FileManager.default.fileExists(atPath: sidecar.path) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .ready = store.phase else {
            return XCTFail("fixture did not open")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
        let initialSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(initialSaveFinished)
        XCTAssertEqual(store.sessionSaveStatus, "Saved")

        store.rate(.yes, at: 0)
        XCTAssertNotEqual(store.sessionSaveStatus, "Saved")
        store.saveSession()
        let changedSaveFinished = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(changedSaveFinished)
        XCTAssertEqual(store.sessionSaveStatus, "Saved")
    }

    private func item(
        _ id: String,
        decision: Rating = .undecided
    ) -> PhotoItem {
        PhotoItem(primaryFile: file(id, decision: decision))
    }

    private func file(_ id: String, decision: Rating) -> PhotoFile {
        PhotoFile(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: 1,
            rating: decision
        )
    }
}
