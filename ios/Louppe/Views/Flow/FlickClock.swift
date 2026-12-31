#if DEBUG
import SwiftUI
import UIKit

/// For tests and recordings, and not part of the app that is installed. `POCKET_FLICK_LOG` names a
/// file that gets one line for every picture shown: the time from the touch that asked for it
/// until the picture was set, and until the frame that carries it. `POCKET_TOUCHES` draws a dot
/// under every finger, so that a screen recording shows what the thumb did.
@MainActor enum FlickClock {
    private static let path = ProcessInfo.processInfo.environment["POCKET_FLICK_LOG"]
    static let showsTouches = ProcessInfo.processInfo.environment["POCKET_TOUCHES"] != nil
    static var isOn: Bool { path != nil || showsTouches }

    /// When the latest touch event happened, on the clock that counts from the device's start.
    static var touched: TimeInterval = 0
    private static var asked: [String: TimeInterval] = [:]
    private static var askedClose: [String: TimeInterval] = [:]
    private static var waiting: [(what: String, id: String, touched: TimeInterval, set: TimeInterval)] = []
    private static var lines: [String] = []
    private static var saidMotion = false
    private static let frames = Frames()
    private static let writing = DispatchQueue(label: "flick log")
    private static let pulse = Pulse()

    /// A picture of this photo was put in view. `what` is zoomed, preview, tile or blank.
    static func showed(_ id: String, _ what: String) {
        guard path != nil, touched > 0 else { return }
        pulse.start()
        // Once, so that a run with Reduce Motion can show that the app saw the setting.
        if !saidMotion { lines.append("motion=\(UIAccessibility.isReduceMotionEnabled ? "reduced" : "full")") }
        saidMotion = true
        asked[id] = touched
        askedClose[id] = what == "zoomed" ? nil : touched
        waiting.append((what, id, touched, ProcessInfo.processInfo.systemUptime))
        frames.next()
    }

    /// The sharp picture came after a rougher one.
    static func sharpened(_ id: String) {
        guard path != nil, let touched = asked.removeValue(forKey: id) else { return }
        waiting.append(("sharp", id, touched, ProcessInfo.processInfo.systemUptime))
        frames.next()
    }

    /// Zoomed in, the large picture came after a smaller one.
    static func closeUp(_ id: String) {
        guard path != nil, let touched = askedClose.removeValue(forKey: id) else { return }
        waiting.append(("close", id, touched, ProcessInfo.processInfo.systemUptime))
        frames.next()
    }

    /// How many large pictures are kept or being read for looking closely.
    static func kept(_ count: Int) {
        guard path != nil else { return }
        lines.append("kept=\(count)")
        write()
    }

    fileprivate static func frame(at time: TimeInterval) {
        guard path != nil else { return }
        for entry in waiting {
            lines.append(String(format: "%@ set=%.1f frame=%.1f at=%.2f %@", entry.what, (entry.set - entry.touched) * 1000, (time - entry.touched) * 1000, entry.set, String(entry.id.suffix(12))))
        }
        waiting = []
        write()
    }

    /// A photo began to open from the grid or to go back to it, and came to rest. One line for each, with how long
    /// it took and the longest wait between two frames meanwhile.
    private static var spans: [String: (began: TimeInterval, last: TimeInterval, longest: TimeInterval, frames: Int, stood: TimeInterval?)] = [:]
    private static var stands: [String: () -> Bool] = [:]
    private static let beat = Beat()

    /// `stands` is asked at every frame whether the photo has come to stand where it belongs, to the eye.
    static func began(_ what: String, stands: (() -> Bool)? = nil) {
        guard path != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        spans[what] = (now, now, 0, 0, nil)
        self.stands[what] = stands
        beat.start()
    }

    static func ended(_ what: String, _ how: String = "") {
        guard path != nil, let span = spans.removeValue(forKey: what) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        stands[what] = nil
        lines.append(String(format: "%@ took=%.1f stood=%.1f longest=%.1f frames=%d %@", what, (now - span.began) * 1000, ((span.stood ?? now) - span.began) * 1000, max(span.longest, now - span.last) * 1000, span.frames, how))
        write()
    }

