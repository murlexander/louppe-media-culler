import CoreGraphics
import Foundation

/// One touch in the viewer. On the strip sideways goes through the photos, up or down decides, and
/// lifting gives the verdict. It speaks the language of the hold in the grid. On the photo it does
/// the same with Dial. With Buttons it only goes through the photos there and never decides.
///
/// It is fed every position of the finger and keeps a stroke that browses apart from one that decides.
struct FlowTouch: Equatable, Sendable {
    /// A finger that has moved less than this has not said anything yet.
    static let slop: CGFloat = 10
    /// Finger travel per photo.
    static let step: CGFloat = 30
    /// Travel up that gives a Yes, and the travel at which coming back takes it away.
    static let reachUp: CGFloat = 64
    static let releaseUp: CGFloat = 40
    /// Down is nearer, because a thumb that works low has little room under it.
    static let reachDown: CGFloat = 48
    static let releaseDown: CGFloat = 28
    /// The least a push down may ever be, however little room there is.
    static let leastDown: CGFloat = 26
    /// Vertical travel at which a stroke counts as one that decides.
    static let turn: CGFloat = 24
    /// A photo that came this short a time before a push began has not been seen: the thumb only swung
    /// aside as it set off, and the push is about the photo before.
    static let glance: TimeInterval = 0.18
    /// A swipe on the photo is longer than a push on the strip, and takes longer to show its way.
    static let glanceOnPhoto: TimeInterval = 0.3
    /// How far a touch at a slant goes before the longer way counts as the one he means.
    static let doubt: CGFloat = 26
    /// A thumb held this near an end of the strip lets the photos run on by themselves.
    static let edge: CGFloat = 30
    /// A swipe on the photo that went further aside than this only goes through the photos. Its end
    /// may bend up or down, and that marks nothing.
    static let aside: CGFloat = 40
    /// Across the photo, a finger faster than `quick` points a second swipes: one photo, however
    /// far it goes. Slower than `slow` it goes through the photos, one every `step`.
    static let quick: CGFloat = 400
    static let slow: CGFloat = 250
    /// How often `runOn` is asked while a finger is down on the strip.
    static let tick = Duration.milliseconds(75)

    private struct Step: Equatable, Sendable { var time: TimeInterval, from: Int }

    enum Phase: Equatable, Sendable { case resting, stepping, deciding }

    /// 1 where a finger moving right goes on. -1 where the photos follow the finger, as on the
    /// strip and on the photo: moving left goes on.
    let direction: Int
    /// On the photo a quick stroke counts as one photo.
    let isOnPhoto: Bool
    /// Whether up or down decides.
    let marks: Bool
    /// The travel up that gives a Yes, and where coming back takes it away. On the photo it is as near
    /// as down: there a stroke is a swipe, and the thumb has the whole photo for it.
    let reachUp: CGFloat
    let releaseUp: CGFloat
    /// The travel down that gives a No, and where coming back takes it away, for the room under this touch.
    let reachDown: CGFloat
    let releaseDown: CGFloat

    private(set) var phase = Phase.resting
    /// What lifting now would mark.
    private(set) var verdict: Decision?
    /// Where the stroke points while it decides, before and after it has gone far enough.
    private(set) var leaning: Decision?
    /// Photos gone through in this touch, forwards counted up.
    private(set) var offset = 0

    private let start: CGPoint
    private var point: CGPoint
    /// How far to the right the last move went.
    private var gone: CGFloat = 0
    /// Where the finger would be with `offset` at zero.
    private var origin: CGFloat
    /// The last place the finger was moving along the row.
    private var anchor: CGPoint
    /// Steps taken since then, by a stroke that may turn out to decide.
    private var slanted = 0
    /// Those of them that the last move took. The end of the list may take them back.
    private var fresh = 0
    /// The steps of the last moments, with the photo each one left.
    private var recent: [Step] = []
    private var time: TimeInterval?
    /// The push went far enough to mark, at some moment of this touch.
    private var wasArmed = false
    private var strokeStart = CGPoint.zero
    private var lockPoint = CGPoint.zero
    /// A swipe: fast until it has been seen to go slowly.
    private var isQuick = true
    /// The way a swipe goes, in photos, and where it set out from.
    private var heading = 0
    private var settled = 0
    /// The swipe went further than its one photo, and the photos stopped following the finger.
    private var isCapped = false
    private var speed: CGFloat?
    /// The end of the strip the thumb stays at, as the way the photos go there.
    private var runs = 0
    /// How long the thumb has stayed at an end of the strip, in ticks.
    private var ticks = 0
    /// The way in which the list ended under a thumb that let the photos run on.
    private var ended = 0

