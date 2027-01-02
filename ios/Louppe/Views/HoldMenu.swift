import UIKit

/// One element: a piece of glass with its sign, of the family of the viewer's Yes and No. It has a hint of its
/// colour, and is deep once the photo has the mark or the finger is on it.
///
/// UIKit and not SwiftUI: on iOS 27 SwiftUI moves a piece of glass that changes its size apart from the sign on
/// it. The glass jumped at once, the sign slid after it, and as the menu closed the signs stayed behind.
private final class HoldElement: UIControl {
    let choice: HoldChoice
    /// The photo has this mark whole: choosing it takes the mark away.
    private let isLit: Bool
    var isAimed = false { didSet { if isAimed != oldValue { turn() } } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { turn() } } }
    private var isShown = false
    private let glass = UIVisualEffectView(), sign = UIImageView()

    private var isOn: Bool { isLit || isAimed || isHighlighted }

    init(_ target: HoldTouch.Target, isLit: Bool) {
        (choice, self.isLit) = (target.choice, isLit)
        super.init(frame: target.frame)
        glass.frame = bounds
        glass.cornerConfiguration = .capsule()
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        // Drawn for the size under the finger, so that it is sharp there.
        sign.image = UIImage(systemName: choice.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 23 * HoldLayout.grown, weight: .semibold))
        sign.contentMode = .center
        sign.frame = bounds
        sign.transform = CGAffineTransform(scaleX: 1 / HoldLayout.grown, y: 1 / HoldLayout.grown)
        addSubview(sign)
        hoverStyle = UIHoverStyle(shape: .circle)
        isAccessibilityElement = true
        accessibilityLabel = choice.name
        accessibilityTraits = isLit ? [.button, .selected] : .button
        accessibilityIdentifier = "hold \(choice.name)"
        draw()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func draw() {
        let isCalm = UIAccessibility.isReduceMotionEnabled, scale = !isShown && !isCalm ? 0.4 : (isAimed || isHighlighted) && !isCalm ? HoldLayout.grown : 1
        transform = CGAffineTransform(scaleX: scale, y: scale)
        sign.tintColor = isOn ? .white : choice == .yes ? .yes : choice == .no ? .no : .white
        sign.alpha = isShown ? 1 : 0
        guard isShown else { return glass.effect = nil }
        let effect = UIGlassEffect(style: .regular), fill: UIColor = choice == .yes ? .yesFill : .noFill
        effect.tintColor = isOn ? fill : choice == .delete ? nil : fill.withAlphaComponent(0.3)
        glass.effect = effect
    }

    /// The finger came or went. Glass, colour, sign and size in one move.
    private func turn() {
        guard isShown else { return }
        UIView.animate(springDuration: 0.2, bounce: 0.3, options: [.beginFromCurrentState, .allowUserInteraction]) { self.draw() }
    }

    func show() {
        isShown = true
        UIView.animate(springDuration: 0.2, bounce: 0.25, options: [.beginFromCurrentState, .allowUserInteraction]) { self.draw() }
    }

    /// Sooner than the photo is back in its tile.
    func hide() {
        isShown = false
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) { self.draw() }
    }
}

/// A photo that is held in the grid: it lifts out of its tile, the rest goes dark, and Yes, No and Delete stand
/// above it. It lies on the grid's window, over the bars, and takes every touch while it is open.
@MainActor final class HoldMenu {
    enum Ending {
        /// The photo flies back into its tile.
        case back
        /// Gone at once: the window turned, the app left the screen, the photo is no more.
        case now
        /// The viewer's flight takes the picture where it stands.
        case handOver
    }

    let stack: Stack, photo: Photo
    private weak var grid: GridController?
    private let curtain = Curtain(), dim = UIView(), hero = UIImageView()
    private let elements: [HoldElement]
    /// The finger that opened it is gone, so taps count.
    private(set) var takesTaps = false
    private var touch: HoldTouch
    /// When the elements came up. Until then he can't mean one.
    private var shown: Double?
    private var age: Double { shown.map { CACurrentMediaTime() - $0 } ?? 0 }
    private var moves: [UIViewPropertyAnimator] = []
    private var request: ImageLoader.Request?
    private var isOver = false
    private let tick = UISelectionFeedbackGenerator()
    /// As a photo has that is held in Photos.
    private static let corner: CGFloat = 14

    /// Where the picture stands now and what it shows, for the flight to the viewer.
    var picture: (frame: CGRect, image: UIImage?) { ((hero.layer.presentation() ?? hero.layer).frame, hero.image) }

