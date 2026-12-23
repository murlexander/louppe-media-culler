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
    /// How much looser the test against the first shot is.
    var drift: Float = 1.2
    /// Shots further apart than this start a new stack however alike they look.
    var longestPause: TimeInterval = 4 * 60
    /// Until a photo has been read, only a real burst counts as one scene.
    var burstPause: TimeInterval = 1
    var lookBack = 3

    func stacks(_ photos: [Photo], readings: [String: PhotoReading]) -> [Stack] {
        var stacks: [Stack] = []
        for photo in photos {
            let reading = readings[photo.id]
            var home: Int?
            var closest = Float.infinity
            for index in stacks.indices.suffix(lookBack).reversed() {
                let last = stacks[index].photos[stacks[index].count - 1]
                let pause = photo.date.timeIntervalSince(last.date)
                guard pause <= longestPause else { continue }
                guard let print = reading?.print, !print.isEmpty,
                      let lastPrint = readings[last.id]?.print, !lastPrint.isEmpty else {
                    if index == stacks.count - 1, pause <= burstPause, home == nil { home = index }
                    continue
                }
                let toLast = Self.distance(print, lastPrint)
                guard toLast <= similarity, toLast < closest else { continue }
                if let firstPrint = readings[stacks[index].id]?.print,
                   Self.distance(print, firstPrint) > similarity * drift { continue }
                closest = toLast
                home = index
            }
            if let home { stacks[home].photos.append(photo) } else { stacks.append(Stack(photos: [photo])) }
        }
        return stacks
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
