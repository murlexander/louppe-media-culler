import CoreGraphics
import Foundation
@testable import Louppe

/// A finger that lands anywhere on a screen and slides, swings or pushes with the tremor of a hand, 120 places a second.
struct StrokeSimulation {
    struct Screen: Sendable { let name: String, size: CGSize }
    static let screens = [
        Screen(name: "phone", size: CGSize(width: 440, height: 956)), Screen(name: "phone on its side", size: CGSize(width: 956, height: 440)),
        Screen(name: "iPad mini", size: CGSize(width: 744, height: 1133)), Screen(name: "iPad mini on its side", size: CGSize(width: 1133, height: 744)),
        Screen(name: "13-inch iPad", size: CGSize(width: 1024, height: 1366)), Screen(name: "13-inch iPad on its side", size: CGSize(width: 1366, height: 1024)),
    ]

    /// Where fingers land: all over the photo and the black, or along the strip.
    static func landings(on place: FlowTouch.Place, _ screen: Screen) -> [CGPoint] {
        // On its side, the strip runs along the lower edge.
        let strip: CGFloat = screen.size.width > screen.size.height ? 38 : 110
        let rows = place == .photo ? [0.07, 0.25, 0.5, 0.75, 0.93].map { $0 * screen.size.height } : [screen.size.height - strip]
        return rows.flatMap { y in [0.06, 0.3, 0.5, 0.7, 0.94].map { CGPoint(x: $0 * screen.size.width, y: y) } }
    }

    struct Tally {
        var strokes = 0, marked = 0, shown = 0, closed = 0, still = 0, asMeant = 0, neighbour = 0, other = 0
        mutating func add(_ hand: Hand, meant: Decision? = nil, seen: Int? = nil) {
            strokes += 1
            if hand.touch.verdict != nil { marked += 1 }
            if hand.wasArmed { shown += 1 }
            if hand.closes { closed += 1 }
            if hand.photos == 0 { still += 1 }
            guard let meant else { return }
            if hand.touch.verdict == meant { asMeant += 1 } else if hand.touch.verdict != nil { other += 1 }
            if hand.touch.verdict != nil, let seen, hand.photos != seen { neighbour += 1 }
        }
    }

    struct Hand {
        private(set) var touch: FlowTouch
        private(set) var at: CGPoint
        /// Photos gone through, a verdict at some moment, and whether a place outside the screen was asked for.
        private(set) var photos = 0, wasArmed = false, left = false
        private var time = 0.0, across: PaceMeter, down: PaceMeter, random: SplitMix
        private let screen: CGSize

        init(at start: CGPoint, on place: FlowTouch.Place, _ screen: Screen, seed: UInt64) {
            (at, self.screen, random) = (start, screen.size, SplitMix(state: seed))
            touch = FlowTouch(at: start, on: place, above: start.y, below: screen.size.height - start.y)
            (across, down) = (PaceMeter(start.x, time: 0), PaceMeter(start.y, time: 0))
        }

        /// What lifting now would do, by the rule of the viewer.
        var closes: Bool { touch.closes(speed: down.speed ?? 0) }

        private mutating func put(_ point: CGPoint) {
            time += 1 / 120
            if point.x < 0 || point.y < 0 || point.x > screen.width || point.y > screen.height { left = true }
            let place = CGPoint(x: point.x + .random(in: -0.4...0.4, using: &random), y: point.y + .random(in: -0.4...0.4, using: &random))
            across.move(to: place.x, at: time)
            down.move(to: place.y, at: time)
            photos += touch.move(to: place, speed: across.speed, at: time)
            wasArmed = wasArmed || touch.verdict != nil
        }

        /// `arc` is how far the middle strays from the straight way, `hook` a swing aside as it sets off.
        mutating func go(_ dx: Double, _ dy: Double, ms: Double, arc: Double = 0, hook: Double = 0) {
            let count = max(3, Int(ms * 0.12)), long = max(1, hypot(dx, dy)), from = at
            for index in 1...count {
                let t = Double(index) / Double(count), s = t * t * (3 - 2 * t)
                let aside = arc * sin(.pi * s) + hook * min(1, s / 0.12) * (1 - max(0, (s - 0.12) / 0.88))
                put(CGPoint(x: from.x + dx * s - dy / long * aside, y: from.y + dy * s + dx / long * aside))
            }
            at = CGPoint(x: from.x + dx, y: from.y + dy)
        }

