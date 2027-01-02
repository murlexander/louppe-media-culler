import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import XCTest
@testable import Louppe

/// Disposable photos and videos with made-up coordinates.
enum MapMedia {
    static func directory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("Louppe-Map-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func photo(_ folder: URL, _ name: String, type: UTType = .jpeg,
                      at place: (latitude: Double, longitude: Double)?, status: String? = nil,
                      second: Int = 0) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        var properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal:
                String(format: "2026:06:01 10:%02d:%02d", second / 60, second % 60)],
        ]
        if let place {
            var gps: [CFString: Any] = [
                kCGImagePropertyGPSLatitude: abs(place.latitude), kCGImagePropertyGPSLatitudeRef: place.latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(place.longitude), kCGImagePropertyGPSLongitudeRef: place.longitude < 0 ? "W" : "E",
            ]
            if let status { gps[kCGImagePropertyGPSStatus] = status }
            properties[kCGImagePropertyGPSDictionary] = gps
        }
        let url = folder.appendingPathComponent(name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    static func movie(_ folder: URL, _ name: String, type: AVFileType = .mov, iso6709: String?) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        // In software: another app can block the Mac's one hardware encoder for minutes.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120,
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 120])
        if let iso6709 {
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeMetadataLocationISO6709
            item.value = iso6709 as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            writer.metadata = [item]
        }
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<3 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    /// Adds a box at the end of the movie header, as phones write it. The
    /// header is the last box, so no sample moves.
    static func appendUserData(_ box: [UInt8], to url: URL) throws {
        var data = try Data(contentsOf: url)
        var offset = 0
        while offset + 8 <= data.count {
            let size = data[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
            if data[(offset + 4)..<(offset + 8)].elementsEqual("moov".utf8) {
                XCTAssertEqual(offset + size, data.count, "The header is last")
                let grown = size + box.count
                for byte in 0..<4 { data[offset + byte] = UInt8(truncatingIfNeeded: grown >> ((3 - byte) * 8)) }
                data.append(contentsOf: box)
                return try data.write(to: url)
            }
            offset += size == 1 ? data[(offset + 8)..<(offset + 16)].reduce(0) { $0 << 8 | Int($1) } : size
        }
        XCTFail("No movie header")
    }

    /// An item that exists only in memory.
    static func item(_ name: String, at place: (latitude: Double, longitude: Double)?) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: name, url: URL(fileURLWithPath: "/nonexistent/\(name)"), captureDate: nil, cameraModel: nil,
            lensModel: nil, fileSize: 1,
            location: place.map { PhotoGPSCoordinate(latitude: $0.latitude, longitude: $0.longitude) }))
    }
}

/// A borderless window that AppKit can never move onto a display.
@MainActor
final class MapTestWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    static func mount(_ content: NSView, size: CGSize = CGSize(width: 900, height: 600)) -> MapTestWindow {
        _ = NSApplication.shared
        let window = MapTestWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.setFrame(CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), display: false)
        window.orderBack(nil)
        XCTAssertTrue(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        XCTAssertFalse(NSApp.isActive)
        return window
    }

    /// Five seconds after a window nobody can see got its content, MapKit stops
    /// gliding and placing pins in it. This gives it another five.
    func wake() {
        let content = contentView
        contentView = nil
        contentView = content
    }
}

/// The real worker runs; only macOS Trash is a temporary folder.
final class FolderTrashFileManager: FileManager, @unchecked Sendable {
    private let trash: URL
    init(trash: URL) { self.trash = trash; super.init() }
    override func trashItem(at url: URL, resultingItemURL result: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        let destination = trash.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        result?.pointee = destination as NSURL
    }
}
