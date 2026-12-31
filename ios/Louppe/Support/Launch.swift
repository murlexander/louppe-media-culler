import UIKit

/// The two moments that everything at the start waits for: he opened the app, and the first frame is on the screen.
@MainActor enum Launch {
    /// Before the first unlock after a restart, files, defaults and the permission for Photos can't be read, and the latter
    /// two look as if nothing had ever been there. iOS may run the app then, ahead of the time when he opens it. The file of
    /// the defaults tells: one that is there and can't be opened is locked, and without one nothing was ever saved.
    private nonisolated static var isLocked: Bool {
        guard let app = Bundle.main.bundleIdentifier else { return false }
        let file = open(URL.libraryDirectory.appending(path: "Preferences/\(app).plist").path, O_RDONLY)
        if file >= 0 { close(file) }
        return file < 0 && errno != ENOENT
    }

    /// Runs this once everything can be read: here and now, unless he has not unlocked the device since it was switched on.
    static func whenOpened(_ begin: @escaping @MainActor () -> Void) {
        guard isLocked else { return begin() }
        var isOpen = false
        func open() {
            guard !isOpen else { return }
            isOpen = true
            begin()
        }
        // It comes before the first screen is made.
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
