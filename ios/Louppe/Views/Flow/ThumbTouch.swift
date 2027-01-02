import SwiftUI
import UIKit

/// What one finger does in the viewer, wherever it landed.
enum Stroke {
    /// On the strip or the photo, with the width of what it landed on, and the room over and under the
    /// finger up to the edges of the screen. Places count from the left edge of that ground and from the top of
    /// the window.
    case began(CGPoint, on: FlowTouch.Place, width: CGFloat, above: CGFloat, below: CGFloat)
    /// With the speed to the right in points a second, where it is known.
    case moved(CGPoint, speed: CGFloat?, time: TimeInterval)
    /// A tap on the strip is told apart by the side it was on: -1 left, 1 right. `falling` is the speed downwards,
    /// `across` the one to the right.
    case ended(tap: Int?, falling: CGFloat, across: CGFloat)
    /// A second finger, a turned phone or an interruption. Nothing is marked.
    case cancelled
    /// A tap by one of two thumbs that tap the strip in turn, on the side it was on. It only goes on or back.
    case tapped(Int)
}

/// A view that a finger can land on to go through the photos.
@MainActor protocol Ground: UIView {
    var place: FlowTouch.Place { get }
}

/// The strip, or the black around the photo. It stands behind the buttons and takes what they leave.
struct ThumbArea: UIViewRepresentable {
    let place: FlowTouch.Place

    func makeUIView(context: Context) -> AreaView { AreaView(place: place) }
    func updateUIView(_ view: AreaView, context: Context) {}
}

final class AreaView: UIView, Ground {
    let place: FlowTouch.Place

    init(place: FlowTouch.Place) {
        self.place = place
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Follows the one finger that means something, with every place it takes. It hears of the touches from
/// the window, always after the fingers were counted, and takes none away from the views.
@MainActor final class ThumbTouch {
    var stroke: (Stroke) -> Void = { _ in }
    let fingers: FingerCount
    private var finger: UITouch?
    private weak var ground: (any Ground)?
    private var start = CGPoint.zero
    private var began: TimeInterval = 0, last: TimeInterval = 0
    private var across = PaceMeter(0, time: 0), down = PaceMeter(0, time: 0)
    /// Where the finger was along the row in the last moments.
    private var trail: [(place: CGFloat, time: TimeInterval)] = []
    private var strayed = false
    /// The finger came down while another one was there. It can tap, and nothing else.
    private var onlyTaps = false

    init(fingers: FingerCount) { self.fingers = fingers }

    private static func ground(of touch: UITouch) -> (any Ground)? {
        var view = touch.view
        while let here = view {
            if let ground = here as? any Ground { return ground }
            view = here.superview
        }
        return nil
    }

    /// Where the finger is in the window, for what moves with it.
    var spot: CGPoint? { finger?.location(in: finger?.window) }

    private func place(_ touch: UITouch) -> CGPoint { CGPoint(x: touch.location(in: ground).x, y: touch.location(in: touch.window).y) }
    private var side: Int { start.x < (ground?.bounds.midX ?? 0) ? -1 : 1 }

    private func end() {
        guard finger != nil else { return }
        finger = nil
        if !onlyTaps { stroke(.cancelled) }
    }

    func landed(_ touches: Set<UITouch>, _ event: UIEvent) {
        // The other button of a mouse asks for a menu, and there is none here.
        guard !event.buttonMask.contains(.secondary) else { return end() }
        guard let touch = touches.first, let ground = Self.ground(of: touch) else { return }
        let others = event.allTouches?.filter { $0 !== touch && $0.phase != .ended && $0.phase != .cancelled && !fingers.isResting($0, at: touch.timestamp) } ?? []
        if let finger, others.contains(finger) {
            // A second finger ends the stroke without a mark.
            // Two thumbs that tap the strip in turn overlap, though: a finger that has only rested, and not
            // for long, has tapped, and the one that joins it is heard as a tap of its own.
            guard touches.count == 1, ground === self.ground, ground.place == .strip, !strayed, touch.timestamp - began < 0.5 else { return end() }
            let tapped = side
            end()
            stroke(.tapped(tapped))
        } else if touches.count > 1 || others.contains(where: { Self.ground(of: $0) !== ground || ground.place == .photo }) {
            // Two fingers at once, or one that was on the photo, are something else, such as a pinch.
            return
        }
        // A hand that holds an iPad has lain on the photo for a while. It gives way to the thumb.
        end()
        onlyTaps = !others.isEmpty
        (finger, self.ground) = (touch, ground)
        (began, last, strayed) = (touch.timestamp, touch.timestamp, false)
        start = place(touch)
        (across, down) = (PaceMeter(start.x, time: began), PaceMeter(start.y, time: began))
        trail = [(start.x, began)]
        guard !onlyTaps else { return }
        stroke(.began(start, on: ground.place, width: ground.bounds.width, above: start.y,
                      below: touch.window.map { $0.bounds.maxY - start.y } ?? .infinity))
    }

    func moved(_ touches: Set<UITouch>) {
        guard let finger, touches.contains(finger) else { return }
        let point = place(finger)
        last = finger.timestamp
        across.move(to: point.x, at: last)
        down.move(to: point.y, at: last)
        trail.removeAll { last - $0.time > 0.08 }
        trail.append((point.x, last))
        if hypot(point.x - start.x, point.y - start.y) > FlowTouch.slop { strayed = true }
        if !onlyTaps { stroke(.moved(point, speed: across.speed, time: last)) }
    }

    func lifted(_ touches: Set<UITouch>) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        let tap = ground?.place == .strip && !strayed && finger.timestamp - began < 0.5 ? side : nil
        // A finger that stopped before it lifts has no speed any more.
        let isMoving = finger.timestamp - last < PaceMeter.close
        if onlyTaps { if let tap { stroke(.tapped(tap)) } } else { stroke(.ended(tap: tap, falling: isMoving ? down.speed ?? 0 : 0, across: isMoving ? pace : 0)) }
    }

    /// The speed to the right as the finger lifts. Two reports close together would give a chance one, so it
    /// takes the last moments together.
    private var pace: CGFloat {
        guard let first = trail.first, let end = trail.last, end.time - first.time >= 0.02 else { return across.speed ?? 0 }
        return (end.place - first.place) / (end.time - first.time)
    }

    func cancelled(_ touches: Set<UITouch>) { if let finger, touches.contains(finger) { end() } }
}

/// How many fingers are on the screen, wherever they are, and word of each one that joins another.
/// A hand that holds an iPad often rests on the screen. A finger that has lain still for a while
/// belongs to it, and does not make a pinch of the push of another one.
@MainActor final class FingerCount {
    static let rest: TimeInterval = 0.3
    private(set) var down = 0
    /// Fingers that have left the place where they landed, if only by a little. A pinch moves two.
    private(set) var stirring = 0
    private var began: [ObjectIdentifier: (place: CGPoint, time: TimeInterval)] = [:]
    /// One more finger came down while another was there.
    var joined: () -> Void = {}
    /// A finger came down here in the window, at this time.
    var landed: (CGPoint, TimeInterval) -> Void = { _, _ in }

