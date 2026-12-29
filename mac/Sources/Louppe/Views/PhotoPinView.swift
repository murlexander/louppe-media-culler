import AppKit
import MapKit

/// One pin: a photo, or a group of photos whose pins would touch.
final class PhotoPin: NSObject, MKAnnotation {
    /// The same photos in the same order keep their pin after a zoom step or a
    /// filter change, so its view stays instead of blinking. Every member
    /// counts: one hidden photo must never stay behind in a reused pin.
    struct Key: Hashable {
        let members: [Int]

        static func == (a: Key, b: Key) -> Bool { a.members == b.members }

        func hash(into hasher: inout Hasher) {
            hasher.combine(members.count)
            hasher.combine(members.first)
            hasher.combine(members.last)
        }
    }

    let key: Key
    let center: WorldPoint
    let coordinate: CLLocationCoordinate2D
    /// Where the pin splits off from when zooming in.
    var origin: WorldPoint?
    /// `MapCanvas` keeps these up to date: how many members are marked Yes,
    /// marked No and selected.
    var yes = 0
    var no = 0
    var selected = 0

    init(key: Key, center: WorldPoint) {
        self.key = key
        self.center = center
        coordinate = CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
    }

    /// Positions in `SessionStore.items`, in display order.
    var itemIndices: [Int] { key.members }
    var isCluster: Bool { itemIndices.count > 1 }
}

/// What a pin shows. Equal values skip drawing.
struct PhotoPinAppearance: Equatable {
    var count = 1
    /// Decisions inside a group. A single photo shows `rating` instead.
    var yes = 0
    var no = 0
    var isCurrent = false
    var isSelected = false
    var isWhollySelected = false
    var rating: Rating = .undecided
    var isRightToLeft = false
}

/// Answers a pin when it is asked, so marking a photo prepares no menus.
@MainActor
protocol PhotoPinActions: AnyObject {
    func menu(for pin: PhotoPin) -> NSMenu?
    func press(_ pin: PhotoPin)
    func accessibilityName(of pin: PhotoPin) -> String
    func accessibilityState(of pin: PhotoPin) -> String
    func accessibilityActions(for pin: PhotoPin) -> [NSAccessibilityCustomAction]
}

/// A small square thumbnail with the Browser's corner, standing above its spot
/// on a short pointer. Plain layers: a dense map shows a few hundred of these
/// while it moves.
final class PhotoPinView: MKAnnotationView {
    static let reuseIdentifier = "louppe.map.pin"
    static let side: CGFloat = 52
    /// From the photo's lower edge to the spot, so the place's name stays readable.
    static let pointerHeight: CGFloat = 8
    /// The pin and the gap that keeps two outlines apart.
    nonisolated static let spacing: CGFloat = 62

    /// The accent outline of a current or selected pin, then the white frame.
    private let outlineLayer = CAShapeLayer()
    private let frameLayer = CAShapeLayer()
    private let imageLayer = CALayer()
    private let trackLayer = CAShapeLayer()
    private let yesLayer = CAShapeLayer()
    private let noLayer = CAShapeLayer()
    private let badgeLayer = CALayer()
    private let countLayer = CATextLayer()
    private let ratingLayer = CALayer()
    private var imageTask: Task<Void, Never>?
    private var imageKey: PhotoContentRevision?
    private(set) var appearanceState = PhotoPinAppearance()
    weak var actions: PhotoPinActions?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        centerOffset = CGPoint(x: 0, y: -(Self.side / 2 + Self.pointerHeight))
        wantsLayer = true
        displayPriority = .required
        collisionMode = .none
        canShowCallout = false
        layer?.masksToBounds = false
        outlineLayer.lineJoin = .round
        frameLayer.shadowOpacity = 0.25
        frameLayer.shadowRadius = 2
        frameLayer.shadowOffset = .zero
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.cornerCurve = .continuous
        countLayer.alignmentMode = .center
        countLayer.truncationMode = .none
        badgeLayer.addSublayer(countLayer)
        for progress in [trackLayer, yesLayer, noLayer] {
            progress.fillColor = nil
            progress.lineWidth = progress === trackLayer ? 6 : 4
        }
        trackLayer.lineCap = .round
        noLayer.lineDashPattern = [3, 2]
        for sublayer in [outlineLayer, frameLayer, imageLayer, trackLayer, yesLayer, noLayer, badgeLayer, ratingLayer] {
            layer?.addSublayer(sublayer)
        }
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

    /// Geometry below has its origin in the lower left corner.
    private func placed(_ rect: CGRect) -> CGRect {
        isFlipped ? CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
    }

