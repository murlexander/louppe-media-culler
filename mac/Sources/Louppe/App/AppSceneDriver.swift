#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI

/// Drives the whole running app, with its scene and menus, which no hosted view
/// can mount. `Tests/run_feel_tests.sh app` starts a throwaway copy of
/// the app with LOUPPE_APP_DRIVER and reads LOUPPE_APP_OUTPUT. The app never
/// becomes active, its windows stay invisible, and it quits itself normally.
@MainActor
enum AppSceneDriver {
    private static let environment = ProcessInfo.processInfo.environment
    static let isRunning = environment["LOUPPE_APP_DRIVER"] != nil
    private static var isStarted = false

    /// Before the first window exists: from then on AppKit can order a window
    /// in only fully transparent and far from every display.
    static func prepare() {
        guard isRunning else { return }
        func offscreen(_ frame: NSRect) -> NSRect { NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: frame.size) }
        func hide(_ window: NSWindow) {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            // In whichever Space is in front, so a test can see that nothing shows.
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setFrame(offscreen(window.frame), display: false)
        }
        wrap("setAlphaValue:") { original, selector in
            typealias Method = @convention(c) (NSWindow, Selector, CGFloat) -> Void
            let call = unsafeBitCast(original, to: Method.self)
            let block: @convention(block) (NSWindow, CGFloat) -> Void = { window, _ in call(window, selector, 0) }
            return block
        }
        wrap("setFrame:display:") { original, selector in
            typealias Method = @convention(c) (NSWindow, Selector, NSRect, Bool) -> Void
            let call = unsafeBitCast(original, to: Method.self)
            let block: @convention(block) (NSWindow, NSRect, Bool) -> Void = { call($0, selector, offscreen($1), $2) }
            return block
        }
        wrap("setFrameOrigin:") { original, selector in
            typealias Method = @convention(c) (NSWindow, Selector, NSPoint) -> Void
            let call = unsafeBitCast(original, to: Method.self)
            let block: @convention(block) (NSWindow, NSPoint) -> Void = { window, _ in call(window, selector, offscreen(.zero).origin) }
            return block
        }
        wrap("constrainFrameRect:toScreen:") { _, _ in
            let block: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, frame, _ in offscreen(frame) }
            return block
        }
        for name in ["orderFront:", "orderBack:", "makeKeyAndOrderFront:"] {
            wrap(name) { original, selector in
                typealias Method = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
                let call = unsafeBitCast(original, to: Method.self)
                let block: @convention(block) (NSWindow, AnyObject?) -> Void = { hide($0); call($0, selector, $1) }
                return block
            }
        }
        wrap("orderFrontRegardless") { original, selector in
            typealias Method = @convention(c) (NSWindow, Selector) -> Void
            let call = unsafeBitCast(original, to: Method.self)
            let block: @convention(block) (NSWindow) -> Void = { hide($0); call($0, selector) }
            return block
        }
        wrap("orderWindow:relativeTo:") { original, selector in
            typealias Method = @convention(c) (NSWindow, Selector, Int, Int) -> Void
            let call = unsafeBitCast(original, to: Method.self)
            let block: @convention(block) (NSWindow, Int, Int) -> Void = { hide($0); call($0, selector, $1, $2) }
            return block
        }
    }

    private static func wrap(_ name: String, _ make: (_ original: IMP, _ selector: Selector) -> Any) {
        let selector = NSSelectorFromString(name)
        // Without one of these a window could show; better no app at all.
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { fatalError("NSWindow has no \(name)") }
        method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method), selector)))
    }

    static func start(store: SessionStore) {
        guard isRunning, !isStarted, let output = environment["LOUPPE_APP_OUTPUT"] else { return }
        isStarted = true
        // Without this, macOS slows the timers of an app nobody sees.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Driven by a test")
        Task {
            do {
                try await ready(store)
                let plan = environment["LOUPPE_APP_DRIVER"], data: Data
                switch plan {
                case "open":
                    // Time for the metadata index and the first thumbnails.
                    try await Task.sleep(for: .seconds(5))
                    data = Data("{}".utf8)
                case "feel":
                    data = try await AppFeelDriver(store: store).run()
                default:
                    throw Failure(description: "Unknown plan: \(plan ?? "none")")
                }
                try data.write(to: URL(fileURLWithPath: output), options: .atomic)
            } catch {
                try? "\(error)".write(toFile: output + ".failure", atomically: true, encoding: .utf8)
            }
            ProcessInfo.processInfo.endActivity(activity)
            // From a timer: inside a main-actor job, the save that Quit waits for could not run.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
    }

    struct Failure: Error { let description: String }

    static func ready(_ store: SessionStore) async throws {
        for _ in 0..<600 {
            if case .ready = store.phase, store.currentPhotoRepresentation == .preview { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure(description: "Not ready after 30 seconds: \(store.phase)")
    }
}
#endif
