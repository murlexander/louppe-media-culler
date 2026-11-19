import SwiftUI

struct XMPConflictResolverView: View {
    let conflicts: [XMPSameStemConflictDescriptor]
    let onCancel: () -> Void
    let onApply: ([XMPConflictResolutionRequest]) -> Void

    @State private var choices: [String: XMPConflictResolutionChoice]

    init(
        conflicts: [XMPSameStemConflictDescriptor],
        onCancel: @escaping () -> Void,
        onApply: @escaping ([XMPConflictResolutionRequest]) -> Void
    ) {
        self.conflicts = conflicts
        self.onCancel = onCancel
        self.onApply = onApply
        // A real plan emits one row per sidecar family, but this must not be
        // the place a malformed internal list becomes a crash — SessionStore's
        // mutation boundary already rejects duplicate and overlapping rows.
        _choices = State(initialValue: Dictionary(
            conflicts.map { ($0.id, .skip) },
            uniquingKeysWith: { first, _ in first }
        ))
    }

    var body: some View {
        SheetForm(title: L10n.text("Resolve RAW + JPEG Metadata")) {
            Text(L10n.text("These same-name files have different review metadata. Capture One and other sidecar workflows share one XMP metadata set."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(conflicts) { conflict in
                    conflictRow(conflict)
                    if conflict.id != conflicts.last?.id { Divider() }
                }
            }
            .padding(.vertical, 2)

            HStack {
                Text(L10n.text("Apply the same choice to all conflicts"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu(L10n.text("Apply to All…")) {
                    Button(L10n.text("Skip XMP for all")) { applyToAll(.skip) }
                    Button(L10n.text("Use RAW metadata for all")) { applyToAll(.useRAW) }
                    Button(L10n.text("Use JPEG metadata for all")) { applyToAll(.useJPEG) }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .tint(Color.secondary)
            }

            Text(L10n.text("RAW or JPEG sets both files’ decision, stars, and color in one undoable action. XMP is written only after you review and confirm a new plan."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

        } actions: {
            SheetActions {
                SheetCancelButton { onCancel() }
                SheetPrimaryButton(L10n.text("Apply Resolutions"), runsOnReturn: true) {
                    onApply(conflicts.map {
                        XMPConflictResolutionRequest(
                            conflict: $0,
                            choice: choices[$0.id] ?? .skip
                        )
                    })
                }
                .disabled(!hasActionableChoice)
            }
        }
        .frame(width: 640, height: 620)
    }

    private func conflictRow(
        _ conflict: XMPSameStemConflictDescriptor
    ) -> some View {
        let raw = conflict.rawMember
        let jpeg = conflict.jpegMember
        let title = conflictTitle(conflict)
        let resolutionLabel = L10n.text("Resolution for \(title)")
        return VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(title)
                .accessibilityAddTraits(.isHeader)

            metadataComparison([raw, jpeg].compactMap { $0 }, differing: conflict.differingDimensions)

            Picker(
                resolutionLabel,
                selection: choiceBinding(for: conflict.id)
            ) {
                Text(L10n.text("Keep separate and skip this XMP"))
                    .tag(XMPConflictResolutionChoice.skip)
                Text(L10n.text("Use RAW metadata for both"))
                    .tag(XMPConflictResolutionChoice.useRAW)
                    .accessibilityLabel(
                        L10n.text("Use RAW metadata for both. Change \(jpeg?.filename ?? "the JPEG") to match \(raw?.filename ?? "the RAW").")
                    )
                Text(L10n.text("Use JPEG metadata for both"))
                    .tag(XMPConflictResolutionChoice.useJPEG)
                    .accessibilityLabel(
                        L10n.text("Use JPEG metadata for both. Change \(raw?.filename ?? "the RAW") to match \(jpeg?.filename ?? "the JPEG").")
                    )
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityLabel(resolutionLabel)
        }
        .accessibilityElement(children: .contain)
    }

    func metadataComparison(
        _ members: [XMPSameStemConflictDescriptor.Member],
        differing: Set<XMPMetadataDimension>
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow {
                    Text(L10n.text("Type"))
                    Text(L10n.text("File"))
                    Text(L10n.text("Decision"))
                    Text(L10n.text("Stars"))
                    Text(L10n.text("Color"))
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

                ForEach(members) { member in
                    metadataRow(member, differing: differing)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(members) { member in
                    compactMetadata(member, differing: differing)
                }
            }
        }
        .font(.callout)
    }

    private func metadataRow(
        _ member: XMPSameStemConflictDescriptor.Member,
        differing: Set<XMPMetadataDimension>
    ) -> some View {
        GridRow {
            mediaType(member)
                .accessibilityHidden(true)
            // GridRow applies modifiers to each cell. Speak the row once from its filename.
            filename(member)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(metadataDescription(member))
            decisionValue(
                member.metadata.rating,
                differs: differing.contains(.decision)
            )
            .accessibilityHidden(true)
            starValue(
                member.metadata.starRating,
                differs: differing.contains(.stars)
            )
            .accessibilityHidden(true)
            colorValue(
                member.metadata.colorLabel,
                differs: differing.contains(.color)
            )
            .accessibilityHidden(true)
        }
    }

    private func compactMetadata(
        _ member: XMPSameStemConflictDescriptor.Member,
        differing: Set<XMPMetadataDimension>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            mediaType(member)
            filename(member)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent(L10n.text("Decision")) {
                decisionValue(member.metadata.rating, differs: differing.contains(.decision))
            }
            LabeledContent(L10n.text("Stars")) {
                starValue(member.metadata.starRating, differs: differing.contains(.stars))
            }
            LabeledContent(L10n.text("Color")) {
                colorValue(member.metadata.colorLabel, differs: differing.contains(.color))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metadataDescription(member))
    }

    private func mediaType(_ member: XMPSameStemConflictDescriptor.Member) -> some View {
        Text(member.role == .raw ? "RAW" : "JPEG")
            .font(.caption.weight(.semibold))
    }

    private func filename(_ member: XMPSameStemConflictDescriptor.Member) -> some View {
        Text(member.filename)
            .help(member.exactPath.url.path)
    }

    private func metadataDescription(_ member: XMPSameStemConflictDescriptor.Member) -> String {
        L10n.text("\(member.role == .raw ? "RAW" : "JPEG"), \(member.filename), decision \(decisionLabel(member.metadata.rating)), \(starsLabel(member.metadata.starRating)), color \(colorLabel(member.metadata.colorLabel))")
    }

    private func decisionValue(_ rating: Rating, differs: Bool) -> some View {
        HStack(spacing: 5) {
            RatingBadge(rating: rating, size: 13)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(decisionLabel(rating))
        }
        .fontWeight(differs ? .semibold : .regular)
        .foregroundStyle(differs ? Color.primary : Color.secondary)
    }

    private func starValue(
        _ rating: StarRating?,
        differs: Bool
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: rating == nil ? "star" : "star.fill")
                .foregroundStyle(
                    rating == nil ? Color.secondary : Color.louppeAccent
                )
                .accessibilityHidden(true)
            Text(starsLabel(rating))
        }
        .fontWeight(differs ? .semibold : .regular)
        .foregroundStyle(differs ? Color.primary : Color.secondary)
    }

    private func colorValue(
        _ label: PhotoColorLabel?,
        differs: Bool
    ) -> some View {
        HStack(spacing: 5) {
            ColorLabelMark(state: label.map(PhotoItemColorLabelState.label) ?? .none)
            Text(colorLabel(label))
        }
        .fontWeight(differs ? .semibold : .regular)
        .foregroundStyle(differs ? Color.primary : Color.secondary)
    }

    private func choiceBinding(
        for id: String
    ) -> Binding<XMPConflictResolutionChoice> {
        Binding(
            get: { choices[id] ?? .skip },
            set: { choices[id] = $0 }
        )
    }

    private var hasActionableChoice: Bool {
        choices.values.contains { $0 != .skip }
    }

    private func applyToAll(_ choice: XMPConflictResolutionChoice) {
        for conflict in conflicts { choices[conflict.id] = choice }
    }

    private func conflictTitle(
        _ conflict: XMPSameStemConflictDescriptor
    ) -> String {
        let name = conflict.rawMember?.filename
            ?? conflict.jpegMember?.filename
            ?? "RAW + JPEG"
        return (name as NSString).deletingPathExtension
    }

    private func decisionLabel(_ rating: Rating) -> String {
        switch rating {
        case .yes: return L10n.text("Yes")
        case .no: return L10n.text("No")
        case .undecided: return L10n.text("Unmarked")
        }
    }

    private func starsLabel(_ rating: StarRating?) -> String {
        guard let rating else { return L10n.text("Unrated") }
        return L10n.plural("%lld stars", rating.count)
    }

    private func colorLabel(_ label: PhotoColorLabel?) -> String {
        label?.localizedDisplayName ?? L10n.text("None")
    }
}