    fileprivate func count(_ event: UIEvent, isNew: Bool) {
        let all = (event.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
        began = began.filter { id, _ in all.contains { ObjectIdentifier($0) == id } }
        for touch in all where began[ObjectIdentifier(touch)] == nil { began[ObjectIdentifier(touch)] = (touch.location(in: touch.window), touch.timestamp) }
        down = all.count { !isResting($0, at: event.timestamp) }
        stirring = all.count { way($0) > 3 }
        if isNew, all.count > 1 { joined() }
    }

    private func way(_ touch: UITouch) -> CGFloat {
        guard let first = began[ObjectIdentifier(touch)]?.place else { return 0 }
        let now = touch.location(in: touch.window)
        return hypot(now.x - first.x, now.y - first.y)
    }

    func isResting(_ touch: UITouch, at time: TimeInterval) -> Bool {
        guard let first = began[ObjectIdentifier(touch)] else { return false }
        return time - first.time > Self.rest && way(touch) < FlowTouch.slop
    }
}

/// Sees every touch in the window of the screen it is part of, and takes none.
struct FingerWatching: UIViewRepresentable {
    let fingers: FingerCount
    /// In the viewer, the finger that goes through the photos.
    var thumb: ThumbTouch?

    func makeUIView(context: Context) -> WatchView { WatchView(fingers: fingers, thumb: thumb) }
    func updateUIView(_ view: WatchView, context: Context) {}

    final class WatchView: UIView {
        private let watch: FingerWatch

        init(fingers: FingerCount, thumb: ThumbTouch? = nil) {
            watch = FingerWatch(fingers: fingers, thumb: thumb)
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

private final class FingerWatch: UIGestureRecognizer {
    private let fingers: FingerCount
    private let thumb: ThumbTouch?

    init(fingers: FingerCount, thumb: ThumbTouch?) {
        (self.fingers, self.thumb) = (fingers, thumb)
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { fingers.landed(touch.location(in: touch.window), touch.timestamp) }
        fingers.count(event, isNew: true)
        thumb?.landed(touches, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.count(event, isNew: false)
        // A hand that lay still has set off: this is a pinch after all.
        if thumb != nil, fingers.down > 1 { fingers.joined() }
        thumb?.moved(touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        thumb?.lifted(touches)
        gone(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        thumb?.cancelled(touches)
        gone(event)
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func gone(_ event: UIEvent) {
        fingers.count(event, isNew: false)
        if event.allTouches?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) != false { state = .failed }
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
