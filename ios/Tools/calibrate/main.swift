// Measures on this Mac how well stacking and receipt detection match the test library's known
// scenes, with Vision's feature print and with the plain one simulators use. With a folder of
// different pictures it also measures how often two subjects from one place would be joined.
// Usage: calibrate <seed folder> [pictures]
import Foundation
import ImageIO
import Vision

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
struct Entry: Decodable { let name, scene, kind: String }
let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))

struct Seen { var photo: Photo; var entry: Entry; var plain: [Float]; var two: [Float]; var receipt: Bool }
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
        let exif = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any])[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy:MM:dd HH:mm:ss.SSS"; formatter.timeZone = TimeZone(identifier: "Europe/Sofia")
        let sub = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String ?? "0"
        let taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap { formatter.date(from: $0 + "." + sub) }
        let date = try! taken ?? (FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date)
        // The size PictureReader asks Photos for.
        let image = thumbnail(source, 1200)
        let result = Seen(photo: Photo(id: entry.name, date: date), entry: entry, plain: PlainPrint.make(image)!, two: featurePrint(image),
                          receipt: ReceiptFinder.isReceipt(image))
        lock.lock(); seen[index] = result; lock.unlock()
    }
}
print("read \(entries.count) in \(Int(Date().timeIntervalSince(started))) s")
let all = seen.compactMap { $0 }.sorted { $0.photo.date < $1.photo.date }
for item in all where item.receipt != (item.entry.kind == "receipt") { print("receipt wrong: \(item.entry.name) \(item.entry.kind)") }

let camera = all.filter { $0.entry.kind == "camera" }
let scene = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, $0.entry.scene) })
// Pairs that belong together, and pairs that were put together.
func pairs(_ groups: [[String]]) -> Int { groups.reduce(0) { $0 + $1.count * ($1.count - 1) / 2 } }
let truth = pairs(Dictionary(grouping: camera.map(\.photo.id), by: { scene[$0]! }).values.map { $0 })
func measure(_ name: String, _ stacker: Stacker, _ readings: [String: PhotoReading]) -> String {
    let stacks = stacker.stacks(camera.map(\.photo), readings: readings)
    let made = pairs(stacks.map { $0.photos.map(\.id) })
    let right = stacks.reduce(0) { total, stack in total + pairs(Dictionary(grouping: stack.photos.map(\.id), by: { scene[$0]! }).values.map { $0 }) }
    return String(format: "%@  stacks %3d (scenes %d)  precision %.3f  recall %.3f", name, stacks.count, Set(scene.values).count, Double(right) / Double(max(made, 1)), Double(right) / Double(truth))
}
let plainReadings = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, PhotoReading(kind: .camera, print: $0.plain)) })
let readings = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, PhotoReading(kind: .camera, print: $0.two, layout: $0.plain)) })
for limit in stride(from: Float(0.15), through: 0.35, by: 0.025) { print(measure(String(format: "simulator %.3f", limit), Stacker(similarity: limit), plainReadings)) }

// Two subjects from one place: parts of one picture that share a third of it or less, and a small
// turn to the side, which shares three quarters.
if CommandLine.arguments.count > 2 {
    let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: CommandLine.arguments[2]), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "jpg" }.sorted { $0.path < $1.path }
    let areas = [CGRect(x: 0, y: 0, width: 0.6, height: 0.6), CGRect(x: 0.4, y: 0, width: 0.6, height: 0.6), CGRect(x: 0.4, y: 0.4, width: 0.6, height: 0.6), CGRect(x: 0.15, y: 0, width: 0.6, height: 0.6)]
    let prints = files.map { file -> [PhotoReading] in autoreleasepool {
        let picture = thumbnail(CGImageSourceCreateWithURL(file as CFURL, nil)!, 1600), width = Double(picture.width), height = Double(picture.height)
        return areas.map {
            let part = picture.cropping(to: CGRect(x: $0.minX * width, y: $0.minY * height, width: $0.width * width, height: $0.height * height))!
            return PhotoReading(kind: .camera, print: featurePrint(part), layout: PlainPrint.make(part)!)
        }
    } }
    for limit in stride(from: Float(0.45), through: 0.8, by: 0.05) {
        for framing in [Float(0.15), 0.2, 0.25, 0.3, .infinity] {
            let stacker = Stacker(similarity: limit, framing: framing)
            func share(_ list: [(PhotoReading, PhotoReading)]) -> String { String(format: "%3d%%", list.count { stacker.isAlike($0.0, $0.1, looser: 1) } * 100 / list.count) }
            let different = prints.indices.flatMap { one in (0..<one).map { (prints[one][0], prints[$0][0]) } }
            print(measure(String(format: "Vision %.2f framing %.2f", limit, framing), stacker, readings), " joins: other side", share(prints.map { ($0[0], $0[1]) }),
                  " other corner", share(prints.map { ($0[0], $0[2]) }), " different", share(different), " quarter turn", share(prints.map { ($0[0], $0[3]) }))
        }
    }
}
