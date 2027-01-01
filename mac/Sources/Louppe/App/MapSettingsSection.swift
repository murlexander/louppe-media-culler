import SwiftUI

/// Settings' switch for the choice first made with "Show Map".
struct MapSettingsSection: View {
    @ObservedObject var state: MapReviewState

    var body: some View {
        Section {
            Toggle(L10n.text("Show Apple’s map"), isOn: Binding(
                get: { state.allowsAppleMaps }, set: { state.setAllowsAppleMaps($0) }))
                .accessibilityIdentifier("louppe.settings.appleMap")
        } header: {
            Text(L10n.text("Apple’s map"))
        } footer: {
            Text(L10n.paragraph(L10n.text("The map view opens on the places where your photos were taken, so Apple can see roughly where that is. Louppe sends Apple no photos or file names. With this off, the map view asks before it loads anything.")))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
