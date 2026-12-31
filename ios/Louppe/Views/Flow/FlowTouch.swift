import CoreGraphics
import Foundation

/// One touch in the viewer. Sideways goes through the photos, up or down decides, and lifting gives
/// the verdict.
///
/// On the strip the wheel is in the hand at once. On the photo and the black around it a stroke is one photo, however
/// far and fast it goes, and a finger that carries on slowly past the first notch takes hold of the wheel until it lifts.
///
/// On the strip a push marks at any moment. On the photo and the black around it, it marks only after
/// this touch has gone through photos. Before that, a slide down closes the viewer and a slide up does
/// nothing. A touch that closes never marks, and one that has changed a photo never closes.
///
/// Up and down count from the place where the finger landed, at any moment of the touch and however
/// far it has slid since. A decision only begins while the finger goes mainly up or down, because a
/// thumb that slides draws an arc and drifts.
struct FlowTouch: Equatable, Sendable {
    /// A finger that has moved less than this has not said anything yet.
    static let slop: CGFloat = 10
    /// Finger travel per photo: for one stroke across the photo, and with the wheel in the hand. That one is the way
    /// from tick to tick, so the ticks stay under the finger.
    static let step: CGFloat = 30
    static let pitch: CGFloat = 17
    /// How far above its landing the finger gives a Yes, and where coming back takes it away.
    static let reachUp: CGFloat = 64
    static let releaseUp: CGFloat = 40
    /// The same below it. Down is nearer, because a thumb that works low has little room under it.
    static let reachDown: CGFloat = 48
    static let releaseDown: CGFloat = 28
    /// The least a push may ever be, however little room there is. It needs six points more than that,
    /// because a finger at the very edge of the screen is not felt well.
    static let leastReach: CGFloat = 22
    /// Vertical travel at which a stroke counts as one that decides. No push is shorter, also where a
    /// thumb that drifted while it slid is past the reach already.
    static let turn: CGFloat = 24
    /// A photo that came this short a time before a push began has not been seen: the thumb only swung
    /// aside as it set off, and the push is about the photo before.
    static let glance: TimeInterval = 0.18
    /// How far a touch at a slant goes before the longer way counts as the one he means.
    static let doubt: CGFloat = 26
    /// A thumb held this near an end of the strip lets the photos run on by themselves.
    static let edge: CGFloat = 30
    /// Across the photo, a finger faster than `quick` points a second is thrown, and slower than `slow` it is carried.
    /// No throw lasts longer than `long` after its photo came. Carried on for `grip` points, the finger has the wheel.
    static let quick: CGFloat = 400
    static let slow: CGFloat = 250
    static let long: TimeInterval = 0.3
    static let grip: CGFloat = 35
    /// How far the wheel leans after a finger that goes on past the photo of its stroke, in photos at most.
    static let lean = 0.35
    /// On the strip, a slide is a flick for its first moments. Until it has gone `far` photos it is one photo,
    /// and from there on the wheel may run on.
    static let brief: TimeInterval = 0.25
    static let far = 4
    /// A thumb that has kept to its place on the strip for this long rests, and the wheel clicks into place
    /// under it. The first photo then comes a little later than the next ones, so a push may stray as it sets off.
    static let resting: (way: CGFloat, time: TimeInterval) = (2, 0.2)
    /// A finger that stopped the wheel marks nothing for this long: he only caught it.
    static let catching: TimeInterval = 0.3
    /// How often `runOn` is asked while a finger is down.
    static let tick = Duration.milliseconds(75)

    private struct Step: Equatable, Sendable { var time: TimeInterval, from: Int }
    private struct Stay: Equatable, Sendable { var place: CGFloat, since: TimeInterval = 0, ticks = 0 }

    enum Place: Equatable, Sendable { case strip, photo }
    enum Phase: Equatable, Sendable { case resting, stepping, deciding, closing }

