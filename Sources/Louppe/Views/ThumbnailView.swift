import SwiftUI
import AppKit

private let thumbnailCornerRadius = ReviewTileMetrics.mediaCornerRadius

/// Shared visible geometry for badges in Browser and Grid tiles.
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
                    // Step past the cue icons, duration or a badge already placed.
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
        /// Quality cues may occupy the bottom leading corner (their 36-point hover area).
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

/// Where a tile draws its badges. Grid keeps them on the photo, one row
/// where it fits (`GridTileBadges`); Browser's short slots use `BrowserTileBadges`.
enum TileBadgePlacement: Equatable {
    case grid
    /// `reservesCueRow`: quality cues may occupy the photo's bottom leading corner.
    case browser(reservesCueRow: Bool)

    var isBrowser: Bool { self != .grid }
}

enum BrowserBadgeRole: Equatable {
    case decision, stars, label, duration, cues
}

private struct BrowserBadgeRoleKey: LayoutValueKey {
    static let defaultValue = BrowserBadgeRole.decision
}

/// Places Browser badges over the whole slot (`TileBadgeLayout.browserBadges`),
/// sharing the fitted media rectangle with `TilePhotoLayout`.
struct BrowserTileBadgeLayout: Layout {
    let imageSize: CGSize?
    let alignment: TileMediaAlignment
    let reservesBottomRow: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: ReviewCollectionMetrics.browserTileWidth,
                                                            height: ReviewCollectionMetrics.browserTileHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let media = TileMediaGeometry.fittedRect(in: bounds, imageSize: imageSize, alignment: alignment)
        let roles = subviews.map { $0[BrowserBadgeRoleKey.self] }
        let metadata = subviews.indices.filter { roles[$0] == .stars || roles[$0] == .label }
        let cueIndex = roles.firstIndex(of: .cues)
        let plan = TileBadgeLayout.browserBadges(
            slot: bounds, media: media, showsDecision: roles.contains(.decision),
            metadata: metadata.map { index in
                TileBadgeLayout.BrowserBadgeSizing(ideal: subviews[index].sizeThatFits(.unspecified),
                                                   isCompactBesideMedia: roles[index] == .label) {
                    subviews[index].sizeThatFits(ProposedViewSize(width: $0, height: nil))
                }
            },
            durationWidth: roles.firstIndex(of: .duration).map { subviews[$0].sizeThatFits(.unspecified).width },
            cues: cueIndex.map { index in { subviews[index].sizeThatFits(ProposedViewSize(width: $0, height: nil)) } },
            reservesBottomRow: reservesBottomRow,
            // Up to 4 points short of the 122-point column's edge.
            overhang: ReviewCollectionMetrics.browserHorizontalInset - 4)
        var rects: [Int: CGRect] = [:]
        for (index, rect) in zip(metadata, plan.metadata) { rects[index] = rect }
        if let index = roles.firstIndex(of: .decision) { rects[index] = plan.decision }
        if let index = roles.firstIndex(of: .duration) { rects[index] = plan.duration }
        if let cueIndex {
            rects[cueIndex] = plan.cues ?? CGRect(x: media.minX + TileBadgeLayout.inset,
                                                  y: media.maxY - TileBadgeLayout.inset, width: 0, height: 0)
        }
        for (index, subview) in subviews.enumerated() {
            guard let rect = rects[index] else { continue }
            subview.place(at: rect.origin, anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }
}

/// Browser's decision, stars, color label, duration and quality cues, laid
/// out together so none covers another or the cues' 36-point hover area. None
/// takes clicks; drags and selection belong to the media beneath.
struct BrowserTileBadges: View {
    let imageSize: CGSize?
    let alignment: TileMediaAlignment
    let reservesCueRow: Bool
    let showsDecision: Bool
    let ratingState: PhotoItemRatingState
    let starRatingState: PhotoItemStarRatingState
    let colorLabelState: PhotoItemColorLabelState
    let showsColorNames: Bool
    let duration: (TimeInterval?, MediaKind)?
    /// Interactive quality-cue icons; every other badge ignores clicks.
    var cues: AnyView?

