import SwiftUI

/// The surface of controls floating over a photo or video.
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
    @Environment(\.colorScheme) private var colorScheme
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
            content.glassEffect(.regular.tint(darkTint).interactive(role == .controls && !reduceMotion), in: shape)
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

    /// Untinted dark glass over a mid-tone photo left captions near 2:1 and
    /// purple labels near 1.4:1. Light glass reads well, and a tint would
    /// turn it into a white card.
    private var darkTint: Color? {
        colorScheme == .dark ? Color.appBackground.opacity(0.6) : nil
    }

    private var border: some View {
        shape.strokeBorder(
            Color.primary.opacity(contrast == .increased ? 1 : 0.25),
            lineWidth: contrast == .increased ? 2 : 1
        )
        .allowsHitTesting(false)
    }
}
