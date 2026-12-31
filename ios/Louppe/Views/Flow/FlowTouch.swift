import CoreGraphics
import Foundation

/// One touch in the viewer. Sideways goes through the photos, up or down decides, and lifting gives
/// the verdict.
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
    /// Finger travel per photo. On the strip that is the way from tick to tick, so the wheel stays under the thumb.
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
    /// Across the photo, a finger faster than `quick` points a second swipes: one photo, however
    /// far it goes. Slower than `slow` it goes through the photos, one every `step`.
    static let quick: CGFloat = 400
    static let slow: CGFloat = 250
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
    private struct Seen: Equatable, Sendable { var recent: [Step], hasScrolled: Bool }

    enum Place: Equatable, Sendable { case strip, photo }
    enum Phase: Equatable, Sendable { case resting, stepping, deciding, closing }

    let place: Place
    var step: CGFloat { place == .strip ? Self.pitch : Self.step }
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

    private let start: CGPoint
    private var point: CGPoint
    /// How far to the right the last move went.
    private var gone: CGFloat = 0
    /// Where the finger would be with `offset` at zero.
    private var origin: CGFloat
    /// The last place the finger was moving along the row.
    private var anchor: CGPoint
    /// The steps of the last moments, with the photo each one left.
    private var recent: [Step] = []
    /// What had been seen before `runOn` took a step, in case the list has no photo for it.
    private var beforeRun: Seen?
    /// When the finger set off, and whether that was a moment ago.
    private var setOff: TimeInterval = 0
    private var isBrief = true
    /// Where on the strip the thumb last came to, when, and for how many ticks it has been there.
    private var stay: Stay
    private var isAtRest = true
    /// When the finger landed on a wheel that was running on, until it may mark.
    private var caughtAt: TimeInterval?
    /// The push went far enough to mark, at some moment of this touch.
    private var wasArmed = false
    private var strokeStart = CGPoint.zero
    private var lockPoint = CGPoint.zero
    /// The highest and the lowest place of the stroke that decides.
    private var highest: CGFloat = 0
    private var lowest: CGFloat = 0
    /// A swipe: fast until it has been seen to go slowly.
    private var isQuick = true
    /// The way a swipe goes, in photos, and where it set out from.
    private var heading = 0
    private var settled = 0
    /// The swipe went further than its one photo, and the photos stopped following the finger.
    private var isCapped = false
    /// The end of the strip the thumb stays at, as the way the photos go there.
    private var runs = 0
    /// How long the thumb has stayed at an end of the strip, in ticks.
    private var ticks = 0
    /// The way in which the list ended under a thumb that let the photos run on.
    private var ended = 0

    /// `above` and `below` are what lies over and under the finger, up to the edges of the screen.
    init(at start: CGPoint, on place: Place, above: CGFloat = .infinity, below: CGFloat = .infinity, caughtAt: TimeInterval? = nil) {
        (self.start, self.place, self.caughtAt) = (start, place, caughtAt)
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
    private var canMark: Bool { caughtAt == nil && (place == .strip || hasScrolled) }
    /// How far the finger is on the way to the next photo, forwards counted up. The wheel turns with it.
    var along: Double { phase == .stepping ? Double((origin - point.x) / step) - Double(offset) : 0 }
    /// How far a push has come: 1 gives a Yes, -1 a No.
    var push: CGFloat {
        let height = start.y - point.y
        return leaning == nil ? 0 : max(-1, min(1, height / (height > 0 ? reachUp : reachDown)))
    }

    /// Returns how many photos to go on now, or back when negative. `speed` is how fast the finger
    /// moves to the right, in points a second, or nothing when that is not known.
    mutating func move(to point: CGPoint, speed: CGFloat?, at time: TimeInterval) -> Int {
        if let caught = caughtAt, time - caught > Self.catching { caughtAt = nil }
        let fresh = recent.filter { time - $0.time <= Self.glance }
        if fresh.count < recent.count { hasScrolled = true }
        (recent, beforeRun) = (fresh, nil)
        gone = point.x - self.point.x
        self.point = point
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

    /// The list ended before all the steps were taken. The finger now stands at the last photo.
    mutating func blocked(_ lost: Int) {
        offset -= lost
        origin = point.x + CGFloat(offset) * step
        settle()
        // A step that was never taken has shown nothing, and is not one to go back when the stroke turns
        // out to decide. The ones before it stay.
        if let seen = beforeRun {
            (recent, hasScrolled, beforeRun) = (seen.recent, seen.hasScrolled, nil)
        } else if recent.last?.from == offset {
            recent.removeLast()
        }
        ended = lost > 0 ? 1 : -1
    }

    /// Called every `tick` while the finger is down on a strip or a photo of this width. A thumb that slid to
    /// an end and stays there waits a moment, then goes on slowly, then faster. Returns the step it took.
    mutating func runOn(width: CGFloat) -> Int {
        stay.ticks += 1
        if stay.ticks == 3 { click() }
        let side = point.x > width - Self.edge ? 1 : point.x < Self.edge ? -1 : 0
        guard phase == .stepping, side != 0, abs(point.x - start.x) > Self.edge else {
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
        offset += way
        origin += CGFloat(way) * step
        settle()
        // He watched this photo come, so a push from here is about the one in view.
        beforeRun = Seen(recent: recent, hasScrolled: hasScrolled)
        (recent, hasScrolled) = ([], true)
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
            // The photo he was looking at before the stroke, not the one a leaning stroke slid on to.
            if let first = recent.first { offset = first.from }
            lock(from: anchor, speed)
        }
    }

    /// The thumb rests on the strip, and the photo in view comes to its middle.
    private mutating func click() {
        guard place == .strip, phase == .stepping else { return }
        (origin, isAtRest) = (point.x + CGFloat(offset) * step, true)
    }

    /// The photos follow the finger: moving left goes on. A photo gives way only when the finger is a
    /// quarter step past its border, so none flickers.
    private mutating func follow(_ speed: CGFloat?) {
        let before = offset, place = (origin - point.x) / step + 0.5
        let past = self.place == .strip && isAtRest ? 0.4 : 0.25
        if place >= CGFloat(offset) + 1 + past { offset = Int((place - 0.25).rounded(.down)) }
        if place < CGFloat(offset) - past { offset = Int((place + 0.25).rounded(.down)) }
        if offset != before { isAtRest = false }
        if self.place == .photo { pace(speed, from: before) } else if isBrief, abs(before) < 2, abs(offset) < Self.far { offset = offset.signum() }
    }

    /// The next swipe sets out from the photo in view.
    private mutating func settle() { (settled, heading, isCapped) = (offset, 0, false) }

    /// A quick stroke is one photo from where it set out, and turning round sets out again.
    private mutating func pace(_ speed: CGFloat?, from before: Int) {
        // A speed that is not known changes nothing: a swipe stays one until it is seen to go slowly.
        if let speed { if abs(speed) > Self.quick { isQuick = true } else if abs(speed) < Self.slow { isQuick = false } }
        guard isQuick else {
            // He slowed down. From here the photos follow the finger again, one every step, and
            // what the swipe had gone before counts for no more than its one photo.
            if heading != 0 {
                let limit = settled + heading
                if heading > 0 ? offset > limit : offset < limit { (offset, isCapped) = (limit, true) }
                if isCapped || offset != settled { origin = point.x + CGFloat(offset) * step }
            }
            return settle()
        }
        // The way it goes: by the speed, which a single move that strays does not turn, or by the move itself.
        let lean = speed ?? gone
        let way = lean == 0 ? heading : lean > 0 ? -1 : 1
        if way != heading { (heading, settled) = (way, before) }
        let limit = settled + way
        guard way > 0 ? offset > limit : offset < limit else { return }
        offset = limit
        origin = point.x + CGFloat(offset) * step
        isCapped = true
    }

    // MARK: Up or down

    private mutating func lock(from point: CGPoint, _ speed: CGFloat?) {
        strokeStart = point
        (highest, lowest) = (point.y, point.y)
        lockPoint = self.point
        recent = []
        settle()
        // Straight down on the photo, before another one came: he is leaving.
        phase = place == .strip || canMark || self.point.y < point.y ? .deciding : .closing
        if isDeciding { decide(speed) }
    }

    private mutating func decide(_ speed: CGFloat?) {
        // The height over the landing decides. The way of this stroke only has to be long enough, and
        // to lead there: a thumb that drifted down and comes back up is not on its way to a No.
        let height = start.y - point.y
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
        if !isSlide { origin = lockPoint.x + CGFloat(offset) * step }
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
