import CoreGraphics
import Foundation
import MetalPerformanceShaders
import OSLog
import VideoToolbox

/// Ordinary JPEGs through the Mac's own JPEG decoder and one pass on the GPU, straight into a surface.
/// ImageIO uses the same decoder, then shrinks and reorders the pixels on the CPU: ten times the work.
/// Every method answers nil for what this decoder can't do or hasn't been compared with; ImageIO decodes that.
final class JPEGDecoder: @unchecked Sendable {
    /// What the bytes must say before the decoder gets them. It answers with wrong colors and no error
    /// for a gray or an RGB-coded JPEG, so this lists what was compared, not what is known to fail.
    struct Frame: Equatable {
        let width: Int
        let height: Int
        /// The brightness part's sampling factors, across and down: 0x22, 0x21 or 0x11.
        let sampling: UInt8

        /// Nil unless `jpeg` is a baseline YCbCr photo of 8 bits, in one scan, with full, half or quarter color.
        init?(_ jpeg: Data) {
            let found: (Int, Int, UInt8)? = jpeg.withUnsafeBytes { bytes in
                func integer(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
                guard bytes.count > 4, integer(0) == 0xffd8 else { return nil }
                var position = 2, size: (Int, Int, UInt8)?
                for _ in 0..<512 {
                    guard position + 4 <= bytes.count, bytes[position] == 0xff else { return nil }
                    let marker = bytes[position + 1], length = integer(position + 2), body = position + 4
                    if marker == 0xff { position += 1; continue }
                    guard length >= 2, position + 2 + length <= bytes.count else { return nil }
                    switch marker {
                    case 0xc0:
                        // 8 bits, three parts named 1, 2 and 3: brightness at 2x2, 2x1 or 1x1, color at 1x1.
                        guard size == nil, length == 17, bytes[body] == 8, bytes[body + 5] == 3,
                              bytes[body + 6] == 1, [0x22, 0x21, 0x11].contains(bytes[body + 7]),
                              bytes[body + 9] == 2, bytes[body + 10] == 0x11, bytes[body + 12] == 3, bytes[body + 13] == 0x11,
                              // The GPU's pictures end at 16,384 pixels, and the scaler adds a margin. Metal ends the app beyond that.
                              16...12_288 ~= integer(body + 1), 16...12_288 ~= integer(body + 3) else { return nil }
                        size = (integer(body + 3), integer(body + 1), bytes[body + 7])
                    // Every other way to code a JPEG.
                    case 0xc1...0xc3, 0xc5...0xcb, 0xcd...0xcf, 0xd0...0xd9, 0xdc: return nil
                    // Adobe names the color coding: 1 is YCbCr.
                    case 0xee where length >= 14 && bytes[body..<body + 5].elementsEqual("Adobe".utf8):
                        guard bytes[body + 11] == 1 else { return nil }
                    case 0xda:
                        // All three parts in this one scan, whole.
                        return length == 12 && bytes[body] == 3 && bytes[body + 7..<body + 10].elementsEqual([0, 63, 0]) ? size : nil
                    default: break
                    }
                    position += 2 + length
                }
                return nil
            }
            guard let found else { return nil }
            (width, height, sampling) = found
        }
    }

    private static let state = OSAllocatedUnfairLock<(started: Bool, decoder: JPEGDecoder?)>(initialState: (false, nil))
    /// Nil until `warmUp` is done, and on a Mac without the decoder or a suitable GPU.
    static var shared: JPEGDecoder? { state.withLock { $0.decoder } }

    /// The first use in a process takes 0.1 to 0.4 s, so it happens beside the first photos, which ImageIO decodes.
    static func warmUp() {
        guard state.withLock({ defer { $0.started = true }; return !$0.started }) else { return }
        DispatchQueue.global(qos: .utility).async { prepare() }
    }

    static func prepare() {
        let decoder = JPEGDecoder()
        state.withLock { $0 = (true, decoder) }
    }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let convert: any MTLComputePipelineState

