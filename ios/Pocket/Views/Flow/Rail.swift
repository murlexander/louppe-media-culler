import SwiftUI
import UIKit

/// What a finger does on the strip or the photo, as a flow hears of it.
enum Stroke {
    /// With the width of the strip, or 0 on the photo, and the room under the finger down to the
    /// edge of the screen.
    case began(CGPoint, width: CGFloat, room: CGFloat)
    /// With the speed to the right in points a second, and the time of the move, where they are known.
    case moved(CGPoint, speed: CGFloat?, time: TimeInterval?)
    /// A tap is told apart by the side it was on: -1 left, 1 right.
    case ended(tap: Int?)
    /// A second finger, a turned phone or an interruption. Nothing is marked.
    case cancelled
    /// A tap by one of two thumbs that tap in turn, on the side it was on. It only goes on or back.
    case tapped(Int)
}

/// The strip under the photo: a tick for every photo, and the one in view in the middle. A Yes
/// stands higher and a No hangs lower, each in its colour. The thumb slides along the
/// strip to flick, and the ticks follow it. A push up or down from where it landed marks.
struct Rail: View {
    let viewer: Viewer
    let decisions: Decisions
    let fingers: FingerCount
    let stroke: (Stroke) -> Void
    /// For VoiceOver, which reads the strip as one element.
    let step: (Int) -> Void

    private static let spacing: CGFloat = 12
    /// How far it may reach down under the ticks, to hear a thumb that lands there when it works without
    /// looking. Above the ticks the photo hears it.
    static let under: CGFloat = 32
    /// Room for the tick of the photo in view with the line around it.
    static let height: CGFloat = 48
    /// The ticks spread no wider than this, on an iPad too. The touch takes the whole width.
    static let widest: CGFloat = 560

    var body: some View {
        RailPad(fingers: fingers, stroke: stroke).overlay(alignment: .top) { ticks.frame(height: Self.height) }
    }

