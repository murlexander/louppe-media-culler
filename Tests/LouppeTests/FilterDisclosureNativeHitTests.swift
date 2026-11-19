import AppKit
import Observation
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class FilterDisclosureNativeHitTests: XCTestCase {
    func testPaddedHeaderLabelAndIndicatorToggleWhileChildStaysIndependent() throws {
        _ = NSApplication.shared

        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let state = NativeDisclosureHitState()
            let width: CGFloat = 300
            let host = NSHostingView(rootView: VStack(spacing: 0) {
                Divider()
                FilterDisclosureSection(title: "Quality cues", isExpanded: Binding(
                    get: { state.expanded }, set: { state.expanded = $0 }
                ), isActive: true) {
                    Button { state.childPresses += 1 } label: {
                        Text("Cue control")
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Divider()
            }.frame(width: width).environment(\.layoutDirection, direction))
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000),
                                                       size: host.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            // AppKit routes synthetic clicks only while the window is ordered.
            // Keep it offscreen and non-key throughout the test.
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            XCTAssertTrue(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
            window.orderBack(nil)
            settle(host)
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertFalse(NSApp.isActive)

            let height = host.bounds.height
            XCTAssertGreaterThanOrEqual(height, 40)
            let leadingX: (CGFloat) -> CGFloat = { direction == .leftToRight ? $0 : width - $0 }
            let targets: [(String, CGFloat, CGFloat)] = [
                ("top left padding", 2, 2),
                ("top right padding", width - 2, 2),
                ("bottom left padding", 2, height - 2),
                ("bottom right padding", width - 2, height - 2),
                ("native indicator", leadingX(7), height / 2),
                ("title", leadingX(45), height / 2),
                ("Filtered status", leadingX(width - 22), height / 2),
            ]
            for (name, x, y) in targets {
                state.expanded = false
                settle(host)
                try click(host, window: window, x: x, fromTop: y)
                XCTAssertTrue(state.expanded, "\(name), \(direction)")
            }

            // The child ends 12 points above the divider. Its own button
            // must receive the click without collapsing the disclosure.
            try click(host, window: window, x: width / 2, fromTop: host.bounds.height - 25)
            XCTAssertEqual(state.childPresses, 1, "\(direction)")
            XCTAssertTrue(state.expanded, "\(direction)")
            try click(host, window: window, x: leadingX(7), fromTop: height / 2)
            XCTAssertFalse(state.expanded, "\(direction)")
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertFalse(NSApp.isActive)
        }
    }

    /// O8: the header keeps one height open or closed, and a click animates
    /// the change unless Reduce Motion is on.
    func testHeaderKeepsOneHeightAndClickAnimatesUnlessReduceMotion() throws {
        _ = NSApplication.shared
        let state = NativeDisclosureHitState()
        let host = NSHostingView(rootView: FilterDisclosureSection(title: "Quality cues", isExpanded: Binding(
            get: { state.expanded },
            set: { value, transaction in
                state.expanded = value
                state.toggleAnimated = transaction.animation != nil
            }
        )) {
            Color.clear.frame(height: 50)
        }.frame(width: 300))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        settle(host)
        let collapsed = host.fittingSize.height
        XCTAssertEqual(collapsed, 38, accuracy: 0.5)

        try click(host, window: window, x: 45, fromTop: collapsed / 2)
        XCTAssertTrue(state.expanded)
        XCTAssertEqual(state.toggleAnimated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        settle(host)
        // Header, then the 50-point content and its 12-point bottom padding.
        XCTAssertEqual(host.fittingSize.height, collapsed + 50 + 12, accuracy: 0.5)
        XCTAssertFalse(window.isKeyWindow)
    }

    private func click(_ host: NSView, window: NSWindow, x: CGFloat, fromTop: CGFloat) throws {
        let y = host.isFlipped ? fromTop : host.bounds.height - fromTop
        let point = host.convert(NSPoint(x: x, y: y), to: nil)
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: time, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
            modifierFlags: [], timestamp: time + 0.01, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        // Deliver locally so the application event queue stays untouched.
        window.sendEvent(down)
        window.sendEvent(up)
        settle(host)
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        view.window?.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
    }
}

@MainActor
@Observable
private final class NativeDisclosureHitState {
    var expanded = false
    var childPresses = 0
    var toggleAnimated: Bool?
}
