import UIKit

/// Takes a photo from its tile to the viewer and back, as one picture: it grows out of the tile, and goes back into
/// the tile of the photo that is in view by then. The picture lies over everything in the window and takes no touch.
/// So it sets off in the frame after the tap, while the viewer is still being made under it, and the grid answers
/// from the first frame of a closing, because the viewer is gone by then and only the picture still flies.
@MainActor final class Flight {
    weak var grid: GridController?
    /// The pane of the open viewer, once it knows where its picture stands.
    private weak var pane: PaneView?
    /// Where the pane stood in a window of this size, to aim at before the next viewer is laid out.
    private static var rooms: [String: CGRect] = [:]

    private enum State { case resting, opening, arrived, pulled, settling }
    private var state = State.resting
    /// The picture on its way to the viewer, or out of its place there.
    private var hero: UIImageView?
    private var photo: String?
    /// The tile it came from, which shows nothing until it has arrived.
    private var tile: String?
    private var aim = CGRect.zero
    private var isCovered = false
    /// The black of the viewer. It comes in with the picture, from the frame of the tap, and lies under the viewer,
    /// which is made a moment later and fades its buttons in over it.
    private var night: UIView?
    private var setOff: TimeInterval = 0
    private var moves: [UIViewPropertyAnimator] = []
    /// While the picture is out of the viewer, a still copy of the black and the buttons stands in for them, so
    /// that they can go on fading once the viewer is gone.
    private var chrome: UIView?
    private weak var root: UIView?
    /// Of a video that has played: what it shows now, over its still picture.
    private var film: UIView?
    /// Where the picture stands in the viewer, and where the finger took hold of it.
    private var place = CGRect.zero
    private var grip = CGPoint.zero
    /// How fast the finger was as it let go, in points a second.
    private var speed = CGVector.zero
    /// Pictures on their way into a tile. Their viewer is gone.
    private var leaving: [Leaving] = []
    private weak var air: UIView?

    private final class Leaving {
        let hero: UIImageView, tile: String
        var moves: [UIViewPropertyAnimator] = []
        /// Cuts off what would lie over a bar, for a tile that stands partly under one.
        var port: UIView?
        init(hero: UIImageView, tile: String) { (self.hero, self.tile) = (hero, tile) }
    }

    /// How long the way to the viewer takes, the way back, and the black and the buttons to go.
    private static let opens = 0.2, closes = 0.34, fades = 0.2

    /// True from the tap until the viewer's own picture has taken over.
    var isOpening: Bool { state == .opening || state == .arrived }

    // MARK: To the viewer

