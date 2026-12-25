import CoreGraphics
import Foundation

/// The whole choice in one touch: hold a photo to see it large, slide sideways through its stack, or
/// to its neighbours where photos stand alone, slide up for Yes or down for No, lift. The verdict is
/// always about the shot in view.
///
/// It is fed every position of the finger with its time, and keeps three things apart:
/// a push that scrolls, a slide that browses, and a stroke that decides.
struct HoldGesture: Equatable, Sendable {
    /// How long a finger rests before the photo opens.
    static let press: TimeInterval = 0.3
    /// Nobody can have seen the photo and reacted before this. A push up or down that starts
    /// earlier, counted from the moment the finger came down, belongs to scrolling.
    static let settled: TimeInterval = 0.7
    /// Vertical travel that gives a verdict, and the travel at which coming back takes it away.
    static let reach: CGFloat = 64
    static let release: CGFloat = 40
    /// Finger travel per shot. Below the smaller value a finger cannot aim.
    static let steps: ClosedRange<CGFloat> = 8...40
    /// At the edges of the screen a large stack runs on by itself.
    static let edge: CGFloat = 28
    /// Among neighbours the first one on either side is this close, or closer beside the edge of the
    /// screen. It is far enough that a stroke may lean, and near enough to flick to and fro.
    static let neighbour: CGFloat = 24

    enum Phase: Equatable, Sendable {
        case settling, browsing
        /// The finger moves up or down, and the shot no longer changes.
        case deciding
        /// It was a scroll after all. Nothing more happens in this touch.
        case scrolling
    }

    let count: Int
    let first: Int
    let step: CGFloat
    /// The finger covers the shots on the wider side only up to a point; larger stacks need the edges.
    let runsAtEdges: Bool
    /// All photos of the grid, as far as they go, instead of a stack that wraps around.
    let isRow: Bool
    /// Where running on begins.
    private let edges: ClosedRange<CGFloat>

    private(set) var phase = Phase.settling
    private(set) var verdict: Decision?
    /// Shots from the first one, in either direction. A stack wraps.
    private var offset = 0
    /// How long the finger has been at an edge, in calls of `runOn`.
    private var ticks = 0
    /// Where the finger would be with `offset` at zero.
    private var origin: CGFloat
    private var rest: CGPoint
    private var leftRest: TimeInterval?
    private var point: CGPoint
    private var trail: [Sample] = []
    /// Where the present stroke began, and where the shot was locked or the last verdict taken back.
    private var strokeStart = CGPoint.zero
    private var lockPoint = CGPoint.zero

    private struct Sample: Equatable, Sendable { var point: CGPoint; var offset: Int }

    var index: Int { ((first + offset) % count + count) % count }

    /// `start` is where the finger came down.
    init(count: Int, first: Int, start: CGPoint, width: CGFloat, isRow: Bool = false) {
        self.count = count
        self.first = first
        self.isRow = isRow
        if isRow {
            // Beside an edge there is little room to go back in, so it begins later there and the steps
            // are shorter, in both directions alike.
            let left = min(Self.edge, start.x * 0.4), right = min(Self.edge, (width - start.x) * 0.4)
            edges = left...max(left, width - right)
            step = min(Self.neighbour, max(Self.steps.lowerBound, min(start.x - left, width - right - start.x) * 1.2))
            runsAtEdges = true
        } else {
            edges = Self.edge...max(Self.edge, width - Self.edge)
            let room = max(start.x, width - start.x) - Self.edge
            let wanted = count > 1 ? room / CGFloat(count - 1) : Self.steps.upperBound
            step = min(Self.steps.upperBound, max(Self.steps.lowerBound, wanted))
            runsAtEdges = wanted < Self.steps.lowerBound
        }
        origin = start.x
        rest = start
        point = start
    }

    /// `time` counts from the moment the finger came down.
    mutating func move(to point: CGPoint, at time: TimeInterval) {
        self.point = point
        switch phase {
        case .settling: settle(at: time)
        case .browsing: browse()
        case .deciding: decide()
        case .scrolling: break
        }
    }

    // MARK: Scroll or hold

    private mutating func settle(at time: TimeInterval) {
        let dx = abs(point.x - rest.x), dy = abs(point.y - rest.y)
        if hypot(dx, dy) <= 2.5 {
            leftRest = nil
            if time >= Self.settled { startBrowsing() }
            return
        }
        let left = leftRest ?? time
        leftRest = left
        if left >= Self.settled { return startBrowsing() }
        if dx > 10, dx > dy * 1.5 {
            startBrowsing()
        } else if dy > 10 {
            phase = .scrolling
        } else if time - left > 0.2 {
            // The fingertip rolled a little and lies still again.
            rest = point
            leftRest = nil
        }
    }

