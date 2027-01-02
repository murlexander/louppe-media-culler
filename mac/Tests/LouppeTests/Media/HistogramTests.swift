import AppKit
import XCTest
@testable import Louppe

final class HistogramTests: XCTestCase {
    func testAnalysisUsesTheSharedNearBlackAndNearWhiteRanges() throws {
        let image = try makeImage([
            (0, 0, 0),
            (5, 5, 5),
            (128, 128, 128),
            (250, 250, 250),
            (255, 255, 255),
        ])
        let analysis = try XCTUnwrap(
            ClippingWarningProcessor.analyze(image)
        )

        XCTAssertEqual(analysis.sampleCount, 5)
        XCTAssertEqual(analysis.bins[0], 1)
        XCTAssertEqual(analysis.bins[5], 1)
        XCTAssertEqual(analysis.bins[128], 1)
        XCTAssertEqual(analysis.bins[250], 1)
        XCTAssertEqual(analysis.bins[255], 1)
        XCTAssertEqual(analysis.shadowCount, 2)
        XCTAssertEqual(analysis.highlightCount, 2)
        XCTAssertEqual(analysis.shadowPercentage, 40, accuracy: 0.001)
        XCTAssertEqual(analysis.highlightPercentage, 40, accuracy: 0.001)
    }

    func testTranslucentPremultipliedColorsUseStraightLuminanceAndValidOverlay() throws {
        let alphas: [UInt8] = [0, 3, 128, 255]
        let values = alphas.flatMap { alpha in
            [(UInt8(0), UInt8(0), UInt8(0), alpha),
             (alpha, alpha, alpha, alpha),
             (alpha / 2, alpha / 2, alpha / 2, alpha)]
        }
        let image = try makeImage(values)
        let histogram = try XCTUnwrap(ClippingWarningProcessor.analyze(image))
        XCTAssertEqual(histogram.sampleCount, 9)
        XCTAssertEqual(histogram.shadowCount, 3)
        XCTAssertEqual(histogram.highlightCount, 3,
                       "even 3/255-opacity white must remain a highlight")
        let overlay = try XCTUnwrap(ClippingWarningProcessor.overlay(on: image))
        let data = try XCTUnwrap(overlay.dataProvider?.data)
        let bytes = [UInt8](data as Data)
        for (index, original) in values.enumerated() {
            let offset = index * 4
            XCTAssertEqual(bytes[offset + 3], original.3)
            XCTAssertLessThanOrEqual(bytes[offset], original.3)
            XCTAssertLessThanOrEqual(bytes[offset + 1], original.3)
            XCTAssertLessThanOrEqual(bytes[offset + 2], original.3)
            if original.3 == 0 || index % 3 == 2 {
                XCTAssertEqual(Array(bytes[offset..<(offset + 4)]),
                               [original.0, original.1, original.2, original.3],
                               "transparent pixels and midtones stay unchanged")
            }
        }
    }

    func testRawProcessorUsesLinearClippingThresholdsAndBoundedBins() throws {
        let analysis = try XCTUnwrap(
            RawHistogramProcessor.analyze(
                rgba: [
                    0, 0, 0, 1,
                    0.001, 0.001, 0.001, 1,
                    0.5, 0.5, 0.5, 1,
                    0.995, 0.995, 0.995, 1,
                    1.2, 1.2, 1.2, 1,
                    .nan, 0, 0, 1,
                    0, 0, 0, 0,
                ],
                width: 7,
                height: 1
            )
        )

        XCTAssertEqual(analysis.sampleCount, 5)
        XCTAssertEqual(analysis.shadowCount, 2)
        XCTAssertEqual(analysis.highlightCount, 2)
        XCTAssertEqual(analysis.bins[0], 2)
        XCTAssertEqual(analysis.bins[127], 1)
        XCTAssertEqual(analysis.bins[253], 1)
        XCTAssertEqual(analysis.bins[255], 1)
    }

    private func makeImage(
        _ pixels: [(UInt8, UInt8, UInt8)]
    ) throws -> CGImage {
        try makeImage(pixels.map { ($0.0, $0.1, $0.2, UInt8(255)) })
    }

    private func makeImage(
        _ pixels: [(UInt8, UInt8, UInt8, UInt8)]
    ) throws -> CGImage {
        let bytes = pixels.flatMap { [$0.0, $0.1, $0.2, $0.3] }
        let provider = try XCTUnwrap(
            CGDataProvider(data: Data(bytes) as CFData)
        )
        return try XCTUnwrap(
            CGImage(
                width: pixels.count,
                height: 1,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pixels.count * 4,
                space: CGColorSpace(
                    name: CGColorSpace.sRGB
                ) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                ),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private func pixels(
        in image: CGImage
    ) throws -> [(Int, Int, Int)] {
        var bytes = Array(
            repeating: UInt8(0),
            count: image.width * image.height * 4
        )
        let rendered = bytes.withUnsafeMutableBytes { rawBytes -> Bool in
            guard let address = rawBytes.baseAddress,
                  let context = CGContext(
                    data: address,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: CGColorSpace(
                        name: CGColorSpace.sRGB
                    ) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo:
                        CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return false }
            context.draw(
                image,
                in: CGRect(
                    x: 0,
                    y: 0,
                    width: image.width,
                    height: image.height
                )
            )
            return true
        }
        XCTAssertTrue(rendered)
        return stride(from: 0, to: bytes.count, by: 4).map {
            (Int(bytes[$0]), Int(bytes[$0 + 1]), Int(bytes[$0 + 2]))
        }
    }
}
