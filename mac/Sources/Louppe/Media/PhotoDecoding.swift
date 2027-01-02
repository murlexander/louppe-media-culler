import Accelerate
import AppKit
import AVFoundation
import ImageIO
import MetalPerformanceShaders
import os
import VideoToolbox

/// Pixels from a file: ImageIO, the JPEG decoder, the GPU and a video's first frame.
extension ImagePipeline {
    struct FitDecode {
        let image: CGImage
        var isInSurface = false
    }

    /// The same pixels, in the same color space, in a surface the window
    /// server color-matches itself. Core Animation converts any other bitmap on
    /// the CPU at first show, while the main thread waits: 14-75 ms at Fit size.
    /// nil keeps the decoded bitmap: gray, more than 8 bits, or transparent.
    static func surfaceBacked(_ image: CGImage) -> CGImage? {
        guard image.bitsPerComponent == 8, let space = image.colorSpace, space.model == .rgb else { return nil }
        guard let buffer = JPEGDecoder.surface(width: image.width, height: image.height),
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        let copied = {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
            if !reorder(image, into: base, rowBytes: rowBytes) {
                guard let context = CGContext(
                    data: base, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: rowBytes, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) else { return false }
                context.setBlendMode(.copy)
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            switch image.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return true
            default:
                // JPEG XL always reports alpha, so look for some.
                return (0..<image.height).allSatisfy { row in
                    let pixels = UnsafeBufferPointer(
                        start: (base + row * rowBytes).assumingMemoryBound(to: UInt32.self), count: image.width)
                    return pixels.reduce(UInt32.max, &) >= 0xFF00_0000
                }
            }
        }()
        return copied ? Self.image(of: buffer, space: space) : nil
    }

