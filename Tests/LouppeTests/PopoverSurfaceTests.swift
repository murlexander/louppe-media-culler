import AppKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Louppe

/// Popover glass only composes on screen. The window sits just above the
/// desktop, behind every other app, and never activates; ScreenCaptureKit reads
/// this process's own windows without Screen Recording permission.
@available(macOS 14.4, *)
@MainActor
final class PopoverSurfaceTests: XCTestCase {
    func testArrowSharesTheBodySurface() async throws {
        try requireForegroundUI()
        let suite = "PopoverSurfaceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        _ = NSApplication.shared
        // Inherited state from earlier suites; XCTest has reported a SwiftUI
        // Gestures `InvalidTransition` here in place of the thrown error.
        log("start")
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.prohibited)
        defer { NSApp.setActivationPolicy(previousPolicy) }
        let surfaces: [(String, AnyView)] = [
            // Content-sized popovers round to whole points; a fractional
            // height once left the arrow outside the material.
            ("fractional height", AnyView(Text(verbatim: "Row").frame(width: 300, height: 16.25)
                .padding(14).louppePopoverSurface())),
            ("Sort", AnyView(SortView(store: store))),
            ("Filter", AnyView(FilterView(store: store))),
        ]
        for (name, surface) in surfaces {
            let (arrow, body) = try await stage("\(name) capture") { try await arrowAndBody(surface) }
            for (a, b) in zip(arrow, body) {
                XCTAssertEqual(a, b, accuracy: 0.05, "\(name): arrow \(arrow) differs from the popover body \(body)")
            }
        }
    }

    /// Dark appearance over mid-grey, where uncovered arrow glass is far
    /// lighter than the thick material.
    private func arrowAndBody(_ surface: AnyView) async throws -> ([CGFloat], [CGFloat]) {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let size = CGSize(width: 520, height: 720)
        let window = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX - size.width / 2,
                                                  y: screen.visibleFrame.midY - size.height / 2,
                                                  width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.contentView = NSHostingView(rootView: ZStack(alignment: .top) {
            Color(white: 0.55)
            Button {} label: { Text(verbatim: "Anchor") }
                .padding(.top, 20)
                .popover(isPresented: .constant(true), arrowEdge: .bottom) { surface }
        })
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        window.orderFrontRegardless()
        log("host window \(window.windowNumber) ordered")
        defer {
            for presented in NSApp.windows where !existing.contains(ObjectIdentifier(presented)) {
                presented.orderOut(nil)
            }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        var popover: NSWindow?
        for _ in 0..<40 where popover == nil {
            await pause()
            // This host's popover, never one left visible by an earlier test.
            popover = NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.isVisible
                && String(describing: type(of: $0)).contains("Popover") }
        }
        let presented = try XCTUnwrap(popover, "The popover did not appear")
        for _ in 0..<15 { await pause() }
        log("popover \(presented.windowNumber) frame \(presented.frame)")

        let frame = presented.frame
        let captured: CGImage
        do {
            let content = try await stage("shareable content") { try await SCShareableContent.currentProcess }
            let ids: Set<CGWindowID> = [CGWindowID(window.windowNumber), CGWindowID(presented.windowNumber)]
            let windows = content.windows.filter { ids.contains($0.windowID) }
            let displayID = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
            log("display \(displayID) of \(content.displays.map(\.displayID)); windows expected \(ids.sorted()) "
                + "published \(windows.map { "\($0.windowID) onScreen=\($0.isOnScreen)" })")
            guard Set(windows.map(\.windowID)) == ids else { throw UnpublishedWindows() }
            let filter = SCContentFilter(display: try XCTUnwrap(content.displays.first { $0.displayID == displayID }),
                                         including: windows)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                                       width: frame.width, height: frame.height)
            config.width = Int(frame.width * 2)
            config.height = Int(frame.height * 2)
            config.showsCursor = false
            captured = try await stage("capture image") {
                try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }
        } catch where CITimingBudget.isCI {
            // Hosted runners can't capture; on a Mac this stays a failure.
            throw XCTSkip("ScreenCaptureKit is unavailable on this runner: \(error)")
        }
        let image = NSBitmapImageRep(cgImage: captured)
        func rgb(x: CGFloat, yFromTop: CGFloat) throws -> [CGFloat] {
            let color = try XCTUnwrap(image.colorAt(x: Int(x * 2), y: Int(yFromTop * 2))?.usingColorSpace(.deviceRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        // The arrow points at the anchor; the body sample sits right of the title.
        return (try rgb(x: window.frame.midX - frame.minX, yFromTop: 6),
                try rgb(x: frame.width - 60, yFromTop: 24))
    }

    /// Thrown, not asserted: a hosted runner that can't list windows skips.
    private struct UnpublishedWindows: Error, CustomStringConvertible {
        var description: String { "The window server has not published both windows" }
    }

    /// Prints the real error before XCTest reports it.
    private func stage<T>(_ name: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            let ns = error as NSError
            log("FAILED \(name): \(String(reflecting: type(of: error))) \(error) domain=\(ns.domain) code=\(ns.code) "
                + "underlying=\(String(describing: ns.userInfo[NSUnderlyingErrorKey]))")
            throw error
        }
    }

    private func log(_ stage: String) {
        let windows = NSApp.windows.filter(\.isVisible).map {
            "\($0.windowNumber):\(type(of: $0))\($0.isKeyWindow ? "*key" : "")\($0.sheetParent != nil ? "+sheet" : "")"
        }
        print("POPOVER SURFACE \(stage): policy=\(NSApp.activationPolicy().rawValue) active=\(NSApp.isActive) "
            + "frontmost=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1) self=\(ProcessInfo.processInfo.processIdentifier) "
            + "modal=\(NSApp.modalWindow?.windowNumber ?? -1) visible=\(windows)")
    }

    private func pause() async {
        pumpRunLoop()
        try? await Task.sleep(for: .milliseconds(60))
    }

    private func pumpRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        // Dispatch only events already queued to this process, never global input.
        while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }
}