    let place: Place
    var step: CGFloat { isHeld ? Self.pitch : Self.step }
    /// The travel that gives a Yes or a No, and where coming back takes it away, for the room that this
    /// touch has above and below it.
    let reachUp: CGFloat
    let releaseUp: CGFloat
    let reachDown: CGFloat
    let releaseDown: CGFloat
    private var turnUp: CGFloat { min(Self.turn, reachUp) }
    private var turnDown: CGFloat { min(Self.turn, reachDown) }

    private(set) var phase = Phase.resting
    /// What lifting now would mark.
    private(set) var verdict: Decision?
    /// Where the stroke points while it decides, before and after it has gone far enough.
    private(set) var leaning: Decision?
    /// Photos gone through in this touch, forwards counted up.
    private(set) var offset = 0
    /// Another photo came in this touch and stayed long enough to be seen, also if he then went back.
    private(set) var hasScrolled = false
    /// The wheel is in the hand and turns with it: on the strip always, on the photo once it was carried there.
    private(set) var isHeld: Bool

    private let start: CGPoint
    private var point: CGPoint
    /// Where the finger would be with `offset` at zero.
    private var origin: CGFloat
    /// The last place the finger was moving along the row.
    private var anchor: CGPoint
    /// The steps of the last moments, with the photo each one left.
    private var recent: [Step] = []
    /// When the finger set off, and whether that was a moment ago.
    private var setOff: TimeInterval = 0
    private var isBrief = true
    /// Where in the row the thumb last came to, when, and for how many ticks it has been there.
    private var stay: Stay
    private var isAtRest = true
    /// When the finger landed on a wheel that was running on, until it may mark.
    private var caughtAt: TimeInterval?
    /// The push went far enough to mark, at some moment of this touch.
    private var wasArmed = false
    private var strokeStart = CGPoint.zero
    private var lockPoint = CGPoint.zero
    /// The height a curling swipe has come to, and since when, until it rests.
    private var curl: Stay?
    /// The highest and the lowest place of the stroke that decides.
    private var highest: CGFloat = 0
    private var lowest: CGFloat = 0
    /// Thrown: fast until it has been seen to go slowly.
    private var isQuick = true
    /// The way of the stroke that brought a photo, in photos. Nothing before it has.
    private var heading = 0
    /// Where and when that photo came. The place moves on with a finger that is thrown.
    private var mark: CGFloat = 0
    private var came: TimeInterval = 0
    /// Where the finger would have that photo in the middle of the wheel.
    private var middle: CGFloat = 0
    private var now: TimeInterval = 0
    /// The end of the strip the thumb stays at, as the way the photos go there.
    private var runs = 0
    /// How long the thumb has stayed at an end of the strip, in ticks.
    private var ticks = 0
    /// The way in which the list ended under a thumb that let the photos run on.
    private var ended = 0

    /// `above` and `below` are what lies over and under the finger, up to the edges of the screen.
    init(at start: CGPoint, on place: Place, above: CGFloat = .infinity, below: CGFloat = .infinity, caughtAt: TimeInterval? = nil) {
        (self.start, self.place, self.caughtAt, isHeld) = (start, place, caughtAt, place == .strip)
        (point, origin, anchor, stay) = (start, start.x, start, Stay(place: start.x))
        // A finger cannot leave the screen, so where it ends soon three quarters of the room are enough.
        func reach(_ usual: CGFloat, _ room: CGFloat) -> CGFloat { min(usual, max(Self.leastReach, (room * 0.75).rounded())) }
        reachUp = reach(Self.reachUp, above)
        releaseUp = (reachUp * Self.releaseUp / Self.reachUp).rounded()
        reachDown = reach(Self.reachDown, below)
        releaseDown = (reachDown * Self.releaseDown / Self.reachDown).rounded()
    }

