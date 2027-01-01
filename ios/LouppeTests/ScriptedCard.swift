import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import Louppe

/// A card that does what a test tells it: slow, short of bytes, or pulled at any moment.
final class ScriptedCard: Card, @unchecked Sendable {
    enum Moment: Equatable { case list(Int), read(String), copy(String, half: Bool) }

    let name: String
    let isCamera: Bool
    let isFolder = false
    var isPresent: Bool { lock.withLock { !isPulled } }
    /// Listed one after another.
    let portions: [[CardFile]]
    /// Runs before each step and may wait, throw or pull the card.
    var before: @Sendable (Moment, ScriptedCard) async throws -> Void = { _, _ in }
    /// Reads of these files give only half of what was asked for, without an error.
    var short: Set<String> = []
    /// Copies of these files end half way, without an error.
    var halved: Set<String> = []

    private let lock = NSLock()
    private var contents: [String: Data]
    private var isPulled = false
    private var log: [(name: String, offset: Int64, count: Int)] = []
    private var closes = 0

    var reads: [(name: String, offset: Int64, count: Int)] { lock.withLock { log } }
    var isClosed: Bool { lock.withLock { closes > 0 } }

    convenience init(_ files: [(path: String, data: Data)], portion: Int = 100) { self.init("X-T50", files, portion: portion) }

    /// `seconds` is how much later than the others a file was written.
    init(_ name: String, _ files: [(path: String, data: Data)], portion: Int = 100, isCamera: Bool = false, seconds: (String) -> Double = { _ in 0 }) {
        (self.name, self.isCamera) = (name, isCamera)
        contents = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.data) })
        let all = files.compactMap { CardFile(path: $0.path, size: Int64($0.data.count), modified: Date(timeIntervalSince1970: 1_790_000_000 + seconds($0.path))) }
        portions = stride(from: 0, to: all.count, by: portion).map { Array(all[$0..<min(all.count, $0 + portion)]) }
    }

    func pull() { lock.withLock { isPulled = true } }
    private func check() throws { if !isPresent { throw CardError.disconnected } }

    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    for (index, portion) in portions.enumerated() {
                        try await before(.list(index), self)
                        try check()
                        continuation.yield(portion)
                    }
                    try await before(.list(portions.count), self)
                    try check()
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        lock.withLock { log.append((file.name, offset, count)) }
        try await before(.read(file.name), self)
        try check()
        let data = contents[file.path]!, part = short.contains(file.name) ? count / 2 : count
        return data.subdata(in: Int(offset)..<Int(offset) + part)
    }

    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await before(.copy(file.name, half: false), self)
        try check()
        let data = contents[file.path]!
        try data.prefix(data.count / 2).write(to: place)
        progress(Int64(data.count / 2))
        try await before(.copy(file.name, half: true), self)
        try check()
        if halved.contains(file.name) { return }
        try data.write(to: place)
        progress(Int64(data.count))
    }

    func address(of file: CardFile) async throws -> URL? { nil }
    func thumbnail(of file: CardFile, side: Int) async throws -> Data? { Shots.jpeg(0.5, width: 160, height: 120, date: nil) }
    func close() { lock.withLock { closes += 1 } }
}

/// Files as cameras write them, made up.
enum Shots {
    /// Reading a file that is only in iCloud would download it.
    static func isHere(_ file: URL) -> Bool {
        var facts = stat()
        return lstat(file.path, &facts) == 0 && facts.st_flags & UInt32(SF_DATALESS) == 0
    }