    private func placed(_ path: CGPath) -> CGPath {
        guard isFlipped else { return path }
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height)
        return path.copy(using: &flip) ?? path
    }

    private func renderLayers() {
        let scale = window?.backingScaleFactor ?? 2
        let state = appearanceState
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let isActive = window?.isMainWindow ?? true
        let ink = isActive ? NSColor.louppeAccentColor : .secondaryLabelColor

        // A current or selected pin grows upward; its tip stays on the spot.
        let growth: CGFloat = state.isCurrent ? 4 : state.isSelected ? 2 : 0
        let body = CGRect(x: -growth, y: 0, width: bounds.width + 2 * growth, height: bounds.height + 2 * growth)
        let line: CGFloat = 2
        let corner = ReviewTileMetrics.mediaCornerRadius + 1

        let shape = CGMutablePath()
        shape.addRoundedRect(in: body, cornerWidth: corner, cornerHeight: corner)
        shape.move(to: CGPoint(x: body.midX - 7, y: 0.5))
        shape.addLine(to: CGPoint(x: body.midX, y: -Self.pointerHeight))
        shape.addLine(to: CGPoint(x: body.midX + 7, y: 0.5))
        shape.closeSubpath()
        let outline = placed(shape)
        frameLayer.path = outline
        frameLayer.shadowPath = outline
        frameLayer.fillColor = NSColor.windowBackgroundColor.cgColor
        outlineLayer.path = outline
        outlineLayer.fillColor = nil
        // The line's inner half lies under the frame.
        outlineLayer.lineWidth = 2 * (state.isCurrent ? 4 : state.isSelected ? 2.5 : contrast ? 1 : 0)
        outlineLayer.strokeColor = (state.isCurrent || state.isSelected ? ink : NSColor.labelColor).cgColor
        imageLayer.frame = placed(body.insetBy(dx: line, dy: line))
        imageLayer.cornerRadius = corner - line + 1
        imageLayer.backgroundColor = NSColor.quaternarySystemFill.cgColor

        renderProgress(body: body, line: line)

        badgeLayer.isHidden = state.count < 2
        if state.count > 1 {
            let text = L10n.number(state.count)
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let size = (text as NSString).size(withAttributes: [.font: font])
            let height: CGFloat = 18
            let width = max(size.width.rounded(.up) + 10, height)
            badgeLayer.frame = placed(CGRect(x: state.isRightToLeft ? body.minX - 6 : body.maxX + 6 - width, y: body.maxY + 6 - height,
                                             width: width, height: height))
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
            ratingLayer.frame = placed(CGRect(x: state.isRightToLeft ? body.minX + line + 3 : body.maxX - size - line - 3, y: line + 3,
                                              width: size, height: size))
            ratingLayer.contentsScale = scale
            ratingLayer.contents = Self.ratingImage(state.rating, size: size)?.layerContents(forContentsScale: scale)
        }
    }

    /// A small bar over the photo: what is decided in a group, and by its empty
    /// part what is left. Yes is a whole line and No a dashed one, so neither
    /// depends on its color. A group nobody has marked shows no bar.
    private func renderProgress(body: CGRect, line: CGFloat) {
        let state = appearanceState
        let isMarked = state.count > 1 && state.yes + state.no > 0
        for progress in [trackLayer, yesLayer, noLayer] { progress.isHidden = !isMarked }
        guard isMarked else { return }
        let yes = CGFloat(state.yes) / CGFloat(state.count), no = CGFloat(state.no) / CGFloat(state.count)
        let start = CGPoint(x: body.minX + line + 5, y: line + 4.5), end = CGPoint(x: body.maxX - line - 5, y: start.y)
        let path = CGMutablePath()
        path.move(to: state.isRightToLeft ? end : start)
        path.addLine(to: state.isRightToLeft ? start : end)
        for progress in [trackLayer, yesLayer, noLayer] { progress.path = placed(path) }
        trackLayer.strokeColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
        yesLayer.strokeColor = RatingBadge.yesFillColor.cgColor
        noLayer.strokeColor = RatingBadge.noFillColor.cgColor
        yesLayer.strokeEnd = yes
        noLayer.strokeStart = yes
        noLayer.strokeEnd = yes + no
        // The first dash begins where Yes ends.
        noLayer.lineDashPhase = -yes * (end.x - start.x)
        yesLayer.isHidden = state.yes == 0
        noLayer.isHidden = state.no == 0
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

    private func answer<Value>(_ ask: (PhotoPinActions, PhotoPin) -> Value) -> Value? {
        guard let actions, let pin = annotation as? PhotoPin else { return nil }
        return ask(actions, pin)
    }

    override func menu(for event: NSEvent) -> NSMenu? { answer { $0.menu(for: $1) } ?? nil }

    override func accessibilityLabel() -> String? { answer { $0.accessibilityName(of: $1) } }
    override func accessibilityValue() -> Any? { answer { $0.accessibilityState(of: $1) } }
    override func isAccessibilitySelected() -> Bool { appearanceState.isCurrent || appearanceState.isSelected }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        answer { $0.accessibilityActions(for: $1) }
    }

    override func accessibilityPerformPress() -> Bool { answer { $0.press($1) } != nil }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = answer({ $0.menu(for: $1) }) ?? nil else { return false }
        return menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.midY), in: self)
    }
}