    private init?() {
        // Brightness is the shrunk picture's size already. JPEG puts color in the middle of the pixels it covers.
        // On an odd side the color plane reaches one pixel past the photo, so only `covered` of it is the photo's.
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void convert(texture2d<float> brightness [[texture(0)]], texture2d<float> color [[texture(1)]],
                            texture2d<float, access::write> photo [[texture(2)]], constant int4 &turn [[buffer(0)]],
                            constant float2 &covered [[buffer(1)]],
                            uint2 position [[thread_position_in_grid]]) {
            constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
            int2 size = int2(brightness.get_width(), brightness.get_height()), p = int2(position);
            int2 at = int2(p.x * turn.x + p.y * turn.y, p.x * turn.z + p.y * turn.w);
            at += select(int2(0), size - 1, int2(turn.x + turn.y, turn.z + turn.w) < 0);
            float y = brightness.read(uint2(at)).r;
            float2 c = color.sample(smooth, (float2(at) + 0.5) / float2(size) * covered).rg - 128.0 / 255.0;
            photo.write(float4(y + 1.402 * c.y, y - 0.344136 * c.x - 0.714136 * c.y, y + 1.772 * c.x, 1), position);
        }
        """
        // In software ImageIO is quicker, because it decodes at a fraction of the size.
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_JPEG), let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, MPSSupportsMTLDevice(device),
              let queue = device.makeCommandQueue(),
              let function = try? device.makeLibrary(source: source, options: nil).makeFunction(name: "convert"),
              let convert = try? device.makeComputePipelineState(function: function) else { return nil }
        (self.device, self.queue, self.convert) = (device, queue, convert)
        // Starts the system's decoder process.
        guard Self.session(width: 64, height: 64) != nil else { return nil }
    }

    /// `jpeg` upright, no longer than `longEdge`, as pixels in a surface. The color space is the caller's to attach.
    func picture(_ jpeg: Data, frame: Frame, orientation: Int, longEdge: CGFloat) -> CVPixelBuffer? {
        // What each step to the right and down in the upright photo is in the stored one.
        guard let turn = [1: SIMD4<Int32>(1, 0, 0, 1), 2: [-1, 0, 0, 1], 3: [-1, 0, 0, -1], 4: [1, 0, 0, -1],
                          5: [0, 1, 1, 0], 6: [0, 1, -1, 0], 7: [0, -1, -1, 0], 8: [0, -1, 1, 0]][orientation],
              let stored = decode(jpeg, frame) else { return nil }
        // Metal's objects hold the large picture until their pool ends.
        return autoreleasepool { shrink(stored, to: longEdge, turn: turn) }
    }

    private static func session(width: Int, height: Int) -> (VTDecompressionSession, CMVideoFormatDescription)? {
        var format: CMVideoFormatDescription?, session: VTDecompressionSession?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(width), height: Int32(height),
                                       extensions: nil, formatDescriptionOut: &format)
        // Its own BGRA stretches photos of an odd size.
        let pixels: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                       kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard let format, VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                       imageBufferAttributes: pixels as CFDictionary, outputCallback: nil,
                                                       decompressionSessionOut: &session) == noErr, let session else { return nil }
        return (session, format)
    }

    private func decode(_ jpeg: Data, _ frame: Frame) -> CVPixelBuffer? {
        guard let (session, format) = Self.session(width: frame.width, height: frame.height) else { return nil }
        defer { VTDecompressionSessionInvalidate(session) }
        let jpeg = jpeg as NSData
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, length = jpeg.length
        // Without the asynchronous flag, the handler has run when the decode call returns.
        nonisolated(unsafe) var picture: CVPixelBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: UnsafeMutableRawPointer(mutating: jpeg.bytes), blockLength: length,
                                           blockAllocator: kCFAllocatorNull, customBlockSource: nil, offsetToData: 0, dataLength: length,
                                           flags: 0, blockBufferOut: &block)
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                  sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample)
        guard let sample else { return nil }
        withExtendedLifetime(jpeg) {
            _ = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                if status == noErr { picture = image }
            }
        }
        guard let picture, CVPixelBufferGetWidth(picture) == frame.width, CVPixelBufferGetHeight(picture) == frame.height,
              CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return nil }
        return picture
    }

    private func shrink(_ stored: CVPixelBuffer, to longEdge: CGFloat, turn: SIMD4<Int32>) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(stored), height = CVPixelBufferGetHeight(stored)
        // ImageIO halves a photo while decoding when that still covers the request, and drops the odd pixel.
        // Its sizes count: a photo mustn't move when another decode of it takes this one's place.
        let divisor = CGFloat((max(width, height) + 1) / 2) >= longEdge ? 2 : 1, whole = (width / divisor, height / divisor)
        let scale = min(1, longEdge / CGFloat(max(whole.0, whole.1)))
        let small = (Int((CGFloat(whole.0) * scale).rounded()), Int((CGFloat(whole.1) * scale).rounded()))
        let photoSize = turn.x == 0 ? (small.1, small.0) : small
        guard let source = CVPixelBufferGetIOSurface(stored)?.takeUnretainedValue(), let photo = Self.surface(width: photoSize.0, height: photoSize.1),
              let target = CVPixelBufferGetIOSurface(photo)?.takeUnretainedValue(), let commands = queue.makeCommandBuffer() else { return nil }
        func texture(_ format: MTLPixelFormat, _ size: (Int, Int), _ usage: MTLTextureUsage, in surface: IOSurfaceRef? = nil, plane: Int = 0) -> (any MTLTexture)? {
            let layout = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.0, height: size.1, mipmapped: false)
            layout.usage = usage
            guard let surface else {
                layout.storageMode = .private
                return device.makeTexture(descriptor: layout)
            }
            return device.makeTexture(descriptor: layout, iosurface: surface, plane: plane)
        }
        func plane(_ index: Int, _ format: MTLPixelFormat) -> (any MTLTexture)? {
            let size = (CVPixelBufferGetWidthOfPlane(stored, index), CVPixelBufferGetHeightOfPlane(stored, index))
            guard let whole = texture(format, size, .shaderRead, in: source, plane: index), small.0 < size.0 else {
                return texture(format, size, .shaderRead, in: source, plane: index)
            }
            guard let result = texture(format, small, [.shaderRead, .shaderWrite]) else { return nil }
            let scaler = MPSImageLanczosScale(device: device)
            // Otherwise the edges fade out.
            scaler.edgeMode = .clamp
            scaler.encode(commandBuffer: commands, sourceTexture: whole, destinationTexture: result)
            return result
        }
        guard let brightness = plane(0, .r8Unorm), let color = plane(1, .rg8Unorm),
              let output = texture(.bgra8Unorm, photoSize, .shaderWrite, in: target),
              let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(convert)
        encoder.setTextures([brightness, color, output], range: 0..<3)
        var turn = turn
        encoder.setBytes(&turn, length: MemoryLayout.size(ofValue: turn), index: 0)
        var covered = SIMD2(Float(width) / Float(2 * CVPixelBufferGetWidthOfPlane(stored, 1)), Float(height) / Float(2 * CVPixelBufferGetHeightOfPlane(stored, 1)))
        encoder.setBytes(&covered, length: MemoryLayout.size(ofValue: covered), index: 1)
        let row = convert.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: photoSize.0, height: photoSize.1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: row, height: convert.maxTotalThreadsPerThreadgroup / row, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed ? photo : nil
    }

    static func surface(width: Int, height: Int) -> CVPixelBuffer? {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &created)
        return created
    }
}
