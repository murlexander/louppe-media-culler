import UIKit

/// Keeps the screen on while something needs it.
@MainActor enum Awake {
    private static var reasons: Set<String> = []

    static func keep(_ reason: String, _ isOn: Bool) {
        if isOn { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}

/// Whether the app is at the front, and a little time to finish when it no longer is.
@MainActor final class Foreground {
    static let shared = Foreground()

    /// How often the app has gone to the background.
    private(set) var pauses = 0
    private(set) var isActive = UIApplication.shared.applicationState != .background
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Nothing lies over the app and it is not on its way out. On the way out iOS waits for the main
    /// thread, which may need a lock that a question to Photos holds. After ten seconds it ends the app.
    /// So nothing that can wait asks Photos from the moment he begins to leave.
    private(set) var isInUse = UIApplication.shared.applicationState == .active
    private var untilUse: [CheckedContinuation<Void, Never>] = []

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.isInUse = false }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.isInUse = true
                let waiting = self.untilUse
                self.untilUse = []
                for one in waiting { one.resume() }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.isActive = false; self.pauses += 1 }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.isActive = true
                let waiting = self.waiting
                self.waiting = []
                for one in waiting { one.resume() }
            }
        }
    }

    func wait() async {
        if !isActive { await withCheckedContinuation { waiting.append($0) } }
    }

    /// Returns when the app is in use.
    func waitForUse() async {
        while !isInUse { await withCheckedContinuation { untilUse.append($0) } }
    }

    /// When the grid last moved, or another photo came into view.
    var moved = ContinuousClock.now - pause
    /// Longer than the time between two flicks or two swipes.
    private static let pause = Duration.milliseconds(400)

    /// Returns when nothing has moved for a moment.
    func waitForRest() async {
        while !Task.isCancelled {
            let left = Self.pause - (.now - moved)
            guard left > .zero else { return }
            try? await Task.sleep(for: left)
        }
    }

    /// For work that nobody waits for. It would otherwise take Photos and the processor from the pictures that
    /// are coming into view.
    func waitForUseAtRest() async {
        repeat {
            await waitForUse()
            await waitForRest()
        } while !isInUse && !Task.isCancelled
    }

    /// Repeats what failed only because the app had left the front, where cards give no answers.
    func unpaused<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        while true {
            let before = pauses
            do { return try await work() } catch {
                if pauses == before || error is CancellationError || (error as? CardError) == .disconnected { throw error }
                await wait()
            }
        }
    }

    /// The shot underway may finish after the app has left the front.
    final class Time { var task = UIBackgroundTaskIdentifier.invalid }

    func begin() -> Time {
        let time = Time()
        time.task = UIApplication.shared.beginBackgroundTask(withName: "Import") { [weak self] in self?.release(time) }
        return time
    }

    func end(_ time: Time) { release(time) }

    private func release(_ time: Time) {
        guard time.task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(time.task)
        time.task = .invalid
    }
}
