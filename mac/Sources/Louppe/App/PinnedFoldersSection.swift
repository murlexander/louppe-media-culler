import AppKit
import SwiftUI

/// The bookmark, availability and error publications belong to the pins owner,
/// rather than depending on SessionStore to forward nested object changes.
struct PinnedFoldersSection: View {
    @ObservedObject var pins: PinnedFoldersStore
    let open: (PinnedFolder) -> Void
    let reconnect: (PinnedFolder) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.text("Pinned folders"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if pins.isWorking {
                    ProgressView().controlSize(.mini)
                        .accessibilityLabel(L10n.text("Updating pinned folders"))
                }
                Spacer(minLength: 0)
                Button(action: chooseFolderToPin) {
                    Label(L10n.text("Pin Folder…"), systemImage: "pin")
                }
                .controlSize(.small)
                .help(L10n.text("Choose a folder to pin without opening it."))
            }
            if pins.folders.isEmpty {
                Text(L10n.text("Choose Pin Folder… to add a shortcut."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(pins.folders) { pin in
                HStack(spacing: 8) {
                    Button {
                        if pin.availability.opensDirectly { open(pin) }
                        else { reconnect(pin) }
                    } label: {
                        WelcomeSourceRow(
                            name: pin.name,
                            detail: pin.availability.opensDirectly ? pin.path : pin.availability.status,
                            symbol: pin.availability.opensDirectly ? "pin.fill" : "externaldrive.badge.exclamationmark"
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(pins.openingPinID == pin.id)
                    .accessibilityLabel(pin.availability.opensDirectly
                        ? L10n.text("Open \(pin.name)") : L10n.text("Locate \(pin.name)…"))
                    .accessibilityValue(pin.availability.status)
                    .help(pin.path + "\n" + pin.availability.status)

                    Menu {
                        if pin.availability.opensDirectly {
                            Button(L10n.text("Open Folder")) { open(pin) }
                                .disabled(pins.openingPinID == pin.id)
                        }
                        Button(L10n.text("Locate Folder…")) { reconnect(pin) }
                        Divider()
                        Button(L10n.text("Unpin Folder")) {
                            Task { await pins.unpin(id: pin.id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .tint(Color.secondary)
                    .fixedSize()
                    .accessibilityLabel(L10n.text("Actions for \(pin.name)"))
                    .help(L10n.text("Open, locate, or unpin this folder"))
                }
                .opacity(isHeldBack(pin) ? 0 : 1)
                .disabled(isHeldBack(pin))
                .accessibilityHidden(isHeldBack(pin))
            }
            if let message = pins.statusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Pinned folders"))
    }

    private func isHeldBack(_ pin: PinnedFolder) -> Bool {
        pins.awaitsFirstCheck && pin.availability == .unchecked
    }

    private func chooseFolderToPin() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = L10n.text("Choose a folder to pin without opening it.")
        panel.prompt = L10n.text("Pin Folder")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await pins.pinSelectedFolder(url: url) }
        }
    }
}