    /// A touch that never left its place is a tap.
    var isResting: Bool { phase == .resting }
    var isDeciding: Bool { phase == .deciding }
    var isClosing: Bool { phase == .closing }
    /// How far a touch that closes the viewer has taken the photo down.
    var fall: CGFloat { isClosing ? max(0, point.y - lockPoint.y) : 0 }
    /// Whether lifting closes the viewer: far enough down, or a short quick pull. `speed` is downwards.
    func closes(speed: CGFloat) -> Bool { fall > 74 || (fall > 16 && speed > 600) }
    /// Whether a push means a mark here, once the finger has not only caught the wheel.
    private var isForMarks: Bool { place == .strip || hasScrolled }
    private var canMark: Bool { caughtAt == nil && isForMarks }
    /// Whether the wheel runs on when a finger lifts at this speed. A stroke across the photo never makes it.
    func coasts(speed: CGFloat) -> Bool { isHeld && abs(offset) >= Self.far && abs(speed) > Self.quick }
    /// Where the finger would have the photo in view in the middle of the wheel.
    private var centre: CGFloat { origin - CGFloat(offset) * step }
    /// How far the finger is on the way to the next photo, forwards counted up. The wheel turns with it. Past the one
    /// photo of its stroke it only leans that way.
    var along: Double {
        guard phase == .stepping else { return 0 }
        let way = Double((centre - point.x) / step), over = Double(abs(middle - centre) / step)
        return heading == 0 ? way : way + Double(heading) * Self.lean * over / (over + Self.lean)
    }
    /// How far a push has come: 1 gives a Yes, -1 a No.
    var push: CGFloat {
        let height = start.y - point.y
        return leaning == nil ? 0 : max(-1, min(1, height / (height > 0 ? reachUp : reachDown)))
    }

    /// Returns how many photos to go on now, or back when negative. `speed` is how fast the finger
    /// moves to the right, in points a second, or nothing when that is not known.
    mutating func move(to point: CGPoint, speed: CGFloat?, at time: TimeInterval) -> Int {
        if let caught = caughtAt, time - caught > Self.catching { caughtAt = nil }
        look(at: time)
        (self.point, now) = (point, time)
        if phase == .resting { setOff = time }
        if time - stay.since > Self.resting.time { click() }
        if abs(point.x - stay.place) > Self.resting.way { stay = Stay(place: point.x, since: time) }
        isBrief = time - setOff < Self.brief
        let before = offset
        switch phase {
        case .resting: rest(speed)
        case .stepping: browse(speed)
        case .deciding: decide(speed)
        case .closing: break
        }
        if phase == .stepping, offset != before { recent.append(Step(time: time, from: before)) }
        return offset - before
    }

    /// Photos that have stayed for a while count as seen.
    private mutating func look(at time: TimeInterval) {
        let fresh = recent.filter { time - $0.time <= Self.glance }
        if fresh.count < recent.count { hasScrolled = true }
        recent = fresh
    }

    /// The list ended before all the steps were taken. The finger now stands at the last photo.
    mutating func blocked(_ lost: Int) {
        offset -= lost
        stand()
        settle()
        // A step that was never taken has shown nothing, and is not one to go back when the stroke turns
        // out to decide. The ones before it stay.
        if recent.last?.from == offset { recent.removeLast() }
        ended = lost > 0 ? 1 : -1
    }

    /// Called every `tick` while the finger is down on a strip or a photo of this width. A thumb that slid to
    /// an end and stays there waits a moment, then goes on slowly, then faster. Returns the step it took.
    mutating func runOn(width: CGFloat, at time: TimeInterval) -> Int {
        stay.ticks += 1
        if stay.ticks == 3 { click() }
        let side = point.x > width - Self.edge ? 1 : point.x < Self.edge ? -1 : 0
        guard isHeld, phase == .stepping, side != 0, abs(point.x - start.x) > Self.edge else {
            (ticks, ended, runs) = (0, 0, 0)
            return 0
        }
        let way = -side
        if way != runs { (ticks, runs) = (0, way) }
        // At the end of the list it rests, until the thumb leaves this end of the strip.
        guard way != ended else { return 0 }
        ticks += 1
        // Slowly at first, so that one more photo stays one more photo.
        guard ticks >= 5, ticks > 21 ? (ticks - 21) % 2 == 0 : (ticks - 5) % 4 == 0 else { return 0 }
        look(at: time)
        recent.append(Step(time: time, from: offset))
        offset += way
        origin += CGFloat(way) * step
        return way
    }

