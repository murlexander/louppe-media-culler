import Darwin
import Foundation

/// A path kept as its exact filesystem bytes, never rebuilt from a Swift string.
struct XMPExactFileSystemPath: Hashable, Sendable {
    enum PathError: LocalizedError {
        case invalidRepresentation
        case invalidChildName

        var errorDescription: String? {
            switch self {
            case .invalidRepresentation:
                return L10n.text("The filesystem path cannot be represented exactly.")
            case .invalidChildName:
                return L10n.text("The directory entry has an unsafe filename.")
            }
        }
    }

    let bytes: Data

    init(url: URL) throws {
        guard let captured = Self.captureBytes(url),
              !captured.isEmpty,
              !captured.contains(0) else {
            throw PathError.invalidRepresentation
        }
        let roundTripped = try Self.makeURL(bytes: captured)
        guard Self.captureBytes(roundTripped) == captured else {
            throw PathError.invalidRepresentation
        }
        bytes = captured
    }

    private init(validatedBytes: Data) {
        bytes = validatedBytes
    }

    var url: URL {
        // Every initializer proved this conversion.
        try! Self.makeURL(bytes: bytes)
    }

    var lastComponentBytes: Data {
        guard let separator = bytes.lastIndex(of: UInt8(ascii: "/")) else {
            return bytes
        }
        return bytes[bytes.index(after: separator)...]
    }

    var parent: XMPExactFileSystemPath {
        guard let separator = bytes.lastIndex(of: UInt8(ascii: "/")),
              separator != bytes.startIndex else {
            return XMPExactFileSystemPath(validatedBytes: Data([UInt8(ascii: "/")]))
        }
        return XMPExactFileSystemPath(
            validatedBytes: bytes[..<separator]
        )
    }

    func appending(componentBytes: Data) throws -> XMPExactFileSystemPath {
        guard !componentBytes.isEmpty,
              !componentBytes.contains(0),
              !componentBytes.contains(UInt8(ascii: "/")),
              componentBytes != Data(".".utf8),
              componentBytes != Data("..".utf8) else {
            throw PathError.invalidChildName
        }
        var result = bytes
        if result.last != UInt8(ascii: "/") {
            result.append(UInt8(ascii: "/"))
        }
        result.append(componentBytes)
        let path = XMPExactFileSystemPath(validatedBytes: result)
        guard Self.captureBytes(path.url) == result else {
            throw PathError.invalidRepresentation
        }
        return path
    }

    /// A symlink counts as an entry; opening it decides whether it is safe.
    var entryExists: Bool {
        var info = Darwin.stat()
        return withFileSystemRepresentation { Darwin.lstat($0, &info) == 0 }
    }

    /// The part of `path` below `root`, empty for `root` itself, or nil outside it.
    static func relativeBytes(of path: Data, under root: Data) -> Data? {
        if path == root { return Data() }
        var prefix = root
        if prefix.last != UInt8(ascii: "/") { prefix.append(UInt8(ascii: "/")) }
        return path.starts(with: prefix) ? path.dropFirst(prefix.count) : nil
    }

    func withFileSystemRepresentation<Result>(
        _ body: (UnsafePointer<CChar>) throws -> Result
    ) rethrows -> Result {
        var terminated = bytes
        terminated.append(0)
        return try terminated.withUnsafeBytes { rawBuffer in
            try body(rawBuffer.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    static func captureBytes(_ url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { pointer in
            pointer.map { Data(bytes: $0, count: strlen($0)) }
        }
    }

    static func makeURL(bytes: Data) throws -> URL {
        var terminated = bytes
        terminated.append(0)
        return try terminated.withUnsafeBytes { rawBuffer in
            guard let pointer = rawBuffer.bindMemory(to: CChar.self).baseAddress else {
                throw PathError.invalidRepresentation
            }
            return URL(
                fileURLWithFileSystemRepresentation: pointer,
                isDirectory: false,
                relativeTo: nil
            )
        }
    }
}

/// A filename split at its last dot, unless the dot starts the name.
enum Filename {
    static func stem(_ name: Data) -> Data {
        name[..<(extensionStart(in: name) ?? name.endIndex)]
    }

    static func stem(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    /// The extension with its dot, or nothing.
    static func suffix(_ name: Data) -> Data {
        name[(extensionStart(in: name) ?? name.endIndex)...]
    }

    private static func extensionStart(in name: Data) -> Data.Index? {
        name.lastIndex(of: UInt8(ascii: ".")).flatMap { $0 == name.startIndex ? nil : $0 }
    }

    /// Equal for names that the volume treats as one.
    static func key(_ name: String, caseSensitive: Bool) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        return caseSensitive ? normalized : normalized.lowercased()
    }
}
