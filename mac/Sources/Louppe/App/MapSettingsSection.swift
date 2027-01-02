import SwiftUI

/// Settings' switch for the choice first made with "Show Map".
struct MapSettingsSection: View {
    @ObservedObject var state: MapReviewState

    var body: some View {
        Section {
            Toggle(L10n.text("Show Apple’s map"), isOn: Binding(
                get: { state.allowsAppleMaps }, set: { state.setAllowsAppleMaps($0) }))
                .accessibilityIdentifier("louppe.settings.appleMap")
        } footer: {
            Text(L10n.paragraph(L10n.text("Apple can see roughly where your photos were taken. Louppe sends it no photos or file names.")))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