    private static func image(of surface: CVPixelBuffer, space: CGColorSpace) -> CGImage? {
        CVBufferSetAttachment(surface, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        var result: CGImage?
        VTCreateCGImageFromCVPixelBuffer(surface, options: nil, imageOut: &result)
        return result
    }

    /// Made once, by the first decode lane that needs it. Nil where the GPU can't
    /// read the decoder's memory.
    private static let shrinker: (device: any MTLDevice, queue: any MTLCommandQueue)? = {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, MPSSupportsMTLDevice(device),
              let queue = device.makeCommandQueue() else { return nil }
        return (device, queue)
    }()

    /// Set once the system's decoder lays pixels out in another way than the GPU reads here,
    /// as an older macOS may, so that only one photo is decoded twice.
    private static let unreadableLayout = OSAllocatedUnfairLock(initialState: false)

    /// The Fit preview of a JPEG that no decoder scale brings near 4,096 pixels: decoded
    /// at its own size and shrunk on the GPU, straight into the surface the window shows.
    /// ImageIO shrinks on one core, which takes longer than the decode. From 8,192 pixels
    /// up it halves the photo while decoding, so those stay with it, as does anything unusual.
    private static func shrunkFit(_ source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetType(source) as String? == "public.jpeg", !unreadableLayout.withLock({ $0 }), let (device, queue) = shrinker,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
              props[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelRGB as String,
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              case let scale = fullPixelSize / CGFloat(max(width, height)), scale < 1, scale > 0.5,
              // ImageIO also stretches a scan whose pixels aren't square.
              props[kCGImagePropertyDPIWidth] as? Double == props[kCGImagePropertyDPIHeight] as? Double,
              // A mirrored photo is unusual.
              let turn = [1: kRotate0DegreesClockwise, 3: kRotate180DegreesClockwise, 6: kRotate90DegreesClockwise, 8: kRotate270DegreesClockwise][
                props[kCGImagePropertyOrientation] as? Int ?? 1],
              // Metal's objects hold the large bitmap until their pool ends.
              let (photo, space) = autoreleasepool(invoking: { shrunk(source, width: width, height: height, scale: scale, device: device, queue: queue) })
        else { return nil }
        return (turn == 0 ? photo : turned(photo, by: turn)).flatMap { image(of: $0, space: space) }
    }

    private static func shrunk(_ source: CGImageSource, width: Int, height: Int, scale: CGFloat,
                               device: any MTLDevice, queue: any MTLCommandQueue) -> (CVPixelBuffer, CGColorSpace)? {
        // Asked for as a thumbnail of its own size, a photo comes in memory that the GPU can read where it is.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(width, height)] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), image.width == width, image.height == height else { return nil }
        guard image.bitsPerPixel == 32, image.alphaInfo == .noneSkipFirst, image.byteOrderInfo == .orderDefault else {
            unreadableLayout.withLock { $0 = true }
            return nil
        }
        guard let space = image.colorSpace, let pixels = image.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels),
              CFDataGetLength(pixels) >= image.bytesPerRow * height,
              let shrunk = JPEGDecoder.surface(width: Int((CGFloat(width) * scale).rounded()), height: Int((CGFloat(height) * scale).rounded())),
              let target = CVPixelBufferGetIOSurface(shrunk)?.takeUnretainedValue() else { return nil }
        // Metal takes whole pages. The photo starts a little into its first one.
        let page = Int(getpagesize()), start = Int(bitPattern: bytes) % page
        let length = (start + image.bytesPerRow * height + page - 1) / page * page
        let inputLayout = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        inputLayout.storageMode = .shared
        // The bytes are a skipped one, red, green and blue.
        inputLayout.swizzle = MTLTextureSwizzleChannels(red: .green, green: .blue, blue: .alpha, alpha: .one)
        let outputLayout = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: CVPixelBufferGetWidth(shrunk), height: CVPixelBufferGetHeight(shrunk), mipmapped: false)
        outputLayout.usage = [.shaderRead, .shaderWrite]
        let alignment = device.minimumLinearTextureAlignment(for: .rgba8Unorm)
        guard start % alignment == 0, image.bytesPerRow % alignment == 0,
              let input = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes - start), length: length, options: .storageModeShared, deallocator: nil)?
                .makeTexture(descriptor: inputLayout, offset: start, bytesPerRow: image.bytesPerRow),
              let output = device.makeTexture(descriptor: outputLayout, iosurface: target, plane: 0),
              let commands = queue.makeCommandBuffer() else { return nil }
        let scaler = MPSImageLanczosScale(device: device)
        // Otherwise the edges fade out.
        scaler.edgeMode = .clamp
        // The scaler's working copy is larger than the photo and outlives it. In strips it is an eighth of that.
        let strips = 8
        for strip in 0..<strips {
            let top = output.height * strip / strips, bottom = output.height * (strip + 1) / strips
            scaler.clipRect = MTLRegionMake2D(0, top, output.width, bottom - top)
            // It counts a strip's rows from the strip's own top.
            var transform = MPSScaleTransform(scaleX: Double(output.width) / Double(width), scaleY: Double(output.height) / Double(height),
                                              translateX: 0, translateY: Double(-top))
            withUnsafePointer(to: &transform) { scaler.scaleTransform = $0 }
            scaler.encode(commandBuffer: commands, sourceTexture: input, destinationTexture: output)
        }
        commands.commit()
        withExtendedLifetime((image, pixels)) { commands.waitUntilCompleted() }
        return commands.status == .completed ? (shrunk, space) : nil
    }

    private static func turned(_ photo: CVPixelBuffer, by turn: Int) -> CVPixelBuffer? {
        let isQuarter = turn != kRotate180DegreesClockwise
        let width = CVPixelBufferGetWidth(photo), height = CVPixelBufferGetHeight(photo)
        guard let result = JPEGDecoder.surface(width: isQuarter ? height : width, height: isQuarter ? width : height),
              CVPixelBufferLockBaseAddress(photo, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(photo, .readOnly) }
        guard CVPixelBufferLockBaseAddress(result, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        func pixels(_ buffer: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer), height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                          width: vImagePixelCount(CVPixelBufferGetWidth(buffer)), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        }
        var source = pixels(photo), target = pixels(result)
        return vImageRotate90_ARGB8888(&source, &target, UInt8(turn), [0, 0, 0, 255], vImage_Flags(kvImageDoNotTile)) == kvImageNoError ? result : nil
    }

    /// Decoded photos only need their bytes in another order: a third of the
    /// time Core Graphics takes to draw them. False for any other layout.
    private static func reorder(_ image: CGImage, into base: UnsafeMutableRawPointer, rowBytes: Int) -> Bool {
        guard image.bitsPerPixel == 32, image.decode == nil else { return false }
        let little = image.byteOrderInfo == .order32Little
        guard little || image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big else { return false }
        // Where blue, green, red and alpha sit in the source pixel.
        let order: [UInt8]
        switch image.alphaInfo {
        case .last, .premultipliedLast, .noneSkipLast: order = little ? [1, 2, 3, 0] : [2, 1, 0, 3]
        case .first, .premultipliedFirst, .noneSkipFirst: order = little ? [0, 1, 2, 3] : [3, 2, 1, 0]
        default: return false
        }
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return false }
        let hasAlpha = image.alphaInfo != .noneSkipFirst && image.alphaInfo != .noneSkipLast
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(image.height),
                                   width: vImagePixelCount(image.width), rowBytes: image.bytesPerRow)
        var target = vImage_Buffer(data: base, height: source.height, width: source.width, rowBytes: rowBytes)
        // Mask 1 writes 255 over the alpha of an image without one. On this
        // lane only: spread over all cores it ends 3 ms sooner but takes
        // three times the CPU.
        return vImagePermuteChannelsWithMaskedInsert_ARGB8888(
            &source, &target, order, hasAlpha ? 0 : 1, [0, 0, 0, 255], vImage_Flags(kvImageDoNotTile)) == kvImageNoError
    }

    /// Exact first displayable movie frame. This runs on the existing bounded
    /// thumbnail queue, never the main actor, and shares image thumbnails'
    /// memory/disk caching and request coalescing.
    func decodeFirstVideoFrame(url: URL, maxPixel: CGFloat) -> CGImage? {
        let asset = CameraFolder.asset(url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let generated = OSAllocatedUnfairLock<CGImage?>(uncheckedState: nil)
        let semaphore = DispatchSemaphore(value: 0)
        generator.generateCGImageAsynchronously(for: .zero) { image, _, _ in
            generated.withLockUnchecked { $0 = image }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 15) == .success else {
            generator.cancelAllCGImageGeneration()
            return nil
        }
        return generated.withLockUnchecked { $0 }
    }

    /// ImageIO decode. For RAW files this pulls the embedded preview rather than
    /// doing a full demosaic, which is what keeps the app fast.
    ///
    /// Many JPEGs carry a tiny embedded thumbnail (~160px). Asking ImageIO to
    /// reuse it would return that tiny image upscaled — visibly pixelated. So:
    /// try the fast embedded path first, and if the result is much smaller than
    /// what we asked for, fall back to a real decode of the full image.
    static func decodeImage(url: URL, maxPixel: CGFloat) -> CGImage? {
        CameraFolder.read(url, .preview) { file in
            if file.isWhole, let jpeg = jpeg(in: file.url, covering: maxPixel) {
                // Similar-photo hashes ask for less than a tile. Other pixels would change their groups.
                if maxPixel >= thumbPixelSize, jpeg.data.count >= hardwareTileByteFloor, let image = hardwareDecode(jpeg, longEdge: { _ in maxPixel }) { return image }
                if jpeg.isNikonPreview, let image = decodeImage(
                    source: jpeg.source, isWhole: true, pixelSize: storedPixelSize(of: jpeg.source), maxPixel: maxPixel) { return image }
            }
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions as CFDictionary) else {
                return nil
            }
            return decodeImage(source: source, isWhole: file.isWhole, pixelSize: storedPixelSize(of: source), maxPixel: maxPixel)
        }
    }

    static var sourceOptions: [CFString: Any] { [kCGImageSourceShouldCache: false] }

    /// ImageIO makes a tile of a smaller JPEG sooner: it decodes that at an eighth of its size.
    private static let hardwareTileByteFloor = 400_000

    /// A JPEG in memory: a whole file, or the camera's own preview from a RAW.
    private struct JPEG {
        let data: Data
        let source: CGImageSource
        var isNikonPreview = false
        /// How the photo is turned, when the JPEG itself isn't what ImageIO asks.
        var orientation: Int?

        init?(_ data: Data) {
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
            (self.data, self.source) = (data, source)
        }
    }

    /// Nil when ImageIO has to read the file itself.
    private static func jpeg(in url: URL, covering maxPixel: CGFloat) -> JPEG? {
        switch url.pathExtension.lowercased() {
        case "nef": return nikonPreview(in: url, covering: maxPixel)
        case "raf":
            guard JPEGDecoder.shared != nil, maxPixel >= thumbPixelSize,
                  let data = CameraFileLayout.rafPreview(in: url), let frame = JPEGDecoder.Frame(data),
                  // As in `decodeImage`: a smaller preview gives way to the RAW itself.
                  CGFloat(max(frame.width, frame.height)) >= min(maxPixel, fullPixelSize) * 0.9,
                  // The turn from the preview's own Exif: ImageIO would open the system's RAW engine for it.
                  let turn = ShortJPEGHeader.turn(ofPreview: data) ?? MetadataExtractor.fullProperties(of: url).map({ $0[kCGImagePropertyOrientation] as? Int ?? 1 })
            else { return nil }
            var preview = JPEG(data)
            preview?.orientation = turn
            return preview
        case "jpg", "jpeg":
            guard JPEGDecoder.shared != nil, maxPixel >= thumbPixelSize, let file = try? FileHandle(forReadingFrom: url),
                  let size = try? file.seekToEnd(), maxPixel >= fullPixelSize || size >= hardwareTileByteFloor,
                  (try? file.seek(toOffset: 0)) != nil, let start = try? file.read(upToCount: 1 << 17),
                  !carriesPicture(start, covering: maxPixel) else { return nil }
            return (try? Data(contentsOf: url)).flatMap(JPEG.init)
        default: return nil
        }
    }

    /// A phone puts a picture as large as a tile in the photo's Exif block. ImageIO shows that one, sooner than any decode.
    private static func carriesPicture(_ start: Data, covering maxPixel: CGFloat) -> Bool {
        guard let at = start.dropFirst(2).range(of: Data([0xff, 0xd8, 0xff]))?.lowerBound,
              let size = JPEG(Data(start[at...])).flatMap({ storedPixelSize(of: $0.source) }) else { return false }
        return max(size.width, size.height) >= maxPixel * 0.9
    }

    /// `jpeg` through the Mac's JPEG decoder, upright, in the size and color space ImageIO gives it. Nil for anything unusual.
    private static func hardwareDecode(_ jpeg: JPEG, longEdge: (CGSize) -> CGFloat) -> CGImage? {
        guard let decoder = JPEGDecoder.shared, let frame = JPEGDecoder.Frame(jpeg.data),
              case let longEdge = longEdge(CGSize(width: frame.width, height: frame.height)),
              // The decoder halves the color of a 4:4:4 photo, which shows when the photo itself isn't halved.
              frame.sampling != 0x11 || 2 * longEdge <= CGFloat(max(frame.width, frame.height)),
              let props = CGImageSourceCopyPropertiesAtIndex(jpeg.source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
              // ImageIO also stretches a scan whose pixels aren't square.
              props[kCGImagePropertyDPIWidth] as? Double == props[kCGImagePropertyDPIHeight] as? Double,
              let space = CGImageSourceCreateImageAtIndex(jpeg.source, 0, sourceOptions as CFDictionary)?.colorSpace, space.model == .rgb,
              // ImageIO calls the preview in a RAF sRGB, also when the camera was set to Adobe RGB.
              jpeg.orientation == nil || space.name == CGColorSpace.sRGB,
              let photo = decoder.picture(jpeg.data, frame: frame, orientation: jpeg.orientation ?? props[kCGImagePropertyOrientation] as? Int ?? 1,
                                          longEdge: longEdge) else { return nil }
        return image(of: photo, space: space)
    }

    /// The smallest JPEG in a Nikon RAW that covers the request. ImageIO finds the camera's
    /// pictures too, but through the system's RAW engine, which takes several times as long.
    /// Nil for anything unusual: ImageIO then reads the file itself.
    private static func nikonPreview(in url: URL, covering maxPixel: CGFloat) -> JPEG? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ range: Range<Int64>) throws -> Data {
            try file.seek(toOffset: UInt64(range.lowerBound))
            return try file.read(upToCount: range.count) ?? Data()
        }
        return try? withoutActuallyEscaping(read) { read in
            guard let previews = try CameraFileLayout.nikonPreviews(size: Int64(file.seekToEnd()), read: read) else { return nil }
            for range in previews.jpegs {
                // The header, which tells the size, is under a kilobyte.
                guard let size = try JPEG(read(range.prefix(4096))).flatMap({ storedPixelSize(of: $0.source) }), max(size.width, size.height) >= maxPixel,
                      abs(size.width / size.height / previews.shape - 1) < 0.02 else { continue }
                let jpeg = try read(range)
                guard jpeg.count == range.count, jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]) else { return nil }
                // Only the RAW says how the photo is turned, so the JPEG gets an Exif block that does.
                let exif = [0xff, 0xd8, 0xff, 0xe1, 0, 34] + Array("Exif\0\0MM\0*".utf8)
                    + [0, 0, 0, 8, 0, 1, 1, 0x12, 0, 3, 0, 0, 0, 1, 0, previews.turn, 0, 0, 0, 0, 0, 0]
                var preview = JPEG(Data(exif) + jpeg.dropFirst(2))
                preview?.isNikonPreview = true
                return preview
            }
            return nil
        }
    }

    private static func storedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let props = RAWEngine.properties(of: source, sourceOptions as CFDictionary),
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }

    /// Fit preview decode. `.bounded` is the original 4,096-pixel request;
    /// the other cases request a size ImageIO produces without resampling.
    static func decodeFitImage(url: URL, sizing: FitDecodeSizing) -> CGImage? {
        CameraFolder.read(url, .preview) { decodeFit($0, sizing: sizing)?.image }
    }

    static func decodeFit(_ file: CameraFolder.Readable, sizing: FitDecodeSizing) -> FitDecode? {
        if file.isWhole, let jpeg = jpeg(in: file.url, covering: fullPixelSize) {
            let image = hardwareDecode(jpeg) { size in
                switch sizing {
                case .bounded: fullPixelSize
                case .embeddedPreview: fitOutputPixelBound
                case .exactScale(let coverage): exactScalePixelSize(orientedSize: size, coverage: coverage)
                }
            }
            if let image = image ?? (jpeg.isNikonPreview ? shrunkFit(jpeg.source) : nil) { return FitDecode(image: image, isInSurface: true) }
            if jpeg.isNikonPreview, let image = decodeImage(
                source: jpeg.source, isWhole: true, pixelSize: storedPixelSize(of: jpeg.source), maxPixel: fullPixelSize) {
                return FitDecode(image: image)
            }
        }
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let pixelSize = storedPixelSize(of: source)
        var request = fullPixelSize, embedded: CGFloat?
        switch sizing {
        case .bounded: break
        // A camera preview up to the hard bound returns as stored; the
        // undersized check and full fallback still use the usual bound.
        case .embeddedPreview: embedded = fitOutputPixelBound
        case .exactScale(let coverage):
            if let pixelSize { request = exactScalePixelSize(orientedSize: pixelSize, coverage: coverage) }
        }
        if file.isWhole, embedded == nil, request == fullPixelSize, let image = shrunkFit(source) {
            return FitDecode(image: image, isInSurface: true)
        }
        return decodeImage(source: source, isWhole: file.isWhole, pixelSize: pixelSize, maxPixel: request,
                           embeddedMaxPixel: embedded, embeddedAcceptancePixelSize: fullPixelSize).map { FitDecode(image: $0) }
    }

    /// The smallest JPEG decoder scale (1/8, 1/4, 1/2) whose output still
    /// covers the photo fitted to `coverage` and the 3,840-pixel custom-zoom
    /// floor, else native size within the
    /// hard bound, else the original bounded request. Never more than
    /// `fitOutputPixelBound` pixels on the long edge.
    static func exactScalePixelSize(orientedSize: CGSize, coverage: CGSize) -> CGFloat {
        let long = max(orientedSize.width, orientedSize.height)
        guard long > fullPixelSize, orientedSize.width > 0, orientedSize.height > 0,
              coverage.width > 0, coverage.height > 0 else { return fullPixelSize }
        let fitted = min(1, coverage.width / orientedSize.width, coverage.height / orientedSize.height)
        // Keep enough detail for custom zoom below 100%, even on small displays.
        let required = max(min(long, 3840), min(fullPixelSize, (long * fitted).rounded(.up)))
        for divisor: CGFloat in [8, 4, 2] {
            // libjpeg rounds scaled dimensions up.
            let scaled = (long / divisor).rounded(.up)
            if scaled >= required && scaled <= fitOutputPixelBound { return scaled }
        }
        return long <= fitOutputPixelBound ? long : fullPixelSize
    }

    /// Nil for part of a camera's file whose preview is too small: the real image isn't there yet.
    private static func decodeImage(
        source: CGImageSource,
        isWhole: Bool,
        pixelSize: CGSize?,
        maxPixel: CGFloat,
        embeddedMaxPixel: CGFloat? = nil,
        embeddedAcceptancePixelSize: CGFloat? = nil
    ) -> CGImage? {
        // Exact-scale Fit requests must not lower the embedded-preview
        // acceptance threshold. The fallback still decodes at the exact scale.
        var target = max(maxPixel, embeddedAcceptancePixelSize ?? maxPixel)
        if let pixelSize {
            target = min(target, max(pixelSize.width, pixelSize.height))
        }

        let fastOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: embeddedMaxPixel ?? maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let fast = CGImageSourceCreateThumbnailAtIndex(source, 0, fastOptions as CFDictionary)
        if let fast, CGFloat(max(fast.width, fast.height)) >= target * 0.9 {
            return fast
        }
        guard isWhole else { return nil }

        // Embedded preview was too small — decode the real image at full quality.
        let fullOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, fullOptions as CFDictionary) ?? fast
    }
}
