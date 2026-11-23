import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Grid tile badges, rendered offscreen in never-key windows: stars and color
/// label stay on the fitted media, clear of the decision, the duration, Play
/// and the cue row, mirrored in RTL; tiles whose one row fits keep it.
@MainActor
final class GridTileBadgeTests: XCTestCase {
    /// Badge frames; an empty frame is a dropped badge.
    private struct Placed {
        var stars: CGRect
        var label: CGRect
        var duration: CGRect?
    }

    private func mount(_ view: some View, size: CGSize, direction: LayoutDirection,
                       differentiate: Bool = false, scale: CGFloat? = nil) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)
            .environment(\.layoutDirection, direction)
            .environment(\._accessibilityDifferentiateWithoutColor, differentiate)
            .preferredColorScheme(.light)))
        host.frame = CGRect(origin: .zero, size: size)
        return (host, SelectionInteractionFixture.mount(host, size: size, scale: scale))
    }

    /// Top-left-origin frame of `view` in `host`.
    private func frame(of view: NSView, in host: NSView) -> CGRect {
        var rect = view.convert(view.bounds, to: host)
        if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
        return rect
    }

    private func badges(in host: NSView) -> [BrowserBadgeRole: CGRect] {
        Dictionary(SelectionInteractionFixture.descendants(host).compactMap { $0 as? BrowserBadgeMarker.MarkerView }
            .map { ($0.role, frame(of: $0, in: host)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Mounts Grid's badges on a media rectangle of `size` (as ThumbnailView
    /// lays them over the fitted media) and returns their frames.
    private func place(size: CGSize, stars: StarRating = .five, label: PhotoColorLabel = .yellow,
                       duration: TimeInterval?, controls: TileBadgeLayout.GridControls,
                       direction: LayoutDirection, differentiate: Bool,
                       scale: CGFloat? = nil) async throws -> Placed {
        let view = GridTileBadges(starRatingState: .stars(stars), colorLabelState: .label(label),
                                  showsColorNames: differentiate,
                                  duration: duration.map { ($0, MediaKind.video) }, controls: controls)
        let (host, window) = mount(view, size: size, direction: direction, differentiate: differentiate,
                                   scale: scale)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(window.isKeyWindow)
        let found = badges(in: host)
        return Placed(stars: try XCTUnwrap(found[.stars]), label: try XCTUnwrap(found[.label]), duration: found[.duration])
    }

    private func mirrored(_ rect: CGRect, width: CGFloat) -> CGRect {
        guard shown(rect) else { return .zero }
        return CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private func shown(_ rect: CGRect) -> Bool { rect.width > 0.5 && rect.height > 0.5 }

    /// Grid sizes from the default down: ⌘− steps, then the 90-point minimum.
    private let sides: [CGFloat] = [170, 170 / 1.25, 170 / 1.25 / 1.25, 90]

    func testBadgesStayOnTheMediaClearOfEveryControlInBothDirections() async throws {
        typealias Case = (name: String, shape: CGSize, duration: TimeInterval?, controls: TileBadgeLayout.GridControls)
        let cases: [Case] = [
            ("3:2", CGSize(width: 3, height: 2), nil, .init(reservesCueRow: true)),
            ("2:3", CGSize(width: 2, height: 3), nil, .init()),
            ("2:3 cues", CGSize(width: 2, height: 3), nil, .init(reservesCueRow: true)),
            ("4:5 cues", CGSize(width: 4, height: 5), nil, .init(reservesCueRow: true)),
            ("9:16", CGSize(width: 9, height: 16), nil, .init()),
            ("9:16 cues", CGSize(width: 9, height: 16), nil, .init(reservesCueRow: true)),
            ("1:3", CGSize(width: 1, height: 3), nil, .init()),
            ("1:1 cues", CGSize(width: 1, height: 1), nil, .init(reservesCueRow: true)),
            ("4:1 cues", CGSize(width: 4, height: 1), nil, .init(reservesCueRow: true)),
            ("10:1", CGSize(width: 10, height: 1), nil, .init()),
            ("16:9 video", CGSize(width: 16, height: 9), 8, .init(showsPlayback: true)),
            ("9:16 video", CGSize(width: 9, height: 16), 8, .init(showsPlayback: true)),
            ("9:16 hour video", CGSize(width: 9, height: 16), 3_600, .init(showsPlayback: true)),
            ("1:1 audio", CGSize(width: 1, height: 1), 1, .init(showsPlayback: true, reservesCaption: true)),
        ]
        var columns = 0
        var drops: [String] = []
        for item in cases {
            for side in sides {
                let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                         imageSize: item.shape, alignment: .bottom)
                // Whole points: an offscreen window rounds a fractional host.
                let size = CGSize(width: media.width.rounded(), height: media.height.rounded())
                let local = CGRect(origin: .zero, size: size)
                let decision = TileBadgeLayout.decisionBadge(inPhoto: local)
                let decisionTarget = TileBadgeLayout.decisionTarget(inPhoto: local)
                let button = TileBadgeLayout.playbackButtonSize
                let play = item.controls.showsPlayback
                    ? CGRect(x: local.midX - button / 2, y: local.midY - button / 2, width: button, height: button) : nil
                let cueTarget = item.controls.reservesCueRow
                    ? CGRect(x: TileBadgeLayout.inset, y: size.height - TileBadgeLayout.inset - TileBadgeLayout.cueTargetHeight,
                             width: TileBadgeLayout.maximumCueRowWidth, height: TileBadgeLayout.cueTargetHeight) : nil
                let cueIcons = cueTarget.map {
                    CGRect(x: $0.minX, y: $0.maxY - TileBadgeLayout.height, width: $0.width, height: TileBadgeLayout.height)
                }
                // The audio caption's band below Play.
                let caption = play.flatMap { play -> CGRect? in
                    guard item.controls.reservesCaption else { return nil }
                    let top = play.maxY + TileBadgeLayout.spacing
                    return CGRect(x: TileBadgeLayout.inset, y: top, width: size.width - 2 * TileBadgeLayout.inset,
                                  height: size.height - TileBadgeLayout.inset - top)
                }
                for differentiate in [false, true] {
                    var ltr: Placed?
                    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                        let context = "\(item.name) side \(side) DWC \(differentiate) \(direction)"
                        var placed = try await place(size: size, duration: item.duration, controls: item.controls,
                                                     direction: direction, differentiate: differentiate)
                        if direction == .rightToLeft {
                            // Compare in leading-to-trailing coordinates.
                            placed.stars = mirrored(placed.stars, width: size.width)
                            placed.label = mirrored(placed.label, width: size.width)
                            placed.duration = placed.duration.map { mirrored($0, width: size.width) }
                            let first = try XCTUnwrap(ltr)
                            XCTAssertEqual(placed.stars, first.stars, "RTL mirrors LTR: \(context)")
                            XCTAssertEqual(placed.label, first.label, "RTL mirrors LTR: \(context)")
                            XCTAssertEqual(placed.duration, first.duration, "RTL mirrors LTR: \(context)")
                        } else {
                            if !shown(placed.stars) { placed.stars = .zero }
                            if !shown(placed.label) { placed.label = .zero }
                            ltr = placed
                        }
                        let metadata = [placed.stars, placed.label].filter(shown)
                        if direction == .leftToRight, metadata.count < 2 {
                            drops.append("\(item.name) @\(Int(side))\(differentiate ? " DWC" : ""): "
                                         + (shown(placed.stars) ? "label" : shown(placed.label) ? "stars" : "both"))
                        }
                        // Both badges wherever the tile has room for them: at the
                        // default size, one size down (except beside an hour-long
                        // pill under Play on a 9:16 video), and two sizes down on
                        // photos without the cue row.
                        // A 170 × 17 panorama can't hold a 20-point badge; a 4:1
                        // panorama's row would sit on its cue row.
                        if (side >= 170 && !["10:1", "4:1 cues"].contains(item.name))
                            || (side >= 136 && !["9:16 hour video", "10:1", "4:1 cues"].contains(item.name))
                            || (side >= 108 && !item.controls.showsPlayback && !item.controls.reservesCueRow && item.name != "10:1") {
                            XCTAssertEqual(metadata.count, 2, "both badges: \(context)")
                        }
                        // The contact-sheet row: stars at the corner, the label after them.
                        let isRow = shown(placed.stars) && shown(placed.label)
                            && placed.stars.origin == CGPoint(x: TileBadgeLayout.inset, y: TileBadgeLayout.inset)
                            && abs(placed.label.minX - placed.stars.maxX - TileBadgeLayout.spacing) < 0.5
                            && placed.label.minY == placed.stars.minY
                            && placed.stars.height <= TileBadgeLayout.height + 0.5
                        if !isRow, direction == .leftToRight { columns += 1 }
                        let drawn = [decision, placed.duration, play, caption].compactMap { $0 }
                        for rect in metadata {
                            // Inside the photo on every path.
                            XCTAssertTrue(local.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                                          "\(rect) is not inside the media \(size): \(context)")
                            XCTAssertTrue(local.insetBy(dx: 2.5, dy: 0).contains(rect) || isRow,
                                          "\(rect) is not inside the media \(size): \(context)")
                            // The row too keeps off the cue icons and their target.
                            if let cueIcons {
                                XCTAssertFalse(cueIcons.insetBy(dx: 0.5, dy: 0.5).intersects(rect), "\(rect) × cues: \(context)")
                            }
                            if let cueTarget {
                                XCTAssertFalse(cueTarget.contains(CGPoint(x: rect.midX, y: rect.midY)),
                                               "\(rect) centered on the cue target: \(context)")
                            }
                            for control in drawn {
                                // The decision symbol's circle sits 2 points inside its frame.
                                let visible = control == decision ? control.insetBy(dx: 2, dy: 2) : control
                                XCTAssertFalse(visible.insetBy(dx: 0.5, dy: 0.5).intersects(rect),
                                               "\(rect) × \(control): \(context)")
                            }
                            guard !isRow else { continue }
                            // Laid out on their own: a badge gap from what's drawn, and a
                            // click on a badge's center never lands on a control.
                            let padded = rect.insetBy(dx: -TileBadgeLayout.spacing + 0.5, dy: -TileBadgeLayout.spacing + 0.5)
                            for control in drawn + [cueIcons].compactMap({ $0 }) {
                                XCTAssertFalse(control.intersects(padded), "\(rect) beside \(control): \(context)")
                            }
                            let center = CGPoint(x: rect.midX, y: rect.midY)
                            for target in [decisionTarget, play, cueTarget].compactMap({ $0 }) {
                                XCTAssertFalse(target.contains(center), "\(rect) centered on \(target): \(context)")
                            }
                        }
                        if metadata.count == 2 {
                            XCTAssertFalse(placed.stars.insetBy(dx: 0.5, dy: 0.5).intersects(placed.label), context)
                        }
                        if let duration = placed.duration {
                            // The duration keeps its bottom trailing corner.
                            XCTAssertEqual(duration.maxX, size.width - TileBadgeLayout.inset, accuracy: 0.5, context)
                            XCTAssertEqual(duration.maxY, size.height - TileBadgeLayout.inset, accuracy: 0.5, context)
                        }
                        if differentiate, shown(placed.label) {
                            // A name or an abbreviation: never a bare swatch.
                            XCTAssertGreaterThanOrEqual(placed.label.width, TileBadgeLayout.height - 0.5, context)
                        }
                    }
                }
            }
        }
        print("Grid badges dropped where they can't clear the controls: \(drops)")
        XCTAssertGreaterThan(columns, 10, "the matrix covers laid-out badges")
    }

    /// Where stars and label clear the drawn decision on a wide tile, Grid
    /// keeps its contact-sheet row at the top leading corner, as before:
    /// also with Differentiate Without Color, where "Purple" can end right
    /// at the Yes/No mark (a 3:2 photo two sizes down). That fit is a Retina
    /// one: at 1x text measures in whole points, "Purple" would cross the mark
    /// and the label shortens instead, still named and still clear of it.
    func testWideTilesKeepOneRowAtTheTopLeadingCorner() async throws {
        let small: CGFloat = 170 / 1.25 / 1.25
        let cases: [(CGFloat, CGSize, TileBadgeLayout.GridControls, Bool)] = [
            (170, CGSize(width: 3, height: 2), .init(reservesCueRow: true), false),
            (170, CGSize(width: 2, height: 3), .init(), false),
            (170, CGSize(width: 16, height: 9), .init(showsPlayback: true), false),
            (170, CGSize(width: 3, height: 2), .init(reservesCueRow: true), true),
            (small, CGSize(width: 3, height: 2), .init(reservesCueRow: true), false),
            (small, CGSize(width: 3, height: 2), .init(reservesCueRow: true), true),
        ]
        for scale: CGFloat in [2, 1] {
            for (side, shape, controls, differentiate) in cases {
                let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                         imageSize: shape, alignment: .bottom)
                let size = CGSize(width: media.width.rounded(), height: media.height.rounded())
                let placed = try await place(size: size, label: .purple, duration: controls.showsPlayback ? 8 : nil,
                                             controls: controls, direction: .leftToRight,
                                             differentiate: differentiate, scale: scale)
                let context = "\(side) \(shape) DWC \(differentiate) @\(scale)x"
                XCTAssertEqual(placed.stars.origin.x, TileBadgeLayout.inset, accuracy: 0.01, context)
                XCTAssertEqual(placed.stars.origin.y, TileBadgeLayout.inset, accuracy: 0.01, context)
                XCTAssertEqual(placed.label.origin.y, TileBadgeLayout.inset, accuracy: 0.01, context)
                XCTAssertEqual(placed.label.minX, placed.stars.maxX + TileBadgeLayout.spacing, accuracy: 0.01, context)
                let mark = TileBadgeLayout.decisionBadge(inPhoto: CGRect(origin: .zero, size: size)).insetBy(dx: 2, dy: 2)
                XCTAssertFalse(placed.label.intersects(mark.insetBy(dx: 0.5, dy: 0.5)), "clear of the mark: \(context)")
                guard differentiate else { continue }
                if scale == 2 || side == 170 {
                    XCTAssertGreaterThan(placed.label.width, TileBadgeLayout.height + 10, "the full name: \(context)")
                } else {
                    // Never a bare swatch.
                    XCTAssertGreaterThanOrEqual(placed.label.width, TileBadgeLayout.height - 0.5, context)
                }
            }
        }
    }

    /// The real tile: a 9:16 hour-long video two sizes down. Before, the
    /// label sat behind the decision and the star capsule was cut to "★:";
    /// then the label ran into Play. Whatever shows clears every control.
    func testNarrowVideoTileKeepsBadgesOffItsControls() async throws {
        let side: CGFloat = 170 / 1.25 / 1.25
        let item = PhotoItem(id: "PHONE.mov", primaryURL: URL(fileURLWithPath: "/nonexistent/PHONE.mov"), pairedURL: nil,
                             captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .video, duration: 3_600,
                             videoDimensions: CGSize(width: 180, height: 320), videoIsPlayable: true, fileSize: 1,
                             rating: .yes, starRating: .three, colorLabel: .red)
        let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                 imageSize: CGSize(width: 9, height: 16), alignment: .bottom)
        let button = TileBadgeLayout.playbackButtonSize
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let (host, window) = mount(
                ThumbnailView(item: item, isCurrent: false, showsRatingBadge: false, mediaAlignment: .bottom,
                              gridControls: .init(showsPlayback: true)),
                size: CGSize(width: side, height: side), direction: direction)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let found = badges(in: host)
            var decision = TileBadgeLayout.decisionTarget(inPhoto: media)
            if direction == .rightToLeft { decision = mirrored(decision, width: side) }
            let play = CGRect(x: media.midX - button / 2, y: media.midY - button / 2, width: button, height: button)
            let duration = try XCTUnwrap(found[.duration])
            let shownBadges = [found[.stars], found[.label]].compactMap { $0 }.filter(shown)
            XCTAssertFalse(shownBadges.isEmpty, "\(direction)")
            for rect in shownBadges {
                XCTAssertTrue(media.contains(rect), "\(rect) in \(media) \(direction)")
                XCTAssertFalse(decision.contains(CGPoint(x: rect.midX, y: rect.midY)), "\(rect) × \(decision) \(direction)")
                XCTAssertFalse(play.insetBy(dx: -2.5, dy: -2.5).intersects(rect), "\(rect) × Play \(direction)")
                XCTAssertFalse(duration.insetBy(dx: -2.5, dy: -2.5).intersects(rect), "\(rect) × \(duration) \(direction)")
            }
        }
    }

    /// Fast scrolling re-places tiles without measuring their badges again:
    /// sizes are measured once per content.
    func testBadgeSizesAreMeasuredOncePerContent() async throws {
        var measures = 0
        GridTileBadgeLayout.didMeasure = { measures += 1 }
        defer { GridTileBadgeLayout.didMeasure = nil }
        let view = GridTileBadges(starRatingState: .stars(.three), colorLabelState: .label(.red), showsColorNames: false,
                                  duration: (8, .video), controls: .init(showsPlayback: true))
        let host = NSHostingView(rootView: view.preferredColorScheme(.light))
        host.frame = CGRect(x: 0, y: 0, width: 160, height: 120)
        let window = SelectionInteractionFixture.mount(host, size: host.frame.size)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let first = measures
        XCTAssertGreaterThan(first, 0)
        let label = try XCTUnwrap(badges(in: host)[.label])
        for width in [150, 70, 140, 60] as [CGFloat] {
            host.frame.size = CGSize(width: width, height: 120)
            try await SelectionInteractionFixture.settle(host)
        }
        XCTAssertEqual(measures, first, "a new size re-places the badges without measuring them")
        XCTAssertNotEqual(try XCTUnwrap(badges(in: host)[.label]), label, "the badges were placed again")
    }

    /// Grid audio: the waveform under Play at the center, and the word
    /// "Audio" below Play's target instead of under the triangle.
    func testAudioTileKeepsTextBelowPlay() async throws {
        let side: CGFloat = 170
        let item = PhotoItem(id: "AUDIO.mov", primaryURL: URL(fileURLWithPath: "/nonexistent/AUDIO.mov"), pairedURL: nil,
                             captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1,
                             audioIsPlayable: true, fileSize: 1, rating: .no)
        let (host, window) = mount(
            ThumbnailView(item: item, isCurrent: false, showsRatingBadge: false, mediaAlignment: .bottom,
                          gridControls: .init(showsPlayback: true)),
            size: CGSize(width: side, height: side), direction: .leftToRight)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / side
        // Ink rows across the tile's middle third (clear of the badges).
        var inkRows: [CGFloat] = []
        // The tile's fill and ink are translucent: compare them over white.
        func brightness(x: Int, y: Int) -> CGFloat? {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
            return 1 - color.alphaComponent * (1 - color.brightnessComponent)
        }
        let background = try XCTUnwrap(brightness(x: Int(side / 2 * scale), y: Int(8 * scale)))
        for y in Int(side * 0.25 * scale)..<Int((side - 30) * scale) {
            for x in Int(side / 3 * scale)..<Int(side * 2 / 3 * scale) {
                guard let value = brightness(x: x, y: y) else { continue }
                if abs(value - background) > 0.15 {
                    inkRows.append(CGFloat(y) / scale)
                    break
                }
            }
        }
        // Contiguous ink blocks, top to bottom.
        var blocks: [ClosedRange<CGFloat>] = []
        for row in inkRows {
            if let last = blocks.last, row - last.upperBound <= 1 / scale + 0.01 {
                blocks[blocks.count - 1] = last.lowerBound...row
            } else {
                blocks.append(row...row)
            }
        }
        let center = side / 2
        // The waveform is the block at the center, centered on it (under Play).
        let waveform = try XCTUnwrap(blocks.first { $0.contains(center) }, "nothing at the center: \(blocks)")
        XCTAssertEqual((waveform.lowerBound + waveform.upperBound) / 2, center, accuracy: 2, "\(blocks)")
        XCTAssertGreaterThan(waveform.upperBound - waveform.lowerBound, 18, "the waveform, not a caption: \(blocks)")
        // "Audio" follows below the drawn Play circle.
        let caption = try XCTUnwrap(blocks.first { $0.lowerBound > waveform.upperBound }, "no caption: \(blocks)")
        XCTAssertGreaterThanOrEqual(caption.lowerBound, center + TileBadgeLayout.playbackButtonSize / 2, "\(blocks)")
    }

    /// Small audio tiles keep "Audio" below Play, beside the duration pill
    /// (moved toward the leading edge just enough), down to the minimum size.
    func testSmallAudioTilesKeepTheCaptionBesideTheDuration() async throws {
        let item = PhotoItem(id: "AUDIO.mov", primaryURL: URL(fileURLWithPath: "/nonexistent/AUDIO.mov"), pairedURL: nil,
                             captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1,
                             audioIsPlayable: true, fileSize: 1, rating: .no)
        for side in [170 / 1.25 / 1.25, 90] as [CGFloat] {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let context = "\(side) \(direction)"
                let (host, window) = mount(
                    ThumbnailView(item: item, isCurrent: false, showsRatingBadge: false, mediaAlignment: .bottom,
                                  gridControls: .init(showsPlayback: true)),
                    size: CGSize(width: side, height: side), direction: direction)
                defer { window.contentView = nil; window.close() }
                try await SelectionInteractionFixture.settle(host)
                let duration = try XCTUnwrap(badges(in: host)[.duration], context)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / side
                func brightness(_ point: CGPoint) -> CGFloat? {
                    guard let color = bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
                    else { return nil }
                    return 1 - color.alphaComponent * (1 - color.brightnessComponent)
                }
                let background = try XCTUnwrap(brightness(CGPoint(x: side / 2, y: 8)))
                // Caption ink: below Play, outside the duration pill and its gap.
                let below = side / 2 + TileBadgeLayout.playbackButtonSize / 2
                let pill = duration.insetBy(dx: -2, dy: -2)
                var ink: [CGPoint] = []
                for y in stride(from: below, to: side - 2, by: 0.5) {
                    for x in stride(from: 2, to: side - 2, by: 0.5) {
                        let point = CGPoint(x: x, y: y)
                        guard !pill.contains(point), let value = brightness(point) else { continue }
                        if abs(value - background) > 0.15 { ink.append(point) }
                    }
                }
                XCTAssertGreaterThan(ink.count, 40, "\"Audio\" below Play: \(context)")
                // Nothing reaches into the pill's gap: the caption sits beside it.
                let gap = duration.insetBy(dx: -2.5, dy: -2.5)
                XCTAssertFalse(ink.contains { gap.contains($0) }, context)
            }
        }
    }
}
