import AppKit
import SwiftUI

/// Colors of a collection's tiles under one appearance, and its pictures.
@MainActor
struct MediaTileLook {
    let pictures: MediaTilePictures
    let currentInk, selectedInk, placeholder, caption: CGColor
    /// A selected (not current) outline is dashed.
    let dashesSelection: Bool
    /// A stored `EnvironmentValues` doesn't keep this.
    let isEnabled: Bool
    let isActive: Bool
    private let environment: EnvironmentValues

    init(_ environment: EnvironmentValues, pictures: MediaTilePictures) {
        func resolved(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
        self.pictures = pictures
        func ink(isCurrent: Bool) -> CGColor {
            resolved(ReviewTileSelectionOutline.color(
                isCurrent: isCurrent, isSelected: true, isActive: environment.appearsActive,
                differentiates: environment.accessibilityDifferentiateWithoutColor, contrast: environment.colorSchemeContrast))
        }
        currentInk = ink(isCurrent: true)
        selectedInk = ink(isCurrent: false)
        placeholder = resolved(Color(nsColor: .quaternaryLabelColor))
        caption = resolved(.secondary)
        dashesSelection = environment.accessibilityDifferentiateWithoutColor
        isEnabled = environment.isEnabled
        isActive = environment.appearsActive
        self.environment = environment
    }

    /// Content for a hosting view inside the collection. It gets the app's
    /// presentation values, not the outer host's private accessibility context:
    /// each hosting view owns its accessibility tree and reads the system's
    /// accessibility preferences from its window.
    func hosted(_ content: some View) -> AnyView {
        AnyView(content
            .environment(\.locale, environment.locale)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.displayScale, environment.displayScale)
            .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.font, environment.font)
            .environment(\.isEnabled, isEnabled)
            .environment(\.mediaReadAccess, environment.mediaReadAccess)
            .environment(\.accessibilityEnabled, true)
            .tint(Color.louppeAccent))
    }

    /// Whether tiles have to be drawn again.
    func differs(from other: MediaTileLook) -> Bool {
        pictures !== other.pictures || currentInk != other.currentInk || selectedInk != other.selectedInk
            || dashesSelection != other.dashesSelection || isEnabled != other.isEnabled
    }
}

/// Never animates: a tile shows its next state at once.
class StillLayer: CALayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
}

private final class StillShapeLayer: CAShapeLayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
}

/// Never shown. It lends a badge its display scale while SwiftUI lays it out.
private final class BadgeWindow: NSWindow {
    private let scale: CGFloat
    init(_ content: NSView, scale: CGFloat) {
        self.scale = scale
        super.init(contentRect: content.frame, styleMask: .borderless, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        contentView = content
    }
    override var backingScaleFactor: CGFloat { scale }
}

/// Every badge of a tile is one of a few pictures, made once by the SwiftUI
/// view that defines it and shared by all tiles.
@MainActor
final class MediaTilePictures {
    enum Badge: Hashable {
        case decision(PhotoItemRatingState, dimmed: Bool)
        case stars(PhotoItemStarRatingState, vertical: Bool)
        case label(PhotoItemColorLabelState, compact: Bool)
        case cues([String], columns: Int)
        /// A look has one set of pictures for active and inactive windows.
        case dashedOutline(CGSize, isActive: Bool)
        case placeholder
        case openingPlaceholder(isPhoto: Bool)
        case duration(TimeInterval?)
        /// Media without a picture of its own fill the photo's place.
        case text(String, CGSize)
        case audio(String, duration: TimeInterval?, isGrid: Bool, CGSize)
        case unsupported(String, CGSize)
    }

    /// SwiftUI rounds each part of a badge to whole pixels where it lands, so
    /// a badge half a pixel lower is another picture. Its parts start on whole
    /// or half pixels, which leaves four cases on each axis.
    struct Key: Hashable { let badge: Badge, x: Int, y: Int }

    let scale: CGFloat
    let rightToLeft: Bool
    private let environment: EnvironmentValues
    private let key: [AnyHashable]
    private var drawings: [Key: [CALayer]] = [:]
    private var sizes: [Badge: CGSize] = [:]
    private var bytes = 0
    private static let maximumBytes = 16 * 1024 * 1024
    /// Room around a badge for its shadow.
    private static let bleed: CGFloat = 5
    /// The collection on the way out hands its pictures to the next one.
    private static weak var last: MediaTilePictures?

