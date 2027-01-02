import AppKit
import SwiftUI

enum TileBadgeLayout {
    static let height: CGFloat = 20
    static let inset: CGFloat = 6
    static let spacing: CGFloat = 3
    static let iconSize: CGFloat = 11
    static let decisionTargetSize: CGFloat = 40
    static let cueTargetHeight: CGFloat = 36
    static let maximumCueRowWidth: CGFloat = 4 * height + 3 * spacing

    /// The Grid decision target in a photo's local, leading-to-trailing frame.
    /// It sits at the photo's top trailing corner, and on short photos (wide
    /// panoramas) it grows upward instead of below the photo, where the
    /// filename caption owns the clicks.
    static func decisionTarget(inPhoto photo: CGRect) -> CGRect {
        let bottom = min(photo.minY + inset + decisionTargetSize, photo.maxY)
        return CGRect(x: photo.maxX - inset - decisionTargetSize, y: bottom - decisionTargetSize,
                      width: decisionTargetSize, height: decisionTargetSize)
    }

    /// The visible decision badge: the photo's top trailing corner, raised
    /// above a photo too short to hold it, never over the caption below.
    static func decisionBadge(inPhoto photo: CGRect) -> CGRect {
        let top = min(photo.minY + inset, photo.maxY - height - 2)
        return CGRect(x: photo.maxX - inset - height, y: top, width: height, height: height)
    }

    /// One Browser metadata badge (stars or color label): its natural size,
    /// and the size of the form it takes when offered a narrower width.
    /// `isCompactBesideMedia`: the side column always shows the compact form
    /// (a color label, so one strip never mixes names and abbreviations).
    struct BrowserBadgeSizing {
        let ideal: CGSize
        var isCompactBesideMedia = false
        let fitting: (CGFloat) -> CGSize
    }

    struct BrowserBadgePlan: Equatable {
        var decision: CGRect?
        var metadata: [CGRect]
        var duration: CGRect?
        /// The quality-cue icons and their whole 36-point hover area.
        var cues: CGRect?
    }

