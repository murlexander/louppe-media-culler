import SwiftUI

/// The color of what can be tapped, in the four shades for light, dark and Increase Contrast.
struct Accent: Hashable, Sendable {
    /// The color as it was picked. Only its hue and its strength are used.
    let picked: UInt32
    let light, strongLight, dark, strongDark: UInt32

    /// The same four shades as in the Mac app.
    static let lavender = Accent(picked: 0xB980C6, light: 0x9853A6, strongLight: 0x794087, dark: 0xB980C6, strongDark: 0xCE99DA)

    private init(picked: UInt32, light: UInt32, strongLight: UInt32, dark: UInt32, strongDark: UInt32) {
        (self.picked, self.light, self.strongLight, self.dark, self.strongDark) = (picked, light, strongLight, dark, strongDark)
    }

    /// Each shade is as light as the lavender one, so text in it, and white text on it, can be read at least as well.
    init(_ picked: UInt32) {
        let lavender = Self.lavender
        guard picked != lavender.picked else { self = lavender; return }
        self.init(picked: picked, light: Self.shade(of: picked, at: lavender.light, roundedUp: false), strongLight: Self.shade(of: picked, at: lavender.strongLight, roundedUp: false),
                  dark: Self.shade(of: picked, at: lavender.dark, roundedUp: true), strongDark: Self.shade(of: picked, at: lavender.strongDark, roundedUp: true))
    }

    /// The hue of one color at the luminance of another, which is what contrast is measured by. Worked out in Oklab,
    /// where a hue stays the same as it gets lighter. What no screen can show at that luminance loses some strength.
    private static func shade(of color: UInt32, at other: UInt32, roundedUp: Bool) -> UInt32 {
        let own = linear(color), wanted = luminance(linear(other))
        let l = cbrt(0.4122214708 * own.x + 0.5363325363 * own.y + 0.0514459929 * own.z)
        let m = cbrt(0.2119034982 * own.x + 0.6806995451 * own.y + 0.1073969566 * own.z)
        let s = cbrt(0.0883024619 * own.x + 0.2817188376 * own.y + 0.6299787005 * own.z)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        var strength = 1.0
        while true {
            var low = 0.0, high = 1.0
            for _ in 0..<18 {
                let middle = (low + high) / 2
                if luminance(rgb(middle, a * strength, b * strength)) < wanted { low = middle } else { high = middle }
            }
            let found = rgb(roundedUp ? high : low, a * strength, b * strength)
            // Without strength it is a gray, which always fits.
            guard strength > 0, found.min() < -0.0001 || found.max() > 1 else { return hex(found, roundedUp: roundedUp) }
            strength = max(0, strength - 0.04)
        }
    }

    private static func rgb(_ lightness: Double, _ a: Double, _ b: Double) -> SIMD3<Double> {
        let l = lightness + 0.3963377774 * a + 0.2158037573 * b, m = lightness - 0.1055613458 * a - 0.0638541728 * b, s = lightness - 0.0894841775 * a - 1.2914855480 * b
        let (l3, m3, s3) = (l * l * l, m * m * m, s * s * s)
        return [4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3, -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3, -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3]
    }

    private static func luminance(_ linear: SIMD3<Double>) -> Double { 0.2126 * linear.x + 0.7152 * linear.y + 0.0722 * linear.z }

    private static func linear(_ hex: UInt32) -> SIMD3<Double> {
        func part(_ shift: UInt32) -> Double {
            let value = Double(hex >> shift & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return [part(16), part(8), part(0)]
    }

    private static func hex(_ linear: SIMD3<Double>, roundedUp: Bool) -> UInt32 {
        func part(_ value: Double) -> UInt32 {
            let value = min(max(value, 0), 1), coded = (value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055) * 255
            return UInt32(min(255, coded.rounded(roundedUp ? .up : .down)))
        }
        return part(linear.x) << 16 | part(linear.y) << 8 | part(linear.z)
    }
}

/// Carries the color to every view. UIKit and SwiftUI look their colors up again when it changes.
struct AccentTrait: UITraitDefinition {
    static let defaultValue = Accent.lavender
    static let affectsColorAppearance = true
}

private struct AccentKey: EnvironmentKey, UITraitBridgedEnvironmentKey {
    static let defaultValue = Accent.lavender
    static func read(from traits: UITraitCollection) -> Accent { traits[AccentTrait.self] }
    static func write(to traits: inout any UIMutableTraits, value: Accent) { traits[AccentTrait.self] = value }
}

extension EnvironmentValues {
    var accent: Accent {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

/// The chosen color, kept for the next start. It stands on the window scene, from where it also reaches sheets.
/// A value in the environment of Home would not.
@MainActor @Observable
final class Colors {
    private static let key = "accent"

    private(set) var accent = Accent.lavender
    @ObservationIgnored private let defaults: UserDefaults?

    /// Without `defaults` nothing is read or saved.
    init(defaults: UserDefaults?) { self.defaults = defaults }

    /// Comes before the first screen is made, so that the app never starts in another color.
    func recall() {
        if let saved = defaults?.object(forKey: Self.key) as? Int, let picked = UInt32(exactly: saved) { accent = Accent(picked) }
        NotificationCenter.default.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.spread() } }
    }

    private func spread() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.traitOverrides[AccentTrait.self] = accent }
    }

    func choose(_ picked: UInt32) {
        guard picked != accent.picked else { return }
        accent = Accent(picked)
        spread()
        defaults?.set(Int(picked), forKey: Self.key)
    }
}

/// Seven colors and the system's own well for any other. None of the seven is near the green of Yes or the red of No.
struct ColorRow: View {
    @Environment(Colors.self) private var colors
    @Environment(\.isEnabled) private var isEnabled

    private static let all: [(name: String, accent: Accent)] = [
        ("Lavender", .lavender), ("Pink", Accent(0xD65CAE)), ("Gold", Accent(0xC79A2B)), ("Teal", Accent(0x1C97B8)),
        ("Blue", Accent(0x2F7FE0)), ("Indigo", Accent(0x6E6AE8)), ("Slate", Accent(0x7D8CA3))
    ]

    private var isOwn: Bool { !Self.all.contains { $0.accent == colors.accent } }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.all, id: \.name) { name, accent in
                let isChosen = accent == colors.accent
                Button { colors.choose(accent.picked) } label: {
                    Circle().fill(Color.louppeAccent).environment(\.accent, accent)
                        // As large as the well, which stays the same with large text.
                        .frame(width: 28, height: 28)
                        .overlay { if isChosen { check.foregroundStyle(Color(uiColor: .systemBackground)) } }
                        .frame(maxWidth: 64, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name).accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            ColorPicker("Any Color", selection: own, supportsOpacity: false).labelsHidden()
                .overlay { if isOwn { check.foregroundStyle(.white).shadow(radius: 1).allowsHitTesting(false).accessibilityHidden(true) } }
                .frame(maxWidth: 64, minHeight: 44)
                .accessibilityAddTraits(isOwn ? .isSelected : [])
        }
        .opacity(isEnabled ? 1 : 0.4)
        .moves(with: isEnabled)
    }

    private var check: some View { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }

    /// The well keeps the color as it was picked.
    private var own: Binding<Color> {
        Binding { Color(uiColor: UIColor(hex: colors.accent.picked)) } set: { new in
            let parts = new.resolve(in: EnvironmentValues())
            func part(_ value: Float) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
            colors.choose(part(parts.red) << 16 | part(parts.green) << 8 | part(parts.blue))
        }
    }
}