    private mutating func startBrowsing() {
        phase = .browsing
        origin = rest.x
        trail = [Sample(point: rest, offset: 0)]
        browse()
    }

    // MARK: Sideways

    private mutating func browse() {
        if count > 1 { follow() }
        trail.append(Sample(point: point, offset: offset))
        if trail.count > 400 { trail.removeFirst(200) }
        guard let start = strokeBeginning() else { return }
        // The shot he was looking at before the stroke, not the one a leaning stroke slid on to.
        offset = trail[start].offset
        strokeStart = trail[start].point
        lockPoint = point
        phase = .deciding
        decide()
    }

    /// A shot gives way only when the finger is a quarter step past its border, so none flickers.
    private mutating func follow() {
        let place = (point.x - origin) / step + 0.5
        if place >= CGFloat(offset) + 1.25 { offset = Int((place - 0.25).rounded(.down)) }
        if place < CGFloat(offset) - 0.25 { offset = Int((place + 0.25).rounded(.down)) }
        guard isRow else { return }
        let last = min(max(offset, -first), count - 1 - first)
        // Past the first or the last photo nothing builds up, so turning around works at once.
        if last != offset { offset = last; origin = point.x - CGFloat(offset) * step }
    }

    /// Looks back along the trail for a clear movement up or down, and for the place where it began.
    private func strokeBeginning() -> Int? {
        func isSteep(_ from: CGPoint, _ to: CGPoint) -> Bool { abs(to.y - from.y) >= abs(to.x - from.x) }
        var behind = trail.count - 1
        while behind >= 0, abs(trail[behind].point.y - point.y) < 14 { behind -= 1 }
        guard behind >= 0, isSteep(trail[behind].point, point) else { return nil }
        let isUp = point.y < trail[behind].point.y

        // Back through the steep part, four points at a time.
        var top = trail.count - 1
        while true {
            var earlier = top - 1
            while earlier >= 0, hypot(trail[earlier].point.x - trail[top].point.x, trail[earlier].point.y - trail[top].point.y) < 4 { earlier -= 1 }
            guard earlier >= 0, isSteep(trail[earlier].point, trail[top].point),
                  (trail[top].point.y < trail[earlier].point.y) == isUp else { break }
            top = earlier
        }
        // Around that corner the finger lay or turned. What counts is the shot it showed longest there.
        var from = top, last = top
        while from > 0, hypot(trail[from - 1].point.x - trail[top].point.x, trail[from - 1].point.y - trail[top].point.y) < 4 { from -= 1 }
        while last + 1 < trail.count, hypot(trail[last + 1].point.x - trail[top].point.x, trail[last + 1].point.y - trail[top].point.y) < 4 { last += 1 }
        var shown: [Int: Int] = [:]
        for sample in trail[from...last] { shown[sample.offset, default: 0] += 1 }
        let most = shown.values.max()!
        return trail[from...last].lastIndex { shown[$0.offset] == most }
    }

    // MARK: Up or down

    private mutating func decide() {
        let up = strokeStart.y - point.y
        switch verdict {
        case nil where abs(up) >= Self.reach: verdict = up > 0 ? .yes : .no
        case .yes where up < Self.release, .no where -up < Self.release:
            verdict = nil
            lockPoint = point
        default: break
        }
        guard verdict == nil else { return }
        let aside = abs(point.x - lockPoint.x)
        // Back in the row, or a slide that only began at a slant: he is browsing again.
        if abs(up) < 8 || (aside > 24 && aside > 1.5 * abs(point.y - lockPoint.y)) {
            origin = point.x - CGFloat(offset) * step
            trail = [Sample(point: point, offset: offset)]
            phase = .browsing
        }
    }

    /// Called about ten times a second while the finger is down. Returns whether the shot changed.
    mutating func runOn() -> Bool {
        guard runsAtEdges, phase == .browsing, isRow || abs(point.x - rest.x) > Self.edge, !edges.contains(point.x) else { ticks = 0; return false }
        let forward = point.x > edges.upperBound
        if isRow {
            // Slowly at first, so that one more photo stays one more photo.
            ticks += 1
            guard ticks > 12 || ticks % 3 == 0, (0..<count).contains(first + offset + (forward ? 1 : -1)) else { return false }
        }
        origin -= forward ? step : -step
        offset += forward ? 1 : -1
        trail = [Sample(point: point, offset: offset)]
        return true
    }
}
