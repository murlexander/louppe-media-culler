import SwiftUI
import UIKit

/// What a photo that is held in the grid can be told, in the order they stand in: as in the viewer, No at the
/// left of Yes, and Delete apart.
enum HoldChoice: CaseIterable {
    case no, yes, delete

    var name: String {
        switch self {
        case .no: "No"
        case .yes: "Yes"
        case .delete: "Delete"
        }
    }

    var symbol: String {
        switch self {
        case .no: "xmark"
        case .yes: "checkmark"
        case .delete: "trash"
        }
    }
}

/// Which element a finger means that pressed a photo and now slides, in the same touch. A value without a clock
/// or a view, so that it can be played through.
struct HoldTouch {
    struct Target: Equatable { var choice: HoldChoice, frame: CGRect }
    enum Outcome: Equatable { case stay, close, choose(HoldChoice) }

    /// A thumb that rests is never still. Within this of where it was as the elements came, nothing is meant.
    static let still: CGFloat = 24
    /// For this long after they came he has not seen them, and a thumb that rested before a scroll is on its way.
    static let blind = 0.2
    /// A finger that leaves its place sooner than this was on its way before he could see anything, as a thumb
    /// that rested and now scrolls. Nothing in that touch is a choice.
    static let early = 0.15
    /// A slide this far to the side is No at the left and Yes at the right, wherever the elements stand. The grid
    /// scrolls up and down only, so nothing else can be meant, and it counts from the first moment.
    static let aside: CGFloat = 32
    /// Around an element, the finger is on it.
    static let margin: CGFloat = 14
    /// How far off its direction a slide may point, and how much further an element keeps a finger it has.
    static let spread = 25.0, grip = 8.0
    /// A slide that goes on this far beyond an element was not for it: a thumb that scrolls does that.
    static let past: CGFloat = 44

    /// Where the finger was as the elements came, which is not where it came down.
    let origin: CGPoint
    let targets: [Target]
    private(set) var hasMoved = false
    private var wasOnItsWay = false
    private(set) var aimed: HoldChoice?
    private var last: CGPoint
    /// Elements that came up right under the finger. They count once it has left them.
    private var underneath: [Target]

    init(origin: CGPoint, targets: [Target]) {
        (self.origin, self.targets, last) = (origin, targets, origin)
        underneath = targets.filter { Self.isOn($0, origin) }
    }

    private static func isOn(_ target: Target, _ point: CGPoint) -> Bool { target.frame.insetBy(dx: -margin, dy: -margin).contains(point) }

    /// How far a slide must go before its direction counts: part of the way to the element, so that a far one
    /// needs no long slide and a near one is not chosen by a twitch.
    static func reach(to target: CGRect, from origin: CGPoint) -> CGFloat {
        let way = hypot(max(target.minX - origin.x, 0, origin.x - target.maxX), max(target.minY - origin.y, 0, origin.y - target.maxY))
        return max(44, min(96, way * 0.4))
    }

    mutating func move(to point: CGPoint, after time: TimeInterval) {
        last = point
        underneath.removeAll { !Self.isOn($0, point) }
        let way = CGVector(dx: point.x - origin.x, dy: point.y - origin.y), length = hypot(way.dx, way.dy)
        let isSideways = abs(way.dx) > abs(way.dy) * 1.2
        if length > Self.still, !hasMoved { (hasMoved, wasOnItsWay) = (true, time < Self.early && !isSideways) }
        guard hasMoved, !wasOnItsWay, time >= Self.blind || isSideways else { return aimed = nil }
        // On an element, whatever the way there was. Between two, the one it had keeps it.
        let under = targets.filter { time >= Self.blind && Self.isOn($0, point) && !underneath.contains($0) }.sorted { distance(point, $0) < distance(point, $1) }
        if let nearest = under.first {
            if under.contains(where: { $0.choice == aimed }) && under.count > 1 && distance(point, under[1]) - distance(point, nearest) < Self.margin { return }
            if under.count == 1 || distance(point, under[1]) - distance(point, nearest) >= Self.margin / 2 { return aimed = nearest.choice }
        }
        if isSideways, abs(way.dx) >= Self.aside { return aimed = way.dx < 0 ? .no : .yes }
        // Or heading for one: far enough, not past it, and plainly for that one and not its neighbour.
        // Never for Delete, which stands straight above or below a finger at the right edge: that one has to be reached.
        let angles = targets.map { target in (target: target, angle: Self.angle(way, CGVector(dx: target.frame.midX - origin.x, dy: target.frame.midY - origin.y))) }.sorted { $0.angle < $1.angle }
        func holds(_ target: Target, _ angle: Double, extra: Double) -> Bool {
            guard target.choice != .delete else { return false }
            let far = hypot(target.frame.midX - origin.x, target.frame.midY - origin.y) + target.frame.width / 2 + Self.past
            return angle <= Self.spread + extra && length >= Self.reach(to: target.frame, from: origin) - (extra > 0 ? 10 : 0) && length <= far
        }
        guard let best = angles.first else { return aimed = nil }
        if let now = angles.first(where: { $0.target.choice == aimed }), now.angle <= best.angle + Self.grip, holds(now.target, now.angle, extra: Self.grip) { return }
        let isPlain = angles.count < 2 || angles[1].angle - best.angle >= Self.grip / 2
        aimed = isPlain && holds(best.target, best.angle, extra: 0) ? best.target.choice : nil
    }

