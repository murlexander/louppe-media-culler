// Measures on this Mac how well stacking and receipt detection match the test library's known
// scenes, with Vision's feature print and with the plain one simulators use. Usage: calibrate <seed folder>
import Foundation
import ImageIO
import Vision

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
struct Entry: Decodable { let name, scene, kind: String }
let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))

struct Seen { var photo: Photo; var entry: Entry; var plain: [Float]; var two: [Float]; var receipt: Bool; var prices: Int }
nonisolated(unsafe) var seen = [Seen?](repeating: nil, count: entries.count)
let lock = NSLock()

func thumbnail(_ source: CGImageSource, _ size: Int) -> CGImage {
    CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)!
}

func featurePrint(_ image: CGImage) -> [Float] {
    let request = VNGenerateImageFeaturePrintRequest()
    request.revision = VNGenerateImageFeaturePrintRequestRevision2
    try! VNImageRequestHandler(cgImage: image).perform([request])
    return request.results!.first!.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

let started = Date()
DispatchQueue.concurrentPerform(iterations: entries.count) { index in
    autoreleasepool {
        let entry = entries[index]
        let url = ["jpg", "png"].map { folder.appendingPathComponent("\(entry.name).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }!
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let exif = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any])[kCGImagePropertyExifDictionary] as! [CFString: Any]
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy:MM:dd HH:mm:ss.SSS"
        let sub = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String ?? "0"
        let date = formatter.date(from: (exif[kCGImagePropertyExifDateTimeOriginal] as! String) + "." + sub)!
        // The size PictureReader asks Photos for.
        let image = thumbnail(source, 1200)
        let receipt = ReceiptFinder.look(at: image)
        let result = Seen(photo: Photo(id: entry.name, date: date), entry: entry, plain: PlainPrint.make(image)!, two: featurePrint(image),
                          receipt: receipt.isReceipt, prices: receipt.prices)
        lock.lock(); seen[index] = result; lock.unlock()
    }
}
print("read \(entries.count) in \(Int(Date().timeIntervalSince(started))) s")
let all = seen.compactMap { $0 }.sorted { $0.photo.date < $1.photo.date }
for item in all where item.receipt != (item.entry.kind == "receipt") { print("receipt wrong: \(item.entry.name) \(item.entry.kind) prices \(item.prices)") }

let camera = all.filter { $0.entry.kind == "camera" }
let scene = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, $0.entry.scene) })
for (name, print, limits) in [("plain", \Seen.plain, stride(from: Float(0.1), through: 0.5, by: 0.025)), ("Vision", \Seen.two, stride(from: Float(0.3), through: 0.9, by: 0.05))] {
    let readings = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, PhotoReading(kind: .camera, print: $0[keyPath: print])) })
    for limit in limits {
        var stacker = Stacker(); stacker.similarity = limit
        let stacks = stacker.stacks(camera.map(\.photo), readings: readings)
        // Pairs that belong together, and pairs that were put together.
        func pairs(_ groups: [[String]]) -> Int { groups.reduce(0) { $0 + $1.count * ($1.count - 1) / 2 } }
        let truth = pairs(Dictionary(grouping: camera.map(\.photo.id), by: { scene[$0]! }).values.map { $0 })
        let made = pairs(stacks.map { $0.photos.map(\.id) })
        let right = stacks.reduce(0) { total, stack in total + pairs(Dictionary(grouping: stack.photos.map(\.id), by: { scene[$0]! }).values.map { $0 }) }
        Swift.print(String(format: "%@ limit %5.2f  stacks %3d (scenes %d)  precision %.3f  recall %.3f", name, limit, stacks.count, Set(scene.values).count, Double(right) / Double(max(made, 1)), Double(right) / Double(truth)))
    }
}
