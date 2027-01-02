import SwiftUI

struct QualityCueDetailsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var cuePublication: QualityCuePublication
    let item: PhotoItem

    init(store: SessionStore, item: PhotoItem) {
        self.store = store
        cuePublication = store.qualityCues.publication
        self.item = item
    }

    var body: some View {
        let cues = store.qualityCues.warnings(for: item)
        if !cues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("Quality cues"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(cues) { cue in
                    HStack(alignment: .firstTextBaseline) {
                        Label(cue.title, systemImage: cue.kind.symbol)
                            .font(.callout.weight(.medium))
                        Spacer(minLength: 8)
                        Text(cue.compactValue).font(.callout.monospacedDigit())
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
        }
    }
}

struct QualityCueCoverageText: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var cuePublication: QualityCuePublication

    init(store: SessionStore) {
        self.store = store
        cuePublication = store.qualityCues.publication
    }

    var body: some View {
        Text(store.qualityCues.coverageSummary)
    }
}

/// Info's divider beside the cue rows, which appear while Info is open.
struct QualityCueDivider: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var cuePublication: QualityCuePublication
    let item: PhotoItem

    init(store: SessionStore, item: PhotoItem) {
        self.store = store
        cuePublication = store.qualityCues.publication
        self.item = item
    }

    var body: some View {
        if !store.qualityCues.warnings(for: item).isEmpty { Divider() }
    }
}