    var body: some View {
        BrowserTileBadgeLayout(imageSize: imageSize, alignment: alignment,
                               reservesBottomRow: reservesCueRow) {
            if showsDecision {
                RatingBadge(rating: ratingState.effectiveRating, isMixed: ratingState == .mixed,
                            size: TileBadgeLayout.height)
                    .allowsHitTesting(false)
                    .browserBadgeRole(.decision)
            }
            if starRatingState != .unrated {
                // Upright only where the capsule can't fit beside a portrait.
                ViewThatFits(in: .horizontal) {
                    TileStarBadge(state: starRatingState)
                    TileStarBadge(state: starRatingState, isVertical: true)
                }
                .foregroundStyle(.white)
                .shadow(radius: 1)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .browserBadgeRole(.stars)
            }
            if colorLabelState != .none {
                // A color name too long for its place is shortened, never
                // replaced by a bare swatch; VoiceOver reads the label from
                // the tile itself.
                ViewThatFits(in: .horizontal) {
                    TileColorLabelBadge(state: colorLabelState, showsName: showsColorNames)
                    TileColorLabelBadge(state: colorLabelState, showsName: showsColorNames, isCompact: true)
                }
                .foregroundStyle(.white)
                .shadow(radius: 1)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .browserBadgeRole(.label)
            }
            if let duration {
                MediaDurationBadge(duration: duration.0, mediaKind: duration.1)
                    .allowsHitTesting(false)
                    .browserBadgeRole(.duration)
            }
            if let cues {
                cues.browserBadgeRole(.cues)
            }
        }
    }
}

/// What Grid's badges show; a change re-measures them.
struct GridTileBadgeContent: Hashable {
    var stars: PhotoItemStarRatingState
    var label: PhotoItemColorLabelState
    var showsColorNames: Bool
    var duration: String?
}

/// Places Grid's stars, color label and duration over the fitted media
/// (`TileBadgeLayout.gridBadges`); the duration keeps its corner. Badge
/// sizes are measured once per content, not on every placement.
struct GridTileBadgeLayout: Layout {
    let controls: TileBadgeLayout.GridControls
    let content: GridTileBadgeContent

    struct Cache {
        var content: GridTileBadgeContent
        var forms: [Int: TileBadgeLayout.GridBadgeForms]
        var duration: CGSize?
    }

    #if LOUPPE_TEST_SEAMS
    nonisolated(unsafe) static var didMeasure: (() -> Void)?
    #endif

    func makeCache(subviews: Subviews) -> Cache {
        #if LOUPPE_TEST_SEAMS
        Self.didMeasure?()
        #endif
        var cache = Cache(content: content, forms: [:], duration: nil)
        for (index, subview) in subviews.enumerated() {
            switch subview[BrowserBadgeRoleKey.self] {
            case .stars, .label:
                cache.forms[index] = TileBadgeLayout.GridBadgeForms(
                    full: subview.sizeThatFits(.unspecified),
                    compact: subview.sizeThatFits(ProposedViewSize(width: TileBadgeLayout.height, height: nil)))
            case .duration:
                cache.duration = subview.sizeThatFits(.unspecified)
            default:
                break
            }
        }
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if cache.content != content || cache.forms.count + (cache.duration == nil ? 0 : 1) != subviews.count {
            cache = makeCache(subviews: subviews)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let metadata = cache.forms.keys.sorted()
        let rects = TileBadgeLayout.gridBadges(media: bounds, metadata: metadata.compactMap { cache.forms[$0] },
                                               durationSize: cache.duration, controls: controls)
        for (index, rect) in zip(metadata, rects) {
            // A dropped badge takes its empty form (nothing drawn).
            subviews[index].place(at: rect?.origin ?? bounds.origin, anchor: .topLeading,
                                  proposal: ProposedViewSize(rect?.size ?? .zero))
        }
        if let index = subviews.indices.first(where: { subviews[$0][BrowserBadgeRoleKey.self] == .duration }),
           let size = cache.duration {
            subviews[index].place(
                at: CGPoint(x: bounds.maxX - TileBadgeLayout.inset, y: bounds.maxY - TileBadgeLayout.inset),
                anchor: .bottomTrailing, proposal: ProposedViewSize(size))
        }
    }
}

/// Grid's noninteractive stars, color label and duration.
struct GridTileBadges: View {
    let starRatingState: PhotoItemStarRatingState
    let colorLabelState: PhotoItemColorLabelState
    let showsColorNames: Bool
    let duration: (TimeInterval?, MediaKind)?
    let controls: TileBadgeLayout.GridControls

