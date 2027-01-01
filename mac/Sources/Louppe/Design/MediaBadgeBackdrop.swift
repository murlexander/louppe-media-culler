import SwiftUI

/// The dark backdrop behind white badges drawn over media: duration, stars,
/// color labels and quality cues use `.glyph`; color names use `.text`.
/// The undecided ring uses a quieter backdrop.
/// Each badge keeps its own shape.
enum MediaBadgeBackdropRole {
    case glyph
    case text
    case undecidedRing

    var opacity: Double {
        switch self {
        case .glyph: 0.70
        case .text: 0.85
        case .undecidedRing: 0.40
        }
    }

    func opacity(increasedContrast: Bool, reduceTransparency: Bool) -> Double {
        if reduceTransparency { return 1 }
        if increasedContrast { return self == .undecidedRing ? 0.80 : Self.text.opacity }
        return opacity
    }
}

struct MediaBadgeBackdrop<S: InsettableShape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let role: MediaBadgeBackdropRole

    func body(content: Content) -> some View {
        content.background(Color.black.opacity(role.opacity(
            increasedContrast: contrast == .increased, reduceTransparency: reduceTransparency
        )), in: shape)
    }
}

extension View {
    func mediaBadgeBackdrop<S: InsettableShape>(
        _ shape: S, role: MediaBadgeBackdropRole = .glyph
    ) -> some View {
        modifier(MediaBadgeBackdrop(shape: shape, role: role))
    }
}
