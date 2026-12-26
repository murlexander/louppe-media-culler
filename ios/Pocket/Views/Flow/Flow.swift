import SwiftUI
import UIKit

/// A way to go through photos and mark them in the viewer.
enum Flow: String, CaseIterable, Identifiable, Sendable {
    /// A strip under the photo does everything, and the photo itself only zooms.
    case dial
    /// A drag across the photo flicks, and two buttons mark.
    case buttons

    var id: String { rawValue }

    var name: String {
        switch self {
        case .dial: "Dial"
        case .buttons: "Buttons"
        }
    }

    var symbol: String {
        switch self {
        case .dial: "dial.low"
        case .buttons: "checkmark.rectangle"
        }
    }

    var hasRail: Bool { self == .dial }

    /// Whether a sideways drag on the photo goes through all the photos. With Buttons on a grid
    /// with stacks it goes through the shots of a stack instead.
    func swipesPhoto(isGrouped: Bool) -> Bool { self == .dial || !isGrouped }

    /// "Only This" needs a stack to choose from, and stands with the buttons.
    func offersOnlyThis(shots: Int) -> Bool { self == .buttons && shots > 1 }

    // MARK: Remembered

    private static let key = "viewerFlow"

    #if DEBUG
    /// Tests name the flow, or get the buttons that the older tests press. `kept` asks for the remembered one.
    private static var named: Flow? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["POCKET_STORE"] != nil, environment["POCKET_FLOW"] != "kept" else { return nil }
        return environment["POCKET_FLOW"].flatMap(Flow.init) ?? .buttons
    }
    #else
    private static var named: Flow? { nil }
    #endif

    static var remembered: Flow {
        get { named ?? UserDefaults.standard.string(forKey: key).flatMap(Flow.init) ?? .dial }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// What the hand feels. Next, Yes, No and the end of the list each feel different.
@MainActor enum Touch {
    private static let tick = UISelectionFeedbackGenerator()
    private static let result = UINotificationFeedbackGenerator()
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)

    /// Wakes the motor, so that the first tick of a stroke comes with the photo and not after it.
    static func prepare() {
        tick.prepare()
        result.prepare()
        soft.prepare()
        rigid.prepare()
    }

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
