import Foundation
import Synchronization

/// A folder read as a card: a drive or card chosen in the document picker.
final class FolderCard: Card, Sendable {
    let name: String
    let isCamera = false
    let isFolder: Bool
    private let root: URL
    private let hasScope: Bool
    private let others = Mutex<[String: Int]>([:])
    var foreign: [String: Int] { others.withLock { $0 } }

    init(_ root: URL, isFolder: Bool = true) {
        (self.root, self.isFolder) = (root, isFolder)
        hasScope = root.startAccessingSecurityScopedResource()
        name = (try? root.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? root.lastPathComponent
    }

    func isAt(_ url: URL) -> Bool { root.standardizedFileURL.path == url.standardizedFileURL.path }

    func close() { if hasScope { root.stopAccessingSecurityScopedResource() } }

    /// Names first, then one look at each picture. Asking the system for whole entries at once takes
    /// many times longer on exFAT cards.
    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        let root = root
        others.withLock { $0 = [:] }
        return AsyncThrowingStream { continuation in
            let work = Task.detached(priority: .userInitiated) {
                do {
                    var folders = [""], problem: (any Error)?
                    while let folder = folders.popLast() {
                        try Task.checkCancellation()
                        do {
                            var (files, inside, others) = try Self.look(into: folder, of: root)
                            if folder.isEmpty, files.isEmpty, inside.isEmpty {
                                // A drive that has just been plugged in may look empty for a moment.
                                try await Task.sleep(for: .milliseconds(700))
                                (files, inside, others) = try Self.look(into: folder, of: root)
                            }
                            for type in others { self.others.withLock { $0[type, default: 0] += 1 } }
                            if !files.isEmpty { continuation.yield(files) }
                            folders += inside.reversed()
                        } catch CardError.disconnected { throw CardError.disconnected } catch { problem = problem ?? error }
                    }
                    // One bad folder does not cost the others, but it is said. Pairs lie in one folder.
                    continuation.finish(throwing: problem.map { CardError.partly($0.localizedDescription) })
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private static func look(into folder: String, of root: URL) throws -> (files: [CardFile], folders: [String], foreign: [String]) {
        let place = folder.isEmpty ? root.path : root.path + "/" + folder
        guard let directory = opendir(place) else { throw missing(root) ? CardError.disconnected : CardError.closed("The folder “\((place as NSString).lastPathComponent)” can’t be read.") }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if !name.hasPrefix(".") { names.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw CardError.disconnected }
        var files: [CardFile] = [], folders: [String] = [], foreign: [String] = []
        for name in names.sorted() {
            let path = folder.isEmpty ? name : folder + "/" + name
            var facts = stat()
            // A link could lead out of the card, and in circles.
            guard lstat(root.path + "/" + path, &facts) == 0 else { throw missing(root) ? CardError.disconnected : CardError.unreadable(name) }
            switch facts.st_mode & S_IFMT {
            case S_IFDIR: folders.append(path)
            case S_IFREG:
                let date = Date(timeIntervalSince1970: Double(facts.st_mtimespec.tv_sec))
                if let file = CardFile(path: path, size: facts.st_size, modified: date) { files.append(file) } else if let type = CardFile.foreignType(path) { foreign.append(type) }
            default: break
            }
        }
        return (files, folders, foreign)
    }

    var isPresent: Bool { !Self.missing(root) }

    private static func missing(_ root: URL) -> Bool { access(root.path, F_OK) != 0 }

    private func open(_ file: CardFile) throws -> Int32 {
        let handle = Darwin.open(root.path + "/" + file.path, O_RDONLY)
        guard handle >= 0 else { throw Self.missing(root) ? CardError.disconnected : CardError.unreadable(file.name) }
        return handle
    }

    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        let handle = try open(file)
        defer { Darwin.close(handle) }
        var data = Data(count: count)
        var done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { pread(handle, $0.baseAddress! + done, count - done, offset + Int64(done)) }
            if got < 0 { throw Self.missing(root) ? CardError.disconnected : CardError.unreadable(file.name) }
            if got == 0 { throw CardError.incomplete(file.name) }
            done += got
        }
        return data
    }

    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let from = try open(file)
        defer { Darwin.close(from) }
        try await FileCopy.run(to: place) { buffer in
            let got = Darwin.read(from, buffer.baseAddress, buffer.count)
            if got < 0 { throw Self.missing(self.root) ? CardError.disconnected : CardError.unreadable(file.name) }
            return got
        } progress: { progress($0) }
    }

    func address(of file: CardFile) async throws -> URL? { root.appending(path: file.path) }
    func thumbnail(of file: CardFile, side: Int) async throws -> Data? { nil }
}

/// Copies in portions, so that Stop works at once and a full disk is noticed as such.
enum FileCopy {
    static let portion = 4 << 20

    static func run(to place: URL, next: (UnsafeMutableRawBufferPointer) throws -> Int, progress: (Int64) -> Void) async throws {
        let handle = Darwin.open(place.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(handle) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: portion, alignment: 16384)
        defer { buffer.deallocate() }
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let got = try next(buffer)
            if got == 0 { return }
            var done = 0
            while done < got {
                let wrote = write(handle, buffer.baseAddress! + done, got - done)
                guard wrote > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                done += wrote
            }
            total += Int64(got)
            progress(total)
            await Task.yield()
        }
    }
}
