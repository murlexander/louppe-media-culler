import SwiftUI

/// Why a camera didn't open. It observes the opening itself, since SessionStore doesn't forward it.
struct CameraNotice: View {
    @ObservedObject var opening: CameraOpening

    var body: some View {
        if let notice = opening.notice {
            StatusBanner(systemImage: "exclamationmark.triangle", emphasis: .warning, placement: .column) { Text(notice) }
        }
    }
}

/// Cameras and physical drives, while any is connected. A drive opens the
/// native chooser; a camera opens at once.
struct ConnectedDrivesView: View {
    private enum Source: Identifiable {
        case camera(ConnectedCamera)
        case drive(ConnectedDrive)

        var id: AnyHashable {
            switch self {
            case .camera(let camera): AnyHashable(camera.id)
            case .drive(let drive): AnyHashable(drive.id)
            }
        }
    }

    @ObservedObject var drives: ConnectedDrivesStore
    @ObservedObject var cameras: ConnectedCamerasStore
    var columnCount: Int = 1
    var columnWidth: CGFloat = 280
    let chooseFolder: (URL) -> Void
    let openCamera: (ConnectedCamera) -> Void

    private var sources: [Source] { cameras.cameras.map(Source.camera) + drives.drives.map(Source.drive) }

    var body: some View {
        let sources = sources, rowsPerColumn = max(1, (sources.count + columnCount - 1) / columnCount)
        if !sources.isEmpty || drives.statusMessage != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(cameras.cameras.isEmpty ? L10n.text("Connected drives") : L10n.text("Cameras and drives"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 16) {
                    ForEach(0..<columnCount, id: \.self) { column in
                        VStack(spacing: 4) {
                            ForEach(Array(sources.dropFirst(column * rowsPerColumn).prefix(rowsPerColumn))) { source in
                                switch source {
                                case .camera(let camera): cameraButton(camera)
                                case .drive(let drive): driveButton(drive)
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                if let message = drives.statusMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func withWarning(_ text: String, isSlow: Bool) -> String {
        isSlow ? text + "\n" + ConnectionSpeed.warning : text
    }

    private func cameraButton(_ camera: ConnectedCamera) -> some View {
        Button { openCamera(camera) } label: {
            WelcomeSourceRow(name: camera.name, detail: L10n.text("Connected camera"), symbol: "camera", isSlow: camera.isSlow)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Open \(camera.name)"))
        .accessibilityValue(camera.isSlow ? ConnectionSpeed.warning : "")
        .help(withWarning(L10n.text("Open the photos and videos on \(camera.name)"), isSlow: camera.isSlow))
    }

    private func driveButton(_ drive: ConnectedDrive) -> some View {
        Button {
            Task { @MainActor in
                if let directory = await drives.directoryForOpening(drive) {
                    chooseFolder(directory)
                }
            }
        } label: {
            WelcomeSourceRow(
                name: drive.name,
                detail: drive.capacityDescription,
                symbol: "externaldrive",
                isOpening: drives.openingDriveID == drive.id,
                isSlow: drive.isSlow
            )
        }
        .buttonStyle(.plain)
        .disabled(drives.openingDriveID != nil)
        .accessibilityLabel(L10n.text("Choose a media folder on \(drive.name)"))
        .accessibilityValue(withWarning(drive.capacityDescription, isSlow: drive.isSlow))
        .help(withWarning(L10n.text("Choose a folder on \(drive.name)…\n\(drive.capacityDescription)"), isSlow: drive.isSlow))
    }
}
