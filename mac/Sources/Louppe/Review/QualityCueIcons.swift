import SwiftUI

/// Holds a native tooltip and takes no clicks: those go to the photo beneath.
final class HoverLabel: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The cue icons and their 36-point hover area, flowing onto more rows where
/// the offered width is narrow (Browser).
struct QualityCueIconRow: View {
    let symbols: [String]

    var body: some View {
        CueIconFlowLayout {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, symbol in
                Image(systemName: symbol)
                    .frame(width: TileBadgeLayout.height, height: TileBadgeLayout.height)
                    .mediaBadgeBackdrop(Circle(), role: .glyph)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: TileBadgeLayout.iconSize, weight: .medium))
        .frame(minWidth: 36, minHeight: TileBadgeLayout.cueTargetHeight, alignment: .bottomLeading)
    }
}

private struct CueIconFlowLayout: Layout {
    private func columns(_ width: CGFloat?, count: Int) -> Int {
        let step = TileBadgeLayout.height + TileBadgeLayout.spacing
        guard let width, width.isFinite else { return max(1, count) }
        return max(1, min(count, Int((width + TileBadgeLayout.spacing) / step)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let columns = columns(proposal.width, count: subviews.count)
        let rows = (subviews.count + columns - 1) / columns
        let step = TileBadgeLayout.height + TileBadgeLayout.spacing
        return CGSize(width: CGFloat(columns) * step - TileBadgeLayout.spacing,
                      height: CGFloat(rows) * step - TileBadgeLayout.spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columns(bounds.width, count: subviews.count)
        let step = TileBadgeLayout.height + TileBadgeLayout.spacing
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(index % columns) * step,
                                      y: bounds.minY + CGFloat(index / columns) * step),
                          anchor: .topLeading, proposal: ProposedViewSize(width: TileBadgeLayout.height,
                                                                         height: TileBadgeLayout.height))
        }
    }
}
