import AppKit
import MapKit

/// One pin: a photo, or a group of photos whose pins would touch.
final class PhotoPin: NSObject, MKAnnotation {
    /// Enough to recognise the same group after a zoom step or a filter
    /// change, so its view stays instead of blinking.
    struct Key: Hashable {
        let first: Int
        let last: Int
        let count: Int
    }

    let key: Key
    let center: WorldPoint
    /// Positions in `SessionStore.items`, in display order.
    let itemIndices: [Int]
    let coordinate: CLLocationCoordinate2D
    /// Where the pin splits off from when zooming in.
    var origin: WorldPoint?

    init(itemIndices: [Int], center: WorldPoint) {
        self.itemIndices = itemIndices
        self.center = center
        key = Self.key(itemIndices)
        coordinate = CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
    }

    static func key(_ itemIndices: [Int]) -> Key {
        Key(first: itemIndices.first ?? 0, last: itemIndices.last ?? 0, count: itemIndices.count)
    }

    var isCluster: Bool { itemIndices.count > 1 }
}

/// What a pin shows. Equal values skip drawing.
struct PhotoPinAppearance: Equatable {
    var count = 1
    var isCurrent = false
    var isSelected = false
    var isWhollySelected = false
    var rating: Rating = .undecided
    var isRightToLeft = false
}

/// A small square thumbnail with the Browser's corner and outline. Plain
/// layers: a dense map shows a few hundred of these while it moves.
final class PhotoPinView: MKAnnotationView {
    static let reuseIdentifier = "louppe.map.pin"
    static let side: CGFloat = 52
    /// The pin and the gap that keeps two outlines apart.
    nonisolated static let spacing: CGFloat = 62

    private let frameLayer = CALayer()
    private let imageLayer = CALayer()
    private let badgeLayer = CALayer()
    private let countLayer = CATextLayer()
    private let ratingLayer = CALayer()
    private var imageTask: Task<Void, Never>?
    private var imageKey: PhotoContentRevision?
    private(set) var appearanceState = PhotoPinAppearance()
    var makeMenu: (() -> NSMenu?)?
    var press: (() -> Void)?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        wantsLayer = true
        displayPriority = .required
        collisionMode = .none
        canShowCallout = false
        layer?.masksToBounds = false
        frameLayer.cornerCurve = .continuous
        frameLayer.shadowOpacity = 0.25
        frameLayer.shadowRadius = 2
        frameLayer.shadowOffset = .zero
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.cornerCurve = .continuous
        countLayer.alignmentMode = .center
        countLayer.truncationMode = .none
        badgeLayer.addSublayer(countLayer)
        for sublayer in [frameLayer, imageLayer, badgeLayer, ratingLayer] { layer?.addSublayer(sublayer) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        imageKey = nil
        layer?.removeAllAnimations()
        makeMenu = nil
        press = nil
        withoutAnimation { imageLayer.contents = nil }
    }

    // MARK: - Content

    func show(_ item: PhotoItem, sourceAccess: MediaReadAccess?) {
        let revision = item.contentRevision
        guard revision != imageKey else { return }
        imageKey = revision
        imageTask?.cancel()
        imageTask = nil
        if let cached = ImagePipeline.shared.cachedThumbnail(for: item) {
            setImage(cached)
            return
        }
        withoutAnimation { imageLayer.contents = nil }
        imageTask = Task { [weak self] in
            let image = await ImagePipeline.shared.thumbnail(for: item, sourceAccess: sourceAccess)
            guard !Task.isCancelled, let self, self.imageKey == revision else { return }
            self.setImage(image)
        }
    }

    private func setImage(_ image: NSImage?) {
        withoutAnimation {
            imageLayer.contents = image.flatMap { image in
                image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
    }

    var hasImage: Bool { imageLayer.contents != nil }

    func apply(_ state: PhotoPinAppearance) {
        guard state != appearanceState else { return }
        appearanceState = state
        zPriority = state.isCurrent ? .max : state.isSelected ? .defaultSelected : .defaultUnselected
        render()
    }

    // MARK: - Drawing

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    /// Also called when the window becomes or stops being the main one.
    func render() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            withoutAnimation { renderLayers() }
        }
    }