    /// Browser badge rectangles in a slot's leading-to-trailing frame.
    /// Fixed first: the decision at the media's top trailing corner, the
    /// measured duration at bottom trailing (centered when it is wider than
    /// the media's inset width, so it overhangs both edges evenly; it keeps
    /// the trailing inset where the side column would otherwise pass it), the
    /// measured cue icons at bottom leading, its icons wrapped to stay
    /// inside the slot (where two icons need more than a narrow photo's
    /// width, the button ends at the selection outline and overhangs the
    /// leading edge, away from the side column). With a bottom row the top
    /// row rises above a short
    /// photo (and on a very short one the bottom row drops below it), so the
    /// rows never meet. Stars and color label, in order, then avoid all of
    /// those:
    /// 1. beside the decision on the top row when both fit;
    /// 2. otherwise in a column past a narrow portrait's trailing edge, by
    ///    the decision's corner: that one side, so the badges line up down
    ///    the strip. It may reach `overhang` points past the slot. Stars
    ///    keep their capsule when that fits, else stack upright; a color name
    ///    is always shortened there. The column ends a badge gap above a
    ///    duration or cue icons that come within the selection outline's
    ///    width of the media's trailing edge, so the two never read as
    ///    one line;
    /// 3. otherwise wrapped onto the media, first full forms, then compact
    ///    ones.
    /// Nothing overlaps unless even the compact forms can't fit (last resort).
    static func browserBadges(slot: CGRect, media: CGRect, showsDecision: Bool,
                              metadata: [BrowserBadgeSizing], durationWidth: CGFloat?,
                              cues: ((CGFloat) -> CGSize)? = nil, reservesBottomRow: Bool,
                              overhang: CGFloat = 0) -> BrowserBadgePlan {
        let bottomY = media.maxY - inset - height
        var cueRect = cues.flatMap { fit -> CGRect? in
            // Up to the selection outline, but always room for two icons.
            let end = media.maxX - ReviewTileMetrics.selectionLineWidth
            let size = fit(max(2 * height + spacing + 0.5, end - media.minX - inset))
            guard size.width >= 1, size.height >= 1 else { return nil }
            // Wider than a narrow photo: it still ends at the outline, clear
            // of the side column, and overhangs the leading edge instead.
            return CGRect(x: min(media.minX + inset, end - size.width), y: media.maxY - inset - size.height,
                          width: size.width, height: size.height)
        }
        var duration = durationWidth.map { width in
            let x = width > media.width - 2 * inset ? media.midX - width / 2 : media.maxX - inset - width
            return CGRect(x: x, y: bottomY, width: width, height: height)
        }
        let hasBottomRow = duration != nil || cueRect != nil || reservesBottomRow
        let bottomTop = min(bottomY, cueRect?.minY ?? bottomY)
        let topY = max(slot.minY, hasBottomRow
            ? min(media.minY + inset, bottomTop - spacing - height)
            : min(media.minY + inset, media.maxY - height - 2))
        // A photo too short for both rows: the bottom row drops below the top one.
        let floor = topY + height + spacing
        if let rect = cueRect, rect.minY < floor { cueRect?.origin.y = floor }
        if let rect = duration, rect.minY < floor { duration?.origin.y = floor }
        let decision = showsDecision
            ? CGRect(x: media.maxX - inset - height, y: topY, width: height, height: height) : nil
        var obstacles = [decision, duration, cueRect].compactMap { $0 }
        let start = media.minX + inset
        let rowsEnd = hasBottomRow ? bottomTop - spacing : media.maxY
        func rowY(_ row: Int) -> CGFloat { topY + CGFloat(row) * (height + spacing) }
        func rowEnd(_ row: Int) -> CGFloat {
            row == 0 ? (decision.map { $0.minX - spacing } ?? media.maxX - inset) : media.maxX - inset
        }
        func onMedia(rows: Int, compact: Bool, bounded: Bool) -> [CGRect]? {
            var ends: [CGFloat] = []
            var rects: [CGRect] = []
            for badge in metadata {
                var row = 0
                while true {
                    guard row < rows else { return nil }
                    if bounded, row > 0, rowY(row) + height > rowsEnd { return nil }
                    if row == ends.count { ends.append(start) }
                    let x = ends[row] == start ? start : ends[row] + spacing
                    var rect = CGRect(origin: CGPoint(x: x, y: rowY(row)), size: badge.ideal)
                    func stepPastObstacles() {
                        while let obstacle = (obstacles + rects).first(where: { rect.insetBy(dx: 0.25, dy: 0.25).intersects($0) }) {
                            rect.origin.x = obstacle.maxX + spacing
                        }
                    }
                    func compactIfNeeded() {
                        if compact, rect.maxX > rowEnd(row) { rect.size = badge.fitting(rowEnd(row) - rect.minX) }
                    }
                    compactIfNeeded()
                    stepPastObstacles()
                    compactIfNeeded()
                    stepPastObstacles()
                    let fits = rect.height <= height + 0.5 && rect.maxX <= rowEnd(row) + 0.5
                    let inColumn = rect.maxX <= slot.maxX + overhang + 0.5
                    if fits || (!bounded && row > 0 && ends[row] == start && inColumn) {
                        rects.append(rect)
                        ends[row] = rect.maxX
                        break
                    }
                    row += 1
                }
            }
            return rects
        }
        func besideMedia() -> [CGRect]? {
            let end = slot.maxX + overhang - (overhang > 0 ? 0 : 1)
            let edge = media.maxX + spacing
            let available = end - edge
            guard available >= height else { return nil }
            // A duration reaching the media's trailing edge: side by side
            // with it a badge reads as part of its line, so the column ends
            // a gap above. (Cue icons stop at the selection outline.)
            let outline = ReviewTileMetrics.selectionLineWidth
            let lowest = obstacles.filter { $0 != decision && $0.maxX > media.maxX - outline }
                .map { $0.minY - spacing }.min() ?? slot.maxY
            var y = topY
            var rects: [CGRect] = []
            for badge in metadata {
                let size = badge.isCompactBesideMedia ? badge.fitting(height)
                    : badge.ideal.width <= available ? badge.ideal : badge.fitting(available)
                guard size.width <= available + 0.5 else { return nil }
                rects.append(CGRect(x: edge, y: y, width: size.width, height: size.height))
                y += size.height + spacing
            }
            return y - spacing <= min(slot.maxY, lowest) + 0.5 ? rects : nil
        }
        func placed() -> [CGRect]? {
            onMedia(rows: 1, compact: false, bounded: true)
                ?? besideMedia()
                ?? onMedia(rows: .max, compact: false, bounded: true)
                ?? onMedia(rows: .max, compact: true, bounded: true)
        }
        var rects = placed()
        // Stars and label need the height beside a centered duration that
        // reaches past the media: the pill keeps its trailing inset instead.
        if rects == nil, let centered = duration, centered.maxX > media.maxX - ReviewTileMetrics.selectionLineWidth {
            let inside = centered.offsetBy(dx: media.maxX - inset - centered.maxX, dy: 0)
            obstacles = [decision, inside, cueRect].compactMap { $0 }
            rects = placed()
            if rects == nil { obstacles = [decision, centered, cueRect].compactMap { $0 } } else { duration = inside }
        }
        return BrowserBadgePlan(decision: decision, metadata: rects ?? onMedia(rows: .max, compact: true, bounded: false) ?? [],
                                duration: duration, cues: cueRect)
    }

