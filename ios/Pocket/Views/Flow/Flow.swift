import SwiftUI
import UIKit

/// A way to go through photos and mark them in the viewer.
enum Flow: String, CaseIterable, Identifiable, Sendable {
    /// A strip under the photo does everything, and the photo itself only zooms.
    case dial
    /// Taps on the sides of the photo flick, a push up or down marks.
    case tap
    /// Strokes across the photo flick, a push marks and moves on.
    case swipe
    /// The viewer as it was: drag across, two buttons.
    case buttons

    var id: String { rawValue }

    var name: String {
        switch self {
        case .dial: "Dial"
        case .tap: "Tap"
        case .swipe: "Swipe"
        case .buttons: "Buttons"
        }
    }

    var symbol: String {
        switch self {
        case .dial: "dial.low"
        case .tap: "hand.tap"
        case .swipe: "hand.draw"
        case .buttons: "checkmark.rectangle"
        }
    }

    /// Shown once, the first time the flow is used.
    var hint: String {
        switch self {
        case .dial: "Slide along the strip to flick. Push up for Yes, down for No."
        case .tap: "Tap the right or left side to flick. Push the photo up for Yes, down for No."
        case .swipe: "Swipe sideways to flick. Push up for Yes or down for No, and the next photo comes."
        case .buttons: "Drag across the photo to flick."
        }
    }

    /// A stroke on the photo decides. Otherwise a pull down closes the viewer.
    var pushesPhoto: Bool { self == .tap || self == .swipe }
    /// A mark goes on to the next photo without one.
    var movesOn: Bool { self == .swipe }
    var hasRail: Bool { self != .buttons }

    // MARK: Remembered

    private static let key = "viewerFlow"
    private static let environment = ProcessInfo.processInfo.environment

    /// Tests name the flow, or get the buttons that the older tests press. `kept` asks for the remembered one.
    private static var named: Flow? {
        guard environment["POCKET_STORE"] != nil, environment["POCKET_FLOW"] != "kept" else { return nil }
        return environment["POCKET_FLOW"].flatMap(Flow.init) ?? .buttons
    }

    static var remembered: Flow {
        get { named ?? UserDefaults.standard.string(forKey: key).flatMap(Flow.init) ?? .dial }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// The hint of a flow, until it has been shown once.
    var firstHint: String? {
        let key = "flowHint-" + rawValue
        guard !UserDefaults.standard.bool(forKey: key) else { return nil }
        UserDefaults.standard.set(true, forKey: key)
        return hint
    }
}

/// What the hand feels. Next, Yes, No and the end of the list each feel different.
@MainActor enum Touch {
    private static let tick = UISelectionFeedbackGenerator()
    private static let result = UINotificationFeedbackGenerator()
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)

    static func next() { tick.selectionChanged() }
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
        .accessibilityHidden(true)
    }
}

/// One line that says how the flow works, the first time it is used. It goes with the first touch that uses it.
struct FlowHint: View {
    let text: String
    let done: () -> Void

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.black.opacity(0.82), in: .rect(cornerRadius: 18))
            .padding(.horizontal, 16)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .allowsHitTesting(false)
            .accessibilityIdentifier("hint")
            .task(id: text) {
                AccessibilityNotification.Announcement(text).post()
                try? await Task.sleep(for: .seconds(9))
                if !Task.isCancelled { done() }
            }
    }
}
