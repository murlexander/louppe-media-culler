import SwiftUI

/// The surface of controls floating over a photo or video: the system's own
/// glass, never tinted (Alex, 1 January 2027). It takes on the photo behind it,
/// so text on it is primary ink, not gray or purple.
/// `.panel` is for passive status over the window: non-interactive glass on
/// macOS 26+, otherwise the opaque bordered card used under Reduce
/// Transparency, never another blur. `.message` is for text-heavy cards over
/// photos: clear glass takes on the photo behind it, so it is always the card.
struct FloatingControlSurface<Surface: InsettableShape>: ViewModifier {
    enum Role {
        case controls
        case panel
        case message
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: Surface
    var role: Role = .controls

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency || role == .message {
            content.background(Color.appBackground, in: shape)
                .overlay { border }
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(role == .controls && !reduceMotion), in: shape)
                .overlay {
                    if contrast == .increased { border }
                }
        } else if role == .panel {
            content.background(Color.appBackground, in: shape)
                .overlay { border }
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { border }
        }
    }

    private var border: some View {
        shape.strokeBorder(
            Color.primary.opacity(contrast == .increased ? 1 : 0.25),
            lineWidth: contrast == .increased ? 2 : 1
        )
        .allowsHitTesting(false)
    }
}
