import AppKit
import ImageIO
import SwiftUI
import CoreImage
import XCTest
@testable import Louppe

/// Deterministic photo-like content: edges, fine lines, text, circles and
/// texture at several contrasts over a mid-tone background.
enum FocusPeakingFixture {
    static func detail(width: Int, height: Int, noise: Double = 0, bright: Bool = false) -> CGImage? {
        guard let context = bitmap(width: width, height: height) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        context.setFillColor(gray: bright ? 0.82 : 0.42, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Large tonal blocks, including near-white and near-black for clipping.
        context.setFillColor(gray: 0.98, alpha: 1)
        context.fill(CGRect(x: w * 0.05, y: h * 0.55, width: w * 0.25, height: h * 0.35))
        context.setFillColor(gray: 0.02, alpha: 1)
        context.fill(CGRect(x: w * 0.68, y: h * 0.08, width: w * 0.24, height: h * 0.3))
        // Stripes from 1 to 6 pixels wide at two contrasts.
        var x = w * 0.35
        for width in 1...6 {
            for contrast in [0.15, 0.5] {
                context.setFillColor(gray: (bright ? 0.82 : 0.42) + (bright ? -contrast : contrast), alpha: 1)
                context.fill(CGRect(x: x, y: h * 0.1, width: CGFloat(width), height: h * 0.8))
                x += CGFloat(width) * 4 + 6
            }
        }
        // Lines and circles across the whole frame, crossing every tile seam.
        context.setLineWidth(2)
        for index in 0..<24 {
            let t = CGFloat(index) / 24
            context.setStrokeColor(gray: index.isMultiple(of: 2) ? 0.1 : 0.9, alpha: 1)
            context.move(to: CGPoint(x: 0, y: h * t))
            context.addLine(to: CGPoint(x: w, y: h * (1 - t) * 0.9))
            context.strokePath()
            context.strokeEllipse(in: CGRect(x: w * t, y: h * 0.5 * t, width: 40 + 120 * t, height: 40 + 120 * t))
        }
        // Checker texture.
        for row in 0..<20 {
            for column in 0..<40 where (row + column).isMultiple(of: 2) {
                context.setFillColor(gray: 0.7, alpha: 1)
                context.fill(CGRect(x: w * 0.4 + CGFloat(column) * 6, y: h * 0.62 + CGFloat(row) * 6, width: 6, height: 6))
            }
        }
        // Fine texture: a 2-pixel checkerboard, the scale of fabric or hair.
        let fine = fineTextureRect(width: width, height: height)
        context.setFillColor(gray: bright ? 0.82 : 0.42, alpha: 1)
        context.fill(fine)
        context.setFillColor(gray: bright ? 0.52 : 0.72, alpha: 1)
        for y in stride(from: Int(fine.minY), to: Int(fine.maxY), by: 2) {
            for x in stride(from: Int(fine.minX), to: Int(fine.maxX), by: 2) where ((x + y) / 2).isMultiple(of: 2) {
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        // Text.
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: max(18, h * 0.05)),
                                                         .foregroundColor: NSColor(white: 0.05, alpha: 1)]
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for line in 0..<4 {
            NSAttributedString(string: "Louppe focus check 0123456789", attributes: attributes)
                .draw(at: CGPoint(x: w * 0.06, y: h * (0.12 + CGFloat(line) * 0.08)))
        }
        NSGraphicsContext.restoreGraphicsState()
        if noise > 0 { addNoise(context, amount: noise) }
        return context.makeImage()
    }

    static func relativeLuminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Tones where a mark must stay readable: neutral, skin, flowers, sky,
    /// foliage and the extremes.
    static let colorPatches: [(name: String, rgb: (CGFloat, CGFloat, CGFloat))] = [
        ("mid-grey 0.4", (0.4, 0.4, 0.4)),
        ("skin #C68642", (0xC6 / 255, 0x86 / 255, 0x42 / 255)),
        ("light skin #F1C27D", (0xF1 / 255, 0xC2 / 255, 0x7D / 255)),
        ("lilac #C8A2C8", (0xC8 / 255, 0xA2 / 255, 0xC8 / 255)),
        ("magenta #C040C0", (0xC0 / 255, 0x40 / 255, 0xC0 / 255)),
        ("sky #87CEEB", (0x87 / 255, 0xCE / 255, 0xEB / 255)),
        ("foliage #4F7942", (0x4F / 255, 0x79 / 255, 0x42 / 255)),
        ("white", (1, 1, 1)),
        ("near-black #141414", (0x14 / 255, 0x14 / 255, 0x14 / 255)),
    ]

    /// One patch, three thirds left to right: a sharp one-pixel line, a sharp
    /// 2-pixel checker (the patch and a tone 0.3 lighter, or darker on light
    /// patches) and a one-pixel line blurred by 1.5 pixels. Lines are the
    /// patch at 45% (lighter on near-black), like a lash on skin.
    static func colorPatch(_ rgb: (CGFloat, CGFloat, CGFloat), width: Int, height: Int) -> CGImage? {
        guard let context = bitmap(width: width, height: height) else { return nil }
        let third = width / 3
        context.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let dark = relativeLuminance(rgb.0, rgb.1, rgb.2) <= 0.05
        func line(_ c: CGFloat) -> CGFloat { dark ? c + (1 - c) * 0.45 : c * 0.45 }
        context.setFillColor(red: line(rgb.0), green: line(rgb.1), blue: line(rgb.2), alpha: 1)
        let inset = height / 10
        context.fill(CGRect(x: third / 2, y: inset, width: 1, height: height - 2 * inset))
        context.fill(CGRect(x: 2 * third + third / 2, y: inset, width: 1, height: height - 2 * inset))
        let luma = 0.2126 * rgb.0 + 0.7152 * rgb.1 + 0.0722 * rgb.2
        let step: CGFloat = luma < 0.6 ? 0.3 : -0.3
        context.setFillColor(red: min(max(rgb.0 + step, 0), 1), green: min(max(rgb.1 + step, 0), 1),
                             blue: min(max(rgb.2 + step, 0), 1), alpha: 1)
        for y in stride(from: 2 * inset, to: height - 2 * inset, by: 2) {
            for x in stride(from: third + third / 5, to: 2 * third - third / 5, by: 2) where ((x + y) / 2).isMultiple(of: 2) {
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        guard let sharp = context.makeImage() else { return nil }
        let image = CIImage(cgImage: sharp)
        let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: 1.5)
            .cropped(to: CGRect(x: 2 * third, y: 0, width: width - 2 * third, height: height))
        return CIContext().createCGImage(blurred.composited(over: image), from: image.extent, format: .RGBA8,
                                         colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// All colour patches in a 3 × 3 grid, for captures.
    static func colorChart(patchWidth: Int, patchHeight: Int) -> CGImage? {
        guard let context = bitmap(width: patchWidth * 3, height: patchHeight * 3) else { return nil }
        for (index, patch) in colorPatches.enumerated() {
            guard let image = colorPatch(patch.rgb, width: patchWidth, height: patchHeight) else { return nil }
            context.draw(image, in: CGRect(x: index % 3 * patchWidth, y: (2 - index / 3) * patchHeight,
                                           width: patchWidth, height: patchHeight))
        }
        return context.makeImage()
    }

    /// The chart's fine-texture patch, in Core Graphics (bottom-left) pixels.
    static func fineTextureRect(width: Int, height: Int) -> CGRect {
        func even(_ value: Int) -> Int { value / 2 * 2 }
        return CGRect(x: even(width * 62 / 100), y: even(height * 44 / 100),
                      width: even(width * 12 / 100), height: even(height * 10 / 100))
    }

    static func flat(width: Int, height: Int, gray: Double, noise: Double) -> CGImage? {
        guard let context = bitmap(width: width, height: height) else { return nil }
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        addNoise(context, amount: noise)
        return context.makeImage()
    }

    static func gradient(width: Int, height: Int, noise: Double = 0) -> CGImage? {
        guard let context = bitmap(width: width, height: height),
              let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: [NSColor(srgbRed: 0.05, green: 0.08, blue: 0.2, alpha: 1).cgColor,
                                                 NSColor(srgbRed: 0.95, green: 0.85, blue: 0.7, alpha: 1).cgColor] as CFArray,
                                        locations: [0, 1])
        else { return nil }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // A soft glow that fades to nothing: no hard rim.
        if let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [NSColor(white: 1, alpha: 0.5).cgColor, NSColor(white: 1, alpha: 0).cgColor] as CFArray,
                                 locations: [0, 1]) {
            let center = CGPoint(x: width / 3, y: height / 2)
            context.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: CGFloat(height) / 2, options: [])
        }
        if noise > 0 { addNoise(context, amount: noise) }
        return context.makeImage()
    }

    static func blurred(_ image: CGImage?, sigma: Double, noise: Double = 0) -> CGImage? {
        guard let image else { return nil }
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        guard let blurred = CIContext().createCGImage(output, from: input.extent, format: .RGBA8,
                                                      colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        guard noise > 0, let context = bitmap(width: image.width, height: image.height) else { return blurred }
        context.draw(blurred, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        addNoise(context, amount: noise)
        return context.makeImage()
    }

    static func rgba(_ image: CGImage) -> [UInt8]? {
        guard let context = bitmap(width: image.width, height: image.height, clear: true) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                         count: image.width * image.height * 4))
    }

    private static func bitmap(width: Int, height: Int, clear: Bool = false) -> CGContext? {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if clear { context?.clear(CGRect(x: 0, y: 0, width: width, height: height)) }
        return context
    }

    /// Gaussian luminance noise of standard deviation `amount` (0...1), seeded.
    private static func addNoise(_ context: CGContext, amount: Double) {
        guard let data = context.data else { return }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        for pixel in 0..<(context.width * context.height) {
            let gaussian = sqrt(-2 * log(max(uniform(), 1e-12))) * cos(2 * .pi * uniform())
            let delta = gaussian * amount * 255
            for channel in 0..<3 {
                let index = pixel * 4 + channel
                bytes[index] = UInt8(max(0, min(255, Double(bytes[index]) + delta)))
            }
        }
    }
}