    private mutating func rest(_ speed: CGFloat?) {
        let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
        guard max(dx, dy) > Self.slop else { return }
        // At a slant it may still become either. A swipe may set off downwards too, and closing is not
        // taken back, so that waits until the way is clear.
        let isPush = dy >= 1.2 * dx && (place == .strip || point.y < start.y)
        guard dx >= 1.2 * dy || isPush || max(dx, dy) > Self.doubt else { return }
        if dx >= dy {
            phase = .stepping
            browse(speed)
        } else {
            lock(from: start, speed)
        }
    }

    // MARK: Sideways

    private mutating func browse(_ speed: CGFloat?) {
        let dx = abs(point.x - anchor.x), dy = abs(point.y - anchor.y)
        // While the finger leaves the row, the photo waits for what comes of it.
        if dy < 8 || dx >= 1.2 * dy { follow(speed) }
        if dx > 12, dx >= dy {
            // Still along the row, which a thumb draws as an arc.
            anchor = point
        } else if dy >= (point.y > anchor.y ? turnDown : turnUp), dy > 1.2 * dx {
            // The photo he was looking at before the stroke, not the one a leaning stroke slid on to. A swipe across
            // the photo that curls at its end keeps its photo.
            if !isForMarks, !recent.isEmpty, abs(point.x - start.x) > 1.5 * abs(point.y - start.y) {
                curl = Stay(place: point.y, since: now)
            } else if let first = recent.first {
                offset = first.from
                recent = []
                settle()
            }
            lock(from: anchor, speed)
        }
    }

    /// The thumb rests, and the photo in view comes to its middle. What it does next is a stroke of its own.
    private mutating func click() {
        guard phase == .stepping else { return }
        isAtRest = true
        stand()
        settle()
    }

    /// The photo in view stands in the middle for a finger that is here.
    private mutating func stand() { origin = point.x + CGFloat(offset) * step }

    /// The photos follow the finger: moving left goes on. A photo gives way only when the finger is a
    /// quarter step past its border, so none flickers.
    private mutating func follow(_ speed: CGFloat?) {
        let before = offset, place = (origin - point.x) / step + 0.5
        let past = isHeld && isAtRest ? 0.4 : 0.25
        if place >= CGFloat(offset) + 1 + past { offset = Int((place - 0.25).rounded(.down)) }
        if place < CGFloat(offset) - past { offset = Int((place + 0.25).rounded(.down)) }
        if offset != before { isAtRest = false }
        if !isHeld { pace(speed, from: before) } else if isBrief, abs(before) < 2, abs(offset) < Self.far { offset = offset.signum() }
    }

    /// The next stroke sets out from the photo in view.
    private mutating func settle() { heading = 0 }

    /// Before the wheel is held, a stroke is one photo: the first, or the one back after turning round.
    private mutating func pace(_ speed: CGFloat?, from before: Int) {
        // A speed that is not known changes nothing: a stroke stays thrown until it is seen to go slowly.
        if let speed { if abs(speed) > Self.quick { isQuick = true } else if abs(speed) < Self.slow { isQuick = false } }
        let way = (offset - before).signum()
        offset = way == heading ? before : before + way
        if offset != before { (heading, mark, middle, came) = (way, point.x, centre, now) }
        guard heading != 0 else { return }
        // The photo goes along with the finger, so turning round is as near as setting off was.
        if CGFloat(heading) * (centre - point.x) > 0 { stand() }
        if isQuick, now - came < Self.long { mark = point.x }
        guard CGFloat(heading) * (mark - point.x) >= Self.grip else { return }
        // Carried on past the first notch: it gives, and from here the wheel turns with the hand.
        isHeld = true
        offset += heading
        stand()
        settle()
    }

