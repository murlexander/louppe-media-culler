import Darwin
import Foundation

/// What the two rebuildable snapshot caches share: the byte writer and
/// reader, one bounded file read, the listing their cleanup works from, and
/// the system build in their contexts. Each cache owns its format and its
/// rules for what to keep.
enum BinarySnapshot {
    static let digestBytes = 32

    struct Writer {
        var bytes: [UInt8] = []

        mutating func varint(_ value: UInt64) {
            var value = value
            while value >= 0x80 {
                bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
                value >>= 7
            }
            bytes.append(UInt8(value))
        }

        mutating func count(_ value: Int) { varint(UInt64(value)) }
        mutating func signed(_ value: Int64) { varint(UInt64(bitPattern: (value << 1) ^ (value >> 63))) }

        mutating func string(_ value: String) {
            count(value.utf8.count)
            bytes.append(contentsOf: value.utf8)
        }

        mutating func littleEndian(_ value: UInt64) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func bigEndian(_ value: UInt64) {
            withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func frontCoded(_ value: [UInt8], after previous: inout [UInt8]) {
            var shared = 0
            let limit = min(value.count, previous.count)
            while shared < limit && value[shared] == previous[shared] { shared += 1 }
            count(shared)
            count(value.count - shared)
            bytes.append(contentsOf: value[shared...])
            previous = value
        }
    }

    struct DecodeFailure: Error {}

    struct Reader {
        let base: UnsafeRawBufferPointer
        var offset: Int
        let end: Int

        var remaining: Int { end - offset }

        mutating func byte() throws -> UInt8 {
            guard offset < end else { throw DecodeFailure() }
            defer { offset += 1 }
            return base[offset]
        }

        mutating func varint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let byte = try byte()
                guard shift < 63 || byte <= 1 else { throw DecodeFailure() }
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
        }

        mutating func count(limit: Int) throws -> Int {
            let value = try varint()
            guard limit >= 0, value <= UInt64(limit) else { throw DecodeFailure() }
            return Int(value)
        }

        mutating func signed() throws -> Int64 {
            let value = try varint()
            return Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)
        }

        mutating func slice(_ count: Int) throws -> UnsafeRawBufferPointer {
            guard count >= 0, count <= remaining else { throw DecodeFailure() }
            defer { offset += count }
            return UnsafeRawBufferPointer(rebasing: base[offset..<(offset + count)])
        }

        mutating func string(limit: Int) throws -> String {
            let length = try count(limit: min(limit, remaining))
            return String(decoding: try slice(length), as: UTF8.self)
        }

        mutating func littleEndian() throws -> UInt64 {
            try slice(8).reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }

        mutating func bigEndian() throws -> UInt64 {
            try slice(8).reduce(0) { $0 << 8 | UInt64($1) }
        }
    }

    /// Nil for a missing, oversized or changed file, and for a symlink.
    static func read(_ url: URL, limit: Int, isCancelled: @Sendable () -> Bool = { false }) -> Data? {
        guard !isCancelled() else { return nil }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0,
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_size >= 0, status.st_size <= Int64(limit) else { return nil }
        // The bounded read also covers growth or replacement while reading.
        guard let data = try? handle.read(upToCount: limit + 1),
              data.count <= limit, !isCancelled() else { return nil }
        return data
    }

    struct File {
        let name: String
        let size: Int64
        let date: Double
    }

    /// The cache's own regular files, oldest first, and a way to delete one.
    /// `isOurs` sees flat names, so source files and other caches stay out.
    static func cleanUp(_ directory: URL, isOurs: (String) -> Bool, _ body: ([File], (File) -> Bool) -> Void) {
        guard let stream = directory.withUnsafeFileSystemRepresentation({ $0.map { opendir($0) } }),
              let stream else { return }
        defer { closedir(stream) }
        let descriptor = dirfd(stream)
        var files: [File] = []
        var inspected = 0
        while let entry = readdir(stream) {
            inspected += 1
            guard inspected <= 1_024 else { break }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard isOurs(name) else { continue }
            var status = stat()
            guard fstatat(descriptor, name, &status, AT_SYMLINK_NOFOLLOW) == 0,
                  status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { continue }
            files.append(File(name: name, size: Int64(status.st_size),
                              date: Double(status.st_mtimespec.tv_sec) + Double(status.st_mtimespec.tv_nsec) / 1e9))
        }
        files.sort { $0.date < $1.date }
        body(files) { unlinkat(descriptor, $0.name, 0) == 0 }
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var result: [UInt8] = []
        for byte in bytes {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }

    static func isLowerHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (97...102).contains(byte)
    }

    /// Nil when the system doesn't say.
    static let operatingSystemBuild: String? = {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0, size <= 1_024 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }()
}
