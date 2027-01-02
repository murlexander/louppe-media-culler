import SwiftUI

struct ScanningView: View {
    @ObservedObject var store: SessionStore
    let found: Int

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(L10n.text("Scanning media"))
                .accessibilityValue(progressText)

            Text(L10n.text("Scanning “\(folderName)”…"))
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(folderPath)
                .accessibilityLabel(L10n.text("Scanning \(folderPath)"))

            Text(progressText)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 40)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    store.cancelScan()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .accessibilityHidden(true)
                        Text(L10n.text("Cancel Scan"))
                    }
                }
                .keyboardShortcut(escapeCancels ? .cancelAction : nil)
                .help(L10n.text("Cancel scanning and return to the start screen (Esc)"))
            }
            LaunchToolbarTitle()
        }
        .navigationTitle("")
        .onExitCommand {
            if store.hasStatusNotice { store.dismissStatusNotice() } else if escapeCancels { store.cancelScan() }
        }
    }

    /// Not while a result panel is up, which Esc closes, nor while the refresh
    /// after Rename or Organize still holds its Undo: closing the folder loses it.
    private var escapeCancels: Bool { !store.hasStatusNotice && !store.isHoldingUndoForRefresh }

    private var folderName: String {
        guard let folder = store.sourceFolder else { return L10n.text("Folder") }
        return folder.lastPathComponent.isEmpty ? folder.path : folder.lastPathComponent
    }

    private var folderPath: String {
        store.sourceFolder?.path ?? ""
    }

    private var progressText: String {
        guard found > 0 else { return L10n.text("Looking for media…") }
        return L10n.plural("%lld items found", found)
    }
}
