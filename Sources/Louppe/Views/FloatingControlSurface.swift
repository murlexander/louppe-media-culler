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
                content.glassEffect(.regular, in: shape)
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

    private var border: some View {
        shape.strokeBorder(
            Color.primary.opacity(contrast == .increased ? 1 : 0.25),
            lineWidth: contrast == .increased ? 2 : 1
        )
        .allowsHitTesting(false)
    }
}
