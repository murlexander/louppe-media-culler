import SwiftUI
import UIKit

/// What a finger does on the strip or the photo, as a flow hears of it.
enum Stroke {
    /// With the width of the strip, or 0 on the photo.
    case began(CGPoint, width: CGFloat)
    case moved(CGPoint)
    /// A tap is told apart by the side it was on: -1 left, 1 right.
    case ended(tap: Int?)
    /// A second finger, a turned phone or an interruption. Nothing is marked.
    case cancelled
}

/// The strip under the photo: a tick for every photo in its mark's colour, and the one in view
/// in the middle. The thumb slides along it to flick, and pushes up or down to mark.
struct Rail: View {
    let viewer: Viewer
    let decisions: Decisions
    let stroke: (Stroke) -> Void
    /// For VoiceOver, which reads the strip as one element.
    let step: (Int) -> Void

    private static let spacing: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            let place = viewer.place, count = viewer.count, middle = size.width / 2, y = size.height / 2
            let reach = Int(middle / Self.spacing)
            for offset in -reach...reach {
                let index = place + offset, x = middle + CGFloat(offset) * Self.spacing
                guard index >= -1, index <= count else { continue }
                // Where the list ends there is a bar, and nothing beyond it.
                if index == -1 || index == count {
                    context.fill(Path(CGRect(x: x - 1, y: y - 15, width: 2, height: 30)), with: .color(.white.opacity(0.5)))
                    continue
                }
                let decision = decisions[viewer.id(at: index)], isHere = offset == 0
                let color: Color = decision == .yes ? .yes : decision == .no ? .no : .white.opacity(isHere ? 1 : 0.4)
                let height: CGFloat = isHere ? 30 : decision == nil ? 10 : 16, width: CGFloat = isHere ? 6 : 4
                context.fill(Path(roundedRect: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), cornerRadius: width / 2), with: .color(color))
                if isHere, decision != nil {
                    context.stroke(Path(roundedRect: CGRect(x: x - 6, y: y - 18, width: 12, height: 36), cornerRadius: 6), with: .color(.white), lineWidth: 1.5)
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
}

/// Hears one finger on the strip, with every position it takes.
private struct RailPad: UIViewRepresentable {
    let stroke: (Stroke) -> Void

    func makeUIView(context: Context) -> PadView { PadView() }
    func updateUIView(_ view: PadView, context: Context) { view.stroke = stroke }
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

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A second finger ends it without a mark, as it does for the hold in the grid.
        if finger != nil { finger = nil; return stroke(.cancelled) }
        guard let touch = touches.first, event?.allTouches?.count == 1 else { return }
        finger = touch
        start = touch.location(in: self)
        began = touch.timestamp
        strayed = false
        stroke(.began(start, width: bounds.width))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        let point = finger.location(in: self)
        if hypot(point.x - start.x, point.y - start.y) > FlowTouch.slop { strayed = true }
        stroke(.moved(point))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let finger, touches.contains(finger) else { return }
        self.finger = nil
        let isTap = !strayed && finger.timestamp - began < 0.5
        stroke(.ended(tap: isTap ? (start.x < bounds.midX ? -1 : 1) : nil))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard finger != nil else { return }
        finger = nil
        stroke(.cancelled)
    }
}
