import SwiftUI

/// Settings → General → Appearance: the accent color, applied as it changes.
/// Swatches offer presets as System Settings does; the first is Louppe
/// purple, so choosing it is the reset. The well takes any other color.
struct AppearanceSettingsView: View {
    /// Swatch diameter, and the square each one is clicked in.
    static let swatchDiameter: CGFloat = 18
    static let swatchTarget: CGFloat = 26
    static let wellSpacing: CGFloat = 4

    var accent: LouppeAccentStore = .shared

    var body: some View {
        Section {
            LabeledContent(L10n.text("Accent color")) {
                HStack(spacing: Self.wellSpacing) {
                    HStack(spacing: 0) {
                        ForEach(AccentPalette.Preset.allCases, id: \.self, content: swatch)
                    }
                    // The swatches and the well show a color as picked; the
                    // interface shows it adjusted for the current appearance.
                    ColorPicker(L10n.text("Accent color"), selection: choice, supportsOpacity: false)
                        .labelsHidden()
                }
                // Rows align by text baseline, and swatches have none: put
                // their centre at half a capital's height above the label's.
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + NSFont.preferredFont(forTextStyle: .body).capHeight / 2 }
            }
            .accessibilityIdentifier("louppe.settings.accent")
        } header: {
            Text(L10n.text("Appearance"))
        } footer: {
            Text(L10n.text("Louppe adjusts the brightness so the color stays readable in light and dark."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func swatch(_ preset: AccentPalette.Preset) -> some View {
        let isChosen = accent.palette.choice == preset.color
        return Button { accent.choose(preset.color) } label: {
            Circle()
                .fill(Color(nsColor: NSColor(preset.color)))
                .overlay { Circle().strokeBorder(.primary.opacity(0.15)) }
                // The chosen swatch carries a dot, not only its color.
                .overlay { if isChosen { Circle().fill(.white).frame(width: 6, height: 6) } }
                .frame(width: Self.swatchDiameter, height: Self.swatchDiameter)
                .frame(width: Self.swatchTarget, height: Self.swatchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(preset.title)
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var choice: Binding<Color> {
        Binding {
            Color(nsColor: NSColor(accent.palette.choice))
        } set: { color in
            guard let picked = AccentRGB(NSColor(color)) else { return }
            accent.choose(picked)
        }
    }
}

extension AccentPalette.Preset {
    var title: String {
        switch self {
        case .louppe: L10n.text("Louppe purple")
        case .blue: L10n.text("Blue")
        case .teal: L10n.text("Teal")
        case .orange: L10n.text("Orange")
        case .pink: L10n.text("Pink")
        }
    }
}
