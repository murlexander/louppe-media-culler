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
struct Stacker: Sendable {
    /// Feature print distance below which two shots show the same thing.
    var similarity: Float = 0.7
    /// Distance between layouts below which it is also framed the same way. A feature print hardly
    /// notices when the camera turns to the next subject in the same place; the layout does.
    var framing: Float = .infinity
    /// How much looser the test against the first shot is.
    var drift: Float = 1.2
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
                let toLast = Self.distance(reading.print, lastReading.print)
                guard toLast < closest, isAlike(reading, lastReading, looser: 1) else { continue }
                if let first = readings[stacks[index].id], !first.print.isEmpty, !isAlike(reading, first, looser: drift) { continue }
                closest = toLast
                home = index
            }
            let index = put(photo, in: home)
            if let burst = photo.burst { bursts[burst] = index }
        }
        return stacks
    }

    func isAlike(_ a: PhotoReading, _ b: PhotoReading, looser: Float) -> Bool {
        guard Self.distance(a.print, b.print) <= similarity * looser else { return false }
        return framing == .infinity || a.layout.isEmpty || b.layout.isEmpty || Self.distance(a.layout, b.layout) <= framing * looser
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