    private var ticks: some View {
        Canvas { context, size in
            let place = viewer.place, count = viewer.count, middle = size.width / 2, y = size.height / 2
            let reach = Int(min(middle, Self.widest / 2) / Self.spacing)
            for offset in -reach...reach {
                let index = place + offset, x = middle + CGFloat(offset) * Self.spacing
                guard index >= -1, index <= count else { continue }
                // Where the list ends there is a bar, and nothing beyond it.
                if index == -1 || index == count {
                    context.fill(Path(CGRect(x: x - 1, y: y - 15, width: 2, height: 30)), with: .color(.white.opacity(0.5)))
                    continue
                }
                let decision = decisions[viewer.id(at: index)], isHere = offset == 0
                let tick = Self.tick(decision, isHere: isHere, x: x, y: y)
                let color: Color = decision == .yes ? .yes : decision == .no ? .no : .white.opacity(isHere ? 1 : 0.4)
                context.fill(Path(roundedRect: tick, cornerRadius: tick.width / 2), with: .color(color))
                if isHere, decision != nil {
                    context.stroke(Path(roundedRect: CGRect(x: x - 7, y: y - 23, width: 14, height: 46), cornerRadius: 7), with: .color(.white), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Photos")
        .accessibilityValue("\(viewer.place + 1) of \(viewer.count), \(decisions[viewer.photo.id].name)")
        .accessibilityHint("Swipe up or down with one finger to go through the photos")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
        .accessibilityIdentifier("rail")
    }

    /// Where the tick of a photo is drawn around the middle at `y`: a Yes above it, a No below it,
    /// and a photo without a mark across it.
    nonisolated static func tick(_ decision: Decision?, isHere: Bool, x: CGFloat, y: CGFloat) -> CGRect {
        let width: CGFloat = isHere ? 6 : 4, marked: CGFloat = isHere ? 21 : 14, open: CGFloat = isHere ? 30 : 10
        switch decision {
        case .yes: return CGRect(x: x - width / 2, y: y - marked, width: width, height: marked)
        case .no: return CGRect(x: x - width / 2, y: y, width: width, height: marked)
        case nil: return CGRect(x: x - width / 2, y: y - open / 2, width: width, height: open)
        }
    }
}

/// Hears one finger on the strip, with every position it takes.
private struct RailPad: UIViewRepresentable {
    let fingers: FingerCount
    let stroke: (Stroke) -> Void

    func makeUIView(context: Context) -> PadView { PadView(fingers: fingers) }
    func updateUIView(_ view: PadView, context: Context) { view.stroke = stroke }
    /// A turned phone builds the strip anew. The finger that was on the old one marks nothing.
    static func dismantleUIView(_ view: PadView, coordinator: ()) { view.end() }
}

final class PadView: UIView {
    var stroke: (Stroke) -> Void = { _ in }
    private var finger: UITouch?
    private var start = CGPoint.zero
    private var began: TimeInterval = 0
    private var strayed = false
    /// The finger came down while another one was there. It can tap, and nothing else.
    private var onlyTaps = false
    private let fingers: FingerCount

    init(fingers: FingerCount) {
        self.fingers = fingers
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    func end() {
        guard finger != nil else { return }
        finger = nil
        if !onlyTaps { stroke(.cancelled) }
    }

    private var side: Int { start.x < bounds.midX ? -1 : 1 }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let others = event?.allTouches?.filter { $0 !== touch && $0.phase != .ended && $0.phase != .cancelled && !fingers.isResting($0, at: touch.timestamp) } ?? []
        if finger != nil {
            // A second finger ends the stroke without a mark, as it does for the hold in the grid.
            // Two thumbs that tap in turn overlap, though: a finger that has only rested, and not
            // for long, has tapped, and the one that joins it is heard as a tap of its own.
            guard !strayed, touch.timestamp - began < 0.5 else { return end() }
            let tapped = side
            end()
            stroke(.tapped(tapped))
        } else if touches.count > 1 || others.contains(where: { $0.view !== self }) {
            // Two fingers at once, or one on the photo, are something else, such as a pinch.
            return
        }
        onlyTaps = !others.isEmpty
        finger = touch
        start = touch.location(in: self)
        began = touch.timestamp
        strayed = false
        let room = window.map { $0.bounds.maxY - touch.location(in: $0).y } ?? .infinity
        if !onlyTaps { stroke(.began(start, width: bounds.width, room: room)) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        let point = finger.location(in: self)
        if hypot(point.x - start.x, point.y - start.y) > FlowTouch.slop { strayed = true }
        if !onlyTaps { stroke(.moved(point, speed: nil, time: finger.timestamp)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        let isTap = !strayed && finger.timestamp - began < 0.5
        if onlyTaps { if isTap { stroke(.tapped(side)) } } else { stroke(.ended(tap: isTap ? side : nil)) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { end() }
}

/// How many fingers are on the screen, wherever they are, and word of each one that joins another.
/// A hand that holds an iPad often rests on the screen. A finger that has lain still for a while
/// belongs to it, and does not make a pinch of the push of another one.
@MainActor final class FingerCount {
    static let rest: TimeInterval = 0.3
    private(set) var down = 0
    private var began: [ObjectIdentifier: (place: CGPoint, time: TimeInterval)] = [:]
    /// One more finger came down while another was there.
    var joined: () -> Void = {}
    /// A finger came down here in the window, at this time.
    var landed: (CGPoint, TimeInterval) -> Void = { _, _ in }

    fileprivate func count(_ event: UIEvent, isNew: Bool) {
        let all = (event.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
        began = began.filter { id, _ in all.contains { ObjectIdentifier($0) == id } }
        for touch in all where began[ObjectIdentifier(touch)] == nil { began[ObjectIdentifier(touch)] = (touch.location(in: nil), touch.timestamp) }
        down = all.count { !isResting($0, at: event.timestamp) }
        if isNew, all.count > 1 { joined() }
    }

    func isResting(_ touch: UITouch, at time: TimeInterval) -> Bool {
        guard let first = began[ObjectIdentifier(touch)] else { return false }
        let now = touch.location(in: nil)
        return time - first.time > Self.rest && hypot(now.x - first.place.x, now.y - first.place.y) < FlowTouch.slop
    }
}

/// Sees every touch in the window of the screen it is part of, and takes none.
struct FingerWatching: UIViewRepresentable {
    let fingers: FingerCount

    func makeUIView(context: Context) -> WatchView { WatchView(fingers: fingers) }
    func updateUIView(_ view: WatchView, context: Context) {}

    final class WatchView: UIView {
        private let watch: FingerWatch

        init(fingers: FingerCount) {
            watch = FingerWatch(fingers: fingers)
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError() }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            self.window?.removeGestureRecognizer(watch)
            window?.addGestureRecognizer(watch)
        }
    }
}

/// Hears when the screen turns, also when its shape stays the same, as from one side to the other.
struct TurnWatching: UIViewControllerRepresentable {
    let turned: () -> Void

    func makeUIViewController(context: Context) -> Watcher { Watcher() }
    func updateUIViewController(_ controller: Watcher, context: Context) { controller.turned = turned }

    final class Watcher: UIViewController {
        var turned: () -> Void = {}

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            // The finger is now over another part of the screen, and means nothing by it.
            turned()
            super.viewWillTransition(to: size, with: coordinator)
        }
    }
}

private final class FingerWatch: UIGestureRecognizer {
    private let fingers: FingerCount

    init(fingers: FingerCount) {
        self.fingers = fingers
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { fingers.landed(touch.location(in: nil), touch.timestamp) }
        fingers.count(event, isNew: true)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { fingers.count(event, isNew: false) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func lifted(_ event: UIEvent) {
        fingers.count(event, isNew: false)
        if event.allTouches?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) != false { state = .failed }
    }
}
