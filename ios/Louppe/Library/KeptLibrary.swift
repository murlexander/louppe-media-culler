import Foundation

/// All photos and the counts of all albums on the device's own disk, with the moment they were true. At the next
/// start only what changed since is read from Photos. It is never used on its own word: without Photos' answer
/// to what has changed, everything is read again.
struct KeptLibrary: Sendable {
    /// Where Photos' own history stood before this was read. What changed meanwhile is read once more.
    struct Photos: Sendable {
        var all: [Photo]
        /// How many more things Photos has that are neither photos nor videos.
        var others = 0
        var token: Data
        /// When all of them were last read from Photos itself.
        var read: Date
    }

    struct Albums: Codable, Sendable {
        var known: [String: Known] = [:]
        /// Those that Photos called changed without a visible difference. `LibraryMemory.save` counts them again.
        var unsure: Set<String> = []
        var token: Data
    }

    struct Known: Codable, Sendable {
        let album: PhotoLibrary.Album
        let stamp: Stamp
    }

    /// What Photos says of an album without looking into it. One of these changes with nearly everything that is
    /// done to an album.
    struct Stamp: Codable, Hashable, Sendable {
        let title: String?
        let estimate: Int
        let start, end: Date?
    }

    var photos: Photos?
    var albums: Albums?

    // MARK: On disk

    static let standard = URL.cachesDirectory.appending(path: "library-1")
    private static let mark: UInt64 = 0x4C4F_5550_5045_0001

    /// The parts of the file that come before the photos.
    private struct Head: Codable {
        /// Another iOS may count the media types differently.
        var system = ProcessInfo.processInfo.operatingSystemVersionString
        var token: Data?
        var read: Date?
        var others: Int?
        var albums: Albums?
    }

    /// One photo without its two names. They follow after all rows, in one piece.
    private struct Row {
        var date, latitude, longitude, modified, duration: Double
        var width, height: Int32
        var name, burst: UInt16
        var flags: UInt32
    }

    /// Nil when there is none. A file that does not hold what was written is deleted; one that cannot be read at the
    /// moment, as before the first unlock, stays.
    static func read(_ url: URL = standard) -> KeptLibrary? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let library = decode(data) { return library }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    func write(to url: URL = standard) throws { try encoded().write(to: url, options: .atomic) }

    static func delete(_ url: URL = standard) { try? FileManager.default.removeItem(at: url) }

    private static func sum(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var sum: UInt64 = 0xCBF2_9CE4_8422_2325, place = 0
        while place + 8 <= bytes.count { sum = (sum ^ bytes.loadUnaligned(fromByteOffset: place, as: UInt64.self)) &* 0x100_0000_01B3; sum ^= sum >> 29; place += 8 }
        while place < bytes.count { sum = (sum ^ UInt64(bytes[place])) &* 0x100_0000_01B3; place += 1 }
        return sum
    }

    /// Mark, sum of all that follows, length of the head, number of photos, head, rows, names.
    func encoded() throws -> Data {
        let head = try JSONEncoder().encode(Head(token: photos?.token, read: photos?.read, others: photos?.others, albums: albums)), all = photos?.all ?? []
        var body = Data(), names = Data()
        body.reserveCapacity(16 + head.count + all.count * (MemoryLayout<Row>.stride + 48))
        func add(_ number: UInt64, to data: inout Data) { withUnsafeBytes(of: number) { data.append(contentsOf: $0) } }
        add(UInt64(head.count), to: &body); add(UInt64(all.count), to: &body)
        body.append(head)
        for photo in all {
            let name = photo.id.utf8.count, burst = photo.burst?.utf8.count ?? 0
            guard name <= UInt16.max, burst <= UInt16.max else { throw CocoaError(.coderInvalidValue) }
            let row = Row(date: photo.date.timeIntervalSinceReferenceDate, latitude: photo.coordinate?.latitude ?? .nan, longitude: photo.coordinate?.longitude ?? .nan,
                          modified: photo.modified?.timeIntervalSinceReferenceDate ?? .nan, duration: photo.duration ?? .nan, width: Int32(photo.width), height: Int32(photo.height),
                          name: UInt16(name), burst: UInt16(burst),
                          flags: (photo.isScreenshot ? 1 : 0) | (photo.isFavorite ? 2 : 0) | (photo.isVideo ? 4 : 0) | (photo.burst == nil ? 0 : 8))
            withUnsafeBytes(of: row) { body.append(contentsOf: $0) }
            names.append(contentsOf: photo.id.utf8)
            if let burst = photo.burst { names.append(contentsOf: burst.utf8) }
        }
        body.append(names)
        var data = Data()
        add(Self.mark, to: &data); add(body.withUnsafeBytes(Self.sum), to: &data)
        data.append(body)
        return data
    }

    static func decode(_ data: Data) -> KeptLibrary? {
        data.withUnsafeBytes { bytes -> KeptLibrary? in
            func number(_ place: Int) -> UInt64 { bytes.loadUnaligned(fromByteOffset: place, as: UInt64.self) }
            guard bytes.count >= 32, number(0) == mark, number(8) == sum(UnsafeRawBufferPointer(rebasing: bytes[16...])),
                  let length = Int(exactly: number(16)), let count = Int(exactly: number(24)) else { return nil }
            let stride = MemoryLayout<Row>.stride, rows = 32 + length
            guard let head = try? JSONDecoder().decode(Head.self, from: Data(bytes[32..<rows])), head.system == ProcessInfo.processInfo.operatingSystemVersionString else { return nil }
            var library = KeptLibrary(photos: nil, albums: head.albums)
            guard let token = head.token, let read = head.read else { return library }
            var photos: [Photo] = [], name = rows + count * stride
            photos.reserveCapacity(count)
            func text(_ length: UInt16) -> String {
                defer { name += Int(length) }
                return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[name..<name + Int(length)]), as: UTF8.self)
            }
            for index in 0..<count {
                let row = bytes.loadUnaligned(fromByteOffset: rows + index * stride, as: Row.self)
                let id = text(row.name), burst = row.flags & 8 == 0 ? nil : text(row.burst)
                photos.append(Photo(
                    id: id, date: Date(timeIntervalSinceReferenceDate: row.date), coordinate: row.latitude.isNaN ? nil : Coordinate(latitude: row.latitude, longitude: row.longitude),
                    width: Int(row.width), height: Int(row.height), isScreenshot: row.flags & 1 != 0, isFavorite: row.flags & 2 != 0, burst: burst,
                    modified: row.modified.isNaN ? nil : Date(timeIntervalSinceReferenceDate: row.modified), isVideo: row.flags & 4 != 0, duration: row.duration.isNaN ? nil : row.duration))
            }
            library.photos = Photos(all: photos, others: head.others ?? 0, token: token, read: read)
            return library
        }
    }
}
