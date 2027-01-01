#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI

/// Drives the whole running app, with its scene and menus, which no hosted view
/// can mount. A test or `Tests/run_feel_tests.sh app` starts a throwaway copy of
/// the app with LOUPPE_APP_DRIVER and reads LOUPPE_APP_OUTPUT. The app never
/// becomes active, its windows stay invisible, and it quits itself normally.
@MainActor
enum AppSceneDriver {
    private static let environment = ProcessInfo.processInfo.environment
    static let isRunning = environment["LOUPPE_APP_DRIVER"] != nil
    /// Updates of the app's scene since launch.
    private(set) static var sceneUpdates = 0
    /// Updates of the session's menus since launch.
    private(set) static var menuUpdates = 0
    private static var isStarted = false

    static func noteSceneUpdate() { sceneUpdates += 1 }
    static func noteMenuUpdate() { menuUpdates += 1 }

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
                    data = try await menus(store)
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

    // MARK: Menus

    struct MenuReport: Codable {
        struct Item: Codable, Equatable {
            let isEnabled: Bool
            let isChecked: Bool
            let shortcut: String
        }
        struct Situation: Codable {
            let name: String
            let sceneUpdates: Int
            /// Times the session's menus were built, so far.
            let menuUpdates: Int
            let windows: [String]
            /// Every menu from top to bottom, "-" for a separator.
            let order: [String]
            let items: [String: Item]
            /// The same items before the menu bar opened, which builds the menus again.
            let closed: [String: Item]
        }
        var situations: [Situation] = []
    }

    /// The menus as they would open now: SwiftUI fills a menu only when it opens.
    private static func situation(_ name: String) async -> MenuReport.Situation {
        try? await Task.sleep(for: .milliseconds(400))
        var items: [String: MenuReport.Item] = [:], order: [String] = []
        func read(_ menu: NSMenu, _ path: String) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            for item in menu.items {
                order.append(path + (item.isSeparatorItem ? "-" : item.title))
                guard !item.isSeparatorItem else { continue }
                items[path + item.title] = .init(isEnabled: item.isEnabled, isChecked: item.state == .on,
                                                 shortcut: "\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent)")
                // Not Louppe's own: these list the Mac's services, windows and apps.
                if let submenu = item.submenu, submenu !== NSApp.servicesMenu, submenu !== NSApp.windowsMenu,
                   item.title != L10n.text("Open With") { read(submenu, path + item.title + " > ") }
            }
        }
        var closed: [String: MenuReport.Item] = [:]
        if let menu = NSApp.mainMenu {
            read(menu, "")
            closed = items
            (items, order) = ([:], [])
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
            // The main loop turns before anyone can move on to another menu.
            try? await Task.sleep(for: .milliseconds(50))
            read(menu, "")
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        }
        return .init(name: name, sceneUpdates: sceneUpdates, menuUpdates: menuUpdates,
                     windows: NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.map(\.title), order: order, items: items, closed: closed)
    }

    private static func choose(_ title: String, in menuTitle: String) {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == menuTitle })?.submenu,
              let index = menu.items.firstIndex(where: { $0.title == title }) else { return }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        menu.performActionForItem(at: index)
    }

    private static func menus(_ store: SessionStore) async throws -> Data {
        var report = MenuReport()
        func record(_ name: String) async { report.situations.append(await situation(name)) }
        store.viewMode = .gallery
        await record("gallery")
        for _ in 0..<5 {
            store.goNext()
            try? await Task.sleep(for: .milliseconds(100))
        }
        await record("five steps")
        store.rate(.yes)
        await record("marked")
        store.undo()
        await record("undone")
        store.viewMode = .grid
        await record("grid")
        store.toggleSelection(of: 1)
        store.toggleSelection(of: 2)
        await record("selected")
        store.clearSelection()
        store.viewMode = .gallery
        await record("gallery again")
        // The menu item's own click, first undone in the same turn.
        let clipping = L10n.text("Clipping Overlay"), view = L10n.text("View")
        choose(clipping, in: view)
        store.toggleClippingWarnings()
        await record("overlay on and off at once")
        choose(L10n.text("Grid"), in: view)
        store.viewMode = .gallery
        await record("Grid and back at once")
        choose(clipping, in: view)
        await record("overlay on")
        choose(clipping, in: view)
        store.presentCleanUpProgressForTesting(.init(action: .movingToTrash, done: 1, total: 3))
        await record("cleaning up")
        store.presentCleanUpProgressForTesting(nil)
        await record("cleaned up")
        store.presentCleanUpProgressForTesting(.init(action: .movingToTrash, done: 1, total: 3))
        store.presentCleanUpProgressForTesting(nil)
        await record("cleaned up at once")
        // One value alone, changed by its key: no other change builds the menus with it.
        store.toggleClippingWarnings()
        await record("overlay by key")
        return try JSONEncoder().encode(report)
    }
}
#endif
