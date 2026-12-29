import Foundation

/// Finds the JPEGs a camera put into a RAW, in small reads. ImageIO would load the whole file even
/// to say how large the photo is. RAF is simpler and handled in PictureFile.
struct RawFile {
    struct JPEG: Equatable { let offset: Int64, count: Int; var width = 0, height = 0; var side: Int { max(width, height) } }

    /// The smallest first.
    private(set) var jpegs: [JPEG] = []
    /// As EXIF counts it. The JPEGs inside lie as the sensor saw them.
    private(set) var orientation = 1

    /// The moment of the shot as text, its part of a second and the time zone.
    private(set) var taken: String?, part: String?, zone: String?

    private let size: Int64
    private let start: Data
    private let fetch: (Int64, Int) async throws -> Data
    private var window: (offset: Int64, data: Data)
    private var found: [JPEG] = []

    /// `start` is the first part of the file, which is there already.
    init(size: Int64, start: Data, fetch: @escaping (Int64, Int) async throws -> Data) async throws {
        (self.size, self.start, self.fetch) = (size, start, fetch)
        window = (0, start)
        if start.count > 12, start[4..<8].elementsEqual("ftyp".utf8) { try await canon() } else if start.count > 8 { try await tables(at: 0) }
        for var one in found where !jpegs.contains(where: { $0.offset == one.offset }) {
            guard let size = try await dimensions(one) else { continue }
            (one.width, one.height) = size
            jpegs.append(one)
        }
        jpegs.sort { $0.side < $1.side }
    }

    /// Nil where the file has no such place. A damaged table may point anywhere.
    private mutating func bytes(_ offset: Int64, _ count: Int) async throws -> Data? {
        guard offset >= 0, count >= 0, offset <= size - Int64(count) else { return nil }
        if offset + Int64(count) <= Int64(start.count) { return Data(start[Int(offset)..<Int(offset) + count]) }
        if offset < window.offset || offset + Int64(count) > window.offset + Int64(window.data.count) {
            window = (offset, try await fetch(offset, Int(min(Int64(max(count, 4096)), size - offset))))
        }
        let from = Int(offset - window.offset)
        return Data(window.data[from..<from + count])
    }

    // MARK: TIFF, which most RAW formats are inside: NEF, ARW, CR2, DNG, PEF, SRW, RW2

    private mutating func tables(at base: Int64) async throws {
        guard let head = try await bytes(base, 8), let isLittle = [0x49: true, 0x4D: false][head[0]], head[0] == head[1] else { return }
        var open = [(Int64(Self.number(head[4..<8], isLittle)), 0)], seen: Set<Int64> = []
        while let (place, depth) = open.popLast() {
            guard place > 0, depth < 6, seen.count < 40, seen.insert(place).inserted, let count = try await bytes(base + place, 2).map({ Self.number($0, isLittle) }), count < 1000,
                  let table = try await bytes(base + place + 2, count * 12 + 4) else { continue }
            var values: [Int: (value: Int, count: Int, place: Int)] = [:]
            for index in 0..<count {
                let entry = table[(index * 12)..<(index * 12 + 12)], type = Self.number(entry.prefix(4).suffix(2), isLittle)
                let value = Self.number(type == 3 ? entry.suffix(4).prefix(2) : entry.suffix(4), isLittle)
                values[Self.number(entry.prefix(2), isLittle)] = (value, Self.number(entry.prefix(8).suffix(4), isLittle), Self.number(entry.suffix(4), isLittle))
            }
            if seen.count == 1, let turn = values[0x112]?.value, (1...8).contains(turn) { orientation = turn }
            open.append((Int64(Self.number(table.suffix(4), isLittle)), depth))
            if let facts = values[0x8769]?.place { open.append((Int64(facts), depth + 1)) }
            if taken == nil, let time = values[0x9003] {
                taken = try await text(time, base, isLittle)
                part = try await text(values[0x9291], base, isLittle)
                zone = try await text(values[0x9011], base, isLittle)
            }
            if let sub = values[0x14A] {
                if sub.count == 1 { open.append((Int64(sub.place), depth + 1)) } else if sub.count < 20, let list = try await bytes(base + Int64(sub.place), sub.count * 4) {
                    for index in 0..<sub.count { open.append((Int64(Self.number(list[(index * 4)..<(index * 4 + 4)], isLittle)), depth + 1)) }
                }
            }
            if let place = values[0x201], let length = values[0x202] { found.append(JPEG(offset: base + Int64(place.value), count: length.value)) }
            // In one piece and compressed as JPEG. The sensor data may be too, in a kind of JPEG that `dimensions` turns down.
            if let kind = values[0x103]?.value, kind == 6 || kind == 7, let place = values[0x111], let length = values[0x117], place.count == 1, length.count == 1 {
                found.append(JPEG(offset: base + Int64(place.value), count: length.value))
            }
            // Panasonic keeps its JPEG in a field of its own.
            if start[start.startIndex + 2] == 0x55, let whole = values[0x2E] { found.append(JPEG(offset: Int64(whole.place), count: whole.count)) }
        }
    }

