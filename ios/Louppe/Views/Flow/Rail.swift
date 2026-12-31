import SwiftUI

/// The strip under the photo: a thumb wheel with a tick for every photo, and the one in view in the middle. A Yes
/// stands higher and a No hangs lower, each in its colour. The thumb turns the wheel, and a long flick lets it run on.
/// A push up or down from where the thumb landed marks.
struct Rail: View {
    let viewer: Viewer
    let decisions: Decisions
    let spin: Spin
    /// The wheel is no wider than this, on an iPad too. The touch takes the whole width.
    var widest: CGFloat = 560
    /// For VoiceOver, which reads the strip as one element.
    let step: (Int) -> Void

    var body: some View {
        WheelFace(viewer: viewer, decisions: decisions, spin: spin, widest: widest)
            .allowsHitTesting(false)
            .frame(height: 48)
            .background { ThumbArea(place: .strip) }
            .accessibilityElement()
            .accessibilityLabel("Photos")
            .accessibilityValue("\(viewer.place + 1) of \(viewer.count), \(decisions[viewer.photo.id].name)")
            .accessibilityHint("Swipe up or down with one finger to go through the photos")
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
            .accessibilityIdentifier("rail")
    }
}

/// A wheel seen from the front, by nothing but its ticks: wide apart in the middle, and rolling away at both
/// sides. Only this is drawn anew while it turns.
private struct WheelFace: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let viewer: Viewer
    let decisions: Decisions
    let spin: Spin
    let widest: CGFloat

    /// How much of the way from tick to tick the notch at each photo holds back.
    private static let notch = 0.6
    /// The last that is seen of the wheel at each side, in radians.
    private static let rim: CGFloat = 1.45
    /// How far the wheel falls away at its sides.
    private static let drop: CGFloat = 9.3

    var body: some View {
        let at = reduceMotion ? spin.at.rounded() : spin.at - Self.notch / (2 * .pi) * sin(2 * .pi * spin.at)
        let push = spin.push, verdict = viewer.verdict, here = viewer.place, count = viewer.count
        Canvas { context, size in
            let radius = min(size.width, widest) / 2, centre = CGPoint(x: size.width / 2, y: size.height / 2 - 1)
            let round = radius / sin(Self.rim), middle = viewer.lie(at)
            @MainActor func place(_ lie: Double) -> (x: CGFloat, y: CGFloat, face: CGFloat)? {
                let angle = CGFloat(lie - middle) * FlowTouch.pitch / round
                guard abs(angle) < Self.rim else { return nil }
                return (centre.x + round * sin(angle), centre.y + Self.drop * (1 - cos(angle)), cos(angle))
            }

            @MainActor func draw(_ index: Int) -> Bool {
                guard let spot = place(viewer.lie(index)) else { return false }
                let decision = decisions[viewer.id(at: index)], near = max(0, 1 - abs(CGFloat(Double(index) - at)))
                var (up, down) = Self.reach(decision, near), color: Color = decision == .yes ? .yes : decision == .no ? .no : .white
                if index == here, push != 0 {
                    let (toUp, toDown) = Self.reach(push > 0 ? .yes : .no, near), part = abs(push)
                    (up, down) = (up + (toUp - up) * part, down + (toDown - down) * part)
                    if let verdict { color = verdict == .yes ? .yes : .no }
                }
                let width = (4 + 2 * near) * (0.35 + 0.65 * spot.face), faint: CGFloat = decision == nil ? 0.42 : 0.8
                let tick = CGRect(x: spot.x - width / 2, y: spot.y - up, width: width, height: up + down)
                context.fill(Path(roundedRect: tick, cornerRadius: width / 2), with: .color(color.opacity((faint + (1 - faint) * near) * pow(spot.face, 0.8))))
                return true
            }
            let first = max(0, min(count - 1, Int(at.rounded())))
            for index in stride(from: first, through: 0, by: -1) { guard draw(index) else { break } }
            for index in (first + 1)..<max(first + 1, count) { guard draw(index) else { break } }
        }
    }

    /// How far a tick reaches above and below the middle line. `near` is 1 for the photo in the middle.
    private static func reach(_ decision: Decision?, _ near: CGFloat) -> (up: CGFloat, down: CGFloat) {
        let long = 14 + 7 * near, half = 5 + 10 * near
        return decision == .yes ? (long, 0) : decision == .no ? (0, long) : (half, half)
    }
}
