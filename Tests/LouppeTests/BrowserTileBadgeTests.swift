import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Rendered Browser and Grid tiles in offscreen, never-key windows: Browser
/// badges must not cover each other, the duration or the quality-cue row on
/// narrow portraits in either direction, and Grid keeps its one-row badges.
@MainActor
final class BrowserTileBadgeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BrowserTileBadges-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func portraitVideo(duration: TimeInterval = 8, dimensions: CGSize = CGSize(width: 360, height: 640)) -> PhotoItem {
        PhotoItem(id: "PORTRAIT.mov", primaryURL: root.appendingPathComponent("PORTRAIT.mov"), pairedURL: nil,
                  captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: .video, duration: duration,
                  videoDimensions: dimensions, videoIsPlayable: true, fileSize: 1,
                  rating: .yes, starRating: .five, colorLabel: .red)
    }

    private func portraitPhoto() throws -> PhotoItem {
        let url = root.appendingPathComponent("PORTRAIT.png")
        let image = NSImage(size: CGSize(width: 400, height: 600), flipped: false) { rect in
            NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        return PhotoItem(id: "PORTRAIT.png", primaryURL: url, pairedURL: nil, captureDate: nil,
                         cameraModel: nil, lensModel: nil, fileSize: 1, rating: .no,
                         starRating: .three, colorLabel: .green)
    }

    private func mount(_ view: some View, size: CGSize, direction: LayoutDirection) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)
            .environment(\.layoutDirection, direction).preferredColorScheme(.light)))
        host.frame = CGRect(origin: .zero, size: size)
        return (host, SelectionInteractionFixture.mount(host, size: size))
    }

    /// Top-left-origin frame of `view` in `host`.
    private func frame(of view: NSView, in host: NSView) -> CGRect {
        var rect = view.convert(view.bounds, to: host)
        if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
        return rect
    }

    private func waitForThumbnail(_ host: NSView) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            try await SelectionInteractionFixture.settle(host)
            if SelectionInteractionFixture.descendants(host).contains(where: {
                ($0 as? ThumbnailRenderMarker.MarkerView)?.hasImage == true
            }) { return }
        }
        XCTFail("thumbnail did not load")
    }

    func testNarrowPortraitBadgesNeverOverlapInBothDirections() async throws {
        let slot = CGRect(x: 0, y: 0, width: ReviewCollectionMetrics.browserTileWidth,
                          height: ReviewCollectionMetrics.browserTileHeight)
        let photo = try portraitPhoto()
        // Four quality cues, as QualityCueTileIcons draws them in Browser.
        let cues = AnyView(QualityCueIconRow(symbols: CameraQualityWarning.Kind.allCases.prefix(4).map(\.symbol), wraps: true))
        let cases: [(PhotoItem, CGSize, AnyView?, Set<BrowserBadgeRole>)] = [
            (portraitVideo(), CGSize(width: 9, height: 16), nil, [.decision, .stars, .label, .duration]),
            (portraitVideo(duration: 3_600), CGSize(width: 9, height: 16), nil, [.decision, .stars, .label, .duration]),
            (photo, CGSize(width: 2, height: 3), cues, [.decision, .stars, .label, .cues]),
        ]
        for (item, shape, cueView, roles) in cases {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let (host, window) = mount(
                    ThumbnailView(item: item, isCurrent: true, badgePlacement: .browser(reservesCueRow: cueView != nil),
                                  browserCues: cueView),
                    size: slot.size, direction: direction)
                defer { window.contentView = nil; window.close() }
                if item.mediaKind == .photo { try await waitForThumbnail(host) } else {
                    try await SelectionInteractionFixture.settle(host)
                }
                let context = "\(item.id) \(item.duration ?? 0) \(direction)"
                let markers = SelectionInteractionFixture.descendants(host).compactMap { $0 as? BrowserBadgeMarker.MarkerView }
                XCTAssertEqual(Set(markers.map(\.role)), roles, context)
                let badges = markers.map { ($0.role, frame(of: $0, in: host)) }
                let media = TileMediaGeometry.fittedRect(in: slot, imageSize: shape)
                // The cue marker spans the whole button: icons and 36-point target.
                let occupied = badges.map(\.1)
                if let cueTarget = badges.first(where: { $0.0 == .cues })?.1 {
                    XCTAssertGreaterThanOrEqual(cueTarget.height, TileBadgeLayout.cueTargetHeight, context)
                    XCTAssertTrue(slot.insetBy(dx: -0.5, dy: -0.5).contains(cueTarget), "cues \(cueTarget) outside slot: \(context)")
                }
                let overhang = ReviewCollectionMetrics.browserHorizontalInset - 4
                for (index, rect) in occupied.enumerated() {
                    XCTAssertGreaterThan(rect.width, 0, context)
                    XCTAssertTrue(slot.insetBy(dx: -overhang - 0.5, dy: -0.5).contains(rect), "\(rect) outside column: \(context)")
                    for other in occupied[(index + 1)...] {
                        XCTAssertFalse(rect.insetBy(dx: 0.5, dy: 0.5).intersects(other), "\(rect) × \(other): \(context)")
                    }
                }
                let covered = badges.filter { $0.0 != .cues }.reduce(CGFloat(0)) {
                    let part = $1.1.intersection(media)
                    return $0 + (part.isNull ? 0 : part.width * part.height)
                }
                XCTAssertLessThan(covered, media.width * media.height / 2, "media mostly visible: \(context)")
                // Stars and label sit in the spare width past the media's
                // trailing edge on every tile, so the badges line up down
                // the strip: physically right in LTR, left in RTL.
                for (role, rect) in badges where role == .stars || role == .label {
                    XCTAssertTrue(direction == .leftToRight ? rect.minX >= media.maxX - 0.5 : rect.maxX <= media.minX + 0.5,
                                  "\(role) \(rect) is not past the trailing edge: \(context)")
                }
                if let duration = badges.first(where: { $0.0 == .duration })?.1 {
                    // No badge beside the media shares a line with a pill that
                    // reaches it: "1:00:00 Red" would read as one caption.
                    for (role, rect) in badges where role == .stars || role == .label {
                        let gap = max(duration.minX - rect.maxX, rect.minX - duration.maxX)
                        if gap < 6 {
                            XCTAssertLessThanOrEqual(rect.maxY, duration.minY - 2.5, "\(role) \(rect) beside \(duration): \(context)")
                        }
                    }
                    if duration.width > media.width {
                        // The hour-long pill gives way to the column: trailing inset.
                        XCTAssertEqual(direction == .leftToRight ? media.maxX - duration.maxX : duration.minX - media.minX,
                                       TileBadgeLayout.inset, accuracy: 0.5, "\(context)")
                    } else if duration.width > media.width - 12 {
                        XCTAssertEqual(duration.midX, media.midX, accuracy: 0.5, "wide duration is centered: \(context)")
                    }
                }
                let decision = try XCTUnwrap(badges.first { $0.0 == .decision }?.1, context)
                XCTAssertEqual(direction == .leftToRight ? decision.maxX : media.maxX - decision.minX + media.minX,
                               media.maxX - TileBadgeLayout.inset, accuracy: 0.5, context)
                XCTAssertFalse(window.isKeyWindow)
            }
        }
    }

    /// A strip of 9:16 phone photos, some with two cues and some with none:
    /// stars and label keep one side and one position, in LTR and RTL, and
    /// the cue button keeps its whole 36-point target inside the slot.
    func testMixedPhoneStripKeepsOneBadgeSideWithAndWithoutCues() async throws {
        let slot = CGRect(x: 0, y: 0, width: ReviewCollectionMetrics.browserTileWidth,
                          height: ReviewCollectionMetrics.browserTileHeight)
        let url = root.appendingPathComponent("PHONE.png")
        let image = NSImage(size: CGSize(width: 450, height: 800), flipped: false) { rect in
            NSColor(calibratedWhite: 0.35, alpha: 1).setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let photo = PhotoItem(id: "PHONE.png", primaryURL: url, pairedURL: nil, captureDate: nil, cameraModel: nil,
                              lensModel: nil, fileSize: 1, rating: .yes, starRating: .four, colorLabel: .blue)
        let media = TileMediaGeometry.fittedRect(in: slot, imageSize: CGSize(width: 9, height: 16))
        let outline = ReviewTileMetrics.selectionLineWidth
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            var columns: Set<CGFloat> = []
            for cueCount in [0, 2] {
                let cues = cueCount == 0 ? nil : AnyView(QualityCueIconRow(
                    symbols: CameraQualityWarning.Kind.allCases.prefix(cueCount).map(\.symbol), wraps: true))
                let (host, window) = mount(
                    ThumbnailView(item: photo, isCurrent: false, badgePlacement: .browser(reservesCueRow: true), browserCues: cues),
                    size: slot.size, direction: direction)
                defer { window.contentView = nil; window.close() }
                try await waitForThumbnail(host)
                let context = "\(cueCount) cues \(direction)"
                let badges = SelectionInteractionFixture.descendants(host).compactMap { $0 as? BrowserBadgeMarker.MarkerView }
                    .map { ($0.role, frame(of: $0, in: host)) }
                let side = badges.filter { $0.0 == .stars || $0.0 == .label }.map(\.1)
                XCTAssertEqual(side.count, 2, context)
                for rect in side {
                    XCTAssertTrue(direction == .leftToRight ? rect.minX >= media.maxX : rect.maxX <= media.minX,
                                  "\(rect) is not past the trailing edge: \(context)")
                    columns.insert(direction == .leftToRight ? rect.minX : rect.maxX)
                }
                if cueCount > 0 {
                    let target = try XCTUnwrap(badges.first { $0.0 == .cues }?.1, context)
                    XCTAssertGreaterThanOrEqual(target.width, 36, context)
                    XCTAssertGreaterThanOrEqual(target.height, TileBadgeLayout.cueTargetHeight, context)
                    XCTAssertTrue(slot.insetBy(dx: -0.5, dy: -0.5).contains(target), "\(target): \(context)")
                    // The icons end at the selection outline on the column's side.
                    XCTAssertTrue(direction == .leftToRight ? target.maxX <= media.maxX - outline + 0.5
                                                            : target.minX >= media.minX + outline - 0.5, "\(target): \(context)")
                    for rect in side { XCTAssertFalse(rect.intersects(target), "\(rect) × \(target): \(context)") }
                }
            }
            XCTAssertEqual(columns.count, 1, "\(direction): the column keeps its place with and without cues: \(columns)")
        }
    }

    /// A side column wide enough keeps Grid's horizontal star capsule (a 1:3
    /// video's); only a narrower one, as beside 9:16, stacks the star upright.
    func testSideColumnKeepsTheStarCapsuleWhereItFits() async throws {
        let slot = CGSize(width: ReviewCollectionMetrics.browserTileWidth, height: ReviewCollectionMetrics.browserTileHeight)
        func stars(_ item: PhotoItem) async throws -> CGRect {
            let (host, window) = mount(ThumbnailView(item: item, isCurrent: false, badgePlacement: .browser(reservesCueRow: false)),
                                       size: slot, direction: .leftToRight)
            defer { window.contentView = nil; window.close() }
            if item.mediaKind == .photo { try await waitForThumbnail(host) } else {
                try await SelectionInteractionFixture.settle(host)
            }
            let marker = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
                .compactMap { $0 as? BrowserBadgeMarker.MarkerView }.first { $0.role == .stars })
            return frame(of: marker, in: host)
        }
        let capsule = try await stars(portraitVideo(dimensions: CGSize(width: 200, height: 600)))
        XCTAssertEqual(capsule.height, TileBadgeLayout.height, accuracy: 0.5, "\(capsule)")
        XCTAssertGreaterThan(capsule.width, TileBadgeLayout.height + 4, "\(capsule)")
        let upright = try await stars(portraitVideo())
        XCTAssertEqual(upright.width, TileBadgeLayout.height, accuracy: 0.5, "\(upright)")
        XCTAssertGreaterThan(upright.height, TileBadgeLayout.height + 4, "\(upright)")
    }

    /// Differentiate Without Color: a color name too long for the side column
    /// is shortened to white letters that differ per label, never replaced by
    /// a bare swatch whose only cue is its color.
    func testDifferentiateWithoutColorKeepsLettersInTheNarrowColumn() async throws {
        let slot = CGSize(width: ReviewCollectionMetrics.browserTileWidth, height: ReviewCollectionMetrics.browserTileHeight)
        func ink(_ label: PhotoColorLabel, showsColorNames: Bool) async throws -> (frame: CGRect, white: [Bool], colored: Int) {
            let view = BrowserTileBadges(imageSize: CGSize(width: 2, height: 3), alignment: .center, reservesCueRow: false,
                                         showsDecision: true, ratingState: .yes, starRatingState: .stars(.three),
                                         colorLabelState: .label(label), showsColorNames: showsColorNames, duration: nil)
                .background(Color(white: 0.5))
            let (host, window) = mount(view, size: slot, direction: .leftToRight)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let marker = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
                .compactMap { $0 as? BrowserBadgeMarker.MarkerView }.first { $0.role == .label })
            let frame = frame(of: marker, in: host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / slot.width
            var white: [Bool] = []
            var colored = 0
            for y in Int(frame.minY * scale)..<Int(frame.maxY * scale) {
                for x in Int(frame.minX * scale)..<Int(frame.maxX * scale) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                    white.append(parts.allSatisfy { $0 > 0.8 })
                    if (parts.max() ?? 0) - (parts.min() ?? 0) > 0.3 { colored += 1 }
                }
            }
            return (frame, white, colored)
        }
        let red = try await ink(.red, showsColorNames: true)
        let blue = try await ink(.blue, showsColorNames: true)
        for badge in [red, blue] {
            XCTAssertEqual(badge.frame.width, TileBadgeLayout.height, accuracy: 0.5, "the name is shortened to the swatch's size")
            XCTAssertGreaterThan(badge.white.filter { $0 }.count, 12, "letters are drawn in white ink")
            XCTAssertEqual(badge.colored, 0, "no swatch: the letters carry the label")
        }
        XCTAssertEqual(red.frame, blue.frame)
        XCTAssertGreaterThan(zip(red.white, blue.white).filter { $0 != $1 }.count, 8, "labels differ by shape, not by color")
        let swatch = try await ink(.red, showsColorNames: false)
        XCTAssertEqual(swatch.white.filter { $0 }.count, 0, "without the setting the swatch stays")
        XCTAssertGreaterThan(swatch.colored, 50)
    }

    /// A portrait's side column always shows the abbreviation, even where a
    /// short name such as "Red" would fit: one strip never mixes "R" and "Red"
    /// beside its portraits. Rows on the media keep the full name.
    func testDifferentiateWithoutColorUsesOneLabelFormInTheSideColumn() async throws {
        let slot = CGSize(width: ReviewCollectionMetrics.browserTileWidth, height: ReviewCollectionMetrics.browserTileHeight)
        func labelWidth(_ shape: CGSize, stars: PhotoItemStarRatingState) async throws -> CGFloat {
            let view = BrowserTileBadges(imageSize: shape, alignment: .center, reservesCueRow: false,
                                         showsDecision: true, ratingState: .yes, starRatingState: stars,
                                         colorLabelState: .label(.red), showsColorNames: true, duration: nil)
            let (host, window) = mount(view, size: slot, direction: .leftToRight)
            defer { window.contentView = nil; window.close() }
            try await SelectionInteractionFixture.settle(host)
            let marker = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
                .compactMap { $0 as? BrowserBadgeMarker.MarkerView }.first { $0.role == .label })
            return frame(of: marker, in: host).width
        }
        // 9:16: "Red" (about 28 points) would fit the 31.5-point column.
        let phone = try await labelWidth(CGSize(width: 9, height: 16), stars: .stars(.three))
        XCTAssertEqual(phone, TileBadgeLayout.height, accuracy: 0.5)
        let alone = try await labelWidth(CGSize(width: 9, height: 16), stars: .unrated)
        XCTAssertEqual(alone, TileBadgeLayout.height, accuracy: 0.5)
        let landscape = try await labelWidth(CGSize(width: 3, height: 2), stars: .stars(.three))
        XCTAssertGreaterThan(landscape, TileBadgeLayout.height + 4, "the row on the media keeps the name")
    }

    /// Arabic and Hindi abbreviations are one base letter each, different in
    /// shape (not only in dots) at the badge's 10-point size.
    func testArabicAndHindiAbbreviationsAreSingleDistinctLetters() {
        let dotTwins: [Set<Character>] = [["ح", "خ", "ج"], ["ص", "ض"], ["ر", "ز"], ["ب", "ت", "ث", "ن", "ي"],
                                           ["ف", "ق"], ["س", "ش"], ["ط", "ظ"], ["ع", "غ"], ["د", "ذ"]]
        for language in ["ar", "hi"] {
            let short = ["Red", "Yellow", "Green", "Blue", "Purple"].map {
                L10n.render(L10n.Message(stringLiteral: "Color label abbreviation: \($0)"), language: language)
            }
            XCTAssertEqual(Set(short).count, 5, "\(language): \(short)")
            XCTAssertTrue(short.allSatisfy { $0.unicodeScalars.count == 1 }, "\(language): one letter, no marks: \(short)")
            for twins in dotTwins {
                XCTAssertLessThanOrEqual(short.filter { $0.count == 1 && twins.contains(Character($0)) }.count, 1, "\(language): \(short) differ only by dots")
            }
        }
    }

    /// Each language's abbreviations tell the five labels apart.
    func testColorLabelAbbreviationsAreDistinctInEveryLanguage() {
        for language in L10n.supportedLanguages {
            let short = ["Red", "Yellow", "Green", "Blue", "Purple"].map {
                L10n.render(L10n.Message(stringLiteral: "Color label abbreviation: \($0)"), language: language)
            }
            XCTAssertEqual(Set(short).count, 5, "\(language): \(short)")
            XCTAssertTrue(short.allSatisfy { (1...2).contains($0.count) }, "\(language): \(short)")
        }
    }

    /// Alex's contact-sheet Grid keeps b66ac87's rendering: stars and color
    /// label on one row at the photo's top, even on a narrow portrait.
    func testGridNarrowPortraitKeepsOneBadgeRow() async throws {
        let side: CGFloat = 120
        let (host, window) = mount(
            ThumbnailView(item: portraitVideo(), isCurrent: false, showsRatingBadge: false, mediaAlignment: .bottom),
            size: CGSize(width: side, height: side), direction: .leftToRight)
        defer { window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(SelectionInteractionFixture.descendants(host).allSatisfy { !($0 is BrowserBadgeMarker.MarkerView) })
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / side
        let media = TileMediaGeometry.fittedRect(in: CGRect(x: 0, y: 0, width: side, height: side),
                                                 imageSize: CGSize(width: 9, height: 16), alignment: .bottom)
        var redRows: [CGFloat] = []
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent > 0.8, color.greenComponent < 0.4, color.blueComponent < 0.4 {
                    redRows.append(CGFloat(y) / scale)
                }
            }
        }
        // The red label's swatch: inside the top badge row, not wrapped below it.
        XCTAssertFalse(redRows.isEmpty)
        let top = media.minY + TileBadgeLayout.inset
        XCTAssertGreaterThanOrEqual(redRows.min() ?? 0, top - 0.5)
        XCTAssertLessThanOrEqual(redRows.max() ?? .infinity, top + TileBadgeLayout.height + 0.5)
    }

    /// The opening Browser uses Ready's 102 × 80 slot, so previews keep their
    /// size when Ready takes over; before, it fitted them in an 80-point square.
    func testOpeningBrowserUsesReadySlot() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let ready = try fixture.readyStore(count: 4)
        defer { ready.beginTerminationPreparation() }
        let opening = OpeningSessionState(snapshot: .init(items: ready.items), viewMode: .gallery, sourceAccess: nil,
                                          initialPhysicalFileID: ready.items[0].primaryFile.id)
        let store = fixture.store()
        store.showBrowser = true
        store.showMetadataPanel = false
        store.presentOpeningSessionForTesting(opening)
        let host = NSHostingView(rootView: SessionView(store: store).preferredColorScheme(.light))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 1000, height: 600))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let tiles = SelectionInteractionFixture.descendants(host)
            .compactMap { $0 as? ThumbnailRenderMarker.MarkerView }
            .map { $0.convert($0.bounds, to: host).size }
            .filter { $0.width <= 200 }
        XCTAssertFalse(tiles.isEmpty)
        for size in tiles {
            XCTAssertEqual(size.width, ReviewCollectionMetrics.browserTileWidth, accuracy: 0.5)
            XCTAssertEqual(size.height, ReviewCollectionMetrics.browserTileHeight, accuracy: 0.5)
        }
    }
}
