#if LOUPPE_TEST_SEAMS
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

/// Counts the store's publication turns. Each turn redraws every store
/// observer: toolbar, menus, Info and every realized Browser or Grid tile.
@MainActor
final class PublicationTurnTests: XCTestCase {
    func testSaveRedrawsOnlyTheSaveTextUntilAWarningNeedsRetry() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount the save text") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PublicationTurnSave-\(UUID())")
        let media = root.appendingPathComponent("media")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: media.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for index in 0..<2 { _ = try writePhoto(index: index, in: media) }
        let (defaults, removeDefaults) = try disabledCueDefaults()
        defer { removeDefaults() }
        let gate = SaveGate()
        defer { gate.open() }
        let store = SessionStore(
            persistence: SessionPersistence(
                backupDirectory: root.appendingPathComponent("backups"),
                beforeSaveLockForTesting: { gate.waitWhileHeld() },
                beforeBackupValidationForTesting: { try gate.checkBackup() }),
            saveTrailingDelay: 0.5, saveMaximumDelay: 5, reviewDefaults: defaults)
        store.openFolder(media)
        try await waitUntil { if case .ready = store.phase { return true }; return false }
        defer { store.beginTerminationPreparation() }
        let host = NSHostingView(rootView: ReviewStatus(store: store, activity: store.saveActivity, maxTextWidth: 400)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 60),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func shows(_ text: String) -> Bool {
            host.layoutSubtreeIfNeeded()
            return accessibilityTexts(in: host).contains { $0.contains(text) }
        }
        // Opening the folder saves once too.
        try await waitUntil { store.activePersistenceSaveCount == 0 && shows(L10n.text("Saved")) }
        try await quiet()

        gate.hold()
        store.rate(.yes, at: 0)
        XCTAssertEqual(store.sessionSaveStatus, L10n.text("Saving…"))
        // The rating's own turn is not counted; only what the save adds.
        try await Task.sleep(for: .milliseconds(50))
        var turns = store.publicationTurnsForTesting
        var saves = 0
        let subscription = store.saveActivity.objectWillChange.sink { saves += 1 }
        defer { subscription.cancel() }
        // The window's own publications stay out of it: only the save's activity redraws the text.
        try await waitUntil { gate.isWaiting && saves == 1 && shows(L10n.text("Saving…")) }
        XCTAssertFalse(shows(L10n.text("Saved")))
        gate.open()
        try await waitUntil { saves == 2 && shows(L10n.text("Saved")) }
        XCTAssertFalse(shows(L10n.text("Saving…")))
        try await quiet()
        XCTAssertEqual(store.publicationTurnsForTesting - turns, 0, "A save that changes no warning must not redraw the window")
        XCTAssertNil(store.persistenceWarning)

        // A warning's Retry button follows the count, so then the window redraws.
        let rootWindow = PinnedOffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1100, height: 760),
                                          styleMask: [.titled], backing: .buffered, defer: false)
        rootWindow.isReleasedWhenClosed = false
        let session = NSHostingView(rootView: RootView(store: store).environment(\.accessibilityEnabled, true))
        rootWindow.contentView = session
        rootWindow.setFrameOrigin(.zero)
        rootWindow.orderBack(nil)
        defer { rootWindow.orderOut(nil); rootWindow.contentView = nil; rootWindow.close() }
        func showsRetry() -> Bool {
            session.layoutSubtreeIfNeeded()
            return SelectionInteractionFixture.elements(session)
                .contains { SelectionInteractionFixture.label($0) == L10n.text("Retry Saving") }
        }
        try await quiet()
        XCTAssertFalse(showsRetry())
        // Neither the folder nor the backup takes the save.
        gate.failsBackup = true
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: media.path)
        store.rate(.no, at: 0)
        try await waitUntil { showsRetry() && shows(L10n.text("Not saved")) }
        XCTAssertTrue(store.canRetryPersistence)
        try await quiet()

        gate.failsBackup = false
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: media.path)
        gate.hold()
        turns = store.publicationTurnsForTesting
        store.retryPersistence()
        XCTAssertFalse(store.canRetryPersistence)
        XCTAssertGreaterThan(store.publicationTurnsForTesting, turns, "Retry must disappear while it runs")
        try await waitUntil { gate.isWaiting && !showsRetry() }
        XCTAssertTrue(shows(L10n.text("Not saved")))
        gate.open()
        try await waitUntil { store.persistenceWarning == nil && shows(L10n.text("Saved")) }
        XCTAssertFalse(showsRetry())
        XCTAssertEqual(store.sessionSaveStatus, L10n.text("Saved"))
    }

    /// Static text speaks its AXValue; controls use AXLabel.
    private func accessibilityTexts(in root: NSView) -> [String] {
        var texts: [String] = []
        var visited: Set<ObjectIdentifier> = []
        func walk(_ value: Any) {
            guard let object = value as? NSObject, visited.insert(ObjectIdentifier(object)).inserted else { return }
            for name in ["accessibilityLabel", "accessibilityValue"] {
                let selector = NSSelectorFromString(name)
                if object.responds(to: selector),
                   let text = object.perform(selector)?.takeUnretainedValue() as? String, !text.isEmpty {
                    texts.append(text)
                }
            }
            if let accessible = object as? any NSAccessibilityProtocol {
                for child in accessible.accessibilityChildren() ?? [] { walk(child) }
            }
            if let view = object as? NSView {
                for child in NSAccessibility.unignoredChildren(from: [view]) { walk(child) }
                for child in view.subviews { walk(child) }
            }
        }
        for child in NSAccessibility.unignoredChildren(from: [root]) { walk(child) }
        return texts
    }

    private func disabledCueDefaults() throws -> (UserDefaults, () -> Void) {
        let name = "PublicationTurnTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        // Cue publications have their own test; here only navigation may publish.
        CameraQualityWarningPreferences(isEnabled: false).save(to: defaults)
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    private func quiet() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    private func waitUntil(timeout: Duration = .seconds(5), line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Condition did not settle before deadline", line: line)
                throw NSError(domain: "PublicationTurnTests", code: 1)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Holds a save open before it takes its lock, or fails its backup copy.
private final class SaveGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isHeld = false, waiting = false, failing = false

    var isWaiting: Bool { condition.withLock { waiting } }
    var failsBackup: Bool {
        get { condition.withLock { failing } }
        set { condition.withLock { failing = newValue } }
    }

    func hold() { condition.withLock { isHeld = true } }
    func open() { condition.withLock { isHeld = false; condition.broadcast() } }

    func waitWhileHeld() {
        condition.withLock {
            waiting = true
            let deadline = Date(timeIntervalSinceNow: 20)
            while isHeld, condition.wait(until: deadline) {}
            waiting = false
        }
    }

    func checkBackup() throws {
        if failsBackup { throw CocoaError(.fileWriteOutOfSpace) }
    }
}

private func writePhoto(index: Int, in folder: URL) throws -> PhotoItem {
    let name = String(format: "TURN_%04d.JPG", index)
    let url = folder.appendingPathComponent(name)
    let width = 96
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2 + 0.05 * CGFloat(index % 10), green: 0.5, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: width))
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return PhotoItem(id: name, primaryURL: url, pairedURL: nil,
                     captureDate: Date(timeIntervalSince1970: Double(index)),
                     cameraModel: nil, lensModel: nil, fileSize: 1)
}
#endif
