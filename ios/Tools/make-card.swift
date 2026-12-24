// Makes the folder of a test card, as a Fujifilm camera writes it: scenes of a few near-identical
// shots, most as RAF with JPEG, some alone, and one video. The RAFs have a real header and a real
// JPEG, and nothing where the sensor data would be. Pictures with people are left out.
// Usage: make-card <pictures> <output>
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fatalError("usage: make-card <pictures> <output>") }
let folder = URL(fileURLWithPath: arguments[2]).appendingPathComponent("DCIM/100_FUJI")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let names = ["55220854627", "55221759181", "55221919933", "55222161620", "55380216047", "55380221522", "55381160581", "55381343039", "55476057073", "55505415432", "55542634172", "55543772453", "55583449601", "55604062201", "55604265159"]
let context = CIContext(options: [.cacheIntermediates: false]), sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let pictures = names.compactMap { CIImage(contentsOf: URL(fileURLWithPath: arguments[1]).appendingPathComponent($0 + ".jpg")) }
guard !pictures.isEmpty else { fatalError("no known pictures in \(arguments[1])") }

/// The n-th frame of a scene strays a little from the first.
func render(_ picture: CIImage, _ frame: Int, _ size: CGSize) -> CGImage {
    let scale = max(size.width / picture.extent.width, size.height / picture.extent.height) * (1.06 + Double(frame) * 0.012)
    let large = picture.samplingLinear().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let x = (large.extent.width - size.width) / 2 + Double(frame * 7 % 5) * 9, y = (large.extent.height - size.height) / 2 + Double(frame * 3 % 4) * 8
    return context.createCGImage(large, from: CGRect(origin: CGPoint(x: large.extent.minX + x, y: large.extent.minY + y), size: size), format: .RGBA8, colorSpace: sRGB)!
}

let clock = DateFormatter()
clock.locale = Locale(identifier: "en_US_POSIX"); clock.timeZone = TimeZone(secondsFromGMT: 7200); clock.dateFormat = "yyyy:MM:dd HH:mm:ss"
var time = clock.date(from: "2026:12:04 09:12:00")!, number = 1001

func jpeg(_ image: CGImage) -> Data {
    let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, image, [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: clock.string(from: time), kCGImagePropertyExifSubsecTimeOriginal: String(format: "%02d", number % 100), kCGImagePropertyExifOffsetTimeOriginal: "+02:00"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T50"],
        kCGImageDestinationLossyCompressionQuality: 0.85, kCGImageDestinationEmbedThumbnail: true,
    ] as CFDictionary)
    guard CGImageDestinationFinalize(file) else { fatalError("no JPEG") }
    return data as Data
}

func raf(_ jpeg: Data) -> Data {
    var data = Data("FUJIFILMCCD-RAW 0201FF129506X-T50".utf8)
    data.append(Data(count: 84 - data.count))
    for value in [148, jpeg.count, 148 + jpeg.count, 0, 148 + jpeg.count, 2_000_000] { withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) } }
    data.append(Data(count: 148 - data.count))
    return data + jpeg + Data(count: 2_000_000)
}

func write(_ data: Data, _ type: String) throws {
    let place = folder.appendingPathComponent("DSCF\(number).\(type)")
    try data.write(to: place)
    try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: place.path)
}

for (scene, picture) in pictures.enumerated() {
    for frame in 0..<[4, 1, 3, 5, 2][scene % 5] {
        let data = jpeg(render(picture, frame, CGSize(width: 3000, height: 2000)))
        // Most are pairs. One scene is RAW only and one JPEG only.
        if scene != 4 { try write(raf(data), "RAF") }
        if scene != 6 { try write(data, "JPG") }
        number += 1
        time += 2
    }
    time += 900
}

let place = folder.appendingPathComponent("DSCF\(number).MOV"), size = CGSize(width: 1280, height: 720)
try? FileManager.default.removeItem(at: place)
let writer = try AVAssetWriter(outputURL: place, fileType: .mov)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
let made = AVMutableMetadataItem()
made.identifier = .quickTimeMetadataCreationDate; made.value = ISO8601DateFormatter().string(from: time) as NSString
writer.metadata = [made]
writer.add(input)
writer.startWriting(); writer.startSession(atSourceTime: .zero)
for frame in 0..<150 {
    while !input.isReadyForMoreMediaData { usleep(2000) }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, frames.pixelBufferPool!, &buffer)
    context.render(CIImage(cgImage: render(pictures[3], frame / 10, size)), to: buffer!)
    frames.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { fatalError("no video: \(String(describing: writer.error))") }
print("\(number - 1001) shots and 1 video in \(folder.path)")