    /// `finger` is where the touch is now, in the window. Nil opens it at rest, for a pointer or VoiceOver.
    init?(_ stack: Stack, showing photo: Photo, lit: Set<HoldChoice>, finger: CGPoint?, in grid: GridController) {
        guard let window = grid.view.window, let tile = grid.tileInView(stack.id) else { return nil }
        (self.stack, self.photo, self.grid) = (stack, photo, grid)
        let room = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 10, dy: 8)
        let layout = HoldLayout(tile: tile.frame, ratio: photo.aspectRatio, room: room, bar: grid.tileRoom(in: nil).minY, choices: CardPhoto.isOnCard(photo.id) ? [.no, .yes] : [.no, .yes, .delete])
        elements = layout.elements.map { HoldElement($0, isLit: lit.contains($0.choice)) }
        touch = HoldTouch(origin: finger ?? .zero, targets: layout.elements)

        curtain.frame = window.bounds
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curtain.accessibilityViewIsModal = true
        // The grid is dark under the elements in either appearance.
        curtain.overrideUserInterfaceStyle = .dark
        dim.frame = curtain.bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        dim.alpha = 0
        // Where the photo stood: as dark as the photos around it, not the paper under the grid.
        let place = tile.frame.intersection(grid.tileRoom(in: nil))
        if !place.isNull {
            let gap = UIView(frame: place)
            gap.backgroundColor = UIColor.black.withAlphaComponent(0.85)
            dim.addSubview(gap)
        }
        hero.image = tile.image ?? ImageLoader.shared.ready(photo.id)
        hero.contentMode = .scaleAspectFill
        hero.clipsToBounds = true
        hero.layer.minificationFilter = .trilinear
        hero.backgroundColor = .secondarySystemFill
        hero.layer.cornerCurve = .continuous
        hero.frame = tile.frame
        hero.isAccessibilityElement = true
        hero.accessibilityLabel = "Open"
        hero.accessibilityTraits = .button
        hero.accessibilityIdentifier = "held photo"
        for view in [dim, hero] + elements { curtain.addSubview(view) }
        curtain.accessibilityElements = [hero] + elements
        window.addSubview(curtain)
        grid.lift(stack.id, true)