    /// Up to four characters lie in the table itself.
    private mutating func text(_ entry: (value: Int, count: Int, place: Int)?, _ base: Int64, _ isLittle: Bool) async throws -> String? {
        guard let entry, entry.count > 0, entry.count < 40 else { return nil }
        let inside = Data((0..<4).map { UInt8(truncatingIfNeeded: entry.place >> (8 * (isLittle ? $0 : 3 - $0))) })
        guard let data = entry.count <= 4 ? inside.prefix(entry.count) : try await bytes(base + Int64(entry.place), entry.count) else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func number(_ data: Data, _ isLittle: Bool) -> Int {
        (isLittle ? Array(data.reversed()) : Array(data)).reduce(0) { $0 << 8 | Int($1) }
    }

    // MARK: CR3, a film container

    private mutating func canon() async throws {
        var offset: Int64 = 0
        for _ in 0..<12 {
            guard let head = try await bytes(offset, 16) else { return }
            var length = Int64(Self.number(head[0..<4], false))
            if length == 1 { length = Int64(Self.number(head[8..<16], false)) }
            guard length >= 8 else { return }
            if head[4..<8].elementsEqual("moov".utf8), let table = try await bytes(offset, Int(min(length, 64 << 10))), let place = table.firstRange(of: Data("CMT1".utf8))?.upperBound {
                try await tables(at: offset + Int64(place))
                let turn = orientation
                if let facts = table.firstRange(of: Data("CMT2".utf8))?.upperBound { try await tables(at: offset + Int64(facts)) }
                orientation = turn
            }
            if head[4..<8].elementsEqual("uuid".utf8), let box = try await bytes(offset, Int(min(length, 96))),
               let name = box.firstRange(of: Data("PRVW".utf8))?.lowerBound, let jpeg = box.firstRange(of: Data([0xFF, 0xD8, 0xFF]))?.lowerBound, jpeg >= name + 8 {
                found.append(JPEG(offset: offset + Int64(jpeg), count: Self.number(box[(jpeg - 4)..<jpeg], false)))
            }
            // A damaged length may be any number, also one that no offset can hold.
            guard length <= size - offset else { return }
            offset += length
        }
    }

    // MARK: JPEG

    /// Steps over the parts of a JPEG to the one with its size. Nil if it is none that can be shown.
    private mutating func dimensions(_ jpeg: JPEG) async throws -> (Int, Int)? {
        guard jpeg.count > 100, jpeg.offset + Int64(jpeg.count) <= size, let head = try await bytes(jpeg.offset, 2), head == Data([0xFF, 0xD8]) else { return nil }
        var offset = jpeg.offset + 2
        for _ in 0..<60 {
            guard let part = try await bytes(offset, 9), part[0] == 0xFF else { return nil }
            switch part[1] {
            case 0xC0, 0xC1, 0xC2: return (Self.number(part[7..<9], false), Self.number(part[5..<7], false))
            // Sensor data without loss.
            case 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF, 0xDA: return nil
            default: offset += 2 + Int64(Self.number(part[2..<4], false))
            }
        }
        return nil
    }
}
