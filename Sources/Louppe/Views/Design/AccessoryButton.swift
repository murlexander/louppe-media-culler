import SwiftUI

/// Round bordered icon button with exactly two sizes. `.panel` (24 points) is
/// for buttons inside panels, sheets and popovers — Reset, Remove, Help, Add —
/// so a row keeps the height of its checkboxes and pickers. `.overMedia`
/// (36 points) is for buttons floating over a photo or video. The bezel is
/// the hit area unless `hitTarget` asks for a larger, invisible one around it.
struct RoundAccessoryButton: View {
    enum Size {
        case panel
        case overMedia

        /// Outer diameter of the native bordered circle.
        var diameter: CGFloat {
            switch self {
            case .panel: 24
            case .overMedia: 36
            }
        }

        /// The glyph box that yields `diameter` with the native bezel padding.
        var glyphSide: CGFloat {
            switch self {
            case .panel: 16
            case .overMedia: 24
            }
        }

        var controlSize: ControlSize {
            switch self {
            case .panel: .regular
            case .overMedia: .large
            }
        }
    }

    let symbol: String
    let title: String
    var size: Size = .panel
    /// Side of an invisible square hit area centred on the bezel. Layout keeps
    /// the bezel's size, so a row doesn't grow; clicks just outside the circle
    /// still press the button. Use it only where neighbours leave the room.
    var hitTarget: CGFloat? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            RoundAccessoryGlyph(symbol: symbol, size: size)
        }
        .roundAccessoryBezel(size)
        .accessibilityLabel(title)
        .background {
            if let hitTarget, hitTarget > size.diameter {
                Color.clear
                    .frame(width: hitTarget, height: hitTarget)
                    .contentShape(Rectangle())
                    .onTapGesture { if isEnabled { action() } }
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The fixed glyph box shared by round buttons and round menu buttons.
struct RoundAccessoryGlyph: View {
    let symbol: String
    let size: RoundAccessoryButton.Size

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .frame(width: size.glyphSide, height: size.glyphSide)
    }
}

extension View {
    /// The native bordered circle at one of the two round-button sizes; also
    /// for a `Menu` with `.menuStyle(.button)` that must match the buttons.
    func roundAccessoryBezel(_ size: RoundAccessoryButton.Size) -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(size.controlSize)
            .fixedSize()
    }
}
