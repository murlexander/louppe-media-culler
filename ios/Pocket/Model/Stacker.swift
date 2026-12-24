import Foundation
import simd

/// Near-identical shots, in the order they were taken. A lone photo is a stack of one.
struct Stack: Identifiable, Hashable, Sendable {
    var photos: [Photo]
    /// The first shot, so the identity holds while later shots join.
    var id: String { photos[0].id }
    var count: Int { photos.count }
    var date: Date { photos[0].date }
}

/// Gathers shots that look alike and were taken close together.
///
/// Each photo is compared with the few most recent stacks rather than only the last one, so
/// turning away for one frame does not split a scene. It must resemble both the latest shot in
/// the stack and its first one; without the second test a slow pan would chain into one stack.
///
/// How alike they must be depends on the pause between them. Within seconds the camera has hardly
/// moved, and a turned head changes the print a lot. After a minute even two pictures
/// with close prints are often two views of one forest.
struct Stacker: Sendable {
    /// The distance between two shots taken together, below which they show the same thing.
    var similarity: Float = 1.02
    /// How much the distance between layouts counts beside the one between feature prints. A
    /// feature print hardly notices when the camera turns to the next subject; the layout does.
    var framing: Float = 1.5
    /// How much looser the test against the first shot is.
    var drift: Float = 1.4
    /// Shots this close in time are taken together. From here the limit falls with the logarithm
    /// of the pause, to `least` of itself at the longest one.
    var together: TimeInterval = 2
    var least: Float = 0.12
    /// Shots further apart than this start a new stack however alike they look.
    var longestPause: TimeInterval = 4 * 60
    /// Until a photo has been read, only a real burst counts as one scene.
    var burstPause: TimeInterval = 1
    var lookBack = 3

    /// `groups` are the stacks he made by hand: photos with the same name belong together, and no
    /// other photo joins them.
    func stacks(_ photos: [Photo], readings: [String: PhotoReading], groups: [String: String] = [:]) -> [Stack] {
        var stacks: [Stack] = []
        var byHand: [String: Int] = [:], bursts: [String: Int] = [:]
        var isByHand: [Bool] = []
        func put(_ photo: Photo, in index: Int?, byHand: Bool = false) -> Int {
            if let index { stacks[index].photos.append(photo); return index }
            stacks.append(Stack(photos: [photo]))
            isByHand.append(byHand)
            return stacks.count - 1
        }
        for photo in photos {
            if let group = groups[photo.id] {
                byHand[group] = put(photo, in: byHand[group], byHand: true)
                continue
            }
            if let burst = photo.burst, let index = bursts[burst] {
                _ = put(photo, in: index)
                continue
            }
            let reading = readings[photo.id]
            var home: Int?
            var closest = Float.infinity
            for index in stacks.indices.suffix(lookBack).reversed() where !isByHand[index] {
                let last = stacks[index].photos[stacks[index].count - 1]
                let pause = photo.date.timeIntervalSince(last.date)
                guard pause <= longestPause else { continue }
                guard let reading, !reading.print.isEmpty, let lastReading = readings[last.id], !lastReading.print.isEmpty else {
                    if index == stacks.count - 1, pause <= burstPause, home == nil { home = index }
                    continue
                }
                let limit = limit(after: pause), toLast = distance(reading, lastReading)
                guard toLast < closest, toLast <= limit else { continue }
                // The same pause counts here, not the time since the first shot: a long series stays together.
                if let first = readings[stacks[index].id], !first.print.isEmpty, distance(reading, first) > limit * drift { continue }
                closest = toLast
                home = index
            }
            let index = put(photo, in: home)
            if let burst = photo.burst { bursts[burst] = index }
        }
        return stacks
    }

    /// The limit for a shot taken this long after the one before it.
    func limit(after pause: TimeInterval) -> Float {
        let part = log(max(1, pause / together)) / log(longestPause / together)
        return similarity * (1 - (1 - least) * Float(min(1, part)))
    }

    /// How much two pictures differ in what they show and in how it is framed.
    func distance(_ a: PhotoReading, _ b: PhotoReading) -> Float {
        let content = Self.distance(a.print, b.print)
        return a.layout.isEmpty || b.layout.isEmpty ? content : content + framing * Self.distance(a.layout, b.layout)
    }

    /// Euclidean distance, as Vision computes it for feature prints.
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                var sum = SIMD8<Float>.zero
                var index = 0
                while index + 8 <= a.count {
                    let left = UnsafeRawPointer(a.baseAddress! + index).loadUnaligned(as: SIMD8<Float>.self)
                    let right = UnsafeRawPointer(b.baseAddress! + index).loadUnaligned(as: SIMD8<Float>.self)
                    let difference = left - right
                    sum += difference * difference
                    index += 8
                }
                var total = sum.sum()
                while index < a.count { let d = a[index] - b[index]; total += d * d; index += 1 }
                return total.squareRoot()
            }
        }
    }
}