    /// `room` is what lies under the finger down to the edge of the screen.
    init(start: CGPoint, direction: Int, isOnPhoto: Bool = false, marks: Bool = true, room: CGFloat = .infinity) {
        (self.start, self.direction, self.isOnPhoto, self.marks) = (start, direction, isOnPhoto, marks)
        (reachUp, releaseUp) = isOnPhoto ? (Self.reachDown, Self.releaseDown) : (Self.reachUp, Self.releaseUp)
        (point, origin, anchor) = (start, start.x, start)
        // A finger cannot leave the screen, so the push is no longer than the room, less a finger's edge.
        reachDown = min(Self.reachDown, max(Self.leastDown, room - 10))
        releaseDown = (reachDown * Self.releaseDown / Self.reachDown).rounded()
    }

    /// On the strip the ticks follow the thumb, as a filmstrip does: sliding left goes on.
    static func onStrip(at start: CGPoint, room: CGFloat = .infinity) -> FlowTouch {
        FlowTouch(start: start, direction: -1, room: room)
    }

    /// The photos follow the finger. Up or down decides only where it `marks`.
    static func onPhoto(at start: CGPoint, marks: Bool = false) -> FlowTouch { FlowTouch(start: start, direction: -1, isOnPhoto: true, marks: marks) }

    /// A touch that never left its place is a tap.
    var isResting: Bool { phase == .resting }
    var isDeciding: Bool { phase == .deciding }

    /// Returns how many photos to go on now, or back when negative. `speed` is how fast the finger
    /// moves to the right, in points a second, and `time` when it did, or nothing when that is not known.
    mutating func move(to point: CGPoint, speed: CGFloat? = 0, at time: TimeInterval? = nil) -> Int {
        (self.time, self.speed) = (time, speed)
        if let time { recent.removeAll { time - $0.time > (isOnPhoto ? Self.glanceOnPhoto : Self.glance) } }
        gone = point.x - self.point.x
        self.point = point
        fresh = 0
        let before = offset
        switch phase {
        case .resting: rest(speed)
        case .stepping: browse(speed)
        case .deciding: decide()
        }
        if let time, phase == .stepping, offset != before { recent.append(Step(time: time, from: before)) }
        return offset - before
    }

    /// The list ended before all the steps were taken. The finger now stands at the last photo.
    mutating func blocked(_ lost: Int) {
        offset -= lost
        // A step that was never taken is not one to go back when the stroke turns out to decide.
        if fresh != 0 { (slanted, fresh) = (slanted - lost, fresh - lost) }
        origin = point.x - CGFloat(direction * offset) * Self.step
        settled = offset
        recent.removeAll { $0.from == offset }
        ended = lost > 0 ? 1 : -1
    }

    /// Called every `tick` while the finger is down on a strip of this width. A thumb that slid to
    /// an end and stays there waits a moment, then goes on slowly, then faster. Returns the step it took.
    mutating func runOn(width: CGFloat) -> Int {
        let side = point.x > width - Self.edge ? 1 : point.x < Self.edge ? -1 : 0
        guard phase == .stepping, side != 0, abs(point.x - start.x) > Self.edge else {
            (ticks, ended, runs) = (0, 0, 0)
            return 0
        }
        let way = side * direction
        if way != runs { (ticks, runs) = (0, way) }
        // At the end of the list it rests, until the thumb leaves this end of the strip.
        guard way != ended else { return 0 }
        ticks += 1
        // Slowly at first, so that one more photo stays one more photo.
        guard ticks >= 5, ticks > 21 ? (ticks - 21) % 2 == 0 : (ticks - 5) % 4 == 0 else { return 0 }
        offset += way
        origin -= CGFloat(side) * Self.step
        // He watched this photo come, so a push from here is about the one in view.
        (slanted, fresh) = (0, 0)
        recent = []
        return way
    }

    private mutating func rest(_ speed: CGFloat?) {
        let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
        guard max(dx, dy) > Self.slop else { return }
        // At a slant it may still become either.
        guard !marks || dx >= 1.2 * dy || dy >= 1.2 * dx || max(dx, dy) > Self.doubt else { return }
        if dx >= dy || !marks {
            phase = .stepping
            browse(speed)
        } else {
            lock(from: start)
        }
    }

    // MARK: Sideways

