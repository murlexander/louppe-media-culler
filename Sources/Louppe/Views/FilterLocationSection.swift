import SwiftUI

/// Filter → Location: the area chosen on the map, or the items without one.
struct FilterLocationSection: View {
    @ObservedObject var store: SessionStore
    @State private var isExpanded = false

    var body: some View {
        let counts = store.mapReview.locationCounts(for: store)
        // A folder without a single location has nothing to filter here.
        if counts.located > 0 || store.filter.place != nil {
            FilterDisclosureSection(title: L10n.text("Location"), isExpanded: $isExpanded,
                                    isActive: store.filter.place != nil) {
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(isOn: binding(.withoutLocation)) {
                        HStack {
                            Text(L10n.text("Only items without a location"))
                            Spacer(minLength: 6)
                            Text(L10n.number(counts.missing)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .disabled(counts.missing == 0 && store.filter.place != .withoutLocation)
                    if case .area(let area) = store.filter.place {
                        Toggle(L10n.text("Only the area chosen on the map"), isOn: binding(.area(area)))
                    } else {
                        Button(L10n.text("Choose an Area on the Map")) {
                            store.isFilterPresented = false
                            if store.filter.place == .withoutLocation { store.showAllPlaces() }
                            store.viewMode = .map
                        }
                        .buttonStyle(.borderless)
                        .tint(Color.primary)
                    }
                }
            }
            Divider()
        }
    }

    private func binding(_ place: PlaceFilter) -> Binding<Bool> {
        Binding(get: { store.filter.place == place },
                set: { store.filter.place = $0 ? place : nil })
    }
}