    /// The Grid Play button's whole target, centered on the fitted media.
    static let playbackTargetSize: CGFloat = 48
    /// The drawn Play circle (a large circular glass button) inside that target.
    static let playbackButtonSize: CGFloat = 36

    /// What Grid draws over a tile besides stars and label; each is kept clear.
    struct GridControls: Equatable {
        /// The cue icons' 36-point hover area, at the bottom leading corner.
        var reservesCueRow = false
        /// Play sits at the media's center.
        var showsPlayback = false
        /// An audio tile's caption ("Audio", its type) sits below Play.
        var reservesCaption = false
    }

    /// A Grid badge's two forms: full (the star capsule, a color name or
    /// swatch) and compact (stars upright, the name abbreviated).
    struct GridBadgeForms: Equatable {
        var full: CGSize
        var compact: CGSize
    }

    /// Grid stars and color label (in priority order) in the fitted media's
    /// leading-to-trailing frame; nil drops a badge.
    /// Every badge stays inside the media.
    /// 1. The contact-sheet row at the top leading corner, kept wherever its
    ///    badges clear the drawn decision, Play, the duration, an audio
    ///    caption and the cue icons, and no badge is centered on the cues' hover area.
    /// 2. Otherwise a layout of their own on the media: each badge full or
    ///    compact, down the leading edge or beside the badge before it, a
    ///    badge gap from the decision, Play, the duration and the cue icons,
    ///    and never centered on a control's target (a click on a badge
    ///    selects the photo). Very narrow media get a smaller leading inset.
    /// 3. Where both can't fit, the label goes first, then the stars: a
    ///    badge never covers a control.
    static func gridBadges(media: CGRect, metadata: [GridBadgeForms], durationSize: CGSize?,
                           controls: GridControls) -> [CGRect?] {
        let decision = decisionBadge(inPhoto: media)
        let duration = durationSize.map {
            CGRect(x: media.maxX - inset - $0.width, y: media.maxY - inset - $0.height, width: $0.width, height: $0.height)
        }
        let play = controls.showsPlayback
            ? CGRect(x: media.midX - playbackButtonSize / 2, y: media.midY - playbackButtonSize / 2,
                     width: playbackButtonSize, height: playbackButtonSize)
            : nil

        let cueIcons = controls.reservesCueRow
            ? CGRect(x: media.minX + inset, y: media.maxY - inset - height, width: maximumCueRowWidth, height: height)
            : nil
        let cueTarget = controls.reservesCueRow
            ? CGRect(x: media.minX + inset, y: media.maxY - inset - cueTargetHeight,
                     width: maximumCueRowWidth, height: cueTargetHeight)
            : nil
        // The audio caption's whole band below Play (AudioUnderPlaybackLayout).
        let caption = play.flatMap { play -> CGRect? in
            guard controls.reservesCaption else { return nil }
            let top = play.maxY + spacing
            return CGRect(x: media.minX + inset, y: top, width: media.width - 2 * inset, height: media.maxY - inset - top)
        }
        let drawn = [decision, duration, play, caption].compactMap { $0 }

        var x = media.minX + inset
        let row = metadata.map { forms -> CGRect in
            defer { x += forms.full.width + spacing }
            return CGRect(origin: CGPoint(x: x, y: media.minY + inset), size: forms.full)
        }
        // The decision symbol's circle sits about 2 points inside its frame.
        let mark = decision.insetBy(dx: 2, dy: 2)
        let rowObstacles = [mark, duration, play, caption, cueIcons].compactMap { $0 }
        if row.allSatisfy({ rect in
            media.insetBy(dx: -0.5, dy: -0.5).contains(rect)
                && !rowObstacles.contains { $0.insetBy(dx: 0.5, dy: 0.5).intersects(rect) }
                && !(cueTarget?.contains(CGPoint(x: rect.midX, y: rect.midY)) ?? false)
        }) { return row }

        let visible = drawn + [cueIcons].compactMap { $0 }
        let targets = [decisionTarget(inPhoto: media), play, cueTarget].compactMap { $0 }
        // A compact badge's center stays outside the decision's 40-point target where it can.
        let edge = max(3, min(inset, media.width - decisionTargetSize - inset - height / 2 - 1))
        let top = max(decision.minY, media.minY)
        let bottom = media.maxY - 2

        func fits(_ rect: CGRect, beside placed: [CGRect]) -> Bool {
            guard rect.minX >= media.minX + edge - 0.01, rect.maxX <= media.maxX - edge + 0.01,
                  rect.minY >= top - 0.01, rect.maxY <= bottom + 0.01 else { return false }
            let padded = rect.insetBy(dx: -spacing + 0.25, dy: -spacing + 0.25)
            guard !(visible + placed).contains(where: { $0.intersects(padded) }) else { return false }
            return !targets.contains { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        /// One badge's places, top first: at the leading edge or beside a
        /// placed badge, at the top or just past whatever ends above.
        func places(_ forms: GridBadgeForms, beside placed: [CGRect]) -> [CGRect] {
            var rects: [CGRect] = []
            for size in [forms.full, forms.compact] {
                let ys = [top] + (visible + placed).map { $0.maxY + spacing }
                    + targets.map { $0.maxY - size.height / 2 + 0.5 }
                // The leading edge, or just past a placed badge or a control.
                let xs = [media.minX + edge] + (placed + visible + targets).map { $0.maxX + spacing }
                for y in ys where y >= top {
                    for x in xs { rects.append(CGRect(origin: CGPoint(x: x, y: y), size: size)) }
                }
            }
            // Stable: higher first, then full before compact, leading edge first.
            return rects.enumerated().sorted { ($0.element.minY, $0.offset) < ($1.element.minY, $1.offset) }
                .map(\.element).filter { fits($0, beside: placed) }
        }
        func layout(_ indices: [Int], beside placed: [CGRect] = []) -> [Int: CGRect]? {
            guard let index = indices.first else { return [:] }
            for rect in places(metadata[index], beside: placed) {
                if var rest = layout(Array(indices.dropFirst()), beside: placed + [rect]) {
                    rest[index] = rect
                    return rest
                }
            }
            return nil
        }
        let all = Array(metadata.indices)
        let choices = (0..<all.count).map { Array(all.dropLast($0)) } + all.dropFirst().map { [$0] }
        for indices in choices {
            if let placed = layout(indices) { return metadata.indices.map { placed[$0] } }
        }
        return metadata.map { _ in nil }
    }
}

#if LOUPPE_TEST_SEAMS
/// Marker views cost real time in every tile of a scroll. The feel tests turn
/// them off and read which revisions last rendered with pixels instead.
@MainActor
enum TileEvidence {
    static var mountsMarkers = true
    static var rendered: [PhotoContentRevision: Bool]?

    static func note(_ revision: PhotoContentRevision, hasImage: Bool) { rendered?[revision] = hasImage }
}
#endif