    /// The elements have been there long enough now, and the finger may not have moved since.
    mutating func look(after time: TimeInterval) { move(to: last, after: time) }

    /// What letting go does. Without a move everything stays open, for a tap.
    var lifted: Outcome { aimed.map { .choose($0) } ?? (hasMoved ? .close : .stay) }

    private func distance(_ point: CGPoint, _ target: Target) -> CGFloat { hypot(point.x - target.frame.midX, point.y - target.frame.midY) }

    /// Between two directions, in degrees.
    private static func angle(_ a: CGVector, _ b: CGVector) -> Double {
        let lengths = hypot(a.dx, a.dy) * hypot(b.dx, b.dy)
        guard lengths > 0 else { return 180 }
        return Double(acos(max(-1, min(1, (a.dx * b.dx + a.dy * b.dy) / lengths)))) * 180 / .pi
    }
}

/// Where the photo and the elements stand, in the window. The row is above the photo, where a thumb that came
/// from below hides neither, and under a photo so far up that the row would reach into the bar. Its order is always the same.
struct HoldLayout: Equatable {
    static let side: CGFloat = 60, gap: CGFloat = 12, apart: CGFloat = 22
    /// The room an element takes as it grows under the finger.
    static let grown: CGFloat = 1.2

    var photo: CGRect
    var elements: [HoldTouch.Target]

    /// `ratio` is the photo's width by its height, `room` what the edges of the screen leave, and `bar` where the bar over the grid ends.
    init(tile: CGRect, ratio: CGFloat, room: CGRect, bar: CGFloat, choices: [HoldChoice]) {
        let side = Self.side, spare = side * (Self.grown - 1) / 2, row = side + Self.gap + spare
        // The photo whole, a little larger than it lay in its tile. Small tiles grow more: he has to see which it is.
        let ratio = ratio > 0 ? ratio : 1, filled = ratio > tile.width / max(tile.height, 1) ? CGSize(width: tile.height * ratio, height: tile.height) : CGSize(width: tile.width, height: tile.width / ratio)
        let grown = max(1.3, 150 / max(1, min(filled.width, filled.height)))
        let most = CGSize(width: room.width, height: room.height - row)
        let scale = min(grown, most.width / filled.width, most.height / filled.height)
        let size = CGSize(width: filled.width * scale, height: filled.height * scale)
        let x = max(room.minX, min(room.maxX - size.width, tile.midX - size.width / 2))
        let wished = tile.midY - size.height / 2, isBelow = wished - row < bar && size.height + row <= room.maxY - bar
        let y = isBelow ? max(bar, min(room.maxY - row - size.height, wished)) : max(room.minY + row, min(room.maxY - size.height, wished))
        let photo = CGRect(origin: CGPoint(x: x, y: y), size: size)
        self.photo = photo
        // No and Yes over the middle of the photo, so that left and right mean the same wherever it lies.
        var places: [CGFloat] = [-side - Self.gap / 2, Self.gap / 2, side + Self.gap / 2 + Self.apart]
        if !choices.contains(.delete) { places.removeLast() }
        let left = room.minX + spare - (photo.midX + places[0]), right = room.maxX - spare - (photo.midX + places.last! + side)
        let shift = left > 0 ? left : min(0, right)
        elements = zip(choices.filter { $0 != .delete } + choices.filter { $0 == .delete }, places).map { choice, place in
            HoldTouch.Target(choice: choice, frame: CGRect(x: photo.midX + place + shift, y: isBelow ? photo.maxY + Self.gap : photo.minY - Self.gap - side, width: side, height: side))
        }
    }
}

/// What the elements show. The menu changes it, and SwiftUI draws it.
@MainActor @Observable final class HoldFace {
    var layout: HoldLayout
    /// Which marks the photo has whole: that element is lit, and choosing it takes the mark away.
    var lit: Set<HoldChoice>
    var isShown = false
    var aimed: HoldChoice?
    /// The finger that opened it is gone, so taps count.
    var takesTaps = false
    @ObservationIgnored var chose: (HoldChoice) -> Void = { _ in }
    @ObservationIgnored var opens: () -> Void = {}
    @ObservationIgnored var closes: () -> Void = {}

