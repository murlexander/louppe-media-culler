import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class RecipeEditingInteractionTests: XCTestCase {
    func testRemoveButtonIsThe24PointPanelRoundButtonInLTRAndRTL() async throws {
        _ = NSApplication.shared
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            var presses = 0
            let host = NSHostingView(rootView: OrganizeMetadataRemoveButton(kind: .camera) {
                presses += 1
            }
            .environment(\.accessibilityEnabled, true)
            .environment(\.layoutDirection, direction)
            .fixedSize())
            let size = host.fittingSize
            let window = mount(host, size: size)
            defer { window.contentView = nil; window.close() }
            try await settle(host)

            // The panel size keeps the Organize row as tall as its checkbox rows.
            XCTAssertEqual(size.width, RoundAccessoryButton.Size.panel.diameter, accuracy: 0.5)
            XCTAssertEqual(size.height, RoundAccessoryButton.Size.panel.diameter, accuracy: 0.5)
            let removeLabel = L10n.text("Remove \(SourceOrganizationLevelKind.camera.label)")
            XCTAssertTrue(accessibilityElements(host).contains {
                $0.responds(to: NSSelectorFromString("accessibilityLabel"))
                    && $0.value(forKey: "accessibilityLabel") as? String == removeLabel
            })
            let center = host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
            try click(CGPoint(x: center.x + 10, y: center.y), window: window)
            try click(CGPoint(x: center.x, y: center.y + 10), window: window)
            try await settle(host)
            XCTAssertEqual(presses, 2)
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertFalse(NSApp.isActive)
        }
    }

    private func mount(_ host: NSView, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        return window
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
    }

    private func click(_ point: CGPoint, window: NSWindow) throws {
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: time + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(queued)
        }
    }

    private func accessibilityElements(_ root: NSView) -> [NSObject] {
        var seen = Set<ObjectIdentifier>()
        var elements: [NSObject] = []
        func walk(_ element: NSObject) {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return }
            elements.append(element)
            let selector = NSSelectorFromString("accessibilityChildren")
            if element.responds(to: selector),
               let children = element.perform(selector)?.takeUnretainedValue() as? [NSObject] {
                children.forEach(walk)
            }
            if let view = element as? NSView { view.subviews.forEach(walk) }
        }
        walk(root)
        return elements
    }
}
