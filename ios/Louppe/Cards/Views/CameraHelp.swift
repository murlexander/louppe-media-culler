import SwiftUI

/// What to do when a camera is plugged in and does not appear. Opened by hand only.
struct CameraHelp: View {
    @Environment(\.dismiss) private var dismiss
    private let device = UIDevice.current.model

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Unlock this \(device), turn the camera on, then plug it in. Tap Allow if it asks.", systemImage: "lock.open")
                    Label("Use a cable that carries data. Some only charge.", systemImage: "cable.connector")
                    Label("If it shows only in Files, use Choose Folder.", systemImage: "folder")
                    Label("A card reader works with the card of any camera.", systemImage: "sdcard")
                }
                Section("On the Camera") {
                    ForEach(CameraGuide.all) { guide in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(guide.name).font(.headline)
                            if let mode = guide.mode { Text("\(mode.setting): \(mode.value)") }
                            if let note = guide.note { Text(note) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle("Camera Not Showing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.keyboardShortcut(.cancelAction).tint(.louppeFilledAccent) } }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .presentationDetents([.medium, .large])
    }
}