    init(layout: HoldLayout, lit: Set<HoldChoice>) { (self.layout, self.lit) = (layout, lit) }
}

/// The elements, each a piece of glass of its own, over the darkened grid.
private struct HoldElements: View {
    let face: HoldFace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(.rect)
                .onTapGesture(coordinateSpace: .local) { point in if face.layout.photo.contains(point) { face.opens() } else { face.closes() } }
                .accessibilityHidden(true)
            // The photo itself, for VoiceOver.
            Color.clear
                .frame(width: face.layout.photo.width, height: face.layout.photo.height)
                .accessibilityElement()
                .accessibilityLabel("Open").accessibilityAddTraits(.isButton)
                .accessibilityAction { face.opens() }
                .accessibilityIdentifier("held photo")
                .position(x: face.layout.photo.midX, y: face.layout.photo.midY)
            GlassEffectContainer(spacing: 6) {
                ZStack(alignment: .topLeading) {
                    ForEach(face.layout.elements, id: \.choice) { element in
                        let isAimed = face.aimed == element.choice, isLit = face.lit.contains(element.choice)
                        Button { face.chose(element.choice) } label: { Image(systemName: element.choice.symbol) }
                            .buttonStyle(HoldElement(choice: element.choice, isLit: isLit, isAimed: isAimed))
                            .accessibilityLabel(element.choice.name)
                            .accessibilityAddTraits(isLit ? .isSelected : [])
                            .accessibilityIdentifier("hold \(element.choice.name)")
                            .scaleEffect(face.isShown || reduceMotion ? 1 : 0.4)
                            .opacity(face.isShown ? 1 : 0)
                            .position(x: element.frame.midX, y: element.frame.midY)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(face.takesTaps)
        .accessibilityAction(.escape) { face.closes() }
        // The grid is dark under them in either appearance.
        .environment(\.colorScheme, .dark)
        // The finger is measured in the window, where left is left in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// One of the family of the viewer's Yes and No: a hint of its colour, and deep once the photo has the mark or
/// the finger is on it.
private struct HoldElement: ButtonStyle {
    let choice: HoldChoice, isLit: Bool, isAimed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color { choice == .yes ? .yes : choice == .no ? .no : .white }
    private var fill: Color { choice == .yes ? .yesFill : .noFill }

    func makeBody(configuration: Configuration) -> some View {
        let isOn = isLit || isAimed, side = HoldLayout.side * (isAimed ? HoldLayout.grown : 1)
        configuration.label
            .font(.system(size: 23, weight: .semibold))
            .foregroundStyle(isOn ? .white : color)
            .frame(width: side, height: side)
            .contentShape(.circle)
            .glassEffect(.regular.tint(fill.opacity(isOn ? 1 : choice == .delete ? 0 : 0.3)).interactive(), in: .circle)
            .pointed(.circle)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.35), value: isAimed)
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
    private let face: HoldFace
    private let host: UIHostingController<HoldElements>
    private var touch: HoldTouch
    /// When the elements came up. Until then he can't mean one.
    private var shown: Double?
    private var age: Double { shown.map { CACurrentMediaTime() - $0 } ?? 0 }
    private var moves: [UIViewPropertyAnimator] = []
    private var request: ImageLoader.Request?
    private var port: UIView?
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
        (face, host) = Self.elements(layout, lit: lit)
        touch = HoldTouch(origin: finger ?? .zero, targets: layout.elements)

        curtain.frame = window.bounds
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curtain.accessibilityViewIsModal = true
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
        // While the finger that opened it is down, any other finger lands on the dark and ends it.
        host.view.isUserInteractionEnabled = false
        for view in [dim, hero] { curtain.addSubview(view) }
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
        // The glass comes a frame later. Putting it up can take many frames after the app has rested, and the
        // photo and the dark must not wait for it. It is laid out small, and grows from there in the frame after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self, !isOver else { return }
            host.view.frame = curtain.bounds
            curtain.addSubview(host.view)
            host.view.layoutIfNeeded()
            UIAccessibility.post(notification: .screenChanged, argument: host.view)
            DispatchQueue.main.async { [weak self] in
                guard let self, !isOver else { return }
                withAnimation(isCalm ? .easeOut(duration: 0.15) : .spring(duration: 0.2, bounce: 0.25)) { face.isShown = true }
                shown = CACurrentMediaTime()
                // A finger that went on its way during the first moment and rests since then would never be asked again.
                DispatchQueue.main.asyncAfter(deadline: .now() + HoldTouch.blind + 0.01) { [weak self] in
                    guard let self, !isOver, !face.takesTaps else { return }
                    touch.look(after: age)
                    show()
                }
            }
        }
        tick.prepare()

        face.chose = { [weak self] in self?.choose($0) }
        face.opens = { [weak self] in if let self, !isOver { self.grid?.openHeld() } }
        face.closes = { [weak self] in if let self, !isOver { self.grid?.closeHold() } }
        curtain.touched = { [weak self] in if let self, !isOver, !face.takesTaps { self.grid?.closeHold() } }
        curtain.escapes = { [weak self] in if let self, !isOver { self.grid?.closeHold() } }
        // The sharper picture, when it is there. Never from the network.
        request = ImageLoader.shared.load(photo.id, .preview) { [weak self] image in
            guard let self, !isOver, hero.image.map({ image.size.width * image.scale > $0.size.width * $0.scale }) ?? true else { return }
            hero.image = image
        }
        if finger == nil { takeTaps() }
    }

    var takesTaps: Bool { face.takesTaps }

    /// The finger that opened it is gone: from now on a tap chooses.
    private func takeTaps() {
        face.takesTaps = true
        host.view.isUserInteractionEnabled = true
        curtain.takesAll = false
    }

    // MARK: The finger that opened it

    func moved(to point: CGPoint) {
        guard !isOver, !face.takesTaps else { return }
        touch.move(to: point, after: age)
        show()
    }

    private func show() {
        guard touch.aimed != face.aimed else { return }
        face.aimed = touch.aimed
        tick.selectionChanged()
        tick.prepare()
    }

    /// The finger is gone. Says what that meant.
    func lifted() -> HoldTouch.Outcome {
        guard !isOver, !face.takesTaps else { return .stay }
        let outcome = touch.lifted
        if outcome == .stay { takeTaps() }
        return outcome
    }

    private func choose(_ choice: HoldChoice) {
        guard !isOver else { return }
        face.aimed = choice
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
            keepElements()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [curtain] in curtain.removeFromSuperview() }
        case .handOver:
            hero.removeFromSuperview()
            keepElements()
            curtain.isUserInteractionEnabled = false
            // The black of the viewer comes as this goes.
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { self.dim.alpha = 0 } completion: { _ in self.curtain.removeFromSuperview() }
        case .back:
            // The grid answers from the first frame.
            curtain.isUserInteractionEnabled = false
            withAnimation(.easeOut(duration: 0.15)) { face.isShown = false }
            UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) { self.dim.alpha = 0 }
            land()
        }
    }

    /// Into the tile, where that is by now. Without one in view, or with Reduce Motion, the picture fades.
    private func land() {
        guard !UIAccessibility.isReduceMotionEnabled, let grid, let target = grid.tileInView(stack.id) else {
            grid?.lift(stack.id, false)
            grid?.focus(stack.id)
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { self.hero.alpha = 0 } completion: { _ in self.remove() }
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
            self.port = port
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
        UIView.animate(withDuration: quickly ? 0.08 : 0.12, delay: 0, options: .curveEaseOut) { self.hero.alpha = 0 } completion: { _ in self.remove() }
    }

    private func remove() {
        curtain.removeFromSuperview()
        keepElements()
    }

    // MARK: The glass

    /// The elements are made once and kept for the next photo. Making them takes longer than a frame, and
    /// the first time many frames.
    private static var spare: (face: HoldFace, host: UIHostingController<HoldElements>)?
    private static var isWarm = false

    private static func elements(_ layout: HoldLayout, lit: Set<HoldChoice>) -> (HoldFace, UIHostingController<HoldElements>) {
        if let kept = spare {
            spare = nil
            (kept.face.layout, kept.face.lit, kept.face.aimed, kept.face.isShown, kept.face.takesTaps) = (layout, lit, nil, false, false)
            return kept
        }
        let face = HoldFace(layout: layout, lit: lit), host = UIHostingController(rootView: HoldElements(face: face))
        host.view.backgroundColor = .clear
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.safeAreaRegions = []
        return (face, host)
    }

    private func keepElements() {
        host.view.removeFromSuperview()
        if Self.spare == nil { Self.spare = (face, host) }
    }

    /// At a quiet moment before the first hold: the elements are made and drawn once, under everything else.
    static func warmUp(in window: UIWindow) {
        guard !isWarm else { return }
        isWarm = true
        let tile = CGRect(x: window.bounds.midX - 50, y: window.bounds.midY, width: 100, height: 100)
        let (face, host) = elements(HoldLayout(tile: tile, ratio: 1, room: window.bounds, bar: 0, choices: HoldChoice.allCases), lit: [])
        host.view.frame = window.bounds
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        window.insertSubview(host.view, at: 0)
        host.view.layoutIfNeeded()
        face.isShown = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            host.view.removeFromSuperview()
            host.view.accessibilityElementsHidden = false
            if spare == nil { spare = (face, host) }
        }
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