        /// Around a joint: `radius` long, from one angle to the other in degrees, 0 straight up.
        mutating func swing(_ radius: Double, _ a: Double, _ b: Double, ms: Double) {
            let count = max(3, Int(ms * 0.12)), first = a * .pi / 180, last = b * .pi / 180
            let joint = CGPoint(x: at.x - radius * sin(first), y: at.y + radius * cos(first))
            for index in 1...count {
                let t = Double(index) / Double(count), angle = first + (last - first) * t * t * (3 - 2 * t)
                put(CGPoint(x: joint.x + radius * sin(angle), y: joint.y - radius * cos(angle)))
            }
            at = CGPoint(x: joint.x + radius * sin(last), y: joint.y - radius * cos(last))
        }

        mutating func rest(_ ms: Double) { for _ in 0..<Int(ms * 0.12) { put(at) } }
    }

    /// Plays one kind of stroke from every landing on every screen. Strokes that would leave the screen are not counted.
    private static func everywhere(_ place: FlowTouch.Place, _ play: (CGPoint, Screen, (Hand, Decision?, Int?) -> Void) -> Void) -> Tally {
        var tally = Tally()
        for screen in screens { for landing in landings(on: place, screen) {
            play(landing, screen) { hand, meant, seen in if !hand.left { tally.add(hand, meant: meant, seen: seen) } }
        } }
        return tally
    }

    /// Slides at this many degrees from the row, straight and in arcs, of 60 to 900 points, some ending in a roll of the thumb.
    static func slides(_ degrees: Double, on place: FlowTouch.Place) -> Tally {
        let slant = degrees * .pi / 180
        return everywhere(place) { landing, screen, count in
            for side in [-1.0, 1] { for up in [-1.0, 1] { for long in [60.0, 120, 240, 480, 900] { for ms in [90.0, 250, 900] { for bend in degrees <= 10 ? [-0.14, 0, 0.14] : [0] { for hook in [-8.0, 0, 8] { for roll in [-10.0, 0, 10] {
                var hand = Hand(at: landing, on: place, screen, seed: UInt64(long + ms))
                hand.go(side * cos(slant) * long, up * sin(slant) * long, ms: ms * max(1, long / 480), arc: min(60, long * abs(bend)) * (bend < 0 ? -1 : 1), hook: hook)
                if roll != 0 { hand.go(0, roll, ms: 60) }
                count(hand, nil, nil)
            } } } } } } }
        }
    }

    /// Around the joint of a thumb, or of the wrist on an iPad, up to 40 degrees to either side.
    static func swings(on place: FlowTouch.Place) -> Tally {
        everywhere(place) { landing, screen, count in
            for radius in [180.0, 280, 400, 600] { for (a, b) in [(-40.0, 40.0), (40, -40), (-40, 0), (0, 40), (40, 10), (-10, -40), (-20, 20), (20, -20)] { for ms in [150.0, 400, 1000] {
                var hand = Hand(at: landing, on: place, screen, seed: UInt64(radius + ms))
                hand.swing(radius, a, b, ms: ms)
                count(hand, nil, nil)
            } } }
        }
    }

    /// Goes through photos, drifts, looks, and pushes past the reach that counts from the landing. The slow slides take
    /// hold of the wheel on the photo.
    static func pushes(_ degrees: Double, drifts: [Double], on place: FlowTouch.Place) -> Tally {
        everywhere(place) { landing, screen, count in
            for meant in [Decision.yes, .no] { for drift in drifts { for side in [-1.0, 1] { for long in [60.0, 210] where abs(drift) <= long / 2 { for beyond in [10.0, 30, 60] { for lean in [-1.0, 1] { for hook in [-14.0, 0, 14] { for ms in [90.0, 180, 350] { for slide in long > 100 ? [400.0, 1000] : [400] {
                var hand = Hand(at: landing, on: place, screen, seed: UInt64(long + ms))
                hand.go(side * long, drift, ms: slide, arc: 8)
                hand.rest(250)
                let seen = hand.photos, goal = meant == .yes ? -(hand.touch.reachUp + beyond) : hand.touch.reachDown + beyond, way = goal - drift
                hand.go(lean * abs(way) * tan(degrees * .pi / 180), way, ms: ms, hook: hook)
                count(hand, meant, seen)
            } } } } } } } } }
        }
    }

    /// Straight up or down without going through photos first. On the photo down closes and up does nothing.
    static func plain(up: Bool, _ degrees: Double, on place: FlowTouch.Place) -> Tally {
        everywhere(place) { landing, screen, count in
            for long in [130.0, 200, 320] { for lean in [-1.0, 1] { for hook in [-14.0, 0, 14] { for ms in [120.0, 250, 600] { for drift in [-150.0, 0, 150] {
                var hand = Hand(at: landing, on: place, screen, seed: UInt64(long + ms))
                hand.go(lean * long * tan(degrees * .pi / 180), up ? -long : long, ms: ms, hook: hook)
                // It drifts aside at the end, and lifts from there.
                if drift != 0 { hand.go(drift, 0, ms: 300) }
                count(hand, nil, nil)
            } } } } }
        }
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
