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
        /// No file marked Yes was left out, and the card showed both. False where nothing was noted about it.
        var isWhole = false
        /// The place Louppe guessed for it.
        var guess: PlaceGuess.Place?
        /// The file itself says where and when it was taken, so other shots can be placed by it. False where
        /// nothing was noted about it.
        var isProof = false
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
        enum Kind: String, Codable { case begin, adding, done, renamed, end }
        var kind: Kind
        var run: String?
        var card: String?
        var total: Int?
        var shot: String?
        var asset: String?
        var files: [CardFile.Kind]?
        var whole: Bool?
        /// Latitude, longitude and accuracy in metres. Versions before it leave this and the next one unread.
        var guess: [Double]?
        var proof: Bool?
        /// The name Photos gives `asset` from now on.
        var new: String?

        var place: PlaceGuess.Place? {
            guard let guess, guess.count == 3 else { return nil }
            return PlaceGuess.Place(coordinate: Coordinate(latitude: guess[0], longitude: guess[1]), accuracy: guess[2])
        }
    }

    static let standard = ImportJournal(url: URL.applicationSupportDirectory.appending(path: "imports.jsonl"))

    private let url: URL
    private let lock = NSLock()
    private var saved: [String: Entry] = [:]
    /// Imports of what a finished entry holds already. Until one of them is done, that entry stands.
    private var again: [String: Entry] = [:]
    private var last: Run?

    var entries: [String: Entry] { lock.withLock { saved } }
    var replacements: [String: Entry] { lock.withLock { again } }
    /// What was written down under one name, the latest first.
    func notes(_ key: String) -> [Entry] { lock.withLock { [again[key], saved[key]].compactMap(\.self) } }
    var run: Run? { lock.withLock { last } }

    init(url: URL) { self.url = url }

    /// Without the journal nothing may be imported: photos could arrive twice.
    func load() throws {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { data = Data() }
        lock.withLock {
            (saved, again, last) = ([:], [:], nil)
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
            let entry = Entry(asset: asset, isDone: false, files: Set(line.files ?? []), isWhole: line.whole ?? false, guess: line.place, isProof: line.proof ?? false)
            if saved[shot]?.isDone != true { saved[shot] = entry } else if saved[shot]!.asset != asset { again[shot] = entry }
            last?.shots.insert(shot)
        case .done:
            guard let shot = line.shot else { return }
            if let new = again.removeValue(forKey: shot) { saved[shot] = new }
            saved[shot]?.isDone = true
        case .renamed:
            guard let old = line.asset, let new = line.new else { return }
            for (shot, entry) in saved where entry.asset == old { saved[shot]!.asset = new }
            for (shot, entry) in again where entry.asset == old { again[shot]!.asset = new }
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
    func adding(_ shot: String, as asset: String, files: Set<CardFile.Kind> = [], isWhole: Bool = false, guess: PlaceGuess.Place? = nil, isProof: Bool = false) throws {
        try write(Line(kind: .adding, shot: shot, asset: asset, files: Array(files), whole: isWhole ? true : nil,
                       guess: guess.map { [$0.coordinate.latitude, $0.coordinate.longitude, $0.accuracy] }, proof: isProof ? true : nil))
    }
    func done(_ shot: String) throws { try write(Line(kind: .done, shot: shot)) }
    func end() throws { try write(Line(kind: .end)) }

    /// After a move to another phone, where the library has given its photos new names.
    func rename(_ names: [String: String]) throws {
        for asset in Set((Array(entries.values) + Array(replacements.values)).map(\.asset)) {
            if let new = names[asset] { try write(Line(kind: .renamed, asset: asset, new: new)) }
        }
    }
}
