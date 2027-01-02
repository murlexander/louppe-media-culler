import SwiftUI

/// Every file and unmatched item is its own lazy row, so a route of 10,000
/// files realizes only the visible ones.
struct MultiDestinationPlanPreviewList: View {
    let plan: MultiDestinationExportPlan

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(plan.routes) { route in
                Section {
                    ForEach(route.files) { file in
                        Text(Self.filePreviewText(file))
                            .font(.caption.monospaced())
                            .foregroundStyle(file.role == .media ? .primary : .secondary)
                            .textSelection(.enabled)
                            .padding(.top, 5)
                    }
                    Divider()
                        .padding(.vertical, 14)
                } header: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(route.route.predicate.displayName) → \(route.destination.path)")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(Self.routeCountText(route))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if plan.unmatchedNames.isEmpty {
                    Text(L10n.text("Every current item is routed exactly once."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                } else {
                    // Offsets, not names, identify rows: unmatched items in
                    // different subfolders can share a display name.
                    ForEach(plan.unmatchedNames.indices, id: \.self) { index in
                        Text(plan.unmatchedNames[index])
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(.top, 3)
                    }
                }
            } header: {
                Text(L10n.text("Unmatched — not copied"))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if let xmp = plan.xmpPlan {
                Divider()
                    .padding(.vertical, 14)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("XMP sidecars"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(L10n.plural(
                        "%lld existing · %lld to create · %lld to update · %lld application packets copied unchanged",
                        counts: [xmp.existingRecognizedPacketCount, xmp.count(.create),
                                 xmp.count(.update), xmp.applicationPacketCount]
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !xmp.issueFamilies.isEmpty {
                        warningText(L10n.plural("%lld sidecar families are skipped after safety checks; listed media files still copy.", xmp.issueFamilies.count))
                    }
                }
            }
        }
    }

    static func routeCountText(
        _ route: MultiDestinationExportPlan.RoutePreview
    ) -> String {
        L10n.plural("%lld items · %lld media files", counts: [route.itemCount, route.mediaFileCount])
    }

    static func filePreviewText(
        _ file: MultiDestinationExportPlan.RoutePreview.FilePreview
    ) -> String {
        let copy = file.sourcePath == file.destinationPath
            ? file.sourcePath
            : "\(file.sourcePath) → \(file.destinationPath)"
        switch file.role {
        case .media: return copy
        case .applicationXMP: return L10n.text("\(copy) (XMP application packet)")
        case .preparedXMP: return L10n.text("\(copy) (prepared XMP sidecar)")
        case .retiredXMPSource: return L10n.text("\(copy) (XMP safety record)")
        }
    }
}
