import Foundation

/// An opaque sRGB color as 0...1 components. Pure, so accent derivation is
/// testable without AppKit.
struct AccentRGB: Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `0x9853A6`-style literal.
    init(_ hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    /// Three finite components inside 0...1, or nil.
    init?(components: [Double]) {
        guard components.count == 3, components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        self.init(red: components[0], green: components[1], blue: components[2])
    }

    var components: [Double] { [red, green, blue] }

    /// Snapped to 8 bits per channel: what a display shows and what is stored.
    var quantized: AccentRGB {
        AccentRGB(red: (red * 255).rounded() / 255, green: (green * 255).rounded() / 255,
                  blue: (blue * 255).rounded() / 255)
    }

    /// `9853A6`.
    var hex: String {
        String(format: "%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()),
               Int((blue * 255).rounded()))
    }

    /// WCAG relative luminance.
    var luminance: Double {
        let linear = components.map(AccentDerivation.linear)
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// WCAG contrast ratio, 1...21.
    func contrast(with other: AccentRGB) -> Double {
        let first = luminance, second = other.luminance
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}

/// The accent in each appearance: the user's choice plus the variants Louppe
/// draws. `louppe` (Design/Palette.swift) is hand-tuned; every other choice is
/// derived by `AccentDerivation`.
struct AccentPalette: Hashable, Sendable {
    enum Variant: CaseIterable, Sendable {
        case light, dark, highContrastLight, highContrastDark
    }

    /// What the user picked, 8 bits per channel.
    let choice: AccentRGB
    let light: AccentRGB
    let dark: AccentRGB
    let highContrastLight: AccentRGB
    let highContrastDark: AccentRGB

    init(choice: AccentRGB, light: AccentRGB, dark: AccentRGB,
         highContrastLight: AccentRGB, highContrastDark: AccentRGB) {
        self.choice = choice
        self.light = light
        self.dark = dark
        self.highContrastLight = highContrastLight
        self.highContrastDark = highContrastDark
    }

    init(choice: AccentRGB) {
        let choice = choice.quantized
        self = choice == Self.louppe.choice ? .louppe : AccentDerivation.palette(for: choice)
    }

    var isDefault: Bool { choice == Self.louppe.choice }

    /// Foreground accent: glyphs, outlines, tinted text on the app background.
    func accent(_ variant: Variant) -> AccentRGB {
        switch variant {
        case .light: light
        case .dark: dark
        case .highContrastLight: highContrastLight
        case .highContrastDark: highContrastDark
        }
    }

    /// Fill under white ink. Only the light appearance keeps the lighter
    /// variant; dark glass adds a reflection over its tint, so it and both
    /// Increase Contrast appearances use the darkest one.
    func filled(_ variant: Variant) -> AccentRGB {
        variant == .light ? light : highContrastLight
    }
}

/// Derives the four variants of a custom accent in OKLCH: hue and chroma come
/// from the choice, lightness moves only as far as contrast requires.
///
/// The targets are the ratios the hand-tuned purple reaches against macOS 26's
/// window backgrounds. White is both the light background and the ink on
/// filled controls, so the light variants also keep that ink readable.
enum AccentDerivation {
    static let lightBackground = AccentRGB(0xFFFFFF)
    static let darkBackground = AccentRGB(0x1E1E1E)
    /// Accent ink on the light and dark backgrounds.
    static let lightContrast = 5.0
    static let darkContrast = 5.5
    /// Increase Contrast, and the darkest a light variant may get: a darker
    /// fill disappears into the dark background and reads as black text.
    static let highContrast = 7.2
    /// Below this a color reads as grey, like an inactive selection. Muted
    /// picks (sage, slate) sit just under it and gain only a little.
    static let minimumChroma = 0.05
    /// Above this a dark-appearance accent reads as white text.
    static let maximumDarkLightness = 0.88
    /// A choice with less chroma has no usable hue and takes Louppe's.
    static let achromaticChroma = 0.02

    static func palette(for choice: AccentRGB) -> AccentPalette {
        let picked = OKLCH(choice)
        var color = picked
        if color.chroma < achromaticChroma { color.hue = OKLCH(AccentPalette.louppe.choice).hue }
        color.chroma = max(color.chroma, minimumChroma)
        // A lightness the pick already has shows the pick itself, not its
        // round trip through OKLCH.
        func shown(_ lightness: Double) -> AccentRGB {
            color == picked && lightness == picked.lightness ? choice : color.with(lightness: lightness).rgb
        }

        let lightest = color.lightness(reaching: lightContrast, against: lightBackground)
        let darkest = color.lightness(reaching: highContrast, against: lightBackground)
        let dimmest = color.lightness(reaching: darkContrast, against: darkBackground)
        let dark = max(min(color.lightness, maximumDarkLightness), dimmest)
        return AccentPalette(
            choice: choice,
            light: shown(min(max(color.lightness, darkest), lightest)),
            dark: shown(dark),
            highContrastLight: shown(darkest),
            highContrastDark: shown(max(dark, color.lightness(reaching: highContrast, against: darkBackground))))
    }

    static func linear(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    static func encoded(_ component: Double) -> Double {
        component <= 0.0031308 ? 12.92 * component : 1.055 * pow(component, 1 / 2.4) - 0.055
    }

    /// OKLab in polar form (Björn Ottosson, 2020): perceptual lightness 0...1,
    /// chroma, and hue in radians.
    struct OKLCH: Equatable, Sendable {
        var lightness: Double
        var chroma: Double
        var hue: Double

        init(lightness: Double, chroma: Double, hue: Double) {
            self.lightness = lightness
            self.chroma = chroma
            self.hue = hue
        }

        init(_ color: AccentRGB) {
            let rgb = color.components.map(AccentDerivation.linear)
            let l = cbrt(0.4122214708 * rgb[0] + 0.5363325363 * rgb[1] + 0.0514459929 * rgb[2])
            let m = cbrt(0.2119034982 * rgb[0] + 0.6806995451 * rgb[1] + 0.1073969566 * rgb[2])
            let s = cbrt(0.0883024619 * rgb[0] + 0.2817188376 * rgb[1] + 0.6299787005 * rgb[2])
            let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            let b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            self.init(lightness: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                      chroma: hypot(a, b), hue: atan2(b, a))
        }

        func with(lightness: Double) -> OKLCH {
            OKLCH(lightness: lightness, chroma: chroma, hue: hue)
        }

        /// Linear sRGB, possibly outside 0...1.
        private func linearRGB(chroma: Double) -> [Double] {
            let a = chroma * cos(hue), b = chroma * sin(hue)
            let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
            return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s]
        }

        /// The displayable color: chroma gives way where sRGB cannot show it
        /// at this lightness; hue and lightness hold.
        var rgb: AccentRGB {
            func fits(_ chroma: Double) -> Bool {
                linearRGB(chroma: chroma).allSatisfy { (-1e-6...1 + 1e-6).contains($0) }
            }
            var shown = chroma
            if !fits(chroma) {
                var low = 0.0, high = chroma
                for _ in 0..<24 {
                    let middle = (low + high) / 2
                    if fits(middle) { low = middle } else { high = middle }
                }
                shown = low
            }
            let components = linearRGB(chroma: shown).map { AccentDerivation.encoded(min(max($0, 0), 1)) }
            return AccentRGB(red: components[0], green: components[1], blue: components[2]).quantized
        }

        /// The lightness closest to `background` whose displayed color still
        /// reaches `target`: the lightest against a light background, the
        /// darkest against a dark one.
        func lightness(reaching target: Double, against background: AccentRGB) -> Double {
            let backgroundIsLight = background.luminance > 0.18
            // `passing` always reaches the target: black on light, white on dark.
            var passing = backgroundIsLight ? 0.0 : 1.0
            var failing = backgroundIsLight ? 1.0 : 0.0
            for _ in 0..<24 {
                let middle = (passing + failing) / 2
                if with(lightness: middle).rgb.contrast(with: background) >= target {
                    passing = middle
                } else {
                    failing = middle
                }
            }
            return passing
        }
    }
}