    private func renderLayers() {
        let scale = window?.backingScaleFactor ?? 2
        let state = appearanceState
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let distinct = contrast || NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        let outlined = state.isCurrent || state.isSelected
        let line = outlined ? ReviewTileMetrics.selectionLineWidth : contrast ? 2 : 1.5
        let corner = ReviewTileMetrics.mediaCornerRadius
        let ink = window?.isMainWindow ?? true ? NSColor.louppeAccentColor : .unemphasizedSelectedContentBackgroundColor

        frameLayer.frame = bounds
        frameLayer.cornerRadius = corner
        frameLayer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: corner, cornerHeight: corner, transform: nil)
        frameLayer.backgroundColor = state.isCurrent ? ink.cgColor
            : state.isSelected ? ink.withAlphaComponent(distinct ? 1 : 0.7).cgColor
            : contrast ? NSColor.labelColor.cgColor : NSColor.windowBackgroundColor.cgColor
        imageLayer.frame = bounds.insetBy(dx: line, dy: line)
        imageLayer.cornerRadius = corner - line + 1
        imageLayer.backgroundColor = NSColor.quaternarySystemFill.cgColor

        badgeLayer.isHidden = state.count < 2
        if state.count > 1 {
            let text = L10n.number(state.count)
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let size = (text as NSString).size(withAttributes: [.font: font])
            let height: CGFloat = 18
            let width = max(size.width.rounded(.up) + 10, height)
            let x = state.isRightToLeft ? -6 : bounds.maxX + 6 - width
            badgeLayer.frame = CGRect(x: x, y: isFlipped ? -6 : bounds.maxY + 6 - height, width: width, height: height)
            badgeLayer.cornerRadius = height / 2
            badgeLayer.backgroundColor = (state.isWhollySelected ? NSColor.louppeFilledAccentColor : .windowBackgroundColor).cgColor
            badgeLayer.borderWidth = contrast ? 1 : 0.5
            badgeLayer.borderColor = (contrast ? NSColor.labelColor : .separatorColor).cgColor
            countLayer.font = font
            countLayer.fontSize = font.pointSize
            countLayer.string = text
            countLayer.contentsScale = scale
            countLayer.foregroundColor = (state.isWhollySelected ? NSColor.white : .labelColor).cgColor
            countLayer.frame = CGRect(x: 0, y: ((height - size.height) / 2).rounded(), width: width, height: size.height.rounded(.up))
        }

        ratingLayer.isHidden = state.rating == .undecided
        if state.rating != .undecided {
            let size: CGFloat = 16
            let x = state.isRightToLeft ? line + 3 : bounds.maxX - size - line - 3
            ratingLayer.frame = CGRect(x: x, y: isFlipped ? bounds.maxY - size - line - 3 : line + 3, width: size, height: size)
            ratingLayer.contentsScale = scale
            ratingLayer.contents = Self.ratingImage(state.rating, size: size)?.layerContents(forContentsScale: scale)
        }
    }

    /// The colors and shapes of `RatingBadge`.
    private static func ratingImage(_ rating: Rating, size: CGFloat) -> NSImage? {
        let yes = rating == .yes
        let configuration = NSImage.SymbolConfiguration(pointSize: size - 2, weight: .bold)
            .applying(.init(paletteColors: yes
                ? [RatingBadge.yesSymbolColor, RatingBadge.yesFillColor]
                : [RatingBadge.noSymbolColor, RatingBadge.noFillColor]))
        return NSImage(systemSymbolName: yes ? "checkmark.circle.fill" : "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: - Interaction

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        press()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = makeMenu?() else { return false }
        return menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.midY), in: self)
    }
}
