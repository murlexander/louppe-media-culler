import SwiftUI
import UIKit

/// What a finger does on the strip or the photo, as a flow hears of it.
enum Stroke {
    /// With the width of the strip, or 0 on the photo, and the room under the finger down to the
    /// edge of the screen.
    case began(CGPoint, width: CGFloat, room: CGFloat)
    /// With the speed to the right in points a second, where it is known.
    case moved(CGPoint, speed: CGFloat?)
    /// A tap is told apart by the side it was on: -1 left, 1 right.
    case ended(tap: Int?)
    /// A second finger, a turned phone or an interruption. Nothing is marked.
    case cancelled
}

/// The strip under the photo: a tick for every photo, and the one in view in the middle. A Yes
/// stands above the line and a No hangs below it, each in its colour. The thumb slides along the
/// strip to flick, and the ticks follow it. A push up or down marks.
struct Rail: View {
    let viewer: Viewer
    let decisions: Decisions
    let stroke: (Stroke) -> Void
    /// For VoiceOver, which reads the strip as one element.
    let step: (Int) -> Void

    private static let spacing: CGFloat = 12
    /// The ticks spread no wider than this, on an iPad too. The touch takes the whole width.
    static let widest: CGFloat = 560

    var body: some View {
        Canvas { context, size in
            let place = viewer.place, count = viewer.count, middle = size.width / 2, y = size.height / 2
            let reach = Int(min(middle, Self.widest / 2) / Self.spacing)
            let line = CGRect(x: middle - CGFloat(reach) * Self.spacing, y: y - 0.5, width: CGFloat(2 * reach) * Self.spacing, height: 1)
            context.fill(Path(line), with: .color(.white.opacity(0.18)))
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
        .overlay { RailPad(stroke: stroke) }
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel("Photos")
        .accessibilityValue("\(viewer.place + 1) of \(viewer.count), \(decisions[viewer.photo.id].name)")
        .accessibilityHint("Swipe up or down with one finger to go through the photos")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
        .accessibilityIdentifier("rail")
    }

    /// Where the tick of a photo is drawn around the line at `y`: a Yes above it, a No below it,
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
    let stroke: (Stroke) -> Void

    func makeUIView(context: Context) -> PadView { PadView() }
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    func end() {
        guard finger != nil else { return }
        finger = nil
        stroke(.cancelled)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A second finger ends it without a mark, as it does for the hold in the grid.
        if finger != nil { return end() }
        guard let touch = touches.first, event?.allTouches?.count == 1 else { return }
        finger = touch
        start = touch.location(in: self)
        began = touch.timestamp
        strayed = false
        let room = window.map { $0.bounds.maxY - touch.location(in: $0).y } ?? .infinity
        stroke(.began(start, width: bounds.width, room: room))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        let point = finger.location(in: self)
        if hypot(point.x - start.x, point.y - start.y) > FlowTouch.slop { strayed = true }
        stroke(.moved(point, speed: nil))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        let isTap = !strayed && finger.timestamp - began < 0.5
        stroke(.ended(tap: isTap ? (start.x < bounds.midX ? -1 : 1) : nil))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { end() }
}

/// How many fingers are on the screen, wherever they are, and word of each one that joins another.
@MainActor final class FingerCount {
    private(set) var down = 0
    /// One more finger came down while another was there.
    var joined: () -> Void = {}

    fileprivate func count(_ event: UIEvent, isNew: Bool) {
        down = event.allTouches?.count { $0.phase != .ended && $0.phase != .cancelled } ?? 0
        if isNew, down > 1 { joined() }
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

private final class FingerWatch: UIGestureRecognizer {
    private let fingers: FingerCount

    init(fingers: FingerCount) {
        self.fingers = fingers
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { fingers.count(event, isNew: true) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(event) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func lifted(_ event: UIEvent) {
        fingers.count(event, isNew: false)
        if fingers.down == 0 { state = .failed }
    }
}