    private mutating func browse(_ speed: CGFloat?) {
        let before = offset, dx = abs(point.x - anchor.x), dy = abs(point.y - anchor.y)
        // While the finger leaves the row, the photo waits for what comes of it.
        if dy < 8 || dx >= 1.2 * dy {
            follow()
            if isOnPhoto { pace(speed, from: before) }
        }
        fresh = offset - before
        slanted += fresh
        if dx > 12, dx >= dy {
            // Still along the row, which a thumb draws as an arc.
            anchor = point
            (slanted, fresh) = (0, 0)
        } else if marks, !isOnPhoto || abs(anchor.x - start.x) <= Self.aside || isUpright, dy >= Self.turn, dy > 1.2 * dx {
            // The photo he was looking at before the stroke, not the one a leaning stroke slid on to.
            // Without the times, that is the photo at the last place along the row.
            if time == nil { offset -= slanted } else if let first = recent.first { offset = first.from }
            lock(from: anchor)
        }
    }

    /// A photo gives way only when the finger is a quarter step past its border, so none flickers.
    private mutating func follow() {
        let place = CGFloat(direction) * (point.x - origin) / Self.step + 0.5
        if place >= CGFloat(offset) + 1.25 { offset = Int((place - 0.25).rounded(.down)) }
        if place < CGFloat(offset) - 0.25 { offset = Int((place + 0.25).rounded(.down)) }
    }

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
                if isCapped || offset != settled { origin = point.x - CGFloat(direction * offset) * Self.step }
            }
            (settled, heading, isCapped) = (offset, 0, false)
            return
        }
        // The way it goes: by the speed, which a single move that strays does not turn, or by the move itself.
        let lean = speed ?? gone
        let way = lean == 0 ? heading : (lean > 0 ? 1 : -1) * direction
        if way != heading { (heading, settled) = (way, before) }
        let limit = settled + way
        guard way > 0 ? offset > limit : offset < limit else { return }
        offset = limit
        origin = point.x - CGFloat(direction * offset) * Self.step
        isCapped = true
    }

    // MARK: Up or down

    /// The whole stroke went more up or down than aside.
    private var isUpright: Bool { abs(point.y - start.y) > 1.2 * abs(point.x - start.x) }

    private mutating func lock(from point: CGPoint) {
        phase = .deciding
        strokeStart = point
        lockPoint = self.point
        (slanted, fresh) = (0, 0)
        recent = []
        (settled, heading, isCapped) = (offset, 0, false)
        decide()
    }

    private mutating func decide() {
        let up = strokeStart.y - point.y
        // A swipe across the photo at a slant is not a mark, however far up or down it ends.
        let counts = !isOnPhoto || isUpright
        if !counts { verdict = nil }
        switch verdict {
        case nil where counts && up >= reachUp: (verdict, wasArmed) = (.yes, true)
        case nil where counts && -up >= reachDown: (verdict, wasArmed) = (.no, true)
        case .yes where up < releaseUp, .no where -up < releaseDown:
            verdict = nil
            lockPoint = point
        default: break
        }
        leaning = verdict ?? (abs(up) >= 8 ? (up > 0 ? .yes : .no) : nil)
        guard verdict == nil else { return }
        let aside = abs(point.x - lockPoint.x), across = abs(point.x - strokeStart.x)
        let isBack = abs(up) < 8 || (aside > Self.turn && aside > 1.5 * abs(point.y - lockPoint.y))
        // All in all it went along the row, though it began at a slant: then it goes through the photos
        // as if it had not. A push that has shown its sign in full never turns into that.
        let isSlide = !wasArmed && across > Self.turn && across > 2 * abs(up)
        guard isBack || isSlide else { return }
        // Back in the row, or a slide that only began at a slant: he is browsing again.
        if !isSlide { origin = point.x - CGFloat(direction * offset) * Self.step }
        anchor = point
        leaning = nil
        phase = .stepping
        guard isSlide else { return }
        let before = offset
        follow()
        if isOnPhoto { pace(speed, from: before) }
    }
}

/// The speed of one finger, in points a second to the right, from its moves and their times.
/// Moves that follow each other closely give the speed. A move after a pause says nothing, because
/// the finger may have rested and then set off. Two such moves in a row are a finger that goes on
/// with few reports, and their speed counts. Two reports almost at once say nothing either, and
/// the next one counts from the first of them.
struct PaceMeter {
    static let close: TimeInterval = 0.05
    static let least: TimeInterval = 0.004
    private var last: (x: CGFloat, time: TimeInterval)
    private var wasApart = false
    private(set) var speed: CGFloat?

    init(x: CGFloat, time: TimeInterval) { last = (x, time) }

    mutating func move(to x: CGFloat, at time: TimeInterval) {
        let since = time - last.time
        guard since >= Self.least else { return }
        let now = (x - last.x) / since
        if since < Self.close {
            speed = speed.map { ($0 + now) / 2 } ?? now
            wasApart = false
        } else {
            speed = wasApart ? now : nil
            wasApart = true
        }
        last = (x, time)
    }
}
