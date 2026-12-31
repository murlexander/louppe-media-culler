import SwiftUI
import UIKit

/// Which photo a press of Yes or No is about: the one on the screen when the finger came down. A
/// press goes on to the next photo, so the second of two quick ones could mark a photo that he has not
/// had before his eyes.
@MainActor final class Presses {
    /// A finger that comes down this soon after the photo changed was on its way before he saw the new one.
    static let frame: TimeInterval = 0.1
    private var inView: (id: String, since: TimeInterval)?
    /// The last fingers that came down, where, and the photo that each one saw.
    private var landed: [(place: CGPoint, id: String?)] = []
    /// When a finger last stopped the wheel, and whether the last finger that came down presses nothing because of it.
    private var stopped = -TimeInterval.infinity
    private(set) var isCatch = false

    /// The screen shows another photo. Times are those of touches, which count from the start of the device.
    func show(_ id: String, at time: TimeInterval) { inView = (id, time) }

    /// A finger came down somewhere in the window. One that stopped the wheel saw no photo that stood still, and nor
    /// did another one right after it.
    func land(_ place: CGPoint, at time: TimeInterval, onWheel: Bool = false) {
        if onWheel { stopped = time }
        isCatch = time - stopped < FlowTouch.catching
        landed = landed.suffix(9) + [(place, inView.flatMap { !isCatch && time - $0.since >= Self.frame ? $0.id : nil })]
    }

    /// Whether the last press of the button that stands here is about this photo.
    func isAbout(_ id: String, at button: CGRect) -> Bool {
        landed.last { button.insetBy(dx: -4, dy: -4).contains($0.place) }.map { $0.id == id } ?? true
    }
}

/// What the hand feels. Next, Yes, No and the end of the list each feel different.
@MainActor enum Touch {
    private static let tick = UISelectionFeedbackGenerator()
    private static let result = UINotificationFeedbackGenerator()
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static var ticked = 0.0

    /// Wakes the motor, so that the first tick of a stroke comes with the photo and not after it.
    static func prepare() {
        tick.prepare()
        result.prepare()
        soft.prepare()
        rigid.prepare()
    }

    /// Another photo, felt more where it was taken a while after the one before. Closer together than this,
    /// the ticks would be one buzz.
    static func next(opens: Bool = false) {
        let now = CACurrentMediaTime()
        guard now - ticked > 0.03 else { return }
        ticked = now
        if opens { rigid.impactOccurred(intensity: 0.55) } else { tick.selectionChanged() }
    }
    /// The stroke has gone far enough: lifting now marks.
    static func armed() { soft.impactOccurred(intensity: 0.7) }
    static func yes() { result.notificationOccurred(.success) }
    static func no() { rigid.impactOccurred(intensity: 1) }
    static func cleared() { soft.impactOccurred(intensity: 0.4) }
    /// The first or the last photo: there is nothing further.
    static func end() { result.notificationOccurred(.warning) }
}

/// What lifting the finger would do, shown on the photo while a stroke decides.
struct VerdictSign: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mark the stroke points at, and whether it has gone far enough.
    let verdict: Decision
    let isArmed: Bool
    /// The photo has that mark already, so the stroke takes it away.
    let clears: Bool

    private var color: Color { clears ? Color(white: 0.45) : verdict == .yes ? .yesFill : .noFill }
    private var word: String { clears ? "Unmark" : verdict == .yes ? "Yes" : "No" }
    private var symbol: String { clears ? "circle" : verdict == .yes ? "checkmark" : "xmark" }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(isArmed ? color : Color.black.opacity(0.55), in: .circle)
                .overlay { Circle().strokeBorder(isArmed ? .white : color, lineWidth: 3) }
            Text(isArmed ? word : "\(word)?")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Color.black.opacity(0.7), in: .capsule)
        }
        .opacity(isArmed ? 1 : 0.75)
        // It comes forward with the tap in the hand that says far enough.
        .scaleEffect(isArmed || reduceMotion ? 1 : 0.88)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18, extraBounce: 0.2), value: isArmed)
        .accessibilityHidden(true)
    }
}