        let isCalm = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.dim.alpha = 1 }
        if isCalm {
            hero.frame = layout.photo
            hero.layer.cornerRadius = Self.corner
            hero.alpha = 0
            UIView.animate(withDuration: 0.2) { self.hero.alpha = 1 }
        } else {
            moves = Self.fly(hero, to: layout.photo, corner: Self.corner, in: 0.26, damping: 0.8)
        }
        elements.forEach { $0.show() }
        shown = CACurrentMediaTime()
        // A finger that went on its way during the first moment and rests since then would never be asked again.
        DispatchQueue.main.asyncAfter(deadline: .now() + HoldTouch.blind + 0.01) { [weak self] in
            guard let self, !isOver, !takesTaps else { return }
            touch.look(after: age)
            show()
        }
        UIAccessibility.post(notification: .screenChanged, argument: hero)
        tick.prepare()

        for element in elements { element.addAction(UIAction { [weak self, choice = element.choice] _ in self?.choose(choice) }, for: .touchUpInside) }
        hero.accessibilityActivateBlock = { [weak self] in self?.open(); return true }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        curtain.addGestureRecognizer(tap)
        // While the finger that opened it is down, any other finger lands on the dark and ends it.
        curtain.touched = { [weak self] in if let self, !takesTaps { close() } }
        curtain.escapes = { [weak self] in self?.close() }
        // The sharper picture, when it is there. Never from the network.
        request = ImageLoader.shared.load(photo.id, .preview) { [weak self] image in
            guard let self, !isOver, hero.image.map({ image.size.width * image.scale > $0.size.width * $0.scale }) ?? true else { return }
            hero.image = image
        }
        if finger == nil { takeTaps() }
    }

    /// The finger that opened it is gone: from now on a tap chooses.
    private func takeTaps() {
        takesTaps = true
        curtain.takesAll = false
    }

    private func open() { if !isOver { grid?.openHeld() } }
    private func close() { if !isOver { grid?.closeHold() } }

    /// On the photo or beside it. The elements have their own.
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: curtain)
        guard takesTaps, !elements.contains(where: { $0.frame.contains(point) }) else { return }
        if hero.frame.contains(point) { open() } else { close() }
    }

    // MARK: The finger that opened it

    func moved(to point: CGPoint) {
        guard !isOver, !takesTaps else { return }
        touch.move(to: point, after: age)
        show()
    }

    private func show() {
        guard touch.aimed != elements.first(where: \.isAimed)?.choice else { return }
        aim(touch.aimed)
        tick.selectionChanged()
        tick.prepare()
    }

    private func aim(_ choice: HoldChoice?) { for element in elements { element.isAimed = element.choice == choice } }

    /// The finger is gone. Says what that meant.
    func lifted() -> HoldTouch.Outcome {
        guard !isOver, !takesTaps else { return .stay }
        let outcome = touch.lifted
        if outcome == .stay { takeTaps() }
        return outcome
    }

    private func choose(_ choice: HoldChoice) {
        guard !isOver else { return }
        aim(choice)
        grid?.choose(choice)
    }

    // MARK: Ending

    func end(_ ending: Ending) {
        guard !isOver else { return }
        isOver = true
        ImageLoader.shared.cancel(request)
        Self.halt(moves)
        moves = []
        curtain.accessibilityViewIsModal = false
        switch ending {
        case .now:
            grid?.lift(stack.id, false)
            // A tap that was on its way to an element must not fall on a tile.
            curtain.subviews.forEach { $0.removeFromSuperview() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [curtain] in curtain.removeFromSuperview() }
        case .handOver:
            hero.removeFromSuperview()
            elements.forEach { $0.hide() }
            curtain.isUserInteractionEnabled = false
            // The black of the viewer comes as this goes.
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { self.dim.alpha = 0 } completion: { _ in self.curtain.removeFromSuperview() }
        case .back:
            // The grid answers from the first frame.
            curtain.isUserInteractionEnabled = false
            elements.forEach { $0.hide() }
            UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) { self.dim.alpha = 0 }
            land()
        }
    }

    /// Into the tile, where that is by now. Without one in view, or with Reduce Motion, the picture fades.
    private func land() {
        guard !UIAccessibility.isReduceMotionEnabled, let grid, let target = grid.tileInView(stack.id) else {
            grid?.lift(stack.id, false)
            grid?.focus(stack.id)
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { self.hero.alpha = 0 } completion: { _ in self.curtain.removeFromSuperview() }
            return
        }
        var frame = target.frame, narrows: (() -> Void)?
        // A tile that stands partly under a bar: the picture must not lie over the bar as the dark lifts.
        let room = grid.tileRoom(in: nil)
        if !room.contains(frame.insetBy(dx: 0, dy: 1)) {
            let port = UIView(frame: curtain.bounds)
            port.clipsToBounds = true
            curtain.insertSubview(port, aboveSubview: dim)
            port.addSubview(hero)
            frame = frame.offsetBy(dx: -room.minX, dy: -room.minY)
            narrows = { port.frame = room }
        }
        // The grid has let go of the menu by now, so the way back holds on to it.
        moves = Self.fly(hero, to: frame, corner: 0, in: 0.26, damping: 0.9, along: narrows) { self.landed() }
    }

    /// The tile shows its photo again, with its mark, and the picture over it fades.
    private func landed(quickly: Bool = false) {
        guard curtain.superview != nil, hero.superview != nil else { return }
        Self.halt(moves)
        moves = []
        grid?.lift(stack.id, false)
        if !quickly { grid?.focus(stack.id) }
        UIView.animate(withDuration: quickly ? 0.08 : 0.12, delay: 0, options: .curveEaseOut) { self.hero.alpha = 0 } completion: { _ in self.curtain.removeFromSuperview() }
    }

    /// The grid scrolled or took in other photos while the picture was on its way back.
    func gridMoved() { if isOver, !moves.isEmpty { landed(quickly: true) } }

    private static func halt(_ moves: [UIViewPropertyAnimator]) { for move in moves where move.state == .active { move.stopAnimation(true) } }

    private static func fly(_ view: UIView, to frame: CGRect, corner: CGFloat, in time: TimeInterval, damping: CGFloat, along: (() -> Void)? = nil, then done: (() -> Void)? = nil) -> [UIViewPropertyAnimator] {
        let move = UIViewPropertyAnimator(duration: time, timingParameters: UISpringTimingParameters(dampingRatio: damping))
        move.addAnimations {
            along?()
            view.center = CGPoint(x: frame.midX, y: frame.midY)
            view.bounds.size = frame.size
            view.layer.cornerRadius = corner
        }
        if let done { move.addCompletion { if $0 == .end { done() } } }
        move.startAnimation()
        return [move]
    }

    /// Under the elements. A second finger while the first still slides ends it, and VoiceOver's escape closes it.
    private final class Curtain: UIView {
        var touched: () -> Void = {}
        var escapes: () -> Void = {}
        /// While the finger that opened it is down, a second one is about nothing below, not even an element.
        var takesAll = true

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            return takesAll && isUserInteractionEnabled && bounds.contains(point) ? self : super.hitTest(point, with: event)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { touched() }
        override func accessibilityPerformEscape() -> Bool { escapes(); return true }
    }
}
