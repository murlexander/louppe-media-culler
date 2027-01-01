import SwiftUI

private let thumbnailCornerRadius = ReviewTileMetrics.mediaCornerRadius

struct MediaDurationBadge: View {
    let duration: TimeInterval?

    var body: some View {
        Text(MediaDurationFormat.display(duration))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: TileBadgeLayout.height)
            .mediaBadgeBackdrop(Capsule(), role: .glyph)
            .shadow(radius: 1)
    }
}

struct TextThumbnail: View {
    let type: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 28, weight: .light))
            Text(type)
                .font(.system(size: 14, design: .serif))
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground)
    }
}

/// A playable audio file, which has no picture. It stays out of ImagePipeline,
/// whose thumbnail queue is for photos and video first frames.
struct AudioThumbnail: View {
    let type: String
    let duration: TimeInterval?
    /// Grid's Play sits at the center: the waveform goes under it and the
    /// text below its target, dropping lines that would reach the duration.
    /// Browser's short slot drops text rather than run it into the decision
    /// and duration badges.
    let isGrid: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: thumbnailCornerRadius)
            .fill(Color(nsColor: .quaternaryLabelColor))
            .overlay {
                if isGrid {
                    AudioUnderPlaybackLayout {
                        waveform
                        ViewThatFits(in: .vertical) {
                            captions(lines: 2)
                            captions(lines: 1)
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .multilineTextAlignment(.center)
                        // Measures the duration badge drawn over this tile.
                        MediaDurationBadge(duration: duration).hidden()
                    }
                } else {
                    ViewThatFits(in: .vertical) {
                        content(lines: 2)
                        content(lines: 1)
                        content(lines: 0)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .padding(.vertical, TileBadgeLayout.inset + TileBadgeLayout.height)
                }
            }
    }

    private var waveform: some View {
        Image(systemName: "waveform")
            .font(.system(size: 25, weight: .medium))
            .foregroundStyle(.secondary)
    }

    private func captions(lines: Int) -> some View {
        VStack(spacing: 2) {
            Text(L10n.text("Audio"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            if lines > 1 {
                Text(type)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func content(lines: Int) -> some View {
        VStack(spacing: 7) {
            waveform
            if lines > 0 {
                Text(L10n.text("Audio"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if lines > 1 {
                Text(type)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// The waveform (first subview) at the center, under Grid's Play; the
/// captions (second) below Play, centered, or moved toward the leading
/// edge just enough to clear the duration (third, measured, not drawn);
/// otherwise above the duration's row, with as many lines as fit.
private struct AudioUnderPlaybackLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
        let inset = TileBadgeLayout.inset, spacing = TileBadgeLayout.spacing
        let durationSize = subviews[2].sizeThatFits(.unspecified)
        let duration = CGRect(x: bounds.maxX - inset - durationSize.width, y: bounds.maxY - inset - durationSize.height,
                              width: durationSize.width, height: durationSize.height)
        subviews[2].place(at: duration.origin, anchor: .topLeading, proposal: ProposedViewSize(duration.size))
        let top = bounds.midY + TileBadgeLayout.playbackButtonSize / 2 + spacing
        let width = max(0, bounds.width - 2 * inset)
        for bottom in [bounds.maxY - inset, duration.minY - spacing] {
            var room = bottom - top
            while room > 0 {
                let size = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: room))
                guard size.height > 0.5 else { break }
                var rect = CGRect(x: bounds.midX - size.width / 2, y: top, width: size.width, height: size.height)
                if rect.maxY > duration.minY - spacing + 0.5 {
                    rect.origin.x = min(rect.minX, duration.minX - spacing - size.width)
                }
                if rect.minX >= bounds.minX + inset - 0.5 {
                    subviews[1].place(at: rect.origin, anchor: .topLeading, proposal: ProposedViewSize(rect.size))
                    return
                }
                room = size.height - 1
            }
        }
        subviews[1].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top, proposal: .zero)
    }
}

struct UnsupportedThumbnail: View {
    let type: String

    var body: some View {
        RoundedRectangle(cornerRadius: thumbnailCornerRadius)
            .fill(Color(nsColor: .quaternaryLabelColor))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "doc.questionmark")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("File isn't supported"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(type)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
                .padding(6)
            }
    }
}
