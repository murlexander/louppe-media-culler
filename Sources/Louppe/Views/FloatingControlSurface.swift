import SwiftUI

/// One adaptive surface for controls floating above photo or video content.
/// Input remains owned by the native buttons and sliders inside the surface.
/// `.panel` is for passive status floating over the window (Clean Up and
/// result panels, recovery, folder drop, the Grid scroller's month label):
/// non-interactive glass on macOS
/// 26+, otherwise the opaque bordered card used under Reduce Transparency,
/// never another blur. `.message` is for
/// text-heavy cards over photos (the 100% RAW failure): clear glass takes on
/// the photo behind it, so it always uses the opaque, hairline-bordered card.
struct FloatingControlSurface<Surface: InsettableShape>: ViewModifier {
    enum Role {
        case controls
        case panel
        case message
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let shape: Surface
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    var role: Role = .controls

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency || role == .message {
            content.background(Color.appBackground, in: shape)
                .overlay { border }
        } else if #available(macOS 26.0, *) {
            if role == .panel {
                content.glassEffect(.regular.tint(panelTint), in: shape)
                    .overlay {
                        if contrast == .increased { border }
                    }
            } else {
                content.glassEffect(.regular.interactive(!reduceMotion), in: shape)
                    .overlay {
                        if contrast == .increased { border }
                    }
            }
        } else if role == .panel {
            // Panels are Liquid Glass or the opaque card, never another blur.
            content.background(Color.appBackground, in: shape)
                .overlay { border }
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { border }
        }
    }

    /// Untinted dark glass over a mid-tone photo left the panel's captions
    /// near 2:1 and its purple button near 1.4:1. Light glass reads well, and
    /// a tint would turn it into a white card.
    private var panelTint: Color? {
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
