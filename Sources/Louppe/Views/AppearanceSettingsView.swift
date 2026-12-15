import SwiftUI

/// Settings → General → Appearance: the accent color, applied as it changes.
struct AppearanceSettingsView: View {
    var accent: LouppeAccentStore = .shared

    var body: some View {
        Section {
            LabeledContent(L10n.text("Accent color")) {
                HStack(spacing: 8) {
                    RoundAccessoryButton(symbol: "arrow.counterclockwise",
                                         title: L10n.text("Reset accent color"), action: accent.reset)
                        .help(L10n.text("Reset accent color"))
                        .disabled(accent.palette.isDefault)
                    // The well shows the color as picked; the interface shows
                    // it adjusted for the current appearance.
                    ColorPicker(L10n.text("Accent color"), selection: choice, supportsOpacity: false)
                        .labelsHidden()
                }
            }
            .accessibilityIdentifier("louppe.settings.accent")
        } header: {
            Text(L10n.text("Appearance"))
        } footer: {
            Text(L10n.text("Louppe adjusts the brightness so the color stays readable in light and dark."))
                .fixedSize(horizontal: false, vertical: true)
        }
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
