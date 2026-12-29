// Measures on this Mac how well stacking and receipt detection match the test library's known
// scenes, with Vision's feature print and with the plain one simulators use. With a folder of
// different pictures it also measures how often two subjects from one place would be joined.
// A manifest may also describe real shoots, which stay where they are: `file` is the path of a
// JPEG or RAF, `set` the half it belongs to (one to tune on, one kept aside), and `near` a wider
// scene, for shots that may share a stack or not.
// Usage: calibrate <folder with manifest.json> [pictures]
import Foundation
import ImageIO
import Vision

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
struct Entry: Decodable { let name, scene, kind: String; var file, set, near: String? }
let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))

struct Seen { var photo: Photo; var entry: Entry; var plain: [Float]; var two: [Float]; var receipt: Bool }
nonisolated(unsafe) var seen = [Seen?](repeating: nil, count: entries.count)
let lock = NSLock()

func thumbnail(_ source: CGImageSource, _ size: Int) -> CGImage {
    CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)!
}

/// A RAF names the place of its own JPEG near the start; nothing else of the file is read.
func open(_ url: URL) throws -> CGImageSource {
    guard url.pathExtension.lowercased() == "raf" else { return CGImageSourceCreateWithURL(url as CFURL, nil)! }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    try file.seek(toOffset: 84)
    let head = [UInt8](try file.read(upToCount: 8)!)
    func number(_ at: Int) -> Int { head[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
    try file.seek(toOffset: UInt64(number(0)))
    return CGImageSourceCreateWithData(try file.read(upToCount: number(4))! as CFData, nil)!
}

func featurePrint(_ image: CGImage) -> [Float] {
    let request = VNGenerateImageFeaturePrintRequest()
    request.revision = VNGenerateImageFeaturePrintRequestRevision2
    try! VNImageRequestHandler(cgImage: image).perform([request])
    return request.results!.first!.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

/// The same as PictureReader's limits on a phone, which cannot be compiled here.
enum PhoneLimits { static let similarity: Float = 1.02, framing: Float = 1.5 }

let started = Date()
DispatchQueue.concurrentPerform(iterations: entries.count) { index in
    autoreleasepool {
        let entry = entries[index]
        let url = entry.file.map { URL(fileURLWithPath: $0) }
            ?? ["jpg", "png"].map { folder.appendingPathComponent("\(entry.name).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }!
        let source = try! open(url)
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
let entry = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, $0.entry) })
/// Pairs that belong together, and pairs that were put together. Pairs of one wider scene count
/// neither way. A mixed stack holds shots of different wider scenes.
func measure(_ name: String, _ stacker: Stacker, _ readings: [String: PhotoReading], set: String? = nil) -> String {
    let photos = camera.filter { $0.entry.set == set }.map(\.photo)
    let stacks = stacker.stacks(photos, readings: readings)
    func scene(_ id: String) -> String { entry[id]!.scene }
    func wide(_ id: String) -> String { entry[id]!.near ?? scene(id) }
    func pairs(_ count: Int) -> Int { count * (count - 1) / 2 }
    let truth = Dictionary(grouping: photos, by: { scene($0.id) }).values.reduce(0) { $0 + pairs($1.count) }
    var right = 0, wrong = 0, mixed = 0
    for stack in stacks {
        right += Dictionary(grouping: stack.photos, by: { scene($0.id) }).values.reduce(0) { $0 + pairs($1.count) }
        let wides = Dictionary(grouping: stack.photos, by: { wide($0.id) }).values
        wrong += pairs(stack.count) - wides.reduce(0) { $0 + pairs($1.count) }
        if wides.count > 1 { mixed += 1 }
    }
    return String(format: "%@  %d shots, %d scenes, %d stacks, %d mixed  precision %.3f  recall %.3f", name, photos.count, Set(photos.map { scene($0.id) }).count,
                  stacks.count, mixed, Double(right) / Double(max(right + wrong, 1)), Double(right) / Double(max(truth, 1)))
}
let plainReadings = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, PhotoReading(kind: .camera, print: $0.plain)) })
let readings = Dictionary(uniqueKeysWithValues: camera.map { ($0.photo.id, PhotoReading(kind: .camera, print: $0.two, layout: $0.plain)) })
let sets = Set(camera.map(\.entry.set)).sorted { ($0 ?? "") < ($1 ?? "") }
for set in sets { print(measure("phone \(set ?? "")", Stacker(similarity: PhoneLimits.similarity, framing: PhoneLimits.framing), readings, set: set)) }
if sets == [nil] {
    for limit in stride(from: Float(0.15), through: 0.5, by: 0.05) { print(measure(String(format: "simulator %.3f", limit), Stacker(similarity: limit), plainReadings)) }
}

// The time for a trip of 2,000 shots: these ones over and over, each round a day later.
let long = (0..<2000).map { index in
    var photo = camera[index % camera.count].photo
    photo = Photo(id: "\(index)", date: photo.date + Double(index / camera.count) * 86400 * 1000)
    return photo
}
let longReadings = Dictionary(uniqueKeysWithValues: (0..<2000).map { ("\($0)", readings[camera[$0 % camera.count].photo.id]!) })
let times = (0..<5).map { _ in
    let start = ContinuousClock.now
    _ = Stacker(similarity: PhoneLimits.similarity, framing: PhoneLimits.framing).stacks(long, readings: longReadings)
    return ContinuousClock.now - start
}.sorted()
print("2,000 shots grouped in \(times[2]) (middle of five)")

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
    // Turning to the next subject takes a few seconds.
    for limit in stride(from: Float(0.82), through: 1.12, by: 0.1) {
        for framing in [Float(0), 1, 1.5, 2] {
            let stacker = Stacker(similarity: limit, framing: framing)
            func share(_ list: [(PhotoReading, PhotoReading)]) -> String {
                [3.0, 10].map { pause in String(format: "%3d%%", list.count { stacker.distance($0.0, $0.1) <= stacker.limit(after: pause) } * 100 / list.count) }.joined()
            }
            let different = prints.indices.flatMap { one in (0..<one).map { (prints[one][0], prints[$0][0]) } }
            print(measure(String(format: "Vision %.2f framing %.2f", limit, framing), stacker, readings), " joins after 3 and 10 s: other side", share(prints.map { ($0[0], $0[1]) }),
                  " other corner", share(prints.map { ($0[0], $0[2]) }), " different", share(different), " quarter turn", share(prints.map { ($0[0], $0[3]) }))
        }
    }
}