    static func current(_ environment: EnvironmentValues) -> MediaTilePictures {
        let key: [AnyHashable] = [
            environment.displayScale, environment.layoutDirection, environment.locale, environment.colorScheme,
            environment.colorSchemeContrast, environment.accessibilityReduceTransparency,
            environment.accessibilityDifferentiateWithoutColor, environment.legibilityWeight, environment.dynamicTypeSize,
            NSColor.louppeAccentColor]
        if let last, last.key == key { return last }
        let pictures = MediaTilePictures(environment, key: key)
        last = pictures
        return pictures
    }

    private init(_ environment: EnvironmentValues, key: [AnyHashable]) {
        self.environment = environment
        self.key = key
        scale = max(1, environment.displayScale)
        rightToLeft = environment.layoutDirection == .rightToLeft
    }

    /// The badge's own size, before any rounding.
    func size(of badge: Badge) -> CGSize {
        if let size = sizes[badge] { return size }
        var size = CGSize.zero
        renderer(view(badge)).render { size = $0; _ = $1 }
        sizes[badge] = size
        return size
    }

    /// Cue icons fill rows of `columns`, inside at least their 36-point hover area.
    static func cueSize(count: Int, columns: Int) -> CGSize {
        let step = TileBadgeLayout.height + TileBadgeLayout.spacing
        func length(_ icons: Int) -> CGFloat { max(TileBadgeLayout.cueTargetHeight, CGFloat(icons) * step - TileBadgeLayout.spacing) }
        return CGSize(width: length(columns), height: length((count + columns - 1) / columns))
    }

    static func cueColumns(count: Int, width: CGFloat) -> Int {
        max(1, min(count, Int((width + TileBadgeLayout.spacing) / (TileBadgeLayout.height + TileBadgeLayout.spacing))))
    }

    /// The picture of a badge whose content starts at `origin`, and where that
    /// picture itself starts.
    func place(_ badge: Badge, at origin: CGPoint) -> (key: Key, origin: CGPoint) {
        func split(_ value: CGFloat) -> (whole: CGFloat, quarter: Int) {
            let pixels = value * scale, whole = (pixels + 0.001).rounded(.down), rest = pixels - whole
            return (whole / scale, rest < 0.001 ? 0 : rest < 0.499 ? 1 : rest < 0.501 ? 2 : 3)
        }
        let x = split(origin.x), y = split(origin.y)
        return (Key(badge: badge, x: x.quarter, y: y.quarter), CGPoint(x: x.whole - Self.bleed, y: y.whole - Self.bleed))
    }

    func layers(for key: Key) -> [CALayer] {
        (drawings[key] ?? draw(key)).map { copy($0) }
    }

    /// The window server draws a badge's backdrop and shadows, so a flat
    /// picture never matches it to the pixel. SwiftUI makes a badge of two or
    /// three plain layers; a tile shows copies of those.
    private func draw(_ key: Key) -> [CALayer] {
        let size = size(of: key.badge)
        // Whole points: a window has no other size, and would center the badge.
        func room(_ length: CGFloat) -> CGFloat { length.rounded(.up) + 2 * Self.bleed + 1 }
        let host = NSHostingView(rootView: view(key.badge)
            .padding(.leading, Self.bleed + CGFloat(key.x) / 4 / scale)
            .padding(.top, Self.bleed + CGFloat(key.y) / 4 / scale)
            .frame(width: room(size.width), height: room(size.height), alignment: .topLeading)
            // `leading` above means left: the caller mirrors positions.
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.self, environment))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame.size = CGSize(width: room(size.width), height: room(size.height))
        let window = BadgeWindow(host, scale: scale)
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let layers = host.layer?.sublayers ?? []
        let drawing = (layers.isEmpty ? [host.layer].compactMap(\.self) : layers).map { copy($0, isSwiftUIs: true) }
        // No drawing takes more than a picture of its size.
        bytes += Int(host.frame.width * host.frame.height * scale * scale) * 4
        if bytes > Self.maximumBytes { drawings.removeAll(); bytes = 0 }
        drawings[key] = drawing
        return drawing
    }

    private static let copiedKeys = [
        "position", "bounds", "anchorPoint", "transform", "opacity", "hidden", "masksToBounds", "backgroundColor", "cornerRadius",
        "cornerCurve", "maskedCorners", "contents", "contentsScale", "allowsGroupOpacity", "allowsEdgeAntialiasing",
        "edgeAntialiasingMask", "shadowColor", "shadowOpacity", "shadowRadius", "shadowOffset", "shadowPath"]
    private static let copiedShapeKeys = [
        "path", "fillColor", "fillRule", "strokeColor", "lineWidth", "lineCap", "lineJoin", "miterLimit", "lineDashPattern", "lineDashPhase"]