    var body: some View {
        GridTileBadgeLayout(controls: controls, content: GridTileBadgeContent(
            stars: starRatingState, label: colorLabelState, showsColorNames: showsColorNames,
            duration: duration.map { MediaDurationFormat.display($0.0) })) {
            if let duration {
                MediaDurationBadge(duration: duration.0, mediaKind: duration.1)
                    .browserBadgeRole(.duration)
            }
            if starRatingState != .unrated {
                // Full, upright, or nothing where the layout drops it.
                ViewThatFits(in: .horizontal) {
                    TileStarBadge(state: starRatingState)
                    TileStarBadge(state: starRatingState, isVertical: true)
                    Color.clear.frame(width: 0, height: 0)
                }
                .foregroundStyle(.white)
                .shadow(radius: 1)
                .browserBadgeRole(.stars)
            }
            if colorLabelState != .none {
                // Shortened where narrow, never a bare swatch with
                // Differentiate Without Color.
                ViewThatFits(in: .horizontal) {
                    TileColorLabelBadge(state: colorLabelState, showsName: showsColorNames)
                    TileColorLabelBadge(state: colorLabelState, showsName: showsColorNames, isCompact: true)
                    Color.clear.frame(width: 0, height: 0)
                }
                .foregroundStyle(.white)
                .shadow(radius: 1)
                .browserBadgeRole(.label)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Roles and test markers shared by Browser and Grid badge layouts.
private extension View {
    func browserBadgeRole(_ role: BrowserBadgeRole) -> some View {
        #if LOUPPE_TEST_SEAMS
        background { if TileEvidence.mountsMarkers { BrowserBadgeMarker(role: role).allowsHitTesting(false) } }
            .layoutValue(key: BrowserBadgeRoleKey.self, value: role)
        #else
        layoutValue(key: BrowserBadgeRoleKey.self, value: role)
        #endif
    }
}

#if LOUPPE_TEST_SEAMS
/// Placed-badge evidence for Browser geometry tests; no release view.
struct BrowserBadgeMarker: NSViewRepresentable {
    let role: BrowserBadgeRole

    func makeNSView(context: Context) -> MarkerView { MarkerView(role: role) }
    func updateNSView(_ nsView: MarkerView, context: Context) { nsView.role = role }

    final class MarkerView: NSView {
        var role: BrowserBadgeRole
        init(role: BrowserBadgeRole) {
            self.role = role
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

/// Places the Grid decision target (first subview) and its badge (second)
/// from `TileBadgeLayout`, so layout and drag hit testing share one rule.
struct DecisionBadgeLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rects = [TileBadgeLayout.decisionTarget(inPhoto: bounds), TileBadgeLayout.decisionBadge(inPhoto: bounds)]
        for (subview, rect) in zip(subviews, rects) {
            subview.place(at: rect.origin, anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }
}

/// A realized cell owns validated pixels even after the shared NSCache evicts
/// its entry. Only a content revision change retires those retained pixels.
struct ThumbnailImageState {
    private(set) var revision: PhotoContentRevision
    private(set) var image: NSImage?

    /// Returns whether a decode is needed. Cache misses never erase matching
    /// retained pixels, including when a lazy cell's task restarts on re-entry.
    mutating func prepare(revision: PhotoContentRevision, cached: NSImage?, hasVisualPreview: Bool) -> Bool {
        if self.revision != revision {
            self.revision = revision
            image = cached
        } else if let cached {
            image = cached
        }
        if !hasVisualPreview { image = nil }
        return hasVisualPreview && image == nil
    }

    mutating func accept(_ image: NSImage?, revision: PhotoContentRevision) {
        guard self.revision == revision else { return }
        self.image = image
    }
}

/// A tile's pixels, held by reference: taking cached pixels for the next photo
/// during its first render must not cause a second one.
@MainActor
final class RetainedThumbnail {
    var state: ThumbnailImageState?

    func image(for item: PhotoItem, revision: PhotoContentRevision) -> NSImage? {
        if state?.revision != revision {
            state = ThumbnailImageState(revision: revision, image: item.hasVisualPreview
                ? ImagePipeline.shared.cachedThumbnail(for: item) : nil)
        }
        return state?.image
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

/// Mounted-pixel evidence for the large-folder benchmark; no release view or
/// per-render counters. Background geometry follows the actual thumbnail tile.
struct ThumbnailRenderMarker: NSViewRepresentable {
    let revision: PhotoContentRevision
    let hasImage: Bool

    func makeNSView(context: Context) -> MarkerView {
        MarkerView(revision: revision, hasImage: hasImage)
    }

    func updateNSView(_ nsView: MarkerView, context: Context) {
        nsView.revision = revision
        nsView.hasImage = hasImage
    }

    final class MarkerView: NSView {
        var revision: PhotoContentRevision
        var hasImage: Bool

        init(revision: PhotoContentRevision, hasImage: Bool) {
            self.revision = revision
            self.hasImage = hasImage
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

/// Async-loading thumbnail tile with a yes/no/undecided badge overlay.
/// The whole photo fits inside the tile (letterboxed, never cropped).
struct ThumbnailView: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.mediaReadAccess) private var mediaReadAccess
    let item: PhotoItem
    var isCurrent: Bool
    /// Part of a multi-selection: same accent as the current photo, dimmed.
    var isSelected: Bool = false
    /// Grid supplies its own interactive badge above the tile's click target.
    var showsRatingBadge: Bool = true
    var videoPlayback: VideoPlaybackController?
    private let mediaAlignment: TileMediaAlignment
    private let badgePlacement: TileBadgePlacement
    private let browserCues: AnyView?
    /// Grid's own controls over the media, which its badges keep clear of.
    private let gridControls: TileBadgeLayout.GridControls
    private let tileOverlay: AnyView
    private let onImageSizeChange: (@MainActor (CGSize?, PhotoContentRevision, ObjectIdentifier) -> Void)?
    /// Scalar projections make metadata changes visible to SwiftUI even
    /// though the PhotoItem's lock-backed storage reference stays identical.
    private let ratingState: PhotoItemRatingState
    private let starRatingState: PhotoItemStarRatingState
    private let colorLabelState: PhotoItemColorLabelState

    @State private var retained = RetainedThumbnail()
    @State private var loadCount = 0
    /// Apple Photos tiles load through their own session, not ImagePipeline.
    @State private var photosImageSize: (revision: PhotoContentRevision, size: CGSize)?

    init(
        item: PhotoItem,
        marks: PhotoItemMetadataState? = nil,
        isCurrent: Bool,
        isSelected: Bool = false,
        showsRatingBadge: Bool = true,
        videoPlayback: VideoPlaybackController? = nil,
        mediaAlignment: TileMediaAlignment = .center,
        badgePlacement: TileBadgePlacement = .grid,
        browserCues: AnyView? = nil,
        gridControls: TileBadgeLayout.GridControls = .init(),
        tileOverlay: AnyView = AnyView(EmptyView()),
        onImageSizeChange: (@MainActor (CGSize?, PhotoContentRevision, ObjectIdentifier) -> Void)? = nil
    ) {
        self.item = item
        self.isCurrent = isCurrent
        self.isSelected = isSelected
        self.showsRatingBadge = showsRatingBadge
        self.videoPlayback = videoPlayback
        self.mediaAlignment = mediaAlignment
        self.badgePlacement = badgePlacement
        self.browserCues = browserCues
        self.gridControls = gridControls
        self.tileOverlay = tileOverlay
        self.onImageSizeChange = onImageSizeChange
        let marks = marks ?? item.metadataState
        self.ratingState = marks.decision
        self.starRatingState = marks.stars
        self.colorLabelState = marks.color
    }

    var body: some View {
        let revision = item.contentRevision
        // Cached pixels show in the first frame, without a placeholder.
        let _ = loadCount
        let displayedImage = retained.image(for: item, revision: revision)
        let imageSize = item.primaryFile.photosMedia != nil
            ? (photosImageSize?.revision == revision ? photosImageSize?.size : nil)
            : TileMediaGeometry.imageSize(for: item, loadedImage: displayedImage)
        TilePhotoLayout(imageSize: imageSize, alignment: mediaAlignment) {
            ZStack {
                Group {
                    if let reference = item.primaryFile.photosMedia {
                        PhotosThumbnailView(reference: reference) { size in
                            photosImageSize = (revision, size)
                        }
                        // It keeps its image until the next one loads.
                        .id(reference.assetID)
                        .clipShape(RoundedRectangle(cornerRadius: thumbnailCornerRadius))
                    } else if item.isText {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 28, weight: .light))
                            Text(item.fileTypeLabel)
                                .font(.system(size: 14, design: .serif))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.appBackground)
                    } else if item.isAudio, item.audioIsPlayable {
                        AudioThumbnail(item: item, adaptsToShortSlot: badgePlacement.isBrowser,
                                       showsPlayback: gridControls.showsPlayback)
                    } else if !item.isSupported {
                        UnsupportedThumbnail(item: item)
                    } else if let displayedImage {
                        Image(nsImage: displayedImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(
                                RoundedRectangle(cornerRadius: thumbnailCornerRadius)
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        RoundedRectangle(cornerRadius: thumbnailCornerRadius)
                            .fill(Color(nsColor: .quaternaryLabelColor))
                            .overlay {
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                if let videoPlayback, item.isVideo, item.videoIsPlayable {
                    GridVideoPlaybackOverlay(
                        item: item,
                        playback: videoPlayback
                    )
                }
            }
            .reviewTileSelectionOutline(isCurrent: isCurrent, isSelected: isSelected)
            .overlay(alignment: .topTrailing) {
                if showsRatingBadge, !badgePlacement.isBrowser {
                    RatingBadge(
                        rating: ratingState.effectiveRating,
                        isMixed: ratingState == .mixed,
                        size: TileBadgeLayout.height
                    )
                    .padding(TileBadgeLayout.inset)
                }
            }
            .overlay {
                if !badgePlacement.isBrowser {
                    GridTileBadges(
                        starRatingState: starRatingState, colorLabelState: colorLabelState,
                        showsColorNames: differentiateWithoutColor,
                        duration: item.isVideo || item.isAudio ? (item.duration, item.mediaKind) : nil,
                        controls: gridControls)
                }
            }
            .allowsHitTesting(showsRatingBadge)
            .accessibilityHidden(!showsRatingBadge)
            .overlay { tileOverlay }
        }
        .overlay {
            if case .browser(let reservesCueRow) = badgePlacement {
                BrowserTileBadges(
                    imageSize: imageSize, alignment: mediaAlignment, reservesCueRow: reservesCueRow,
                    showsDecision: showsRatingBadge, ratingState: ratingState,
                    starRatingState: starRatingState, colorLabelState: colorLabelState,
                    showsColorNames: differentiateWithoutColor,
                    duration: item.isVideo || item.isAudio ? (item.duration, item.mediaKind) : nil,
                    cues: browserCues)
                    .accessibilityHidden(!showsRatingBadge)
            }
        }
        .onChange(of: imageSize, initial: true) { _, size in onImageSizeChange?(size, revision, ObjectIdentifier(retained)) }
        .onChange(of: revision) { old, new in
            onImageSizeChange?(nil, old, ObjectIdentifier(retained))
            onImageSizeChange?(imageSize, new, ObjectIdentifier(retained))
        }
        .onDisappear { onImageSizeChange?(nil, revision, ObjectIdentifier(retained)) }
        #if LOUPPE_TEST_SEAMS
        .background {
            let _ = TileEvidence.note(revision, hasImage: displayedImage != nil)
            if TileEvidence.mountsMarkers {
                ThumbnailRenderMarker(revision: revision, hasImage: displayedImage != nil)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #endif
        .task(id: revision) {
            guard item.primaryFile.photosMedia == nil else { return }
            let requestedItem = item
            let requestedRevision = requestedItem.contentRevision
            // Usually the first render already took the cached pixels.
            guard requestedItem.hasVisualPreview,
                  retained.image(for: requestedItem, revision: requestedRevision) == nil else { return }
            // The camera's own small picture is here long before the photo.
            let small = ImagePipeline.isJPEGOnCamera(requestedItem)
                ? await ImagePipeline.shared.headerPreview(for: requestedItem, sourceAccess: mediaReadAccess) : nil
            guard !Task.isCancelled else { return }
            if let small {
                retained.state?.accept(small, revision: requestedRevision)
                loadCount += 1
            }
            let loaded = await ImagePipeline.shared.thumbnail(
                for: requestedItem, sourceAccess: mediaReadAccess
            )
            guard !Task.isCancelled else { return }
            retained.state?.accept(loaded ?? small, revision: requestedRevision)
            loadCount += 1
        }
    }
}

private struct GridVideoPlaybackOverlay: View {
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController

    var body: some View {
        if playback.isActive(item) {
            NativeVideoPlayer(player: playback.player, controls: .none)
                .clipShape(RoundedRectangle(cornerRadius: thumbnailCornerRadius))
                .allowsHitTesting(false)
        }
    }
}

struct MediaDurationBadge: View {
    let duration: TimeInterval?
    let mediaKind: MediaKind

    var body: some View {
        Text(MediaDurationFormat.display(duration))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: TileBadgeLayout.height)
            .mediaBadgeBackdrop(Capsule(), role: .glyph)
            .shadow(radius: 1)
            .accessibilityLabel(L10n.text("\(L10n.label(mediaKind.singularLabel)) duration: \(MediaDurationFormat.accessibility(duration))"))
    }
}

/// A lightweight, non-decoding tile for a playable audio file. Audio has no
/// visual preview, so keeping it out of ImagePipeline preserves the thumbnail
/// queue for photos and video first frames.
private struct AudioThumbnail: View {
    let item: PhotoItem
    /// Browser's short slot drops text rather than run it into the decision
    /// and duration badges; Grid keeps the full tile.
    var adaptsToShortSlot = false
    /// Grid's Play sits at the center: the waveform goes under it and the
    /// text below its target, dropping lines that would reach the duration.
    var showsPlayback = false

    var body: some View {
        RoundedRectangle(cornerRadius: thumbnailCornerRadius)
            .fill(Color(nsColor: .quaternaryLabelColor))
            .overlay {
                if showsPlayback, !adaptsToShortSlot {
                    AudioUnderPlaybackLayout {
                        waveform
                        ViewThatFits(in: .vertical) {
                            captions(lines: 2)
                            captions(lines: 1)
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .multilineTextAlignment(.center)
                        // Measures the duration badge drawn over this tile.
                        MediaDurationBadge(duration: item.duration, mediaKind: item.mediaKind).hidden()
                    }
                } else if adaptsToShortSlot {
                    ViewThatFits(in: .vertical) {
                        content(lines: 2)
                        content(lines: 1)
                        content(lines: 0)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .padding(.vertical, TileBadgeLayout.inset + TileBadgeLayout.height)
                } else {
                    content(lines: 2)
                        .multilineTextAlignment(.center)
                        .padding(6)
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
                Text(item.fileTypeLabel)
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
                Text(item.fileTypeLabel)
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

/// Grey placeholder tile shown for recognised-but-unpreviewable files.
struct UnsupportedThumbnail: View {
    let item: PhotoItem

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
                    Text(item.fileTypeLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
                .padding(6)
            }
    }
}

/// The ✓ / ✗ / undecided / Mixed decision shown on thumbnails and in the Info panel.
struct RatingBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    static let yesSymbolColor = NSColor.black
    static let yesFillColor = NSColor.systemGreen
    static let noSymbolColor = NSColor.white
    static let noFillColor = NSColor.systemRed

    let rating: Rating
    var isMixed = false
    var size: CGFloat = 14

    var body: some View {
        Group {
            if isMixed {
                Image(systemName: "circle.lefthalf.filled")
                    .resizable().scaledToFit()
                    .foregroundStyle(Color.louppeAccent)
            } else {
                switch rating {
                case .yes:
                    Image(systemName: "checkmark.circle.fill")
                        .resizable().scaledToFit()
                        .foregroundStyle(Color(nsColor: Self.yesSymbolColor), Color(nsColor: Self.yesFillColor))
                case .no:
                    Image(systemName: "xmark.circle.fill")
                        .resizable().scaledToFit()
                        .foregroundStyle(Color(nsColor: Self.noSymbolColor), Color(nsColor: Self.noFillColor))
                case .undecided:
                    // An open ring reads as "not decided yet" without color.
                    // It stays quieter than ✓ / ✗ yet visible over photos.
                    Image(systemName: "circle")
                        .resizable().scaledToFit()
                        .fontWeight(.semibold)
                        .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.9))
                        .mediaBadgeBackdrop(Circle(), role: .undecidedRing)
                }
            }
        }
        .font(.system(size: size, weight: .bold))
        .frame(width: size, height: size)
        .shadow(radius: 1.5)
        .accessibilityLabel(
            MediaTileAccessibility.ratingDescription(
                for: isMixed ? .mixed : ratingState
            )
        )
    }

    private var ratingState: PhotoItemRatingState {
        switch rating {
        case .yes: return .yes
        case .no: return .no
        case .undecided: return .undecided
        }
    }
}
