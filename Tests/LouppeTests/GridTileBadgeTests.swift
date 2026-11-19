import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Grid tile badges, rendered offscreen in never-key windows: stars and color
/// label stay on the fitted media, clear of the decision, the duration, Play
/// and the cue row, mirrored in RTL; tiles whose one row fits keep it.
@MainActor
final class GridTileBadgeTests: XCTestCase {
    private struct Placed {
        var stars: CGRect
        var label: CGRect
        var duration: CGRect?
    }

    private func mount(_ view: some View, size: CGSize, direction: LayoutDirection,
                       differentiate: Bool = false) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)
            .environment(\.layoutDirection, direction)
            .environment(\._accessibilityDifferentiateWithoutColor, differentiate)
            .preferredColorScheme(.light)))
        host.frame = CGRect(origin: .zero, size: size)
        return (host, SelectionInteractionFixture.mount(host, size: size))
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
                       direction: LayoutDirection, differentiate: Bool) async throws -> Placed {
        let view = GridTileBadges(starRatingState: .stars(stars), colorLabelState: .label(label),
                                  showsColorNames: differentiate,
                                  duration: duration.map { ($0, MediaKind.video) }, controls: controls)
        let (host, window) = mount(view, size: size, direction: direction, differentiate: differentiate)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        XCTAssertFalse(window.isKeyWindow)
        let found = badges(in: host)
        return Placed(stars: try XCTUnwrap(found[.stars]), label: try XCTUnwrap(found[.label]), duration: found[.duration])
    }

    private func mirrored(_ rect: CGRect, width: CGFloat) -> CGRect {
        CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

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
            ("1:1 cues", CGSize(width: 1, height: 1), nil, .init(reservesCueRow: true)),
            ("4:1 cues", CGSize(width: 4, height: 1), nil, .init(reservesCueRow: true)),
            ("16:9 video", CGSize(width: 16, height: 9), 8, .init(showsPlayback: true)),
            ("9:16 video", CGSize(width: 9, height: 16), 8, .init(showsPlayback: true)),
            ("9:16 hour video", CGSize(width: 9, height: 16), 3_600, .init(showsPlayback: true)),
            ("1:1 audio", CGSize(width: 1, height: 1), 1, .init(showsPlayback: true)),
        ]
        var columns = 0
        for item in cases {
            for side in sides {
                let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                         imageSize: item.shape, alignment: .bottom)
                // Whole points: an offscreen window rounds a fractional host.
                let size = CGSize(width: media.width.rounded(), height: media.height.rounded())
                let local = CGRect(origin: .zero, size: size)
                let decision = TileBadgeLayout.decisionBadge(inPhoto: local)
                let button = TileBadgeLayout.playbackButtonSize
                let play = CGRect(x: local.midX - button / 2, y: local.midY - button / 2, width: button, height: button)
                let cues = CGRect(x: TileBadgeLayout.inset, y: size.height - TileBadgeLayout.inset - TileBadgeLayout.cueTargetHeight,
                                  width: TileBadgeLayout.maximumCueRowWidth, height: TileBadgeLayout.cueTargetHeight)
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
                            ltr = placed
                        }
                        let metadata = [placed.stars, placed.label]
                        // Every size keeps the badges on the media, off the
                        // decision and apart. Where Play, the duration or the
                        // cue row leave no room (a 9:16 video at 109 points
                        // has 6 points beside Play; any tile at the 90-point
                        // minimum), the layout covers as little as it can.
                        // A panorama is too short for a badge row above the cue row.
                        let roomy = (side >= 136 || (side >= 108 && !item.controls.showsPlayback))
                            && size.height >= 2 * TileBadgeLayout.inset + TileBadgeLayout.height
                                + TileBadgeLayout.spacing + TileBadgeLayout.cueTargetHeight
                        // From the decision's row (raised on a short panorama) to the bottom edge.
                        let inside = CGRect(x: TileBadgeLayout.inset, y: decision.minY,
                                            width: size.width - 2 * TileBadgeLayout.inset,
                                            height: size.height - decision.minY)
                        for rect in metadata {
                            XCTAssertTrue(inside.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                                          "\(rect) is not inside the media \(size): \(context)")
                            XCTAssertFalse(rect.intersects(decision), "\(rect) under the decision \(decision): \(context)")
                            guard roomy else { continue }
                            if let duration = placed.duration {
                                XCTAssertFalse(rect.intersects(duration), "\(rect) × duration \(duration): \(context)")
                            }
                            if item.controls.showsPlayback {
                                XCTAssertFalse(rect.intersects(play), "\(rect) × Play \(play): \(context)")
                            }
                            if item.controls.reservesCueRow {
                                XCTAssertFalse(rect.intersects(cues), "\(rect) × cue row \(cues): \(context)")
                            }
                        }
                        XCTAssertFalse(placed.stars.insetBy(dx: 0.5, dy: 0.5).intersects(placed.label), context)
                        if let duration = placed.duration {
                            // The duration keeps its bottom trailing corner.
                            XCTAssertEqual(duration.maxX, size.width - TileBadgeLayout.inset, accuracy: 0.5, context)
                            XCTAssertEqual(duration.maxY, size.height - TileBadgeLayout.inset, accuracy: 0.5, context)
                        }
                        if differentiate {
                            // A name or an abbreviation: never a bare swatch.
                            XCTAssertGreaterThanOrEqual(placed.label.width, TileBadgeLayout.height - 0.5, context)
                        }
                        // One row where it fits; otherwise stars over label down the leading edge.
                        let start = TileBadgeLayout.inset
                        if placed.label.minY == placed.stars.minY {
                            XCTAssertEqual(placed.stars.minX, start, accuracy: 0.5, context)
                            XCTAssertEqual(placed.label.minX, placed.stars.maxX + TileBadgeLayout.spacing, accuracy: 0.5, context)
                        } else {
                            XCTAssertEqual(placed.stars.minX, start, accuracy: 0.5, context)
                            XCTAssertEqual(placed.label.minX, start, accuracy: 0.5, context)
                            XCTAssertGreaterThanOrEqual(placed.label.minY, placed.stars.maxY + TileBadgeLayout.spacing - 0.5, context)
                            if direction == .leftToRight { columns += 1 }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(columns, 10, "the matrix covers the column")
    }

    /// Where stars and label fit beside the decision on a wide tile, Grid
    /// keeps its contact-sheet row at the top leading corner.
    func testWideTilesKeepOneRowAtTheTopLeadingCorner() async throws {
        for (shape, controls) in [(CGSize(width: 3, height: 2), TileBadgeLayout.GridControls(reservesCueRow: true)),
                                  (CGSize(width: 2, height: 3), .init()),
                                  (CGSize(width: 16, height: 9), .init(showsPlayback: true))] {
            let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: 170, height: 170),
                                                     imageSize: shape, alignment: .bottom)
            let placed = try await place(size: CGSize(width: media.width.rounded(), height: media.height.rounded()), duration: controls.showsPlayback ? 8 : nil, controls: controls,
                                         direction: .leftToRight, differentiate: false)
            let context = "\(shape)"
            XCTAssertEqual(placed.stars.origin.x, TileBadgeLayout.inset, accuracy: 0.01, context)
            XCTAssertEqual(placed.stars.origin.y, TileBadgeLayout.inset, accuracy: 0.01, context)
            XCTAssertEqual(placed.label.origin.y, TileBadgeLayout.inset, accuracy: 0.01, context)
            XCTAssertEqual(placed.label.minX, placed.stars.maxX + TileBadgeLayout.spacing, accuracy: 0.01, context)
        }
    }

    /// The real tile: a 9:16 video two steps down. Before, the label sat
    /// behind the decision and the star capsule was cut to "★:".
    func testNarrowVideoTileStacksBadgesBesideTheDecision() async throws {
        let side: CGFloat = 170 / 1.25 / 1.25
        let item = PhotoItem(id: "PHONE.mov", primaryURL: URL(fileURLWithPath: "/nonexistent/PHONE.mov"), pairedURL: nil,
                             captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .video, duration: 3_600,
                             videoDimensions: CGSize(width: 180, height: 320), videoIsPlayable: true, fileSize: 1,
                             rating: .yes, starRating: .three, colorLabel: .red)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let (host, window) = mount(
                ThumbnailView(item: item, isCurrent: false, showsRatingBadge: false, mediaAlignment: .bottom,
                              gridControls: .init(showsPlayback: true)),
                size: CGSize(width: side, height: side), direction: direction)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let found = badges(in: host)
            let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                     imageSize: CGSize(width: 9, height: 16), alignment: .bottom)
            var decision = TileBadgeLayout.decisionBadge(inPhoto: media)
            if direction == .rightToLeft { decision = mirrored(decision, width: side) }
            let stars = try XCTUnwrap(found[.stars])
            let label = try XCTUnwrap(found[.label])
            for rect in [stars, label] {
                XCTAssertTrue(media.insetBy(dx: -0.5, dy: -0.5).contains(rect), "\(rect) in \(media) \(direction)")
                XCTAssertFalse(rect.intersects(decision), "\(rect) × \(decision) \(direction)")
            }
            // Down the leading edge: physically left in LTR, right in RTL.
            let leading = direction == .leftToRight ? media.minX + TileBadgeLayout.inset : media.maxX - TileBadgeLayout.inset
            XCTAssertEqual(direction == .leftToRight ? stars.minX : stars.maxX, leading, accuracy: 0.5)
            XCTAssertEqual(direction == .leftToRight ? label.minX : label.maxX, leading, accuracy: 0.5)
            XCTAssertGreaterThan(label.minY, stars.maxY)
        }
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
}
