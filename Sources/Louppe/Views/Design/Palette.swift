import SwiftUI
import AppKit

extension Color {
    /// The single background gray used everywhere in the app (Browser, photo
    /// pane, info panel, Grid view) so there's one consistent shade.
    static let appBackground = Color(nsColor: .windowBackgroundColor)

    /// The accent for active states and primary actions: Louppe purple
    /// (#9853A6) unless the user chose another color in Settings. A view body
    /// that reads it re-runs when the choice changes (`LouppeAccentStore`).
    static var louppeAccent: Color { Color(nsColor: .louppeAccentColor) }

    /// Native filled controls keep white ink, so their accent must stay dark
    /// even when foreground accents brighten in dark mode.
    static var louppeFilledAccent: Color { Color(nsColor: .louppeFilledAccentColor) }
}

extension AccentPalette {
    /// Louppe purple, hand-tuned per appearance. Keep it in step with
    /// Packaging/AppIcon/Appearance.xcassets/LouppeAccent.colorset.
    static let louppe = AccentPalette(
        choice: AccentRGB(0x9853A6), light: AccentRGB(0x9853A6), dark: AccentRGB(0xB980C6),
        highContrastLight: AccentRGB(0x794087), highContrastDark: AccentRGB(0xCE99DA))

    /// The Settings swatches, Louppe purple first: mid-tones that need little
    /// adjustment in either appearance.
    enum Preset: CaseIterable, Sendable {
        case louppe, blue, teal, green, orange, pink

        var color: AccentRGB {
            switch self {
            case .louppe: AccentPalette.louppe.choice
            case .blue: AccentRGB(0x2F6FDE)
            case .teal: AccentRGB(0x1F8A8A)
            case .green: AccentRGB(0x2F8F4E)
            case .orange: AccentRGB(0xD9730D)
            case .pink: AccentRGB(0xD6457A)
            }
        }
    }

    /// One color that follows the window's appearance. The name carries the
    /// choice because AppKit compares dynamic colors by name, and SwiftUI
    /// repaints a view only when its `Color` differs from the previous one.
    func dynamicColor(named name: String, filled: Bool) -> NSColor {
        NSColor(name: isDefault ? name : "\(name)-\(choice.hex)") { [self] appearance in
            let variant = Variant(appearance.bestMatch(from: Variant.appearanceNames) ?? .aqua)
            return NSColor(filled ? self.filled(variant) : accent(variant))
        }
    }
}

extension AccentRGB {
    /// The color's sRGB form, with wide-gamut components clipped to sRGB.
    /// Nil for a color that has none, such as a pattern.
    init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: min(max(srgb.redComponent, 0), 1), green: min(max(srgb.greenComponent, 0), 1),
                  blue: min(max(srgb.blueComponent, 0), 1))
    }
}

extension AccentPalette.Variant {
    static let appearanceNames: [NSAppearance.Name] = [
        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua]

    init(_ appearance: NSAppearance.Name) {
        switch appearance {
        case .darkAqua: self = .dark
        case .accessibilityHighContrastAqua: self = .highContrastLight
        case .accessibilityHighContrastDarkAqua: self = .highContrastDark
        default: self = .light
        }
    }
}

extension NSColor {
    convenience init(_ color: AccentRGB) {
        self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    static var louppeAccentColor: NSColor { LouppeAccentStore.shared.colors.accent }

    static var louppeFilledAccentColor: NSColor { LouppeAccentStore.shared.colors.filled }

    static func louppeAccentColor(for appearance: NSAppearance.Name) -> NSColor {
        NSColor(LouppeAccentStore.shared.palette.accent(.init(appearance)))
    }

    static func louppeFilledAccentColor(for appearance: NSAppearance.Name) -> NSColor {
        NSColor(LouppeAccentStore.shared.palette.filled(.init(appearance)))
    }
}
