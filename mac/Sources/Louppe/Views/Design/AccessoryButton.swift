import SwiftUI

/// Round bordered 24-point icon button for panels, sheets and popovers —
/// Reset, Remove, Help, Add — so a row keeps the height of its checkboxes and
/// pickers. Buttons over a photo or video are not this button: on macOS 26+
/// they are native glass circles the system sizes, earlier bordered circles. The bezel is the hit area unless `hitTarget` asks
/// for a larger, invisible one around it.
struct RoundAccessoryButton: View {
    /// Outer diameter of the native bordered circle.
    static let diameter: CGFloat = 24

    let symbol: String
    let title: String
    /// Side of an invisible square hit area centred on the bezel. Layout keeps
    /// the bezel's size, so a row doesn't grow; clicks just outside the circle
    /// still press the button. Use it only where neighbours leave the room.
    var hitTarget: CGFloat? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            RoundAccessoryGlyph(symbol: symbol)
        }
        .roundAccessoryBezel()
        .accessibilityLabel(title)
        .background {
            if let hitTarget, hitTarget > Self.diameter {
                Color.clear
                    .frame(width: hitTarget, height: hitTarget)
                    .contentShape(Rectangle())
                    .onTapGesture { if isEnabled { action() } }
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The fixed glyph box shared by round buttons and round menu buttons; with
/// the regular control size's bezel padding it makes the 24-point circle.
struct RoundAccessoryGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .frame(width: 16, height: 16)
    }
}

extension View {
    /// The native bordered circle of a round accessory button; also for a
    /// `Menu` with `.menuStyle(.button)` that must match the buttons.
    func roundAccessoryBezel() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.regular)
            .fixedSize()
    }
}
