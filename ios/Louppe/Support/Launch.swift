import UIKit

/// The two moments that everything at the start waits for: he opened the app, and the first frame is on the screen.
@MainActor enum Launch {
    /// iOS made the process ahead of time, for when he opens the app. That may be hours before, with the device locked
    /// or not unlocked since it was switched on. Files, defaults and the permission for Photos then can't be read, and
    /// the latter two look as if nothing had ever been there.
    nonisolated static let isAhead = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"

    /// Runs this once he has opened the app and everything can be read: here and now, unless the process is ahead.
    static func whenOpened(_ begin: @escaping @MainActor () -> Void) {
        guard isAhead else { return begin() }
        var isOpen = false
        func open() {
            guard !isOpen else { return }
            isOpen = true
            begin()
        }
        // iOS holds the process before this point, and it comes before the first screen is made.
        once(UIApplication.didFinishLaunchingNotification) { if UIApplication.shared.isProtectedDataAvailable { open() } }
        // Nobody can use an app on a device that is locked.
        once(UIApplication.didBecomeActiveNotification, open)
    }

    private static func once(_ name: Notification.Name, _ act: @escaping @MainActor () -> Void) { ears.append(Ear(name, act)) }
    private static var ears: [Ear] = []

    /// Hears of something once.
    @MainActor private final class Ear: NSObject {
        private var act: (@MainActor () -> Void)?

        init(_ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
            self.act = act
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(heard), name: name, object: nil)
        }

        @objc private func heard() {
            let act = act
            self.act = nil
            act?()
        }
    }

    private static var isDrawn = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []
    private static var beat: Beat?

    /// Returns once the first frame is on the screen.
    static func firstFrame() async { if !isDrawn { await withCheckedContinuation { waiting.append($0) } } }

    /// The first screen has been laid out. It is sent off as this turn of the main thread ends, so by the second beat
    /// of the display it is there.
    static func drew() { if !isDrawn, beat == nil { beat = Beat() } }

    @MainActor private final class Beat: NSObject {
        private var count = 0, link: CADisplayLink?

        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() {
            count += 1
            guard count == 2 else { return }
            link?.invalidate()
            isDrawn = true
            let all = waiting
            (waiting, beat) = ([], nil)
            for one in all { one.resume() }
        }
    }
}
