import CoreGraphics
import Foundation

/// A thumb with tremor, arcs and round corners, for measuring the hold.
struct Thumb {
    struct Sample { var point: CGPoint; var time: Double }
    private(set) var samples: [Sample] = []
    private var random: SplitMix
    private var point: CGPoint
    private var time = 0.0

    init(at start: CGPoint, seed: UInt64) { point = start; random = SplitMix(state: seed); samples = [Sample(point: start, time: 0)] }

    private mutating func add(_ point: CGPoint) {
        time += 1 / 60
        // Digitizers report about a third of a point of noise under a resting thumb.
        let noise = { (random: inout SplitMix) in (Double.random(in: -0.5...0.5, using: &random) + Double.random(in: -0.5...0.5, using: &random)) * 0.7 }
        samples.append(Sample(point: CGPoint(x: point.x + noise(&random), y: point.y + noise(&random)), time: time))
    }

    mutating func rest(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { add(point) } }

    /// Speeds up and slows down as a hand does. `arc` is how far the middle of the way strays upwards.
    mutating func go(dx: Double, dy: Double, seconds: Double, arc: Double = 0) {
        let from = point, count = max(2, Int(seconds * 60))
        for index in 1...count {
            let t = Double(index) / Double(count), s = t * t * t * (10 - 15 * t + 6 * t * t)
            point = CGPoint(x: from.x + dx * s, y: from.y + dy * s - arc * sin(.pi * s))
            add(point)
        }
        point = CGPoint(x: from.x + dx, y: from.y + dy)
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
