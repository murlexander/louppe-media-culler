import QuartzCore

/// How the wheel under the photo turns: with the thumb, on by itself after a long flick, and into place.
/// It never marks. A finger that lands anywhere stops it at the photo in view.
@MainActor @Observable final class Spin {
    /// A flick that has gone through fewer photos than this is one of those that go photo by photo.
    static let shortest = 3
    /// How long a flick runs on, in seconds of its own speed, and how many photos it goes at most.
    static let coasting = 0.38
    static let farthest = 25.0

    /// The place in the middle of the wheel, with fractions while it turns.
    private(set) var at: Double
    /// How far a push has come: 1 gives a Yes, -1 a No.
    var push: CGFloat = 0
    /// Another photo comes to the middle while the wheel runs on.
    @ObservationIgnored var passed: (Int) -> Void = { _ in }
    /// The wheel ran on and came to the first or the last photo with speed left: -1 or 1.
    @ObservationIgnored var bumped: (Int) -> Void = { _ in }
    @ObservationIgnored private(set) var isCoasting = false
    @ObservationIgnored private(set) var isHeld = false
    @ObservationIgnored private var target: Double
    @ObservationIgnored private var bump = 0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0

    init(at place: Int) { (at, target) = (Double(place), Double(place)) }

    /// The thumb has the wheel.
    func hold(at place: Double) {
        (isHeld, isCoasting) = (true, false)
        head(for: place)
    }

    /// Turns to a photo that is in view already.
    func go(to place: Int) {
        (isHeld, isCoasting) = (false, false)
        let place = Double(place)
        // From far away only the end of the way is shown.
        if abs(place - at) > 12 { at = place + (at < place ? -12 : 12) }
        head(for: place)
    }

    /// Let go at this many photos a second. It runs on, more and more slowly, and stops at a photo.
    func fling(_ speed: Double, count: Int) {
        let way = max(-Self.farthest, min(Self.farthest, speed * Self.coasting)), aim = (at + way).rounded()
        let place = max(0, min(Double(count - 1), aim))
        (isHeld, isCoasting, bump) = (false, true, aim > place ? 1 : aim < place ? -1 : 0)
        head(for: place)
    }

    private func head(for place: Double) {
        target = place
        guard target != at, link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(turn))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        (self.link, last) = (link, CACurrentMediaTime())
    }

    @objc private func turn(_ link: CADisplayLink) {
        let time = min(0.05, max(0, link.targetTimestamp - last)), left = target - at
        last = link.targetTimestamp
        // Close behind the thumb, and into place quickly. Running on, it keeps a last walking pace.
        let rate = isHeld ? 60 : isCoasting ? min(14, max(1 / Self.coasting, 6.5 / max(abs(left), 0.01))) : 14
        let isThere = abs(left) < 0.003
        at = isThere ? target : at + left * (1 - exp(-time * rate))
        if isThere { link.invalidate(); self.link = nil }
        guard isCoasting else { return }
        passed(Int(at.rounded()))
        guard isThere, isCoasting else { return }
        isCoasting = false
        if bump != 0 { bumped(bump) }
    }
}