    static func image(_ hue: Double, width: Int, height: Int, isNoisy: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(UIColor(hue: hue, saturation: 0.8, brightness: 0.8, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if isNoisy {
            let pixels = context.data!.assumingMemoryBound(to: UInt64.self)
            var state: UInt64 = 88172645463325252
            for index in 0..<(width * height / 2) {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                pixels[index] = pixels[index] &+ (state & 0x003F_3F3F_003F_3F3F)
            }
        }
        return context.makeImage()!
    }

    /// `date` as the camera writes it, such as "2026:12:04 12:48:06".
    static func file(_ image: CGImage, type: UTType, date: String?, part: String? = "70", zone: String? = "+02:00", orientation: Int = 1, quality: Double = 0.8, place: Coordinate? = nil) -> Data {
        var exif: [CFString: Any] = [:]
        if let date { exif[kCGImagePropertyExifDateTimeOriginal] = date }
        if let part, date != nil { exif[kCGImagePropertyExifSubsecTimeOriginal] = part }
        if let zone, date != nil { exif[kCGImagePropertyExifOffsetTimeOriginal] = zone }
        let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        let gps: [CFString: Any]? = place.map { [kCGImagePropertyGPSLatitude: abs($0.latitude), kCGImagePropertyGPSLatitudeRef: $0.latitude < 0 ? "S" : "N", kCGImagePropertyGPSLongitude: abs($0.longitude), kCGImagePropertyGPSLongitudeRef: $0.longitude < 0 ? "W" : "E"] }
        CGImageDestinationAddImage(file, image, [
            kCGImagePropertyGPSDictionary: gps ?? [:], kCGImagePropertyExifDictionary: exif, kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationEmbedThumbnail: true, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T50"],
        ] as CFDictionary)
        CGImageDestinationFinalize(file)
        return data as Data
    }

    static func jpeg(_ hue: Double, width: Int = 900, height: Int = 600, date: String?, part: String? = "70", zone: String? = "+02:00", orientation: Int = 1, place: Coordinate? = nil) -> Data {
        file(image(hue, width: width, height: height), type: .jpeg, date: date, part: part, zone: zone, orientation: orientation, place: place)
    }

    /// A RAF as an X-T50 lays it out: header, JPEG, and sensor data that nothing here may touch.
    static func raf(_ jpeg: Data, sensor: Int = 3_000_000, offset: Int = 148) -> Data {
        var data = Data("FUJIFILMCCD-RAW 0201FF129506X-T50".utf8)
        data.append(Data(count: 84 - data.count))
        for number in [offset, jpeg.count, offset + jpeg.count, 0, offset + jpeg.count, sensor] {
            withUnsafeBytes(of: UInt32(number).bigEndian) { data.append(contentsOf: $0) }
        }
        data.append(Data(count: offset - data.count))
        data.append(jpeg)
        data.append(Data(count: sensor))
        return data
    }

    private static func number(_ value: Int, _ size: Int, _ isLittle: Bool) -> Data {
        let bytes = (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        return Data(isLittle ? bytes : bytes.reversed())
    }

    private static func table(_ entries: [(tag: Int, type: Int, count: Int, value: Int)], next: Int = 0, _ isLittle: Bool) -> Data {
        var data = number(entries.count, 2, isLittle)
        for entry in entries {
            data += number(entry.tag, 2, isLittle) + number(entry.type, 2, isLittle) + number(entry.count, 4, isLittle)
            data += entry.type == 3 ? number(entry.value, 2, isLittle) + Data(count: 2) : number(entry.value, 4, isLittle)
        }
        return data + number(next, 4, isLittle)
    }

    /// A first table with two others below it, one for each JPEG, and one for the sensor.
    static func tiffRAW(small: Data, large: Data, sensor: Int, orientation: Int, isLittle: Bool) -> Data {
        let places = [8, 100, 200, 300, 400, 440, 520], start = 2000
        let lossless = Data([0xFF, 0xD8, 0xFF, 0xC3, 0, 17, 14, 0x20, 0, 0x30, 0, 2]) + Data(count: sensor)
        let parts = [
            table([(0x103, 3, 1, 1), (0x112, 3, 1, orientation), (0x14A, 4, 3, places[4]), (0x8769, 4, 1, places[5])], isLittle),
            table([(0x103, 3, 1, 6), (0x201, 4, 1, start), (0x202, 4, 1, small.count)], isLittle),
            table([(0x103, 3, 1, 6), (0x201, 4, 1, start + small.count), (0x202, 4, 1, large.count)], isLittle),
            table([(0x103, 3, 1, 7), (0x111, 4, 1, start + small.count + large.count), (0x117, 4, 1, lossless.count)], isLittle),
            [1, 2, 3].reduce(Data()) { $0 + number(places[$1], 4, isLittle) },
            table([(0x9003, 2, 20, places[6]), (0x9011, 2, 7, places[6] + 20), (0x9291, 2, 3, isLittle ? 0x003037 : 0x37300000)], isLittle),
            Data("2026:12:04 12:48:06\0+02:00\0".utf8),
        ]
        var data = Data((isLittle ? "II" : "MM").utf8) + number(42, 2, isLittle) + number(8, 4, isLittle)
        for (place, part) in zip(places, parts) { data += Data(count: place - data.count) + part }
        return data + Data(count: start - data.count) + small + large + lossless
    }

    static func cr3(_ jpeg: Data, orientation: Int) -> Data {
        func box(_ name: String, _ body: Data) -> Data { number(body.count + 8, 4, false) + Data(name.utf8) + body }
        let facts = Data("II".utf8) + number(42, 2, true) + number(8, 4, true) + table([(0x112, 3, 1, orientation)], true)
        let preview = Data(count: 6) + number(1620, 2, false) + number(1080, 2, false) + number(1, 2, false) + number(jpeg.count, 4, false) + jpeg
        return box("ftyp", Data("crx ".utf8) + Data(count: 12)) + box("moov", box("uuid", Data(count: 16) + box("CMT1", facts)))
            + box("uuid", Data(count: 24) + box("PRVW", preview)) + box("mdat", Data(count: 9_000_000))
    }

    /// The least a QuickTime file says about its length, with the table at the end as cameras put it.
    static func movie(seconds: Int, made: UInt32 = 3_900_000_000, media: Int = 200_000) -> Data {
        func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func atom(_ name: String, _ body: Data) -> Data { number(UInt32(body.count + 8)) + Data(name.utf8) + body }
        let header = Data(count: 4) + number(made) + number(made) + number(600) + number(UInt32(seconds * 600)) + Data(count: 80)
        return atom("ftyp", Data("qt  ".utf8) + Data(count: 4) + Data("qt  ".utf8)) + atom("mdat", Data(count: media)) + atom("moov", atom("mvhd", header))
    }

    /// The moment of the n-th shot, ten seconds apart on one day.
    static func date(_ number: Int, day: String = "2026:12:04") -> String {
        String(format: "\(day) %02d:%02d:%02d", 10 + number / 360, number / 6 % 60, number % 6 * 10)
    }

    /// Pairs named as a Fujifilm camera names them.
    static func pairs(_ count: Int, from first: Int = 1, day: String = "2026:12:04", raw: Bool = true) -> [(path: String, data: Data)] {
        (0..<count).flatMap { index -> [(path: String, data: Data)] in
            let name = String(format: "DCIM/100_FUJI/DSCF%04d", first + index)
            let jpeg = jpeg(Double(index % 10) / 10, date: date(index, day: day))
            return (raw ? [(name + ".RAF", raf(jpeg, sensor: 100_000 + index))] : []) + [(name + ".JPG", jpeg)]
        }
    }
}

extension Importer {
    func start(_ shots: [CardPhoto], from session: CardSession) { start(shots.compactMap { job($0) }, from: session) }

    /// Whether a file of this shot was imported and can no longer be found.
    func isMissing(_ shot: CardPhoto) -> Bool { past(shot.id).isMissing(shot.files) }
}

@MainActor func waitUntil(_ seconds: Double = 10, _ isTrue: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 100) {
        if isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return isTrue()
}