    /// A layer that looks the same. Of SwiftUI's own it takes only what plain
    /// layers have too; symbols, text and anything unknown become a picture.
    private func copy(_ layer: CALayer, isSwiftUIs: Bool = false) -> CALayer {
        let isShape = layer is CAShapeLayer, parts = layer.sublayers ?? []
        let copy: CALayer = isShape ? StillShapeLayer() : StillLayer()
        for key in Self.copiedKeys + (isShape ? Self.copiedShapeKeys : []) { copy.setValue(layer.value(forKey: key), forKey: key) }
        if isSwiftUIs {
            // The shadow's color already has the backdrop's opacity. With a path
            // of its own the shadow doesn't take that a second time.
            if layer.shadowOpacity > 0, layer.shadowPath == nil, layer.backgroundColor != nil {
                copy.shadowPath = RoundedRectangle(cornerRadius: layer.cornerRadius, style: layer.cornerCurve == .continuous ? .continuous : .circular)
                    .path(in: layer.bounds).cgPath
            }
            let isPlain = isShape || !parts.isEmpty || type(of: layer) == CALayer.self && layer.contents == nil
            if !isPlain || layer.mask != nil || layer.filters?.isEmpty == false || layer.compositingFilter != nil {
                copy.contents = picture(of: layer)
                copy.contentsScale = scale
                return copy
            }
        }
        copy.sublayers = parts.map { self.copy($0, isSwiftUIs: isSwiftUIs) }
        return copy
    }

    /// Without its shadow and opacity, which the copy has.
    private func picture(of layer: CALayer) -> CGImage? {
        let size = CGSize(width: (layer.bounds.width * scale).rounded(.up), height: (layer.bounds.height * scale).rounded(.up))
        func context(_ space: CGColorSpace?) -> CGContext? {
            space.flatMap { CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }
        }
        // Edges between two colors blend as they do in a window.
        guard let context = context(NSScreen.main?.colorSpace?.cgColorSpace) ?? context(CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
        layer.shadowOpacity = 0
        layer.opacity = 1
        layer.render(in: context)
        return context.makeImage()
    }

    func caption(_ title: String, width: CGFloat) -> CGImage? {
        renderer(ReviewGridCaption(title: title).frame(width: width)).cgImage
    }

    private func renderer(_ content: some View) -> ImageRenderer<some View> {
        let renderer = ImageRenderer(content: content.environment(\.self, environment))
        renderer.scale = scale
        return renderer
    }

    @ViewBuilder private func view(_ badge: Badge) -> some View {
        Group {
            switch badge {
            case .decision(let state, let isDimmed):
                RatingBadge(rating: state.effectiveRating, isMixed: state == .mixed, size: TileBadgeLayout.height)
                    .opacity(isDimmed ? 0.5 : 1)
            case .stars(let state, let isVertical):
                TileStarBadge(state: state, isVertical: isVertical).foregroundStyle(.white).shadow(radius: 1)
            case .label(let state, let isCompact):
                TileColorLabelBadge(state: state, showsName: environment.accessibilityDifferentiateWithoutColor, isCompact: isCompact)
                    .foregroundStyle(.white).shadow(radius: 1)
            case .cues(let symbols, let columns):
                QualityCueIconRow(symbols: symbols, wraps: true).foregroundStyle(.white)
                    .frame(width: Self.cueSize(count: symbols.count, columns: columns).width, alignment: .bottomLeading)
            case .dashedOutline(let size, let isActive):
                Color.clear.frame(width: size.width, height: size.height)
                    .reviewTileSelectionOutline(isCurrent: false, isSelected: true)
                    .environment(\.appearsActive, isActive)
            case .placeholder:
                Image(systemName: "photo").foregroundStyle(.secondary)
            case .openingPlaceholder(let isPhoto):
                Image(systemName: isPhoto ? "photo" : "doc").font(.title2).foregroundStyle(.secondary)
            case .duration(let duration):
                MediaDurationBadge(duration: duration)
            case .text(let type, let size):
                TextThumbnail(type: type).frame(width: size.width, height: size.height)
            case .audio(let type, let duration, let isGrid, let size):
                AudioThumbnail(type: type, duration: duration, isGrid: isGrid).frame(width: size.width, height: size.height)
            case .unsupported(let type, let size):
                UnsupportedThumbnail(type: type).frame(width: size.width, height: size.height)
            }
        }
        .environment(\.layoutDirection, environment.layoutDirection)
        .fixedSize()
    }
}
