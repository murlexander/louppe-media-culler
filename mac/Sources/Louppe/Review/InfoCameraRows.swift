import SwiftUI

extension MetadataPanel {
    private var cameraName: String? {
        fields.first { $0.label == "Camera" }?.value
    }

    private var lensName: String? {
        fields.first { $0.label == "Lens" }?.value
    }

    var hasCameraLensInfo: Bool {
        cameraName != nil || lensName != nil
    }

    var hasShootingInfo: Bool {
        !primaryShootingFields.isEmpty || !secondaryShootingFields.isEmpty
    }

    var cameraLensText: String? {
        switch (cameraName, lensName) {
        case let (camera?, lens?): return "\(camera) + \(lens)"
        case let (camera?, nil): return camera
        case let (nil, lens?): return lens
        case (nil, nil): return nil
        }
    }

    func metadataFieldsLine(
        _ rowFields: [MetadataField],
        showLabels: Bool,
        emphasized: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(rowFields) { field in
                VStack(spacing: 2) {
                    if showLabels {
                        Text(displayLabel(for: field))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if emphasized {
                        settingValue(for: field)
                            .fixedSize()
                    } else {
                        Text(field.value)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity)
                // One element per setting, named in full: the visible label is
                // abbreviated (Exp. comp., WB) or hidden in the hero row.
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: "\(L10n.label(field.label)) \(field.value)"))
            }
        }
    }

    private static let heroValueSize: CGFloat = 18
    private static let heroUnitSize: CGFloat = 12

    private func settingValue(for field: MetadataField) -> some View {
        let largeFont = Font.system(size: Self.heroValueSize, weight: .semibold)
        let smallFont = Font.system(size: Self.heroUnitSize, weight: .semibold)
        let value = field.value
        let text: Text
        switch field.label {
        case "Aperture" where value.hasPrefix("f/"):
            text = Text("f/\(Text(String(value.dropFirst(2))).font(largeFont))").font(smallFont)
        case "Shutter" where value.hasPrefix("1/"):
            let remainder = String(value.dropFirst(2))
            let suffix = remainder.hasSuffix("s") ? "s" : ""
            let number = suffix.isEmpty ? remainder : String(remainder.dropLast())
            text = Text("1/\(Text(number).font(largeFont))\(suffix)").font(smallFont)
        case "ISO":
            text = Text("ISO\u{2009}\(Text(value).font(largeFont))").font(smallFont)
        default:
            text = Text(value).font(largeFont)
        }
        return text
            .foregroundStyle(.primary)
            .lineLimit(1)
            .textSelection(.enabled)
    }

    private func displayLabel(for field: MetadataField) -> String {
        switch field.label {
        case "Exposure comp.": return L10n.text("Exp. comp.")
        case "White balance": return L10n.text("WB")
        default: return L10n.label(field.label)
        }
    }

    func cameraLensLine(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
                .font(.subheadline)
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            VStack(spacing: 2) {
                if let cameraName { metadataValue(cameraName) }
                if let lensName { metadataValue(lensName) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func metadataValue(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
    }
}
