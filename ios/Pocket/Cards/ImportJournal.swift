import Foundation

/// What was imported, line by line on disk. The name Photos gives a new photo is written down
/// before Photos keeps it. After a crash at any moment the library then tells what is true: a
/// photo of that name is there, or the import of that shot never happened.
final class ImportJournal: @unchecked Sendable {
    struct Entry: Equatable, Sendable {
        var asset: String
        /// Seen in the library afterwards, with its mark carried over.
        var isDone: Bool
        /// Which files of the shot went into this photo.
        var files: Set<CardFile.Kind> = []
    }

    /// The latest import, for saying after a restart how it ended.
    struct Run: Equatable, Sendable {
        var id: String
        var card: String
        var total: Int
        var shots: Set<String> = []
        var hasEnded = false
    }

    private struct Line: Codable {
        enum Kind: String, Codable { case begin, adding, done, end }
        var kind: Kind
        var run: String?
        var card: String?
        var total: Int?
        var shot: String?
        var asset: String?
        var files: [CardFile.Kind]?
    }

    static let standard = ImportJournal(url: URL.applicationSupportDirectory.appending(path: "imports.jsonl"))

    private let url: URL
    private let lock = NSLock()
    private var saved: [String: Entry] = [:]
    private var last: Run?

    var entries: [String: Entry] { lock.withLock { saved } }
    var run: Run? { lock.withLock { last } }

    init(url: URL) { self.url = url }

    /// Without the journal nothing may be imported: photos could arrive twice.
    func load() throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { data = Data() }
        lock.withLock {
            (saved, last) = ([:], nil)
            // The line being written when the app was killed may be torn. Nothing followed from it yet.
            for text in data.split(separator: UInt8(ascii: "\n")) {
                if let line = try? JSONDecoder().decode(Line.self, from: Data(text)) { take(line) }
            }
        }
    }

    private func take(_ line: Line) {
        switch line.kind {
        case .begin: last = Run(id: line.run ?? "", card: line.card ?? "", total: line.total ?? 0)
        case .adding:
            guard let shot = line.shot, let asset = line.asset else { return }
            saved[shot] = Entry(asset: asset, isDone: false, files: Set(line.files ?? []))
            last?.shots.insert(shot)
        case .done: if let shot = line.shot { saved[shot]?.isDone = true }
        case .end: last?.hasEnded = true
        }
    }

    private func write(_ line: Line) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let handle = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
            guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(handle) }
            // The leading line break closes a line torn earlier.
            let data = try Data("\n".utf8) + JSONEncoder().encode(line)
            let wrote = data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
            guard wrote == data.count, fsync(handle) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            take(line)
        }
    }

    func begin(card: String, total: Int) throws { try write(Line(kind: .begin, run: UUID().uuidString, card: card, total: total)) }
    func adding(_ shot: String, as asset: String, files: Set<CardFile.Kind> = []) throws { try write(Line(kind: .adding, shot: shot, asset: asset, files: Array(files))) }
    func done(_ shot: String) throws { try write(Line(kind: .done, shot: shot)) }
    func end() throws { try write(Line(kind: .end)) }

    /// After a move to another phone, where the library has given its photos new names.
    func rename(_ names: [String: String]) throws {
        for (shot, entry) in entries {
            guard let new = names[entry.asset] else { continue }
            try adding(shot, as: new, files: entry.files)
            if entry.isDone { try done(shot) }
        }
    }
}
