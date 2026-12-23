// Measures on this Mac how well stacking and receipt detection match the test library's known
// scenes, for both feature print revisions. Usage: calibrate <seed folder>
import Foundation
import ImageIO
import Vision

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
struct Entry: Decodable { let name, scene, kind: String }
let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))

struct Seen { var photo: Photo; var entry: Entry; var one: [Float]; var two: [Float]; var receipt: Bool; var lines: Int; var labels: [String: Float] }
nonisolated(unsafe) var seen = [Seen?](repeating: nil, count: entries.count)
let lock = NSLock()

func thumbnail(_ source: CGImageSource, _ size: Int) -> CGImage {
    CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)!
}

func featurePrint(_ image: CGImage, _ revision: Int) -> [Float] {
    let request = VNGenerateImageFeaturePrintRequest()
    request.revision = revision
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
        let small = thumbnail(source, 480)
        let classify = VNClassifyImageRequest()
        try! VNImageRequestHandler(cgImage: small).perform([classify])
        let receipt = ReceiptFinder.look(at: thumbnail(source, 1200))
        let result = Seen(photo: Photo(id: entry.name, date: date), entry: entry, one: featurePrint(small, 1), two: featurePrint(small, 2),
                          receipt: receipt.isReceipt, lines: receipt.prices,
                          labels: Dictionary(classify.results!.map { ($0.identifier, $0.confidence) }, uniquingKeysWith: max))
        lock.lock(); seen[index] = result; lock.unlock()
    }
}
print("read \(entries.count) in \(Int(Date().timeIntervalSince(started))) s")
let all = seen.compactMap { $0 }.sorted { $0.photo.date < $1.photo.date }
for item in all where item.receipt != (item.entry.kind == "receipt") { print("receipt wrong: \(item.entry.name) \(item.entry.kind) prices \(item.lines)") }
print("receipt labels:", all.filter { $0.entry.kind == "receipt" }.map { String(format: "%.2f/%.2f", $0.labels["receipt"] ?? 0, $0.labels["document"] ?? 0) })

let camera = all.filter { $0.entry.kind == "camera" }
let scene = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, $0.entry.scene) })
for (name, print, limits) in [("revision 1", \Seen.one, stride(from: Float(8), through: 20, by: 1)), ("revision 2", \Seen.two, stride(from: Float(0.3), through: 0.9, by: 0.05))] {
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
