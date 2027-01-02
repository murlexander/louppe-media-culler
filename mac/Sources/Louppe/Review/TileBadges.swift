import SwiftUI

/// The color label as a swatch, or its name with Differentiate Without Color.
/// `isCompact` shortens the name to the swatch's size (Browser's narrow
/// places), so that setting never leaves color as the only cue.
struct TileColorLabelBadge: View {
    let state: PhotoItemColorLabelState
    var showsName = false
    var isCompact = false

    var body: some View {
        if showsName, isCompact, case .label(let label) = state {
            Text(label.localizedAbbreviation)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: TileBadgeLayout.height - 4)
                .frame(width: TileBadgeLayout.height, height: TileBadgeLayout.height)
                .mediaBadgeBackdrop(RoundedRectangle(cornerRadius: 6, style: .continuous), role: .text)
        } else if showsName, !isCompact {
            Text(state.displayName)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .frame(height: TileBadgeLayout.height)
                .mediaBadgeBackdrop(Capsule(), role: .text)
        } else {
            ColorLabelMark(state: state)
                .frame(width: TileBadgeLayout.height, height: TileBadgeLayout.height)
                .mediaBadgeBackdrop(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// The star count as a capsule; `isVertical` stacks the star over the count
/// where Browser's column beside portrait media is narrower than the capsule.
struct TileStarBadge: View {
    let state: PhotoItemStarRatingState
    var isVertical = false

    var body: some View {
        if isVertical {
            VStack(spacing: 0) {
                Image(systemName: "star.fill")
                    .font(.system(size: TileBadgeLayout.iconSize, weight: .semibold))
                Text(count)
                    .font(.system(size: TileBadgeLayout.iconSize, weight: .semibold))
            }
            .padding(.vertical, 4)
            .frame(width: TileBadgeLayout.height)
            .mediaBadgeBackdrop(Capsule())
        } else {
            Group {
                switch state {
                case .unrated:
                    EmptyView()
                case .stars(let rating):
                    HStack(spacing: 1) {
                        Image(systemName: "star.fill")
                        Text(L10n.number(rating.count))
                    }
                case .mixed:
                    Text("★–")
                }
            }
            .font(.system(size: TileBadgeLayout.iconSize, weight: .semibold))
            .padding(.horizontal, 5)
            .frame(height: TileBadgeLayout.height)
            .mediaBadgeBackdrop(Capsule())
        }
    }

    private var count: String {
        switch state {
        case .unrated: ""
        case .stars(let rating): L10n.number(rating.count)
        case .mixed: "–"
        }
    }
}