    // MARK: Up or down

    private mutating func lock(from point: CGPoint, _ speed: CGFloat?) {
        strokeStart = point
        (highest, lowest) = (point.y, point.y)
        lockPoint = self.point
        // Straight down on the photo, before another one came: he is leaving.
        phase = isForMarks || offset != 0 || self.point.y < point.y ? .deciding : .closing
        if isDeciding { decide(speed) }
    }

    private mutating func decide(_ speed: CGFloat?) {
        // The height over the landing decides. The way of this stroke only has to be long enough, and
        // to lead there: a thumb that drifted down and comes back up is not on its way to a No.
        let height = start.y - point.y
        if let last = curl {
            // The curl is no push. One can begin once the finger has rested.
            (highest, lowest) = (point.y, point.y)
            if now - last.since > Self.resting.time { curl = nil } else if abs(point.y - last.place) > Self.resting.way { curl = Stay(place: point.y, since: now) }
        }
        (highest, lowest) = (min(highest, point.y), max(lowest, point.y))
        let risen = lowest - point.y, fallen = point.y - highest
        switch verdict {
        case nil where canMark && height >= reachUp && risen >= turnUp: (verdict, wasArmed) = (.yes, true)
        case nil where canMark && -height >= reachDown && fallen >= turnDown: (verdict, wasArmed) = (.no, true)
        case .yes where height < releaseUp, .no where -height < releaseDown:
            verdict = nil
            lockPoint = point
        default: break
        }
        leaning = verdict ?? (!canMark ? nil : height >= 8 && risen >= 8 ? .yes : height <= -8 && fallen >= 8 ? .no : nil)
        guard verdict == nil else { return }
        // At the height of the landing nothing is decided, and a slide may begin there.
        if abs(height) < 8, abs(point.y - lockPoint.y) > 8 { lockPoint = point }
        let aside = abs(point.x - lockPoint.x), across = abs(point.x - strokeStart.x)
        let isBack = aside > Self.turn && aside > 1.5 * abs(point.y - lockPoint.y)
        // All in all it went along the row, though it began at a slant: then it goes through the photos
        // as if it had not. A push that has shown its sign in full never turns into that.
        let isSlide = !wasArmed && across > Self.turn && across > abs(point.y - strokeStart.y)
        guard isBack || isSlide else { return }
        // Along the row again, from the place where it turned aside: he is browsing.
        if !isSlide {
            origin = lockPoint.x + CGFloat(offset) * step
            settle()
        }
        anchor = point
        leaning = nil
        phase = .stepping
        follow(speed)
    }
}

/// The speed of one finger along one line, in points a second, from its places and their times.
/// Moves that follow each other closely give the speed. A move after a pause says nothing, because
/// the finger may have rested and then set off. Two such moves in a row are a finger that goes on
/// with few reports, and their speed counts. Two reports almost at once say nothing either, and
/// the next one counts from the first of them.
struct PaceMeter {
    static let close: TimeInterval = 0.05
    static let least: TimeInterval = 0.004
    private var last: (place: CGFloat, time: TimeInterval)
    private var wasApart = false
    private(set) var speed: CGFloat?

    init(_ place: CGFloat, time: TimeInterval) { last = (place, time) }

    mutating func move(to place: CGFloat, at time: TimeInterval) {
        let since = time - last.time
        guard since >= Self.least else { return }
        let now = (place - last.place) / since
        if since < Self.close {
            speed = speed.map { ($0 + now) / 2 } ?? now
            wasApart = false
        } else {
            speed = wasApart ? now : nil
            wasApart = true
        }
        last = (place, time)
    }
}
