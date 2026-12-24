import CoreGraphics
import Foundation

/// Where the tones and edges of a picture lie, without a trained model. On a device it says whether
/// two shots are framed alike. In simulators, where Vision's feature prints are random, it is the
/// feature print too.
enum PlainPrint {
    static let similarity: Float = 0.25

    static func make(_ image: CGImage) -> [Float]? {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var light = [Float](repeating: 0, count: side * side)
        var tones = [Float](repeating: 0, count: 16), colors = [Float](repeating: 0, count: 16)
        for index in light.indices {
            let red = Float(pixels[index * 4]) / 255, green = Float(pixels[index * 4 + 1]) / 255, blue = Float(pixels[index * 4 + 2]) / 255
            light[index] = 0.3 * red + 0.59 * green + 0.11 * blue
            spread(light[index] * 15, 1, into: &tones, wraps: false)
            let warm = red - blue, tint = green - (red + blue) / 2
            colors[min(3, Int((warm + 1) * 2)) * 4 + min(3, Int((tint + 1) * 2))] += 1
        }
        /// Edge directions, twelve of them, in nine areas that overlap by half: a frame that moved a
        /// little still fills the same areas.
        var edges = [Float](repeating: 0, count: 9 * 12)
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let dx = light[y * side + x + 1] - light[y * side + x - 1], dy = light[(y + 1) * side + x] - light[(y - 1) * side + x]
                let strength = (dx * dx + dy * dy).squareRoot()
                guard strength > 0.02 else { continue }
                var turn = atan2(dy, dx) / .pi
                if turn < 0 { turn += 1 }
                for row in 0..<3 where abs(y - 16 * (row + 1)) < 16 {
                    for column in 0..<3 where abs(x - 16 * (column + 1)) < 16 {
                        var area = Array(edges[(row * 3 + column) * 12..<(row * 3 + column + 1) * 12])
                        spread(turn * 12, strength.squareRoot(), into: &area, wraps: true)
                        edges.replaceSubrange((row * 3 + column) * 12..<(row * 3 + column + 1) * 12, with: area)
                    }
                }
            }
        }
        return normalized(edges, weight: 0.8) + normalized(tones, weight: 0.45) + normalized(colors, weight: 0.4)
    }

    private static func spread(_ place: Float, _ amount: Float, into bins: inout [Float], wraps: Bool) {
        let low = Int(place), part = place - Float(low)
        bins[low % bins.count] += amount * (1 - part)
        if wraps || low + 1 < bins.count { bins[(low + 1) % bins.count] += amount * part }
    }

    /// Square roots, so that one strong bin does not decide everything, at the given length.
    private static func normalized(_ values: [Float], weight: Float) -> [Float] {
        let total = values.reduce(0, +)
        guard total > 0 else { return values }
        return values.map { ($0 / total).squareRoot() * weight }
    }
}
