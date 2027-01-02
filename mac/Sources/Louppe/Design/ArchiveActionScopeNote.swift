import SwiftUI

struct ArchiveActionScopeNote: View {
    @ObservedObject var store: SessionStore
    var body: some View {
        if let context = store.archiveScopeDescription {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: context)
                if store.rawJPEGPairingMode == .together {
                    Text(L10n.text("RAW + JPEG pairs stay together, even across folders."))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