    fileprivate static func beat(at now: TimeInterval) -> Bool {
        for (what, span) in spans { spans[what] = (span.began, now, max(span.longest, now - span.last), span.frames + 1, span.stood ?? (stands[what]?() == true ? now : nil)) }
        return !spans.isEmpty
    }

    /// The main thread answered this late: a line of its own, to tell a busy app from a late frame.
    fileprivate static func late(_ time: TimeInterval, at now: TimeInterval) {
        lines.append(String(format: "late=%.1f at=%.2f", time * 1000, now))
        write()
    }

    private static func write() {
        guard let path else { return }
        let text = lines.joined(separator: "\n")
        // Not on the main thread, which is what is being timed.
        writing.async { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    /// Asks the main thread for an answer a hundred times a second.
    private final class Pulse: @unchecked Sendable {
        private var isOn = false

        @MainActor func start() {
            guard !isOn else { return }
            isOn = true
            Thread.detachNewThread {
                while true {
                    let asked = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async {
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - asked > 0.1 { FlickClock.late(now - asked, at: now) }
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
        }
    }

    /// Hears of every frame while something is timed.
    private final class Beat: NSObject {
        private var link: CADisplayLink?

        func start() {
            guard link == nil else { return }
            link = CADisplayLink(target: self, selector: #selector(fired))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link?.add(to: .main, forMode: .common)
        }

        @objc private func fired(_ link: CADisplayLink) {
            let goesOn = MainActor.assumeIsolated { FlickClock.beat(at: ProcessInfo.processInfo.systemUptime) }
            if !goesOn { link.invalidate(); self.link = nil }
        }
    }

    private final class Frames: NSObject {
        private var link: CADisplayLink?

        func next() {
            guard link == nil else { return }
            link = CADisplayLink(target: self, selector: #selector(fired))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func fired(_ link: CADisplayLink) {
            let time = link.targetTimestamp
            link.invalidate()
            self.link = nil
            MainActor.assumeIsolated { FlickClock.frame(at: time) }
        }
    }
}

/// Sees every touch in the window without taking any.
private final class TouchWatch: UIGestureRecognizer {
    private var dots: [ObjectIdentifier: CALayer] = [:]

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { note(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { note(touches, lifted: true); finish(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { note(touches, lifted: true); finish(event) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func finish(_ event: UIEvent) {
        if event.allTouches?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) != false { state = .failed }
    }

    private func note(_ touches: Set<UITouch>, lifted: Bool = false) {
        for touch in touches {
            FlickClock.touched = max(FlickClock.touched, touch.timestamp)
            guard FlickClock.showsTouches, let view else { continue }
            let key = ObjectIdentifier(touch)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let dot = dots[key] ?? {
                let dot = CALayer()
                dot.bounds = CGRect(x: 0, y: 0, width: 46, height: 46)
                dot.cornerRadius = 23
                dot.backgroundColor = UIColor.white.withAlphaComponent(0.45).cgColor
                dot.borderColor = UIColor.white.cgColor
                dot.borderWidth = 2
                dot.zPosition = 10_000
                view.layer.addSublayer(dot)
                dots[key] = dot
                return dot
            }()
            dot.position = touch.location(in: view)
            CATransaction.commit()
            if lifted {
                dots[key] = nil
                let fade = CABasicAnimation(keyPath: "opacity")
                (fade.fromValue, fade.toValue, fade.duration) = (1, 0, 0.3)
                dot.opacity = 0
                dot.add(fade, forKey: "fade")
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    dot.removeFromSuperlayer()
                }
            }
        }
    }
}

/// Puts the watch on the window of the screen it is part of.
struct TouchWatching: UIViewRepresentable {
    func makeUIView(context: Context) -> WatchView { WatchView() }
    func updateUIView(_ view: WatchView, context: Context) {}

    final class WatchView: UIView {
        private static weak var watched: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, window !== Self.watched else { return }
            Self.watched = window
            let watch = TouchWatch()
            watch.cancelsTouchesInView = false
            watch.delaysTouchesEnded = false
            window.addGestureRecognizer(watch)
        }
    }
}
#endif
