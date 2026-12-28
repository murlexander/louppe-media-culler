import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Shared sheet contracts, exercised in mounted inactive windows with local
/// events only. These tests never activate the app or use the owner's files.
@MainActor
final class SheetPresentationTests: XCTestCase {
    func testReturnAndEscapeKeepTheirActionsAndDisabledGate() throws {
        for enabled in [false, true] {
            var cancelled = 0
            var confirmed = 0
            let host = NSHostingView(rootView: SheetForm(title: "Confirmation") {
                Text("Preview")
            } actions: {
                SheetActions {
                    SheetCancelButton { cancelled += 1 }
                    SheetPrimaryButton("Confirm", runsOnReturn: true) { confirmed += 1 }
                        .disabled(!enabled)
                }
            }.frame(width: 540, height: 300))
            let window = mount(host, size: CGSize(width: 540, height: 300))
            defer { window.close() }
            _ = host.performKeyEquivalent(with: try key("\r", code: 36, window: window))
            XCTAssertEqual(confirmed, enabled ? 1 : 0)
            XCTAssertEqual(cancelled, 0)
            XCTAssertTrue(host.performKeyEquivalent(with: try key("\u{1b}", code: 53, window: window)))
            XCTAssertEqual(cancelled, 1)
        }
    }

    func testRecoveryStyleConfirmationNeverRunsOnReturn() throws {
        var done = 0
        var restored = 0
        let host = NSHostingView(rootView: SheetActions {
            SheetCancelButton("Done") { done += 1 }
            SheetPrimaryButton("Restore", runsOnReturn: false) { restored += 1 }
        }.padding(24).frame(width: 540, height: 100))
        let window = mount(host, size: CGSize(width: 540, height: 100))
        defer { window.close() }
        _ = host.performKeyEquivalent(with: try key("\r", code: 36, window: window))
        XCTAssertEqual(restored, 0)
        XCTAssertEqual(done, 0)
        XCTAssertTrue(host.performKeyEquivalent(with: try key("\u{1b}", code: 53, window: window)))
        XCTAssertEqual(done, 1)
    }

    private func key(_ text: String, code: UInt16, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private func mount<V: View>(_ host: NSHostingView<V>, size: CGSize) -> NSWindow {
        _ = NSApplication.shared
        let window = TestWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        window.makeKey()
        settle(host)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertTrue(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        return window
    }

    private func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    /// Hosting a native control can resize and rescue a window onto a display.
    /// Keep every frame change offscreen, while allowing local key equivalents.
    private final class TestWindow: NSWindow {
        override var canBecomeMain: Bool { false }

        private func offscreen(_ frame: NSRect) -> NSRect {
            var frame = frame
            frame.origin.x = min(-20_000, (NSScreen.screens.map(\.frame.minX).min() ?? 0) - frame.width - 1_000)
            frame.origin.y = min(-20_000, (NSScreen.screens.map(\.frame.minY).min() ?? 0) - frame.height - 1_000)
            return frame
        }

        override func setFrame(_ frameRect: NSRect, display flag: Bool) {
            super.setFrame(offscreen(frameRect), display: flag)
        }

        override func setFrameOrigin(_ point: NSPoint) {
            super.setFrameOrigin(offscreen(frame).origin)
        }

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            offscreen(frameRect)
        }
    }
}