    /// A tile was tapped. Its picture sets off at once, from the tile or from where the hold menu had lifted it to.
    func open(_ photo: Photo, from tile: String, at held: (frame: CGRect, image: UIImage?)? = nil) {
        comeToRest()
        guard !UIAccessibility.isReduceMotionEnabled, let grid, let window = grid.view.window, let from = held ?? grid.tileInView(tile) else { return }
        var start = from.frame
        // A picture that is still on its way into this tile turns round where it is.
        if let index = leaving.firstIndex(where: { $0.tile == tile }) {
            let piece = leaving.remove(at: index)
            if let now = piece.hero.layer.presentation()?.frame {
                let port = piece.port?.layer.presentation()?.frame.origin ?? .zero
                start = now.offsetBy(dx: port.x, dy: port.y)
            }
            Self.halt(piece.moves)
            piece.hero.removeFromSuperview()
            piece.port?.removeFromSuperview()
        }
        let hero = picture(from.image ?? ImageLoader.shared.ready(photo.id), at: start, in: window)
        grid.lift(tile, true)
        let night = UIView(frame: window.bounds)
        night.backgroundColor = .surround
        night.isUserInteractionEnabled = false
        night.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        night.alpha = 0
        // Over the grid, and under the viewer, which is put on top of what the window holds now.
        if let air { window.insertSubview(night, belowSubview: air) }
        UIView.animate(withDuration: Self.opens, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { night.alpha = 1 }
        self.night = night
        (self.hero, self.photo, self.tile, state, setOff, isCovered) = (hero, photo.id, tile, .opening, ProcessInfo.processInfo.systemUptime, false)
        // Before the first viewer in a window of this size: what an upright phone leaves between the buttons and the strip.
        let room = Self.rooms[key(window)] ?? window.bounds.inset(by: window.safeAreaInsets).inset(by: UIEdgeInsets(top: 56, left: 0, bottom: 112, right: 0))
        go(to: Self.fit(photo.aspectRatio, in: room), in: Self.opens)
        // It sets off now, and not after the viewer is made, which takes a frame or three.
        CATransaction.flush()
        #if DEBUG
        // To the eye it stands once it is within a hundredth of its size and its place.
        FlickClock.began("open") { [weak self, weak hero] in
            guard let self, let now = hero?.layer.presentation()?.frame else { return true }
            return abs(now.width - aim.width) < aim.width / 100 && abs(now.midY - aim.midY) < aim.height / 100 && abs(now.midX - aim.midX) < aim.width / 100
        }
        #endif
        // A viewer that never came, because its photo went meanwhile, leaves no picture hanging.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if let self, self.hero === hero, isOpening { rest() } }
    }

    private func go(to frame: CGRect, in time: TimeInterval) {
        guard let hero else { return }
        Self.halt(moves)
        aim = frame
        // Straight to its place, where it has to stand still at once to be judged.
        moves = fly(hero, to: frame, in: time, bounce: false) { [weak self] in self?.arrived() }
    }

    private func arrived() {
        guard state == .opening else { return }
        state = .arrived
        if let pane, pane.isReady { meet(pane) }
    }

    /// The black of the viewer has come in whole. Until then its own picture would let the grid show through.
    func covered() {
        isCovered = true
        dawn()
        if state == .arrived, let pane, pane.isReady { meet(pane) }
    }

    /// The picture has come to where the pane was expected. If the pane's own picture stands elsewhere after
    /// all, it goes on to there, and then that one takes over.
    private func meet(_ pane: PaneView) {
        let frame = pane.pictureFrame
        guard abs(frame.midX - aim.midX) + abs(frame.midY - aim.midY) + abs(frame.width - aim.width) + abs(frame.height - aim.height) > 1 else { return state == .arrived && isCovered ? show() : () }
        state = .opening
        go(to: frame, in: max(0.16, Self.opens - (ProcessInfo.processInfo.systemUptime - setOff)))
    }

    /// The pane has laid out its picture, in a viewer that is new or has another size now.
    func laidOut(_ pane: PaneView) {
        guard let window = pane.window else { return }
        self.pane = pane
        Self.rooms[key(window)] = pane.convert(pane.bounds, to: nil)
        switch state {
        case .opening, .arrived:
            shows(pane.image)
            meet(pane)
        case .pulled, .settling:
            // A turned phone: the picture belongs somewhere else now.
            rest()
        case .resting:
            // A pane that was made while a picture was on its way to it.
            pane.isLifted = false
        }
    }

    func left(_ pane: PaneView) { if self.pane === pane { self.pane = nil } }

    /// The pane shows another picture of the same photo, such as the sharper one that has just been read.
    func shows(_ image: UIImage?) {
        // At once, as the pane does it. Two pictures that fade across let the grid show through both.
        if let hero, let image, image !== hero.image { hero.image = image }
    }

    /// The viewer's own picture takes over, where the flying one has come to stand.
    private func show() {
        Self.halt(moves)
        dawn()
        pane?.isLifted = false
        hero?.removeFromSuperview()
        if let tile { grid?.lift(tile, false) }
        (hero, tile, moves, state) = (nil, nil, [], .resting)
        tidy()
        #if DEBUG
        FlickClock.ended("open")
        #endif
    }

    // MARK: Out of the viewer

    /// The picture leaves its place in the viewer, because a finger pulls it or the viewer closes.
    @discardableResult
    private func lift(at finger: CGPoint?) -> Bool {
        if state == .pulled { return true }
        if isOpening { comeToRest() }
        if state == .settling {
            Self.halt(moves)
            (state, grip) = (.pulled, finger ?? grip)
            return true
        }
        guard let pane, pane.isReady, let window = pane.window, let root = pane.root, let photo = pane.photo else { return false }
        // The grid under the black stands at the tile of this photo before any of it shows, and that tile is
        // empty: its photo is the one under the finger.
        tile = grid?.tile(holding: photo.id)
        if let tile {
            grid?.reveal(tile, animated: false)
            grid?.lift(tile, true)
        }
        place = pane.pictureFrame
        let hero = picture(pane.image, at: place, in: window)
        film = pane.filmNow()
        if let film {
            film.frame = hero.bounds
            hero.addSubview(film)
        }
        pane.isLifted = true
        let chrome = root.snapshotView(afterScreenUpdates: true) ?? UIView()
        chrome.frame = root.convert(root.bounds, to: nil)
        hero.superview?.insertSubview(chrome, belowSubview: hero)
        // The viewer itself is out of sight and still hears the fingers.
        root.layer.mask = CALayer()
        (self.hero, self.chrome, self.root, self.photo, state) = (hero, chrome, root, photo.id, .pulled)
        (grip, speed) = (finger ?? CGPoint(x: place.midX, y: place.midY), .zero)
        return true
    }

    /// A finger pulls the photo down. It stays under the finger and shrinks, and the black and the buttons fade with it.
    func pull(to finger: CGPoint) {
        guard lift(at: finger), let hero, let height = hero.window?.bounds.height else { return }
        let fall = max(0, finger.y - grip.y), scale = max(0.4, 1 - fall / height)
        hero.bounds.size = CGSize(width: place.width * scale, height: place.height * scale)
        film?.frame = hero.bounds
        hero.center = CGPoint(x: finger.x + (place.midX - grip.x) * scale, y: grip.y + fall + (place.midY - grip.y) * scale)
        chrome?.alpha = 1 - min(1, fall / (height * 0.36))
    }

    /// The pull did not close the viewer: the photo goes back to its place, with the speed the finger gave it.
    func settle(speed: CGVector = .zero) {
        guard state == .pulled, let hero else { return }
        guard !UIAccessibility.isReduceMotionEnabled else { return restore() }
        state = .settling
        UIView.animate(withDuration: Self.fades, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.chrome?.alpha = 1 }
        moves = fly(hero, to: place, speed: speed, in: Self.opens, film: film) { [weak self] in self?.restore() }
    }

    private func restore() {
        Self.halt(moves)
        root?.layer.mask = nil
        pane?.isLifted = false
        hero?.removeFromSuperview()
        chrome?.removeFromSuperview()
        if let tile { grid?.lift(tile, false) }
        (hero, chrome, root, tile, film, moves, state) = (nil, nil, nil, nil, nil, [], .resting)
        tidy()
    }

    /// The viewer closes. Its picture is taken out, if a pull has not done that, and keeps the finger's speed.
    func leave(speed: CGVector) {
        guard lift(at: nil) else { return }
        self.speed = speed
        #if DEBUG
        FlickClock.began("close")
        #endif
    }

    /// The viewer is gone and the grid has taken in what changed. The picture goes into the tile of its photo.
    /// Where the grid shows none, because a filter hides the photo or it was thrown out, it shrinks away.
    func land() {
        guard state == .pulled || state == .settling, let hero, let photo else { return rest() }
        Self.halt(moves)
        let chrome = chrome, isCalm = UIAccessibility.isReduceMotionEnabled
        // What the grid took in as the viewer closed may have given the photo another tile, or none.
        if let tile { grid?.lift(tile, false) }
        let film = film
        (self.hero, self.chrome, root, pane, tile, self.film, moves, state) = (nil, nil, nil, nil, nil, nil, [], .resting)
        UIView.animate(withDuration: Self.fades, delay: 0, options: .curveEaseOut) { chrome?.alpha = 0 } completion: { _ in
            chrome?.removeFromSuperview()
            self.tidy()
        }
        let tile = grid?.tile(holding: photo)
        guard !isCalm, let grid, let tile, let target = grid.tileInView(tile) else {
            if let tile { grid?.focus(tile) }
            UIView.animate(withDuration: Self.fades, delay: 0, options: .curveEaseOut) {
                hero.alpha = 0
                if !isCalm { hero.transform = CGAffineTransform(scaleX: 0.84, y: 0.84) }
            } completion: { _ in
                hero.removeFromSuperview()
                self.tidy()
                #if DEBUG
                FlickClock.ended("close", "faded")
                #endif
            }
            return
        }
        grid.lift(tile, true)
        let piece = Leaving(hero: hero, tile: tile), room = grid.tileRoom(in: nil)
        var frame = target.frame, narrows: (() -> Void)?
        // A whole photo may be higher than the room between the bars. What lands under a bar must not lie over it
        // on the way, so the room that the picture can be seen in shrinks to the grid's as it comes down.
        if !room.contains(frame.insetBy(dx: 0, dy: 1)), let air = hero.superview {
            let port = UIView(frame: air.bounds)
            port.clipsToBounds = true
            air.addSubview(port)
            port.addSubview(hero)
            piece.port = port
            frame = frame.offsetBy(dx: -room.minX, dy: -room.minY)
            narrows = { port.frame = room }
        }
        piece.moves = fly(hero, to: frame, speed: speed, in: Self.closes, film: film, along: narrows) { [weak self] in self?.landed(piece) }
        leaving.append(piece)
        // It sets off now, and not after whatever else this turn of the main thread still does.
        CATransaction.flush()
    }

    /// The tile shows its photo again, with its mark, and the picture over it fades.
    private func landed(_ piece: Leaving, quickly: Bool = false) {
        guard let index = leaving.firstIndex(where: { $0 === piece }) else { return }
        leaving.remove(at: index)
        Self.halt(piece.moves)
        grid?.lift(piece.tile, false)
        UIView.animate(withDuration: quickly ? 0.08 : 0.12, delay: 0, options: .curveEaseOut) { piece.hero.alpha = 0 } completion: { _ in
            piece.hero.removeFromSuperview()
            piece.port?.removeFromSuperview()
            self.tidy()
        }
        if !quickly { grid?.focus(piece.tile) }
        #if DEBUG
        FlickClock.ended("close")
        #endif
    }

    /// The grid scrolled or took in other photos, so a tile is no longer where a picture is heading.
    func gridMoved() { for piece in leaving { landed(piece, quickly: true) } }

    /// Everything stands where it was going, at once: the screen turned.
    func rest() {
        comeToRest()
        gridMoved()
    }

    /// The picture of the open viewer stands in its place there, at once: another photo came into it.
    func comeToRest() {
        switch state {
        case .opening, .arrived:
            if let pane, pane.isReady { show() } else {
                Self.halt(moves)
                dawn()
                pane?.isLifted = false
                hero?.removeFromSuperview()
                if let tile { grid?.lift(tile, false) }
                (hero, tile, moves, state) = (nil, nil, [], .resting)
                tidy()
            }
        case .pulled, .settling: restore()
        case .resting: break
        }
    }

    // MARK: The picture

    private func picture(_ image: UIImage?, at frame: CGRect, in window: UIWindow) -> UIImageView {
        let hero = UIImageView(image: image)
        hero.contentMode = .scaleAspectFill
        hero.clipsToBounds = true
        hero.layer.minificationFilter = .trilinear
        hero.frame = frame
        let air = air.flatMap { $0.window == nil ? nil : $0 } ?? {
            let air = UIView(frame: window.bounds)
            air.isUserInteractionEnabled = false
            air.accessibilityElementsHidden = true
            air.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Over a viewer that is shown after the picture set off.
            air.layer.zPosition = 100
            window.addSubview(air)
            self.air = air
            return air
        }()
        air.addSubview(hero)
        return hero
    }

    /// Stops them where they are. Nothing is told that they ended.
    private static func halt(_ moves: [UIViewPropertyAnimator]) { for move in moves where move.state == .active { move.stopAnimation(true) } }

    /// The viewer is black by itself now, or is not coming.
    private func dawn() {
        night?.removeFromSuperview()
        night = nil
    }

    /// He rests on a photo in the viewer. The grid under it goes there, so that its tiles are read by the time the
    /// photo comes back to them. While he goes through photos, nothing is done.
    func rested(on tile: String) { if state == .resting { grid?.keepUp(with: tile) } }

    private func tidy() {
        guard let air, air.subviews.isEmpty else { return }
        air.removeFromSuperview()
        // The system may keep it until the end of this turn, and a picture put into it then would not show.
        self.air = nil
    }

    private func key(_ window: UIWindow) -> String { "\(Int(window.bounds.width)) \(Int(window.bounds.height))" }

    /// A photo of this shape, whole and as large as the room allows, as the pane lays it out.
    private static func fit(_ ratio: Double, in room: CGRect) -> CGRect {
        let size = room.width / room.height > ratio ? CGSize(width: room.height * ratio, height: room.height) : CGSize(width: room.width, height: room.width / ratio)
        return CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// A spring to a frame. The place takes the finger's speed along, and the size does not.
    private func fly(_ view: UIView, to frame: CGRect, speed: CGVector = .zero, in time: TimeInterval, bounce: Bool = true, film: UIView? = nil, along: (() -> Void)? = nil, then done: @escaping () -> Void) -> [UIViewPropertyAnimator] {
        let to = CGPoint(x: frame.midX, y: frame.midY)
        // A spring counts speed in parts of its way a second.
        func part(_ speed: CGFloat, _ way: CGFloat) -> CGFloat { abs(way) < 1 ? 0 : max(-25, min(25, speed / way)) }
        let push = CGVector(dx: part(speed.dx, to.x - view.center.x), dy: part(speed.dy, to.y - view.center.y))
        let place = UIViewPropertyAnimator(duration: time, timingParameters: UISpringTimingParameters(dampingRatio: bounce ? 0.86 : 1, initialVelocity: push))
        place.addAnimations { view.center = to }
        place.addCompletion { if $0 == .end { done() } }
        let size = UIViewPropertyAnimator(duration: time, timingParameters: UISpringTimingParameters(dampingRatio: 1))
        size.addAnimations {
            along?()
            view.bounds.size = frame.size
            // What a video shows fills the picture as its still does, and loses its sides in a square tile.
            if let film, film.bounds.height > 0 {
                let ratio = film.bounds.width / film.bounds.height, wide = frame.width / frame.height < ratio
                let filled = wide ? CGSize(width: frame.height * ratio, height: frame.height) : CGSize(width: frame.width, height: frame.width / ratio)
                film.frame = CGRect(x: (frame.width - filled.width) / 2, y: (frame.height - filled.height) / 2, width: filled.width, height: filled.height)
            }
        }
        place.startAnimation()
        size.startAnimation()
        return [place, size]
    }
}
