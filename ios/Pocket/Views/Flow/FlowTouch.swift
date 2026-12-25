import CoreGraphics
import Foundation

/// One touch of a flow, on the strip or on the photo: sideways goes through the photos, up or
/// down decides, and lifting gives the verdict. It speaks the language of the hold in the grid.
///
/// It is fed every position of the finger and keeps a stroke that browses apart from one that decides.
struct FlowTouch: Equatable, Sendable {
    /// A finger that has moved less than this has not said anything yet.
    static let slop: CGFloat = 10
    /// Finger travel per photo.
    static let step: CGFloat = 30
    /// Vertical travel that gives a verdict, and the travel at which coming back takes it away.
    static let reach: CGFloat = 64
    static let release: CGFloat = 40
    /// Vertical travel at which a stroke counts as one that decides.
    static let turn: CGFloat = 24
    /// A thumb held this near an end of the strip lets the photos run on by themselves.
    static let edge: CGFloat = 30

    enum Phase: Equatable, Sendable { case resting, stepping, deciding }

    /// 1 where a finger moving right goes on, as on the strip. -1 where the photo follows the finger.
    let direction: Int
    /// Whether sideways goes through the photos at all.
    let steps: Bool

    private(set) var phase = Phase.resting
    /// What lifting now would mark.
    private(set) var verdict: Decision?
    /// Where the stroke points while it decides, before and after it has gone far enough.
    private(set) var leaning: Decision?
    /// Photos gone through in this touch, forwards counted up.
    private(set) var offset = 0

    private let start: CGPoint
    private var point: CGPoint
    /// Where the finger would be with `offset` at zero.
    private var origin: CGFloat
    /// The last place the finger was moving along the row.
    private var anchor: CGPoint
    /// Steps taken since then, by a stroke that may turn out to decide.
    private var slanted = 0
    private var strokeStart = CGPoint.zero
    private var lockPoint = CGPoint.zero

    init(start: CGPoint, direction: Int, steps: Bool) {
        (self.start, self.direction, self.steps) = (start, direction, steps)
        (point, origin, anchor) = (start, start.x, start)
    }

    /// A touch that never left its place is a tap.
    var isResting: Bool { phase == .resting }

    /// Returns how many photos to go on now, or back when negative.
    mutating func move(to point: CGPoint) -> Int {
        self.point = point
        let before = offset
        switch phase {
        case .resting: rest()
        case .stepping: browse()
        case .deciding: decide()
        }
        return offset - before
    }

    /// The list ended before all the steps were taken. The finger now stands at the last photo.
    mutating func blocked(_ lost: Int) {
        offset -= lost
        origin = point.x - CGFloat(direction * offset) * Self.step
    }

    /// Called a few times a second while the finger is down on a strip of this width. A thumb that
    /// slid to an end and stays there goes on one photo each time. Returns the step it took.
    mutating func runOn(width: CGFloat) -> Int {
        guard steps, phase == .stepping, abs(point.x - start.x) > Self.edge else { return 0 }
        let side = point.x > width - Self.edge ? 1 : point.x < Self.edge ? -1 : 0
        guard side != 0 else { return 0 }
        offset += side * direction
        origin -= CGFloat(side) * Self.step
        return side * direction
    }

    private mutating func rest() {
        let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
        guard max(dx, dy) > Self.slop else { return }
        if steps, dx >= dy {
            phase = .stepping
            browse()
        } else if dy > dx {
            lock(from: start)
        }
    }

    // MARK: Sideways

    private mutating func browse() {
        let before = offset
        follow()
        slanted += offset - before
        let dx = abs(point.x - anchor.x), dy = abs(point.y - anchor.y)
        if dx > 12, dx >= dy {
            // Still along the row, which a thumb draws as an arc.
            anchor = point
            slanted = 0
        } else if dy >= Self.turn, dy > dx {
            // The photo he was looking at before the stroke, not the one a leaning stroke slid on to.
            offset -= slanted
            lock(from: anchor)
        }
    }

    /// A photo gives way only when the finger is a quarter step past its border, so none flickers.
    private mutating func follow() {
        let place = CGFloat(direction) * (point.x - origin) / Self.step + 0.5
        if place >= CGFloat(offset) + 1.25 { offset = Int((place - 0.25).rounded(.down)) }
        if place < CGFloat(offset) - 0.25 { offset = Int((place + 0.25).rounded(.down)) }
    }

    // MARK: Up or down

    private mutating func lock(from point: CGPoint) {
        phase = .deciding
        strokeStart = point
        lockPoint = self.point
        slanted = 0
        decide()
    }

    private mutating func decide() {
        let up = strokeStart.y - point.y
        switch verdict {
        case nil where abs(up) >= Self.reach: verdict = up > 0 ? .yes : .no
        case .yes where up < Self.release, .no where -up < Self.release:
            verdict = nil
            lockPoint = point
        default: break
        }
        leaning = verdict ?? (abs(up) >= 8 ? (up > 0 ? .yes : .no) : nil)
        guard verdict == nil, steps else { return }
        let aside = abs(point.x - lockPoint.x)
        // Back in the row, or a slide that only began at a slant: he is browsing again.
        if abs(up) < 8 || (aside > Self.turn && aside > 1.5 * abs(point.y - lockPoint.y)) {
            origin = point.x - CGFloat(direction * offset) * Self.step
            anchor = point
            leaning = nil
            phase = .stepping
        }
    }
}
